import Foundation

/// The notification words, from the Notifications String Catalog (English source, Spanish translation).
func pushText(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "Notifications")
}

/// Which notifications this iPhone wants. Matches the server's `APNsPreferences`.
struct PushPreferences: Codable, Equatable, Sendable {
    var approvals = true
    var jobs = true
    var automations = true
    var replies = true
    /// Show what Ada said or wants to do on the notification itself.
    var previews = true
}

/// What the server says about notifications for this iPhone.
struct PushStatus: Decodable, Equatable, Sendable {
    /// True when the server has an APNs key and can send.
    var configured: Bool
    var registered: Bool
    var preferences: PushPreferences
    var devices: Int
    var problem: String?
}

struct PushTestResult: Decodable, Equatable, Sendable {
    var delivered: Int
    var configured: Bool
}

/// Where Apple delivers to: builds run from Xcode use the sandbox, TestFlight and the App Store production.
enum PushEnvironment: String, Sendable {
    case production, sandbox

    static var current: PushEnvironment {
        #if DEBUG
        .sandbox
        #else
        .production
        #endif
    }
}

protocol AdaPushAPI {
    func pushStatus(token: String?) async throws -> PushStatus
    func registerPush(token: String, environment: PushEnvironment, label: String, preferences: PushPreferences?) async throws -> PushStatus
    func setPushPreferences(_ preferences: PushPreferences, token: String) async throws -> PushStatus
    func unregisterPush(token: String) async throws
    func sendTestPush(token: String) async throws -> PushTestResult
}

extension AdaAPIClient: AdaPushAPI {
    func pushStatus(token: String?) async throws -> PushStatus {
        var request = makeRequest(path: ["push", "apns"])
        if let token, var components = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) {
            components.queryItems = [URLQueryItem(name: "token", value: token)]
            request.url = components.url
        }
        return try decodePush(try await perform(request: request))
    }

    func registerPush(token: String, environment: PushEnvironment, label: String, preferences: PushPreferences?) async throws -> PushStatus {
        struct Body: Encodable {
            var token: String
            var environment: String
            var label: String
            var language: String
            var preferences: PushPreferences?
        }
        let body = try JSONEncoder().encode(Body(token: token, environment: environment.rawValue, label: label, language: AppLanguage.preferred.rawValue, preferences: preferences))
        return try decodePush(try await perform(request: makeRequest(path: ["push", "apns", "register"], method: "POST", body: body)))
    }

    func setPushPreferences(_ preferences: PushPreferences, token: String) async throws -> PushStatus {
        struct Body: Encodable { var token: String; var preferences: PushPreferences }
        let body = try JSONEncoder().encode(Body(token: token, preferences: preferences))
        return try decodePush(try await perform(request: makeRequest(path: ["push", "apns", "preferences"], method: "POST", body: body)))
    }

    func unregisterPush(token: String) async throws {
        struct Body: Encodable { var token: String }
        _ = try await perform(request: makeRequest(path: ["push", "apns", "unregister"], method: "POST", body: try JSONEncoder().encode(Body(token: token))))
    }

    func sendTestPush(token: String) async throws -> PushTestResult {
        struct Body: Encodable { var token: String }
        let data = try await perform(request: makeRequest(path: ["push", "apns", "test"], method: "POST", body: try JSONEncoder().encode(Body(token: token))))
        return try decodePush(data)
    }

    private func decodePush<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}

/// What a notification carries for the app: which chat, which approval, and what kind of news it is.
struct PushPayload: Equatable, Sendable {
    enum Kind: String, Sendable { case approval, job, automation, reply, test }

    var kind: Kind
    var conversationID: UUID?
    var actionID: UUID?
    var expiresAt: Date?

    init(kind: Kind, conversationID: UUID? = nil, actionID: UUID? = nil, expiresAt: Date? = nil) {
        self.kind = kind
        self.conversationID = conversationID
        self.actionID = actionID
        self.expiresAt = expiresAt
    }

    /// Reads the `ada` part of a notification's userInfo. Nil for anything that isn't Ada's.
    init?(userInfo: [AnyHashable: Any]) {
        guard let ada = userInfo["ada"] as? [String: Any],
              let kind = (ada["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        self.kind = kind
        conversationID = (ada["conversationID"] as? String).flatMap(UUID.init(uuidString:))
        actionID = (ada["actionID"] as? String).flatMap(UUID.init(uuidString:))
        if let seconds = (ada["expiresAt"] as? NSNumber)?.doubleValue {
            expiresAt = Date(timeIntervalSince1970: seconds)
        }
    }

    /// Whether to show this notification while the app is open: not for the chat on screen, where
    /// the reply or the approval card is already in view.
    func showsWhileOpen(visibleChats: Set<UUID>) -> Bool {
        guard let conversationID else { return true }
        return !visibleChats.contains(conversationID)
    }
}

extension Data {
    /// A device token as Apple's servers expect it: lowercase hex.
    var hexToken: String { map { String(format: "%02x", $0) }.joined() }
}
