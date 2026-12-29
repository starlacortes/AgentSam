import Foundation

/// Where Ada should open: from a Home Screen quick action, an ada-share:// link, the start screen chosen on
/// first launch, a widget, a Control Center control, or a Siri shortcut. Shared with the app's extensions so
/// they can build the same links.
enum AdaLaunchRoute: Hashable, Sendable {
    /// A new chat that opens straight into voice mode: ada-share://voice
    case voice
    /// A new, empty chat with the keyboard: ada-share://new
    case newChat
    /// A new chat that sends this question to Ada right away: ada-share://ask?q=...
    case ask(String)
    /// One chat, such as the one an approval is waiting in: ada-share://chat/<id>
    case conversation(UUID)

    /// Longest question a link can carry, so a link can't paste a wall of text into a chat.
    static let maxQuestionLength = 2_000

    /// The app's own URL for this route.
    func url(scheme: String = "ada-share") -> URL? {
        switch self {
        case .voice: return URL(string: "\(scheme)://voice")
        case .newChat: return URL(string: "\(scheme)://new")
        case .ask(let question):
            var parts = URLComponents()
            parts.scheme = scheme
            parts.host = "ask"
            parts.queryItems = [URLQueryItem(name: "q", value: question)]
            return parts.url
        case .conversation(let id): return URL(string: "\(scheme)://chat/\(id.uuidString)")
        }
    }

    /// Reads ada-share://voice, new, ask?q= and chat/<id>. Other links (such as ada-share://share) aren't routes.
    init?(url: URL) {
        switch url.host()?.lowercased() {
        case "voice": self = .voice
        case "new": self = .newChat
        case "ask":
            let question = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = question.isEmpty ? .newChat : .ask(String(question.prefix(Self.maxQuestionLength)))
        case "chat":
            guard let id = url.pathComponents.dropFirst().first.flatMap(UUID.init(uuidString:)) else { return nil }
            self = .conversation(id)
        default: return nil
        }
    }
}
