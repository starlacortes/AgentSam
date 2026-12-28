import Foundation

/// Sends the answers tapped on a choice card, the way the web app does: a new message whose `text`
/// is the answers as words and whose `choice` carries the option numbers, so the server marks the
/// card answered and draws the person's message as a compact answers card.
protocol AdaChoiceAPI {
    func sendChoice(_ reply: ChoiceReply, text: String, conversationID: UUID, spoken: Bool) async throws -> Conversation
}

extension AdaAPIClient: AdaChoiceAPI {
    func sendChoice(_ reply: ChoiceReply, text: String, conversationID: UUID, spoken: Bool = false) async throws -> Conversation {
        let body = try JSONEncoder().encode(ChoiceMessageBody(
            text: text,
            language: AppLanguage.preferred.rawValue,
            timeZone: TimeZone.current.identifier,
            spoken: spoken ? true : nil,
            choice: reply
        ))
        let data = try await perform(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "messages"],
            method: "POST",
            body: body
        ))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Conversation.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}

struct ChoiceMessageBody: Encodable, Equatable {
    var text: String
    var language: String
    var timeZone: String
    var spoken: Bool?
    var device = "phone"
    var choice: ChoiceReply
}
