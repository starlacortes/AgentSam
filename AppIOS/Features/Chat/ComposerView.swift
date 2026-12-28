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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tray {
                AttachmentRefusalNote(tray: tray)
                if !tray.isEmpty {
                    AttachmentChipsRow(tray: tray, isSending: isSending)
                }
            }
            inputRow
        }
        .animation(.snappy(duration: 0.25), value: tray?.items.count)
        .animation(.easeOut(duration: 0.2), value: tray?.refusal)
        // A tap for each photo or file added, and a buzz when an upload fails.
        .sensoryFeedback(.impact(weight: .light), trigger: tray?.addedCount ?? 0)
        .sensoryFeedback(.error, trigger: tray?.failureCount ?? 0)
        // One box like the web composer: field color, hairline border, emerald ring while typing.
        .background(AdaTheme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(focused ? AdaTheme.accent.opacity(0.4) : AdaTheme.line2, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .frame(maxWidth: AdaTheme.readingWidth)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background {
            // Fades the chat out under the composer, like the web's gradient.
            LinearGradient(
                stops: [.init(color: AdaTheme.background.opacity(0), location: 0), .init(color: AdaTheme.background, location: 0.35)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let tray {
                AttachButton(tray: tray, disabled: isSending)
                    .padding(.leading, 8)
                    .padding(.bottom, 8)
            }
            TextField("Message Ada", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .foregroundStyle(AdaTheme.ink)
                .padding(.leading, tray == nil ? 14 : 0)
                .padding(.vertical, 13)
                .accessibilityIdentifier("chat.composer")

            Group {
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
                        .frame(width: buttonSide, height: buttonSide)
                        .foregroundStyle(AdaTheme.ink)
                        .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
                    }
                    .disabled(isStopping)
                    .accessibilityLabel(isStopping ? "Stopping reply" : "Stop reply")
                    .accessibilityIdentifier("chat.stop")
                } else {
                    Button(action: send) {
                        ZStack {
                            if isSending {
                                ProgressView().tint(AdaTheme.onAccent)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.subheadline.weight(.bold))
                            }
                        }
                        .frame(width: buttonSide, height: buttonSide)
                        .foregroundStyle(canSend || isSending ? AdaTheme.onAccent : AdaTheme.dim)
                        .background(canSend || isSending ? AdaTheme.accent : AdaTheme.disabledFill,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("chat.send")
                }
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
            .padding(.bottom, 8)
        }
    }

    @ScaledMetric private var buttonSide: CGFloat = 34
}
