import SwiftUI

/// Liquid Glass for Ada's control layer: the composer, floating buttons, notices, voice controls,
/// the browser strip and sheets. Messages and cards stay on solid panels so their text keeps its contrast.
///
/// Glass needs iOS 26. On iOS 17-25, and whenever Reduce Transparency is on, every helper here
/// draws Ada's solid panel with a hairline border instead, so the app looks as it did before.
/// With Increase Contrast on, the solid fallback uses the stronger line; system glass adapts by itself.
enum AdaGlass {
    /// True when this iPhone can draw Liquid Glass at all (iOS 26 or later).
    static var isSupported: Bool {
        if #available(iOS 26, *) { true } else { false }
    }
}

/// How a glass surface is colored.
enum AdaGlassTint: Equatable {
    /// Plain dark glass.
    case none
    /// Emerald: send, the main voice button. Put `AdaTheme.onAccent` text on it.
    case accent
    /// A faint wash of a color, for state pills and strips that keep their own colored text.
    case wash(Color)
    /// Gold, for a control that is switched on (Mute) or needs the person.
    case gold
    /// Dark smoked glass for surfaces that hold text over scrolling content, like the composer,
    /// so messages behind it don't show through and compete with what you type.
    case smoked

    var color: Color? {
        switch self {
        case .none: nil
        case .accent: AdaTheme.accent
        case .wash(let color): color.opacity(0.18)
        case .gold: AdaTheme.gold.opacity(0.4)
        case .smoked: AdaTheme.background.opacity(0.82)
        }
    }

    /// The solid color used when glass is off.
    var fallback: Color {
        switch self {
        case .none: AdaTheme.panel2
        case .accent: AdaTheme.accent
        case .wash(let color): color.opacity(0.09)
        case .gold: AdaTheme.gold.opacity(0.14)
        case .smoked: AdaTheme.field
        }
    }

    var fallbackBorder: Color? {
        switch self {
        case .none: AdaTheme.line2
        case .accent: nil
        case .wash(let color): color.opacity(0.35)
        case .gold: AdaTheme.gold2.opacity(0.45)
        case .smoked: AdaTheme.line2
        }
    }
}

/// True when glass should be drawn: iOS 26 and Reduce Transparency off.
struct AdaGlassEnabledKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Lets previews and tests force glass off. Nil follows the device.
    var adaGlassOverride: Bool? {
        get { self[AdaGlassEnabledKey.self] }
        set { self[AdaGlassEnabledKey.self] = newValue }
    }
}

private struct AdaGlassSurface<S: InsettableShape>: ViewModifier {
    var tint: AdaGlassTint
    var shape: S
    var interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.adaGlassOverride) private var override

    func body(content: Content) -> some View {
        if #available(iOS 26, *), override ?? !reduceTransparency {
            content.glassEffect(Glass.regular.tint(tint.color).interactive(interactive), in: shape)
        } else {
            content
                .background(tint.fallback, in: shape)
                .overlay {
                    if let border = tint.fallbackBorder {
                        shape.strokeBorder(contrast == .increased ? AdaTheme.secondaryText.opacity(0.6) : border, lineWidth: 1)
                    }
                }
        }
    }
}

extension View {
    /// Puts the view on Liquid Glass in `shape`, or on Ada's solid panel when glass is off.
    /// `interactive` makes the glass react to touch, for buttons.
    func adaGlass<S: InsettableShape>(_ tint: AdaGlassTint = .none, in shape: S, interactive: Bool = false) -> some View {
        modifier(AdaGlassSurface(tint: tint, shape: shape, interactive: interactive))
    }

    /// Lets glass shapes with the same id morph into each other inside an `AdaGlassGroup`
    /// (send turning into stop, for example). Does nothing without glass.
    @ViewBuilder
    func adaGlassID(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// A bar pinned to the bottom edge, like the composer. On iOS 26 it is a safe area bar,
    /// so the content scrolling under it fades with the system scroll edge effect.
    @ViewBuilder
    func adaBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: bar)
                // A firmer fade than the default, so code and text don't show through around the composer.
                .scrollEdgeEffectStyle(.hard, for: .bottom)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0, content: bar)
        }
    }

    /// The same for a bar pinned to the top edge, under the navigation bar.
    @ViewBuilder
    func adaTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .top, spacing: 0, content: bar)
        }
    }

    /// A sheet's background: the system Liquid Glass sheet on iOS 26 (which turns solid by itself
    /// at full height), Ada's background before that and with Reduce Transparency on.
    func adaSheetBackground(cornerRadius: CGFloat? = nil) -> some View {
        modifier(AdaSheetBackground(cornerRadius: cornerRadius))
    }

    /// The background of the view inside such a sheet: clear over glass, Ada's background otherwise.
    func adaSheetContentBackground() -> some View {
        modifier(AdaSheetContentBackground())
    }
}

private struct AdaSheetBackground: ViewModifier {
    var cornerRadius: CGFloat?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            content
        } else {
            content
                .presentationBackground(AdaTheme.background)
                .presentationCornerRadius(cornerRadius)
        }
    }
}

private struct AdaSheetContentBackground: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            content
        } else {
            content.background(AdaTheme.background)
        }
    }
}

/// Groups glass shapes so they blend and morph together, as Apple asks for neighbouring glass.
/// Without glass it just shows its content.
struct AdaGlassGroup<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A round glass button for floating and bar controls: close, mute, replay, jump to latest.
struct AdaGlassCircleButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    var tint: AdaGlassTint = .none
    var foreground: Color = AdaTheme.ink
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? foreground : AdaTheme.dim)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .adaGlass(tint, in: Circle(), interactive: true)
            .opacity(configuration.isPressed && !AdaGlass.isSupported ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
