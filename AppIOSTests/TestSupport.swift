import Foundation
@testable import AgentSamiOS

final class FixtureBundleToken {}

func fixtureData(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    guard let url = Bundle(for: FixtureBundleToken.self).url(forResource: name, withExtension: "json") else {
        throw NSError(domain: "AgentSamiOSTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name).json"])
    }
    return try Data(contentsOf: url)
}

func decodeFixture<T: Decodable>(_ type: T.Type, name: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(type, from: fixtureData(name))
}

final class InMemoryTokenStore: TokenStore {
    var token: String?
    private(set) var saveCount = 0

    init(token: String? = nil) { self.token = token }
    func readToken() throws -> String? { token }
    func saveToken(_ token: String) throws {
        self.token = token
        saveCount += 1
    }
    func removeToken() throws { token = nil }
}

final class InMemoryServerURLStore: ServerURLStore {
    var value: String?
    init(value: String? = nil) { self.value = value }
    func readServerURL() -> String? { value }
    func saveServerURL(_ value: String) { self.value = value }
}

final class FakeAdaAPIClient: AdaAPIClientProtocol {
    var result: Result<Me, Error>
    var conversationsHandler: () async throws -> [ConversationSummary] = { [] }
    var createHandler: (String) async throws -> Conversation = { _ in throw AdaAPIError.invalidResponse }
    var conversationHandler: (UUID) async throws -> Conversation = { _ in throw AdaAPIError.invalidResponse }
    var sendHandler: (String, UUID, String) async throws -> Conversation = { _, _, _ in throw AdaAPIError.invalidResponse }
    var stopHandler: (UUID) async throws -> Void = { _ in }
    var sendWithAttachmentsHandler: ((String, UUID, MessageAttachments) async throws -> Conversation)?
    var uploadPhotoHandler: (Data, UUID) async throws -> String = { _, _ in throw AdaAPIError.invalidResponse }
    var uploadFileHandler: (Data, String, UUID) async throws -> String = { _, _, _ in throw AdaAPIError.invalidResponse }

    init(result: Result<Me, Error>) { self.result = result }
    func me() async throws -> Me { try result.get() }
    func conversations() async throws -> [ConversationSummary] { try await conversationsHandler() }
    func createConversation(projectName: String) async throws -> Conversation { try await createHandler(projectName) }
    func conversation(id: UUID) async throws -> Conversation { try await conversationHandler(id) }
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String) async throws -> Conversation {
        try await sendHandler(text, conversationID, timeZone)
    }
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String, attachments: MessageAttachments) async throws -> Conversation {
        if let sendWithAttachmentsHandler { return try await sendWithAttachmentsHandler(text, conversationID, attachments) }
        return try await sendHandler(text, conversationID, timeZone)
    }
    func stopConversation(id: UUID) async throws { try await stopHandler(id) }
    func uploadPhoto(_ data: Data, conversationID: UUID) async throws -> String { try await uploadPhotoHandler(data, conversationID) }
    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID) async throws -> String {
        try await uploadFileHandler(data, name, conversationID)
    }
}

final class FakeHTTPClient: HTTPClient {
    var results: [Result<HTTPResponse, Error>] = []
    private(set) var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        guard !results.isEmpty else { throw AdaAPIError.transport("No fake response configured.") }
        return try results.removeFirst().get()
    }
}

func makeMe(name: String = "Example Person", role: UserRole = .member) -> Me {
    Me(user: nil, via: "apiToken", name: name, role: role)
}


func makeMessage(
    id: UUID = UUID(),
    role: ConversationMessage.Role = .assistant,
    status: ConversationMessage.Status = .complete,
    text: String = "Hello",
    steps: [MessageStep]? = nil,
    quickReplies: [String]? = nil
) -> ConversationMessage {
    let json: [String: Any] = [
        "id": id.uuidString,
        "role": role.rawValue,
        "text": text,
        "createdAt": "2026-01-01T12:00:00Z",
        "status": status.rawValue
    ]
    let data = try! JSONSerialization.data(withJSONObject: json)
    var message = try! JSONDecoder.iso8601.decode(ConversationMessage.self, from: data)
    message.steps = steps
    message.quickReplies = quickReplies
    return message
}

func makeConversation(
    id: UUID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!,
    title: String = "Research",
    projectName: String = "Personal",
    messages: [ConversationMessage] = []
) -> Conversation {
    Conversation(
        id: id,
        ownerID: "test-owner",
        title: title,
        projectName: projectName,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: messages,
        archivedAt: nil
    )
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
