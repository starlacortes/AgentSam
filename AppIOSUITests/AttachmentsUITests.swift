import XCTest
import Network
import UIKit

/// Attaching from the + menu, upload chips with retry, photos and files on sent messages, and the Files browser.
/// Screenshots are kept as test attachments (English and Spanish) for design review.
final class AttachmentsUITests: XCTestCase {
    private var server: AttachmentFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try AttachmentFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testPhotosAndFilesShowOnMessagesAndInTheFilesBrowser() throws {
        let app = launch(language: nil)
        openChat(app)

        XCTAssertTrue(app.buttons["message.photo"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "message.photo").count, 2)
        XCTAssertTrue(app.buttons["File March.pdf"].exists)
        XCTAssertTrue(app.buttons["File summary.md"].exists, "Ada's written file shows under her reply")
        waitForPhotos(app)
        attachScreenshot(app, named: "en-1-chat-attachments")

        openAttachMenu(app, showing: "Photo Library")
        XCTAssertTrue(app.buttons["Choose File"].exists)
        XCTAssertTrue(app.buttons["Paste Photo or File"].exists)
        attachScreenshot(app, named: "en-2-attach-menu")

        app.buttons["Chat and Project Files"].tap()
        XCTAssertTrue(app.staticTexts["Budget.csv"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["summary.md"].exists)
        attachScreenshot(app, named: "en-3-files-browser")

        app.buttons["Attach Budget.csv to your message"].tap()
        XCTAssertTrue(app.buttons["Budget.csv is attached"].waitForExistence(timeout: 5))
        app.buttons["files.done"].tap()

        let chip = app.descendants(matching: .any).matching(identifier: "chat.attachment").firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Budget.csv"))
        attachScreenshot(app, named: "en-4-project-file-chip")
    }

    /// Needs a photo in the simulator's library: `xcrun simctl addmedia <device> photo.jpg` (skipped otherwise).
    func testPickedPhotoUploadsWithRetryAndIsSent() throws {
        server.failFirstPhoto = true
        server.uploadDelay = 2.5
        let app = launch(language: nil)
        openChat(app)

        openAttachMenu(app, showing: "Photo Library")
        app.buttons["Photo Library"].tap()
        // The photo picker runs outside Ada; its photos show up as images in Ada's window.
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        guard photo.waitForExistence(timeout: 15) else {
            throw XCTSkip("No photos in this simulator's library.")
        }
        attachScreenshot(app, named: "en-5-photo-picker")
        photo.tap()
        let add = app.buttons["Add"]
        if add.waitForExistence(timeout: 3) { add.tap() }

        let chip = app.descendants(matching: .any).matching(identifier: "chat.attachment").firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(chip, labelContaining: "Uploading", timeout: 5))
        attachScreenshot(app, named: "en-6-uploading")

        let retry = app.buttons["chat.attachment.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "The first upload fails and offers Retry")
        attachScreenshot(app, named: "en-7-upload-failed")
        retry.tap()
        XCTAssertTrue(waitFor(chip, labelContaining: "Ready", timeout: 10))
        attachScreenshot(app, named: "en-8-ready")

        app.buttons["chat.send"].tap()
        let sent = NSPredicate { _, _ in self.server.sentPhotoIDs == ["p3"] }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: sent, object: nil)], timeout: 10), .completed)
        XCTAssertEqual(server.photoUploads, 2)
        let cleared = NSPredicate { _, _ in !chip.exists }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: nil)], timeout: 10), .completed, "The chip leaves once sent")
    }

    func testAttachingReadsInSpanish() throws {
        let app = launch(language: "es")
        openChat(app)

        XCTAssertTrue(app.buttons["Archivo March.pdf"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["ARCHIVOS DE ADA"].exists || app.staticTexts["Archivos de Ada"].exists)
        waitForPhotos(app)
        attachScreenshot(app, named: "es-1-chat-attachments")

        openAttachMenu(app, showing: "Fototeca")
        XCTAssertTrue(app.buttons["Elegir archivo"].exists)
        attachScreenshot(app, named: "es-2-attach-menu")

        app.buttons["Archivos del chat y del proyecto"].tap()
        XCTAssertTrue(app.staticTexts["Budget.csv"].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "es-3-files-browser")
        app.buttons["Adjuntar Budget.csv a tu mensaje"].tap()
        app.buttons["files.done"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "chat.attachment").firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, named: "es-4-project-file-chip")
    }

    // MARK: Helpers

    private func launch(language: String?) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("-AdaResetConnection")
        if let language {
            app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "es" ? "es_ES" : "en_US"]
        }
        app.launch()
        connect(app)
        return app
    }

    private func openChat(_ app: XCUIApplication) {
        let conversation = app.staticTexts["Receipts"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        let composer = app.descendants(matching: .any).matching(identifier: "chat.composer").firstMatch
        for _ in 0..<3 where !composer.exists {
            conversation.tap()
            _ = composer.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(app.buttons["chat.attach"].waitForExistence(timeout: 10))
    }

    /// Opens the + menu. A tap while the chat is still settling can be lost, so it tries again.
    private func openAttachMenu(_ app: XCUIApplication, showing item: String) {
        for _ in 0..<3 where !app.buttons[item].exists {
            app.buttons["chat.attach"].tap()
            _ = app.buttons[item].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons[item].exists, "The + menu should open")
    }

    /// Gives the message photos a moment to download, so screenshots show pictures rather than spinners.
    private func waitForPhotos(_ app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, server.photoDownloads < 2 { usleep(200_000) }
        usleep(600_000)
    }

    private func waitFor(_ element: XCUIElement, labelContaining text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate { object, _ in (object as? XCUIElement)?.label.contains(text) == true }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func connect(_ app: XCUIApplication) {
        let serverField = app.textFields["connection.serverURL"]
        XCTAssertTrue(serverField.waitForExistence(timeout: 10))
        serverField.tap()
        if let existing = serverField.value as? String, !existing.isEmpty, existing != serverField.placeholderValue {
            serverField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        serverField.typeText("http://127.0.0.1:\(server.port)")
        let tokenField = app.secureTextFields["connection.token"]
        tokenField.tap()
        tokenField.typeText("fictional-ui-test-token")
        app.buttons["connection.connect"].tap()
        let services = ["com.apple.SafariViewService", "com.apple.springboard"].map(XCUIApplication.init(bundleIdentifier:))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            for service in services {
                for label in ["Not Now", "Ahora no"] where service.buttons[label].exists {
                    service.buttons[label].tap()
                    return
                }
            }
            usleep(250_000)
        }
    }

    static func samplePicture(color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            UIColor.white.withAlphaComponent(0.85).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 380, y: 60, width: 140, height: 140))
            UIColor.black.withAlphaComponent(0.25).setFill()
            context.fill(CGRect(x: 0, y: 330, width: 640, height: 150))
        }
    }
}

/// A tiny local Ada with one chat that has photos and files on it.
private final class AttachmentFixtureServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "AttachmentFixtureServer")
    private let lock = NSLock()
    private(set) var port = 0
    private var state = State()

    private struct State {
        var failFirstPhoto = false
        var uploadDelay: TimeInterval = 0
        var photoUploads = 0
        var photoDownloads = 0
        var sentPhotoIDs: [String]?
        var sentFileIDs: [String]?
    }

    var failFirstPhoto: Bool {
        get { lock.withLock { state.failFirstPhoto } }
        set { lock.withLock { state.failFirstPhoto = newValue } }
    }
    var uploadDelay: TimeInterval {
        get { lock.withLock { state.uploadDelay } }
        set { lock.withLock { state.uploadDelay = newValue } }
    }
    var photoUploads: Int { lock.withLock { state.photoUploads } }
    var photoDownloads: Int { lock.withLock { state.photoDownloads } }
    var sentPhotoIDs: [String]? { lock.withLock { state.sentPhotoIDs } }

    private let pictures: [String: Data] = [
        "p1": AttachmentsUITests.samplePicture(color: UIColor(red: 0.18, green: 0.45, blue: 0.36, alpha: 1)).pngData() ?? Data(),
        "p2": AttachmentsUITests.samplePicture(color: UIColor(red: 0.62, green: 0.48, blue: 0.24, alpha: 1)).pngData() ?? Data(),
    ]

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        var startupError: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): startupError = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.queue ?? .global())
            self?.receive(connection, buffer: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success else { throw FixtureError.timeout }
        if let startupError { throw startupError }
        guard let port = listener.port?.rawValue else { throw FixtureError.noPort }
        self.port = Int(port)
    }

    func stop() { listener.cancel() }

    /// Reads the whole request (headers and body) before answering, so uploads aren't cut off.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if complete || error != nil { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let length = head.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = buffer[headerEnd.upperBound...]
            guard body.count >= length else {
                if complete || error != nil { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            let parts = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            let method = parts.count > 0 ? String(parts[0]) : ""
            let path = parts.count > 1 ? String(parts[1]) : ""
            self.respond(method: method, path: path, body: Data(body.prefix(length)), connection: connection)
        }
    }

    private func respond(method: String, path rawPath: String, body: Data, connection: NWConnection) {
        let id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let date = "2026-12-27T18:00:00Z"
        let path = rawPath.lowercased()
        let base = "/api/conversations/\(id)"
        let user: [String: Any] = [
            "id": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", "role": "user", "text": "Here are this month's receipts. Can you total them?",
            "createdAt": date, "status": "complete",
            "photos": [["id": "p1", "mediaType": "image/png", "bytes": 1200], ["id": "p2", "mediaType": "image/png", "bytes": 1300]],
            "fileIDs": ["project:Receipts/March.pdf"],
        ]
        let reply: [String: Any] = [
            "id": "ffffffff-ffff-4fff-8fff-ffffffffffff", "role": "assistant",
            "text": "The two receipts and **March.pdf** add up to **$412.80**. I put the details in a summary.",
            "createdAt": date, "status": "complete", "fileIDs": ["summary.md"],
        ]
        let conversation: [String: Any] = [
            "id": id, "ownerID": "fictional-owner", "title": "Receipts", "projectName": "Household",
            "createdAt": date, "updatedAt": date, "messages": [user, reply],
        ]
        let summary: [String: Any] = ["id": id, "title": "Receipts", "projectName": "Household", "updatedAt": date, "running": false]
        let me: [String: Any] = ["user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "member"]

        var delay: TimeInterval = 0
        let response: (Int, String, Data)
        func json(_ value: Any, _ code: Int = 200) -> (Int, String, Data) {
            (code, "application/json", (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
        }
        switch (method, path) {
        case ("GET", "/api/auth/me"): response = json(me)
        case ("GET", "/api/conversations"): response = json([summary])
        case ("GET", base): response = json(conversation)
        case ("GET", "\(base)/photos/p1"), ("GET", "\(base)/photos/p2"):
            lock.withLock { state.photoDownloads += 1 }
            response = (200, "image/png", pictures[String(path.suffix(2))] ?? Data())
        case ("GET", "\(base)/files"): response = json(["summary.md"])
        case ("GET", "\(base)/files/summary.md"):
            response = (200, "text/plain", Data("# Receipts\n\n- Groceries: $212.40\n- Pharmacy: $48.10\n- March.pdf: $152.30\n".utf8))
        case ("GET", "\(base)/project/files"): response = json(["Budget.csv", "Notes.md", "Receipts/March.pdf"])
        case ("GET", "\(base)/project/download/budget.csv"):
            response = (200, "application/octet-stream", Data("Item,Amount\nGroceries,212.40\nPharmacy,48.10\n".utf8))
        case ("POST", "\(base)/photos"):
            let (count, fail, wait) = lock.withLock { () -> (Int, Bool, TimeInterval) in
                state.photoUploads += 1
                return (state.photoUploads, state.failFirstPhoto && state.photoUploads == 1, state.uploadDelay)
            }
            delay = wait
            response = fail
                ? json(["reason": "Ada is busy right now. Try again."], 503)
                : json(["id": "p\(count + 1)", "mediaType": "image/jpeg", "bytes": body.count], 201)
        case ("POST", "\(base)/project/uploads"): response = json(["path": "project:Upload.bin", "bytes": body.count], 201)
        case ("POST", "\(base)/messages"):
            let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            lock.withLock {
                state.sentPhotoIDs = sent?["photoIDs"] as? [String] ?? []
                state.sentFileIDs = sent?["fileIDs"] as? [String] ?? []
            }
            response = json(conversation, 202)
        default: response = json(["reason": "Unknown fixture route"], 404)
        }
        let (code, type, payload) = response
        var head = "HTTP/1.1 \(code) Fixture\r\nContent-Type: \(type)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        if method == "HEAD" { head = "" }
        var output = Data(head.utf8)
        output.append(payload)
        queue.asyncAfter(deadline: .now() + delay) {
            connection.send(content: output, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private enum FixtureError: Error {
    case timeout
    case noPort
}
