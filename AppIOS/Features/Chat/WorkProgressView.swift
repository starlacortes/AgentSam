import SwiftUI

/// Ada's live steps while she works: done steps get an emerald tick, the current one pulses,
/// and specialists working on the reply are listed under them.
struct WorkProgressView: View {
    let message: ConversationMessage

    private var steps: [MessageStep] { message.steps ?? [] }
    private var currentStep: MessageStep? { steps.last { $0.state == "working" } }
    private var headline: String {
        currentStep?.label ?? message.activity.last?.summary ?? String(localized: "Ada is working…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if steps.isEmpty {
                StepRow(label: headline, state: .working)
            } else {
                ForEach(steps) { step in
                    StepRow(label: step.label, state: StepRow.State(step.state))
                }
            }

            if !message.activity.isEmpty {
                Divider().overlay(AdaTheme.lineSoft)
                ForEach(message.activity) { activity in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: activity.state == "done" ? "checkmark.circle.fill" : "circle.dashed")
                            .font(.caption)
                            .foregroundStyle(activity.state == "done" ? AdaTheme.accent : AdaTheme.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activity.agentName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AdaTheme.ink)
                            if !activity.summary.isEmpty {
                                Text(activity.summary)
                                    .font(.caption)
                                    .foregroundStyle(AdaTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(AdaSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaCard(cornerRadius: 14)
        .accessibilityIdentifier("chat.progress")
    }
}

private struct StepRow: View {
    enum State {
        case working, done, failed

        init(_ raw: String) {
            switch raw {
            case "done", "complete", "completed": self = .done
            case "failed", "error": self = .failed
            default: self = .working
            }
        }
    }

    let label: String
    let state: State

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon
                .frame(width: 16)
            Text(label)
                .font(.callout.weight(state == .working ? .medium : .regular))
                .foregroundStyle(state == .working ? AdaTheme.ink : AdaTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .working:
            RunningDot()
        case .done:
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(AdaTheme.accent)
        case .failed:
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(AdaTheme.danger)
        }
    }

    private var accessibilityText: String {
        switch state {
        case .working: String(localized: "\(label), in progress")
        case .done: String(localized: "\(label), done")
        case .failed: String(localized: "\(label), failed")
        }
    }
}
