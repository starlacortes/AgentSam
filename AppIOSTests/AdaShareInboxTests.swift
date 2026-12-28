import XCTest
@testable import AgentSamiOS

final class AdaShareInboxTests: XCTestCase {
    private var root: URL!
    private var inbox: AdaShareInbox!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ada-inbox-\(UUID().uuidString)", isDirectory: true)
        inbox = AdaShareInbox(folder: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testAShareIsOnlyVisibleOnceFinished() throws {
        let id = UUID().uuidString
        let folder = try inbox.begin(id: id)
        let file = try inbox.add(data: Data("hello".utf8), name: "Notes.txt", type: "text/plain", to: folder, index: 0)
        XCTAssertTrue(inbox.pending().isEmpty)

        try inbox.finish(.init(id: id, created: Date(), text: "", files: [file]), in: folder)
        let shares = inbox.pending()
        XCTAssertEqual(shares.map(\.id), [id])
        XCTAssertEqual(shares.first?.files.first?.name, "Notes.txt")
        let url = try XCTUnwrap(inbox.url(of: file, in: shares[0]))
        XCTAssertEqual(try Data(contentsOf: url), Data("hello".utf8))

        inbox.remove(id: id)
        XCTAssertTrue(inbox.pending().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testOldSharesAreDropped() throws {
        let id = UUID().uuidString
        let folder = try inbox.begin(id: id)
        try inbox.finish(.init(id: id, created: Date().addingTimeInterval(-AdaShareInbox.maxAge - 60), text: "old", files: []), in: folder)
        XCTAssertTrue(inbox.pending().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testOrderIsOldestFirst() throws {
        let first = UUID().uuidString, second = UUID().uuidString
        try inbox.finish(.init(id: second, created: Date(), text: "b", files: []), in: inbox.begin(id: second))
        try inbox.finish(.init(id: first, created: Date().addingTimeInterval(-30), text: "a", files: []), in: inbox.begin(id: first))
        XCTAssertEqual(inbox.pending().map(\.text), ["a", "b"])
    }

    func testRefusesPathsOutsideTheInbox() throws {
        XCTAssertFalse(AdaShareInbox.isValidID("../etc"))
        XCTAssertFalse(AdaShareInbox.isValidID(""))
        let share = AdaShareInbox.Share(id: UUID().uuidString, created: Date(), text: "", files: [])
        XCTAssertNil(inbox.url(of: .init(name: "x", type: "", stored: "../../secret"), in: share))
        XCTAssertNil(inbox.url(of: .init(name: "x", type: "", stored: "share.json"), in: share))
        // A manifest whose ID doesn't match its folder is ignored.
        let id = UUID().uuidString
        try inbox.finish(.init(id: UUID().uuidString, created: Date(), text: "x", files: []), in: inbox.begin(id: id))
        XCTAssertTrue(inbox.pending().isEmpty)
    }

    func testSafeNames() {
        XCTAssertEqual(AdaShareInbox.safeName("Report: Q3.pdf"), "Report- Q3.pdf")
        XCTAssertEqual(AdaShareInbox.safeName("/tmp/a/b.png"), "b.png")
        XCTAssertEqual(AdaShareInbox.safeName(".."), "file")
        XCTAssertEqual(AdaShareInbox.safeName(".hidden"), "file")
        XCTAssertEqual(AdaShareInbox.safeName("   "), "file")
    }

    func testJoinTextSkipsBlanksAndRepeats() {
        XCTAssertEqual(AdaShareInbox.joinText(["https://a.example", " ", "https://a.example", "Look at this"]), "https://a.example\n\nLook at this")
        XCTAssertEqual(AdaShareInbox.joinText([]), "")
    }
}
