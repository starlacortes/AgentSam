import XCTest
import Network

/// Ada's cards in the real app: an info card shows, and tapping an option on a choice card sends
/// the answer to the server the way the web does, as a message carrying `choice`.
final class CardsUITests: XCTestCase {
    private var server: CardsFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try CardsFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testTapAChoiceSendsItAndTheCardFolds() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-AdaResetConnection")
        app.launch()
        connect(app)

        let conversation = app.staticTexts["Weekend plans"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        let card = app.descendants(matching: .any).matching(identifier: "choice.card").firstMatch
        for _ in 0..<3 where !card.exists {
            conversation.tap()
            _ = card.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(card.exists, "The choice card should show under Ada's reply")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "card.stats").firstMatch.exists, "The stats card should show")
        attach(app, "cards-ui-1-pending")

        let porto = app.buttons["choice.option.1"]
        XCTAssertTrue(porto.waitForExistence(timeout: 5))
        dismissSavePasswordSheet(waiting: 3)
        // The chat scrolls to its end as it opens, and a tap during that scroll only stops it,
        // so tap again while the server has seen nothing.
        for _ in 0..<3 where server.messageCount == 0 {
            porto.tap()
            let deadline = Date().addingTimeInterval(3)
            while server.messageCount == 0, Date() < deadline { usleep(200_000) }
        }

        let answered = app.descendants(matching: .any).matching(identifier: "choice.answered").firstMatch
        XCTAssertTrue(answered.waitForExistence(timeout: 15), "The card folds once the server has the answer")
        XCTAssertTrue(app.staticTexts["Porto it is."].waitForExistence(timeout: 5), "Ada's next reply shows")
        XCTAssertTrue(app.staticTexts["Porto"].exists, "The person's answers show in place of their message text")
        attach(app, "cards-ui-2-answered")

        let body = try XCTUnwrap(server.lastMessageBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["text"] as? String, "Where should we go? → Porto")
        let choice = try XCTUnwrap(json["choice"] as? [String: Any])
        XCTAssertEqual((choice["cardID"] as? String)?.lowercased(), CardsFixtureServer.cardID)
        let answers = try XCTUnwrap(choice["answers"] as? [[String: Any]])
        XCTAssertEqual(answers.first?["question"] as? String, "where")
        XCTAssertEqual(answers.first?["picked"] as? [Int], [1])
        XCTAssertEqual(server.messageCount, 1, "One tap sends one message")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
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
        dismissSavePasswordSheet(waiting: 5)
    }

    /// iOS offers to save the token to Passwords after Connect, sometimes several seconds later.
    /// The sheet is drawn by a system service and swallows taps meant for the chat.
    private func dismissSavePasswordSheet(waiting seconds: TimeInterval) {
        let services = ["com.apple.SafariViewService", "com.apple.springboard"].map(XCUIApplication.init(bundleIdentifier:))
        let deadline = Date().addingTimeInterval(seconds)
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
}

/// A tiny local Ada server: one conversation whose reply has a stats card and a one-question
/// choice card; a message with `choice` marks the card answered.
private final class CardsFixtureServer {
    static let cardID = "c0c0c0c0-0000-4000-8000-000000000001"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CardsFixtureServer")
    private let lock = NSLock()
    private var body: Data?
    private var count = 0
    private(set) var port = 0

    init() throws { listener = try NWListener(using: .tcp, on: .any) }

    var lastMessageBody: Data? { lock.withLock { body } }
    var messageCount: Int { lock.withLock { count } }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.queue ?? .global())
            self?.receive(connection, buffer: Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        port = Int(listener.port?.rawValue ?? 0)
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            // Wait for the whole body: headers, then Content-Length bytes.
            if let split = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self)
                let length = head.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = buffer[split.upperBound...]
                if body.count >= length || done {
                    let parts = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
                    let method = parts.count > 0 ? String(parts[0]) : ""
                    let path = parts.count > 1 ? String(parts[1]).lowercased() : ""
                    self.respond(method: method, path: path, body: Data(body), connection: connection)
                    return
                }
            }
            if done { connection.cancel() } else { self.receive(connection, buffer: buffer) }
        }
    }

    private func conversation(answered: Bool) -> [String: Any] {
        let date = "2026-12-27T20:00:00Z"
        let answer: [String: Any] = ["cardID": Self.cardID, "inWords": false, "items": [["questionID": "where", "question": "Where should we go?", "picked": ["Porto"]]]]
        var card: [String: Any] = [
            "id": Self.cardID, "title": "Weekend", "state": answered ? "answered" : "pending",
            "questions": [["id": "where", "question": "Where should we go?", "multiple": false, "other": false,
                           "options": [["label": "Lisbon"], ["label": "Porto"], ["label": "Stay home"]]]],
        ]
        if answered { card["answer"] = answer }
        var messages: [[String: Any]] = [[
            "id": "dddddddd-dddd-4ddd-8ddd-dddddddddddd", "role": "assistant", "text": "Here is the week, and one question.",
            "createdAt": date, "status": "complete", "choice": card,
            "cards": [["id": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", "template": "stats", "title": "This week",
                       "items": [["label": "Free evenings", "value": "3"], ["label": "Budget left", "value": "€240"]]]],
        ]]
        if answered {
            messages.append(["id": "ffffffff-ffff-4fff-8fff-ffffffffffff", "role": "user", "text": "My answers", "createdAt": date, "status": "complete", "choiceReply": answer])
            messages.append(["id": "abababab-abab-4bab-8bab-abababababab", "role": "assistant", "text": "Porto it is.", "createdAt": date, "status": "complete"])
        }
        return ["id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "ownerID": "fictional-owner", "title": "Weekend plans",
                "projectName": "Personal", "createdAt": date, "updatedAt": date, "messages": messages]
    }

    private func respond(method: String, path: String, body: Data, connection: NWConnection) {
        let id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let answered = messageCount > 0
        let value: Any
        let code: Int
        switch (method, path) {
        case ("GET", "/api/auth/me"): (value, code) = (["user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "member"], 200)
        case ("GET", "/api/conversations"):
            (value, code) = ([["id": id, "title": "Weekend plans", "projectName": "Personal", "updatedAt": "2026-12-27T20:00:00Z", "running": false]], 200)
        case ("GET", "/api/conversations/\(id)"): (value, code) = (conversation(answered: answered), 200)
        case ("POST", "/api/conversations/\(id)/messages"):
            lock.withLock {
                self.body = body
                count += 1
            }
            (value, code) = (conversation(answered: true), 202)
        default: (value, code) = (["reason": "Unknown fixture route"], 404)
        }
        let data = try! JSONSerialization.data(withJSONObject: value)
        var response = "HTTP/1.1 \(code) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        response.append(String(decoding: data, as: UTF8.self))
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
