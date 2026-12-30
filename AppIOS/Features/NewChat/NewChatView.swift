import SwiftUI

/// A new chat before its first message: where we left off, prompt cards, and which project it goes in.
/// Nothing is saved until Send; then the screen turns into the chat itself.
struct NewChatView: View {
    @Environment(NetworkMonitor.self) private var network
    @State private var model: NewChatModel
    @State private var managingCards = false
    /// A question from Siri or Shortcuts ("Ask Ada"), sent once as the screen opens.
    @State private var question: String?

    let client: any AdaAPIClientProtocol
    let projects: [String]
    let authenticationFailed: () -> Void
    /// The chat was saved with its first message; the list shows it from now on.
    let started: (Conversation) -> Void
    let replyCompleted: () async -> Void
    let openChat: (UUID) -> Void

    init(
        projectName: String,
        projects: [String],
        client: any AdaAPIClientProtocol,
        question: String? = nil,
        authenticationFailed: @escaping () -> Void,
        started: @escaping (Conversation) -> Void,
        replyCompleted: @escaping () async -> Void,
        openChat: @escaping (UUID) -> Void
    ) {
        self.client = client
        self.projects = projects
        self.authenticationFailed = authenticationFailed
        self.started = started
        self.replyCompleted = replyCompleted
        self.openChat = openChat
        _question = State(initialValue: question)
        _model = State(initialValue: NewChatModel(
            projectName: projectName,
            client: client,
            extras: client as? any ChatListAPI,
            authenticationFailed: authenticationFailed
        ))
    }

    var body: some View {
        if let conversation = model.started {
            ConversationView(
                conversationID: conversation.id,
                client: client,
                authenticationFailed: authenticationFailed,
                replyCompleted: replyCompleted
            )
        } else {
            empty
        }
    }

    private var empty: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AdaSpace.xl) {
                hero
                if let digest = model.digest {
                    ContextDigestCard(
                        digest: digest,
                        busy: model.digestBusy,
                        starter: { model.useStarter($0) },
                        openChat: openChat,
                        closeLoop: { item in Task { await model.closeLoop(item) } },
                        removeDecision: { item in Task { await model.removeDecision(item) } }
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if model.cardsLoaded {
                    PromptCardStack(
                        cards: model.shownCards,
                        total: model.cards.count,
                        canManage: client is any ChatListAPI,
                        use: { model.useStarter($0) },
                        manage: { managingCards = true }
                    )
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, AdaSpace.gutter)
            .padding(.top, AdaSpace.m)
            .padding(.bottom, AdaSpace.xl)
            .frame(maxWidth: AdaTheme.readingWidth)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.25), value: model.digest)
            .animation(.easeOut(duration: 0.25), value: model.cardsLoaded)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AdaTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                ProjectMenu(projects: projects, selection: $model.projectName) {
                    VStack(spacing: 1) {
                        Text("New chat")
                            .font(AdaFont.headline)
                            .foregroundStyle(AdaTheme.bright)
                        HStack(spacing: 3) {
                            Text(ChatGrouping.displayProject(model.projectName).uppercased())
                                .font(AdaFont.kicker)
                                .tracking(0.8)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(AdaTheme.accent2)
                        .lineLimit(1)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("New chat in \(ChatGrouping.displayProject(model.projectName))"))
                    .accessibilityHint(Text("Choose the project"))
                }
                .accessibilityIdentifier("newChat.project")
            }
        }
        .adaBottomBar {
            VStack(spacing: 0) {
                if !network.isOnline {
                    ChatNoticeBar(kind: .offline, message: String(localized: "You're offline. You can send once you're back."))
                } else if let errorMessage = model.errorMessage {
                    ChatNoticeBar(kind: .error, message: errorMessage, dismiss: { model.errorMessage = nil })
                }
                ComposerView(
                    draft: $model.draft,
                    isSending: model.isSending,
                    isRunning: false,
                    isStopping: false,
                    send: send,
                    stop: {}
                )
            }
            .animation(.easeOut(duration: 0.2), value: model.errorMessage)
        }
        .sheet(isPresented: $managingCards) {
            PromptCardsSheet(model: model) { model.useStarter($0) }
        }
        .sensoryFeedback(trigger: model.isSending) { old, new in !old && new ? .impact(weight: .light) : nil }
        .sensoryFeedback(.selection, trigger: model.draft.isEmpty)
        .sensoryFeedback(trigger: model.errorMessage) { old, new in old == nil && new != nil ? .error : nil }
        .task {
            if let question = question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty {
                self.question = nil
                model.draft = question
                send()
            }
            await model.load()
        }
    }

    private var hero: some View {
        VStack(spacing: 12) {
            AdaMark(size: 52)
            Text("What can Ada help with?")
                .font(AdaFont.title2)
                .foregroundStyle(AdaTheme.bright)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if model.digest == nil {
                Text("Ask directly, or describe the outcome you need. Ada brings in specialists only when it helps.")
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .accessibilityIdentifier("newChat.hero")
    }

    private func send() {
        Task {
            if let conversation = await model.send() { started(conversation) }
        }
    }
}
