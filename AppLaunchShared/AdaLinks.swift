import Foundation

/// Ready-made links for the widgets and intents, built from `AdaLaunchRoute` so the app reads them back the
/// same way. They use the app's own URL scheme (the `ADA_URL_SCHEME` build setting, "ada-share").
///
/// Compiled into the app and the widget extension.
enum AdaLinks {
    static let voice = AdaLaunchRoute.voice.url()!
    static let newChat = AdaLaunchRoute.newChat.url()!

    static func ask(_ question: String) -> URL {
        AdaLaunchRoute.ask(question).url() ?? newChat
    }

    static func chat(_ id: UUID) -> URL {
        AdaLaunchRoute.conversation(id).url() ?? voice
    }
}
