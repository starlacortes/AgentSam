import XCTest
import Network

final class ConversationUITests: XCTestCase {
    private var server: AdaFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try AdaFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testConnectOpenReadMarkdownAndSend() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-AdaResetConnection")
        app.launch()
        connect(app)

        let conversation = app.staticTexts["Research notes"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        conversation.tap()
        XCTAssertTrue(app.staticTexts["Key findings"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["This is fictional simulator content."].exists)
        XCTAssertTrue(app.buttons["Copy code"].exists)

        // A vertical TextField shows up as a text view on some iOS versions and a text field on others.
        let composer = app.descendants(matching: .any).matching(identifier: "chat.composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        // The chat scrolls to its end as it opens; a tap during that scroll stops it instead of focusing the field.
        // With a hardware keyboard connected the on-screen one never shows, so also ask the field itself.
        let keyboard = app.keyboards.firstMatch
        func focused() -> Bool { keyboard.exists || (composer.value(forKey: "hasKeyboardFocus") as? Bool ?? false) }
        for _ in 0..<3 where !focused() {
            composer.tap()
            _ = keyboard.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(focused(), "The composer should take keyboard focus")
        composer.typeText("A simulator question")
        app.buttons["chat.send"].tap()
        XCTAssertTrue(app.buttons["Tell me more"].waitForExistence(timeout: 15))
        // The draft clears once sent. Depending on the iOS version an empty field reports "" or its placeholder,
        // and the field's value can lag the reply by a moment, so wait for it rather than read it once.
        let cleared = NSPredicate { object, _ in
            ["", "Message Ada"].contains((object as? XCUIElement)?.value as? String ?? "")
        }
        let waitForClear = XCTNSPredicateExpectation(predicate: cleared, object: composer)
        XCTAssertEqual(XCTWaiter().wait(for: [waitForClear], timeout: 10), .completed, "The composer should clear after sending")
    }

    func testRunningReplyCanBeStopped() throws {
        server.isRunning = true
        let app = XCUIApplication()
        app.launchArguments.append("-AdaResetConnection")
        app.launch()
        connect(app)

        let conversation = app.staticTexts["Research notes"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        // The running row animates, and a tap while the Save Password sheet is still closing can be lost,
        // so tap again until the chat opens.
        let composer = app.descendants(matching: .any).matching(identifier: "chat.composer").firstMatch
        for _ in 0..<3 where !composer.exists {
            conversation.tap()
            _ = composer.waitForExistence(timeout: 5)
        }
        let stop = app.buttons["chat.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 15))
        stop.tap()
        XCTAssertTrue(app.buttons["chat.send"].waitForExistence(timeout: 15))
        XCTAssertEqual(server.stopCount, 1)
    }

    /// The app follows the iPhone's language: in Spanish every screen reads in Spanish.
    func testScreensFollowSpanish() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AdaResetConnection", "-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Tu asistente, estés donde estés."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["URL del servidor"].exists)
        XCTAssertTrue(app.buttons["Conectar con Ada"].exists)
        attachScreenshot(app, named: "es-1-connect")

        connect(app)
        let conversation = app.staticTexts["Research notes"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Nueva conversación"].exists)
        attachScreenshot(app, named: "es-2-conversations")

        app.buttons["conversations.account"].tap()
        XCTAssertTrue(app.buttons["Cerrar sesión"].waitForExistence(timeout: 3))
        attachScreenshot(app, named: "es-3-account")
    }

    func testConversationFollowsSpanish() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AdaResetConnection", "-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launch()
        connect(app)

        let conversation = app.staticTexts["Research notes"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        conversation.tap()
        XCTAssertTrue(app.buttons["Copiar código"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Enviar mensaje"].exists)
        attachScreenshot(app, named: "es-4-conversation")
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
        // The Connect screen fills in the last saved server, so clear it before typing.
        if let existing = serverField.value as? String, !existing.isEmpty, existing != serverField.placeholderValue {
            serverField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        serverField.typeText("http://127.0.0.1:\(server.port)")
        let tokenField = app.secureTextFields["connection.token"]
        tokenField.tap()
        tokenField.typeText("fictional-ui-test-token")
        app.buttons["connection.connect"].tap()
        dismissSavePasswordSheet(app)
    }

    /// iOS offers to save the token to Passwords after Connect. The sheet is drawn by a system
    /// service, not Ada, and blocks taps on the conversation list until it is dismissed.
    /// The Save Password sheet can show inside the app itself, and up to several seconds after Connect,
    /// so look there too and wait long enough that a later tap does not land on it.
    private func dismissSavePasswordSheet(_ app: XCUIApplication, timeout: TimeInterval = 12) {
        let services = [app] + ["com.apple.SafariViewService", "com.apple.springboard"].map(XCUIApplication.init(bundleIdentifier:))
        let deadline = Date().addingTimeInterval(timeout)
        var dismissed = false
        while Date() < deadline {
            let shown = services.flatMap { service in ["Not Now", "Ahora no"].map { service.buttons[$0] } }.filter(\.exists)
            if shown.isEmpty {
                // Done once a sheet was seen and is gone; a tap during its animation can be lost.
                if dismissed { return }
            } else {
                shown.first?.tap()
                dismissed = true
            }
            usleep(250_000)
        }
    }
}

private final class AdaFixtureServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "AdaFixtureServer")
    private let lock = NSLock()
    private var running = false
    private var stops = 0
    private(set) var port = 0

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    var isRunning: Bool {
        get { lock.withLock { running } }
        set { lock.withLock { running = newValue } }
    }

    var stopCount: Int { lock.withLock { stops } }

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
            self?.receive(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success else { throw AdaFixtureError.timeout }
        if let startupError { throw startupError }
        guard let port = listener.port?.rawValue else { throw AdaFixtureError.noPort }
        self.port = Int(port)
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let line = request.components(separatedBy: "\r\n").first else {
                connection.cancel()
                return
            }
            let parts = line.split(separator: " ")
            let method = parts.count > 0 ? String(parts[0]) : ""
            // The app sends UUIDs uppercase (UUID.uuidString); match routes case-insensitively, as the server does.
            let path = parts.count > 1 ? String(parts[1]).lowercased() : ""
            self.respond(method: method, path: path, connection: connection)
        }
    }

    private func respond(method: String, path: String, connection: NWConnection) {
        let id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let date = "2026-12-21T20:00:00Z"
        let isRunning = self.isRunning
        let status = isRunning ? "running" : "complete"
        let text = isRunning ? "" : "## Key findings\n\nThe notes support **two conclusions**.\n\n> This is fictional simulator content.\n\n```swift\nlet product = \"Ada\"\n```"
        let message: [String: Any] = [
            "id": "dddddddd-dddd-4ddd-8ddd-dddddddddddd", "role": "assistant", "text": text,
            "createdAt": date, "status": status, "quickReplies": isRunning ? [] : ["Tell me more"]
        ]
        let conversation: [String: Any] = [
            "id": id, "ownerID": "fictional-owner", "title": "Research notes", "projectName": "Research",
            "createdAt": date, "updatedAt": date, "messages": [message]
        ]
        let summary: [String: Any] = [
            "id": id, "title": "Research notes", "projectName": "Research", "updatedAt": date,
            "running": isRunning
        ]
        let me: [String: Any] = [
            "user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "member"
        ]

        let value: Any
        let code: Int
        switch (method, path) {
        case ("GET", "/api/auth/me"): (value, code) = (me, 200)
        case ("GET", "/api/conversations"): (value, code) = ([summary], 200)
        case ("GET", "/api/conversations/\(id)"):
            if !isRunning { self.isRunning = false }
            (value, code) = (conversation, 200)
        case ("POST", "/api/conversations"): (value, code) = (conversation, 201)
        case ("POST", "/api/conversations/\(id)/messages"): (value, code) = (conversation, 202)
        case ("POST", "/api/conversations/\(id)/stop"):
            lock.withLock { stops += 1 }
            self.isRunning = false
            (value, code) = (["ok": true], 202)
        default: (value, code) = (["reason": "Unknown fixture route"], 404)
        }
        let body = try! JSONSerialization.data(withJSONObject: value)
        var response = "HTTP/1.1 \(code) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        response.append(String(decoding: body, as: UTF8.self))
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}

private enum AdaFixtureError: Error {
    case timeout
    case noPort
}
