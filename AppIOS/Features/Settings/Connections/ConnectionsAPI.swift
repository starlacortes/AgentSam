import Foundation

/// What each connector may do beyond reading. Older servers leave some out, so missing ones read as off.
struct ConnectorPermissions: Codable, Equatable, Sendable {
    var sendEmail = false
    var createDraft = false
    var dnsWrite = false
    var githubWrite = false
    var adsWrite = false

    init(sendEmail: Bool = false, createDraft: Bool = false, dnsWrite: Bool = false, githubWrite: Bool = false, adsWrite: Bool = false) {
        self.sendEmail = sendEmail
        self.createDraft = createDraft
        self.dnsWrite = dnsWrite
        self.githubWrite = githubWrite
        self.adsWrite = adsWrite
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sendEmail = try container.decodeIfPresent(Bool.self, forKey: .sendEmail) ?? false
        createDraft = try container.decodeIfPresent(Bool.self, forKey: .createDraft) ?? false
        dnsWrite = try container.decodeIfPresent(Bool.self, forKey: .dnsWrite) ?? false
        githubWrite = try container.decodeIfPresent(Bool.self, forKey: .githubWrite) ?? false
        adsWrite = try container.decodeIfPresent(Bool.self, forKey: .adsWrite) ?? false
    }
}

/// One connection as `GET /api/connectors` reports it, the same list the web's Settings › Connections shows.
struct ConnectorStatus: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var detail: String
    var enabled: Bool
    /// True once a token or Google sign-in is saved.
    var configured: Bool
    var permissions: ConnectorPermissions
    /// Google sign-in is set up on the server.
    var oauthAvailable: Bool

    /// Gmail and Google Ads connect by signing in with Google.
    var usesGoogleSignIn: Bool { id == "gmail" || id == "googleads" }
    /// GitHub and Cloudflare connect with a pasted token.
    var usesToken: Bool { id == "github" || id == "cloudflare" }
}

struct ConnectorTestResult: Codable, Equatable, Sendable {
    var ok: Bool
    var message: String
}

/// The server's connector endpoints. Reading is open to everyone; changes are admin-only on the server.
protocol AdaConnectionsAPI {
    func connectors() async throws -> [ConnectorStatus]
    func connector(id: String) async throws -> ConnectorStatus
    func updateConnector(id: String, enabled: Bool?, permissions: ConnectorPermissions?) async throws -> ConnectorStatus
    func testConnector(id: String) async throws -> ConnectorTestResult
    func disconnectConnector(id: String) async throws
    /// GitHub or Cloudflare: the server checks the token before it saves it.
    func saveConnectorToken(id: String, token: String) async throws
    func saveGoogleAdsCredentials(developerToken: String?, customerID: String?) async throws
    /// The Google sign-in page to open; Google sends the browser back to the server afterwards.
    func authorizeConnector(id: String) async throws -> URL
}

extension AdaAPIClient: AdaConnectionsAPI {
    func connectors() async throws -> [ConnectorStatus] {
        try Self.decodeConnections(try await perform(request: makeRequest(path: ["connectors"])))
    }

    func connector(id: String) async throws -> ConnectorStatus {
        try Self.decodeConnections(try await perform(request: makeRequest(path: ["connectors", id])))
    }

    func updateConnector(id: String, enabled: Bool?, permissions: ConnectorPermissions?) async throws -> ConnectorStatus {
        struct Body: Encodable { var enabled: Bool?; var permissions: ConnectorPermissions? }
        let body = try JSONEncoder().encode(Body(enabled: enabled, permissions: permissions))
        return try Self.decodeConnections(try await perform(request: makeRequest(path: ["connectors", id], method: "PATCH", body: body)))
    }

    func testConnector(id: String) async throws -> ConnectorTestResult {
        try Self.decodeConnections(try await perform(request: makeRequest(path: ["connectors", id, "test"], method: "POST")))
    }

    func disconnectConnector(id: String) async throws {
        _ = try await perform(request: makeRequest(path: ["connectors", id, "disconnect"], method: "POST"))
    }

    func saveConnectorToken(id: String, token: String) async throws {
        struct Body: Encodable { var key: String }
        let body = try JSONEncoder().encode(Body(key: token))
        _ = try await perform(request: makeRequest(path: ["connectors", id, "token"], method: "POST", body: body))
    }

    func saveGoogleAdsCredentials(developerToken: String?, customerID: String?) async throws {
        struct Body: Encodable { var developerToken: String?; var customerId: String? }
        let body = try JSONEncoder().encode(Body(developerToken: developerToken, customerId: customerID))
        _ = try await perform(request: makeRequest(path: ["connectors", "googleads", "credentials"], method: "POST", body: body))
    }

    func authorizeConnector(id: String) async throws -> URL {
        struct Body: Encodable { var clientKind = "browser" }
        struct Started: Decodable { var url: String }
        let data = try await perform(request: makeRequest(path: ["connectors", id, "authorize"], method: "POST", body: try JSONEncoder().encode(Body())))
        let started: Started = try Self.decodeConnections(data)
        // Like the web app: only ever open an https sign-in page.
        guard let url = URL(string: started.url), url.scheme?.lowercased() == "https" else {
            throw AdaAPIError.badRequest(settingsText("The server returned an invalid sign-in address."))
        }
        return url
    }

    static func decodeConnections<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw AdaAPIError.decodingFailed }
    }
}
