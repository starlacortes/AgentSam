import XCTest
@testable import AgentSamCore

final class PersonProfileTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-profile-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSourceReadsTheClientsClaimAndFallsBackToSpoken() {
        XCTAssertEqual(MessageSource.parse(origin: nil, device: nil, spoken: false), MessageSource(channel: .typed))
        XCTAssertEqual(MessageSource.parse(origin: nil, device: "phone", spoken: true), MessageSource(channel: .voice, device: .phone))
        XCTAssertEqual(MessageSource.parse(origin: "SHARE", device: "desktop", spoken: false), MessageSource(channel: .share, device: .desktop))
        XCTAssertEqual(MessageSource.parse(origin: "carrier-pigeon", device: "toaster", spoken: false), MessageSource(channel: .typed))
        XCTAssertEqual(MessageSource.parse(origin: "typed", device: nil, spoken: true).channel, .voice)
    }

    func testAShareAndWhatsAppImplyDifferentDefaultsThanTyping() {
        let typed = MessageSource(channel: .typed, device: .desktop).promptText(language: "en")
        XCTAssertEqual(typed, "")
        let share = MessageSource(channel: .share, device: .phone).promptText(language: "en")
        XCTAssertTrue(share.contains("iPhone share sheet"))
        XCTAssertTrue(share.contains("Do not start long work on a bare share"))
        let whatsapp = MessageSource(channel: .whatsapp).promptText(language: "en")
        XCTAssertTrue(whatsapp.contains("WhatsApp"))
        XCTAssertTrue(whatsapp.contains("no tables"))
    }

    func testHabitsNeedEnoughMessagesAndAClearMajority() async throws {
        let store = PersonProfileStore(root: directory)
        for _ in 0..<4 { try await store.observe(ownerID: "ana", language: "es", source: MessageSource(channel: .voice, device: .phone)) }
        var profile = await store.profile(ownerID: "ana")
        XCTAssertNil(profile.usualLanguage, "four messages are not a habit yet")
        XCTAssertTrue(profile.learnedFacts.isEmpty)
        for _ in 0..<4 { try await store.observe(ownerID: "ana", language: "es", source: MessageSource(channel: .voice, device: .phone)) }
        profile = await store.profile(ownerID: "ana")
        XCTAssertEqual(profile.usualLanguage, .es)
        XCTAssertTrue(profile.mostlyVoice)
        XCTAssertTrue(profile.mostlyPhone)
        XCTAssertEqual(profile.learnedFacts, ["usually writes in Spanish", "mostly talks to Ada by voice", "mostly on a phone"])
        // A mixed history claims nothing.
        let mixed = PersonProfileStore(root: directory)
        for index in 0..<8 { try await mixed.observe(ownerID: "bo", language: index.isMultiple(of: 2) ? "en" : "es", source: MessageSource(channel: index.isMultiple(of: 2) ? .typed : .voice)) }
        let bo = await mixed.profile(ownerID: "bo")
        XCTAssertNil(bo.usualLanguage)
        XCTAssertFalse(bo.mostlyVoice)
    }

    func testTheOwnChoicesWinAndShapeThePrompt() async throws {
        let store = PersonProfileStore(root: directory)
        for _ in 0..<8 { try await store.observe(ownerID: "ana", language: "en", source: MessageSource(channel: .typed, device: .desktop)) }
        var profile = try await store.update(ownerID: "ana", length: .brief, approval: .light, language: .es)
        XCTAssertEqual(profile.usualLanguage, .es, "their choice beats what was learned")
        var text = profile.promptText(source: MessageSource(channel: .typed, device: .desktop))
        XCTAssertTrue(text.contains("Language: Spanish (their choice)"))
        XCTAssertTrue(text.contains("Reply length: brief"))
        XCTAssertTrue(text.contains("fewer questions"))
        XCTAssertTrue(text.contains("cannot be skipped"), "approval cards still apply")
        profile = try await store.update(ownerID: "ana", approval: .careful, clear: ["length", "language"])
        text = profile.promptText(source: MessageSource())
        XCTAssertFalse(text.contains("Reply length"))
        XCTAssertTrue(text.contains("asked more"))
        XCTAssertTrue(text.contains("Language: English"))
    }

    func testAnsweredQuestionsReplaceEachOtherAndCanBeRemovedOrForgotten() async throws {
        let store = PersonProfileStore(root: directory)
        try await store.recordAnswers(ownerID: "ana", items: [("Which city?", "Lisbon"), ("Budget?", "$40 a day")])
        try await store.recordAnswers(ownerID: "ana", items: [("which city?", "Madrid"), ("Password?", "my password is hunter2")])
        var profile = await store.profile(ownerID: "ana")
        XCTAssertEqual(profile.answered.count, 2, "same question replaced, secret refused")
        XCTAssertTrue(profile.answered.contains { $0.answer == "Madrid" })
        let text = profile.promptText(source: MessageSource())
        XCTAssertTrue(text.contains("don't ask these again"))
        XCTAssertTrue(text.contains("Budget? → $40 a day"))
        let forgotten = try await store.forget(ownerID: "ana", matching: "madrid")
        XCTAssertEqual(forgotten, 1)
        let remaining = await store.profile(ownerID: "ana")
        let id = try XCTUnwrap(remaining.answered.first?.id)
        profile = try await store.removeAnswer(ownerID: "ana", id: id)
        XCTAssertTrue(profile.answered.isEmpty)
    }

    func testEachPersonHasTheirOwnFileAndResetKeepsTheirChoices() async throws {
        let store = PersonProfileStore(root: directory)
        for _ in 0..<7 { try await store.observe(ownerID: "ana", language: "es", source: MessageSource(channel: .voice)) }
        _ = try await store.update(ownerID: "ana", length: .detailed)
        let other = await store.profile(ownerID: "bo")
        XCTAssertEqual(other, PersonProfile())
        let reset = try await store.resetLearned(ownerID: "ana")
        XCTAssertTrue(reset.learnedFacts.isEmpty)
        XCTAssertEqual(reset.length, .detailed)
    }

    func testAnOldAnswerStopsRidingAlong() {
        var profile = PersonProfile()
        let now = Date()
        profile.answered = [AnsweredItem(question: "Old?", answer: "yes", createdAt: now.addingTimeInterval(-200 * 86_400)), AnsweredItem(question: "New?", answer: "no", createdAt: now)]
        let text = profile.promptText(source: MessageSource(), now: now)
        XCTAssertTrue(text.contains("New? → no"))
        XCTAssertFalse(text.contains("Old?"))
    }

    // MARK: End to end

    private final class Turns: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ turn: String) { lock.withLock { items.append(turn) } }
        var all: [String] { lock.withLock { items } }
    }

    func testTheEngineLearnsFromMessagesAndTellsAdaWhereOneCameFrom() async throws {
        let deepseek = ProviderConfig(id: "deepseek", name: "DeepSeek", kind: .openAICompatible, baseURL: "https://api.deepseek.com/v1", models: ["deepseek-v4-pro"], defaultModel: "deepseek-v4-pro")
        let store = MissionStore(root: directory)
        await store.saveProviders([deepseek])
        let keys = FileKeyRing(url: directory.appendingPathComponent("keys.json"))
        try keys.set("test-key", for: deepseek.keyAccount)
        let conversations = ConversationStore(root: directory)
        let memory = WorkspaceMemoryStore(root: directory)
        let turns = Turns()
        let engine = ConversationEngine(store: store, conversations: conversations, memory: memory, keyRing: keys) { _, _, _, system, messages, _ in
            if system.contains("Summarize only durable") { return LLMReply(message: .assistant("## Notes"), inputTokens: 0, outputTokens: 0, model: "stub") }
            if isRecallCall(system) { return LLMReply(message: .assistant("NONE"), inputTokens: 0, outputTokens: 0, model: "stub") }
            if system.contains("coverage index and context digest") { return LLMReply(message: .assistant(#"{"covered": false}"#), inputTokens: 0, outputTokens: 0, model: "stub") }
            turns.add(messages.last?.content ?? "")
            return LLMReply(message: .assistant("Done."), inputTokens: 0, outputTokens: 0, model: "stub")
        }
        let chat = try await conversations.create(ownerID: "ana")
        _ = try await engine.send(conversationID: chat.id, ownerID: "ana", text: "https://example.com/article", launchedBy: "Ana", language: "es", source: MessageSource(channel: .share, device: .phone))
        for _ in 0..<250 where turns.all.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        let turn = try XCTUnwrap(turns.all.first)
        XCTAssertTrue(turn.contains("Where this message came from: This message came from the iPhone share sheet"), turn)
        let profile = await memory.profile.profile(ownerID: "ana")
        XCTAssertEqual(profile.observed.shared, 1)
        XCTAssertEqual(profile.observed.spanish, 1)
        XCTAssertEqual(profile.observed.phone, 1)
        let stranger = await memory.profile.profile(ownerID: "someone-else")
        XCTAssertEqual(stranger.observed.total, 0, "owner-scoped")

        // With memory off nothing is learned, but the message's origin still counts.
        _ = try await memory.setEnabled(ownerID: "ana", false)
        while await engine.isRunning(chat.id) { try await Task.sleep(nanoseconds: 20_000_000) }
        _ = try await engine.send(conversationID: chat.id, ownerID: "ana", text: "and this one", launchedBy: "Ana", language: "es", source: MessageSource(channel: .share))
        for _ in 0..<250 where turns.all.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(turns.all.last?.contains("iPhone share sheet") ?? false)
        let after = await memory.profile.profile(ownerID: "ana")
        XCTAssertEqual(after.observed.total, 1, "memory off: nothing more learned")
        await engine.shutdown()
    }
}
