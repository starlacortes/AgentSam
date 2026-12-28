import SwiftUI

/// An approval card, like the web's: what Ada wants to do, and Approve once or Deny.
/// Finished, denied and automatic ones show as a one-line summary with their status.
struct ActionCardView: View {
    let action: ActionRequest
    var language: AppLanguage = .preferred
    var busy = false
    let decide: (Bool) -> Void

    private func t(_ key: VoiceText) -> String { key.text(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.shield")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AdaTheme.gold2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(action.title)
                        .font(.headline)
                        .foregroundStyle(AdaTheme.bright)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(action.toolName)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(AdaTheme.dim)
                }
                Spacer(minLength: 8)
                Text(statusLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.12), in: Capsule())
            }
            if !action.detail.isEmpty {
                Text(action.detail)
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(8)
            }
            if let result = action.result, !result.isEmpty {
                Text(result)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(AdaTheme.secondaryText)
                    .lineLimit(4)
            }
            if action.isWaiting {
                Text(t(.approvalRunsOnce))
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
                HStack(spacing: 10) {
                    Button {
                        decide(true)
                    } label: {
                        Label(t(.approveOnce), systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .accessibilityIdentifier("action.approve")
                    Button(t(.deny)) { decide(false) }
                        .buttonStyle(ActionDenyButtonStyle())
                        .accessibilityIdentifier("action.deny")
                }
                .disabled(busy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AdaTheme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(action.isWaiting ? AdaTheme.gold.opacity(0.4) : AdaTheme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(t(.approvalCard))
    }

    private var statusLabel: String {
        if action.status == .pending, action.expiresAt <= Date() { return t(.statusExpired) }
        if action.automatic == true { return t(.statusAutomatic) }
        switch action.status {
        case .pending: return t(.statusWaiting)
        case .approved, .executing: return t(.statusRunning)
        case .completed: return t(.statusDone)
        case .denied: return t(.statusDenied)
        case .expired: return t(.statusExpired)
        case .failed: return t(.statusFailed)
        }
    }

    private var statusColor: Color {
        switch action.status {
        case .pending: action.isWaiting ? AdaTheme.gold2 : AdaTheme.dim
        case .completed, .approved, .executing: AdaTheme.accent
        case .failed: AdaTheme.danger
        case .denied, .expired: AdaTheme.dim
        }
    }
}

private struct ActionDenyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(AdaTheme.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .background(AdaTheme.panel2.opacity(configuration.isPressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
    }
}
