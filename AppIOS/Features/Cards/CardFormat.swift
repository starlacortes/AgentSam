import SwiftUI

/// The cards' own words, from the Cards String Catalog (English source, Spanish translation).
/// A table of their own keeps them apart from the rest of the app's strings.
func cardText(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "Cards")
}

enum CardFormat {
    /// A number in the phone's locale: "4,210.5" or "4.210,5". Compact for axis labels: "12K".
    static func number(_ value: Double, compact: Bool = false, locale: Locale = .current) -> String {
        if compact {
            return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
        }
        return value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
    }

    /// A number with its unit: "$" "€" "£" lead, "%" sticks, anything else follows with a space.
    static func withUnit(_ value: String, unit: String?) -> String {
        guard let unit = unit?.trimmingCharacters(in: .whitespaces), !unit.isEmpty else { return value }
        switch unit {
        case "$", "€", "£", "¥": return unit + value
        case "%": return value + "%"
        default: return value + " " + unit
        }
    }

    /// The arrow for a stat's change, from its sign.
    static func trend(_ detail: String) -> String? {
        let text = detail.trimmingCharacters(in: .whitespaces)
        if let first = text.first, "-−–".contains(first) { return "arrow.down.right" }
        if text.hasPrefix("+") { return "arrow.up.right" }
        return nil
    }

    static func toneColor(_ tone: String?) -> Color {
        switch tone {
        case "good": AdaTheme.accent
        case "bad": AdaTheme.danger
        default: AdaTheme.secondaryText
        }
    }
}
