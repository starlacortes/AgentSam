import SwiftUI

/// One connection, as the web's connector card shows it: on/off, what Ada may do, how to connect,
/// test and disconnect. People who aren't admins see it read-only.
struct ConnectorDetailView: View {
    @Bindable var model: ConnectionsModel
    let connectorID: String

    @State private var token = ""
    @State private var customerID = ""
    @State private var signIn: SheetURL?
    @State private var confirmingDisconnect = false
    @FocusState private var focused: Bool

    private var busy: Bool { model.busy.contains(connectorID) }

    var body: some View {
        Group {
            if let connector = model.connector(id: connectorID) {
                content(connector)
            } else {
                ContentUnavailableView(settingsText("Connection not found"), systemImage: "powerplug")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(model.connector(id: connectorID)?.name ?? settingsText("Connections")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $signIn, onDismiss: {
            // Google sends the browser back to the server, which saves the sign-in; read it again.
            Task { await model.reload(id: connectorID) }
        }) { sheet in
            SafariSheet(url: sheet.url).ignoresSafeArea()
        }
        .sensoryFeedback(.success, trigger: model.successCount)
        .sensoryFeedback(.error, trigger: model.failureCount)
        .onDisappear { model.clearNotice(id: connectorID) }
        .accessibilityIdentifier("connector.detail")
    }

    private func content(_ connector: ConnectorStatus) -> some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    SettingsRowIcon(systemImage: ConnectorStyle.systemImage(for: connector.id))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(connector.name)
                            .font(AdaFont.headline)
                            .foregroundStyle(AdaTheme.bright)
                        ConnectorStateLabel(connector: connector)
                    }
                    Spacer(minLength: 0)
                    if busy { ProgressView().tint(AdaTheme.accent2) }
                }
                .accessibilityElement(children: .combine)
                Text(connector.detail)
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                Toggle(isOn: Binding(get: { connector.enabled }, set: { on in Task { await model.setEnabled(on, id: connector.id) } })) {
                    Text(settingsText("Let Ada use it"))
                }
                .disabled(busy || !model.canEdit)
                .accessibilityIdentifier("connector.enabled")
            } footer: {
                if !model.canEdit {
                    Text(settingsText("Only an admin can change connections."))
                }
            }
            .listRowBackground(AdaTheme.panel)

            permissions(connector)

            if model.canEdit {
                connect(connector)
            }

            if let notice = model.notices[connector.id] {
                Section {
                    Label(notice.message, systemImage: notice.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(notice.ok ? AdaTheme.accent2 : AdaTheme.danger)
                        .accessibilityIdentifier("connector.notice")
                }
                .listRowBackground(AdaTheme.panel)
            }

            if model.canEdit {
                Section {
                    Button {
                        Task { await model.test(id: connector.id) }
                    } label: {
                        Label(settingsText("Test connection"), systemImage: "checkmark.seal")
                    }
                    .disabled(busy || !connector.configured)
                    .accessibilityIdentifier("connector.test")
                    if connector.configured {
                        Button(role: .destructive) {
                            confirmingDisconnect = true
                        } label: {
                            Label(settingsText("Disconnect"), systemImage: "xmark.circle")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("connector.disconnect")
                    }
                }
                .listRowBackground(AdaTheme.panel)
                .confirmationDialog(
                    Text(settingsText("Disconnect \(connector.name)?")),
                    isPresented: $confirmingDisconnect,
                    titleVisibility: .visible
                ) {
                    Button(settingsText("Disconnect"), role: .destructive) {
                        Task { await model.disconnect(id: connector.id) }
                    }
                    Button(settingsText("Cancel"), role: .cancel) {}
                } message: {
                    Text(settingsText("Ada will lose access."))
                }
            }
        }
    }

    // MARK: What Ada may do

    @ViewBuilder
    private func permissions(_ connector: ConnectorStatus) -> some View {
        let rows = permissionRows(for: connector.id)
        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.title) { row in
                    if let keyPath = row.keyPath {
                        Toggle(isOn: Binding(
                            get: { connector.permissions[keyPath: keyPath] },
                            set: { on in Task { await model.setPermission(keyPath, to: on, id: connector.id) } }
                        )) {
                            permissionLabel(row)
                        }
                        .disabled(busy || !model.canEdit)
                    } else {
                        HStack {
                            permissionLabel(row)
                            Spacer()
                            Text(settingsText("Always"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AdaTheme.accent2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(AdaTheme.accent.opacity(0.1), in: Capsule())
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text(settingsText("What Ada may do"))
            }
            .listRowBackground(AdaTheme.panel)
        }
    }

    private func permissionLabel(_ row: PermissionRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title).foregroundStyle(AdaTheme.ink)
            Text(row.detail)
                .font(.footnote)
                .foregroundStyle(AdaTheme.secondaryText)
        }
        .padding(.vertical, 2)
    }

    struct PermissionRow {
        var title: String
        var detail: String
        /// nil for what is always allowed, such as reading.
        var keyPath: WritableKeyPath<ConnectorPermissions, Bool>?
    }

    private func permissionRows(for id: String) -> [PermissionRow] {
        switch id {
        case "gmail":
            [
                PermissionRow(title: settingsText("Read your inbox"), detail: settingsText("Ada can search and read messages in chat.")),
                PermissionRow(title: settingsText("Create drafts"), detail: settingsText("Ada and her specialists may prepare drafts, never auto-send."), keyPath: \.createDraft),
                PermissionRow(title: settingsText("Send email"), detail: settingsText("Ada and her specialists may send when you explicitly ask."), keyPath: \.sendEmail),
            ]
        case "github":
            [
                PermissionRow(title: settingsText("Read repositories"), detail: settingsText("Ada can always read code, issues and pull requests.")),
                PermissionRow(title: settingsText("GitHub writes"), detail: settingsText("Ada and her specialists may commit to a working branch (never the default branch) and comment."), keyPath: \.githubWrite),
            ]
        case "cloudflare":
            [PermissionRow(title: settingsText("DNS writes"), detail: settingsText("Ada and her specialists may change DNS or purge the cache."), keyPath: \.dnsWrite)]
        case "googleads":
            [PermissionRow(title: settingsText("Google Ads changes"), detail: settingsText("Ada and her specialists may change campaigns, budgets, bids, ads and conversions. You approve each change before it runs."), keyPath: \.adsWrite)]
        default:
            []
        }
    }

    // MARK: Connecting

    @ViewBuilder
    private func connect(_ connector: ConnectorStatus) -> some View {
        if connector.usesGoogleSignIn {
            Section {
                Button {
                    Task {
                        if let url = await model.signInURL(id: connector.id) { signIn = SheetURL(url: url) }
                    }
                } label: {
                    Label(
                        connector.configured ? settingsText("Reconnect \(connector.name)") : settingsText("Connect \(connector.name)"),
                        systemImage: "person.badge.key"
                    )
                }
                .disabled(busy || !connector.oauthAvailable)
                .accessibilityIdentifier("connector.signIn")
            } footer: {
                Text(connector.oauthAvailable
                     ? settingsText("You sign in with Google in a browser sheet. Close it when Google says you're done.")
                     : settingsText("Google sign-in needs to be set up on the server first."))
            }
            .listRowBackground(AdaTheme.panel)
        }

        if connector.usesToken || connector.id == "googleads" {
            Section {
                SecureField(
                    connector.id == "googleads" ? settingsText("Developer token") : (connector.id == "github" ? settingsText("GitHub token") : settingsText("Cloudflare API token")),
                    text: $token,
                    prompt: Text(connector.id == "googleads" ? settingsText("Optional if already saved") : (connector.configured ? settingsText("Replace the saved token") : settingsText("Paste a token")))
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .accessibilityIdentifier("connector.token")
                if connector.id == "googleads" {
                    TextField(settingsText("Customer ID"), text: $customerID, prompt: Text(verbatim: "1234567890"))
                        .keyboardType(.numbersAndPunctuation)
                        .focused($focused)
                }
                Button {
                    focused = false
                    Task {
                        let saved = connector.id == "googleads"
                            ? await model.saveGoogleAds(developerToken: token, customerID: customerID)
                            : await model.saveToken(token, id: connector.id)
                        if saved {
                            token = ""
                            customerID = ""
                        }
                    }
                } label: {
                    Text(connector.id == "googleads" ? settingsText("Save credentials") : settingsText("Save token"))
                }
                .disabled(busy || (token.trimmingCharacters(in: .whitespaces).isEmpty && customerID.trimmingCharacters(in: .whitespaces).isEmpty))
                .accessibilityIdentifier("connector.saveToken")
            } header: {
                Text(connector.id == "googleads" ? settingsText("Credentials") : settingsText("Token"))
            } footer: {
                Text(settingsText("Ada checks it, then keeps it in the server's protected key store. It isn't shown again."))
            }
            .listRowBackground(AdaTheme.panel)
        }
    }
}
