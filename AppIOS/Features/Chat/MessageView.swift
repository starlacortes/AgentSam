import SwiftUI

struct MessageView: View {
    let message: ConversationMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message.role == .user ? "You" : "Ada")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AdaTheme.secondaryText)

            switch (message.role, message.status) {
            case (.assistant, .running):
                WorkProgressView(message: message)
            case (.assistant, .failed):
                Label(message.text.isEmpty ? "Ada could not complete this reply." : message.text,
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color(uiColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            default:
                if message.role == .user {
                    Text(message.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    MarkdownView(source: message.text)
                }
            }

            if message.status == .complete {
                Text("Completed")
                    .font(.caption2)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.\(message.id.uuidString)")
    }

    private var background: Color {
        message.role == .user
            ? AdaTheme.accent.opacity(0.12)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }
}
