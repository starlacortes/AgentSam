import XCTest
@testable import AgentSamiOS

/// Siri shortcuts, the widget's snapshot and the links widgets and controls open.
@MainActor
final class WidgetsAndShortcutsTests: XCTestCase {
    private func store() -> AdaWidgetStore {
        AdaWidgetStore(defaults: UserDefaults(suiteName: "WidgetTests-\(UUID().uuidString)")!)
    }

    private func approval(_ title: String, created: TimeInterval, expires: TimeInterval = 3_600, now: Date) -> AdaWidgetSnapshot.Approval {
        .init(id: UUID(), conversationID: UUID(), title: title, createdAt: now.addingTimeInterval(created), expiresAt: now.addingTimeInterval(expires))
    }

    // MARK: Links

    func testAskAndChatLinksRoundTrip() throws {
        let question = "What's on my calendar tomorrow & who's coming?"
        XCTAssertEqual(AdaLaunchRoute(url: AdaLinks.ask(question)), .ask(question))
        let id = UUID()
        XCTAssertEqual(AdaLaunchRoute(url: AdaLinks.chat(id)), .conversation(id))
        XCTAssertEqual(AdaLinks.chat(id).absoluteString, "ada-share://chat/\(id.uuidString)")
        XCTAssertEqual(AdaLaunchRoute(url: AdaLinks.voice), .voice)
        XCTAssertEqual(AdaLaunchRoute(url: AdaLinks.newChat), .newChat)
    }

    func testOddLinksAreSafe() throws {
        XCTAssertEqual(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://ask?q=%20%20"))), .newChat, "A blank question opens a new chat")
        XCTAssertEqual(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://ask"))), .newChat)
        XCTAssertNil(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://chat/not-a-chat"))))
        XCTAssertNil(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://chat"))))
        let long = String(repeating: "a", count: 5_000)
        guard case .ask(let kept)? = AdaLaunchRoute(url: AdaLinks.ask(long)) else { return XCTFail("Expected a question") }
        XCTAssertEqual(kept.count, AdaLaunchRoute.maxQuestionLength)
    }

    // MARK: Snapshot

    func testSnapshotKeepsNewestFiveAndDropsExpired() {
        let now = Date()
        let items = (0..<7).map { approval("A\($0)", created: TimeInterval(-$0 * 60), now: now) }
        let snapshot = AdaWidgetSnapshot(signedIn: true, approvals: items.reversed(), updatedAt: now)
        XCTAssertEqual(snapshot.approvals.map(\.title), ["A0", "A1", "A2", "A3", "A4"])
        XCTAssertEqual(snapshot.waitingCount, 7)

        let soon = approval("Soon", created: 0, expires: 30, now: now)
        let later = approval("Later", created: -10, expires: 600, now: now)
        let mixed = AdaWidgetSnapshot(signedIn: true, approvals: [soon, later], updatedAt: now)
        XCTAssertEqual(mixed.nextChange(after: now), soon.expiresAt)
        let afterSoon = now.addingTimeInterval(60)
        XCTAssertEqual(mixed.waiting(at: afterSoon).map(\.title), ["Later"])
        XCTAssertEqual(mixed.waitingCount(at: afterSoon), 1)
        XCTAssertEqual(mixed.nextChange(after: afterSoon), later.expiresAt)
    }

    func testStoreSaysWhenTheWidgetNeedsRedrawing() {
        let store = store()
        let now = Date()
        let one = AdaWidgetSnapshot(signedIn: true, approvals: [approval("Send it?", created: 0, now: now)], updatedAt: now)
        XCTAssertTrue(store.write(one))
        var same = one
        same.updatedAt = now.addingTimeInterval(30)
        XCTAssertFalse(store.write(same), "Only the time changed")
        XCTAssertTrue(store.write(.signedOut))
        XCTAssertEqual(store.readSnapshot()?.signedIn, false)
    }

    func testControlLinksAreTakenOnceAndGoStale() {
        let store = store()
        let now = Date()
        store.leaveLink(AdaLinks.voice, at: now)
        XCTAssertEqual(store.takeLink(now: now.addingTimeInterval(2)), AdaLinks.voice)
        XCTAssertNil(store.takeLink(now: now.addingTimeInterval(3)), "Taken once")
        store.leaveLink(AdaLinks.voice, at: now)
        XCTAssertNil(store.takeLink(now: now.addingTimeInterval(120)), "A tap long ago doesn't start voice later")
    }

    // MARK: Siri

    func testIntentsInsideTheAppGoToTheRouter() {
        var opened: [URL] = []
        let saved = AdaIntentHandoff.handler
        AdaIntentHandoff.handler = { opened.append($0) }
        defer { AdaIntentHandoff.handler = saved }
        AdaIntentHandoff.open(AdaLinks.voice)
        XCTAssertEqual(opened, [AdaLinks.voice])
    }

    func testWhatsWaitingSentence() {
        let now = Date()
        func action(_ title: String, _ age: TimeInterval) -> ActionRequest {
            ActionRequest(id: UUID(), conversationID: UUID(), kind: "connectorWrite", title: title, detail: "", toolName: "gmail_send", status: .pending, createdAt: now.addingTimeInterval(-age), expiresAt: now.addingTimeInterval(600), result: nil, automatic: nil)
        }
        let english = Locale(identifier: "en")
        XCTAssertEqual(WhatsWaitingIntent.spoken([], locale: english), "Nothing is waiting for your approval.")
        XCTAssertEqual(WhatsWaitingIntent.spoken([action("Send the invoice?", 5)], locale: english), "One approval is waiting: Send the invoice?")
        XCTAssertEqual(
            WhatsWaitingIntent.spoken([action("Older", 50), action("Delete notes.txt?", 5)], locale: english),
            "2 approvals are waiting. The newest: Delete notes.txt?"
        )
    }

    func testSpanishCatalogsCoverWidgetsAndShortcuts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["AppLaunchShared/Launch.xcstrings", "AppWidgets/Localizable.xcstrings", "AppIOS/Resources/AppShortcuts.xcstrings"] {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(path))) as? [String: Any]
            let strings = try XCTUnwrap(json?["strings"] as? [String: Any], path)
            XCTAssertFalse(strings.isEmpty, path)
            for (key, entry) in strings {
                let es = (((entry as? [String: Any])?["localizations"] as? [String: Any])?["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
                let value = try XCTUnwrap(es?["value"] as? String, "\(path): no Spanish for \(key)")
                XCTAssertEqual(value.components(separatedBy: "%").count, key.components(separatedBy: "%").count, "\(path): placeholders differ for \(key)")
                XCTAssertEqual(value.contains("${applicationName}"), key.contains("${applicationName}"), "\(path): \(key)")
            }
        }
    }
}
