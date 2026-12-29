import Foundation

/// The links that open Ada at a particular place: from a widget, a Control Center control, the Action button,
/// or a Siri shortcut. They use the app's own URL scheme (the `ADA_URL_SCHEME` build setting), so the app's
/// `onOpenURL` handles them just like a link from the share extension.
///
/// Compiled into the app and the widget extension.
enum AdaLinks {
    /// Must match `ADA_URL_SCHEME` in the project's build settings.
    static let scheme = "ada-share"

    /// Straight into a voice chat.
    static let voice = URL(string: "\(scheme)://voice")!
    /// A new, empty chat.
    static let newChat = URL(string: "\(scheme)://new")!

    /// A new chat that sends `question` to Ada right away.
    static func ask(_ question: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "ask"
        parts.queryItems = [URLQueryItem(name: "q", value: question)]
        return parts.url ?? newChat
    }

    /// One chat, such as the chat an approval is waiting in.
    static func chat(_ id: UUID) -> URL {
        URL(string: "\(scheme)://chat/\(id.uuidString)")!
    }

    /// What a link asks for, or nil when it isn't one of these (the share extension's `ada-share://share`).
    enum Destination: Equatable {
        case voice
        case newChat
        case ask(String)
        case chat(UUID)
    }

    static func destination(of url: URL) -> Destination? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        switch url.host?.lowercased() {
        case "voice":
            return .voice
        case "new":
            return .newChat
        case "ask":
            let question = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Long enough for a real question, short enough that a link can't paste a wall of text.
            return question.isEmpty ? .newChat : .ask(String(question.prefix(2_000)))
        case "chat":
            let id = url.pathComponents.dropFirst().first.flatMap(UUID.init(uuidString:))
            return id.map(Destination.chat)
        default:
            return nil
        }
    }
}
