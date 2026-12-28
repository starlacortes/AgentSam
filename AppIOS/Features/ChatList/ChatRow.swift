import SwiftUI

/// One chat in the list, readable at a glance: a status mark (working or unread), the title,
/// when it last changed, and its project when the list shows every project.
struct ChatRow: View {
    let conversation: ConversationSummary
    var unread = false
    var showsProject = true
    /// Words to bold in the title while searching.
    var query = ""
    var archived = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var markColumn: CGFloat = 12

    private var title: String { ChatGrouping.displayTitle(conversation.title) }
    private var time: String { ChatGrouping.shortTime(conversation.updatedAt) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            statusMark
                .frame(width: markColumn)
            VStack(alignment: .leading, spacing: 5) {
                if typeSize.isAccessibilitySize {
                    titleText
                    timeText
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        titleText
                            .frame(maxWidth: .infinity, alignment: .leading)
                        timeText
                    }
                }
                detailLine
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusMark: some View {
        // Read last by VoiceOver, after the title and time.
        if conversation.running {
            RunningDot()
                .accessibilityLabel("Ada is working")
                .accessibilitySortPriority(-1)
        } else if unread {
            Circle()
                .fill(AdaTheme.gold2)
                .frame(width: markColumn * 0.7, height: markColumn * 0.7)
                .accessibilityElement()
                .accessibilityLabel("Unread")
                .accessibilitySortPriority(-1)
        } else {
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private var titleText: some View {
        Group {
            if query.isEmpty {
                Text(title)
            } else {
                Text(ChatGrouping.highlighted(title, query: query))
            }
        }
        .font(.body.weight(unread ? .semibold : .medium))
        .foregroundStyle(unread || conversation.running ? AdaTheme.bright : AdaTheme.ink)
        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
        .multilineTextAlignment(.leading)
    }

    private var timeText: some View {
        Text(time)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(unread ? AdaTheme.gold2 : AdaTheme.dim)
            .lineLimit(1)
            .layoutPriority(1)
            .accessibilityLabel(Text("Updated \(conversation.updatedAt.formatted(.relative(presentation: .named)))"))
    }

    @ViewBuilder
    private var detailLine: some View {
        let project = ChatGrouping.displayProject(conversation.projectName)
        let parts = (showsProject || archived) || conversation.running
        if parts {
            HStack(spacing: 6) {
                if showsProject || archived {
                    Label {
                        Text(project)
                    } icon: {
                        Image(systemName: archived ? "archivebox" : "folder")
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AdaTheme.secondaryText)
                    .lineLimit(1)
                    .accessibilityLabel(archived
                        ? Text("Archived, project \(project)")
                        : Text("Project \(project)"))
                }
                if conversation.running {
                    if showsProject || archived {
                        Text(verbatim: "·").font(.caption).foregroundStyle(AdaTheme.dim).accessibilityHidden(true)
                    }
                    Text("Ada is working…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// A small emerald dot that pulses while Ada is replying. Holds still when Reduce Motion is on.
struct RunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    @ScaledMetric private var side: CGFloat = 8

    var body: some View {
        Circle()
            .fill(AdaTheme.accent)
            .frame(width: side, height: side)
            .overlay(
                Circle()
                    .stroke(AdaTheme.accent.opacity(0.5), lineWidth: 2)
                    .scaleEffect(pulsing ? 2.2 : 1)
                    .opacity(pulsing ? 0 : 1)
            )
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulsing = true }
            }
            .accessibilityElement()
    }
}

/// The note at the bottom of the list after an archive, restore, delete or failure.
struct ChatNoticeToast: View {
    let notice: ChatLibrary.Notice
    var undo: (() -> Void)?
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(notice.kind == .failed ? AdaTheme.danger : AdaTheme.gold2)
                .accessibilityHidden(true)
            Text(notice.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AdaTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let undo {
                Button("Undo", action: undo)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AdaTheme.accent2)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("chatList.undo")
            } else {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: AdaTheme.readingWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatList.notice")
    }

    private var icon: String {
        switch notice.kind {
        case .archived: "archivebox.fill"
        case .restored: "tray.and.arrow.up.fill"
        case .deleted: "trash.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }
}
