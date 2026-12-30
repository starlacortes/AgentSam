import Foundation
import Observation

/// Settings › Connections: the list from the server, which one is busy, and what the last action said.
/// Every change goes through the server, and the screen shows what it sent back.
@MainActor
@Observable
final class ConnectionsModel {
    private(set) var connectors: [ConnectorStatus] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    /// Connectors with a request in flight, so their controls wait.
    private(set) var busy: Set<String> = []
    var errorMessage: String?
    /// A short result for one connector, such as a passed test or saved token.
    private(set) var notices: [String: Notice] = [:]
    /// Bumped after a change lands or fails, for haptics.
    private(set) var successCount = 0
    private(set) var failureCount = 0

    struct Notice: Equatable {
        var message: String
        var ok: Bool
    }

    let api: any AdaConnectionsAPI
    /// Only admins may change connections; everyone else sees them read-only.
    let canEdit: Bool
    private let authenticationFailed: () -> Void

    init(api: any AdaConnectionsAPI, canEdit: Bool, authenticationFailed: @escaping () -> Void = {}) {
        self.api = api
        self.canEdit = canEdit
        self.authenticationFailed = authenticationFailed
    }

    func connector(id: String) -> ConnectorStatus? { connectors.first { $0.id == id } }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            connectors = try await api.connectors()
            hasLoaded = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// Reads one again, after Google sign-in or a change made elsewhere.
    func reload(id: String) async {
        guard let fresh = try? await api.connector(id: id) else { return }
        replace(fresh)
    }

    func setEnabled(_ on: Bool, id: String) async {
        await change(id) { try await self.api.updateConnector(id: id, enabled: on, permissions: nil) }
    }

    func setPermission(_ keyPath: WritableKeyPath<ConnectorPermissions, Bool>, to on: Bool, id: String) async {
        guard var permissions = connector(id: id)?.permissions else { return }
        permissions[keyPath: keyPath] = on
        await change(id) { try await self.api.updateConnector(id: id, enabled: nil, permissions: permissions) }
    }

    func test(id: String) async {
        await run(id) {
            let result = try await self.api.testConnector(id: id)
            self.notices[id] = Notice(message: result.message, ok: result.ok)
            if result.ok { self.successCount += 1 } else { self.failureCount += 1 }
        }
    }

    func disconnect(id: String) async {
        await run(id) {
            try await self.api.disconnectConnector(id: id)
            self.replace(try await self.api.connector(id: id))
            self.notices[id] = Notice(message: settingsText("Disconnected. Ada no longer has access."), ok: true)
            self.successCount += 1
        }
    }

    /// Returns true once the server accepted the token, so the field can clear.
    func saveToken(_ token: String, id: String) async -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await run(id) {
            try await self.api.saveConnectorToken(id: id, token: trimmed)
            self.replace(try await self.api.connector(id: id))
            self.notices[id] = Notice(message: settingsText("Token saved."), ok: true)
            self.successCount += 1
        }
    }

    func saveGoogleAds(developerToken: String, customerID: String) async -> Bool {
        let token = developerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let customer = customerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty || !customer.isEmpty else { return false }
        return await run("googleads") {
            try await self.api.saveGoogleAdsCredentials(developerToken: token.isEmpty ? nil : token, customerID: customer.isEmpty ? nil : customer)
            self.replace(try await self.api.connector(id: "googleads"))
            self.notices["googleads"] = Notice(message: settingsText("Credentials saved."), ok: true)
            self.successCount += 1
        }
    }

    /// The Google sign-in page for Gmail or Google Ads, or nil with the reason in `notices`.
    func signInURL(id: String) async -> URL? {
        var url: URL?
        await run(id) { url = try await self.api.authorizeConnector(id: id) }
        return url
    }

    func clearNotice(id: String) { notices[id] = nil }

    // MARK: Plumbing

    private func change(_ id: String, _ work: @escaping () async throws -> ConnectorStatus) async {
        await run(id) {
            self.replace(try await work())
            self.successCount += 1
        }
    }

    @discardableResult
    private func run(_ id: String, _ work: @escaping () async throws -> Void) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        notices[id] = nil
        defer { busy.remove(id) }
        do {
            try await work()
            return true
        } catch is CancellationError {
            return false
        } catch {
            notices[id] = Notice(message: message(for: error), ok: false)
            failureCount += 1
            return false
        }
    }

    private func replace(_ status: ConnectorStatus) {
        if let index = connectors.firstIndex(where: { $0.id == status.id }) {
            connectors[index] = status
        } else {
            connectors.append(status)
        }
    }

    private func message(for error: Error) -> String {
        if case AdaAPIError.invalidCredentials = error { authenticationFailed() }
        if case AdaAPIError.permissionDenied = error { return settingsText("Only an admin can change connections.") }
        return (error as? LocalizedError)?.errorDescription ?? settingsText("Check your connection, then try again.")
    }
}
