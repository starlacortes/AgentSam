import SwiftUI

struct ConversationListView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(NetworkMonitor.self) private var network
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
                if !network.isOnline {
                    Section {
                        Label("You're offline. Chats will refresh when you're back.", systemImage: "wifi.slash")
                            .font(.footnote)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("conversations.offline")
                    }
                } else if let errorMessage = model.errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            AdaErrorMessage(message: errorMessage)
                            Button("Try again") { Task { await model.refresh() } }
                                .buttonStyle(AdaSecondaryButtonStyle())
                                .accessibilityIdentifier("conversations.retry")
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if model.conversations.isEmpty, !model.isLoading, model.errorMessage == nil {
                    Section {
                        ContentUnavailableView {
                            Label("No conversations yet", systemImage: "bubble.left.and.bubble.right")
                                .font(AdaFont.title3)
                                .foregroundStyle(AdaTheme.bright)
                        } description: {
                            Text("Ask Ada a question or start something new.")
                                .foregroundStyle(AdaTheme.secondaryText)
                        } actions: {
                            Button("Start a conversation", action: createConversation)
                                .buttonStyle(AdaPrimaryButtonStyle())
                                .disabled(model.isCreating)
                                .accessibilityIdentifier("conversations.emptyCreate")
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.conversations) { conversation in
                                NavigationLink(value: conversation.id) {
                                    ConversationRow(conversation: conversation)
                                }
                                .listRowBackground(AdaTheme.panel)
                                .listRowSeparatorTint(AdaTheme.line)
                                .accessibilityIdentifier("conversation.\(conversation.id.uuidString)")
                            }
                        } header: {
                            AdaSectionLabel(text: group.projectName)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
            .overlay {
                if model.isLoading, model.conversations.isEmpty, model.errorMessage == nil {
                    ProgressView("Loading conversations…")
                        .foregroundStyle(AdaTheme.secondaryText)
                }
            }
            .navigationTitle("Ada")
            .automationsEntry(client: client)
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
                                .tint(AdaTheme.accent)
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
            .onChange(of: network.isOnline) { _, online in
                if online { Task { await model.refresh() } }
            }
            .sensoryFeedback(trigger: model.isCreating) { old, new in
                !old && new ? .impact(weight: .light) : nil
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
                Text(conversation.title.isEmpty ? String(localized: "New conversation") : conversation.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AdaTheme.ink)
                    .lineLimit(2)
                if conversation.running {
                    RunningDot()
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

/// A small emerald dot that pulses while Ada is replying. Holds still when Reduce Motion is on.
struct RunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    @ScaledMetric private var side: CGFloat = 8

    var body: some View {
        Circle()
            .fill(AdaTheme.accent)
            .frame(width: side, height: side)
            .overlay(
                Circle()
                    .stroke(AdaTheme.accent.opacity(0.5), lineWidth: 2)
                    .scaleEffect(pulsing ? 2.2 : 1)
                    .opacity(pulsing ? 0 : 1)
            )
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulsing = true }
            }
            .accessibilityElement()
    }
}
