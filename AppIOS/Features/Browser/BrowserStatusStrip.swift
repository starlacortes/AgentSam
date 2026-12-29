import SwiftUI

/// The state icon: a tinted symbol on a soft disc. It pulses while Ada works, unless Reduce Motion is on.
struct BrowserStateBadge: View {
    let glance: BrowserGlance
    var size: CGFloat = 34
    @ScaledMetric private var scale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = size * min(scale, 1.6)
        Image(systemName: glance.symbol)
            .font(.system(size: side * 0.46, weight: .semibold))
            .foregroundStyle(glance.tint)
            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && (glance.kind == .adaWorking || glance.kind == .approval))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: side, height: side)
            .background(glance.tint.opacity(0.14), in: Circle())
            .overlay(Circle().strokeBorder(glance.tint.opacity(0.35), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// The site Ada is on, as a small monospaced chip with a globe.
struct BrowserSiteChip: View {
    let site: String

    var body: some View {
        Label {
            Text(site)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: "globe")
                .imageScale(.small)
        }
        .font(.system(.caption, design: .monospaced).weight(.medium))
        .foregroundStyle(AdaTheme.ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(AdaTheme.field, in: Capsule())
        .overlay(Capsule().strokeBorder(AdaTheme.line2, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// The sheet's status strip: what Ada is doing, on which site, and who is in control. Color, icon and
/// words all say the same thing, so it reads at a glance and without color.
struct BrowserStatusStrip: View {
    let glance: BrowserGlance
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            BrowserStateBadge(glance: glance)
            VStack(alignment: .leading, spacing: 3) {
                Text(glance.title)
                    .font(.headline)
                    .foregroundStyle(glance.kind == .person ? AdaTheme.bright : glance.tint)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = glance.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let site = glance.site {
                    BrowserSiteChip(site: site)
                        .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(glance.tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(glance.tint.opacity(glance.needsYou ? 0.5 : 0.22), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(glance.accessibilityText)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("browser.status")
        .animation(.easeOut(duration: 0.2), value: glance)
    }
}

/// A slim strip at the top of the chat while Ada browses with the sheet down: one tap opens it.
struct BrowserMiniStrip: View {
    let glance: BrowserGlance
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                BrowserStateBadge(glance: glance, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(glance.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(glance.kind == .person ? AdaTheme.bright : glance.tint)
                        .lineLimit(1)
                    if let line = glance.site ?? glance.detail {
                        Text(line)
                            .font(glance.site == nil ? .caption : .system(.caption, design: .monospaced))
                            .foregroundStyle(AdaTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                Text(glance.needsYou ? browserText("Review") : browserText("Watch"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(glance.needsYou ? AdaTheme.onAccent : AdaTheme.accent2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(glance.needsYou ? AnyShapeStyle(AdaTheme.gold2) : AnyShapeStyle(AdaTheme.accent.opacity(0.1)), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
            .adaGlass(.wash(glance.tint), in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true)
            // Keeps the gold ring when the browser needs the person, so it isn't only a color change.
            .overlay {
                if glance.needsYou {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(glance.tint.opacity(0.55), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: AdaTheme.readingWidth)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(glance.accessibilityText)
        .accessibilityHint(browserText("Opens Ada’s browser."))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("browser.mini")
    }
}
