import SwiftUI

struct ConversationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ConversationModel
    @State private var visibleMessageID: UUID?

    init(
        conversationID: UUID,
        client: any AdaAPIClientProtocol,
        authenticationFailed: @escaping () -> Void,
        replyCompleted: @escaping () async -> Void,
        share: IncomingShare? = nil,
        shareSent: @escaping (String) -> Void = { _ in }
    ) {
        _model = State(initialValue: ConversationModel(
            conversationID: conversationID,
            client: client,
            authenticationFailed: authenticationFailed,
            replyCompleted: replyCompleted,
            share: share,
            shareSent: shareSent
        ))
    }

    private var messages: [ConversationMessage] { model.conversation?.messages ?? [] }
    private var latestMessageID: UUID? { messages.last?.id }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let errorMessage = model.errorMessage {
                        VStack(alignment: .leading, spacing: 10) {
                            AdaErrorMessage(message: errorMessage)
                            Button("Refresh") { Task { await model.refresh() } }
                                .accessibilityIdentifier("chat.retry")
                        }
                    }

                    if model.isLoading, messages.isEmpty {
                        ProgressView("Loading conversation…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else if messages.isEmpty, !model.isLoading {
                        ContentUnavailableView {
                            Label(model.shareID == nil ? "Start the conversation" : "Shared with Ada", systemImage: model.shareID == nil ? "bubble.left" : "square.and.arrow.down")
                        } description: {
                            Text(model.shareID == nil ? "Send a message to Ada below." : "Add a question if you like, then send it to Ada.")
                        }
                        .padding(.top, 32)
                    } else {
                        ForEach(messages) { message in
                            MessageView(message: message)
                                .id(message.id)
                        }

                        if let latest = messages.last,
                           latest.status == .complete,
                           let replies = latest.quickReplies,
                           !replies.isEmpty {
                            QuickRepliesView(replies: replies) { reply in
                                Task { await model.sendQuickReply(reply) }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .scrollPosition(id: $visibleMessageID)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in
                scrollToLatest(proxy, animated: true)
            }
            .onChange(of: messages.last?.text) { _, _ in
                scrollToLatest(proxy, animated: false)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(model.conversation?.title ?? "Conversation")
                        .font(.headline)
                        .lineLimit(1)
                    if let projectName = model.conversation?.projectName {
                        Text(projectName)
                            .font(.caption)
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .accessibilityLabel("Refresh conversation")
                }
                .disabled(model.isRefreshing)
                .accessibilityIdentifier("chat.refresh")
            }
        }
        .safeAreaInset(edge: .bottom) {
            ComposerView(
                draft: $model.draft,
                attachments: model.attachments,
                removeAttachment: { model.removeAttachment(id: $0) },
                isSending: model.isSending,
                isRunning: model.conversation?.running == true,
                isStopping: model.isStopping,
                send: { Task { await model.send() } },
                stop: { Task { await model.stopReply() } }
            )
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await model.didBecomeActive() }
            case .background, .inactive:
                model.didEnterBackground()
            @unknown default:
                model.didEnterBackground()
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let latestMessageID, visibleMessageID == nil || visibleMessageID == latestMessageID else { return }
        if animated {
            withAnimation { proxy.scrollTo(latestMessageID, anchor: .bottom) }
        } else {
            proxy.scrollTo(latestMessageID, anchor: .bottom)
        }
    }
}

private struct QuickRepliesView: View {
    let replies: [String]
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suggested replies")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AdaTheme.secondaryText)
            ForEach(replies, id: \.self) { reply in
                Button(reply) { select(reply) }
                    .buttonStyle(.bordered)
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier("chat.quickReply")
            }
        }
    }
}
