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
    /// Quiet text: times, hints, footers. About 5:1 on `background` and `panel`, so it still meets AA.
    static let dim = Color(hex: 0x748A7C)

    // Lines. Kept soft so the layout reads through space, not boxes.
    private static let lineBase = Color(red: 148 / 255, green: 190 / 255, blue: 156 / 255)
    /// The faintest hairline: list separators and card edges.
    static let lineSoft = lineBase.opacity(0.07)
    static let line = lineBase.opacity(0.10)
    /// Field borders and the solid fallback for glass, where an edge has to show.
    static let line2 = lineBase.opacity(0.18)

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

/// Ada's spacing scale. Screens use these instead of one-off numbers so the rhythm stays even
/// and roomy everywhere.
enum AdaSpace {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 28
    static let xxl: CGFloat = 40
    /// Side margin for screen content and list rows.
    static let gutter: CGFloat = 20
    /// Between messages in a chat.
    static let messageGap: CGFloat = 28
    /// Between blocks inside a reply (paragraphs, lists, code).
    static let blockGap: CGFloat = 16
    /// Extra leading on body text, for an easier reading rhythm.
    static let bodyLineSpacing: CGFloat = 3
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
    /// Section labels: the kicker one step larger, so list headings stay easy to read.
    static let sectionLabel = Font.system(.caption, design: .monospaced).weight(.semibold)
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
            .font(AdaFont.sectionLabel)
            .tracking(1.4)
            .foregroundStyle(AdaTheme.secondaryText)
            .padding(.top, AdaSpace.xs)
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

    /// A panel card: Ada's panel color with the faintest edge. Increase Contrast brings the edge back up.
    func adaCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(AdaCardSurface(cornerRadius: cornerRadius))
    }

    /// A list row that sits straight on the background with a soft separator: content first, no box.
    /// Use inside a list styled with `adaOpenList()`.
    func adaOpenRow(vertical: CGFloat = AdaSpace.xxs) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparatorTint(AdaTheme.line)
            // No full-width rules above and below each group; the section label and space mark it.
            .listSectionSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: vertical, leading: AdaSpace.gutter, bottom: vertical, trailing: AdaSpace.gutter))
    }

    /// A full-width list on Ada's background with roomy gaps between sections, for lists of `adaOpenRow`s.
    func adaOpenList() -> some View {
        listStyle(.grouped)
            .listSectionSpacing(AdaSpace.l)
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
    }

    /// A settings form: grouped rows on panels, with more air between groups than the system default.
    func adaSettingsForm() -> some View {
        listSectionSpacing(AdaSpace.xl)
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
    }
}

private struct AdaCardSurface: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(AdaTheme.panel, in: shape)
            .overlay(shape.strokeBorder(contrast == .increased ? AdaTheme.line2 : AdaTheme.lineSoft, lineWidth: 1))
    }
}
