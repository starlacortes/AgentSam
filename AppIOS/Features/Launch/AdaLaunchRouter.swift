import Foundation
import Observation
import UIKit

/// What Ada opens to when the app starts. Chosen on first launch (voice by default), changeable in the account menu.
enum StartScreen: String, CaseIterable, Identifiable, Sendable {
    case voice
    case newChat
    case chats

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice: String(localized: "Voice chat")
        case .newChat: String(localized: "New chat")
        case .chats: String(localized: "Your chats")
        }
    }

    var detail: String {
        switch self {
        case .voice: String(localized: "Ada opens listening, ready to talk.")
        case .newChat: String(localized: "Ada opens a new chat, ready to type.")
        case .chats: String(localized: "Ada opens your list of chats.")
        }
    }

    var systemImage: String {
        switch self {
        case .voice: "waveform"
        case .newChat: "square.and.pencil"
        case .chats: "list.bullet"
        }
    }

    /// The route a cold launch takes; the chat list needs none.
    var route: AdaLaunchRoute? {
        switch self {
        case .voice: .voice
        case .newChat: .newChat
        case .chats: nil
        }
    }
}

/// Saves the start screen. Nothing is saved until the person picks one, so the first launch can ask.
struct StartScreenStore {
    static let key = "ada.startScreen"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// nil until chosen.
    var chosen: StartScreen? {
        defaults.string(forKey: Self.key).flatMap(StartScreen.init(rawValue:))
    }

    /// What a launch uses: the choice, or voice when nothing was chosen yet.
    var current: StartScreen { chosen ?? .voice }

    func save(_ screen: StartScreen) {
        defaults.set(screen.rawValue, forKey: Self.key)
    }

    func reset() {
        defaults.removeObject(forKey: Self.key)
    }
}

/// One place for "open Ada here": quick actions, links and the start screen all go through it, and the chat
/// list takes the route once it's on screen. Routes wait while Ada is still connecting.
@MainActor
@Observable
final class AdaLaunchRouter {
    static let shared = AdaLaunchRouter()

    /// The route waiting for the chat list to open it.
    private(set) var pending: AdaLaunchRoute?
    /// True when this launch should ask which start screen to use.
    private(set) var asksForStartScreen = false
    /// True when the pending route came from the app starting, so it opens without an animation.
    private(set) var pendingIsLaunch = false
    private var launchHandled = false
    private let store: StartScreenStore

    /// The saved start screen, or voice before one is chosen. Kept here so menus update when it changes.
    private(set) var startScreen: StartScreen

    init(store: StartScreenStore = StartScreenStore()) {
        self.store = store
        startScreen = store.current
    }

    /// `instant` opens it without the push animation, as on launch.
    func request(_ route: AdaLaunchRoute, instant: Bool = false) {
        pending = route
        pendingIsLaunch = instant
    }

    /// Hands the waiting route to the screen that opens it.
    func take() -> AdaLaunchRoute? {
        defer {
            pending = nil
            pendingIsLaunch = false
        }
        return pending
    }

    /// Called once Ada is connected. The first time per launch it opens the start screen, or asks for one on the
    /// very first launch. A quick action or a share that started the app wins over the start screen.
    func connected(hasIncomingShare: Bool) {
        guard !launchHandled else { return }
        launchHandled = true
        if pending != nil || hasIncomingShare { return }
        guard let chosen = store.chosen else {
            asksForStartScreen = true
            return
        }
        if let route = chosen.route {
            pending = route
            pendingIsLaunch = true
        }
    }

    /// The first-launch choice, or a change in the account menu. Saving never opens anything by itself.
    func choose(_ screen: StartScreen) {
        store.save(screen)
        startScreen = screen
        asksForStartScreen = false
    }

    // MARK: Home Screen quick actions

    static let voiceShortcut = "com.starlacortes.ada.voice"
    static let newChatShortcut = "com.starlacortes.ada.newChat"

    /// Touch and hold the app icon: Talk to Ada and New chat. Set from code so the titles follow the iPhone's language.
    static func installQuickActions() {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: voiceShortcut,
                localizedTitle: String(localized: "Talk to Ada"),
                localizedSubtitle: String(localized: "Start a voice chat"),
                icon: UIApplicationShortcutIcon(systemImageName: "waveform"),
                userInfo: nil
            ),
            UIApplicationShortcutItem(
                type: newChatShortcut,
                localizedTitle: String(localized: "New chat"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "square.and.pencil"),
                userInfo: nil
            ),
        ]
    }

    static func route(forShortcut type: String) -> AdaLaunchRoute? {
        switch type {
        case voiceShortcut: .voice
        case newChatShortcut: .newChat
        default: nil
        }
    }
}

/// Quick actions reach a scene delegate, not SwiftUI, so the app delegate (in PushNotifications.swift)
/// hands each scene this small delegate, which passes them to the router.
extension AdaAppDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = AdaSceneDelegate.self
        return configuration
    }
}

final class AdaSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// A quick action that started the app.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let item = connectionOptions.shortcutItem else { return }
        Self.handle(item)
    }

    /// A quick action while the app was already running.
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(Self.handle(shortcutItem))
    }

    @MainActor
    @discardableResult
    private static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let route = AdaLaunchRouter.route(forShortcut: item.type) else { return false }
        AdaLaunchRouter.shared.request(route)
        return true
    }
}
