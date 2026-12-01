import XCTest
@testable import AgentSamCore

final class ChatRecallTests: XCTestCase {
    private func chat(_ count: Int) -> [ConversationMessage] {
        (0..<count).map { ConversationMessage(role: $0 % 2 == 0 ? .user : .assistant, text: "m\($0)") }
    }

    func testNothingToSummarizeWhileEverythingFits() {
        XCTAssertNil(ChatRecall.pendingSummary(history: chat(49)))
        XCTAssertNil(ChatRecall.earlierSummary(history: chat(49)))
    }

    func testSummaryFollowsTheWindowInBlocks() {
        var history = chat(50)
        // 10 messages left the window: summarize them and keep it on the last one.
        let first = try! XCTUnwrap(ChatRecall.pendingSummary(history: history))
        XCTAssertNil(first.previous)
        XCTAssertEqual(first.messages.map(\.text), (0..<10).map { "m\($0)" })
        XCTAssertEqual(first.target, history[9].id)
        history[9].earlierSummary = "S1"
        XCTAssertNil(ChatRecall.pendingSummary(history: history))
        XCTAssertEqual(ChatRecall.earlierSummary(history: history), "S1")

        // The next block builds on the summary so far and covers only the new messages.
        history += chat(10).map { ConversationMessage(role: $0.role, text: "n" + $0.text) }
        let second = try! XCTUnwrap(ChatRecall.pendingSummary(history: history))
        XCTAssertEqual(second.previous, "S1")
        XCTAssertEqual(second.messages.count, 10)
        XCTAssertEqual(second.messages.first?.text, "m10")
        XCTAssertEqual(second.target, history[19].id)
        // Until it is written, the older summary still stands in.
        XCTAssertEqual(ChatRecall.earlierSummary(history: history), "S1")
    }

    func testChatTurnsCarryTheSummaryAndFindings() {
        var history = chat(51)
        history[9].earlierSummary = "They planned the spring newsletter."
        history[11].findings = "- 42 subscribers in list.csv"
        let turns = ConversationEngine.chatTurns(from: history)
        XCTAssertTrue(turns[0].content?.hasPrefix("<earlier_in_this_chat>") == true)
        XCTAssertTrue(turns[0].content?.contains("They planned the spring newsletter.") == true)
        XCTAssertTrue(turns[0].content?.hasSuffix("m10") == true)
        XCTAssertTrue(turns[1].content?.contains("[What those tools found:\n- 42 subscribers in list.csv]") == true)
        // A short chat carries neither.
        XCTAssertFalse(ConversationEngine.chatTurns(from: chat(5)).contains { $0.content?.contains("earlier_in_this_chat") == true })
    }

    func testFindingsAreCleaned() {
        XCTAssertNil(ChatRecall.cleanFindings("NONE"))
        XCTAssertNil(ChatRecall.cleanFindings(" none. "))
        XCTAssertNil(ChatRecall.cleanFindings(nil))
        XCTAssertEqual(ChatRecall.cleanFindings("- a\n- b"), "- a\n- b")
        let long = (0..<200).map { "- finding \($0)" }.joined(separator: "\n")
        XCTAssertLessThanOrEqual(ChatRecall.cleanFindings(long)?.count ?? 0, ChatRecall.findingsLimit + 4)
    }

    func testTranscriptKeepsTheNewestEntries() {
        let entry = ChatRecall.transcriptEntry(tool: "read", arguments: "{}", result: String(repeating: "r", count: 10_000), succeeded: true)
        XCTAssertTrue(entry.hasSuffix("…[cut]"))
        let transcript = ChatRecall.transcript((0..<30).map { "entry \($0) " + entry })
        XCTAssertLessThanOrEqual(transcript.count, ChatRecall.transcriptLimit)
        XCTAssertTrue(transcript.contains("entry 29"))
        XCTAssertFalse(transcript.contains("entry 0 "))
    }
}
