import Foundation

struct ConversationSummary: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var projectName: String
    var updatedAt: Date
    var running: Bool
    var archivedAt: Date?
}

struct Conversation: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var ownerID: String
    var title: String
    var projectName: String
    var createdAt: Date
    var updatedAt: Date
    var messages: [ConversationMessage]
    var archivedAt: Date?

    var running: Bool { messages.contains(where: { $0.status == .running }) }
}

struct ConversationMessage: Codable, Identifiable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    enum Status: String, Codable, Sendable {
        case running
        case complete
        case failed
    }

    var id: UUID
    var role: Role
    var text: String
    var createdAt: Date
    var status: Status
    var missionIDs: [UUID]
    var teamIDs: [UUID]
    var activity: [AgentActivity]
    var steps: [MessageStep]?
    var quickReplies: [String]?
    var completedAt: Date?
    /// True once this reply has used Ada's browser; the browser sheet opens for it.
    var usedBrowser = false
    /// Photos you attached, and files (`project:<path>` you attached, or names Ada wrote). See SentAttachmentsView.
    var photos: [MessagePhoto] = []
    var fileIDs: [String] = []

    private enum CodingKeys: String, CodingKey {
        case id, role, text, createdAt, status, missionIDs, teamIDs, activity, steps, quickReplies, completedAt, usedBrowser
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        status = try container.decode(Status.self, forKey: .status)
        missionIDs = try container.decodeIfPresent([UUID].self, forKey: .missionIDs) ?? []
        teamIDs = try container.decodeIfPresent([UUID].self, forKey: .teamIDs) ?? []
        activity = try container.decodeIfPresent([AgentActivity].self, forKey: .activity) ?? []
        steps = try container.decodeIfPresent([MessageStep].self, forKey: .steps)
        quickReplies = try container.decodeIfPresent([String].self, forKey: .quickReplies)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        usedBrowser = try container.decodeIfPresent(Bool.self, forKey: .usedBrowser) ?? false
        decodeAttachments(from: decoder)
    }
}

struct MessageStep: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var label: String
    var state: String
    var startedAt: Date
    var finishedAt: Date?
}

struct AgentActivity: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var agentID: UUID
    var agentName: String
    var summary: String
    var state: String
    var updatedAt: Date
    var teamID: UUID?
    var teamName: String?
}
