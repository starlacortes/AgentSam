import SwiftUI

struct ConversationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(NetworkMonitor.self) private var network
    @State private var model: ConversationModel
    @State private var voiceOpen = false
    /// Opened from Talk to Ada: voice mode comes up as soon as the chat has loaded.
    private let opensVoice: Bool
    /// Voice mode closed; true when the chat is still empty, so a voice chat nobody spoke in can go.
    private let voiceClosed: ((Bool) -> Void)?
    /// Photos and files on the chat's messages, and Quick Look for them.
    @State private var attachmentLibrary: AttachmentLibrary
    @State private var dropTargeted = false
    private let voiceAPI: (any AdaVoiceAPI)?
    private let client: any AdaAPIClientProtocol
    /// True while the end of the chat is on screen. Streaming text only follows along then,
    /// so someone who scrolled up to read isn't pulled back down.
    @State private var isAtBottom = true
    /// Puts a long reply on the Lock Screen and Dynamic Island while it runs.
    @State private var jobActivity: JobLiveActivity
    @State private var voiceAutoOpened = false

    private static let bottomID = "chat.bottom"

    init(
        conversationID: UUID,
        client: any AdaAPIClientProtocol,
        authenticationFailed: @escaping () -> Void,
        replyCompleted: @escaping () async -> Void,
        share: IncomingShare? = nil,
        shareSent: @escaping (String) -> Void = { _ in },
        opensVoice: Bool = false,
        voiceClosed: ((Bool) -> Void)? = nil
    ) {
        voiceAPI = client as? any AdaVoiceAPI
        self.opensVoice = opensVoice
        self.voiceClosed = voiceClosed
        self.client = client
        _attachmentLibrary = State(initialValue: AttachmentLibrary(conversationID: conversationID, api: client as? any AttachmentFilesAPI))
        _jobActivity = State(initialValue: JobLiveActivity(conversationID: conversationID, actionsAPI: client as? any AdaActionsAPI))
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
    private var lastStatus: ConversationMessage.Status? { messages.last?.status }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AdaSpace.messageGap) {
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
                            MessageView(message: message, choice: choiceContext(for: message))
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

                    // Marks the end of the chat. Tall enough that a few streamed lines don't push it out of view
                    // between updates.
                    Color.clear
                        .frame(height: 1)
                        .padding(.bottom, 60)
                        .id(Self.bottomID)
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, AdaSpace.gutter)
                .padding(.top, AdaSpace.l)
                .frame(maxWidth: AdaTheme.readingWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: messages.last?.text) { _, _ in
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: lastStatus) { _, _ in
                scrollToBottom(proxy, animated: true)
            }
            // Sending always brings the chat back to the end, even after scrolling up.
            .onChange(of: model.isSending) { _, sending in
                if sending { scrollToBottom(proxy, animated: true, force: true) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom, !messages.isEmpty {
                    JumpToLatestButton { scrollToBottom(proxy, animated: true, force: true) }
                        .padding(.trailing, AdaSpace.gutter)
                        .padding(.bottom, AdaSpace.s)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: isAtBottom)
        }
        .background(AdaTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(model.conversation?.title ?? String(localized: "Conversation"))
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
        .adaBottomBar {
            VStack(spacing: 0) {
                if !network.isOnline {
                    ChatNoticeBar(kind: .offline, message: String(localized: "You're offline. Ada will catch up when you're back."))
                } else if let errorMessage = model.errorMessage {
                    ChatNoticeBar(
                        kind: .error,
                        message: errorMessage,
                        actionTitle: model.errorIsFailedSend ? String(localized: "Try again") : String(localized: "Refresh"),
                        action: { Task { await model.retryAfterError() } },
                        dismiss: { model.dismissError() }
                    )
                }
                ComposerView(
                    draft: $model.draft,
                    tray: model.tray,
                    isSending: model.isSending,
                    isRunning: model.conversation?.running == true,
                    isStopping: model.isStopping,
                    send: { Task { await model.send() } },
                    stop: { Task { await model.stopReply() } }
                )
            }
            .animation(.easeOut(duration: 0.2), value: model.errorMessage)
            .animation(.easeOut(duration: 0.2), value: network.isOnline)
        }
        .attachmentSupport(attachmentLibrary)
        .attachmentDrop(model.tray, isTargeted: $dropTargeted)
        .overlay { if dropTargeted { AttachmentDropHighlight() } }
        .onChange(of: model.conversation?.projectName, initial: true) { _, name in attachmentLibrary.projectName = name }
        // Haptics: a light tap when a message goes, a stronger one for Stop,
        // success when Ada's reply finishes and an error buzz when something fails.
        .sensoryFeedback(trigger: model.isSending) { old, new in
            !old && new ? .impact(weight: .light) : nil
        }
        .sensoryFeedback(trigger: model.isStopping) { old, new in
            !old && new ? .impact(weight: .medium) : nil
        }
        .sensoryFeedback(trigger: lastStatus) { old, new in
            guard old == .running else { return nil }
            switch new {
            case .complete: return .success
            case .failed: return .error
            default: return nil
            }
        }
        .sensoryFeedback(trigger: model.errorMessage) { old, new in
            old == nil && new != nil ? .error : nil
        }
        // Back online: catch up right away instead of waiting out the retry delay.
        .onChange(of: network.isOnline) { _, online in
            if online { Task { await model.refresh() } }
        }
        .adaBrowser(client: client, conversationID: model.conversationID, conversation: model.conversation)
        .fullScreenCover(isPresented: $voiceOpen, onDismiss: voiceDismissed) {
            if let voiceAPI {
                VoiceModeView(model: VoiceModeModel(conversationID: model.conversationID, conversation: model.conversation, api: voiceAPI, autoListen: Self.voiceAutoListens))
            }
        }
        .task {
            await model.start()
            if opensVoice, voiceAPI != nil, model.conversation != nil, !voiceAutoOpened {
                voiceAutoOpened = true
                voiceOpen = true
            }
        }
        .onDisappear {
            model.stop()
            jobActivity.stop()
        }
        .onChange(of: model.conversation, initial: true) { _, conversation in
            jobActivity.observe(conversation)
        }
        // Notifications about the chat on screen stay quiet; its own card or reply is in view.
        .onAppear { PushNotifications.shared.chatAppeared(model.conversationID) }
        .onDisappear { PushNotifications.shared.chatDisappeared(model.conversationID) }
        // Voice mode covers the chat but is the same conversation.
        .onChange(of: voiceOpen) { _, open in
            open ? PushNotifications.shared.chatAppeared(model.conversationID) : PushNotifications.shared.chatDisappeared(model.conversationID)
        }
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

    /// UI tests turn off listening on open: the Simulator's microphone can time out and abort the app.
    private static var voiceAutoListens: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-AdaVoiceNoAutoListen")
        #else
        true
        #endif
    }

    private func voiceDismissed() {
        Task {
            await model.refresh()
            // Unknown (the chat didn't load) counts as not empty, so nothing is deleted by mistake.
            voiceClosed?(model.conversation.map { $0.messages.isEmpty } ?? false)
        }
    }

    /// Only the latest reply's choice card takes answers, and only while nothing is running.
    private func choiceContext(for message: ConversationMessage) -> ChoiceCardContext? {
        guard message.choice?.state == .pending else { return nil }
        return ChoiceCardContext(
            active: message.id == messages.last?.id && model.conversation?.running == false,
            busy: model.isSending,
            answer: { reply, text in Task { await model.sendChoice(reply, text: text) } }
        )
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool, force: Bool = false) {
        guard force || isAtBottom else { return }
        if animated {
            withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        } else {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }
}

/// A round button that scrolls back to the newest message, shown once the person scrolls up.
private struct JumpToLatestButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.headline.weight(.semibold))
        }
        .buttonStyle(AdaGlassCircleButtonStyle(size: 44, foreground: AdaTheme.accent2))
        .shadow(color: .black.opacity(AdaGlass.isSupported ? 0 : 0.35), radius: 10, y: 4)
        .accessibilityLabel("Jump to latest message")
        .accessibilityIdentifier("chat.jumpToLatest")
    }
}

/// A one-line notice pinned just above the composer, where it can't scroll out of sight.
struct ChatNoticeBar: View {
    enum Kind { case error, offline }

    let kind: Kind
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: kind == .offline ? "wifi.slash" : "exclamationmark.circle.fill")
                .foregroundStyle(kind == .offline ? AdaTheme.secondaryText : AdaTheme.danger)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(AdaTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AdaTheme.accent2)
                    .accessibilityIdentifier("chat.retry")
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .adaGlass(kind == .error ? .wash(AdaTheme.danger) : .smoked, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: AdaTheme.readingWidth)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(kind == .offline ? "chat.offline" : "chat.error")
    }
}

private struct QuickRepliesView: View {
    let replies: [String]
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaSectionLabel(text: String(localized: "Suggested replies"))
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
