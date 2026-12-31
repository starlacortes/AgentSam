import SwiftUI

/// Screens inside the chat list's navigation stack.
enum AutomationRoute: Hashable {
    case list
    case detail(UUID)
}

extension View {
    /// Adds the Automations screens to the chat list's navigation stack. The way in is a row beside
    /// Archived chats and an item in the account menu, not a toolbar button, so the opening screen stays calm.
    /// Opening a chat from an automation pushes the chat list's own chat screen.
    func automationsScreens(model: AutomationsModel?) -> some View {
        navigationDestination(for: AutomationRoute.self) { route in
            if let model {
                switch route {
                case .list: AutomationsListView(model: model)
                case .detail(let id): AutomationDetailView(model: model, automationID: id)
                }
            }
        }
    }
}

/// The Automations row in the chat list's places, with how many runs wait for an approval.
struct AutomationsPlaceRow: View {
    let model: AutomationsModel

    var body: some View {
        NavigationLink(value: AutomationRoute.list) {
            Label {
                HStack {
                    Text("Automations")
                        .foregroundStyle(AdaTheme.ink)
                    Spacer()
                    if model.waitingApprovals > 0 {
                        Text("\(model.waitingApprovals) waiting")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(AdaTheme.gold2)
                    } else if model.anyRunning {
                        Text("Running")
                            .font(.subheadline)
                            .foregroundStyle(AdaTheme.dim)
                    }
                }
            } icon: {
                Image(systemName: "clock.arrow.2.circlepath")
                    .foregroundStyle(AdaTheme.gold2)
            }
        }
        .accessibilityValue(model.waitingApprovals > 0
            ? Text("\(model.waitingApprovals) waiting for your approval")
            : (model.anyRunning ? Text("Running") : Text(verbatim: "")))
    }
}
