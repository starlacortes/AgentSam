import XCTest
@testable import AgentSamCore

/// Read-only tools and specialists in one round run side by side; writes stay in order.
final class ParallelReadsTests: XCTestCase {
    private var directory: URL!
    private let provider = ProviderConfig(id: "stub", name: "Stub", kind: .openAICompatible, baseURL: "https://example.invalid/v1", models: ["stub-pro"], defaultModel: "stub-pro")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("parallel-reads-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func call(_ name: String, _ arguments: String) -> APIToolCall {
        APIToolCall(id: UUID().uuidString, function: .init(name: name, arguments: arguments))
    }

    private func reply(_ text: String) -> LLMReply { LLMReply(message: .assistant(text), inputTokens: 0, outputTokens: 0, model: "stub") }
    private func calling(_ calls: [APIToolCall]) -> LLMReply {
        LLMReply(message: APIMessage(role: "assistant", content: nil, tool_calls: calls), inputTokens: 0, outputTokens: 0, model: "stub")
    }

    private func makeEngine(completion: @escaping ConversationEngine.Completion) async throws -> (ConversationEngine, ConversationStore) {
        let store = MissionStore(root: directory)
        await store.saveProviders([provider])
        let keys = FileKeyRing(url: directory.appendingPathComponent("keys.json"))
        try keys.set("test-key", for: provider.keyAccount)
        let conversations = ConversationStore(root: directory)
        let engine = ConversationEngine(store: store, conversations: conversations, memory: WorkspaceMemoryStore(root: directory), keyRing: keys, completion: completion)
        return (engine, conversations)
    }

    private func finished(_ conversations: ConversationStore, id: UUID) async throws -> Conversation {
        for _ in 0..<300 {
            if let conversation = try await conversations.get(id: id, ownerID: "owner"), conversation.messages.last?.status != .running { return conversation }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Conversation did not finish")
        return try await conversations.get(id: id, ownerID: "owner")!
    }

    func testWhichCallsCountAsReads() {
        XCTAssertTrue(ConversationEngine.readsOnly(call("chat_read_file", #"{"path":"a.md"}"#), family: .chat))
        XCTAssertFalse(ConversationEngine.readsOnly(call("chat_write_file", #"{"path":"a.md","content":"x"}"#), family: .chat))
        XCTAssertFalse(ConversationEngine.readsOnly(call("run_program", #"{}"#), family: .chat))
        XCTAssertTrue(ConversationEngine.readsOnly(call("web_search", #"{"query":"x"}"#), family: .connector))
        XCTAssertFalse(ConversationEngine.readsOnly(call("gmail_send", #"{}"#), family: .connector))
        XCTAssertTrue(ConversationEngine.readsOnly(call("delegate", #"{"function":"research","task":"Find it"}"#), family: .delegate))
        XCTAssertFalse(ConversationEngine.readsOnly(call("delegate", #"{"function":"write","task":"Write it"}"#), family: .delegate), "write's ready role writes files")
        XCTAssertFalse(ConversationEngine.readsOnly(call("delegate", #"{"function":"research","task":"Find it","tools":["files"]}"#), family: .delegate))
        XCTAssertFalse(ConversationEngine.readsOnly(call("helper_save", #"{"function":"research","reason":"r"}"#), family: .delegate))
        XCTAssertFalse(ConversationEngine.readsOnly(call("browser_look", #"{}"#), family: .browser), "there is one browser")
        XCTAssertFalse(ConversationEngine.readsOnly(call("chat_read_file", #"{}"#), family: nil))
    }

    /// Counts calls in flight, to see that two specialists overlap.
    private actor InFlight {
        var now = 0
        var most = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1 }
    }

    func testTwoReadOnlySpecialistsWorkAtTheSameTime() async throws {
        let inFlight = InFlight()
        let (engine, conversations) = try await makeEngine { [self] _, _, _, system, messages, _ in
            for name in ["researchAda", "priceCheckAda"] where system.contains("You are \(name)") {
                await inFlight.enter()
                try await Task.sleep(nanoseconds: 150_000_000)
                await inFlight.leave()
                return reply("RESULT: \(name) found it.\nFILES: none\nEVIDENCE: a source\nUNSURE: none")
            }
            if system.contains("Summarize only durable") || system.contains("coverage index") { return reply("{}") }
            let results = messages.filter { $0.role == "tool" }.compactMap(\.content)
            if results.isEmpty {
                return calling([
                    call("delegate", #"{"function":"research","task":"Find the launch date"}"#),
                    call("delegate", #"{"function":"price check","task":"Find the price"}"#),
                ])
            }
            XCTAssertEqual(results.count, 2)
            XCTAssertTrue(results[0].contains("researchAda found it."), "results keep the order of the calls")
            XCTAssertTrue(results[1].contains("priceCheckAda found it."))
            return reply("Launched in May, costs 10 euros.")
        }
        let conversation = try await conversations.create(ownerID: "owner")
        _ = try await engine.send(conversationID: conversation.id, ownerID: "owner", text: "When did it launch and what does it cost?", launchedBy: "Owner", language: "en")
        let result = try await finished(conversations, id: conversation.id)
        let answer = try XCTUnwrap(result.messages.last)
        XCTAssertEqual(answer.text, "Launched in May, costs 10 euros.")
        let most = await inFlight.most
        XCTAssertEqual(most, 2, "both specialists ran at once")
        XCTAssertEqual(Set(answer.activity.filter { $0.teamName == HelperTools.activityLabel }.map(\.agentName)), ["researchAda", "priceCheckAda"])
        // Each specialist had its own step, and every step is settled.
        XCTAssertEqual(answer.steps.filter { $0.label.hasPrefix("researchAda") || $0.label.hasPrefix("priceCheckAda") }.count, 2, answer.steps.map(\.label).description)
        XCTAssertTrue(answer.steps.allSatisfy { $0.state == "done" }, answer.steps.map(\.state).description)
        await engine.shutdown()
    }

    func testAReadAfterAWriteStillSeesIt() async throws {
        let (engine, conversations) = try await makeEngine { [self] _, _, _, system, messages, _ in
            if system.contains("Summarize only durable") || system.contains("coverage index") { return reply("{}") }
            let results = messages.filter { $0.role == "tool" }.compactMap(\.content)
            if results.isEmpty {
                return calling([
                    call("chat_read_file", #"{"path":"missing.md"}"#),
                    call("chat_write_file", #"{"path":"note.md","content":"hello from the write"}"#),
                    call("chat_read_file", #"{"path":"note.md"}"#),
                    call("chat_read_file", #"{"path":"note.md"}"#),
                ])
            }
            XCTAssertEqual(results.count, 4)
            XCTAssertTrue(results[2].contains("hello from the write"), results[2])
            XCTAssertTrue(results[3].contains("hello from the write"), results[3])
            return reply("Done.")
        }
        let conversation = try await conversations.create(ownerID: "owner")
        _ = try await engine.send(conversationID: conversation.id, ownerID: "owner", text: "Write a note and read it back", launchedBy: "Owner", language: "en")
        let result = try await finished(conversations, id: conversation.id)
        XCTAssertEqual(result.messages.last?.text, "Done.")
        await engine.shutdown()
    }
}
