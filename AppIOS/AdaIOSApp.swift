import SwiftUI

@main
struct AdaIOSApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(AdaTheme.accent)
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
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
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
