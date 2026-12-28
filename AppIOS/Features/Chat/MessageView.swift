import SwiftUI

/// Your messages sit in a right-aligned bubble; Ada's replies read as plain text on the background,
/// like the web chat. Status shows only while Ada works or when a reply failed.
struct MessageView: View {
    let message: ConversationMessage
    /// Lets this reply's choice card take answers; nil draws it folded, as it was answered.
    var choice: ChoiceCardContext?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if message.role == .user {
                userMessage
            } else {
                assistantMessage
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.\(message.id.uuidString)")
    }

    private var userMessage: some View {
        HStack {
            Spacer(minLength: 44)
            VStack(alignment: .trailing, spacing: 6) {
                SentAttachmentsView(message: message)
                if !message.text.isEmpty || !message.hasAttachments {
                    userBubble
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var userBubble: some View {
        userContent
            .foregroundStyle(AdaTheme.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15)
            .padding(.vertical, 11)
            .background(AdaTheme.userBubble, in: UnevenRoundedRectangle(
                topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 5, topTrailingRadius: 16,
                style: .continuous
            ))
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 5, topTrailingRadius: 16,
                    style: .continuous
                )
                .strokeBorder(AdaTheme.line2.opacity(0.7), lineWidth: 1)
            )
    }

    /// The message text, or the answers to a choice card drawn as a compact list.
    @ViewBuilder private var userContent: some View {
        if let answer = message.choiceReply, !answer.items.isEmpty {
            ChoiceReplyCard(answer: answer)
        } else {
            Text(message.text)
                .accessibilityLabel("You: \(message.text)")
        }
    }

    private var assistantMessage: some View {
        HStack(alignment: .top, spacing: 10) {
            // At accessibility text sizes the avatar column would squeeze the reply; give the text the full width.
            if !dynamicTypeSize.isAccessibilitySize {
                AdaAvatar()
            }
            VStack(alignment: .leading, spacing: 8) {
                switch message.status {
                case .running:
                    WorkProgressView(message: message)
                case .failed:
                    Label(message.text.isEmpty ? String(localized: "Ada could not complete this reply.") : message.text,
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(AdaTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AdaTheme.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                case .complete:
                    MarkdownView(source: message.text)
                        .foregroundStyle(AdaTheme.ink)
                    AdaFilesRow(fileIDs: message.fileIDs)
                    MessageCardsView(message: message, choice: choice)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Ada's small round avatar beside her replies, like the web chat's.
struct AdaAvatar: View {
    @ScaledMetric private var side: CGFloat = 28

    var body: some View {
        Text("A")
            .font(.custom(AdaFont.Weight.bold.fontName, fixedSize: side * 0.42))
            .foregroundStyle(AdaTheme.accent2)
            .frame(width: side, height: side)
            .background(
                RadialGradient(colors: [AdaTheme.accent.opacity(0.17), .clear], center: UnitPoint(x: 0.35, y: 0.2), startRadius: 0, endRadius: side),
                in: Circle()
            )
            .background(AdaTheme.panel, in: Circle())
            .overlay(Circle().strokeBorder(AdaTheme.accent.opacity(0.38), lineWidth: 1))
            .accessibilityLabel("Ada")
    }
}
