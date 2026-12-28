import SwiftUI

struct WorkProgressView: View {
    let message: ConversationMessage

    private var currentStep: MessageStep? {
        message.steps?.last { $0.state == "working" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(currentStep?.label ?? message.activity.last?.summary ?? "Ada is working…")
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                ProgressView()
                    .controlSize(.small)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(currentStep?.label ?? "Ada is working")

            if !message.activity.isEmpty {
                ForEach(message.activity) { activity in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: activity.state == "done" ? "checkmark.circle" : "person.crop.circle")
                            .foregroundStyle(AdaTheme.secondaryText)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activity.agentName)
                                .font(.caption.weight(.semibold))
                            if !activity.summary.isEmpty {
                                Text(activity.summary)
                                    .font(.caption)
                                    .foregroundStyle(AdaTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AdaTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("chat.progress")
    }
}
