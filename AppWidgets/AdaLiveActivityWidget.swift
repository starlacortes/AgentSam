import ActivityKit
import SwiftUI
import WidgetKit

/// Ada’s Live Activity on the Lock Screen and in the Dynamic Island: one glance says whether she is
/// listening, thinking, speaking, working on a step, waiting for your OK, or done.
struct AdaLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AdaActivityAttributes.self) { context in
            LiveActivityLockScreen(context: context)
                .activityBackgroundTint(LiveActivityPalette.background)
                .activitySystemActionForegroundColor(LiveActivityPalette.ink)
        } dynamicIsland: { context in
            let state = context.state
            let language = context.attributes.language
            let tint = LiveActivityPalette.tint(state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        LiveActivityMark(size: 30)
                        PhaseSymbol(phase: state.phase, size: 15)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if LiveActivityPalette.showsTimer(state.phase) {
                        Text(timerInterval: state.since...Date.distantFuture, countsDown: false)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(LiveActivityPalette.secondary)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 64)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(AdaActivityText.title(state.phase, language: language))
                        .font(.headline)
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(LiveActivityLockScreen.detail(context))
                        .font(.subheadline)
                        .foregroundStyle(LiveActivityPalette.ink)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                LiveActivityMark(size: 22)
            } compactTrailing: {
                PhaseSymbol(phase: state.phase, size: 14)
                    .accessibilityLabel(AdaActivityText.title(state.phase, language: language))
            } minimal: {
                PhaseSymbol(phase: state.phase, size: 14)
                    .accessibilityLabel(AdaActivityText.spoken(state, kind: context.attributes.kind, language: language))
            }
            .keylineTint(tint)
        }
    }
}

struct LiveActivityLockScreen: View {
    let context: ActivityViewContext<AdaActivityAttributes>

    static func detail(_ context: ActivityViewContext<AdaActivityAttributes>) -> String {
        let language = context.attributes.language
        if context.isStale, !LiveActivityPalette.isFinal(context.state.phase) { return AdaActivityText.stale(language: language) }
        return context.state.detail ?? AdaActivityText.fallbackDetail(context.state.phase, kind: context.attributes.kind, language: language)
    }

    var body: some View {
        let state = context.state
        let language = context.attributes.language
        HStack(alignment: .center, spacing: 14) {
            LiveActivityMark(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    PhaseSymbol(phase: state.phase, size: 14)
                    Text(AdaActivityText.title(state.phase, language: language))
                        .font(.headline)
                        .foregroundStyle(LiveActivityPalette.tint(state.phase))
                        .lineLimit(1)
                }
                Text(Self.detail(context))
                    .font(.subheadline)
                    .foregroundStyle(LiveActivityPalette.ink)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if LiveActivityPalette.showsTimer(state.phase), !context.isStale {
                Text(timerInterval: state.since...Date.distantFuture, countsDown: false)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(LiveActivityPalette.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 64)
            }
        }
        .padding(16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AdaActivityText.spoken(state, kind: context.attributes.kind, language: language))
    }
}

/// The gold "A", as on the app icon.
struct LiveActivityMark: View {
    let size: CGFloat

    var body: some View {
        Text("A")
            .font(.system(size: size * 0.52, weight: .bold, design: .rounded))
            .foregroundStyle(LiveActivityPalette.gold)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [Color(red: 0x14 / 255, green: 0x36 / 255, blue: 0x1F / 255), Color(red: 0x0B / 255, green: 0x24 / 255, blue: 0x18 / 255)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(LiveActivityPalette.gold.opacity(0.45), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct PhaseSymbol: View {
    let phase: AdaActivityAttributes.ContentState.Phase
    let size: CGFloat

    var body: some View {
        Image(systemName: AdaActivityText.symbol(phase))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(LiveActivityPalette.tint(phase))
            .symbolEffect(.variableColor.iterative, isActive: phase == .listening || phase == .speaking)
            .accessibilityHidden(true)
    }
}

/// The app's colors, and the orb's color for each state (mint listening, blue thinking, gold speaking).
enum LiveActivityPalette {
    static let background = Color(red: 0x0A / 255, green: 0x10 / 255, blue: 0x0D / 255)
    static let ink = Color(red: 0xE9 / 255, green: 0xEF / 255, blue: 0xE9 / 255)
    static let secondary = Color(red: 0x93 / 255, green: 0xA8 / 255, blue: 0x9A / 255)
    static let gold = Color(red: 0xD4 / 255, green: 0xB8 / 255, blue: 0x78 / 255)
    static let mint = Color(red: 0x7F / 255, green: 0xE0 / 255, blue: 0xB4 / 255)
    static let accent = Color(red: 0x4A / 255, green: 0xD9 / 255, blue: 0x9E / 255)
    static let blue = Color(red: 0x7F / 255, green: 0xB4 / 255, blue: 0xF0 / 255)
    static let danger = Color(red: 0xE5 / 255, green: 0x63 / 255, blue: 0x5B / 255)

    static func tint(_ phase: AdaActivityAttributes.ContentState.Phase) -> Color {
        switch phase {
        case .listening: mint
        case .thinking, .working: blue
        case .speaking, .needsApproval: gold
        case .done: accent
        case .failed: danger
        }
    }

    static func showsTimer(_ phase: AdaActivityAttributes.ContentState.Phase) -> Bool {
        phase == .thinking || phase == .working
    }

    static func isFinal(_ phase: AdaActivityAttributes.ContentState.Phase) -> Bool {
        phase == .done || phase == .failed
    }
}

#if DEBUG
#Preview("Lock Screen", as: .content, using: AdaActivityAttributes(conversationID: UUID(), kind: .job, language: "en")) {
    AdaLiveActivityWidget()
} contentStates: {
    AdaActivityAttributes.ContentState(phase: .working, detail: "Searching Gmail for “invoice”", since: Date().addingTimeInterval(-42))
    AdaActivityAttributes.ContentState(phase: .needsApproval, detail: "Send the email to Marta", since: Date())
    AdaActivityAttributes.ContentState(phase: .listening, detail: nil, since: Date())
    AdaActivityAttributes.ContentState(phase: .done, detail: nil, since: Date())
}
#endif
