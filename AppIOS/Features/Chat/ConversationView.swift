import SwiftUI

struct ConversationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ConversationModel
    @State private var visibleMessageID: UUID?
    @State private var voiceOpen = false
    private let voiceAPI: (any AdaVoiceAPI)?

    init(
        conversationID: UUID,
        client: any AdaAPIClientProtocol,
        authenticationFailed: @escaping () -> Void,
        replyCompleted: @escaping () async -> Void,
        share: IncomingShare? = nil,
        shareSent: @escaping (String) -> Void = { _ in }
    ) {
        voiceAPI = client as? any AdaVoiceAPI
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
                LazyVStack(alignment: .leading, spacing: 20) {
                    if let errorMessage = model.errorMessage {
                        VStack(alignment: .leading, spacing: 10) {
                            AdaErrorMessage(message: errorMessage)
                            Button("Refresh") { Task { await model.refresh() } }
                                .buttonStyle(AdaSecondaryButtonStyle())
                                .accessibilityIdentifier("chat.retry")
                        }
                    }

                    if model.isLoading, messages.isEmpty {
                        ProgressView("Loading conversation…")
                            .foregroundStyle(AdaTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else if messages.isEmpty, !model.isLoading {
                        ContentUnavailableView {
                            Label(model.shareID == nil ? "Start the conversation" : "Shared with Ada", systemImage: model.shareID == nil ? "bubble.left" : "square.and.arrow.down")
                                .font(AdaFont.title3)
                                .foregroundStyle(AdaTheme.bright)
                        } description: {
                            Text(model.shareID == nil ? "Send a message to Ada below." : "Add a question if you like, then send it to Ada.")
                                .foregroundStyle(AdaTheme.secondaryText)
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
                .frame(maxWidth: AdaTheme.readingWidth)
                .frame(maxWidth: .infinity)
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
        .background(AdaTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(model.conversation?.title ?? "Conversation")
                        .font(AdaFont.headline)
                        .foregroundStyle(AdaTheme.bright)
                        .lineLimit(1)
                    if let projectName = model.conversation?.projectName {
                        Text(projectName.uppercased())
                            .font(AdaFont.kicker)
                            .tracking(0.8)
                            .foregroundStyle(AdaTheme.dim)
                            .lineLimit(1)
                    }
                }
                // Two lines in a fixed-height bar: stop growing past the first accessibility size.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            if voiceAPI != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { voiceOpen = true } label: {
                        Image(systemName: "waveform")
                            .accessibilityLabel(VoiceText.openVoice.text())
                    }
                    .disabled(model.conversation == nil)
                    .accessibilityIdentifier("chat.voice")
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
        .fullScreenCover(isPresented: $voiceOpen, onDismiss: { Task { await model.refresh() } }) {
            if let voiceAPI {
                VoiceModeView(model: VoiceModeModel(conversationID: model.conversationID, conversation: model.conversation, api: voiceAPI))
            }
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
        VStack(alignment: .leading, spacing: 10) {
            AdaSectionLabel(text: "Suggested replies")
            FlowLayout(spacing: 8) {
                ForEach(replies, id: \.self) { reply in
                    Button(reply) { select(reply) }
                        .buttonStyle(QuickReplyChipStyle())
                        .accessibilityIdentifier("chat.quickReply")
                }
            }
        }
    }
}

private struct QuickReplyChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.leading)
            .foregroundStyle(AdaTheme.accent2)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(AdaTheme.accent.opacity(configuration.isPressed ? 0.18 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(AdaTheme.accent.opacity(0.32), lineWidth: 1))
    }
}

/// Lays children out left to right, wrapping onto new lines when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let itemWidth = min(size.width, width)
            let needed = current.indices.isEmpty ? itemWidth : current.width + spacing + itemWidth
            if !current.indices.isEmpty, needed > width {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width = current.indices.isEmpty ? itemWidth : current.width + spacing + itemWidth
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
