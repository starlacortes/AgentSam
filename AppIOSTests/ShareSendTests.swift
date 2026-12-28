import XCTest
@testable import AgentSamiOS

@MainActor
final class ShareSendTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ada-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func attachment(_ name: String, type: String, bytes: String) throws -> PendingAttachment {
        let url = folder.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return PendingAttachment(id: name, name: name, type: type, fileURL: url)
    }

    func testShareUploadsPhotosAndFilesThenSendsOnceAsShare() async throws {
        let conversation = makeConversation()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in conversation }
        var photoUploads: [Data] = []
        var fileUploads: [String] = []
        var sent: (String, MessageAttachments)?
        api.uploadPhotoHandler = { data, _ in photoUploads.append(data); return "photo-1" }
        api.uploadFileHandler = { _, name, _ in fileUploads.append(name); return "project:\(name)" }
        api.sendWithAttachmentsHandler = { text, _, attachments in sent = (text, attachments); return conversation }
        var finished: [String] = []
        let share = IncomingShare(id: "share-1", text: "Look at this", attachments: [
            try attachment("Photo.jpg", type: "image/jpeg", bytes: "jpeg"),
            try attachment("Notes.pdf", type: "application/pdf", bytes: "pdf"),
        ])
        let model = ConversationModel(conversationID: conversation.id, client: api, share: share, shareSent: { finished.append($0) }, sleep: { _ in throw CancellationError() })
        await model.start()

        XCTAssertEqual(model.draft, "Look at this")
        XCTAssertTrue(model.canSend)
        await model.send()

        XCTAssertEqual(photoUploads, [Data("jpeg".utf8)])
        XCTAssertEqual(fileUploads, ["Notes.pdf"])
        XCTAssertEqual(sent?.0, "Look at this")
        XCTAssertEqual(sent?.1, MessageAttachments(photoIDs: ["photo-1"], fileIDs: ["project:Notes.pdf"], origin: "share"))
        XCTAssertEqual(finished, ["share-1"])
        XCTAssertTrue(model.attachments.isEmpty)
        XCTAssertNil(model.shareID)
        XCTAssertEqual(model.draft, "")
    }

    func testFailedSendKeepsShareAndDoesNotUploadTwice() async throws {
        let conversation = makeConversation()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in conversation }
        var uploads = 0
        var attempts = 0
        api.uploadFileHandler = { _, name, _ in uploads += 1; return "project:\(name)" }
        api.sendWithAttachmentsHandler = { _, _, _ in
            attempts += 1
            if attempts == 1 { throw AdaAPIError.server(status: 500, message: "Try again.") }
            return conversation
        }
        var finished: [String] = []
        let share = IncomingShare(id: "share-2", text: "", attachments: [try attachment("Report.txt", type: "text/plain", bytes: "hi")])
        let model = ConversationModel(conversationID: conversation.id, client: api, share: share, shareSent: { finished.append($0) }, sleep: { _ in throw CancellationError() })
        await model.start()

        XCTAssertTrue(model.canSend, "Attachments alone can be sent")
        await model.send()
        XCTAssertEqual(model.errorMessage, "Try again.")
        XCTAssertEqual(model.attachments.count, 1)
        XCTAssertTrue(finished.isEmpty)

        await model.send()
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(finished, ["share-2"])
    }

    func testRemovedAttachmentIsNotSent() async throws {
        let conversation = makeConversation()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in conversation }
        var sent: MessageAttachments?
        api.uploadFileHandler = { _, name, _ in "project:\(name)" }
        api.sendWithAttachmentsHandler = { _, _, attachments in sent = attachments; return conversation }
        let share = IncomingShare(id: "share-3", text: "Two files", attachments: [
            try attachment("A.txt", type: "text/plain", bytes: "a"),
            try attachment("B.txt", type: "text/plain", bytes: "b"),
        ])
        let model = ConversationModel(conversationID: conversation.id, client: api, share: share, sleep: { _ in throw CancellationError() })
        await model.start()

        model.removeAttachment(id: "A.txt")
        await model.send()

        XCTAssertEqual(sent?.fileIDs, ["project:B.txt"])
    }

    func testIncomingShareSkipsMissingFilesAndEmptyShares() throws {
        let inbox = AdaShareInbox(folder: folder)
        let shareFolder = try inbox.begin(id: UUID().uuidString)
        let id = shareFolder.lastPathComponent
        let kept = try inbox.add(data: Data("x".utf8), name: "Kept.txt", type: "text/plain", to: shareFolder, index: 0)
        let missing = AdaShareInbox.Share.File(name: "Gone.txt", type: "text/plain", stored: "1-Gone.txt")
        let share = AdaShareInbox.Share(id: id, created: Date(), text: "  ", files: [kept, missing])

        let incoming = try XCTUnwrap(IncomingShare(share, inbox: inbox))
        XCTAssertEqual(incoming.attachments.map(\.name), ["Kept.txt"])
        XCTAssertEqual(incoming.text, "")

        let empty = AdaShareInbox.Share(id: id, created: Date(), text: "", files: [missing])
        XCTAssertNil(IncomingShare(empty, inbox: inbox))
    }
}

final class UploadRequestTests: XCTestCase {
    func testProjectUploadSendsRawBytesAndEncodedPath() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Data(#"{"path":"project:Q3 report.pdf","bytes":3}"#.utf8), statusCode: 201))]
        let client = AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "unit-test-secret", httpClient: http)
        let id = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!

        let path = try await client.uploadProjectFile(Data("pdf".utf8), name: "Q3 report.pdf", conversationID: id)

        XCTAssertEqual(path, "project:Q3 report.pdf")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.path, "/api/conversations/\(id.uuidString)/project/uploads")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-AgentSam-Path"), "Q3%20report.pdf")
        XCTAssertEqual(request.httpBody, Data("pdf".utf8))
    }

    func testShareMessageBodyCarriesAttachmentsAndOrigin() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 200))]
        let client = AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "unit-test-secret", httpClient: http)
        let id = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!

        _ = try await client.sendMessage("Hi", conversationID: id, timeZone: "UTC", attachments: MessageAttachments(photoIDs: ["p1"], fileIDs: ["project:a.pdf"], origin: "share"))

        let body = try XCTUnwrap(http.requests.first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["photoIDs"] as? [String], ["p1"])
        XCTAssertEqual(json["fileIDs"] as? [String], ["project:a.pdf"])
        XCTAssertEqual(json["origin"] as? String, "share")
        XCTAssertEqual(json["text"] as? String, "Hi")
    }
}
