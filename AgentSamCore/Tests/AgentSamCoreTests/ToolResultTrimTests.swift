import XCTest
@testable import AgentSamCore

final class ToolResultTrimTests: XCTestCase {
    func testOldRoundsAreTrimmedInBlocks() {
        XCTAssertEqual((0...7).map { ToolResultTrim.trimmedRounds(completed: $0) }, [0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(ToolResultTrim.trimmedRounds(completed: 8), 4)
        XCTAssertEqual(ToolResultTrim.trimmedRounds(completed: 11), 4)
        XCTAssertEqual(ToolResultTrim.trimmedRounds(completed: 12), 8)
        XCTAssertEqual(ToolResultTrim.trimmedRounds(completed: 20), 16)
    }

    func testTrimKeepsTheStartAndIsStable() {
        let long = String(repeating: "a", count: 10_000)
        let once = ToolResultTrim.trimmed(long)
        XCTAssertTrue(once.hasPrefix(String(repeating: "a", count: ToolResultTrim.keptCharacters)))
        XCTAssertTrue(once.contains("8500 more characters"))
        XCTAssertEqual(ToolResultTrim.trimmed(once), once, "trimming twice changes nothing, so earlier rounds keep their bytes")
        XCTAssertEqual(ToolResultTrim.trimmed("short"), "short")
    }

    func testApplyTouchesOnlyTheOldestToolResults() {
        let big = String(repeating: "x", count: 5_000)
        var messages: [APIMessage] = [.user("go")]
        var rounds: [[Int]] = []
        for round in 0..<9 {
            messages.append(APIMessage(role: "assistant", content: "round \(round)"))
            messages.append(.tool(id: "t\(round)", content: big, isError: false))
            rounds.append([messages.count - 1])
        }
        ToolResultTrim.apply(to: &messages, rounds: Array(rounds.prefix(7)))
        XCTAssertTrue(messages.allSatisfy { $0.role != "tool" || $0.content == big }, "nothing is trimmed before a full block is old")
        ToolResultTrim.apply(to: &messages, rounds: rounds.dropLast(1).map { $0 })
        for (index, round) in rounds.enumerated() {
            let content = messages[round[0]].content ?? ""
            XCTAssertEqual(content == big, index >= 4, "round \(index)")
        }
        XCTAssertEqual(messages[1].content, "round 0", "assistant turns are never touched")
    }
}
