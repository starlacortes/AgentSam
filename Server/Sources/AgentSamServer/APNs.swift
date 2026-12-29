import Foundation
import Crypto
import AsyncHTTPClient
import Vapor
import AgentSamCore

// iPhone notifications through Apple Push Notification service (APNs), for the native Ada app.
//
// The server signs each request with an App Store Connect "APNs key" (.p8, ES256 JWT). Until the
// operator sets that key (AGENTSAM_APNS_KEY_ID, AGENTSAM_APNS_TEAM_ID and AGENTSAM_APNS_KEY or
// AGENTSAM_APNS_KEY_FILE), phones can still register, and nothing is sent: `configured` is false
// and every send returns 0 without a network call.

/// What the operator set up for APNs. Read once at start.
struct APNsConfig: Sendable, Equatable {
    var keyID: String
    var teamID: String
    /// The .p8 key, PEM ("-----BEGIN PRIVATE KEY-----").
    var privateKeyPEM: String
    /// The app's bundle ID.
    var topic: String

    static let defaultTopic = "com.starlacortes.ada"

    var isComplete: Bool { !keyID.isEmpty && !teamID.isEmpty && !privateKeyPEM.isEmpty && !topic.isEmpty }

    static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> APNsConfig? {
        func value(_ name: String) -> String { (env[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var pem = value("AGENTSAM_APNS_KEY")
        if pem.isEmpty, !value("AGENTSAM_APNS_KEY_FILE").isEmpty,
           let text = try? String(contentsOfFile: value("AGENTSAM_APNS_KEY_FILE"), encoding: .utf8) {
            pem = text
        }
        let config = APNsConfig(
            keyID: value("AGENTSAM_APNS_KEY_ID"),
            teamID: value("AGENTSAM_APNS_TEAM_ID"),
            privateKeyPEM: normalizePEM(pem),
            topic: value("AGENTSAM_APNS_TOPIC").isEmpty ? defaultTopic : value("AGENTSAM_APNS_TOPIC")
        )
        return config.isComplete ? config : nil
    }

    /// Railway and other dashboards often keep a pasted key on one line, with literal "\n" or with
    /// spaces where the line breaks were. Both become a PEM again.
    static func normalizePEM(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let begin = "-----BEGIN PRIVATE KEY-----", end = "-----END PRIVATE KEY-----"
        if !text.contains("\n"), text.hasPrefix(begin), text.hasSuffix(end) {
            let body = text.dropFirst(begin.count).dropLast(end.count).replacingOccurrences(of: " ", with: "")
            var lines: [String] = []
            var rest = Substring(body)
            while !rest.isEmpty { lines.append(String(rest.prefix(64))); rest = rest.dropFirst(64) }
            text = ([begin] + lines + [end]).joined(separator: "\n")
        }
        return text
    }
}

/// Which notifications one iPhone wants. Approvals, jobs and automations are on by default; replies too,
/// since the app hides a reply's banner while that chat is open.
struct APNsPreferences: Codable, Sendable, Equatable {
    var approvals = true
    var jobs = true
    var automations = true
    var replies = true
    /// Show what Ada said or wants to do. Off sends only "Ada replied" / "Ada needs your approval".
    var previews = true

    init(approvals: Bool = true, jobs: Bool = true, automations: Bool = true, replies: Bool = true, previews: Bool = true) {
        self.approvals = approvals
        self.jobs = jobs
        self.automations = automations
        self.replies = replies
        self.previews = previews
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        approvals = try c.decodeIfPresent(Bool.self, forKey: .approvals) ?? true
        jobs = try c.decodeIfPresent(Bool.self, forKey: .jobs) ?? true
        automations = try c.decodeIfPresent(Bool.self, forKey: .automations) ?? true
        replies = try c.decodeIfPresent(Bool.self, forKey: .replies) ?? true
        previews = try c.decodeIfPresent(Bool.self, forKey: .previews) ?? true
    }

    func allows(_ kind: APNsAlert.Kind) -> Bool {
        switch kind {
        case .approval: approvals
        case .job: jobs
        case .automation: automations
        case .reply: replies
        case .test: true
        }
    }
}

/// One iPhone, signed in as one owner.
struct APNsDevice: Codable, Sendable, Equatable {
    enum Environment: String, Codable, Sendable { case production, sandbox }

    var ownerID: String
    /// The device token, lowercase hex.
    var token: String
    var environment: Environment
    var label: String?
    /// "en" or "es": the language the alert is written in.
    var language: String
    var preferences: APNsPreferences
    var createdAt: Date
    var updatedAt: Date
}

/// One notification, before it's written for a device's language.
struct APNsAlert: Sendable, Equatable {
    enum Kind: String, Sendable { case approval, job, automation, reply, test }

    var kind: Kind
    var conversationID: UUID?
    var actionID: UUID?
    /// When the approval stops being valid; the alert is dropped by Apple after it.
    var expiresAt: Date?
    /// Words for the alert, per language, with and without a preview.
    var title: [String: String]
    var body: [String: String]
    var privateBody: [String: String]

    func text(_ map: [String: String], language: String) -> String { map[language] ?? map["en"] ?? "" }
}

/// Sends an HTTP/2 request to APNs. A protocol so tests can answer without Apple.
protocol APNsTransport: Sendable {
    func post(url: URL, headers: [(String, String)], body: Data) async throws -> (status: Int, body: Data)
}

/// The real transport: AsyncHTTPClient, which speaks HTTP/2 (APNs requires it) on Linux and macOS.
struct HTTP2APNsTransport: APNsTransport {
    func post(url: URL, headers: [(String, String)], body: Data) async throws -> (status: Int, body: Data) {
        var request = HTTPClientRequest(url: url.absoluteString)
        request.method = .POST
        for (name, value) in headers { request.headers.add(name: name, value: value) }
        request.body = .bytes(ByteBuffer(bytes: body))
        let response = try await HTTPClient.shared.execute(request, timeout: .seconds(15))
        let bytes = try await response.body.collect(upTo: 64 * 1024)
        return (Int(response.status.code), Data(bytes.readableBytesView))
    }
}

actor APNsCenter {
    static let maxPerOwner = 10

    private let directory: URL
    private let config: APNsConfig?
    private let transport: any APNsTransport
    private var signingKey: P256.Signing.PrivateKey?
    private var cachedToken: (jwt: String, issuedAt: Date)?
    /// Set when the key in the environment could not be read, so the status can say why.
    private(set) var keyProblem: String?

    init(dataDir: URL, config: APNsConfig?, transport: any APNsTransport = HTTP2APNsTransport()) {
        directory = dataDir.appendingPathComponent("push", isDirectory: true)
        self.config = config
        self.transport = transport
        if let config {
            do {
                signingKey = try P256.Signing.PrivateKey(pemRepresentation: config.privateKeyPEM)
            } catch {
                keyProblem = "AGENTSAM_APNS_KEY is not a readable .p8 key."
                print("APNs: \(keyProblem!) iPhone notifications are off.")
            }
        }
    }

    /// True when the server can send: the key is set and readable.
    var configured: Bool { config != nil && signingKey != nil }

    // MARK: Devices

    static func normalizedToken(_ raw: String) -> String? {
        let token = raw.lowercased().filter { !$0.isWhitespace && $0 != "<" && $0 != ">" }
        guard (64...200).contains(token.count), token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
    }

    func devices(ownerID: String) -> [APNsDevice] { load().filter { $0.ownerID == ownerID } }

    func device(ownerID: String, token: String) -> APNsDevice? {
        guard let token = Self.normalizedToken(token) else { return nil }
        return load().first { $0.ownerID == ownerID && $0.token == token }
    }

    /// Saves or refreshes a device. A token signed in under someone else before moves to this owner,
    /// keeping nothing of theirs. Preferences already saved for this owner stay unless new ones are given.
    func register(ownerID: String, token raw: String, environment: APNsDevice.Environment, label: String?, language: String, preferences: APNsPreferences?) -> APNsDevice? {
        guard let token = Self.normalizedToken(raw) else { return nil }
        var all = load()
        let previous = all.first { $0.token == token && $0.ownerID == ownerID }
        all.removeAll { $0.token == token }
        let now = Date()
        let device = APNsDevice(
            ownerID: ownerID,
            token: token,
            environment: environment,
            label: label.map { String($0.prefix(80)) },
            language: language == "es" ? "es" : "en",
            preferences: preferences ?? previous?.preferences ?? APNsPreferences(),
            createdAt: previous?.createdAt ?? now,
            updatedAt: now
        )
        all.append(device)
        let mine = all.filter { $0.ownerID == ownerID }
        if mine.count > Self.maxPerOwner {
            let drop = Set(mine.sorted { $0.updatedAt < $1.updatedAt }.prefix(mine.count - Self.maxPerOwner).map(\.token))
            all.removeAll { drop.contains($0.token) }
        }
        save(all)
        return device
    }

    func setPreferences(ownerID: String, token raw: String, _ preferences: APNsPreferences) -> APNsDevice? {
        guard let token = Self.normalizedToken(raw) else { return nil }
        var all = load()
        guard let index = all.firstIndex(where: { $0.token == token && $0.ownerID == ownerID }) else { return nil }
        all[index].preferences = preferences
        all[index].updatedAt = Date()
        save(all)
        return all[index]
    }

    func unregister(ownerID: String, token raw: String) {
        guard let token = Self.normalizedToken(raw) else { return }
        save(load().filter { !($0.token == token && $0.ownerID == ownerID) })
    }

    // MARK: Sending

    /// Sends the alert to the owner's devices that want it (or to one device). Returns how many Apple accepted.
    @discardableResult
    func send(_ alert: APNsAlert, ownerID: String, onlyToken: String? = nil) async -> Int {
        guard configured, let config else { return 0 }
        let targets = devices(ownerID: ownerID).filter { device in
            if let onlyToken { return device.token == Self.normalizedToken(onlyToken) }
            return device.preferences.allows(alert.kind)
        }
        var delivered = 0
        for device in targets {
            guard let jwt = authorizationToken() else { return delivered }
            let host = device.environment == .sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
            guard let url = URL(string: "https://\(host)/3/device/\(device.token)") else { continue }
            var headers: [(String, String)] = [
                ("authorization", "bearer \(jwt)"),
                ("apns-topic", config.topic),
                ("apns-push-type", "alert"),
                ("apns-priority", "10"),
                ("content-type", "application/json"),
            ]
            let expiry = alert.expiresAt ?? Date().addingTimeInterval(alert.kind == .reply ? 6 * 3600 : 24 * 3600)
            headers.append(("apns-expiration", String(Int(expiry.timeIntervalSince1970))))
            if let collapse = alert.actionID?.uuidString ?? (alert.kind == .reply ? alert.conversationID?.uuidString : nil) {
                headers.append(("apns-collapse-id", collapse))
            }
            let body = Self.payload(alert, for: device)
            do {
                let (status, response) = try await transport.post(url: url, headers: headers, body: body)
                if status == 200 {
                    delivered += 1
                } else {
                    let reason = Self.reason(response)
                    if status == 410 || reason == "BadDeviceToken" || reason == "Unregistered" {
                        unregister(ownerID: device.ownerID, token: device.token)
                    } else if status == 403, reason == "ExpiredProviderToken" || reason == "InvalidProviderToken" {
                        cachedToken = nil
                    }
                    print("APNs: \(status) \(reason ?? "") for a device of \(String(device.ownerID.prefix(8)))")
                }
            } catch {
                print("APNs: could not reach Apple: \(error)")
            }
        }
        return delivered
    }

    static func reason(_ body: Data) -> String? {
        struct Failure: Decodable { var reason: String? }
        return (try? JSONDecoder().decode(Failure.self, from: body))?.reason
    }

    /// The JSON Apple delivers. `aps` is what iOS shows; `ada` is what the app reads to open the chat or answer.
    static func payload(_ alert: APNsAlert, for device: APNsDevice) -> Data {
        let language = device.language
        let body = device.preferences.previews ? alert.text(alert.body, language: language) : alert.text(alert.privateBody, language: language)
        var aps: [String: Any] = [
            "alert": ["title": alert.text(alert.title, language: language), "body": body],
            "sound": "default",
        ]
        if let conversationID = alert.conversationID { aps["thread-id"] = conversationID.uuidString }
        if alert.kind == .approval { aps["category"] = "ADA_APPROVAL" }
        var ada: [String: Any] = ["kind": alert.kind.rawValue]
        if let conversationID = alert.conversationID { ada["conversationID"] = conversationID.uuidString }
        if let actionID = alert.actionID { ada["actionID"] = actionID.uuidString }
        if let expiresAt = alert.expiresAt { ada["expiresAt"] = Int(expiresAt.timeIntervalSince1970) }
        let object: [String: Any] = ["aps": aps, "ada": ada]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// The provider token: an ES256 JWT, reused for 45 minutes (Apple wants a new one at least hourly,
    /// and no more often than every 20 minutes).
    func authorizationToken(now: Date = Date()) -> String? {
        if let cachedToken, now.timeIntervalSince(cachedToken.issuedAt) < 45 * 60 { return cachedToken.jwt }
        guard let config, let signingKey else { return nil }
        let header = WebPushCenter.base64URL(Data(#"{"alg":"ES256","kid":"\#(config.keyID)"}"#.utf8))
        let claims = WebPushCenter.base64URL(Data(#"{"iat":\#(Int(now.timeIntervalSince1970)),"iss":"\#(config.teamID)"}"#.utf8))
        let input = "\(header).\(claims)"
        guard let signature = try? signingKey.signature(for: Data(input.utf8)) else { return nil }
        let jwt = "\(input).\(WebPushCenter.base64URL(signature.rawRepresentation))"
        cachedToken = (jwt, now)
        return jwt
    }

    // MARK: Storage

    private var devicesURL: URL { directory.appendingPathComponent("apns-devices.json") }

    private func load() -> [APNsDevice] {
        guard let data = try? Data(contentsOf: devicesURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([APNsDevice].self, from: data)) ?? []
    }

    private func save(_ devices: [APNsDevice]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(devices) else { return }
        try? data.write(to: devicesURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: devicesURL.path)
    }
}

// MARK: - What each event says

enum APNsAlerts {
    /// Ada asked for a yes before doing something.
    static func approval(_ action: AgentActionRequest) -> APNsAlert {
        let what = String(action.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        return APNsAlert(
            kind: .approval,
            conversationID: action.conversationID,
            actionID: action.id,
            expiresAt: action.expiresAt,
            title: ["en": "Ada needs your approval", "es": "Ada necesita tu aprobación"],
            body: ["en": what.isEmpty ? action.toolName : what, "es": what.isEmpty ? action.toolName : what],
            privateBody: ["en": "Open Ada to approve or deny.", "es": "Abre Ada para aprobar o rechazar."]
        )
    }

    /// A reply ended. Nil when it isn't Ada's or it was stopped with nothing to say.
    static func finished(_ message: ConversationMessage, in conversation: Conversation) -> APNsAlert? {
        guard message.role == .assistant, message.status != .running else { return nil }
        let index = conversation.messages.firstIndex { $0.id == message.id }
        let asked = index.flatMap { i in conversation.messages[..<i].last { $0.role == .user } }
        let automatic = conversation.automationID != nil || asked?.scheduled == true || asked?.trigger != nil
        let kind: APNsAlert.Kind = automatic ? .automation : (message.missionIDs.isEmpty ? .reply : .job)
        let failed = message.status == .failed
        let name = chatName(conversation.title)
        let preview = previewText(message.text)
        let title: [String: String]
        switch (kind, failed) {
        case (.automation, false): title = ["en": "Automation finished: \(name)", "es": "Automatización terminada: \(name)"]
        case (.automation, true): title = ["en": "Automation didn't finish: \(name)", "es": "La automatización no terminó: \(name)"]
        case (.job, false): title = ["en": "Your job is done", "es": "Tu trabajo está listo"]
        case (.job, true): title = ["en": "Your job didn't finish", "es": "Tu trabajo no terminó"]
        case (_, false): title = ["en": "Ada replied", "es": "Ada respondió"]
        case (_, true): title = ["en": "Ada couldn't finish", "es": "Ada no pudo terminar"]
        }
        let fallback = ["en": "In \(name)", "es": "En \(name)"]
        return APNsAlert(
            kind: kind,
            conversationID: conversation.id,
            actionID: nil,
            expiresAt: nil,
            title: title,
            body: preview.isEmpty ? fallback : ["en": preview, "es": preview],
            privateBody: fallback
        )
    }

    static func test() -> APNsAlert {
        APNsAlert(
            kind: .test, conversationID: nil, actionID: nil, expiresAt: nil,
            title: ["en": "Notifications are working", "es": "Las notificaciones funcionan"],
            body: ["en": "Ada will tell you here when she needs you.", "es": "Ada te avisará aquí cuando te necesite."],
            privateBody: ["en": "Ada will tell you here when she needs you.", "es": "Ada te avisará aquí cuando te necesite."]
        )
    }

    static func chatName(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "New conversation" else { return "Ada" }
        return trimmed.count > 48 ? String(trimmed.prefix(47)) + "…" : trimmed
    }

    /// The first words of a reply as plain text: no Markdown marks, links shown by their words, one line.
    static func previewText(_ text: String, limit: Int = 180) -> String {
        var plain = text
        plain = plain.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "(?m)^\\s{0,3}(#{1,6}|>|[-*+]|\\d+\\.)\\s+", with: "", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "[*_`~|]", with: "", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard plain.count > limit else { return plain }
        let cut = plain.prefix(limit - 1)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespaces) + "…"
    }
}
