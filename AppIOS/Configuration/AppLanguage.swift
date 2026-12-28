import Foundation

/// Ada's native controls are English; this value controls the language requested for task output.
enum AppLanguage: String, Codable, Sendable {
    case english = "en"
    case spanish = "es"

    static var preferred: AppLanguage {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("es") == true ? .spanish : .english
    }
}
