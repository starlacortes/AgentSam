import Foundation
import WidgetKit

/// Keeps the widgets' snapshot in step with Ada: what is waiting for approval, and whether you are signed in.
/// The app calls this when it hears from the server; the widgets only read what it saved.
@MainActor
enum AdaWidgetSync {
    static var store: AdaWidgetStore? = AdaWidgetStore.shared()

    /// Fetches the approvals waiting across all chats and saves them for the widgets.
    /// Quiet on failure: the widget keeps showing what it last knew.
    static func refresh(using client: any AdaAPIClientProtocol) async {
        guard let api = client as? any AdaPendingActionsAPI else { return }
        guard let pending = try? await api.pendingActions() else { return }
        save(pending: pending.filter(\.isWaiting))
    }

    static func save(pending: [ActionRequest]) {
        let approvals = pending.map {
            AdaWidgetSnapshot.Approval(id: $0.id, conversationID: $0.conversationID, title: $0.title, createdAt: $0.createdAt, expiresAt: $0.expiresAt)
        }
        write(AdaWidgetSnapshot(signedIn: true, approvals: approvals, waitingCount: approvals.count))
    }

    static func signedOut() {
        write(.signedOut)
    }

    private static func write(_ snapshot: AdaWidgetSnapshot) {
        guard let store else { return }
        if store.write(snapshot) {
            WidgetCenter.shared.reloadTimelines(ofKind: AdaWidgetStore.widgetKind)
        }
    }

    /// A client from the saved server and token, for intents that run without the app's screens.
    static func savedClient() -> (any AdaPendingActionsAPI)? {
        guard let raw = UserDefaultsServerURLStore().readServerURL(), !raw.isEmpty,
              let url = try? ServerURLValidator.normalize(raw, allowsLocalHTTP: AppModel.allowsLocalHTTP),
              let token = try? KeychainTokenStore().readToken(), !token.isEmpty else { return nil }
        return AdaAPIClient(baseURL: url, token: token)
    }
}

/// Approvals waiting in every chat, newest first.
protocol AdaPendingActionsAPI {
    func pendingActions() async throws -> [ActionRequest]
}

extension AdaAPIClient: AdaPendingActionsAPI {
    func pendingActions() async throws -> [ActionRequest] {
        try Self.decodeActions(try await perform(request: makeRequest(path: ["actions", "pending"])))
    }
}
