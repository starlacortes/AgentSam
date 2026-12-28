import Foundation

/// How long archived chats are kept before the server deletes them. `nil` keeps them forever.
struct ArchiveSettings: Codable, Equatable, Sendable {
    /// The choices the server accepts, in days.
    static let choices: [Int?] = [7, 30, 90, 365, nil]

    var retentionDays: Int?
    /// False until the person has chosen once; the first archive asks.
    var configured: Bool

    static func label(for days: Int?) -> String {
        switch days {
        case 7: String(localized: "7 days")
        case 30: String(localized: "30 days")
        case 90: String(localized: "90 days")
        case 365: String(localized: "1 year")
        default: String(localized: "Never delete")
        }
    }

    /// Whole days until an archived chat is deleted, or nil when archives are kept forever.
    func daysLeft(archivedAt: Date, now: Date = Date()) -> Int? {
        guard let retentionDays else { return nil }
        let deadline = archivedAt.addingTimeInterval(TimeInterval(retentionDays) * 86_400)
        return max(0, Int((deadline.timeIntervalSince(now) / 86_400).rounded(.up)))
    }
}

/// "Where we left off": what is going on across earlier chats, shown on a new chat.
struct ContextDigest: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var text: String
        var conversationID: UUID?
        var conversationTitle: String?
        var createdAt: Date
    }

    struct Project: Codable, Equatable, Sendable {
        var name: String
        var lastActive: Date
        var conversationID: UUID?
        var conversationTitle: String?
        var lastTopic: String?
    }

    var enabled: Bool
    var projects: [Project]
    var decisions: [Item]
    var openLoops: [Item]
    var updatedAt: Date?

    var isEmpty: Bool { !enabled || (projects.isEmpty && decisions.isEmpty && openLoops.isEmpty) }
}

/// A prompt the person saved to reuse. Tapping its card puts the text in the composer.
struct PromptCard: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var text: String
    var createdAt: Date
}

/// What the chat list needs beyond reading and sending chats. Kept apart from `AdaAPIClientProtocol`
/// so the list's extras can grow without every fake client having to follow.
protocol ChatListAPI {
    func archivedConversations() async throws -> [ConversationSummary]
    func archiveConversation(id: UUID) async throws -> Conversation
    func restoreConversation(id: UUID) async throws -> Conversation
    func deleteConversation(id: UUID) async throws
    func renameConversation(id: UUID, title: String) async throws -> Conversation
    func archiveSettings() async throws -> ArchiveSettings
    func saveArchiveSettings(retentionDays: Int?) async throws -> ArchiveSettings
    func digest() async throws -> ContextDigest
    func closeDigestLoop(id: UUID) async throws -> ContextDigest
    func removeDigestItem(id: UUID) async throws -> ContextDigest
    func promptCards() async throws -> [PromptCard]
    func savePromptCard(id: UUID?, title: String, text: String) async throws -> PromptCard
    func deletePromptCard(id: UUID) async throws
}

extension AdaAPIClient: ChatListAPI {
    func archivedConversations() async throws -> [ConversationSummary] {
        var request = makeRequest(path: ["conversations"])
        request.url = request.url.flatMap { url in
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "archived", value: "1")]
            return components?.url
        }
        return try await decode(request)
    }

    func archiveConversation(id: UUID) async throws -> Conversation {
        try await decode(makeRequest(path: ["conversations", id.uuidString, "archive"], method: "POST"))
    }

    func restoreConversation(id: UUID) async throws -> Conversation {
        try await decode(makeRequest(path: ["conversations", id.uuidString, "archive"], method: "DELETE"))
    }

    func deleteConversation(id: UUID) async throws {
        _ = try await perform(request: makeRequest(path: ["conversations", id.uuidString], method: "DELETE"))
    }

    func renameConversation(id: UUID, title: String) async throws -> Conversation {
        struct Body: Encodable { var title: String }
        let body = try JSONEncoder().encode(Body(title: title))
        do {
            return try await decode(makeRequest(path: ["conversations", id.uuidString], method: "PATCH", body: body))
        } catch AdaAPIError.notFound(let message) where !message.localizedCaseInsensitiveContains("conversation") {
            // An Ada server from before renaming has no such route and answers with a bare "Not Found".
            throw AdaAPIError.badRequest(String(localized: "This Ada server can't rename chats yet. Update the server, then try again."))
        }
    }

    func archiveSettings() async throws -> ArchiveSettings {
        try await decode(makeRequest(path: ["workspace", "archive"]))
    }

    func saveArchiveSettings(retentionDays: Int?) async throws -> ArchiveSettings {
        struct Body: Encodable {
            var retentionDays: Int?
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                // Sent as null for "never delete", which the server needs to see.
                try container.encode(retentionDays, forKey: .retentionDays)
            }
            enum CodingKeys: String, CodingKey { case retentionDays }
        }
        let body = try JSONEncoder().encode(Body(retentionDays: retentionDays))
        return try await decode(makeRequest(path: ["workspace", "archive"], method: "PUT", body: body))
    }

    func digest() async throws -> ContextDigest {
        try await decode(makeRequest(path: ["workspace", "digest"]))
    }

    func closeDigestLoop(id: UUID) async throws -> ContextDigest {
        try await decode(makeRequest(path: ["workspace", "digest", "loops", id.uuidString, "done"], method: "POST"))
    }

    func removeDigestItem(id: UUID) async throws -> ContextDigest {
        try await decode(makeRequest(path: ["workspace", "digest", "items", id.uuidString], method: "DELETE"))
    }

    func promptCards() async throws -> [PromptCard] {
        try await decode(makeRequest(path: ["prompt-cards"]))
    }

    func savePromptCard(id: UUID?, title: String, text: String) async throws -> PromptCard {
        struct Body: Encodable { var title: String; var text: String }
        let body = try JSONEncoder().encode(Body(title: title, text: text))
        if let id {
            return try await decode(makeRequest(path: ["prompt-cards", id.uuidString], method: "PUT", body: body))
        }
        return try await decode(makeRequest(path: ["prompt-cards"], method: "POST", body: body))
    }

    func deletePromptCard(id: UUID) async throws {
        _ = try await perform(request: makeRequest(path: ["prompt-cards", id.uuidString], method: "DELETE"))
    }

    private func decode<Output: Decodable>(_ request: URLRequest) async throws -> Output {
        let data = try await perform(request: request)
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Output.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}
