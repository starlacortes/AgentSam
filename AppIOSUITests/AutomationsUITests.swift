import XCTest
import Network

/// The Automations screen against a small fixture server: the list at a glance, a run's details,
/// Run now, Turn off, swipe to delete, making one from an idea, and the same screens in Spanish.
/// Screenshots are attached to the test results.
final class AutomationsUITests: XCTestCase {
    private var server: AutomationsFixtureServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try AutomationsFixtureServer()
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
    }

    func testListDetailRunNowAndTurnOff() throws {
        let app = launch()
        openAutomations(app)

        let row = app.buttons["automation.Morning briefing"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["An automatic run is waiting for your approval."].exists)
        XCTAssertTrue(app.buttons["automation.Bills from the bank"].exists)
        attachScreenshot(app, named: "en-1-list")

        row.tap()
        let run = app.buttons["automation.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Every weekday at 8:00 AM".replacingOccurrences(of: " AM", with: "\u{202F}AM")].exists
                      || app.staticTexts["Every weekday at 8:00 AM"].exists)
        attachScreenshot(app, named: "en-2-detail")

        run.tap()
        XCTAssertTrue(waitFor { self.server.runCount == 1 })
        XCTAssertTrue(app.staticTexts["Ada is working on it…"].waitForExistence(timeout: 10))

        let toggle = app.buttons["automation.switch"]
        toggle.tap()
        XCTAssertTrue(waitFor { self.server.switches == [false] })
        XCTAssertTrue(app.buttons["Turn on"].waitForExistence(timeout: 10))

        // A run's whole answer opens in place.
        let firstRun = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Two meetings")).firstMatch
        if firstRun.waitForExistence(timeout: 3) {
            firstRun.tap()
            XCTAssertTrue(app.staticTexts["Open this run in its chat"].waitForExistence(timeout: 5) || app.buttons["Open this run in its chat"].exists)
            attachScreenshot(app, named: "en-3-run-open")
        }
    }

    func testSwipeToDeleteAsksFirst() throws {
        let app = launch()
        openAutomations(app)
        let row = app.buttons["automation.Server health"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.buttons["automation.confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks first")
        XCTAssertEqual(server.deleted, 0)
        confirm.tap()
        XCTAssertTrue(waitFor { self.server.deleted == 1 })
        XCTAssertTrue(waitFor { !row.exists })
    }

    func testCreateFromAnIdea() throws {
        server.startEmpty = true
        let app = launch()
        openAutomations(app)
        let idea = app.buttons["automations.template.morning"]
        XCTAssertTrue(idea.waitForExistence(timeout: 10))
        attachScreenshot(app, named: "en-5-empty")
        idea.tap()

        let save = app.buttons["automationForm.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let summary = app.staticTexts["automationForm.summary"]
        XCTAssertTrue(summary.exists)
        attachScreenshot(app, named: "en-4-editor")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(waitFor { self.server.created.count == 1 })
        let body = try XCTUnwrap(server.created.first)
        XCTAssertEqual(body["when"] as? String, "time")
        XCTAssertEqual(body["at"] as? String, "08:00")
        XCTAssertEqual(body["days"] as? String, "mon,tue,wed,thu,fri")
        XCTAssertEqual(body["workspace"] as? String, "own")
        XCTAssertTrue(app.buttons["automation.Morning briefing"].waitForExistence(timeout: 10))
    }

    func testSpanishScreens() throws {
        let app = launch(arguments: ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"])
        openAutomations(app)
        XCTAssertTrue(app.buttons["automation.Morning briefing"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Una ejecución automática espera tu aprobación."].exists)
        attachScreenshot(app, named: "es-1-list")

        app.buttons["automation.Morning briefing"].tap()
        XCTAssertTrue(app.buttons["Ejecutar ahora"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["De lunes a viernes a las 8:00"].exists)
        attachScreenshot(app, named: "es-2-detail")

        app.buttons["automation.edit"].tap()
        XCTAssertTrue(app.buttons["automationForm.save"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Cuándo se ejecuta".uppercased()].exists || app.staticTexts["Cuándo se ejecuta"].exists)
        attachScreenshot(app, named: "es-3-editor")
    }

    // MARK: Helpers

    private func launch(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AdaResetConnection"] + arguments
        app.launch()
        connect(app)
        return app
    }

    private func openAutomations(_ app: XCUIApplication) {
        let button = app.buttons["conversations.automations"]
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        // A tap while the Save Password sheet is still closing can be lost, so tap again until the screen opens.
        for _ in 0..<3 where !app.buttons["automations.new"].exists {
            button.tap()
            _ = app.buttons["automations.new"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["automations.new"].waitForExistence(timeout: 5))
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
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
        dismissSavePasswordSheet()
    }

    private func dismissSavePasswordSheet() {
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
}

/// Serves fictional automations the way the Ada server does, and records what the app changed.
private final class AutomationsFixtureServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "AutomationsFixtureServer")
    private let lock = NSLock()
    private(set) var port = 0

    private var automations: [[String: Any]] = []
    private var runs = 0
    private var switchLog: [Bool] = []
    private var deletes = 0
    private var createdBodies: [[String: Any]] = []
    private var empty = false

    var startEmpty: Bool {
        get { lock.withLock { empty } }
        set { lock.withLock { empty = newValue; automations = newValue ? [] : Self.seed() } }
    }
    var runCount: Int { lock.withLock { runs } }
    var switches: [Bool] { lock.withLock { switchLog } }
    var deleted: Int { lock.withLock { deletes } }
    var created: [[String: Any]] { lock.withLock { createdBodies } }

    static let chatID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    static let morningID = "a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1"

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        automations = Self.seed()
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

    /// Reads until the headers and the whole body have arrived.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let separator = Data("\r\n\r\n".utf8)
            guard let headerEnd = buffer.range(of: separator) else {
                if done { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let length = head.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = buffer[headerEnd.upperBound...]
            if body.count < length, !done {
                self.receive(connection, buffer: buffer)
                return
            }
            let line = head.components(separatedBy: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            let method = parts.count > 0 ? String(parts[0]) : ""
            let path = parts.count > 1 ? String(parts[1]).lowercased() : ""
            let json = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:]
            self.respond(method: method, path: path, body: json, connection: connection)
        }
    }

    private func respond(method: String, path: String, body: [String: Any], connection: NWConnection) {
        let (value, code) = lock.withLock { route(method: method, path: path, body: body) }
        let data = value.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var response = "HTTP/1.1 \(code) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        response.append(String(decoding: data, as: UTF8.self))
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func route(method: String, path: String, body: [String: Any]) -> (Any?, Int) {
        let segments = path.split(separator: "/").map(String.init)
        let route = segments.joined(separator: "/")
        let id = segments.count > 2 && segments[1] == "automations" ? segments[2] : ""
        let action = segments.count > 3 ? segments[3] : ""
        switch (method, route) {
        case ("GET", "api/auth/me"):
            return (["user": NSNull(), "via": "apiToken", "name": "Simulator Person", "role": "member"], 200)
        case ("GET", "api/conversations"):
            return ([["id": Self.chatID, "title": "Bank and bills", "projectName": "Home", "updatedAt": Self.iso(-3_600), "running": false]], 200)
        case ("GET", "api/connectors"):
            return ([["id": "gmail", "configured": true]], 200)
        case ("GET", "api/automations"):
            return (automations, 200)
        case ("POST", "api/automations"):
            createdBodies.append(body)
            let made = Self.view(id: UUID().uuidString.lowercased(), name: body["name"] as? String ?? "Automation", prompt: body["prompt"] as? String ?? "",
                                 schedule: Self.timeSchedule(hour: 8, days: [1, 2, 3, 4, 5]), runs: [])
            automations.insert(made, at: 0)
            return (made, 201)
        default:
            break
        }
        guard !id.isEmpty, let index = index(id) else { return (["reason": "Unknown fixture route"], 404) }
        switch (method, action) {
        case ("GET", ""):
            return (automations[index], 200)
        case ("DELETE", ""):
            automations.remove(at: index)
            deletes += 1
            return (nil, 204)
        case ("POST", "run"):
            runs += 1
            change(index) { automation in
                var history = automation["runs"] as? [[String: Any]] ?? []
                history.insert(["id": UUID().uuidString, "reason": "manual", "status": "running", "startedAt": Self.iso(0), "files": []], at: 0)
                automation["runs"] = history
            }
            return (automations[index], 202)
        case ("POST", "switch"):
            let on = body["on"] as? Bool ?? true
            switchLog.append(on)
            change(index) { automation in
                if on { automation.removeValue(forKey: "offAt") } else { automation["offAt"] = Self.iso(0) }
            }
            return (automations[index], 200)
        default:
            return (["reason": "Unknown fixture route"], 404)
        }
    }

    private func index(_ id: String) -> Int? {
        automations.firstIndex { (($0["automation"] as? [String: Any])?["id"] as? String)?.lowercased() == id }
    }

    private func change(_ index: Int, _ edit: (inout [String: Any]) -> Void) {
        var view = automations[index]
        var automation = view["automation"] as? [String: Any] ?? [:]
        edit(&automation)
        view["automation"] = automation
        automations[index] = view
    }

    // MARK: Fictional data

    static func iso(_ offset: TimeInterval) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset))
    }

    static func timeSchedule(hour: Int, days: [Int], next: TimeInterval = 3 * 3_600) -> [String: Any] {
        ["prompt": "x", "intervalMinutes": 1440, "language": "en", "createdAt": iso(-86_400 * 20), "nextRunAt": iso(next),
         "at": ["hour": hour, "minute": 0, "weekdays": days]]
    }

    static func run(_ status: String, ago: TimeInterval, output: String?, reason: String = "schedule", note: String? = nil) -> [String: Any] {
        var run: [String: Any] = ["id": UUID().uuidString, "reason": reason, "status": status, "startedAt": iso(-ago), "finishedAt": iso(-ago + 70),
                                  "files": [], "chatID": chatID, "responseID": UUID().uuidString]
        if let output { run["output"] = output }
        if let note { run["note"] = note }
        return run
    }

    static func view(id: String, name: String, prompt: String, schedule: [String: Any]? = nil, trigger: [String: Any]? = nil,
                     workspace: String = "own", offAt: String? = nil, runs: [[String: Any]], pending: [[String: Any]] = [], chat: [String: Any]? = nil) -> [String: Any] {
        var automation: [String: Any] = ["id": id, "ownerID": "fictional-owner", "name": name, "prompt": prompt, "language": "en",
                                         "workspace": workspace, "projectName": "Personal", "createdAt": iso(-86_400 * 20),
                                         "updatedAt": iso(-86_400), "origin": "panel", "runs": runs]
        if let schedule { automation["schedule"] = schedule }
        if let trigger { automation["trigger"] = trigger }
        if let offAt { automation["offAt"] = offAt }
        if workspace == "chat" { automation["chatID"] = chatID }
        var view: [String: Any] = ["automation": automation, "pending": pending]
        if let chat { view["chat"] = chat }
        return view
    }

    static func seed() -> [[String: Any]] {
        let approval: [String: Any] = [
            "id": UUID().uuidString, "ownerID": "fictional-owner", "conversationID": chatID, "kind": "connectorWrite",
            "title": "Pay the electricity bill reminder", "detail": "Add a reminder to pay $84.20 on Friday to your calendar.",
            "toolName": "calendar_create_event", "arguments": [:], "status": "pending", "createdAt": iso(-1_200), "expiresAt": iso(86_400),
        ]
        var paused = timeSchedule(hour: 0, days: [])
        paused["at"] = nil
        paused["intervalMinutes"] = 60
        paused["pausedAt"] = iso(-1_800)
        paused["failures"] = 3
        return [
            view(id: morningID, name: "Morning briefing", prompt: "Look at my calendar and inbox for today and give me a short briefing: meetings, anything urgent, and what to prepare.",
                 schedule: timeSchedule(hour: 8, days: [1, 2, 3, 4, 5]),
                 runs: [run("complete", ago: 21 * 3_600, output: "## Today\n\nTwo meetings: design review at **10:00** and a call with the bank at **3:30**.\n\n- Prepare the Q1 numbers\n- Reply to Marta"),
                        run("complete", ago: 45 * 3_600, output: "A quiet day: one meeting at 11:00."),
                        run("skipped", ago: 69 * 3_600, output: nil, note: "Its chat was still busy with another reply.")]),
            view(id: "b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2", name: "Bills from the bank", prompt: "When a bill arrives, add a reminder before it's due.",
                 trigger: ["id": UUID().uuidString, "kind": "gmail", "query": "from:billing@bank.example", "prompt": "x", "language": "en", "createdAt": iso(-86_400 * 9)],
                 workspace: "chat", runs: [run("running", ago: 1_300, output: nil, reason: "trigger")], pending: [approval],
                 chat: ["id": chatID, "title": "Bank and bills", "projectName": "Home", "archived": false, "own": false]),
            view(id: "c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3", name: "Server health", prompt: "Check that the shop's website answers and tell me if it's down.",
                 schedule: paused, runs: [run("failed", ago: 1_900, output: nil, note: "The server restarted during this run."),
                                          run("failed", ago: 5_500, output: "The site did not answer within 30 seconds."),
                                          run("failed", ago: 9_100, output: "The site did not answer within 30 seconds.")]),
            view(id: "d4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4", name: "Weekly recap", prompt: "Summarize what I worked on this week and list open loops for next week.",
                 schedule: timeSchedule(hour: 17, days: [5], next: 4 * 86_400), offAt: iso(-86_400 * 2),
                 runs: [run("complete", ago: 86_400 * 3, output: "You closed 12 tasks this week.")]),
        ]
    }
}

private enum FixtureError: Error {
    case timeout
    case noPort
}
