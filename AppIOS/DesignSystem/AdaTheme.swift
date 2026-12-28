import SwiftUI

enum AdaTheme {
    /// Dark enough to carry white text while retaining Ada's established emerald identity.
    static let accent = Color(red: 0.10, green: 0.32, blue: 0.25)
    static let secondaryText = Color(uiColor: .secondaryLabel)
}

struct AdaBrand: View {
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 10 : 14) {
            Image(systemName: "sparkles")
                .font(compact ? .title2 : .largeTitle)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(width: compact ? 44 : 64, height: compact ? 44 : 64)
                .background(AdaTheme.accent, in: RoundedRectangle(cornerRadius: compact ? 13 : 19, style: .continuous))
                .accessibilityHidden(true)
            Text("Ada")
                .font(compact ? .title.bold() : .largeTitle.bold())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ada")
    }
}

struct AdaErrorMessage: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.callout)
            .foregroundStyle(Color(uiColor: .systemRed))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("connection.error")
    }
}
