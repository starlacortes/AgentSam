import Foundation

/// Where Ada should open: from a Home Screen quick action, an ada-share:// link, or the start screen
/// chosen on first launch. Shared with the app's extensions so they can build the same links.
enum AdaLaunchRoute: Hashable, Sendable {
    /// A new chat that opens straight into voice mode: ada-share://voice
    case voice
    /// A new, empty chat with the keyboard: ada-share://new
    case newChat

    /// The app's own URL for this route.
    func url(scheme: String = "ada-share") -> URL? {
        switch self {
        case .voice: URL(string: "\(scheme)://voice")
        case .newChat: URL(string: "\(scheme)://new")
        }
    }

    /// Reads ada-share://voice and ada-share://new. Other links (such as ada-share://share) aren't routes.
    init?(url: URL) {
        switch url.host()?.lowercased() {
        case "voice": self = .voice
        case "new": self = .newChat
        default: return nil
        }
    }
}
