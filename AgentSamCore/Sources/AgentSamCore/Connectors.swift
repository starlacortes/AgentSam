import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Connector identity & configuration

public enum ConnectorID: String, Codable, CaseIterable, Hashable, Sendable {
    case gmail
    case googleads
    case cloudflare
    case github
    case indigo
    case web

    public var displayName: String {
        switch self {
        case .gmail: "Gmail"
        case .googleads: "Google Ads"
        case .cloudflare: "Cloudflare"
        case .github: "GitHub"
        case .indigo: "Indigo"
        case .web: "Web"
        }
    }

    /// Connectors kept out of the app for now: not listed to users, not described to Ada, and their tools are not offered.
    /// The code stays in place. Re-enable one by removing it here, or at runtime with
    /// `AGENTSAM_SHOW_HIDDEN_CONNECTORS=cloudflare` (comma-separated IDs, or `all`).
    public static let hiddenByDefault: Set<ConnectorID> = [.cloudflare]

    /// The hidden set after applying `AGENTSAM_SHOW_HIDDEN_CONNECTORS`.
    public static var hidden: Set<ConnectorID> {
        let raw = ProcessInfo.processInfo.environment["AGENTSAM_SHOW_HIDDEN_CONNECTORS"] ?? ""
        let shown = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if shown.contains("all") { return [] }
        return hiddenByDefault.filter { !shown.contains($0.rawValue) }
    }

    public var detail: String {
        switch self {
        case .gmail: "Search, read, draft, and optionally send email through your Gmail account."
        case .googleads: "Query your Google Ads accounts with GAQL, read the optimization score and recommendations, with optional changes to campaigns, budgets, bids, ad groups, ads, assets and conversions, and applying or dismissing recommendations (each one approved by you)."
        case .cloudflare: "Inspect Cloudflare zones and DNS, with optional write access."
        case .github: "Read repositories, code, issues, and pull requests on GitHub, with optional write access to a branch."
        case .indigo: "Read Indigo's jobs, quotes, workers and schedule, with optional changes: create and update jobs, assign workers, create draft quotes, and edit the saved price list (each one approved by you)."
        case .web: "Read public web pages, and search the web with a Brave Search key."
        }
    }

    /// KeyRing accounts that hold credentials for this connector. Removing all of them fully disconnects it.
    public var credentialAccounts: [String] {
        switch self {
        case .cloudflare: [CloudflareConnector.tokenAccount]
        case .github: [GitHubConnector.tokenAccount]
        case .web: [WebConnector.braveKeyAccount]
        case .indigo: [IndigoConnector.urlAccount, IndigoConnector.tokenAccount, IndigoConnector.writeTokenAccount]
        case .gmail: [GoogleTokenProvider.refreshAccount(for: self), GoogleTokenProvider.cacheAccount(for: self)]
        case .googleads: [
            GoogleTokenProvider.refreshAccount(for: self),
            GoogleTokenProvider.cacheAccount(for: self),
            GoogleTokenProvider.serviceAccountAccount(for: self),
            GoogleAdsConnector.developerTokenAccount,
            GoogleAdsConnector.customerIdAccount,
        ]
        }
    }
}

public struct ConnectorPermissions: Codable, Hashable, Sendable {
    /// Gmail: allow the gmail_send tool.
    public var sendEmail: Bool
    /// Gmail: allow the gmail_draft tool.
    public var createDraft: Bool
    /// Cloudflare: allow DNS create/update/delete and cache purge tools.
    public var dnsWrite: Bool
    /// GitHub: allow committing files to a non-default branch and commenting on issues/PRs.
    public var githubWrite: Bool
    /// Google Ads: allow changes (status, budgets, and create/update/remove through mutate). Each call still needs approval.
    public var adsWrite: Bool
    /// Indigo: allow creating and updating jobs, assigning workers and creating draft quotes. Each call still needs approval.
    public var indigoWrite: Bool

    public init(sendEmail: Bool = false, createDraft: Bool = false, dnsWrite: Bool = false, githubWrite: Bool = false, adsWrite: Bool = false, indigoWrite: Bool = false) {
        self.sendEmail = sendEmail
        self.createDraft = createDraft
        self.dnsWrite = dnsWrite
        self.githubWrite = githubWrite
        self.adsWrite = adsWrite
        self.indigoWrite = indigoWrite
    }

    /// Every write allowed. Only meaningful as a scope: it is always intersected with the
    /// connector's own toggles, so this means "whatever the user switched on in Connections".
    public static let all = ConnectorPermissions(sendEmail: true, createDraft: true, dnsWrite: true, githubWrite: true, adsWrite: true, indigoWrite: true)

    /// A permission is granted only when both sides allow it.
    public func intersected(with other: ConnectorPermissions) -> ConnectorPermissions {
        ConnectorPermissions(
            sendEmail: sendEmail && other.sendEmail,
            createDraft: createDraft && other.createDraft,
            dnsWrite: dnsWrite && other.dnsWrite,
            githubWrite: githubWrite && other.githubWrite,
            adsWrite: adsWrite && other.adsWrite,
            indigoWrite: indigoWrite && other.indigoWrite
        )
    }

    // Hand-written so configs saved before newer permissions existed still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sendEmail = try c.decodeIfPresent(Bool.self, forKey: .sendEmail) ?? false
        createDraft = try c.decodeIfPresent(Bool.self, forKey: .createDraft) ?? false
        dnsWrite = try c.decodeIfPresent(Bool.self, forKey: .dnsWrite) ?? false
        githubWrite = try c.decodeIfPresent(Bool.self, forKey: .githubWrite) ?? false
        adsWrite = try c.decodeIfPresent(Bool.self, forKey: .adsWrite) ?? false
        indigoWrite = try c.decodeIfPresent(Bool.self, forKey: .indigoWrite) ?? false
    }
}

public struct ConnectorConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: ConnectorID
    public var enabled: Bool
    public var permissions: ConnectorPermissions

    public init(id: ConnectorID, enabled: Bool = true, permissions: ConnectorPermissions = ConnectorPermissions()) {
        self.id = id
        self.enabled = enabled
        self.permissions = permissions
    }

    public static func defaults() -> [ConnectorConfig] {
        ConnectorID.allCases.map { ConnectorConfig(id: $0) }
    }
}

// MARK: - Errors & HTTP plumbing

public struct ConnectorError: Error, LocalizedError, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public enum ConnectorHTTP {
    public static func request(
        _ session: URLSession,
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        jsonBody: [String: Any]? = nil,
        formBody: [String: String]? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }
        if let formBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var components = URLComponents()
            components.queryItems = formBody.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ConnectorError("HTTP \(status): \(googleErrorSummary(data) ?? snippet(data))")
        }
        return data
    }

    /// Google APIs nest the useful part (e.g. Google Ads `requestError: PAGE_SIZE_NOT_SUPPORTED`)
    /// deep in `error.details[].errors[]`, past where a raw snippet gets cut off. Pull it out.
    static func googleErrorSummary(_ data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return nil }
        var parts: [String] = []
        if let status = error["status"] as? String { parts.append(status) }
        for detail in error["details"] as? [[String: Any]] ?? [] {
            for item in detail["errors"] as? [[String: Any]] ?? [] {
                let code = (item["errorCode"] as? [String: Any])?.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
                let message = item["message"] as? String
                parts.append([code, message].compactMap { $0 }.joined(separator: " — "))
            }
        }
        if parts.count <= 1, let message = error["message"] as? String { parts.append(message) }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    public static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConnectorError("Unexpected response format.")
        }
        return object
    }

    public static func url(_ base: String, _ path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(string: base + path)
        if !query.isEmpty { components?.queryItems = query }
        return components?.url
    }

    static func snippet(_ data: Data, limit: Int = 300) -> String {
        let text = String(data: data.prefix(2048), encoding: .utf8) ?? ""
        return String(text.replacingOccurrences(of: "\n", with: " ").prefix(limit))
    }
}

// MARK: - Tool provider protocol

public protocol ConnectorToolProvider: Sendable {
    var id: ConnectorID { get }

    /// True when the connector has the credentials it needs to make calls.
    func isConfigured(keyRing: KeyRing) -> Bool

    /// Tools available under the given permissions (the connector must already be configured).
    func toolDefs(permissions: ConnectorPermissions) -> [APIToolDef]

    func run(_ name: String, args: [String: JSONValue], permissions: ConnectorPermissions, runtime: ConnectorRuntime) async -> ToolOutcome

    func test(runtime: ConnectorRuntime) async -> (ok: Bool, message: String)
}

public extension ConnectorToolProvider {
    func owns(_ toolName: String) -> Bool {
        toolName.hasPrefix(id.rawValue + "_")
    }
}

public struct ConnectorRuntime: Sendable {
    public let keyRing: KeyRing
    public let session: URLSession
    public let google: GoogleOAuth
    /// The approval (or tool call) this run belongs to, when there is one. Indigo uses it as the idempotency key.
    public let requestID: String?

    public init(keyRing: KeyRing, session: URLSession, google: GoogleOAuth, requestID: String? = nil) {
        self.keyRing = keyRing
        self.session = session
        self.google = google
        self.requestID = requestID
    }

    public func googleTokens(for id: ConnectorID) -> GoogleTokenProvider {
        GoogleTokenProvider(connectorID: id, keyRing: keyRing, oauth: google)
    }
}

// MARK: - Hub

/// Central registry used by the engine (and by the apps/server to manage connectors).
public struct ConnectorHub: Sendable {
    public typealias WriteApproval = @Sendable (APIToolCall) async -> String

    public let store: MissionStore
    public let keyRing: KeyRing
    public let session: URLSession
    public let google: GoogleOAuth
    /// Connectors hidden from users and from Ada's tools (see `ConnectorID.hidden`).
    public let hiddenConnectors: Set<ConnectorID>

    public static let providers: [any ConnectorToolProvider] = [
        CloudflareConnector(),
        GitHubConnector(),
        GmailConnector(),
        GoogleAdsConnector(),
        IndigoConnector(),
        WebConnector(),
    ]

    public init(store: MissionStore, keyRing: KeyRing, session: URLSession? = nil, google: GoogleOAuth, hiddenConnectors: Set<ConnectorID> = ConnectorID.hidden) {
        self.store = store
        self.keyRing = keyRing
        self.google = google
        self.hiddenConnectors = hiddenConnectors
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
    }

    public var runtime: ConnectorRuntime {
        ConnectorRuntime(keyRing: keyRing, session: session, google: google)
    }

    /// The connectors users and Ada can see, in display order.
    public var visibleConnectorIDs: [ConnectorID] {
        ConnectorID.allCases.filter { !hiddenConnectors.contains($0) }
    }

    public func provider(for id: ConnectorID) -> (any ConnectorToolProvider)? {
        Self.providers.first { $0.id == id }
    }

    // MARK: Config

    public func configs() async -> [ConnectorConfig] {
        await store.loadConnectorConfigs()
    }

    public func saveConfigs(_ configs: [ConnectorConfig]) async {
        await store.saveConnectorConfigs(configs)
    }

    public func config(for id: ConnectorID) async -> ConnectorConfig {
        (await configs()).first(where: { $0.id == id }) ?? ConnectorConfig(id: id)
    }

    public func setConfig(_ config: ConnectorConfig) async {
        var configs = await configs()
        if let index = configs.firstIndex(where: { $0.id == config.id }) {
            configs[index] = config
        } else {
            configs.append(config)
        }
        await saveConfigs(configs)
    }

    // MARK: Credentials

    public func isConfigured(_ id: ConnectorID) -> Bool {
        provider(for: id)?.isConfigured(keyRing: keyRing) ?? false
    }

    public func disconnect(_ id: ConnectorID) {
        for account in id.credentialAccounts {
            keyRing.remove(account)
        }
    }

    // MARK: Tool surface

    public func owns(_ toolName: String) -> Bool {
        Self.providers.contains { $0.owns(toolName) }
    }

    public static let readOnlyToolNames: Set<String> = [
        "gmail_search", "gmail_read",
        "googleads_accounts", "googleads_campaigns", "googleads_query", "googleads_validate", "googleads_recommendations",
        "cloudflare_zones", "cloudflare_dns_list",
        "github_repos", "github_read", "github_search", "github_issues", "github_issue",
        "indigo_snapshot", "indigo_changes", "indigo_preview",
        "web_fetch", "web_search",
    ]

    public func toolDefs(scope: ToolScope? = nil, readOnly: Bool = false) async -> [APIToolDef] {
        var defs: [APIToolDef] = []
        for provider in Self.providers where !hiddenConnectors.contains(provider.id) {
            let config = await config(for: provider.id)
            guard config.enabled, provider.isConfigured(keyRing: keyRing) else { continue }
            if let scope, !scope.connectorIDs.contains(provider.id) { continue }
            let permissions = scope.map { config.permissions.intersected(with: $0.permissions) } ?? config.permissions
            if let web = provider as? WebConnector {
                defs += web.toolDefs(keyRing: keyRing).filter { !readOnly || Self.readOnlyToolNames.contains($0.function.name) }
            } else if let indigo = provider as? IndigoConnector {
                defs += indigo.toolDefs(permissions: permissions, keyRing: keyRing).filter { !readOnly || Self.readOnlyToolNames.contains($0.function.name) }
            } else {
                defs += provider.toolDefs(permissions: permissions).filter { !readOnly || Self.readOnlyToolNames.contains($0.function.name) }
            }
        }
        return defs
    }

    public func run(call: APIToolCall, scope: ToolScope? = nil, readOnly: Bool = false, approval: WriteApproval? = nil, approved: Bool = false) async -> ToolOutcome {
        guard let provider = Self.providers.first(where: { $0.owns(call.function.name) }) else {
            return .failure("Unknown tool: \(call.function.name).")
        }
        guard !readOnly || Self.readOnlyToolNames.contains(call.function.name) else {
            return .failure("Ada only has read-only connector access in this conversation.")
        }
        if let scope, !scope.connectorIDs.contains(provider.id) {
            return .failure("This team does not have access to \(provider.id.displayName).")
        }
        guard !hiddenConnectors.contains(provider.id) else {
            return .failure("The \(provider.id.displayName) connector is disabled in this version of Ada.")
        }
        let config = await config(for: provider.id)
        guard config.enabled else {
            return .failure("The \(provider.id.displayName) connector is disabled. Enable it in Connections.")
        }
        guard provider.isConfigured(keyRing: keyRing) else {
            return .failure("The \(provider.id.displayName) connector is not connected. Connect it in Connections.")
        }
        let permissions = scope.map { config.permissions.intersected(with: $0.permissions) } ?? config.permissions
        if !readOnly && !Self.readOnlyToolNames.contains(call.function.name) && !approved {
            guard let approval else { return .failure("Connector writes require an explicit user approval.") }
            let decision = await approval(call)
            guard decision.hasPrefix("approved:") else { return .failure(decision) }
        }
        let args = AgentTools.arguments(of: call)
        let runtime = ConnectorRuntime(keyRing: keyRing, session: session, google: google, requestID: call.id)
        return await provider.run(call.function.name, args: args, permissions: permissions, runtime: runtime)
    }

    // MARK: Status & tests

    public func status(for id: ConnectorID) async -> ConnectorStatus {
        let config = await config(for: id)
        return ConnectorStatus(
            id: id,
            name: id.displayName,
            detail: id.detail,
            enabled: config.enabled,
            // For the web connector, "configured" means web search has a key; fetching always works.
            configured: id == .web ? WebConnector.hasSearchKey(keyRing) : (provider(for: id)?.isConfigured(keyRing: keyRing) ?? false),
            permissions: config.permissions,
            oauthAvailable: google.isConfigured
        )
    }

    public func test(_ id: ConnectorID) async -> (ok: Bool, message: String) {
        guard let provider = provider(for: id) else {
            return (false, "Unknown connector: \(id.rawValue).")
        }
        guard provider.isConfigured(keyRing: keyRing) else {
            return (false, "\(id.displayName) is not connected yet.")
        }
        return await provider.test(runtime: runtime)
    }
}
