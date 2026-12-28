import Foundation

protocol AdaAPIClientProtocol {
    func me() async throws -> Me
    func conversations() async throws -> [ConversationSummary]
    func createConversation(projectName: String) async throws -> Conversation
    func conversation(id: UUID) async throws -> Conversation
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String) async throws -> Conversation
    /// Sends a message with attachments uploaded first by `uploadPhoto` / `uploadProjectFile`.
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String, attachments: MessageAttachments) async throws -> Conversation
    func stopConversation(id: UUID) async throws
    /// Uploads one photo (JPEG, PNG, WebP or GIF, at most 5 MB) and returns its id for `photoIDs`.
    func uploadPhoto(_ data: Data, conversationID: UUID) async throws -> String
    /// Uploads one file into the conversation's project and returns its `project:<path>` for `fileIDs`.
    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID) async throws -> String
}

/// Photos and project files already uploaded for a message, plus where the message came from.
struct MessageAttachments: Equatable, Sendable {
    var photoIDs: [String] = []
    var fileIDs: [String] = []
    /// "share" for a message started from the iPhone share sheet.
    var origin: String?

    static let none = MessageAttachments()
}

struct AdaAPIClient: AdaAPIClientProtocol {
    let baseURL: URL
    private let token: String
    private let language: AppLanguage
    private let httpClient: any HTTPClient

    init(baseURL: URL, token: String, language: AppLanguage = .preferred, httpClient: any HTTPClient = URLSessionHTTPClient()) {
        self.baseURL = baseURL
        self.token = token
        self.language = language
        self.httpClient = httpClient
    }

    func me() async throws -> Me {
        try await send(request: makeRequest(path: ["auth", "me"]))
    }

    func conversations() async throws -> [ConversationSummary] {
        try await send(request: makeRequest(path: ["conversations"]))
    }

    func createConversation(projectName: String = "Personal") async throws -> Conversation {
        struct Body: Encodable { var projectName: String }
        let body = try JSONEncoder().encode(Body(projectName: projectName))
        return try await send(request: makeRequest(path: ["conversations"], method: "POST", body: body))
    }

    func conversation(id: UUID) async throws -> Conversation {
        try await send(request: makeRequest(path: ["conversations", id.uuidString]))
    }

    func sendMessage(_ text: String, conversationID: UUID, timeZone: String = TimeZone.current.identifier) async throws -> Conversation {
        try await sendMessage(text, conversationID: conversationID, timeZone: timeZone, attachments: .none)
    }

    func sendMessage(_ text: String, conversationID: UUID, timeZone: String, attachments: MessageAttachments) async throws -> Conversation {
        struct Body: Encodable {
            var text: String
            var language: String
            var timeZone: String
            var photoIDs: [String]?
            var fileIDs: [String]?
            var origin: String?
            var device: String
        }
        let body = try JSONEncoder().encode(Body(
            text: text,
            language: language.rawValue,
            timeZone: timeZone,
            photoIDs: attachments.photoIDs.isEmpty ? nil : attachments.photoIDs,
            fileIDs: attachments.fileIDs.isEmpty ? nil : attachments.fileIDs,
            origin: attachments.origin,
            device: "phone"
        ))
        return try await send(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "messages"],
            method: "POST",
            body: body
        ))
    }

    func stopConversation(id: UUID) async throws {
        struct Ack: Decodable { var ok: Bool }
        let _: Ack = try await send(request: makeRequest(
            path: ["conversations", id.uuidString, "stop"],
            method: "POST"
        ))
    }

    func uploadPhoto(_ data: Data, conversationID: UUID) async throws -> String {
        struct Uploaded: Decodable { var id: String }
        let uploaded: Uploaded = try await send(request: makeRequest(
            path: ["conversations", conversationID.uuidString, "photos"],
            method: "POST",
            body: data,
            contentType: "application/octet-stream"
        ))
        return uploaded.id
    }

    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID) async throws -> String {
        struct Uploaded: Decodable { var path: String }
        var request = makeRequest(
            path: ["conversations", conversationID.uuidString, "project", "uploads"],
            method: "POST",
            body: data,
            contentType: "application/octet-stream"
        )
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? name
        request.setValue(encoded, forHTTPHeaderField: "X-AgentSam-Path")
        let uploaded: Uploaded = try await send(request: request)
        return uploaded.path
    }

    func makeRequest(path: [String], method: String = "GET", body: Data? = nil, contentType: String = "application/json") -> URLRequest {
        let url = path.reduce(baseURL.appendingPathComponent("api")) { partial, component in
            partial.appendingPathComponent(component)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(language.rawValue, forHTTPHeaderField: "Accept-Language")
        if let body {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func send<Output: Decodable>(request: URLRequest) async throws -> Output {
        let data = try await perform(request: request)
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Output.self, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }

    func perform(request: URLRequest) async throws -> Data {
        do {
            let response = try await httpClient.data(for: request)
            guard (200..<300).contains(response.statusCode) else {
                throw Self.error(for: response)
            }
            return response.data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AdaAPIError {
            throw error
        } catch let error as URLError {
            throw AdaAPIError.transport(error.localizedDescription)
        } catch {
            throw AdaAPIError.transport(String(localized: "Could not reach Ada. Check your connection and server address, then try again."))
        }
    }

    private static func error(for response: HTTPResponse) -> AdaAPIError {
        struct ErrorPayload: Decodable { var reason: String? }
        let reason = try? JSONDecoder().decode(ErrorPayload.self, from: response.data).reason
        let fallback = String(localized: "Ada rejected the request (HTTP \(response.statusCode)).")
        let message = reason ?? fallback

        switch response.statusCode {
        case 400: return .badRequest(message)
        case 401: return .invalidCredentials
        case 403: return .permissionDenied(message)
        case 404: return .notFound(message)
        case 409: return .conflict(message)
        default: return .server(status: response.statusCode, message: message)
        }
    }
}
