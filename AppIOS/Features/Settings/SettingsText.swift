import Foundation

/// Settings screens keep their words in `Settings.xcstrings`, so parallel work doesn't collide in Localizable.xcstrings.
func settingsText(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "Settings")
}
