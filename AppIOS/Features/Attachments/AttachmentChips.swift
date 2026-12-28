import SwiftUI

/// The composer's row of attachments waiting to go: a thumbnail or type badge, the name, and how the upload is
/// going. Tap to preview; the × removes; a failed one shows Retry.
struct AttachmentChipsRow: View {
    let tray: AttachmentTray
    let isSending: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tray.items) { item in
                    AttachmentChip(item: item, isSending: isSending, remove: { tray.remove(id: item.id) }, retry: { tray.retry(id: item.id) })
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .animation(.snappy(duration: 0.25), value: tray.items.map(\.id))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(summary)
        .accessibilityIdentifier("chat.attachments")
    }

    private var summary: String {
        String(localized: "Attachments: \(tray.items.count)")
    }
}

private struct AttachmentChip: View {
    let item: AttachmentTray.Item
    let isSending: Bool
    let remove: () -> Void
    let retry: () -> Void

    @Environment(\.attachmentLibrary) private var library
    @State private var thumbnail: UIImage?
    @ScaledMetric private var thumb: CGFloat = 36
    @ScaledMetric private var nameWidth: CGFloat = 132

    private var failed: Bool { if case .failed = item.phase { return true } else { return false } }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: preview) {
                HStack(spacing: 8) {
                    leading
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.attachment.name)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(AdaTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(statusLine)
                            .font(.caption2)
                            .foregroundStyle(failed ? AdaTheme.danger : AdaTheme.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: nameWidth, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // VoiceOver hears the chip with its state here, then Retry and Remove as their own buttons.
            .accessibilityLabel(accessibilityText)
            .accessibilityHint("Shows a preview.")
            .accessibilityAction(named: Text("Remove")) { if !isSending { remove() } }
            .modifier(RetryAction(enabled: failed, retry: retry))
            .accessibilityIdentifier("chat.attachment")

            if failed {
                Button(action: retry) {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(AdaTheme.accent2)
                        .frame(width: 28, height: 28)
                        .background(AdaTheme.accent.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry upload")
                .accessibilityIdentifier("chat.attachment.retry")
            }
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AdaTheme.secondaryText)
                    .frame(width: 28, height: 28)
                    .background(AdaTheme.background.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .accessibilityLabel("Remove \(item.attachment.name)")
            .accessibilityIdentifier("chat.attachment.remove")
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(failed ? AdaTheme.danger.opacity(0.7) : AdaTheme.line2, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .task(id: item.attachment.fileURL) {
            guard item.isPhoto, thumbnail == nil else { return }
            thumbnail = await library?.thumbnail(local: item.attachment.fileURL)
        }
    }

    @ViewBuilder
    private var leading: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: thumb, height: thumb)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AdaTheme.accent.opacity(0.1))
                    .frame(width: thumb, height: thumb)
                    .overlay {
                        if item.isPhoto {
                            Image(systemName: "photo").foregroundStyle(AdaTheme.accent2)
                        } else {
                            FileBadge(name: item.attachment.name)
                        }
                    }
            }
            switch item.phase {
            case .uploading(let fraction):
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.black.opacity(0.45))
                    .frame(width: thumb, height: thumb)
                ProgressRing(fraction: fraction)
                    .frame(width: thumb * 0.62, height: thumb * 0.62)
            case .failed:
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.black.opacity(0.45))
                    .frame(width: thumb, height: thumb)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.danger)
            case .ready, .waiting:
                EmptyView()
            }
        }
        .frame(width: thumb, height: thumb)
        .accessibilityHidden(true)
    }

    private var statusLine: String {
        switch item.phase {
        case .waiting: return item.bytes > 0 ? AttachmentRules.sizeLabel(item.bytes) : String(localized: "Ready to send")
        case .uploading(let fraction): return String(localized: "Uploading \(fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .ready:
            if item.isExisting { return String(localized: "From the project") }
            return String(localized: "Ready · \(AttachmentRules.sizeLabel(item.bytes))")
        case .failed: return String(localized: "Upload failed. Tap retry.")
        }
    }

    private var accessibilityText: String {
        let kind = item.isPhoto ? String(localized: "Photo") : String(localized: "File")
        return "\(kind), \(item.attachment.name), \(statusLine)"
    }

    private func preview() {
        guard let library else { return }
        if item.isExisting, let id = item.uploadedID {
            Task { await library.openFile(id) }
        } else {
            library.openLocal(item.attachment.fileURL)
        }
    }
}

private struct RetryAction: ViewModifier {
    let enabled: Bool
    let retry: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text("Retry upload"), retry)
        } else {
            content
        }
    }
}

/// A circular upload progress indicator.
struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.04, fraction))
                .stroke(AdaTheme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: fraction)
        }
    }
}

/// "PDF", "CSV": a file's type at a glance.
struct FileBadge: View {
    let name: String

    var body: some View {
        Text(AttachmentRules.badge(for: name))
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .foregroundStyle(AdaTheme.onAccent)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(AdaTheme.accent2, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityHidden(true)
    }
}

/// A one-line note above the composer when something couldn't be attached. Goes away by itself.
struct AttachmentRefusalNote: View {
    let tray: AttachmentTray

    var body: some View {
        if let refusal = tray.refusal {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(AdaTheme.gold)
                    .accessibilityHidden(true)
                Text(refusal.message)
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button { tray.dismissRefusal() } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat.attachmentNotice")
            .transition(.opacity)
            .task(id: refusal) {
                try? await Task.sleep(for: .seconds(6))
                if tray.refusal == refusal { tray.dismissRefusal() }
            }
            .onAppear { UIAccessibility.post(notification: .announcement, argument: refusal.message) }
        }
    }
}
