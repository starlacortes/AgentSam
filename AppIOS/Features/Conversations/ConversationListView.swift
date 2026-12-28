import SwiftUI

struct ConversationListView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: ConversationListModel
    @State private var path = NavigationPath()
    /// Shares from other apps, by the new chat they open in.
    @State private var shares: [UUID: IncomingShare] = [:]

    let me: Me
    let client: any AdaAPIClientProtocol

    init(me: Me, client: any AdaAPIClientProtocol) {
        self.me = me
        self.client = client
        _model = State(initialValue: ConversationListModel(client: client))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let errorMessage = model.errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            AdaErrorMessage(message: errorMessage)
                            Button("Try again") { Task { await model.refresh() } }
                                .accessibilityIdentifier("conversations.retry")
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if model.conversations.isEmpty, !model.isLoading, model.errorMessage == nil {
                    Section {
                        ContentUnavailableView {
                            Label("No conversations yet", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("Ask Ada a question or start something new.")
                        } actions: {
                            Button("Start a conversation", action: createConversation)
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isCreating)
                                .accessibilityIdentifier("conversations.emptyCreate")
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(model.groups) { group in
                        Section(group.projectName) {
                            ForEach(group.conversations) { conversation in
                                NavigationLink(value: conversation.id) {
                                    ConversationRow(conversation: conversation)
                                }
                                .accessibilityIdentifier("conversation.\(conversation.id.uuidString)")
                            }
                        }
                    }
                }
            }
            .overlay {
                if model.isLoading, model.conversations.isEmpty, model.errorMessage == nil {
                    ProgressView("Loading conversations…")
                }
            }
            .navigationTitle("Ada")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        LabeledContent("Account", value: me.name)
                        LabeledContent("Role", value: me.role.displayName)
                        Button("Sign out", role: .destructive) { appModel.signOut() }
                            .accessibilityIdentifier("connection.signOut")
                    } label: {
                        Image(systemName: "person.circle")
                            .accessibilityLabel("Account")
                    }
                    .accessibilityIdentifier("conversations.account")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: createConversation) {
                        if model.isCreating {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.pencil")
                                .accessibilityLabel("New conversation")
                        }
                    }
                    .disabled(model.isCreating)
                    .accessibilityIdentifier("conversations.new")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ConversationView(
                    conversationID: id,
                    client: client,
                    authenticationFailed: { appModel.authenticationFailed() },
                    replyCompleted: { await model.refresh() },
                    share: shares[id],
                    shareSent: { shareID in
                        appModel.shareSent(id: shareID)
                        shares[id] = nil
                    }
                )
            }
            .refreshable { await model.refresh() }
            .onChange(of: path.count) { oldCount, newCount in
                if newCount < oldCount { Task { await model.refresh() } }
            }
            .task {
                model.setAuthenticationFailedHandler { appModel.authenticationFailed() }
                await model.refresh()
            }
        }
        // On the NavigationStack, not the list, so a share also opens while a chat is on screen.
        .onChange(of: appModel.incomingShare?.id, initial: true) { _, _ in openIncomingShare() }
    }

    /// Opens a new chat with what was shared in the composer. Nothing is sent until the person taps Send.
    private func openIncomingShare() {
        guard appModel.incomingShare != nil, !model.isCreating, let share = appModel.takeIncomingShare() else { return }
        Task {
            if let conversation = await model.createConversation() {
                shares[conversation.id] = share
                path.append(conversation.id)
            }
        }
    }

    private func createConversation() {
        Task {
            if let conversation = await model.createConversation() {
                path.append(conversation.id)
            }
        }
    }
}

private struct ConversationRow: View {
    let conversation: ConversationSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(conversation.title.isEmpty ? "New conversation" : conversation.title)
                    .font(.headline)
                    .lineLimit(2)
                if conversation.running {
                    Label("Reply in progress", systemImage: "circle.dotted")
                        .font(.caption)
                        .foregroundStyle(AdaTheme.accent)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Reply in progress")
                }
            }
            Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                .font(.caption)
                .foregroundStyle(AdaTheme.secondaryText)
        }
        .padding(.vertical, 4)
    }
}
