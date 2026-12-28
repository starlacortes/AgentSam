import Foundation

/// The server's automation endpoints, used exactly as the web Automations page uses them.
protocol AdaAutomationsAPI {
    func automations() async throws -> [AutomationEntry]
    /// One automation with each run's whole answer.
    func automation(id: UUID) async throws -> AutomationEntry
    func createAutomation(_ body: AutomationDraft.Body) async throws -> AutomationEntry
    func updateAutomation(id: UUID, _ body: AutomationDraft.Body) async throws -> AutomationEntry
    /// Turns it off, or on again (which also clears a pause after failed runs).
    func switchAutomation(id: UUID, on: Bool) async throws -> AutomationEntry
    func runAutomation(id: UUID) async throws -> AutomationEntry
    func deleteAutomation(id: UUID) async throws
    /// True when Gmail is connected, so a "New email" automation can be made.
    func gmailConnected() async throws -> Bool
    /// The person's chats, for "run in one of my chats".
    func automationChats() async throws -> [ConversationSummary]
}

extension AdaAPIClient: AdaAutomationsAPI {
    func automations() async throws -> [AutomationEntry] {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["automations"])))
    }

    func automation(id: UUID) async throws -> AutomationEntry {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["automations", id.uuidString])))
    }

    func createAutomation(_ body: AutomationDraft.Body) async throws -> AutomationEntry {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["automations"], method: "POST", body: try JSONEncoder().encode(body))))
    }

    func updateAutomation(id: UUID, _ body: AutomationDraft.Body) async throws -> AutomationEntry {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["automations", id.uuidString], method: "PATCH", body: try JSONEncoder().encode(body))))
    }

    func switchAutomation(id: UUID, on: Bool) async throws -> AutomationEntry {
        struct Body: Encodable { var on: Bool }
        return try Self.decodeAutomations(try await perform(request: makeRequest(
            path: ["automations", id.uuidString, "switch"], method: "POST", body: try JSONEncoder().encode(Body(on: on))
        )))
    }

    func runAutomation(id: UUID) async throws -> AutomationEntry {
        try Self.decodeAutomations(try await perform(request: makeRequest(path: ["automations", id.uuidString, "run"], method: "POST")))
    }

    func deleteAutomation(id: UUID) async throws {
        _ = try await perform(request: makeRequest(path: ["automations", id.uuidString], method: "DELETE"))
    }

    func gmailConnected() async throws -> Bool {
        struct Status: Decodable { var id: String; var configured: Bool }
        let data = try await perform(request: makeRequest(path: ["connectors"]))
        let list = (try? JSONDecoder().decode([Status].self, from: data)) ?? []
        return list.first { $0.id == "gmail" }?.configured == true
    }

    func automationChats() async throws -> [ConversationSummary] {
        try await conversations()
    }

    /// Reads dates with or without fractional seconds.
    static func decodeAutomations<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = precise.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}
