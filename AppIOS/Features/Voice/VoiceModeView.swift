import SwiftUI
import UIKit

/// Full-screen voice mode, like the web's: the orb, what Ada is doing, the chat beside the orb once there
/// is one (under it in portrait), and a keyboard box for when talking isn't convenient.
struct VoiceModeView: View {
    @SwiftUI.State private var model: VoiceModeModel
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

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height && geometry.size.width > 600
            VStack(spacing: 0) {
                header
                Group {
                    if hasChat, wide {
                        HStack(spacing: 0) {
                            stage(orbSize: min(170, geometry.size.height * 0.34), compact: false)
                                .frame(maxWidth: .infinity)
                            Rectangle().fill(AdaTheme.line).frame(width: 1)
                            chat.frame(width: min(480, geometry.size.width * 0.46))
                        }
                    } else if hasChat {
                        VStack(spacing: 0) {
                            stage(orbSize: 104, compact: true)
                            Rectangle().fill(AdaTheme.line).frame(height: 1)
                            chat
                        }
                    } else {
                        ScrollView {
                            stage(orbSize: min(200, geometry.size.width * 0.5), compact: false)
                                .frame(minHeight: max(0, geometry.size.height - 230))
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .frame(maxHeight: .infinity)
                controls
            }
        }
        .background(background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .onDisappear { model.close() }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app stops the microphone and Ada's voice.
            if phase == .background { model.hush(); model.typing() }
        }
        .onChange(of: model.orbState) { _, state in
            if state == .error { VoiceHaptics.failed() }
        }
    }

    private var background: some View {
        ZStack {
            Color(hex: 0x080E0B)
            RadialGradient(colors: [AdaTheme.accent.opacity(0.075), .clear], center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: 420)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 11) {
            AdaMark(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(t(.title))
                    .font(AdaFont.headline)
                    .foregroundStyle(AdaTheme.bright)
                Text(t(.subtitle))
                    .font(.caption)
                    .foregroundStyle(AdaTheme.dim)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(AdaTheme.secondaryText)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(t(.returnToChat))
            .accessibilityIdentifier("voice.close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .overlay(alignment: .bottom) { Rectangle().fill(AdaTheme.line).frame(height: 1) }
    }

    // MARK: - Stage

    private func stage(orbSize: CGFloat, compact: Bool) -> some View {
        VStack(spacing: 0) {
            StatePill(state: model.orbState, label: t(model.stateLabel))
                .padding(.bottom, compact ? 12 : 26)

            Button(action: model.orbTapped) {
                AdaOrb(state: model.orbState, size: orbSize, level: { model.level() })
                    .padding(orbSize * 0.2)
                    .contentShape(Circle())
            }
            .buttonStyle(OrbButtonStyle())
            .disabled(model.orbDisabled)
            .accessibilityLabel(t(model.orbLabel))
            .accessibilityValue(t(model.stateLabel))
            .accessibilityIdentifier("voice.orb")
            .padding(.vertical, -orbSize * 0.2 + (compact ? 6 : 14))

            WorkingPill(text: model.working)
                .padding(.vertical, compact ? 4 : 8)

            Text(t(model.heading))
                .font(compact ? AdaFont.title3 : AdaFont.title)
                .foregroundStyle(AdaTheme.bright)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            if !model.said.isEmpty, !hasChat, model.phase != .listening {
                (Text(t(.you).uppercased()).font(AdaFont.kicker).foregroundStyle(AdaTheme.dim) + Text("  ") + Text(model.said).foregroundStyle(AdaTheme.ink))
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
            }

            if model.phase == .listening, !model.transcript.isEmpty {
                Text(model.transcript)
                    .font(compact ? .footnote : .subheadline)
                    .foregroundStyle(AdaTheme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(compact ? 2 : 5)
                    .padding(.top, compact ? 4 : 12)
            } else if let hint = model.hint {
                Text(t(hint))
                    .font(compact ? .footnote : .subheadline)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.top, compact ? 4 : 12)
            }

            if model.showReplay {
                let playing = model.phase == .speaking
                Button {
                    playing ? model.hush() : model.replay()
                } label: {
                    Label(playing ? t(.stop) : t(.replay), systemImage: playing ? "stop.fill" : "play.fill")
                }
                .buttonStyle(ReplayButtonStyle(playing: playing))
                .padding(.top, compact ? 10 : 16)
                .accessibilityLabel(playing ? t(.orbStopSpeaking) : t(.replay))
                .accessibilityIdentifier("voice.replay")
                .transition(.opacity)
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
        .padding(.horizontal, 20)
        .padding(.vertical, compact ? 14 : 24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.25), value: model.showReplay)
    }

    // MARK: - Chat beside the orb

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(messages) { message in
                        MessageView(message: message).id(message.id)
                    }
                }
                .padding(16)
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

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard")
                    .foregroundStyle(AdaTheme.dim)
                    .accessibilityHidden(true)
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
                        .font(.body.weight(.semibold))
                        .foregroundStyle(model.canSendTyped ? AdaTheme.accent : AdaTheme.dim)
                        .frame(width: 36, height: 36)
                }
                .disabled(!model.canSendTyped)
                .accessibilityLabel(t(.send))
                .accessibilityIdentifier("voice.send")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(typingFocused ? AdaTheme.accent.opacity(0.45) : AdaTheme.line2, lineWidth: 1))

            // Return to chat is also the X in the header, so it is the first to go when the row is full.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { controlButtons(withReturn: true) }
                HStack(spacing: 8) { controlButtons(withReturn: false) }
                VStack(spacing: 8) { controlButtons(withReturn: false) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func controlButtons(withReturn: Bool) -> some View {
        Button(action: model.toggleMute) {
            Label(model.muted ? t(.unmute) : t(.mute), systemImage: model.muted ? "speaker.slash" : "speaker.wave.2")
        }
        .buttonStyle(VoiceChipStyle())
        .accessibilityAddTraits(model.muted ? .isSelected : [])
        .accessibilityIdentifier("voice.mute")
        if model.phase == .listening {
            Button(action: model.orbTapped) {
                Label(t(.finishSpeaking), systemImage: "stop")
            }
            .buttonStyle(VoiceChipStyle())
            .accessibilityIdentifier("voice.finish")
        }
        if withReturn {
            Button(t(.returnToChat), action: close)
                .buttonStyle(VoiceChipStyle())
                .accessibilityIdentifier("voice.return")
        }
    }

    private func sendTyped() {
        guard model.canSendTyped else { return }
        typingFocused = false
        model.sendTyped()
    }

    private func close() {
        model.close()
        onClose()
        dismiss()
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
        .background(color.opacity(0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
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
                .background(AdaTheme.accent.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(AdaTheme.accent.opacity(0.45), lineWidth: 1))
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

/// Light taps for the moments you can't see: the microphone opening, a message going, something failing.
@MainActor
enum VoiceHaptics {
    static func listening() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func sent() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func failed() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
