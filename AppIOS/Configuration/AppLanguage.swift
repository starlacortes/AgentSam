import Foundation

/// The app's controls follow the iPhone's language through the String Catalog; this value is the language
/// sent to the server for its messages and requested for Ada's replies.
enum AppLanguage: String, Codable, Sendable {
    case english = "en"
    case spanish = "es"

    static var preferred: AppLanguage {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("es") == true ? .spanish : .english
    }
}
