import XCTest
@testable import AgentSamCore

final class ChatTurnsTests: XCTestCase {
    func testTurnsAlternateAndExcludeLatestUserMessage() {
        let history = [
            ConversationMessage(role: .user, text: "a"),
            ConversationMessage(role: .user, text: "b"),
            ConversationMessage(role: .assistant, text: "c"),
            ConversationMessage(role: .user, text: "latest"),
        ]
        let turns = ConversationEngine.chatTurns(from: history)
        XCTAssertEqual(turns.map(\.role), ["user", "assistant"])
        XCTAssertEqual(turns[0].content, "a\n\nb")
    }

    func testTurnsStartWithUserAndCapLength() {
        let history = [
            ConversationMessage(role: .assistant, text: "orphan"),
            ConversationMessage(role: .user, text: String(repeating: "x", count: 10_000)),
            ConversationMessage(role: .assistant, text: "ok"),
        ]
        let turns = ConversationEngine.chatTurns(from: history)
        XCTAssertEqual(turns.first?.role, "user")
        XCTAssertEqual(turns.first?.content?.count, 6_000)
    }

    /// Old history leaves in blocks of 10, so the first turn sent (and the cached prefix after it)
    /// stays the same for several turns instead of moving every turn.
    func testHistoryWindowMovesInBlocks() {
        let numbers = Array(0..<100)
        XCTAssertEqual(Array(ConversationEngine.historyWindow(numbers.prefix(40))), Array(0..<40))
        XCTAssertEqual(ConversationEngine.historyWindow(numbers.prefix(49)).first, 0)
        XCTAssertEqual(ConversationEngine.historyWindow(numbers.prefix(50)).first, 10)
        XCTAssertEqual(ConversationEngine.historyWindow(numbers.prefix(59)).first, 10)
        XCTAssertEqual(ConversationEngine.historyWindow(numbers.prefix(60)).first, 20)
        for count in 40...100 {
            let window = ConversationEngine.historyWindow(numbers.prefix(count))
            XCTAssertTrue((40...49).contains(window.count), "\(count) → \(window.count)")
        }

        func chat(_ count: Int) -> [ConversationMessage] {
            (0..<count).map { ConversationMessage(role: $0 % 2 == 0 ? .user : .assistant, text: "m\($0)") }
        }
        // Two more messages (one turn) keep the same start, so the earlier turns are the same bytes.
        let before = ConversationEngine.chatTurns(from: chat(45))
        let after = ConversationEngine.chatTurns(from: chat(47))
        XCTAssertEqual(before.first?.content, "m0")
        XCTAssertEqual(Array(after.prefix(before.count)).map(\.content), before.map(\.content))
    }
}
