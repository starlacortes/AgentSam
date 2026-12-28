import XCTest
import UIKit
import ImageIO
@testable import AgentSamiOS

@MainActor
final class AttachmentTrayTests: XCTestCase {
    private var folder: URL!
    private let conversationID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ada-attach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, type: String, bytes: Int = 4) throws -> PendingAttachment {
        let url = folder.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return PendingAttachment(id: UUID().uuidString, name: name, type: type, fileURL: url)
    }

    private func photo(_ name: String = "Photo.jpg") throws -> PendingAttachment { try file(name, type: "image/jpeg") }

    /// Waits for uploads started by `add` to settle.
    private func settle(_ tray: AttachmentTray) async {
        func busy() -> Bool {
            tray.items.contains { item in
                switch item.phase {
                case .waiting, .uploading: return true
                case .ready, .failed: return false
                }
            }
        }
        for _ in 0..<400 where busy() {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testAddedPhotoUploadsRightAwayAndIsSentWithoutUploadingAgain() async throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var uploads = 0
        api.uploadPhotoHandler = { _, id in
            XCTAssertEqual(id, self.conversationID)
            uploads += 1
            return "photo-\(uploads)"
        }
        let tray = AttachmentTray(conversationID: conversationID, client: api)

        XCTAssertTrue(tray.add(try photo()))
        XCTAssertEqual(tray.addedCount, 1)
        await settle(tray)

        XCTAssertEqual(tray.items.first?.phase, .ready)
        XCTAssertEqual(tray.items.first?.uploadedID, "photo-1")
        let sent = try await tray.uploadForSend()
        XCTAssertEqual(sent.photoIDs, ["photo-1"])
        XCTAssertEqual(sent.fileIDs, [])
        XCTAssertEqual(uploads, 1)
    }

    func testLimitsMatchTheServer() throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        let tray = AttachmentTray(conversationID: conversationID, client: api)
        for index in 1...4 { XCTAssertTrue(tray.add(try photo("P\(index).jpg"), uploadNow: false)) }
        XCTAssertFalse(tray.add(try photo("P5.jpg"), uploadNow: false))
        XCTAssertEqual(tray.refusal, .tooManyPhotos)
        XCTAssertEqual(tray.remainingPhotos, 0)

        for index in 1...5 { XCTAssertTrue(tray.add(try file("F\(index).pdf", type: "application/pdf"), uploadNow: false)) }
        XCTAssertFalse(tray.add(try file("F6.pdf", type: "application/pdf"), uploadNow: false))
        XCTAssertEqual(tray.refusal, .tooManyFiles)
        XCTAssertEqual(tray.items.count, 9)
    }

    func testRefusesLargeSecretAndEmptyFiles() throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        let tray = AttachmentTray(conversationID: conversationID, client: api)

        XCTAssertFalse(tray.add(try file("Video.mov", type: "video/quicktime", bytes: AttachmentRules.maxBytes + 1), uploadNow: false))
        XCTAssertEqual(tray.refusal, .tooLarge("Video.mov"))
        XCTAssertFalse(tray.add(try file(".env", type: "text/plain"), uploadNow: false))
        XCTAssertEqual(tray.refusal, .secret(".env"))
        XCTAssertFalse(tray.add(try file("server.pem", type: ""), uploadNow: false))
        XCTAssertFalse(tray.add(try file("Empty.txt", type: "text/plain", bytes: 0), uploadNow: false))
        XCTAssertEqual(tray.refusal, .unreadable("Empty.txt"))
        XCTAssertTrue(tray.items.isEmpty)

        XCTAssertTrue(tray.add(try file("Exactly5MB.bin", type: "", bytes: AttachmentRules.maxBytes), uploadNow: false))
        XCTAssertNil(tray.refusal, "A successful add clears the last refusal")
    }

    func testFailedUploadCanBeRetried() async throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var attempts = 0
        api.uploadFileHandler = { _, name, _ in
            attempts += 1
            if attempts == 1 { throw AdaAPIError.server(status: 503, message: "Ada is busy.") }
            return "project:\(name)"
        }
        let tray = AttachmentTray(conversationID: conversationID, client: api)
        tray.add(try file("Notes.md", type: "text/markdown"))
        await settle(tray)

        XCTAssertEqual(tray.items.first?.phase, .failed("Ada is busy."))
        XCTAssertEqual(tray.failureCount, 1)

        tray.retry(id: try XCTUnwrap(tray.items.first?.id))
        await settle(tray)
        XCTAssertEqual(tray.items.first?.phase, .ready)
        let sent = try await tray.uploadForSend()
        XCTAssertEqual(sent.fileIDs, ["project:Notes.md"])
        XCTAssertEqual(attempts, 2)
    }

    func testSendingRetriesAFailedUploadAndThrowsWhenItFailsAgain() async throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.uploadFileHandler = { _, _, _ in throw AdaAPIError.badRequest("Too big.") }
        let tray = AttachmentTray(conversationID: conversationID, client: api)
        tray.add(try file("Notes.md", type: "text/markdown"))
        await settle(tray)

        do {
            _ = try await tray.uploadForSend()
            XCTFail("Sending should fail while an upload fails")
        } catch {
            XCTAssertEqual(error as? AdaAPIError, .badRequest("Too big."))
        }
        XCTAssertEqual(tray.items.count, 1, "The file stays so it can be retried or removed")
    }

    func testRemoveTakesItOutAndDeletesTheStagedCopy() throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        let tray = AttachmentTray(conversationID: conversationID, client: api)
        let staged = try AttachmentStaging.write(Data("hi".utf8), name: "Hi.txt")
        tray.add(PendingAttachment(id: "hi", name: "Hi.txt", type: "text/plain", fileURL: staged), uploadNow: false)

        tray.remove(id: "hi")

        XCTAssertTrue(tray.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    func testProjectFileFromTheBrowserIsAttachedWithoutUploading() async throws {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.uploadFileHandler = { _, _, _ in XCTFail("Nothing should upload"); return "" }
        let tray = AttachmentTray(conversationID: conversationID, client: api)

        XCTAssertTrue(tray.addExisting(projectPath: "Reports/Q3.png"))
        XCTAssertFalse(tray.addExisting(projectPath: "Reports/Q3.png"))
        XCTAssertEqual(tray.refusal, .alreadyAttached("Q3.png"))

        let item = try XCTUnwrap(tray.items.first)
        XCTAssertEqual(item.attachment.name, "Q3.png")
        XCTAssertFalse(item.isPhoto, "A project picture goes as a file Ada reads from the project")
        let sent = try await tray.uploadForSend()
        XCTAssertEqual(sent.fileIDs, ["project:Reports/Q3.png"])
        XCTAssertEqual(sent.photoIDs, [])
    }

    func testPickedAttachmentsGoWithTheMessageAndLeaveTheComposer() async throws {
        let conversation = makeConversation(id: conversationID)
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in conversation }
        api.uploadPhotoHandler = { _, _ in "photo-a" }
        api.uploadFileHandler = { _, name, _ in "project:\(name)" }
        var sent: MessageAttachments?
        api.sendWithAttachmentsHandler = { _, _, attachments in sent = attachments; return conversation }
        let model = ConversationModel(conversationID: conversationID, client: api, sleep: { _ in throw CancellationError() })
        await model.start()

        model.tray.add(try photo())
        model.tray.add(try file("Plan.pdf", type: "application/pdf"))
        XCTAssertTrue(model.canSend, "Attachments alone can be sent, even while uploading")
        await model.send()

        XCTAssertEqual(sent, MessageAttachments(photoIDs: ["photo-a"], fileIDs: ["project:Plan.pdf"], origin: nil))
        XCTAssertTrue(model.attachments.isEmpty)
        XCTAssertNil(model.errorMessage)
    }
}

final class AttachmentModelTests: XCTestCase {
    func testUserMessageDecodesPhotosAndFiles() throws {
        let json = """
        {"id":"\(UUID().uuidString)","role":"user","text":"","createdAt":"2026-01-01T12:00:00Z","status":"complete",
         "photos":[{"id":"p1","mediaType":"image/jpeg","bytes":1200}],
         "fileIDs":["project:Reports/Q3.pdf","notes.md"]}
        """
        let message = try JSONDecoder.iso8601.decode(ConversationMessage.self, from: Data(json.utf8))
        XCTAssertEqual(message.photos, [MessagePhoto(id: "p1", mediaType: "image/jpeg", bytes: 1200)])
        XCTAssertEqual(message.attachedFileIDs, ["project:Reports/Q3.pdf"])
        XCTAssertTrue(message.hasAttachments)
    }

    func testOlderMessagesWithoutAttachmentsStillDecode() {
        let message = makeMessage(role: .user, text: "Hi")
        XCTAssertEqual(message.photos, [])
        XCTAssertEqual(message.fileIDs, [])
        XCTAssertFalse(message.hasAttachments)
    }

    func testRules() {
        XCTAssertEqual(AttachmentRules.badge(for: "Q3.pdf"), "PDF")
        XCTAssertEqual(AttachmentRules.badge(for: "archive.longext"), "FILE")
        XCTAssertEqual(AttachmentRules.displayName(ofFileID: "project:Reports/2026/Q3.pdf"), "Q3.pdf")
        XCTAssertEqual(AttachmentRules.folder(ofPath: "Reports/2026/Q3.pdf"), "Reports/2026")
        XCTAssertNil(AttachmentRules.folder(ofPath: "Q3.pdf"))
        XCTAssertTrue(AttachmentRules.isSensitive("keys.json"))
        XCTAssertTrue(AttachmentRules.isSensitive(".env.local"))
        XCTAssertFalse(AttachmentRules.isSensitive("keynote.pdf"))
        XCTAssertEqual(AttachmentRules.systemImage(for: "a.pdf"), "doc.richtext")
        XCTAssertEqual(AttachmentRules.systemImage(for: "a.csv"), "tablecells")
        XCTAssertEqual(AttachmentRules.maxPhotos, 4)
        XCTAssertEqual(AttachmentRules.maxFiles, 5)
        XCTAssertEqual(AttachmentRules.maxBytes, 5_000_000)
    }

    func testImageTypeSniffing() {
        XCTAssertEqual(AttachmentLibrary.imageExtension(Data([0x89, 0x50, 0x4E, 0x47, 0, 0])), "png")
        XCTAssertEqual(AttachmentLibrary.imageExtension(Data("GIF89a".utf8)), "gif")
        XCTAssertEqual(AttachmentLibrary.imageExtension(Data("RIFF\0\0\0\0WEBP".utf8)), "webp")
        XCTAssertEqual(AttachmentLibrary.imageExtension(Data([0xFF, 0xD8, 0xFF])), "jpg")
    }
}

final class AttachmentImportTests: XCTestCase {
    private func image(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    func testPhotosShrinkToTheWebSizeAsJPEG() throws {
        let png = try XCTUnwrap(image(width: 4000, height: 3000).pngData())
        let jpeg = try XCTUnwrap(AdaPhotoShrinker.jpeg(from: png))
        XCTAssertEqual(AttachmentLibrary.imageExtension(jpeg), "jpg")
        XCTAssertEqual(pixelSize(jpeg), CGSize(width: 1568, height: 1176))
    }

    func testCameraPhotoBecomesAPhotoAttachment() throws {
        guard case .attachment(let attachment) = AttachmentImporter.photo(image: image(width: 800, height: 600), name: "Photo 1.jpg") else {
            return XCTFail("Expected an attachment")
        }
        XCTAssertTrue(attachment.isPhoto)
        XCTAssertEqual(attachment.name, "Photo 1.jpg")
        XCTAssertTrue(attachment.fileURL.path.hasPrefix(AttachmentStaging.folder.path))
    }

    func testFilesFromFilesKeepTheirTypeAndPicturesBecomePhotos() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let text = folder.appendingPathComponent("Notes.txt")
        try Data("hello".utf8).write(to: text)
        guard case .attachment(let note) = AttachmentImporter.file(at: text) else { return XCTFail("Expected an attachment") }
        XCTAssertEqual(note.name, "Notes.txt")
        XCTAssertEqual(note.type, "text/plain")
        XCTAssertFalse(note.isPhoto)

        let picture = folder.appendingPathComponent("Diagram.png")
        try XCTUnwrap(image(width: 300, height: 200).pngData()).write(to: picture)
        guard case .attachment(let photo) = AttachmentImporter.file(at: picture) else { return XCTFail("Expected an attachment") }
        XCTAssertTrue(photo.isPhoto)
        XCTAssertEqual(photo.name, "Diagram.jpg")

        let secret = folder.appendingPathComponent(".env")
        try Data("KEY=1".utf8).write(to: secret)
        guard case .refused(.secret) = AttachmentImporter.file(at: secret) else { return XCTFail("Secrets stay on the phone") }
    }
}

final class AttachmentRequestTests: XCTestCase {
    private let id = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!

    private func client(_ responses: [HTTPResponse]) -> (AdaAPIClient, FakeHTTPClient) {
        let http = FakeHTTPClient()
        http.results = responses.map { .success($0) }
        return (AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "unit-test-secret", httpClient: http), http)
    }

    func testPhotoAndFileListRequests() async throws {
        let (api, http) = client([
            HTTPResponse(data: Data([0xFF, 0xD8]), statusCode: 200),
            HTTPResponse(data: Data(#"["Reports/Q3.pdf","Plan.md"]"#.utf8), statusCode: 200),
            HTTPResponse(data: Data(#"["summary.md"]"#.utf8), statusCode: 200),
        ])

        let photo = try await api.photoData(id: "p1", conversationID: id)
        let project = try await api.projectFileNames(conversationID: id)
        let chat = try await api.chatFileNames(conversationID: id)

        XCTAssertEqual(photo, Data([0xFF, 0xD8]))
        XCTAssertEqual(project, ["Reports/Q3.pdf", "Plan.md"])
        XCTAssertEqual(chat, ["summary.md"])
        XCTAssertEqual(http.requests.map { $0.url?.path }, [
            "/api/conversations/\(id.uuidString)/photos/p1",
            "/api/conversations/\(id.uuidString)/project/files",
            "/api/conversations/\(id.uuidString)/files",
        ])
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer unit-test-secret")
    }

    func testProjectDownloadSendsThePathAsOneEncodedPart() async throws {
        let (api, http) = client([HTTPResponse(data: Data("pdf".utf8), statusCode: 200)])

        let data = try await api.projectFileData(path: "Reports/Q3 final.pdf", conversationID: id)

        XCTAssertEqual(data, Data("pdf".utf8))
        XCTAssertEqual(
            http.requests.first?.url?.absoluteString,
            "https://ada.example.com/api/conversations/\(id.uuidString)/project/download/Reports%2FQ3%20final.pdf"
        )
    }

    func testMissingFileReportsNotFound() async throws {
        let (api, _) = client([HTTPResponse(data: Data(#"{"reason":"Project file not found."}"#.utf8), statusCode: 404)])
        do {
            _ = try await api.projectFileData(path: "Gone.pdf", conversationID: id)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? AdaAPIError, .notFound("Project file not found."))
        }
    }

    func testUploadWithProgressFallsBackForFakeClients() async throws {
        let (api, http) = client([HTTPResponse(data: Data(#"{"id":"photo-9","mediaType":"image/jpeg","bytes":2}"#.utf8), statusCode: 201)])
        let reported = LockedValues()

        let photoID = try await api.uploadPhoto(Data([0xFF, 0xD8]), conversationID: id) { reported.append($0) }

        XCTAssertEqual(photoID, "photo-9")
        XCTAssertEqual(reported.values, [1])
        XCTAssertEqual(http.requests.first?.url?.path, "/api/conversations/\(id.uuidString)/photos")
    }
}

private final class LockedValues: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    var values: [Double] { lock.withLock { stored } }
    func append(_ value: Double) { lock.withLock { stored.append(value) } }
}
