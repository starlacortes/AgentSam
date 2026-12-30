import SwiftUI

/// Screens inside Settings.
enum SettingsRoute: Hashable {
    case connections
    case connector(String)
    case skills
    case skill(String)
    case helper(String)
    case memory
}

/// Account menu → Settings: the web app's Settings sections that make sense on a phone.
struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()
    @State private var connections: ConnectionsModel?
    @State private var skills: SkillsModel?
    @State private var memory: MemoryModel?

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
                    if skills != nil {
                        NavigationLink(value: SettingsRoute.skills) {
                            row(settingsText("Skills & specialists"), detail: settingsText("Routines Ada learned and the specialists she calls in"), systemImage: "sparkles")
                        }
                        .accessibilityIdentifier("settings.skills")
                    }
                    if memory != nil {
                        NavigationLink(value: SettingsRoute.memory) {
                            row(settingsText("Memory"), detail: settingsText("What Ada remembers about you, and what to forget"), systemImage: "brain")
                        }
                        .accessibilityIdentifier("settings.memory")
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
                case .skills:
                    if let skills { SkillsView(model: skills) }
                case .skill(let id):
                    if let skills { SkillDetailView(model: skills, listID: id) }
                case .helper(let id):
                    if let skills { HelperDetailView(model: skills, helperID: id) }
                case .memory:
                    if let memory { MemoryView(model: memory) }
                }
            }
        }
        .tint(AdaTheme.accent)
        .presentationDragIndicator(.visible)
        .presentationBackground(AdaTheme.background)
        .accessibilityIdentifier("settings.screen")
        .onAppear {
            if connections == nil, let api = client as? any AdaConnectionsAPI {
                connections = ConnectionsModel(api: api, canEdit: me.role == .admin, authenticationFailed: { appModel.authenticationFailed() })
            }
            if skills == nil, let api = client as? any AdaSkillsAPI {
                skills = SkillsModel(api: api, canShare: me.role == .admin, authenticationFailed: { appModel.authenticationFailed() })
            }
            if memory == nil, let api = client as? any AdaMemoryAPI {
                memory = MemoryModel(api: api, authenticationFailed: { appModel.authenticationFailed() })
            }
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
