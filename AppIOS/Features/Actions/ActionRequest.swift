import Foundation

/// Something Ada wants to do that needs a yes first, like sending an email or deleting a file.
/// Approving runs it once; the server keeps the one-use rule, expiry and audit record.
struct ActionRequest: Decodable, Identifiable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable { case pending, approved, executing, completed, denied, expired, failed }

    var id: UUID
    var conversationID: UUID
    var kind: String
    var title: String
    var detail: String
    var toolName: String
    var status: Status
    var createdAt: Date
    var expiresAt: Date
    var result: String?
    /// True when a standing permission ran it without asking.
    var automatic: Bool?

    var isWaiting: Bool { status == .pending && expiresAt > Date() && automatic != true }
}

protocol AdaActionsAPI {
    func actions(conversationID: UUID) async throws -> [ActionRequest]
    /// Approves (runs once) or denies one request, and returns the conversation's requests after it.
    func decide(actionID: UUID, approve: Bool, conversationID: UUID) async throws -> [ActionRequest]
}

extension AdaAPIClient: AdaActionsAPI {
    func actions(conversationID: UUID) async throws -> [ActionRequest] {
        try Self.decodeActions(try await perform(request: makeRequest(path: ["conversations", conversationID.uuidString, "actions"])))
    }

    func decide(actionID: UUID, approve: Bool, conversationID: UUID) async throws -> [ActionRequest] {
        struct Body: Encodable { var approve: Bool }
        let data = try await perform(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "actions", actionID.uuidString],
            method: "POST",
            body: try JSONEncoder().encode(Body(approve: approve))
        ))
        return try Self.decodeActions(data)
    }

    private static func decodeActions(_ data: Data) throws -> [ActionRequest] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = precise.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        do {
            return try decoder.decode([ActionRequest].self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}

/// Hears a spoken answer to "Should I go ahead?". Only a short, clear yes or no counts:
/// anything longer or mixed is left for the buttons, so a misheard sentence never approves.
enum SpokenDecision {
    static func parse(_ transcript: String) -> Bool? {
        let words = transcript.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        guard !words.isEmpty, words.count <= 5 else { return nil }
        let text = " " + words.joined(separator: " ") + " "
        let yes = yesPhrases.contains { text.contains(" \($0) ") }
        let no = noPhrases.contains { text.contains(" \($0) ") }
        if yes == no { return nil }
        return yes
    }

    private static let yesPhrases = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go ahead", "approve", "approved", "do it", "send it",
                                     "si", "claro", "dale", "adelante", "hazlo", "apruebalo", "de acuerdo", "vale", "envialo"]
    private static let noPhrases = ["no", "nope", "don t", "dont", "do not", "stop", "cancel", "deny", "wait", "not now",
                                    "cancela", "cancelalo", "espera", "todavia no", "ahora no", "no lo hagas"]
}
