import AppIntents
import Foundation

/// The intents that open Ada somewhere: Siri, Shortcuts, Spotlight, the Action button and Control Center.
///
/// They are compiled into the app and the widget extension, because Control Center controls need their
/// intents in both. When one runs inside the app, `AdaIntentHandoff.handler` routes it right away.
/// When one runs in the extension, it leaves the link in the App Group and the app picks it up as it opens.

struct TalkToAdaIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Talk to Ada", table: "Launch")
    static let description = IntentDescription(LocalizedStringResource("Opens Ada straight into a voice chat.", table: "Launch"))
    static let openAppWhenRun = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        AdaIntentHandoff.open(AdaLinks.voice)
        return .result()
    }
}

struct NewChatIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("New chat with Ada", table: "Launch")
    static let description = IntentDescription(LocalizedStringResource("Opens a new, empty chat with Ada.", table: "Launch"))
    static let openAppWhenRun = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        AdaIntentHandoff.open(AdaLinks.newChat)
        return .result()
    }
}

struct AskAdaIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Ask Ada", table: "Launch")
    static let description = IntentDescription(LocalizedStringResource("Starts a new chat and sends your question to Ada.", table: "Launch"))
    static let openAppWhenRun = true

    @Parameter(
        title: LocalizedStringResource("Question", table: "Launch"),
        inputOptions: String.IntentInputOptions(capitalizationType: .sentences, multiline: true),
        requestValueDialog: IntentDialog(LocalizedStringResource("What would you like to ask Ada?", table: "Launch"))
    )
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Ada \(\.$question)")
    }

    init() {}

    init(question: String) { self.question = question }

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        AdaIntentHandoff.open(text.isEmpty ? AdaLinks.newChat : AdaLinks.ask(text))
        return .result()
    }
}

/// Where an intent's link goes.
enum AdaIntentHandoff {
    #if ADA_WIDGET_EXTENSION
    @MainActor
    static func open(_ url: URL) {
        AdaWidgetStore.shared()?.leaveLink(url)
    }
    #else
    /// Set by the app at launch. Until then, links wait in the App Group like the extension's do.
    @MainActor static var handler: ((URL) -> Void)?

    @MainActor
    static func open(_ url: URL) {
        if let handler {
            handler(url)
        } else {
            AdaWidgetStore.shared()?.leaveLink(url)
        }
    }
    #endif
}
