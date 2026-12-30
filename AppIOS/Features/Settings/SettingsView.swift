import SwiftUI

/// Screens inside Settings.
enum SettingsRoute: Hashable {
    case connections
    case connector(String)
}

/// Account menu → Settings: the web app's Settings sections that make sense on a phone.
struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()
    @State private var connections: ConnectionsModel?

    let me: Me
    let client: any AdaAPIClientProtocol

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(me.name)
                            .font(AdaFont.title2)
                            .foregroundStyle(AdaTheme.bright)
                        Text(me.role.displayName)
                            .font(.subheadline)
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                }

                Section {
                    if connections != nil {
                        NavigationLink(value: SettingsRoute.connections) {
                            row(settingsText("Connections"), detail: settingsText("Gmail, GitHub, Google Ads and the web"), systemImage: "powerplug")
                        }
                        .accessibilityIdentifier("settings.connections")
                    }
                }
                .listRowBackground(AdaTheme.panel)
                .listRowSeparatorTint(AdaTheme.line)
            }
            .listSectionSpacing(20)
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
            .navigationTitle(Text(settingsText("Settings")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(settingsText("Done")) { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .connections:
                    if let connections { ConnectionsView(model: connections) }
                case .connector(let id):
                    if let connections { ConnectorDetailView(model: connections, connectorID: id) }
                }
            }
        }
        .tint(AdaTheme.accent)
        .presentationDragIndicator(.visible)
        .presentationBackground(AdaTheme.background)
        .accessibilityIdentifier("settings.screen")
        .onAppear {
            guard connections == nil, let api = client as? any AdaConnectionsAPI else { return }
            connections = ConnectionsModel(api: api, canEdit: me.role == .admin, authenticationFailed: { appModel.authenticationFailed() })
        }
    }

    private func row(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: 14) {
            SettingsRowIcon(systemImage: systemImage)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(AdaTheme.ink)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
    }
}
