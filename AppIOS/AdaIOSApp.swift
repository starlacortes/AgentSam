import SwiftUI

@main
struct AdaIOSApp: App {
    /// Hands Apple's notification token to Ada and sets up Approve / Deny on notifications.
    @UIApplicationDelegateAdaptor(AdaAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var network = NetworkMonitor()

    init() {
        AdaAppearance.apply()
        // A Live Activity from an earlier launch has nothing updating it anymore.
        LiveActivityController.shared.endLeftovers()
        // Siri, Shortcuts, the Action button and Control Center controls open Ada through the same router as links.
        AdaIntentHandoff.handler = { url in
            if let route = AdaLaunchRoute(url: url) { AdaLaunchRouter.shared.request(route) }
        }
        #if DEBUG
        // UI tests start every launch signed out, since a token saved by an earlier test
        // points at a fixture server that has already closed.
        if ProcessInfo.processInfo.arguments.contains("-AdaResetConnection") {
            try? KeychainTokenStore().removeToken()
            UserDefaultsServerURLStore().saveServerURL("")
            // Tests open the chat list unless they test the first-launch choice itself.
            if ProcessInfo.processInfo.arguments.contains("-AdaAskStartScreen") {
                StartScreenStore().reset()
            } else {
                StartScreenStore().save(.chats)
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(network)
                .tint(AdaTheme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.state {
            case .restoring:
                VStack(spacing: 16) {
                    AdaBrand(compact: true)
                    ProgressView("Reconnecting to Ada…")
                        .foregroundStyle(AdaTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AdaTheme.background)
            case .connected(let me):
                if let client = model.makeAPIClient() {
                    ConversationListView(me: me, client: client)
                } else {
                    ConnectView()
                }
            case .unreachable(let message):
                UnreachableView(message: message)
            case .disconnected, .validating, .failed:
                ConnectView()
            }
        }
        .sensoryFeedback(trigger: model.state) { old, new in
            if case .connected = new, old == .validating { return .success }
            return nil
        }
        .task {
            AdaLaunchRouter.installQuickActions()
            // Shares first, so a share that opened the app wins over the start screen.
            model.checkForShares()
            takeLinkFromExtension()
            await model.restore()
        }
        // The share extension opens Ada with ada-share://share after saving what was shared;
        // ada-share://voice and ada-share://new open voice chat or a new chat.
        .onOpenURL { url in
            if let route = AdaLaunchRoute(url: url) {
                AdaLaunchRouter.shared.request(route)
            } else {
                model.checkForShares()
            }
        }
        // Signed in: keep this iPhone's notification address current with Ada.
        .onChange(of: model.state, initial: true) { _, state in
            guard case .connected = state, let api = model.makeAPIClient() as? any AdaPushAPI else { return }
            PushNotifications.shared.connected(api: api)
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app: bring the widget up to date with any approvals answered here.
            if phase == .background { refreshWidgets() }
            guard phase == .active else { return }
            model.checkForShares()
            PushNotifications.shared.clearExpiredApprovals()
            takeLinkFromExtension()
            if case .unreachable = model.state { Task { await model.retryRestore() } }
            refreshWidgets()
        }
        .onChange(of: model.state) { _, state in
            if case .disconnected = state, !model.hasSavedToken { AdaWidgetSync.signedOut() }
        }
        // Back online after a launch that couldn't reach Ada: try the saved connection again.
        .onChange(of: network.isOnline) { _, online in
            guard online, case .unreachable = model.state else { return }
            Task { await model.retryRestore() }
        }
    }
}

extension RootView {
    /// A Control Center control or the Action button can run in the widget extension, which leaves its link
    /// in the App Group for the app to open.
    fileprivate func takeLinkFromExtension() {
        guard let url = AdaWidgetSync.store?.takeLink(), let route = AdaLaunchRoute(url: url) else { return }
        AdaLaunchRouter.shared.request(route)
    }

    fileprivate func refreshWidgets() {
        guard case .connected = model.state, let client = model.makeAPIClient() else { return }
        Task { await AdaWidgetSync.refresh(using: client) }
    }
}

/// Shown when the saved connection couldn't reach Ada at launch. The token stays saved, so Try again is all it takes.
struct UnreachableView: View {
    @Environment(AppModel.self) private var model
    @Environment(NetworkMonitor.self) private var network
    let message: String

    var body: some View {
        VStack(spacing: 22) {
            AdaBrand(compact: true)
            VStack(spacing: 8) {
                Text(network.isOnline ? "Can't reach Ada" : "You're offline")
                    .font(AdaFont.title2)
                    .foregroundStyle(AdaTheme.bright)
                Text(network.isOnline
                     ? message
                     : String(localized: "Ada will reconnect as soon as this iPhone is back online. You're still signed in."))
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 12) {
                Button {
                    Task { await model.retryRestore() }
                } label: {
                    Text("Try again").frame(maxWidth: .infinity)
                }
                .buttonStyle(AdaPrimaryButtonStyle())
                .accessibilityIdentifier("connection.retry")

                Button("Change server or token") { model.editConnection() }
                    .buttonStyle(AdaSecondaryButtonStyle())
                    .accessibilityIdentifier("connection.edit")
            }
        }
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AdaTheme.background)
    }
}

/// UIKit appearance for the parts SwiftUI doesn't style directly: navigation bar colors and title fonts.
enum AdaAppearance {
    @MainActor
    static func apply() {
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = UIColor(AdaTheme.background)
        bar.shadowColor = UIColor(AdaTheme.line)
        let bright = UIColor(AdaTheme.bright)
        bar.titleTextAttributes = [
            .foregroundColor: bright,
            .font: scaled("AvenirNext-DemiBold", size: 17, style: .headline),
        ]
        bar.largeTitleTextAttributes = [
            .foregroundColor: bright,
            .font: scaled("AvenirNext-Bold", size: 32, style: .largeTitle),
        ]
        let proxy = UINavigationBar.appearance()
        if #available(iOS 26, *), !UIAccessibility.isReduceTransparencyEnabled {
            // Liquid Glass: no solid bar. Toolbar buttons sit on glass and the system scroll edge
            // effect fades the content under the bar, so it stays readable without a fill.
            let glass = bar.copy()
            glass.configureWithTransparentBackground()
            glass.titleTextAttributes = bar.titleTextAttributes
            glass.largeTitleTextAttributes = bar.largeTitleTextAttributes
            proxy.standardAppearance = glass
            proxy.compactAppearance = glass
            proxy.scrollEdgeAppearance = glass
            return
        }
        proxy.standardAppearance = bar
        proxy.compactAppearance = bar
        let edge = bar.copy()
        edge.configureWithTransparentBackground()
        edge.titleTextAttributes = bar.titleTextAttributes
        edge.largeTitleTextAttributes = bar.largeTitleTextAttributes
        proxy.scrollEdgeAppearance = edge
    }

    private static func scaled(_ name: String, size: CGFloat, style: UIFont.TextStyle) -> UIFont {
        let base = UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: .semibold)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }
}
