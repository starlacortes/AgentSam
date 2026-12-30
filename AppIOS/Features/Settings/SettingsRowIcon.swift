import SwiftUI

/// The tinted tile in front of a settings row.
struct SettingsRowIcon: View {
    let systemImage: String
    var tint: Color = AdaTheme.accent2

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.medium))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}
