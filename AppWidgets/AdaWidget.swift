import SwiftUI
import WidgetKit

// MARK: Timeline

struct AdaWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: AdaWidgetSnapshot

    var signedIn: Bool { snapshot.signedIn }
    var approvals: [AdaWidgetSnapshot.Approval] { snapshot.waiting(at: date) }
    var waitingCount: Int { snapshot.waitingCount(at: date) }

    /// Where a tap on the whole widget goes: the newest approval when one is waiting on the Lock Screen,
    /// otherwise straight into a voice chat.
    var mainLink: URL { AdaLinks.voice }
    var approvalLink: URL { approvals.first.map { AdaLinks.chat($0.conversationID) } ?? AdaLinks.voice }

    static let preview = AdaWidgetEntry(date: Date(), snapshot: AdaWidgetSnapshot(signedIn: true, approvals: []))
}

struct AdaWidgetProvider: TimelineProvider {
    var store: AdaWidgetStore? = AdaWidgetStore.shared()

    func placeholder(in context: Context) -> AdaWidgetEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (AdaWidgetEntry) -> Void) {
        completion(context.isPreview ? .preview : entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AdaWidgetEntry>) -> Void) {
        let now = Date()
        let current = entry(at: now)
        // The app redraws the widget whenever approvals change. On its own, the widget only needs to look
        // again when a waiting approval expires.
        var entries = [current]
        if let next = current.snapshot.nextChange(after: now) {
            entries.append(AdaWidgetEntry(date: next, snapshot: current.snapshot))
        }
        completion(Timeline(entries: entries, policy: .never))
    }

    private func entry(at date: Date) -> AdaWidgetEntry {
        // No snapshot yet (the app hasn't opened since installing): offer voice, which signs in if needed.
        AdaWidgetEntry(date: date, snapshot: store?.readSnapshot() ?? AdaWidgetSnapshot(signedIn: true, approvals: []))
    }
}

// MARK: Widget

struct AdaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AdaWidgetStore.widgetKind, provider: AdaWidgetProvider()) { entry in
            AdaWidgetView(entry: entry)
                .containerBackground(for: .widget) { AdaWidgetPalette.backgroundGradient }
        }
        .configurationDisplayName("Ada")
        .description("Talk to Ada with one tap, and see when she's waiting for your approval.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

/// Ada's colors, the same values as the app's AdaTheme (the widget can't use the app's code).
enum AdaWidgetPalette {
    static let background = Color(red: 0x0A / 255, green: 0x10 / 255, blue: 0x0D / 255)
    static let tileTop = Color(red: 0x14 / 255, green: 0x36 / 255, blue: 0x1F / 255)
    static let tileBottom = Color(red: 0x0B / 255, green: 0x24 / 255, blue: 0x18 / 255)
    static let bright = Color(red: 0xF2 / 255, green: 0xF7 / 255, blue: 0xF2 / 255)
    static let secondary = Color(red: 0x93 / 255, green: 0xA8 / 255, blue: 0x9A / 255)
    static let accent = Color(red: 0x4A / 255, green: 0xD9 / 255, blue: 0x9E / 255)
    static let onAccent = Color(red: 0x08 / 255, green: 0x24 / 255, blue: 0x17 / 255)
    static let gold = Color(red: 0xD4 / 255, green: 0xB8 / 255, blue: 0x78 / 255)

    static var backgroundGradient: some View {
        LinearGradient(colors: [Color(red: 0x10 / 255, green: 0x1F / 255, blue: 0x17 / 255), background], startPoint: .top, endPoint: .bottom)
    }
}

struct AdaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AdaWidgetEntry

    var body: some View {
        switch family {
        case .accessoryCircular: AdaCircularView(entry: entry)
        case .accessoryRectangular: AdaRectangularView(entry: entry)
        case .accessoryInline: AdaInlineView(entry: entry)
        case .systemMedium: AdaMediumView(entry: entry)
        default: AdaSmallView(entry: entry)
        }
    }
}

// MARK: Home Screen

/// The gold "A" on its green tile.
struct AdaWidgetMark: View {
    var size: CGFloat = 30

    var body: some View {
        Text(verbatim: "A")
            .font(.custom("AvenirNext-Bold", fixedSize: size * 0.54))
            .foregroundStyle(AdaWidgetPalette.gold)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [AdaWidgetPalette.tileTop, AdaWidgetPalette.tileBottom], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(AdaWidgetPalette.gold.opacity(0.45), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A gold count of approvals, such as "2 waiting".
struct AdaWaitingBadge: View {
    let count: Int

    var body: some View {
        Label {
            Text("\(count) waiting")
        } icon: {
            Image(systemName: "checkmark.seal.fill")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(AdaWidgetPalette.gold)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// Small: one big tap target that starts a voice chat, with the waiting count under it.
struct AdaSmallView: View {
    let entry: AdaWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                AdaWidgetMark(size: 30)
                Spacer(minLength: 0)
                if entry.signedIn, entry.waitingCount > 0 {
                    Text(entry.waitingCount, format: .number)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(AdaWidgetPalette.onAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AdaWidgetPalette.gold, in: Capsule())
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 6)
            Image(systemName: "waveform")
                .font(.title2.weight(.semibold))
                .foregroundStyle(AdaWidgetPalette.accent)
                .accessibilityHidden(true)
            Text(entry.signedIn ? "Talk to Ada" : "Open Ada")
                .font(.headline)
                .foregroundStyle(AdaWidgetPalette.bright)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Group {
                if !entry.signedIn {
                    Text("Sign in to start")
                } else if entry.waitingCount > 0 {
                    Text("\(entry.waitingCount) waiting for you")
                } else {
                    Text("Tap to start talking")
                }
            }
            .font(.caption)
            .foregroundStyle(entry.waitingCount > 0 && entry.signedIn ? AdaWidgetPalette.gold : AdaWidgetPalette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AdaWidgetSpeech.small(entry))
        .accessibilityAddTraits(.isButton)
        .widgetURL(AdaLinks.voice)
    }
}

/// Medium: Talk to Ada on the left; the newest approvals (each opens its chat) or New chat on the right.
struct AdaMediumView: View {
    let entry: AdaWidgetEntry

    var body: some View {
        HStack(spacing: 12) {
            Link(destination: AdaLinks.voice) {
                VStack(alignment: .leading, spacing: 4) {
                    AdaWidgetMark(size: 28)
                    Spacer(minLength: 4)
                    Image(systemName: "waveform")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(AdaWidgetPalette.onAccent)
                        .accessibilityHidden(true)
                    Text(entry.signedIn ? "Talk to Ada" : "Open Ada")
                        .font(.headline)
                        .foregroundStyle(AdaWidgetPalette.onAccent)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(AdaWidgetPalette.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .accessibilityLabel(Text(entry.signedIn ? "Talk to Ada" : "Open Ada"))
            .accessibilityHint(Text("Opens a voice chat"))

            VStack(alignment: .leading, spacing: 8) {
                if !entry.signedIn {
                    Text("Open Ada to sign in, then your approvals show here.")
                        .font(.caption)
                        .foregroundStyle(AdaWidgetPalette.secondary)
                    Spacer(minLength: 0)
                } else if entry.approvals.isEmpty {
                    Label("Nothing waiting", systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaWidgetPalette.bright)
                        .lineLimit(1)
                    Text("Ada will show approvals here when she needs a yes.")
                        .font(.caption)
                        .foregroundStyle(AdaWidgetPalette.secondary)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                } else {
                    AdaWaitingBadge(count: entry.waitingCount)
                        .accessibilityLabel(Text("\(entry.waitingCount) approvals waiting"))
                    ForEach(entry.approvals.prefix(2)) { approval in
                        Link(destination: AdaLinks.chat(approval.conversationID)) {
                            Text(approval.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AdaWidgetPalette.bright)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityLabel(Text("Approval: \(approval.title)"))
                        .accessibilityHint(Text("Opens the chat to approve or deny"))
                    }
                    Spacer(minLength: 0)
                }
                Link(destination: AdaLinks.newChat) {
                    Label("New chat", systemImage: "square.and.pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaWidgetPalette.accent)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Lock Screen

struct AdaCircularView: View {
    let entry: AdaWidgetEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if entry.signedIn, entry.waitingCount > 0 {
                VStack(spacing: 0) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption)
                        .widgetAccentable()
                    Text(entry.waitingCount, format: .number)
                        .font(.title3.weight(.bold).monospacedDigit())
                }
            } else {
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold))
                    .widgetAccentable()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AdaWidgetSpeech.lockScreen(entry))
        .widgetURL(entry.waitingCount > 0 ? entry.approvalLink : AdaLinks.voice)
    }
}

struct AdaRectangularView: View {
    let entry: AdaWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label {
                Text(verbatim: "Ada")
            } icon: {
                Image(systemName: entry.waitingCount > 0 ? "checkmark.seal.fill" : "waveform")
            }
            .font(.headline)
            .widgetAccentable()
            if !entry.signedIn {
                Text("Open Ada to sign in")
                    .font(.caption)
            } else if let newest = entry.approvals.first {
                Text(entry.waitingCount == 1 ? "1 approval waiting" : "\(entry.waitingCount) approvals waiting")
                    .font(.caption.weight(.semibold))
                Text(newest.title)
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text("Tap to talk")
                    .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AdaWidgetSpeech.lockScreen(entry))
        .widgetURL(entry.waitingCount > 0 ? entry.approvalLink : AdaLinks.voice)
    }
}

struct AdaInlineView: View {
    let entry: AdaWidgetEntry

    var body: some View {
        Group {
            if entry.signedIn, entry.waitingCount > 0 {
                Label("Ada · \(entry.waitingCount) waiting", systemImage: "checkmark.seal.fill")
            } else {
                Label("Talk to Ada", systemImage: "waveform")
            }
        }
        .widgetURL(entry.waitingCount > 0 ? entry.approvalLink : AdaLinks.voice)
    }
}

/// What VoiceOver reads for each widget, as one sentence.
enum AdaWidgetSpeech {
    static func small(_ entry: AdaWidgetEntry) -> Text {
        guard entry.signedIn else { return Text("Open Ada to sign in") }
        if entry.waitingCount > 0 { return Text("Talk to Ada. \(entry.waitingCount) approvals waiting.") }
        return Text("Talk to Ada")
    }

    static func lockScreen(_ entry: AdaWidgetEntry) -> Text {
        guard entry.signedIn else { return Text("Open Ada to sign in") }
        if let newest = entry.approvals.first {
            return Text("Ada: \(entry.waitingCount) approvals waiting. Newest: \(newest.title)")
        }
        return Text("Talk to Ada")
    }
}

#if DEBUG
private let sampleApprovals = [
    AdaWidgetSnapshot.Approval(id: UUID(), conversationID: UUID(), title: "Send the invoice email to Rosa?", createdAt: Date(), expiresAt: Date().addingTimeInterval(3_600)),
    AdaWidgetSnapshot.Approval(id: UUID(), conversationID: UUID(), title: "Delete old-notes.txt?", createdAt: Date().addingTimeInterval(-60), expiresAt: Date().addingTimeInterval(3_600)),
]

#Preview("Small", as: .systemSmall) {
    AdaWidget()
} timeline: {
    AdaWidgetEntry.preview
    AdaWidgetEntry(date: Date(), snapshot: AdaWidgetSnapshot(signedIn: true, approvals: sampleApprovals))
}

#Preview("Medium", as: .systemMedium) {
    AdaWidget()
} timeline: {
    AdaWidgetEntry.preview
    AdaWidgetEntry(date: Date(), snapshot: AdaWidgetSnapshot(signedIn: true, approvals: sampleApprovals))
}

#Preview("Lock Screen", as: .accessoryRectangular) {
    AdaWidget()
} timeline: {
    AdaWidgetEntry(date: Date(), snapshot: AdaWidgetSnapshot(signedIn: true, approvals: sampleApprovals))
}
#endif
