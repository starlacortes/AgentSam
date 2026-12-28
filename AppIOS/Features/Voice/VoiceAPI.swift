import Foundation

/// Which voice services the server has. Without `stt` the iPhone's own speech recognition listens;
/// without `tts` the iPhone's own voice reads Ada's replies.
struct VoiceSetupInfo: Decodable, Equatable, Sendable {
    struct Engine: Decodable, Equatable, Sendable {
        var providerID: String
        var providerName: String?
        var model: String?
    }

    var stt: Engine?
    var tts: Engine?

    static let none = VoiceSetupInfo(stt: nil, tts: nil)
}

/// The voice-only parts of a reply that the chat model doesn't keep: what to say first while Ada works,
/// and, for older replies, a separate spoken version.
struct VoiceReplyExtras: Decodable, Equatable, Sendable {
    var id: UUID
    var speech: String?
    var acknowledgement: String?
}

/// What voice mode needs from Ada's server, beyond what the chat uses.
protocol AdaVoiceAPI: Sendable {
    func voiceSetup() async throws -> VoiceSetupInfo
    /// Sends a message the person said out loud (`spoken: true`), so Ada writes a reply meant to be heard.
    func sendSpokenMessage(_ text: String, conversationID: UUID) async throws -> Conversation
    /// The conversation, plus each message's spoken extras.
    func voiceConversation(id: UUID) async throws -> (Conversation, [UUID: VoiceReplyExtras])
    /// Turns a recording into text with the server's speech service.
    func transcribe(_ audio: Data, mimeType: String, conversationID: UUID) async throws -> String
    /// Ada's voice for one sentence, as audio bytes (MP3 or WAV).
    func speech(for text: String, conversationID: UUID, language: AppLanguage) async throws -> Data
}

extension AdaAPIClient: AdaVoiceAPI {
    func voiceSetup() async throws -> VoiceSetupInfo {
        struct Info: Decodable { var setup: VoiceSetupInfo }
        let data = try await perform(request: makeRequest(path: ["voice"]))
        return (try? JSONDecoder().decode(Info.self, from: data))?.setup ?? .none
    }

    func sendSpokenMessage(_ text: String, conversationID: UUID) async throws -> Conversation {
        struct Body: Encodable {
            var text: String
            var language: String
            var timeZone: String
            var spoken = true
            var device = "phone"
        }
        let body = try JSONEncoder().encode(Body(
            text: text,
            language: AppLanguage.preferred.rawValue,
            timeZone: TimeZone.current.identifier
        ))
        let data = try await perform(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "messages"],
            method: "POST",
            body: body
        ))
        return try Self.decodeConversation(data)
    }

    func voiceConversation(id: UUID) async throws -> (Conversation, [UUID: VoiceReplyExtras]) {
        struct Extras: Decodable { var messages: [VoiceReplyExtras] }
        let data = try await perform(request: makeRequest(path: ["conversations", id.uuidString]))
        let conversation = try Self.decodeConversation(data)
        let extras = (try? JSONDecoder().decode(Extras.self, from: data))?.messages ?? []
        return (conversation, Dictionary(extras.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }))
    }

    func transcribe(_ audio: Data, mimeType: String, conversationID: UUID) async throws -> String {
        struct Transcript: Decodable { var text: String }
        let data = try await perform(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "transcribe"],
            method: "POST",
            body: audio,
            contentType: mimeType
        ))
        guard let transcript = try? JSONDecoder().decode(Transcript.self, from: data) else { throw AdaAPIError.decodingFailed }
        return transcript.text
    }

    func speech(for text: String, conversationID: UUID, language: AppLanguage) async throws -> Data {
        struct Body: Encodable { var text: String }
        var request = makeRequest(
            path: ["conversations", conversationID.uuidString, "speech"],
            method: "POST",
            body: try JSONEncoder().encode(Body(text: text))
        )
        if let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "lang", value: language.rawValue)]
            request.url = components.url
        }
        request.setValue("audio/mpeg, audio/wav, */*", forHTTPHeaderField: "Accept")
        return try await perform(request: request)
    }

    private static func decodeConversation(_ data: Data) throws -> Conversation {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Conversation.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}
