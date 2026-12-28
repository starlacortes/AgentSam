import SwiftUI

/// "Where we left off" on a new chat: active projects, open loops and recent decisions from earlier
/// chats. Ada starts every new chat with the same digest, so nothing has to be repeated.
struct ContextDigestCard: View {
    let digest: ContextDigest
    let busy: UUID?
    let starter: (String) -> Void
    let openChat: (UUID) -> Void
    let closeLoop: (ContextDigest.Item) -> Void
    let removeDecision: (ContextDigest.Item) -> Void

    @State private var showsAll = false
    private static let shown = 3

    private var loops: [ContextDigest.Item] { showsAll ? digest.openLoops : Array(digest.openLoops.prefix(Self.shown)) }
    private var decisions: [ContextDigest.Item] { showsAll ? digest.decisions : Array(digest.decisions.prefix(Self.shown)) }
    private var hidden: Int { digest.openLoops.count - loops.count + digest.decisions.count - decisions.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let last = digest.projects.first, let topic = last.lastTopic, !topic.isEmpty {
                lastTime(project: last.name, topic: topic)
            }
            if !digest.projects.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(digest.projects, id: \.name) { project in
                        Button(project.name) { starter(String(localized: "Where are we with \(project.name)?")) }
                            .buttonStyle(DigestChipStyle())
                            .accessibilityHint(Text("Asks Ada where things stand"))
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Active projects")
            }
            if !loops.isEmpty {
                group(title: String(localized: "Open loops")) {
                    ForEach(loops) { item in loopRow(item) }
                }
            }
            if !decisions.isEmpty {
                group(title: String(localized: "Recent decisions")) {
                    ForEach(decisions) { item in decisionRow(item) }
                }
            }
            if hidden > 0 {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showsAll = true }
                } label: {
                    Text("Show \(hidden) more")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent2)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("digest.more")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaCard(cornerRadius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("newChat.digest")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Label {
                Text("Where we left off")
                    .font(AdaFont.headline)
                    .foregroundStyle(AdaTheme.bright)
            } icon: {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(AdaTheme.gold2)
            }
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let updated = digest.updatedAt {
                Text("Updated \(updated.formatted(.dateTime.month(.abbreviated).day()))")
                    .font(.caption)
                    .foregroundStyle(AdaTheme.dim)
            }
        }
    }

    private func lastTime(project: String, topic: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last time you were working on **\(project)**: \(topic)")
                .font(.subheadline)
                .foregroundStyle(AdaTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                starter(String(localized: "Where are we with \(project)?"))
            } label: {
                Label("Continue", systemImage: "arrow.turn.down.right")
            }
            .buttonStyle(AdaSecondaryButtonStyle())
            .accessibilityIdentifier("digest.continue")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AdaTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(AdaTheme.accent.opacity(0.18), lineWidth: 1))
    }

    private func group<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaSectionLabel(text: title)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, 4)
    }

    private func loopRow(_ item: ContextDigest.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .strokeBorder(AdaTheme.gold2, lineWidth: 2)
                .frame(width: 12, height: 12)
                .padding(.top, 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.text)
                    .font(.body)
                    .foregroundStyle(AdaTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                source(item, since: true)
                HStack(spacing: 10) {
                    Button("Pick up") { starter(String(localized: "Let’s pick up: \(item.text)")) }
                        .buttonStyle(AdaSecondaryButtonStyle())
                    Button {
                        closeLoop(item)
                    } label: {
                        Label("Done", systemImage: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AdaTheme.secondaryText)
                            .frame(minHeight: 36)
                    }
                    .disabled(busy == item.id)
                    .accessibilityLabel("Mark done")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Pick up")) { starter(String(localized: "Let’s pick up: \(item.text)")) }
        .accessibilityAction(named: Text("Mark done")) { closeLoop(item) }
    }

    private func decisionRow(_ item: ContextDigest.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(AdaTheme.accent)
                .frame(width: 10, height: 10)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.text)
                    .font(.body)
                    .foregroundStyle(AdaTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                source(item, since: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                removeDecision(item)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AdaTheme.dim)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy == item.id)
            .accessibilityLabel("Remove")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Remove")) { removeDecision(item) }
    }

    @ViewBuilder
    private func source(_ item: ContextDigest.Item, since: Bool) -> some View {
        let day = item.createdAt.formatted(.dateTime.month(.abbreviated).day())
        HStack(spacing: 4) {
            Text(since ? String(localized: "since \(day)") : day)
            if let id = item.conversationID, let title = item.conversationTitle, !title.isEmpty {
                Text(verbatim: "·").accessibilityHidden(true)
                Button {
                    openChat(id)
                } label: {
                    Text(title)
                        .underline()
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens that chat"))
            }
        }
        .font(.caption)
        .foregroundStyle(AdaTheme.secondaryText)
    }
}

private struct DigestChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AdaTheme.accent2)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(AdaTheme.accent.opacity(configuration.isPressed ? 0.18 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(AdaTheme.accent.opacity(0.3), lineWidth: 1))
    }
}
