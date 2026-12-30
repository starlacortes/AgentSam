import Foundation

/// A fact Ada keeps word for word.
struct PinnedMemory: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var text: String
    var createdAt: Date
    /// "ada" when she saved it in a chat, "person" when it was added here or on the web.
    var origin: String
}

/// `GET /api/workspace/memory`: what Ada remembers across this person's chats.
struct WorkspaceMemory: Codable, Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        var conversationID: String
    }

    var enabled: Bool
    var markdown: String
    var sources: [Source]
    var updatedAt: Date?
    var compactionCount: Int
    var pendingEntries: Int
    var pinned: [PinnedMemory]

    init(enabled: Bool, markdown: String, sources: [Source] = [], updatedAt: Date? = nil, compactionCount: Int = 0, pendingEntries: Int = 0, pinned: [PinnedMemory] = []) {
        self.enabled = enabled
        self.markdown = markdown
        self.sources = sources
        self.updatedAt = updatedAt
        self.compactionCount = compactionCount
        self.pendingEntries = pendingEntries
        self.pinned = pinned
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        markdown = try container.decodeIfPresent(String.self, forKey: .markdown) ?? ""
        sources = try container.decodeIfPresent([Source].self, forKey: .sources) ?? []
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        compactionCount = try container.decodeIfPresent(Int.self, forKey: .compactionCount) ?? 0
        pendingEntries = try container.decodeIfPresent(Int.self, forKey: .pendingEntries) ?? 0
        pinned = try container.decodeIfPresent([PinnedMemory].self, forKey: .pinned) ?? []
    }
}

/// One line per substantive answer, so Ada can point back to it instead of explaining again.
struct CoverageEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var topic: String
    var facts: String
    var conversationTitle: String
    var createdAt: Date
}

/// What "Forget anything about…" removed.
struct ForgetResult: Codable, Equatable, Sendable {
    var pinnedRemoved: Int
    var summaryLinesRemoved: Int
    var pendingRemoved: Int
    var indexRemoved: Int?

    var total: Int { pinnedRemoved + summaryLinesRemoved + pendingRemoved + (indexRemoved ?? 0) }
}

/// The web's Settings › Memory endpoints. Everything here is the person's own.
protocol AdaMemoryAPI {
    func memory() async throws -> WorkspaceMemory
    func setMemoryEnabled(_ on: Bool) async throws -> WorkspaceMemory
    func remember(_ text: String) async throws -> WorkspaceMemory
    func editMemory(id: UUID, text: String) async throws -> WorkspaceMemory
    func removeMemory(id: UUID) async throws -> WorkspaceMemory
    func forget(about: String) async throws -> (ForgetResult, WorkspaceMemory)
    func coverage() async throws -> [CoverageEntry]
    func removeCoverage(id: UUID) async throws -> [CoverageEntry]
}

extension AdaAPIClient: AdaMemoryAPI {
    private struct TextBody: Encodable { var text: String }

    func memory() async throws -> WorkspaceMemory {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["workspace", "memory"])))
    }

    func setMemoryEnabled(_ on: Bool) async throws -> WorkspaceMemory {
        struct Body: Encodable { var enabled: Bool }
        return try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["workspace", "memory"], method: "PATCH", body: try JSONEncoder().encode(Body(enabled: on))
        )))
    }

    func remember(_ text: String) async throws -> WorkspaceMemory {
        try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["workspace", "memory", "pinned"], method: "POST", body: try JSONEncoder().encode(TextBody(text: text))
        )))
    }

    func editMemory(id: UUID, text: String) async throws -> WorkspaceMemory {
        try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["workspace", "memory", "pinned", id.uuidString], method: "PUT", body: try JSONEncoder().encode(TextBody(text: text))
        )))
    }

    func removeMemory(id: UUID) async throws -> WorkspaceMemory {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["workspace", "memory", "pinned", id.uuidString], method: "DELETE")))
    }

    func forget(about: String) async throws -> (ForgetResult, WorkspaceMemory) {
        struct Body: Encodable { var about: String }
        struct View: Decodable { var result: ForgetResult; var memory: WorkspaceMemory }
        let view: View = try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["workspace", "memory", "forget"], method: "POST", body: try JSONEncoder().encode(Body(about: about))
        )))
        return (view.result, view.memory)
    }

    func coverage() async throws -> [CoverageEntry] {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["workspace", "coverage"])))
    }

    func removeCoverage(id: UUID) async throws -> [CoverageEntry] {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["workspace", "coverage", id.uuidString], method: "DELETE")))
    }
}
