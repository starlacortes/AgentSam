import SwiftUI

@main
struct AdaIOSApp: App {
    @State private var model = AppModel()

    init() {
        AdaAppearance.apply()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(AdaTheme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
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
            case .disconnected, .validating, .failed:
                ConnectView()
            }
        }
        .task {
            await model.restore()
            model.checkForShares()
        }
        // The share extension opens Ada with ada-share://share after saving what was shared.
        .onOpenURL { _ in model.checkForShares() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.checkForShares() }
        }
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
