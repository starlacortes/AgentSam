import XCTest
@testable import AgentSamiOS

/// Talk to Ada and the start screen: links, quick actions, and what the first launch does.
@MainActor
final class LaunchTests: XCTestCase {
    private func store() -> StartScreenStore {
        StartScreenStore(defaults: UserDefaults(suiteName: "LaunchTests-\(UUID().uuidString)")!)
    }

    func testLinksOpenVoiceOrANewChat() throws {
        XCTAssertEqual(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://voice"))), .voice)
        XCTAssertEqual(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://new"))), .newChat)
        XCTAssertNil(AdaLaunchRoute(url: try XCTUnwrap(URL(string: "ada-share://share"))), "Shares aren't routes")
        XCTAssertEqual(AdaLaunchRoute.voice.url()?.absoluteString, "ada-share://voice")
        XCTAssertEqual(AdaLaunchRoute.newChat.url().flatMap(AdaLaunchRoute.init(url:)), .newChat)
    }

    func testQuickActionsMapToRoutes() {
        XCTAssertEqual(AdaLaunchRouter.route(forShortcut: AdaLaunchRouter.voiceShortcut), .voice)
        XCTAssertEqual(AdaLaunchRouter.route(forShortcut: AdaLaunchRouter.newChatShortcut), .newChat)
        XCTAssertNil(AdaLaunchRouter.route(forShortcut: "something.else"))
    }

    func testFirstLaunchAsksAndDefaultsToVoice() {
        let router = AdaLaunchRouter(store: store())
        XCTAssertEqual(router.startScreen, .voice)
        router.connected(hasIncomingShare: false)
        XCTAssertTrue(router.asksForStartScreen)
        XCTAssertNil(router.pending, "Nothing opens until they pick")

        router.choose(.newChat)
        XCTAssertFalse(router.asksForStartScreen)
        XCTAssertEqual(router.startScreen, .newChat)
    }

    func testLaterLaunchesOpenTheChosenScreenWithoutAnimation() {
        let saved = store()
        saved.save(.voice)
        let router = AdaLaunchRouter(store: saved)
        router.connected(hasIncomingShare: false)
        XCTAssertFalse(router.asksForStartScreen)
        XCTAssertEqual(router.pending, .voice)
        XCTAssertTrue(router.pendingIsLaunch)
        XCTAssertEqual(router.take(), .voice)
        XCTAssertNil(router.pending)
        XCTAssertFalse(router.pendingIsLaunch)

        // Only once per launch: signing out and back in doesn't open it again.
        router.connected(hasIncomingShare: false)
        XCTAssertNil(router.pending)
    }

    func testChatsStartScreenOpensNothing() {
        let saved = store()
        saved.save(.chats)
        let router = AdaLaunchRouter(store: saved)
        router.connected(hasIncomingShare: false)
        XCTAssertNil(router.pending)
        XCTAssertFalse(router.asksForStartScreen)
    }

    func testAQuickActionOrShareWinsOverTheStartScreen() {
        let saved = store()
        saved.save(.voice)
        let quick = AdaLaunchRouter(store: saved)
        quick.request(.newChat)
        quick.connected(hasIncomingShare: false)
        XCTAssertEqual(quick.pending, .newChat)
        XCTAssertFalse(quick.pendingIsLaunch)

        let shared = AdaLaunchRouter(store: store())
        shared.connected(hasIncomingShare: true)
        XCTAssertNil(shared.pending)
        XCTAssertFalse(shared.asksForStartScreen, "A share opens first; the choice waits for the next launch")
    }

    func testStartScreenWordsHaveSpanish() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanish.localizedString(forKey: "Voice chat", value: nil, table: nil), "Chat de voz")
        XCTAssertEqual(spanish.localizedString(forKey: "How should Ada open?", value: nil, table: nil), "¿Cómo quieres que se abra Ada?")
    }
}
