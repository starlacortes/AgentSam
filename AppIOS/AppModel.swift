import Foundation
import Observation

enum ConnectionState: Equatable {
    case disconnected
    case restoring
    case validating
    case connected(Me)
    /// A saved connection couldn't reach the server, for example when the phone is offline. The token stays saved.
    case unreachable(message: String)
    case failed(message: String, canEditCredentials: Bool)
}

@MainActor
@Observable
final class AppModel {
    private(set) var state: ConnectionState = .disconnected
    private(set) var connectedServerURL: URL?
    var savedServerURL: String? { serverURLStore.readServerURL() }
    /// True when a token is saved, so the connect form can leave its token field blank.
    var hasSavedToken: Bool { ((try? tokenStore.readToken()) ?? nil)?.isEmpty == false }
    /// Something shared from another app's share sheet, waiting to open as a new chat.
    private(set) var incomingShare: IncomingShare?
    private var claimedShareIDs = Set<String>()

    func makeAPIClient() -> (any AdaAPIClientProtocol)? {
        guard let connectedServerURL,
              let token = try? tokenStore.readToken(),
              !token.isEmpty else { return nil }
        return makeClient(connectedServerURL, token)
    }

    func authenticationFailed() {
        operationID += 1
        state = .failed(
            message: AdaAPIError.invalidCredentials.localizedDescription,
            canEditCredentials: true
        )
    }

    private let tokenStore: any TokenStore
    private let serverURLStore: any ServerURLStore
    private let makeClient: (URL, String) -> any AdaAPIClientProtocol
    private let shareInbox: AdaShareInbox?
    private var operationID = 0

    init(
        tokenStore: any TokenStore = KeychainTokenStore(),
        serverURLStore: any ServerURLStore = UserDefaultsServerURLStore(),
        makeClient: @escaping (URL, String) -> any AdaAPIClientProtocol = { url, token in
            AdaAPIClient(baseURL: url, token: token)
        },
        shareInbox: AdaShareInbox? = AdaShareInbox.shared()
    ) {
        self.tokenStore = tokenStore
        self.serverURLStore = serverURLStore
        self.makeClient = makeClient
        self.shareInbox = shareInbox
    }

    /// Looks in the App Group for shares the share extension left. Each one opens once per launch; it stays on disk
    /// until its message is sent, so a share that wasn't sent comes back the next time Ada starts.
    func checkForShares() {
        guard incomingShare == nil, let shareInbox else { return }
        for share in shareInbox.pending() where !claimedShareIDs.contains(share.id) {
            if let incoming = IncomingShare(share, inbox: shareInbox) {
                incomingShare = incoming
                return
            }
            shareInbox.remove(id: share.id)
        }
    }

    /// Hands the waiting share to the screen that opens it.
    func takeIncomingShare() -> IncomingShare? {
        guard let share = incomingShare else { return nil }
        incomingShare = nil
        claimedShareIDs.insert(share.id)
        return share
    }

    /// The share's message reached Ada, so its copy on the phone can go.
    func shareSent(id: String) {
        shareInbox?.remove(id: id)
    }

    func restore() async {
        guard let rawURL = serverURLStore.readServerURL(), !rawURL.isEmpty else {
            state = .disconnected
            return
        }
        do {
            guard let token = try tokenStore.readToken(), !token.isEmpty else {
                state = .disconnected
                return
            }
            await validate(rawURL: rawURL, token: token, persist: false, restoring: true)
        } catch {
            state = .failed(message: error.localizedDescription, canEditCredentials: true)
        }
    }

    /// Tries the saved connection again, such as from the "Can't reach Ada" screen or when the network returns.
    func retryRestore() async {
        switch state {
        case .unreachable, .disconnected, .failed:
            await restore()
        case .restoring, .validating, .connected:
            return
        }
    }

    /// Leaves the "Can't reach Ada" screen for the connect form, keeping the saved token.
    func editConnection() {
        operationID += 1
        state = .disconnected
    }

    func connect(rawURL: String, rawToken: String) async {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        // A blank token field keeps the token already saved on this iPhone, so changing the address doesn't need it again.
        if token.isEmpty, let saved = try? tokenStore.readToken(), !saved.isEmpty { token = saved }
        guard !token.isEmpty else {
            state = .failed(message: String(localized: "Enter a personal app token."), canEditCredentials: true)
            return
        }
        await validate(rawURL: rawURL, token: token, persist: true, restoring: false)
    }

    func signOut() {
        operationID += 1
        // This iPhone stops getting the account's notifications.
        if let api = makeAPIClient() as? any AdaPushAPI { PushNotifications.shared.signingOut(api: api) }
        do {
            try tokenStore.removeToken()
            connectedServerURL = nil
            state = .disconnected
        } catch {
            state = .failed(message: error.localizedDescription, canEditCredentials: true)
        }
    }

    private func validate(rawURL: String, token: String, persist: Bool, restoring: Bool) async {
        operationID += 1
        let currentOperation = operationID
        state = restoring ? .restoring : .validating

        do {
            let url = try ServerURLValidator.normalize(rawURL, allowsLocalHTTP: Self.allowsLocalHTTP)
            let me = try await makeClient(url, token).me()
            guard currentOperation == operationID, !Task.isCancelled else { return }

            // Never replace working credentials until the new connection has been validated.
            if persist {
                try tokenStore.saveToken(token)
                serverURLStore.saveServerURL(url.absoluteString)
            }
            connectedServerURL = url
            state = .connected(me)
        } catch is CancellationError {
            return
        } catch {
            guard currentOperation == operationID else { return }
            if restoring, Self.isUnreachable(error) {
                state = .unreachable(message: error.localizedDescription)
            } else {
                state = .failed(message: error.localizedDescription, canEditCredentials: true)
            }
        }
    }

    /// True for failures that say nothing about the token: no network, a timeout, or the server being down.
    static func isUnreachable(_ error: Error) -> Bool {
        switch error as? AdaAPIError {
        case .transport:
            true
        case .server(let status, _):
            status >= 500
        default:
            false
        }
    }

    private static var allowsLocalHTTP: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}
