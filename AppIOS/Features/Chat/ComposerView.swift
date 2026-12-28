import SwiftUI

struct ComposerView: View {
    @Binding var draft: String
    var attachments: [PendingAttachment] = []
    var removeAttachment: (String) -> Void = { _ in }
    let isSending: Bool
    let isRunning: Bool
    let isStopping: Bool
    let send: () -> Void
    let stop: () -> Void

    @FocusState private var focused: Bool
    private var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && !isSending && !isRunning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            AttachmentChip(attachment: attachment, isSending: isSending) {
                                removeAttachment(attachment.id)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                }
                .accessibilityIdentifier("chat.attachments")
            }
            inputRow
        }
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
            TextField("Message Ada", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .foregroundStyle(AdaTheme.ink)
                .padding(.leading, 14)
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

private struct AttachmentChip: View {
    let attachment: PendingAttachment
    let isSending: Bool
    let remove: () -> Void
    @ScaledMetric private var chipNameWidth: CGFloat = 160

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.systemImage)
                .foregroundStyle(AdaTheme.accent)
            Text(attachment.name)
                .font(.footnote)
                .foregroundStyle(AdaTheme.ink)
                .lineLimit(1)
                .frame(maxWidth: chipNameWidth, alignment: .leading)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .accessibilityLabel("Remove \(attachment.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AdaTheme.panel2, in: Capsule())
        .overlay(Capsule().strokeBorder(AdaTheme.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.attachment")
    }
}
