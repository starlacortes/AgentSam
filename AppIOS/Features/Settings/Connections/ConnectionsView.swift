import SwiftUI

/// Settings › Connections: every service Ada can reach, whether it's connected, and a way in to each.
struct ConnectionsView: View {
    @Bindable var model: ConnectionsModel

    var body: some View {
        List {
            Section {
                Text(settingsText("Give Ada access to the services you choose."))
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }

            if !model.hasLoaded, model.isLoading {
                HStack {
                    Spacer()
                    ProgressView(settingsText("Loading connections…"))
                        .tint(AdaTheme.secondaryText)
                        .foregroundStyle(AdaTheme.secondaryText)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if let error = model.errorMessage, model.connectors.isEmpty {
                ContentUnavailableView {
                    Label(settingsText("Couldn't load connections"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(settingsText("Try again")) { Task { await model.refresh() } }
                        .buttonStyle(AdaSecondaryButtonStyle())
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(model.connectors) { connector in
                        NavigationLink(value: SettingsRoute.connector(connector.id)) {
                            ConnectorRow(connector: connector)
                        }
                        .accessibilityIdentifier("connections.row.\(connector.id)")
                    }
                }
                .listRowBackground(AdaTheme.panel)
                .listRowSeparatorTint(AdaTheme.line)

                Section {
                    Label {
                        Text(settingsText("Ada asks for your one-use approval before she sends, changes or posts anything through a connection. Reading needs no approval."))
                    } icon: {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(AdaTheme.accent2)
                    }
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(settingsText("Connections")))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .accessibilityIdentifier("connections.list")
    }
}

/// A connector's name, what it does, and a green or grey dot for connected.
struct ConnectorRow: View {
    let connector: ConnectorStatus

    var body: some View {
        HStack(spacing: 14) {
            SettingsRowIcon(systemImage: ConnectorStyle.systemImage(for: connector.id))
            VStack(alignment: .leading, spacing: 3) {
                Text(connector.name)
                    .font(.body)
                    .foregroundStyle(AdaTheme.ink)
                ConnectorStateLabel(connector: connector)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct ConnectorStateLabel: View {
    let connector: ConnectorStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(ConnectorStyle.stateText(for: connector))
                .font(.footnote)
                .foregroundStyle(AdaTheme.secondaryText)
        }
    }

    private var color: Color {
        guard connector.enabled else { return AdaTheme.dim }
        return connector.configured ? AdaTheme.accent : AdaTheme.gold
    }
}

enum ConnectorStyle {
    static func systemImage(for id: String) -> String {
        switch id {
        case "gmail": "envelope"
        case "googleads": "chart.line.uptrend.xyaxis"
        case "github": "chevron.left.forwardslash.chevron.right"
        case "cloudflare": "cloud"
        case "web": "globe"
        default: "powerplug"
        }
    }

    static func stateText(for connector: ConnectorStatus) -> String {
        if !connector.enabled { return settingsText("Off") }
        return connector.configured ? settingsText("Connected") : settingsText("Not connected")
    }
}
