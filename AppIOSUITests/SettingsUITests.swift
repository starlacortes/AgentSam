import XCTest
import Network

/// Settings against a fixture server, signed in as an admin. Each test attaches screenshots for
/// design review (names start with "settings-").
final class SettingsUITests: XCTestCase {
    private var server: SettingsFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try SettingsFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testConnectionsListDetailAndTokenSave() throws {
        let app = launch()
        openSettings(app)
        attachScreenshot(app, named: "settings-1-home")

        app.buttons["settings.connections"].tap()
        XCTAssertTrue(app.buttons["connections.row.github"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["connections.row.gmail"].exists)
        attachScreenshot(app, named: "settings-2-connections")

        app.buttons["connections.row.github"].tap()
        XCTAssertTrue(app.switches["connector.enabled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GitHub writes"].exists)
        attachScreenshot(app, named: "settings-3-github")

        let token = app.secureTextFields["connector.token"]
        token.tap()
        token.typeText("fictional-token")
        app.buttons["connector.saveToken"].tap()
        XCTAssertTrue(app.staticTexts["Token saved."].waitForExistence(timeout: 5))
        XCTAssertEqual(server.savedToken, "fictional-token")
        attachScreenshot(app, named: "settings-4-token-saved")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 5))
        // Let the pop finish, or the tap can land mid-animation and be lost.
        Thread.sleep(forTimeInterval: 1)
        app.buttons["connections.row.gmail"].tap()
        XCTAssertTrue(app.staticTexts["Send email"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "settings-5-gmail")
    }

    func testSkillsAndSpecialists() throws {
        let app = launch()
        openSettings(app)
        app.buttons["settings.skills"].tap()
        XCTAssertTrue(app.buttons["skills.row"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["helpers.row"].firstMatch.exists)
        attachScreenshot(app, named: "settings-6-skills")

        app.buttons["skills.row"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Pull the numbers from the sales sheet"].waitForExistence(timeout: 5))
        app.buttons["skill.share"].tap()
        for index in 0..<4 { app.switches["skill.check.\(index)"].switches.firstMatch.tap() }
        attachScreenshot(app, named: "settings-7-skill-share")
        // The form is long; bring the confirm button on screen before tapping it.
        let confirm = app.buttons["skill.confirmShare"]
        for _ in 0..<4 where !(confirm.exists && confirm.isHittable) { app.swipeUp() }
        confirm.tap()
        let stop = app.buttons["Stop sharing"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertEqual(server.sharedSkill, "weekly-report")
        attachScreenshot(app, named: "settings-8-skill-shared")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["helpers.row"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Find two independent sources for every claim."].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "settings-9-specialist")
    }

    func testMemoryRememberAndForget() throws {
        let app = launch()
        openSettings(app)
        app.buttons["settings.memory"].tap()
        XCTAssertTrue(app.staticTexts["My dog is called Luna."].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "settings-10-memory")

        let field = app.textFields["memory.newFact"]
        field.tap()
        field.typeText("I work from Madrid.")
        app.buttons["memory.remember"].tap()
        XCTAssertTrue(app.staticTexts["I work from Madrid."].waitForExistence(timeout: 5))

        let forget = app.textFields["memory.forgetField"]
        forget.tap()
        forget.typeText("Luna")
        app.buttons["memory.forget"].tap()
        XCTAssertTrue(app.staticTexts["memory.forgetNote"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["My dog is called Luna."].exists)
        attachScreenshot(app, named: "settings-11-memory-forgot")
    }

    func testSettingsFollowSpanish() throws {
        let app = launch(language: "es")
        openSettings(app)
        XCTAssertTrue(app.staticTexts["Conexiones"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "settings-es-1-home")
        app.buttons["settings.connections"].tap()
        XCTAssertTrue(app.staticTexts["Dale a Ada acceso a los servicios que elijas."].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "settings-es-2-connections")
        app.buttons["connections.row.github"].tap()
        XCTAssertTrue(app.switches["connector.enabled"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "settings-es-3-github")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["settings.skills"].tap()
        XCTAssertTrue(app.staticTexts["Rutinas que Ada ha aprendido y los especialistas que llama para parte de un trabajo."].waitForExistence(timeout: 10))
        attachScreenshot(app, named: "settings-es-4-skills")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["settings.memory"].tap()
        XCTAssertTrue(app.staticTexts["Recordado a petición".uppercased()].waitForExistence(timeout: 10) || app.staticTexts["Recordado a petición"].exists)
        attachScreenshot(app, named: "settings-es-5-memory")
    }

    // MARK: Helpers

    func openSettings(_ app: XCUIApplication) {
        let account = app.buttons["conversations.account"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        let settings = app.buttons["conversations.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
    }

    func launch(language: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AdaResetConnection", "-AdaResetReadState"]
        if let language {
            app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "es" ? "es_ES" : "en_US"]
        }
        app.launch()
        connect(app)
        return app
    }

    func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func connect(_ app: XCUIApplication) {
        let serverField = app.textFields["connection.serverURL"]
        XCTAssertTrue(serverField.waitForExistence(timeout: 30))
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

    /// The Save Password sheet can show inside the app itself, and up to several seconds after Connect.
    private func dismissSavePasswordSheet(_ app: XCUIApplication, timeout: TimeInterval = 12) {
        let services = [app] + ["com.apple.SafariViewService", "com.apple.springboard"].map(XCUIApplication.init(bundleIdentifier:))
        let deadline = Date().addingTimeInterval(timeout)
        var dismissed = false
        while Date() < deadline {
            let shown = services.flatMap { service in ["Not Now", "Ahora no"].map { service.buttons[$0] } }.filter(\.exists)
            if shown.isEmpty {
                if dismissed { return }
            } else {
                shown.first?.tap()
                dismissed = true
            }
            usleep(250_000)
        }
    }
}

/// A tiny Ada server with fictional connections, skills, specialists and memory that keeps what the app changes.
final class SettingsFixtureServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "SettingsFixtureServer")
    private let lock = NSLock()
    private(set) var port = 0
    private var token: String?
    private var connectors: [[String: Any]]
    private var shared: String?
    private var skillShared = false
    private var pins: [[String: Any]] = [["id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "text": "My dog is called Luna.", "createdAt": "2026-12-20T10:00:00Z", "origin": "ada"]]

    private func memoryState() -> [String: Any] {
        ["enabled": true, "markdown": "- Prefers short answers.\n- Works on the spring launch.", "sources": [], "compactionCount": 3, "pendingEntries": 0, "pinned": pins]
    }
    var extraRoutes: ((String, String, [String: Any]) -> (Any, Int)?)?

    var savedToken: String? { lock.withLock { token } }
    var sharedSkill: String? { lock.withLock { shared } }

    private func skills() -> [[String: Any]] {
        func skill(_ general: Bool) -> [String: Any] {
            ["id": "weekly-report", "name": "Weekly sales report", "whenToUse": "When you ask for the weekly sales report.",
             "procedure": ["Pull the numbers from the sales sheet", "Compare with last week", "Write a five-line summary"],
             "origin": "ada", "enabled": true, "updatedAt": "2026-12-22T10:00:00Z", "general": general, "sharedCopy": !general && skillShared]
        }
        return [["id": "builtin-research", "name": "Research", "whenToUse": "Research.", "procedure": [], "origin": "builtIn", "enabled": true,
                 "updatedAt": "2026-12-01T10:00:00Z", "general": true, "sharedCopy": false], skill(false)] + (skillShared ? [skill(true)] : [])
    }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let off: [String: Any] = ["sendEmail": false, "createDraft": true, "dnsWrite": false, "githubWrite": false, "adsWrite": false]
        connectors = [
            ["id": "gmail", "name": "Gmail", "detail": "Search, read, draft, and optionally send email through your Gmail account.", "enabled": true, "configured": true, "oauthAvailable": true, "permissions": off],
            ["id": "googleads", "name": "Google Ads", "detail": "Query your Google Ads accounts and, with your approval, change campaigns.", "enabled": true, "configured": false, "oauthAvailable": true, "permissions": off],
            ["id": "github", "name": "GitHub", "detail": "Read repositories, issues and pull requests.", "enabled": true, "configured": false, "oauthAvailable": false, "permissions": off],
            ["id": "web", "name": "Web", "detail": "Search the web and read pages.", "enabled": true, "configured": true, "oauthAvailable": false, "permissions": off],
        ]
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
        guard ready.wait(timeout: .now() + 3) == .success else { throw SettingsFixtureError.timeout }
        if let startupError { throw startupError }
        guard let port = listener.port?.rawValue else { throw SettingsFixtureError.noPort }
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
            let path = target.components(separatedBy: "?").first ?? target
            let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
            let (value, code) = self.lock.withLock { self.route(method: method, path: path, body: json) }
            let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
            var response = "HTTP/1.1 \(code) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
            response.append(String(decoding: data, as: UTF8.self))
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    // Called with the lock held.
    private func route(method: String, path: String, body: [String: Any]) -> (Any, Int) {
        let route = path.split(separator: "/").dropFirst().joined(separator: "/")
        if let extra = extraRoutes?(method, route, body) { return extra }
        switch (method, route) {
        case ("GET", "auth/me"):
            return (["user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "admin"], 200)
        case ("GET", "conversations"):
            return ([], 200)
        case ("GET", "skills"):
            return (skills(), 200)
        case ("POST", "skills/weekly-report/share"):
            shared = "weekly-report"
            skillShared = body["general"] as? Bool ?? false
            return (skills(), 200)
        case ("GET", "workspace/memory"):
            return (memoryState(), 200)
        case ("POST", "workspace/memory/pinned"):
            pins.append(["id": UUID().uuidString, "text": body["text"] as? String ?? "", "createdAt": "2026-12-30T10:00:00Z", "origin": "person"])
            return (memoryState(), 201)
        case ("POST", "workspace/memory/forget"):
            let about = (body["about"] as? String ?? "").lowercased()
            let before = pins.count
            pins.removeAll { ($0["text"] as? String ?? "").lowercased().contains(about) }
            return (["result": ["pinnedRemoved": before - pins.count, "summaryLinesRemoved": 0, "pendingRemoved": 0, "indexRemoved": 0], "memory": memoryState()], 200)
        case ("GET", "workspace/coverage"):
            return ([["id": UUID().uuidString, "topic": "Spring launch venues", "facts": "Shortlisted three.", "keywords": [], "conversationID": UUID().uuidString,
                      "conversationTitle": "Plan the spring launch", "messageID": UUID().uuidString, "createdAt": "2026-12-28T10:00:00Z"]], 200)
        case ("GET", "helpers"):
            return ([["id": "research", "function": "research", "name": "researchAda", "role": "Find two independent sources for every claim.",
                      "groups": ["read", "browser"], "version": 2, "reason": "Reports cited one source.",
                      "createdAt": "2026-12-10T10:00:00Z", "updatedAt": "2026-12-21T10:00:00Z", "history": []]], 200)
        case ("GET", "connectors"):
            return (connectors, 200)
        case ("POST", "connectors/github/token"):
            token = body["key"] as? String
            if let index = connectors.firstIndex(where: { $0["id"] as? String == "github" }) { connectors[index]["configured"] = true }
            return (["ok": true, "detail": "Stored"], 200)
        default:
            break
        }
        if method == "GET", route.hasPrefix("connectors/"), let found = connectors.first(where: { "connectors/\($0["id"] as? String ?? "")" == route }) {
            return (found, 200)
        }
        return (["reason": "Unknown fixture route"], 404)
    }
}

enum SettingsFixtureError: Error {
    case timeout
    case noPort
}
