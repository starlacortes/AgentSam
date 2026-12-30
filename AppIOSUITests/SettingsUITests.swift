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
        app.buttons["connections.row.gmail"].tap()
        XCTAssertTrue(app.staticTexts["Send email"].waitForExistence(timeout: 5))
        attachScreenshot(app, named: "settings-5-gmail")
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
    var extraRoutes: ((String, String, [String: Any]) -> (Any, Int)?)?

    var savedToken: String? { lock.withLock { token } }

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
