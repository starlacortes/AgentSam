import AppIntents
import Foundation

/// Ada's ready-made Siri phrases. They appear in the Shortcuts app and Spotlight without any setup,
/// and any of them can go on the Action button. Spanish phrases live in AppShortcuts.xcstrings.
///
/// Siri knows the app as "Ada Agent", and also as "Ada" through `INAlternativeAppNames` in Info.plist.
struct AdaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToAdaIntent(),
            phrases: [
                "Talk to \(.applicationName)",
                "Start a voice chat with \(.applicationName)",
                "\(.applicationName) voice chat",
            ],
            shortTitle: LocalizedStringResource("Talk to Ada", table: "Launch"),
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: AskAdaIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
            ],
            shortTitle: LocalizedStringResource("Ask Ada", table: "Launch"),
            systemImageName: "text.bubble"
        )
        AppShortcut(
            intent: NewChatIntent(),
            phrases: [
                "New \(.applicationName) chat",
                "Start a new chat in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("New chat", table: "Launch"),
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: WhatsWaitingIntent(),
            phrases: [
                "What's waiting in \(.applicationName)",
                "Check \(.applicationName) approvals",
            ],
            shortTitle: LocalizedStringResource("What's waiting", table: "Launch"),
            systemImageName: "checkmark.seal"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .teal
}

/// Reads out what Ada is waiting on you to approve, without opening the app. For someone using Ada by voice,
/// this answers "is anything waiting?" hands-free. Approving still happens in the app, where you can see the details.
struct WhatsWaitingIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("What's waiting for my approval", table: "Launch")
    static let description = IntentDescription(LocalizedStringResource("Tells you how many approvals Ada is waiting on, and what the newest one is.", table: "Launch"))

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let client = AdaWidgetSync.savedClient() else {
            return .result(dialog: IntentDialog(LocalizedStringResource("Open Ada and sign in first.", table: "Launch")))
        }
        let pending: [ActionRequest]
        do {
            pending = try await client.pendingActions().filter(\.isWaiting)
        } catch AdaAPIError.invalidCredentials {
            return .result(dialog: IntentDialog(LocalizedStringResource("Ada needs you to sign in again. Open the app to do that.", table: "Launch")))
        } catch {
            return .result(dialog: IntentDialog(LocalizedStringResource("I couldn't reach Ada just now. Try again in a moment.", table: "Launch")))
        }
        AdaWidgetSync.save(pending: pending)
        return .result(dialog: IntentDialog(stringLiteral: Self.spoken(pending)))
    }

    /// The sentence Siri says. Kept here so tests can check both languages.
    static func spoken(_ pending: [ActionRequest], locale: Locale = .current) -> String {
        guard let newest = pending.max(by: { $0.createdAt < $1.createdAt }) else {
            return String(localized: LocalizedStringResource("Nothing is waiting for your approval.", table: "Launch", locale: locale))
        }
        let title = newest.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if pending.count == 1 {
            return String(localized: LocalizedStringResource("One approval is waiting: \(title)", table: "Launch", locale: locale))
        }
        return String(localized: LocalizedStringResource("\(pending.count) approvals are waiting. The newest: \(title)", table: "Launch", locale: locale))
    }
}
