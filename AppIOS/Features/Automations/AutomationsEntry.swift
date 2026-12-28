import SwiftUI

/// Screens inside the chat list's navigation stack.
enum AutomationRoute: Hashable {
    case list
    case detail(UUID)
}

extension View {
    /// Adds the Automations button to the chat list's toolbar and its screens to the navigation stack.
    /// Opening a chat from an automation pushes the chat list's own chat screen.
    func automationsEntry(client: any AdaAPIClientProtocol) -> some View {
        modifier(AutomationsEntry(client: client))
    }
}

private struct AutomationsEntry: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(NetworkMonitor.self) private var network
    @State private var model: AutomationsModel?
    let client: any AdaAPIClientProtocol

    func body(content: Content) -> some View {
        content
            .toolbar {
                if model != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: AutomationRoute.list) {
                            AutomationsToolbarIcon(waiting: model?.waitingApprovals ?? 0, running: model?.anyRunning ?? false)
                        }
                        .accessibilityIdentifier("conversations.automations")
                    }
                }
            }
            .navigationDestination(for: AutomationRoute.self) { route in
                if let model {
                    switch route {
                    case .list: AutomationsListView(model: model)
                    case .detail(let id): AutomationDetailView(model: model, automationID: id)
                    }
                }
            }
            .task {
                guard model == nil, let api = client as? any AdaAutomationsAPI else { return }
                let made = AutomationsModel(api: api, authenticationFailed: { appModel.authenticationFailed() })
                model = made
                // A quiet look, so the button can show a dot when a run waits for an approval.
                await made.refresh(quiet: true)
            }
            .onChange(of: network.isOnline) { _, online in
                if online, let model { Task { await model.refresh(quiet: true) } }
            }
    }
}

/// The toolbar symbol, with a gold dot while an automatic run waits for an approval.
private struct AutomationsToolbarIcon: View {
    let waiting: Int
    let running: Bool

    var body: some View {
        Image(systemName: "clock.arrow.2.circlepath")
            .overlay(alignment: .topTrailing) {
                if waiting > 0 {
                    Circle()
                        .fill(AdaTheme.gold2)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(AdaTheme.background, lineWidth: 1.5))
                        .offset(x: 4, y: -3)
                }
            }
            .accessibilityLabel(Text("Automations"))
            .accessibilityValue(waiting > 0
                ? Text("\(waiting) waiting for your approval")
                : (running ? Text("Running") : Text(verbatim: "")))
    }
}
