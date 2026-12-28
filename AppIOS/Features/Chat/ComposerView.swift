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
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            AttachmentChip(attachment: attachment, isSending: isSending) {
                                removeAttachment(attachment.id)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .accessibilityIdentifier("chat.attachments")
            }
            inputRow
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.regularMaterial)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message Ada", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                .accessibilityIdentifier("chat.composer")

            if isRunning {
                Button(action: stop) {
                    if isStopping {
                        ProgressView()
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.headline)
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isStopping)
                .accessibilityLabel(isStopping ? "Stopping reply" : "Stop reply")
                .accessibilityIdentifier("chat.stop")
            } else {
                Button(action: send) {
                    if isSending {
                        ProgressView()
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.headline.weight(.bold))
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canSend)
                .accessibilityLabel("Send message")
                .accessibilityIdentifier("chat.send")
            }
        }
        .padding(.horizontal, 14)
    }
}

private struct AttachmentChip: View {
    let attachment: PendingAttachment
    let isSending: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.systemImage)
                .foregroundStyle(AdaTheme.accent)
            Text(attachment.name)
                .font(.footnote)
                .lineLimit(1)
                .frame(maxWidth: 160, alignment: .leading)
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
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.attachment")
    }
}
