import Foundation

/// A skill as `GET /api/skills` lists it: a routine Ada learned for a kind of request.
struct ListedSkill: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var whenToUse: String
    var procedure: [String]
    /// "builtIn", "migratedTeam" or "ada".
    var origin: String
    var enabled: Bool
    var updatedAt: Date
    /// Everyone's Ada uses it.
    var general: Bool
    /// One of your own skills that also has a copy shared with everyone.
    var sharedCopy: Bool

    /// The general copy and your own can share an id, so the list tells them apart.
    var listID: String { "\(id)-\(general ? "general" : "own")" }
    var isBuiltIn: Bool { origin == "builtIn" }
}

/// A specialist role Ada saved (researchAda, judgeAda…), from `GET /api/helpers`.
struct SavedHelper: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var function: String
    var name: String
    var role: String
    var groups: [String]
    var version: Int
    var reason: String
    var updatedAt: Date
}

/// Skills and specialists. People don't edit them here: Ada saves skills when asked in a chat, and proposes
/// role changes on an approval card. Admins may share one of their own skills with everyone.
protocol AdaSkillsAPI {
    func skills() async throws -> [ListedSkill]
    /// Shares the skill with everyone (true) or stops sharing it; returns the new list.
    func shareSkill(id: String, general: Bool) async throws -> [ListedSkill]
    func helpers() async throws -> [SavedHelper]
}

extension AdaAPIClient: AdaSkillsAPI {
    func skills() async throws -> [ListedSkill] {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["skills"])))
    }

    func shareSkill(id: String, general: Bool) async throws -> [ListedSkill] {
        struct Body: Encodable { var general: Bool }
        return try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["skills", id, "share"], method: "POST", body: try JSONEncoder().encode(Body(general: general))
        )))
    }

    func helpers() async throws -> [SavedHelper] {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["helpers"])))
    }
}
