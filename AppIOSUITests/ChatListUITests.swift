import XCTest
import Network

/// The chat list against a fixture server: day groups, archive with undo, the archived list,
/// search, rename, delete, and a new chat that is only saved with its first message.
/// Each test attaches screenshots for design review (names start with "chatlist-").
final class ChatListUITests: XCTestCase {
    private var server: ChatListFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try ChatListFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testArchiveUndoAndTheArchivedList() throws {
        let app = launch()
        let row = app.staticTexts["Fix the onboarding email copy"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["TODAY"].exists)
        XCTAssertTrue(app.staticTexts["YESTERDAY"].exists)
        attachScreenshot(app, named: "chatlist-1-list")

        row.swipeLeft()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        attachScreenshot(app, named: "chatlist-2-swipe")
        archive.tap()

        // The first archive asks how long archives are kept.
        let thirty = app.buttons["30 days"]
        XCTAssertTrue(thirty.waitForExistence(timeout: 5))
        attachScreenshot(app, named: "chatlist-3-retention")
        thirty.tap()

        let undo = app.buttons["chatList.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        attachScreenshot(app, named: "chatlist-4-undo")
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(server.counts.restored, 1)

        dismissSavePasswordSheet(app, timeout: 1)
        let archivedLink = app.buttons["chatList.archived"]
        for _ in 0..<4 where !archivedLink.isHittable { app.swipeUp() }
        archivedLink.tap()
        XCTAssertTrue(app.staticTexts["Research venues in Austin"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "chatlist-5-archived")
    }

    func testSearchIncludesArchivedChats() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Fix the onboarding email copy"].waitForExistence(timeout: 15))
        app.swipeDown()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("austin")
        XCTAssertTrue(app.staticTexts["Research venues in Austin"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Fix the onboarding email copy"].exists)
        attachScreenshot(app, named: "chatlist-6-search")
    }

    func testProjectChipsFilterTheList() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Fix the onboarding email copy"].waitForExistence(timeout: 15))
        let launchChip = app.buttons["chatList.project.Launch"]
        XCTAssertTrue(launchChip.exists)
        launchChip.tap()
        XCTAssertTrue(app.staticTexts["Plan the spring launch"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Fix the onboarding email copy"].exists)
        attachScreenshot(app, named: "chatlist-7-project")
    }

    func testRenameAndDelete() throws {
        let app = launch()
        let row = app.staticTexts["Weekly analytics digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.press(forDuration: 1.0)
        let rename = app.buttons["Rename…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.tap()
        // An alert's text field doesn't carry its identifier, so find it in the alert.
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        field.typeText("Analytics, weekly")
        app.alerts.buttons["Save"].tap()
        let renamed = app.staticTexts["Analytics, weekly"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))

        renamed.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        attachScreenshot(app, named: "chatlist-8-delete")
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chatList.notice"].waitForExistence(timeout: 5))
        XCTAssertFalse(renamed.exists)
        XCTAssertEqual(server.counts.deleted, 1)
    }

    func testNewChatIsSavedOnlyWithItsFirstMessage() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Fix the onboarding email copy"].waitForExistence(timeout: 15))
        app.buttons["conversations.new"].tap()
        // A new chat is only Ada's question, one line from "Where we left off", and the composer.
        XCTAssertTrue(app.descendants(matching: .any)["newChat.digest"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Weekly jobs summary"].exists, "Prompt cards wait behind the toolbar button")
        attachScreenshot(app, named: "chatlist-9-new-chat")

        // Leaving without sending saves nothing.
        let list = app.staticTexts["Fix the onboarding email copy"]
        for _ in 0..<3 where !list.exists {
            app.buttons["BackButton"].firstMatch.tap()
            _ = list.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(list.exists)
        XCTAssertEqual(server.counts.created, 0)

        app.buttons["conversations.new"].tap()
        let cards = app.buttons["newChat.promptCards"]
        XCTAssertTrue(cards.waitForExistence(timeout: 10))
        cards.tap()
        let card = app.staticTexts["Weekly jobs summary"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        attachScreenshot(app, named: "chatlist-10-prompt-cards")
        card.tap()
        let send = app.buttons["chat.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        XCTAssertTrue(app.staticTexts["Here is this week's summary."].waitForExistence(timeout: 15))
        XCTAssertEqual(server.counts.created, 1)
    }

    func testFirstLaunchAsksHowAdaOpens() throws {
        let app = launch(askStartScreen: true)
        let voice = app.buttons["startScreen.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 15))
        dismissSavePasswordSheet(app, timeout: 2)
        XCTAssertTrue(voice.isSelected, "Voice chat is the default")
        attachScreenshot(app, named: "launch-1-choice-voice")

        app.buttons["startScreen.newChat"].tap()
        XCTAssertTrue(app.buttons["startScreen.newChat"].isSelected)
        attachScreenshot(app, named: "launch-2-choice-new-chat")
        app.buttons["startScreen.continue"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["newChat.digest"].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "launch-3-opened-new-chat")
    }

    func testFirstLaunchChoiceInSpanish() throws {
        let app = launch(language: "es", askStartScreen: true)
        XCTAssertTrue(app.staticTexts["¿Cómo quieres que se abra Ada?"].waitForExistence(timeout: 15))
        dismissSavePasswordSheet(app, timeout: 2)
        XCTAssertTrue(app.buttons["startScreen.voice"].isSelected)
        attachScreenshot(app, named: "launch-es-1-choice")
    }

    func testTalkToAdaOpensVoiceAndAnUnusedChatIsDeleted() throws {
        // Voice mode opens without the microphone here: the Simulator's audio input can time out and abort the app.
        let app = launch(extraArguments: ["-AdaVoiceNoAutoListen"])
        let list = app.staticTexts["Fix the onboarding email copy"]
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        dismissSavePasswordSheet(app, timeout: 1)
        app.buttons["conversations.voice"].tap()
        let close = app.buttons["voice.close"]
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !close.exists {
            allowPermissionAlerts()
            _ = close.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(close.exists)
        allowPermissionAlerts()
        XCTAssertEqual(server.counts.created, 1)
        attachScreenshot(app, named: "launch-4-voice")

        close.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let deleted = Date().addingTimeInterval(5)
        while Date() < deleted, server.counts.deleted == 0 { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(server.counts.deleted, 1, "A voice chat nobody spoke in is deleted again")
    }

    func testChatListFollowsSpanish() throws {
        let app = launch(language: "es")
        XCTAssertTrue(app.staticTexts["Fix the onboarding email copy"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["HOY"].exists)
        XCTAssertTrue(app.staticTexts["Ada está trabajando…"].exists)
        attachScreenshot(app, named: "chatlist-es-1-list")

        app.buttons["conversations.new"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["newChat.digest"].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "chatlist-es-2-new-chat")
        // The whole digest opens in a sheet from that line.
        app.buttons["digest.open"].tap()
        XCTAssertTrue(app.staticTexts["Donde lo dejamos"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["PENDIENTES"].exists)
        attachScreenshot(app, named: "chatlist-es-3-digest")
    }

    // MARK: Helpers

    private func launch(language: String? = nil, askStartScreen: Bool = false, extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AdaResetConnection", "-AdaResetReadState"] + extraArguments
        if askStartScreen { app.launchArguments.append("-AdaAskStartScreen") }
        if let language {
            app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "es" ? "es_ES" : "en_US"]
        }
        app.launch()
        connect(app)
        return app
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
        dismissSavePasswordSheet(app)
    }

    /// Voice mode asks for the microphone and speech recognition the first time.
    private func allowPermissionAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow", "OK", "Permitir", "Aceptar"] where springboard.buttons[label].exists {
            springboard.buttons[label].tap()
            return
        }
    }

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

/// A tiny Ada server with a handful of fictional chats that keeps what the app changes.
private final class ChatListFixtureServer {
    struct Counts { var created = 0, restored = 0, deleted = 0 }

    private struct Chat {
        var id: String
        var title: String
        var project: String
        var updated: Date
        var running = false
        var archived: Date?
        var messages: [[String: Any]] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ChatListFixtureServer")
    private let lock = NSLock()
    private var chats: [Chat]
    private var configured = false
    private var retention: Int?
    private var tally = Counts()
    private(set) var port = 0

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let now = Date()
        let hour: TimeInterval = 3600
        chats = [
            Chat(id: "11111111-1111-4111-8111-111111111111", title: "Plan the spring launch", project: "Launch", updated: now.addingTimeInterval(90)),
            Chat(id: "22222222-2222-4222-8222-222222222222", title: "Summarize this week’s inbox", project: "Personal", updated: now.addingTimeInterval(-0.5 * hour), running: true),
            Chat(id: "33333333-3333-4333-8333-333333333333", title: "Fix the onboarding email copy", project: "Personal", updated: now.addingTimeInterval(-2 * hour)),
            Chat(id: "44444444-4444-4444-8444-444444444444", title: "Weekly analytics digest", project: "Launch", updated: now.addingTimeInterval(-26 * hour)),
            Chat(id: "55555555-5555-4555-8555-555555555555", title: "Compare cleaning supply quotes", project: "Maloon", updated: now.addingTimeInterval(-4 * 24 * hour)),
            Chat(id: "66666666-6666-4666-8666-666666666666", title: "Tax documents checklist", project: "Personal", updated: now.addingTimeInterval(-50 * 24 * hour)),
            Chat(id: "77777777-7777-4777-8777-777777777777", title: "Research venues in Austin", project: "Launch", updated: now.addingTimeInterval(-9 * 24 * hour), archived: now.addingTimeInterval(-2 * 24 * hour)),
        ]
    }

    var counts: Counts { lock.withLock { tally } }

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

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, _ in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let text = String(decoding: buffer, as: UTF8.self)
            guard let headerEnd = text.range(of: "\r\n\r\n") else {
                if complete { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            let head = String(text[..<headerEnd.lowerBound])
            let length = head.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = String(text[headerEnd.upperBound...])
            if body.utf8.count < length, !complete {
                self.receive(connection, buffer: buffer)
                return
            }
            let parts = head.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
            let method = parts.count > 0 ? String(parts[0]) : ""
            let target = parts.count > 1 ? String(parts[1]) : ""
            let path = (target.components(separatedBy: "?").first ?? target).lowercased()
            let query = target.contains("?") ? String(target.split(separator: "?", maxSplits: 1)[1]) : ""
            let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
            let (value, code) = self.lock.withLock { self.route(method: method, path: path, query: query, body: json) }
            let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
            var response = "HTTP/1.1 \(code) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
            response.append(String(decoding: data, as: UTF8.self))
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private func summary(_ chat: Chat) -> [String: Any] {
        var value: [String: Any] = ["id": chat.id, "title": chat.title, "projectName": chat.project, "updatedAt": Self.iso(chat.updated), "running": chat.running]
        if let archived = chat.archived { value["archivedAt"] = Self.iso(archived) }
        return value
    }

    private func full(_ chat: Chat) -> [String: Any] {
        var value: [String: Any] = ["id": chat.id, "ownerID": "fictional-owner", "title": chat.title, "projectName": chat.project,
                                    "createdAt": Self.iso(chat.updated), "updatedAt": Self.iso(chat.updated), "messages": chat.messages]
        if let archived = chat.archived { value["archivedAt"] = Self.iso(archived) }
        return value
    }

    private func message(_ role: String, _ text: String) -> [String: Any] {
        ["id": UUID().uuidString, "role": role, "text": text, "createdAt": Self.iso(Date()), "status": "complete"]
    }

    // Called with the lock held.
    private func route(method: String, path: String, query: String, body: [String: Any]) -> (Any, Int) {
        let segments = path.split(separator: "/").map(String.init)
        let id = segments.count > 2 && segments[1] == "conversations" ? segments[2] : ""
        let index = chats.firstIndex { $0.id.lowercased() == id }
        switch (method, segments.dropFirst().joined(separator: "/")) {
        case ("GET", "auth/me"):
            return (["user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "member"], 200)
        case ("GET", "conversations"):
            let archived = query.contains("archived=1")
            return (chats.filter { ($0.archived != nil) == archived }.sorted { $0.updated > $1.updated }.map(summary), 200)
        case ("POST", "conversations"):
            tally.created += 1
            let chat = Chat(id: UUID().uuidString.lowercased(), title: "New conversation", project: body["projectName"] as? String ?? "Personal", updated: Date())
            chats.append(chat)
            return (full(chat), 201)
        case ("GET", "workspace/archive"):
            return (["retentionDays": retention as Any? ?? NSNull(), "configured": configured], 200)
        case ("PUT", "workspace/archive"):
            configured = true
            retention = body["retentionDays"] as? Int
            return (["retentionDays": retention as Any? ?? NSNull(), "configured": true], 200)
        case ("GET", "workspace/digest"):
            let now = Date()
            return ([
                "enabled": true,
                "updatedAt": Self.iso(now),
                "projects": [
                    ["name": "Launch", "lastActive": Self.iso(now), "answers": 4, "lastTopic": "the spring email schedule",
                     "conversationID": chats[0].id, "conversationTitle": chats[0].title],
                    ["name": "Maloon", "lastActive": Self.iso(now.addingTimeInterval(-86_400)), "answers": 2],
                ],
                "openLoops": [
                    ["id": "aaaaaaaa-0000-4000-8000-000000000001", "text": "Send the new hero copy to Kim for approval", "createdAt": Self.iso(now.addingTimeInterval(-2 * 86_400)),
                     "conversationID": chats[2].id, "conversationTitle": chats[2].title],
                    ["id": "aaaaaaaa-0000-4000-8000-000000000002", "text": "Check search campaign results on Friday", "createdAt": Self.iso(now.addingTimeInterval(-3 * 86_400))],
                ],
                "decisions": [
                    ["id": "aaaaaaaa-0000-4000-8000-000000000003", "text": "Launch email goes out Tuesday mornings", "createdAt": Self.iso(now.addingTimeInterval(-86_400))],
                ],
            ], 200)
        case ("GET", "prompt-cards"):
            return ([
                ["id": "bbbbbbbb-0000-4000-8000-000000000001", "title": "Weekly jobs summary", "text": "Summarize this week’s cleaning jobs and flag anything unpaid.", "createdAt": Self.iso(Date())],
                ["id": "bbbbbbbb-0000-4000-8000-000000000002", "title": "Reply to a client", "text": "Draft a friendly reply to the newest client email in Gmail.", "createdAt": Self.iso(Date())],
            ], 200)
        default:
            break
        }
        guard let index else { return (["reason": "Unknown fixture route"], 404) }
        switch (method, segments.dropFirst(3).joined(separator: "/")) {
        case ("GET", ""):
            return (full(chats[index]), 200)
        case ("PATCH", ""):
            chats[index].title = body["title"] as? String ?? chats[index].title
            return (full(chats[index]), 200)
        case ("DELETE", ""):
            tally.deleted += 1
            chats.remove(at: index)
            return (["ok": true], 200)
        case ("POST", "archive"):
            chats[index].archived = Date()
            return (full(chats[index]), 200)
        case ("DELETE", "archive"):
            tally.restored += 1
            chats[index].archived = nil
            return (full(chats[index]), 200)
        case ("POST", "messages"):
            let text = body["text"] as? String ?? ""
            chats[index].messages = [message("user", text), message("assistant", "Here is this week's summary.")]
            if chats[index].title == "New conversation" { chats[index].title = String(text.prefix(72)) }
            chats[index].updated = Date()
            return (full(chats[index]), 202)
        default:
            return (["reason": "Unknown fixture route"], 404)
        }
    }
}

private enum FixtureError: Error {
    case timeout
    case noPort
}
