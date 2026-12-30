import SwiftUI
import UIKit

/// Full-screen voice mode, iPhone first: the orb, a read-along caption of what you or Ada are saying,
/// three thumb buttons, and the chat a tap away. Approvals show as a card Ada asks about out loud.
/// In landscape the chat sits beside the orb.
struct VoiceModeView: View {
    @SwiftUI.State private var model: VoiceModeModel
    @SwiftUI.State private var keyboardOpen = false
    @SwiftUI.State private var chatOpen = false
    @FocusState private var typingFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private let onClose: () -> Void

    init(model: VoiceModeModel, onClose: @escaping () -> Void = {}) {
        _model = SwiftUI.State(initialValue: model)
        self.onClose = onClose
    }

    private var language: AppLanguage { model.language }
    private func t(_ key: VoiceText) -> String { key.text(language) }
    private var messages: [ConversationMessage] { model.conversation?.messages ?? [] }
    private var hasChat: Bool { !messages.isEmpty }
    private var waitingAction: ActionRequest? { model.pendingAction.flatMap { $0.isWaiting ? $0 : nil } }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height && geometry.size.width > 600
            if wide, hasChat {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        topBar
                        ScrollView { stage(orbSize: min(150, geometry.size.height * 0.3)) }
                            .scrollBounceBehavior(.basedOnSize)
                        controls
                    }
                    .frame(maxWidth: .infinity)
                    Rectangle().fill(AdaTheme.lineSoft).frame(width: 1).ignoresSafeArea()
                    chatList.frame(width: min(480, geometry.size.width * 0.46))
                }
            } else {
                VStack(spacing: 0) {
                    topBar
                    ScrollView {
                        stage(orbSize: waitingAction == nil ? min(200, geometry.size.width * 0.52) : 120)
                            .frame(minHeight: max(0, geometry.size.height - (hasChat ? 250 : 190)))
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    controls
                    if hasChat { chatPeek }
                }
            }
        }
        .background(background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $chatOpen) {
            chatList
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .adaSheetBackground()
        }
        .task { await model.start() }
        .onDisappear {
            model.close()
            LiveActivityController.shared.end(.voice, conversationID: model.conversationID)
        }
        // The Lock Screen and Dynamic Island follow along: listening, thinking, speaking, approvals.
        .onChange(of: model.liveActivityState, initial: true) { _, state in
            LiveActivityController.shared.update(.voice, conversationID: model.conversationID, state: state, language: model.language)
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app stops the microphone and Ada's voice.
            if phase == .background { model.hush(); model.typing() }
        }
        .onChange(of: model.orbState) { _, state in
            if state == .error { VoiceHaptics.failed() }
        }
        .animation(.easeInOut(duration: 0.3), value: waitingAction?.id)
    }

    private var background: some View {
        ZStack {
            Color(hex: 0x080E0B)
            RadialGradient(colors: [AdaTheme.accent.opacity(0.1), .clear], center: UnitPoint(x: 0.5, y: 0.32), startRadius: 0, endRadius: 440)
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            Button(action: close) {
                Image(systemName: "xmark").font(.body.weight(.semibold))
            }
            .buttonStyle(RoundControlStyle(size: 44))
            .accessibilityLabel(t(.returnToChat))
            .accessibilityIdentifier("voice.close")
            Spacer()
            StatePill(state: model.orbState, label: t(model.stateLabel))
            Spacer()
            settingsMenu
            Button(action: model.toggleMute) {
                Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.body)
            }
            .buttonStyle(RoundControlStyle(size: 44, highlighted: model.muted))
            .accessibilityLabel(model.muted ? t(.unmute) : t(.mute))
            .accessibilityIdentifier("voice.mute")
        }
        .padding(.horizontal, AdaSpace.gutter)
        .padding(.top, AdaSpace.xs)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// How long Ada waits after they stop talking, and hold to talk, saved on the iPhone.
    private var settingsMenu: some View {
        @Bindable var preferences = model.preferences
        return Menu {
            Picker(t(.pauseHeading), selection: $preferences.pause) {
                ForEach(VoicePause.allCases) { pause in
                    Text(t(pause.label)).tag(pause)
                }
            }
            .pickerStyle(.inline)
            Toggle(t(.holdToTalk), isOn: $preferences.holdToTalk)
        } label: {
            Image(systemName: "slider.horizontal.3").font(.body)
        }
        .buttonStyle(RoundControlStyle(size: 44))
        .accessibilityLabel(t(.settings))
        .accessibilityIdentifier("voice.settings")
    }

    // MARK: - Stage

    private func stage(orbSize: CGFloat) -> some View {
        VStack(spacing: 0) {
            Button(action: model.orbTapped) {
                AdaOrb(state: model.orbState, size: orbSize, level: { model.level() })
                    .padding(orbSize * 0.2)
                    .contentShape(Circle())
            }
            .buttonStyle(OrbButtonStyle())
            .holdToTalk(model)
            .disabled(model.orbDisabled)
            .accessibilityLabel(t(model.orbLabel))
            .accessibilityValue(t(model.stateLabel))
            .accessibilityIdentifier("voice.orb")
            .padding(.vertical, -orbSize * 0.2 + 16)

            WorkingPill(text: model.working)
                .padding(.vertical, 6)

            if let action = waitingAction {
                Text(t(.askHeading))
                    .font(AdaFont.title2)
                    .foregroundStyle(AdaTheme.bright)
                    .accessibilityAddTraits(.isHeader)
                ActionCardView(action: action, language: language, busy: model.decidingAction) { model.decide($0) }
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let caption = model.caption {
                Text(t(caption.speaker).uppercased())
                    .font(AdaFont.kicker)
                    .tracking(1.2)
                    .foregroundStyle(caption.speaker == .captionAda ? AdaTheme.gold2 : AdaTheme.dim)
                Text(caption.text)
                    .font(AdaFont.display(26, weight: .demiBold, relativeTo: .title2))
                    .foregroundStyle(AdaTheme.bright)
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 8)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: caption.text)
                    .accessibilityIdentifier("voice.caption")
            } else {
                Text(t(model.heading))
                    .font(AdaFont.title)
                    .foregroundStyle(AdaTheme.bright)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            if let hint = model.hint {
                Text(t(hint))
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
            }

            if let error = model.error {
                Text(t(error))
                    .font(.footnote)
                    .foregroundStyle(Color(hex: 0xEFA79F))
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                    .accessibilityIdentifier("voice.error")
            }
        }
        .padding(.horizontal, AdaSpace.xl)
        .padding(.vertical, AdaSpace.l)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Thumb controls

    private var controls: some View {
        Group {
            if keyboardOpen {
                keyboardRow
            } else {
                AdaGlassGroup(spacing: 24) {
                HStack(spacing: 24) {
                    Button {
                        keyboardOpen = true
                        typingFocused = true
                        model.typing()
                    } label: {
                        Image(systemName: "keyboard").font(.title3)
                    }
                    .buttonStyle(RoundControlStyle(size: 58))
                    .accessibilityLabel(t(.typeInstead))
                    .accessibilityIdentifier("voice.keyboardButton")

                    mainButton

                    Button(action: model.replay) {
                        Image(systemName: "arrow.counterclockwise").font(.title3.weight(.medium))
                    }
                    .buttonStyle(RoundControlStyle(size: 58))
                    .disabled(!model.showReplay || model.phase == .speaking)
                    .accessibilityLabel(t(.replay))
                    .accessibilityIdentifier("voice.replay")
                }
                }
            }
        }
        .padding(.horizontal, AdaSpace.gutter)
        .padding(.top, AdaSpace.s)
        .padding(.bottom, AdaSpace.m)
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
    }

    /// The big middle button does what the moment needs: talk, finish and send, or stop Ada.
    private var mainButton: some View {
        let (icon, label): (String, VoiceText) = switch model.phase {
        case .listening: ("arrow.up", .finishAndSend)
        case .speaking: ("stop.fill", .orbStopSpeaking)
        case .thinking: ("stop.fill", .orbStopSpeaking)
        case .idle: ("mic.fill", model.holdToTalk ? .orbHold : .startTalking)
        }
        return Button {
            // With hold to talk a finger is caught by the press gesture; this runs for VoiceOver and Switch Control.
            model.phase == .speaking && !model.holdToTalk ? model.hush() : model.orbTapped()
        } label: {
            Image(systemName: icon).font(.title2.weight(.bold))
        }
        .buttonStyle(MainControlStyle(listening: model.phase == .listening))
        .scaleEffect(model.holding ? 1.08 : 1)
        .animation(.easeOut(duration: 0.15), value: model.holding)
        .holdToTalk(model)
        .disabled(model.phase == .thinking)
        .accessibilityLabel(t(label))
        .accessibilityIdentifier("voice.main")
    }

    private var keyboardRow: some View {
        HStack(spacing: 10) {
            TextField(t(.typePlaceholder), text: $model.transcript, axis: .vertical)
                .lineLimit(1...4)
                .focused($typingFocused)
                .submitLabel(.send)
                .foregroundStyle(AdaTheme.ink)
                .accessibilityLabel(t(.typeLabel))
                .accessibilityIdentifier("voice.keyboard")
                .onChange(of: typingFocused) { _, focused in if focused { model.typing() } }
                .onSubmit(sendTyped)
            Button(action: sendTyped) {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.bold))
                    .foregroundStyle(model.canSendTyped ? AdaTheme.onAccent : AdaTheme.dim)
                    .frame(width: 36, height: 36)
                    .background(model.canSendTyped ? AdaTheme.accent : AdaTheme.disabledFill, in: Circle())
            }
            .disabled(!model.canSendTyped)
            .accessibilityLabel(t(.send))
            .accessibilityIdentifier("voice.send")
            Button {
                typingFocused = false
                keyboardOpen = false
            } label: {
                Image(systemName: "mic.fill").foregroundStyle(AdaTheme.accent2).frame(width: 36, height: 36)
            }
            .accessibilityLabel(t(.startTalking))
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .adaGlass(.smoked, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(AdaTheme.accent.opacity(typingFocused ? 0.45 : 0), lineWidth: 1))
    }

    // MARK: - Chat

    private var lastAdaLine: String {
        let text = messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text ?? messages.last?.text ?? ""
        return SpeakableText.transcript(text, language: language)
    }

    /// A peek at the conversation at the bottom; tap to pull the whole chat up.
    private var chatPeek: some View {
        Button { chatOpen = true } label: {
            VStack(spacing: 9) {
                Capsule().fill(AdaTheme.line2).frame(width: 36, height: 5)
                HStack(spacing: 10) {
                    AdaAvatar()
                    Text(lastAdaLine)
                        .font(.subheadline)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(t(.chat))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .padding(.bottom, 12)
            .contentShape(Rectangle())
            .adaGlass(in: UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 26, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t(.conversation))
        .accessibilityHint(lastAdaLine)
        .accessibilityIdentifier("voice.chatPeek")
        .ignoresSafeArea(edges: .bottom)
    }

    private var chatList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(messages) { message in
                        MessageView(message: message, choice: message.choice?.state == .pending ? ChoiceCardContext(
                            active: message.id == messages.last?.id && model.conversation?.running == false,
                            busy: model.isSending || model.phase == .thinking,
                            answer: { reply, text in Task { await model.answerChoice(reply, text: text) } }
                        ) : nil).id(message.id)
                    }
                    if let action = model.pendingAction {
                        ActionCardView(action: action, language: language, busy: model.decidingAction) { model.decide($0) }
                    }
                }
                .padding(16)
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last?.id { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .onChange(of: messages.last?.text) { _, _ in
                if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .background(Color(hex: 0x080E0B).opacity(0.6))
        .accessibilityLabel(t(.conversation))
    }

    private func sendTyped() {
        guard model.canSendTyped else { return }
        typingFocused = false
        keyboardOpen = false
        model.sendTyped()
    }

    private func close() {
        model.close()
        onClose()
        dismiss()
    }
}

/// Round buttons: close, mute, keyboard and replay. Liquid Glass on iOS 26; Mute turns gold while on.
private struct RoundControlStyle: ButtonStyle {
    var size: CGFloat
    var highlighted = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(highlighted ? AdaTheme.gold2 : (isEnabled ? AdaTheme.ink : AdaTheme.dim))
            .frame(width: size, height: size)
            .contentShape(Circle())
            .adaGlass(highlighted ? .gold : .none, in: Circle(), interactive: true)
            .opacity(configuration.isPressed && !AdaGlass.isSupported ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The big emerald middle button, on emerald glass from iOS 26.
private struct MainControlStyle: ButtonStyle {
    var listening: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? AdaTheme.onAccent : AdaTheme.dim)
            .frame(width: 78, height: 78)
            .contentShape(Circle())
            .adaGlass(isEnabled ? .accent : .none, in: Circle(), interactive: true)
            .opacity(configuration.isPressed && !AdaGlass.isSupported ? 0.85 : 1)
            .shadow(color: AdaTheme.accent.opacity(isEnabled ? (listening ? 0.5 : 0.3) : 0), radius: listening ? 22 : 14)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Pieces

/// The small uppercase state label over the orb, colored by state.
private struct StatePill: View {
    let state: AdaOrb.State
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var pulse = false

    private var color: Color {
        switch state {
        case .idle: Color(hex: 0x8FB8A3)
        case .listening: Color(hex: 0x6FF5B8)
        case .thinking: Color(hex: 0x7CC9F2)
        case .speaking: AdaTheme.gold2
        case .error: Color(hex: 0xEFA79F)
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .opacity(pulse && (state == .listening || state == .thinking) ? 0.35 : 1)
            Text(label.uppercased())
                .font(.system(.caption2, design: .monospaced).weight(.medium))
                .tracking(1.6)
        }
        .foregroundStyle(color)
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .padding(.vertical, 5)
        .adaGlass(.wash(color), in: Capsule())
        .animation(.easeInOut(duration: 0.4), value: state)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// What Ada is doing right now ("Searching Gmail"), shown only while she works.
private struct WorkingPill: View {
    let text: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var pulse = false

    var body: some View {
        ZStack {
            if let text {
                HStack(spacing: 8) {
                    Circle()
                        .fill(AdaTheme.accent2)
                        .frame(width: 7, height: 7)
                        .shadow(color: AdaTheme.accent.opacity(0.8), radius: 4)
                        .opacity(pulse ? 0.4 : 1)
                    Text(text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(text)
                        .transition(.opacity)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(AdaTheme.accent2)
                .padding(.leading, 11)
                .padding(.trailing, 13)
                .padding(.vertical, 6)
                .adaGlass(.wash(AdaTheme.accent), in: Capsule())
                .frame(maxWidth: 340)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .accessibilityElement(children: .combine)
            }
        }
        .frame(minHeight: 30)
        .animation(.easeOut(duration: 0.25), value: text)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

private struct OrbButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The gold Replay answer button.
private struct ReplayButtonStyle: ButtonStyle {
    let playing: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(playing ? AdaTheme.ink : AdaTheme.gold2)
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .background(playing ? Color.clear : AdaTheme.gold.opacity(configuration.isPressed ? 0.22 : 0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(playing ? AdaTheme.line2 : AdaTheme.gold2.opacity(0.45), lineWidth: 1))
    }
}

/// Outlined buttons under the keyboard box: Mute Ada, Finish speaking, Return to chat.
private struct VoiceChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.medium))
            .foregroundStyle(AdaTheme.ink.opacity(0.85))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(AdaTheme.accent.opacity(configuration.isPressed ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
    }
}

/// Hold to talk: press to open the microphone, let go to send. A cancelled touch (a call coming in,
/// a system gesture) counts as letting go. Off, the button underneath works as a tap.
private struct HoldToTalkGesture: ViewModifier {
    let model: VoiceModeModel
    @GestureState private var pressing = false

    func body(content: Content) -> some View {
        if model.holdToTalk {
            content
                .highPriorityGesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
                .onChange(of: pressing) { _, down in down ? model.pressBegan() : model.pressEnded() }
                .accessibilityHint(VoiceText.hintHoldStart.text(model.language))
        } else {
            content
        }
    }
}

private extension View {
    func holdToTalk(_ model: VoiceModeModel) -> some View { modifier(HoldToTalkGesture(model: model)) }
}

/// Light taps for the moments you can't see: the microphone opening, a message going, something failing.
@MainActor
enum VoiceHaptics {
    static func listening() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func sent() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func failed() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
