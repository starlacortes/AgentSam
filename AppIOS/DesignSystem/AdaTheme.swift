import SwiftUI

/// Ada's colors and type, matching the web app's tokens in Web/src/styles/theme.css.
/// The app is dark only, so these are fixed values rather than light/dark pairs.
enum AdaTheme {
    // Surfaces
    static let background = Color(hex: 0x0A100D)
    static let panel = Color(hex: 0x0E1712)
    static let panel2 = Color(hex: 0x101A14)
    static let deep = Color(hex: 0x0B120E)
    static let field = Color(hex: 0x111B15)
    static let userBubble = Color(hex: 0x17241C)

    // Text
    static let ink = Color(hex: 0xE9EFE9)
    static let bright = Color(hex: 0xF2F7F2)
    static let secondaryText = Color(hex: 0x93A89A)
    static let dim = Color(hex: 0x5F7367)

    // Lines
    static let line = Color(red: 148 / 255, green: 190 / 255, blue: 156 / 255).opacity(0.14)
    static let line2 = Color(red: 148 / 255, green: 190 / 255, blue: 156 / 255).opacity(0.24)

    // Brand
    /// Emerald, used for tint, links and controls. About 11:1 against `background`.
    static let accent = Color(hex: 0x4AD99E)
    static let accent2 = Color(hex: 0x7FE0B4)
    /// Text and icons placed on an `accent` fill.
    static let onAccent = Color(hex: 0x082417)
    static let disabledFill = Color(hex: 0x26372D)
    static let gold = Color(hex: 0xC9A96A)
    static let gold2 = Color(hex: 0xD4B878)
    static let danger = Color(hex: 0xE5635B)

    /// Widest the reading column gets, so landscape lines stay readable.
    static let readingWidth: CGFloat = 720
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Avenir Next for display text (brand, titles, headings), like the web's `--display`.
/// Each size follows Dynamic Type through `relativeTo`.
enum AdaFont {
    static func display(_ size: CGFloat, weight: Weight = .demiBold, relativeTo style: Font.TextStyle) -> Font {
        .custom(weight.fontName, size: size, relativeTo: style)
    }

    enum Weight {
        case medium, demiBold, bold

        var fontName: String {
            switch self {
            case .medium: "AvenirNext-Medium"
            case .demiBold: "AvenirNext-DemiBold"
            case .bold: "AvenirNext-Bold"
            }
        }
    }

    static let largeTitle = display(32, weight: .bold, relativeTo: .largeTitle)
    static let title = display(26, weight: .bold, relativeTo: .title)
    static let title2 = display(21, relativeTo: .title2)
    static let title3 = display(19, relativeTo: .title3)
    static let headline = display(17, relativeTo: .headline)
    /// Small uppercase labels, like the web's mono kicker and sidebar labels.
    static let kicker = Font.system(.caption2, design: .monospaced).weight(.semibold)
}

/// The gold "A" mark on a green gradient tile, matching the web's `.logo .mark`.
struct AdaMark: View {
    var size: CGFloat = 34
    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        let side = size * scale
        Text("A")
            .font(.custom(AdaFont.Weight.bold.fontName, fixedSize: side * 0.52))
            .foregroundStyle(AdaTheme.gold2)
            .frame(width: side, height: side)
            .background(
                LinearGradient(colors: [Color(hex: 0x14361F), Color(hex: 0x0B2418)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
                    .strokeBorder(AdaTheme.gold.opacity(0.45), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: side * 0.18, y: side * 0.09)
            .accessibilityHidden(true)
    }
}

struct AdaBrand: View {
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 10 : 14) {
            AdaMark(size: compact ? 44 : 64)
            Text("Ada")
                .font(compact ? AdaFont.title : AdaFont.largeTitle)
                .foregroundStyle(AdaTheme.bright)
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
            .foregroundStyle(AdaTheme.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("connection.error")
    }
}

/// Section labels in lists: small, uppercase, monospaced, like the web sidebar labels.
struct AdaSectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(AdaFont.kicker)
            .tracking(1.2)
            .foregroundStyle(AdaTheme.dim)
    }
}

/// Filled emerald button with dark text, like the web's primary and send buttons.
struct AdaPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isEnabled ? AdaTheme.onAccent : AdaTheme.dim)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(minHeight: 50)
            .background(
                isEnabled ? (configuration.isPressed ? AdaTheme.accent2 : AdaTheme.accent) : AdaTheme.disabledFill,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }
}

/// Outlined emerald button for secondary actions such as Try again.
struct AdaSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AdaTheme.accent2)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(AdaTheme.accent.opacity(configuration.isPressed ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AdaTheme.accent.opacity(0.3), lineWidth: 1))
    }
}

/// A text field on Ada's field color with a hairline border that turns emerald while editing.
struct AdaFieldBackground: ViewModifier {
    var focused: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .foregroundStyle(AdaTheme.ink)
            .background(AdaTheme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? AdaTheme.accent.opacity(0.45) : AdaTheme.line2, lineWidth: 1)
            )
    }
}

extension View {
    func adaField(focused: Bool) -> some View { modifier(AdaFieldBackground(focused: focused)) }

    /// A panel card: Ada's panel color with a hairline border.
    func adaCard(cornerRadius: CGFloat = 18) -> some View {
        background(AdaTheme.panel, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(AdaTheme.line, lineWidth: 1))
    }
}
