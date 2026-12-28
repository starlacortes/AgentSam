import Foundation

/// Reading back what was attached or written: photos on messages, the chat's own files and the project's files.
protocol AttachmentFilesAPI {
    func photoData(id: String, conversationID: UUID) async throws -> Data
    /// Files Ada wrote in this chat (text only).
    func chatFileNames(conversationID: UUID) async throws -> [String]
    func chatFileText(name: String, conversationID: UUID) async throws -> String
    /// Files in the chat's project, as paths such as "Reports/Q3.pdf".
    func projectFileNames(conversationID: UUID) async throws -> [String]
    func projectFileData(path: String, conversationID: UUID) async throws -> Data
}

/// Uploads that report how far they have got, for the composer's progress ring. `progress` runs off the main actor.
protocol AttachmentProgressUploading {
    func uploadPhoto(_ data: Data, conversationID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> String
    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> String
}

extension AdaAPIClient: AttachmentFilesAPI {
    func photoData(id: String, conversationID: UUID) async throws -> Data {
        try await perform(request: makeRequest(path: ["conversations", conversationID.uuidString, "photos", id]))
    }

    func chatFileNames(conversationID: UUID) async throws -> [String] {
        try decode([String].self, from: await perform(request: makeRequest(path: ["conversations", conversationID.uuidString, "files"])))
    }

    func chatFileText(name: String, conversationID: UUID) async throws -> String {
        let data = try await perform(request: request(["conversations", conversationID.uuidString, "files"], name: name))
        return String(decoding: data, as: UTF8.self)
    }

    func projectFileNames(conversationID: UUID) async throws -> [String] {
        try decode([String].self, from: await perform(request: makeRequest(path: ["conversations", conversationID.uuidString, "project", "files"])))
    }

    func projectFileData(path: String, conversationID: UUID) async throws -> Data {
        try await perform(request: request(["conversations", conversationID.uuidString, "project", "download"], name: path))
    }

    /// A request whose last path part is a file name that may hold slashes, sent as one encoded part like the web app does.
    func request(_ path: [String], name: String) -> URLRequest {
        var request = makeRequest(path: path)
        if let base = request.url?.absoluteString, let url = URL(string: base + "/" + Self.encodedSegment(name)) {
            request.url = url
        }
        return request
    }

    static func encodedSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    private func decode<Output: Decodable>(_ type: Output.Type, from data: Data) throws -> Output {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw AdaAPIError.decodingFailed }
    }
}

extension AdaAPIClient: AttachmentProgressUploading {
    func uploadPhoto(_ data: Data, conversationID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        // Tests and other fakes use the plain path, which reports nothing until it is done.
        guard httpClient is URLSessionHTTPClient else {
            let id = try await uploadPhoto(data, conversationID: conversationID)
            progress(1)
            return id
        }
        struct Uploaded: Decodable { var id: String }
        let request = makeRequest(path: ["conversations", conversationID.uuidString, "photos"], method: "POST", body: data, contentType: "application/octet-stream")
        let body = try await transfer(request, data: data, progress: progress)
        guard let uploaded = try? JSONDecoder().decode(Uploaded.self, from: body) else { throw AdaAPIError.decodingFailed }
        return uploaded.id
    }

    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard httpClient is URLSessionHTTPClient else {
            let path = try await uploadProjectFile(data, name: name, conversationID: conversationID)
            progress(1)
            return path
        }
        struct Uploaded: Decodable { var path: String }
        var request = makeRequest(path: ["conversations", conversationID.uuidString, "project", "uploads"], method: "POST", body: data, contentType: "application/octet-stream")
        request.setValue(Self.encodedSegment(name), forHTTPHeaderField: "X-AgentSam-Path")
        let body = try await transfer(request, data: data, progress: progress)
        guard let uploaded = try? JSONDecoder().decode(Uploaded.self, from: body) else { throw AdaAPIError.decodingFailed }
        return uploaded.path
    }

    private func transfer(_ request: URLRequest, data: Data, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        var request = request
        request.httpBody = nil
        do {
            let (body, response) = try await AttachmentUploadSession.shared.upload(for: request, from: data, delegate: UploadProgressDelegate(progress))
            guard let http = response as? HTTPURLResponse else { throw AdaAPIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw Self.error(for: HTTPResponse(data: body, statusCode: http.statusCode))
            }
            progress(1)
            return body
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AdaAPIError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw AdaAPIError.transport(error.localizedDescription)
        } catch {
            throw AdaAPIError.transport(String(localized: "Could not reach Ada. Check your connection and server address, then try again."))
        }
    }
}

/// Uploads get their own session: up to 5 MB on a phone connection needs longer than a chat request.
private enum AttachmentUploadSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }()
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        // Hold back the last bit until the server answers, so a full ring means it really arrived.
        report(min(0.95, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
