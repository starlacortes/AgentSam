import SwiftUI

struct ComposerView: View {
    @Binding var draft: String
    /// Photos and files for the next message, with the + menu. Nil hides attaching.
    var tray: AttachmentTray?
    let isSending: Bool
    let isRunning: Bool
    let isStopping: Bool
    let send: () -> Void
    let stop: () -> Void

    @FocusState private var focused: Bool
    private var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(tray?.isEmpty ?? true)) && !isSending && !isRunning
    }

    @Namespace private var glass

    var body: some View {
        // Liquid Glass on iOS 26 like Messages: a round + button, the message box, and a round
        // send button that morphs into Stop, grouped so they blend. Solid panels before iOS 26.
        AdaGlassGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                if let tray {
                    AttachButton(tray: tray, disabled: isSending)
                }
                messageBox
                actionButton
            }
        }
        .animation(.snappy(duration: 0.25), value: tray?.items.count)
        .animation(.easeOut(duration: 0.2), value: tray?.refusal)
        .animation(.smooth(duration: 0.3), value: isRunning)
        // A tap for each photo or file added, and a buzz when an upload fails.
        .sensoryFeedback(.impact(weight: .light), trigger: tray?.addedCount ?? 0)
        .sensoryFeedback(.error, trigger: tray?.failureCount ?? 0)
        .frame(maxWidth: AdaTheme.readingWidth)
        .padding(.horizontal, AdaSpace.m)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background {
            // Before iOS 26: fades the chat out under the composer, like the web's gradient.
            // From iOS 26 the system scroll edge effect does this.
            if !AdaGlass.isSupported {
                LinearGradient(
                    stops: [.init(color: AdaTheme.background.opacity(0), location: 0), .init(color: AdaTheme.background, location: 0.35)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    /// Chips for what's attached, then the text field, in one rounded box.
    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tray {
                AttachmentRefusalNote(tray: tray)
                if !tray.isEmpty {
                    AttachmentChipsRow(tray: tray, isSending: isSending)
                }
            }
            TextField("Message Ada", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .foregroundStyle(AdaTheme.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: buttonSide)
                .accessibilityIdentifier("chat.composer")
        }
        .adaGlass(.smoked, in: RoundedRectangle(cornerRadius: boxRadius, style: .continuous))
        // Emerald ring while typing, like the web composer.
        .overlay(
            RoundedRectangle(cornerRadius: boxRadius, style: .continuous)
                .strokeBorder(AdaTheme.accent.opacity(focused ? 0.45 : 0), lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    @ViewBuilder
    private var actionButton: some View {
        if isRunning {
            Button(action: stop) {
                ZStack {
                    if isStopping {
                        ProgressView().tint(AdaTheme.ink)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.subheadline.weight(.bold))
                    }
                }
            }
            .buttonStyle(AdaGlassCircleButtonStyle(size: buttonSide))
            .adaGlassID("composer.action", in: glass)
            .disabled(isStopping)
            .accessibilityLabel(isStopping ? "Stopping reply" : "Stop reply")
            .accessibilityIdentifier("chat.stop")
        } else {
            let live = canSend || isSending
            Button(action: send) {
                ZStack {
                    if isSending {
                        ProgressView().tint(AdaTheme.onAccent)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.body.weight(.bold))
                    }
                }
            }
            .buttonStyle(AdaGlassCircleButtonStyle(size: buttonSide, tint: live ? .accent : .none, foreground: AdaTheme.onAccent))
            .adaGlassID("composer.action", in: glass)
            .disabled(!canSend)
            .accessibilityLabel("Send message")
            .accessibilityIdentifier("chat.send")
        }
    }

    /// Fully round while the box is one line high.
    private var boxRadius: CGFloat { buttonSide / 2 }

    @ScaledMetric private var buttonSide: CGFloat = 44
}
