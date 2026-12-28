import XCTest
@testable import AgentSamiOS

/// Automations: reading the server's JSON, plain-language schedules, the form's request body,
/// the endpoints the app calls, and the screen model's changes.
@MainActor
final class AutomationsTests: XCTestCase {
    static let morningID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    static let inboxID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    static let chatID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    static let runID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!

    static func automationJSON(
        id: UUID = morningID,
        name: String = "Morning digest",
        schedule: [String: Any]? = ["intervalMinutes": 1440, "nextRunAt": "2027-01-04T08:00:00Z", "createdAt": "2026-12-01T08:00:00Z", "prompt": "x", "language": "en", "at": ["hour": 8, "minute": 0, "weekdays": [1, 2, 3, 4, 5]]],
        trigger: [String: Any]? = nil,
        workspace: String = "own",
        chatID: UUID? = nil,
        offAt: String? = nil,
        runs: [[String: Any]] = [],
        pending: [[String: Any]] = [],
        chat: [String: Any]? = nil
    ) -> [String: Any] {
        var automation: [String: Any] = [
            "id": id.uuidString, "ownerID": "owner", "name": name, "prompt": "Summarize my inbox", "language": "en",
            "workspace": workspace, "projectName": "Personal", "createdAt": "2026-12-01T08:00:00Z",
            "updatedAt": "2026-12-01T08:00:00.123Z", "origin": "panel", "runs": runs,
        ]
        if let schedule { automation["schedule"] = schedule }
        if let trigger { automation["trigger"] = trigger }
        if let chatID { automation["chatID"] = chatID.uuidString }
        if let offAt { automation["offAt"] = offAt }
        var view: [String: Any] = ["automation": automation, "pending": pending]
        if let chat { view["chat"] = chat }
        return view
    }

    static func run(status: String, output: String? = "## Today\n\nTwo **meetings**.", id: UUID = runID) -> [String: Any] {
        var run: [String: Any] = ["id": id.uuidString, "reason": "schedule", "status": status, "startedAt": "2026-12-27T08:00:00Z", "files": []]
        if status != "running" { run["finishedAt"] = "2026-12-27T08:01:00Z" }
        if let output { run["output"] = output }
        return run
    }

    static func pendingAction() -> [String: Any] {
        ["id": UUID().uuidString, "ownerID": "owner", "conversationID": chatID.uuidString, "kind": "connectorWrite", "title": "Send an email",
         "detail": "To the team", "toolName": "gmail_send", "arguments": [:], "status": "pending",
         "createdAt": "2026-12-27T08:00:30Z", "expiresAt": "2099-01-01T00:00:00Z"]
    }

    static func data(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    static func entry(_ value: [String: Any]) throws -> AutomationEntry {
        try AdaAPIClient.decodeAutomations(data(value))
    }

    // MARK: Decoding and status

    func testDecodesTheServersListWithFractionalDates() throws {
        let list: [AutomationEntry] = try AdaAPIClient.decodeAutomations(Self.data([
            Self.automationJSON(runs: [Self.run(status: "complete")]),
            Self.automationJSON(id: Self.inboxID, name: "Inbox", schedule: nil, trigger: ["id": UUID().uuidString, "kind": "gmail", "query": "is:unread", "prompt": "x", "language": "en", "createdAt": "2026-12-01T08:00:00Z"], workspace: "chat", chatID: Self.chatID,
                                chat: ["id": Self.chatID.uuidString, "title": "Billing", "projectName": "Work", "archived": false, "own": false]),
        ]))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].automation.schedule?.at, ScheduleTime(hour: 8, minute: 0, weekdays: [1, 2, 3, 4, 5]))
        XCTAssertEqual(list[0].automation.runs.first?.status, .complete)
        XCTAssertEqual(list[1].automation.trigger?.kind, .gmail)
        XCTAssertEqual(list[1].chat?.title, "Billing")
        XCTAssertEqual(list[1].automation.workspace, .chat)
    }

    func testStateIsTheMostUrgentOne() throws {
        XCTAssertEqual(try Self.entry(Self.automationJSON()).state, .on)
        XCTAssertEqual(try Self.entry(Self.automationJSON(offAt: "2026-12-20T00:00:00Z")).state, .off)
        var paused = Self.automationJSON()
        var automation = paused["automation"] as! [String: Any]
        var schedule = automation["schedule"] as! [String: Any]
        schedule["pausedAt"] = "2026-12-20T00:00:00Z"
        schedule["failures"] = 3
        automation["schedule"] = schedule
        paused["automation"] = automation
        let pausedEntry = try Self.entry(paused)
        XCTAssertEqual(pausedEntry.state, .paused)
        XCTAssertNil(pausedEntry.automation.nextRunAt, "A paused automation has no next run")
        XCTAssertEqual(try Self.entry(Self.automationJSON(runs: [Self.run(status: "running", output: nil)])).state, .running)
        let waiting = try Self.entry(Self.automationJSON(chatID: Self.chatID, runs: [Self.run(status: "running", output: nil)], pending: [Self.pendingAction()]))
        XCTAssertEqual(waiting.state, .approval)
        XCTAssertEqual(waiting.waitingApprovals, 1)
    }

    func testListPutsWhatNeedsYouFirstThenSoonestRun() throws {
        let later = try Self.entry(Self.automationJSON(id: UUID(), name: "Later", schedule: ["intervalMinutes": 60, "nextRunAt": "2027-02-01T00:00:00Z"]))
        let sooner = try Self.entry(Self.automationJSON(id: UUID(), name: "Sooner", schedule: ["intervalMinutes": 60, "nextRunAt": "2027-01-01T00:00:00Z"]))
        let off = try Self.entry(Self.automationJSON(id: UUID(), name: "Off", offAt: "2026-12-20T00:00:00Z"))
        let manual = try Self.entry(Self.automationJSON(id: UUID(), name: "Manual", schedule: nil))
        let waiting = try Self.entry(Self.automationJSON(id: UUID(), name: "Waiting", chatID: Self.chatID, pending: [Self.pendingAction()]))
        let names = AutomationsModel.sort([off, later, manual, waiting, sooner]).map(\.automation.name)
        XCTAssertEqual(names, ["Waiting", "Sooner", "Later", "Manual", "Off"])
    }

    // MARK: Plain words

    private func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testSchedulesReadLikeASentence() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(normalized(AutomationWording.schedule(ScheduleTime(hour: 8, minute: 0, weekdays: [1, 2, 3, 4, 5]), locale: us)), "Every weekday at 8:00 AM")
        XCTAssertEqual(normalized(AutomationWording.schedule(ScheduleTime(hour: 7, minute: 30, weekdays: []), locale: us)), "Every day at 7:30 AM")
        XCTAssertEqual(normalized(AutomationWording.schedule(ScheduleTime(hour: 10, minute: 0, weekdays: [6, 7]), locale: us)), "Weekends at 10:00 AM")
        XCTAssertEqual(normalized(AutomationWording.schedule(ScheduleTime(hour: 9, minute: 0, weekdays: [1]), locale: us)), "Every Monday at 9:00 AM")
        XCTAssertEqual(normalized(AutomationWording.schedule(ScheduleTime(hour: 18, minute: 0, weekdays: [1, 3, 5]), locale: us)), "Mon, Wed, and Fri at 6:00 PM")
        XCTAssertEqual(AutomationWording.interval(60), "Every hour")
        XCTAssertEqual(AutomationWording.interval(1440), "Once a day")
    }

    func testTimesFollowTheLocale() {
        XCTAssertEqual(normalized(AutomationWording.time(hour: 17, minute: 5, locale: Locale(identifier: "es_ES"))), "17:05")
        XCTAssertEqual(AutomationWording.dayNames(locale: Locale(identifier: "es_ES")).first, "lunes")
        XCTAssertEqual(AutomationWording.dayInitials(locale: Locale(identifier: "en_US")), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func testWhenCoversTriggersAndManual() throws {
        let gmail = try Self.entry(Self.automationJSON(schedule: nil, trigger: ["id": UUID().uuidString, "kind": "gmail", "query": "from:bank"]))
        XCTAssertEqual(AutomationWording.when(gmail.automation), "When a new email matches “from:bank”")
        let hook = try Self.entry(Self.automationJSON(schedule: nil, trigger: ["id": UUID().uuidString, "kind": "webhook", "token": "abc"]))
        XCTAssertEqual(AutomationWording.when(hook.automation), "When its webhook is called")
        XCTAssertEqual(AutomationWording.when(try Self.entry(Self.automationJSON(schedule: nil)).automation), "Only when you run it")
    }

    func testPreviewDropsMarkdown() {
        XCTAssertEqual(AutomationWording.preview("## Today\n\nTwo **meetings** and a [link](https://example.com).\n```\ncode\n```"), "Today Two meetings and a link.")
        XCTAssertEqual(AutomationWording.preview(String(repeating: "a", count: 300), length: 10).count, 10)
    }

    // MARK: The form's body

    func testTimeDraftSendsClockAndDays() {
        var draft = AutomationDraft()
        draft.prompt = "  Brief me  "
        draft.when = .time
        draft.hour = 7
        draft.minute = 5
        draft.days = [5, 1, 3]
        let body = draft.body(language: .spanish, timeZone: "Europe/Madrid")
        XCTAssertEqual(body.prompt, "Brief me")
        XCTAssertEqual(body.when, "time")
        XCTAssertEqual(body.at, "07:05")
        XCTAssertEqual(body.days, "mon,wed,fri")
        XCTAssertNil(body.intervalMinutes)
        XCTAssertEqual(body.language, "es")
        XCTAssertEqual(body.workspace, "own")
        XCTAssertEqual(body.projectName, "Personal")
        XCTAssertEqual(body.timeZone, "Europe/Madrid")
        draft.days = []
        XCTAssertEqual(draft.body(language: .english).days, "every day")
        draft.days = Array(1...7)
        XCTAssertEqual(draft.body(language: .english).days, "every day")
    }

    func testChatDraftNeedsAChatAndSendsIt() {
        var draft = AutomationDraft()
        draft.prompt = "Watch the bills"
        draft.workspace = .chat
        XCTAssertFalse(draft.isReady)
        draft.chatID = Self.chatID
        XCTAssertTrue(draft.isReady)
        draft.when = .gmail
        XCTAssertFalse(draft.isReady, "A Gmail automation needs a search")
        draft.query = " from:bank "
        let body = draft.body(language: .english)
        XCTAssertEqual(body.query, "from:bank")
        XCTAssertEqual(body.chatID, Self.chatID)
        XCTAssertNil(body.projectName)
        XCTAssertNil(body.at)
        XCTAssertFalse(AutomationDraft().isReady, "An empty prompt can't be saved")
    }

    func testEditingStartsFromTheAutomation() throws {
        let draft = AutomationDraft(try Self.entry(Self.automationJSON()).automation)
        XCTAssertEqual(draft.when, .time)
        XCTAssertEqual(draft.hour, 8)
        XCTAssertEqual(draft.days, [1, 2, 3, 4, 5])
        XCTAssertEqual(draft.prompt, "Summarize my inbox")
        let interval = AutomationDraft(try Self.entry(Self.automationJSON(schedule: ["intervalMinutes": 360, "nextRunAt": "2027-01-01T00:00:00Z"])).automation)
        XCTAssertEqual(interval.when, .interval)
        XCTAssertEqual(interval.intervalMinutes, 360)
        let inChat = AutomationDraft(try Self.entry(Self.automationJSON(schedule: nil, workspace: "chat", chatID: Self.chatID)).automation)
        XCTAssertEqual(inChat.when, .manual)
        XCTAssertEqual(inChat.workspace, .chat)
        XCTAssertEqual(inChat.chatID, Self.chatID)
    }

    func testPresetsMatchAndApply() {
        var draft = AutomationDraft()
        let hourly = SchedulePreset.all.first { $0.id == "hourly" }!
        hourly.apply(&draft)
        XCTAssertEqual(draft.when, .interval)
        XCTAssertEqual(draft.intervalMinutes, 60)
        XCTAssertTrue(hourly.matches(draft))
        let weekdays = SchedulePreset.all.first { $0.id == "weekdays8" }!
        weekdays.apply(&draft)
        XCTAssertTrue(weekdays.matches(draft))
        XCTAssertFalse(hourly.matches(draft))
    }

    // MARK: Endpoints

    private func client(_ http: FakeHTTPClient) -> AdaAPIClient {
        AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "secret", httpClient: http)
    }

    func testCallsTheServersAutomationEndpoints() async throws {
        let http = FakeHTTPClient()
        let one = Self.data(Self.automationJSON())
        http.results = [
            .success(HTTPResponse(data: Self.data([Self.automationJSON()]), statusCode: 200)),
            .success(HTTPResponse(data: one, statusCode: 202)),
            .success(HTTPResponse(data: one, statusCode: 200)),
            .success(HTTPResponse(data: one, statusCode: 201)),
            .success(HTTPResponse(data: one, statusCode: 200)),
            .success(HTTPResponse(data: Data(), statusCode: 204)),
        ]
        let api = client(http)
        let id = Self.morningID
        _ = try await api.automations()
        _ = try await api.runAutomation(id: id)
        _ = try await api.switchAutomation(id: id, on: false)
        var draft = AutomationDraft()
        draft.prompt = "Hi"
        _ = try await api.createAutomation(draft.body(language: .english))
        _ = try await api.updateAutomation(id: id, draft.body(language: .english))
        try await api.deleteAutomation(id: id)

        let calls = http.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
        XCTAssertEqual(calls, [
            "GET /api/automations",
            "POST /api/automations/\(id.uuidString)/run",
            "POST /api/automations/\(id.uuidString)/switch",
            "POST /api/automations",
            "PATCH /api/automations/\(id.uuidString)",
            "DELETE /api/automations/\(id.uuidString)",
        ])
        let switchBody = try JSONSerialization.jsonObject(with: http.requests[2].httpBody ?? Data()) as? [String: Bool]
        XCTAssertEqual(switchBody, ["on": false])
        let created = try JSONSerialization.jsonObject(with: http.requests[3].httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(created?["when"] as? String, "time")
        XCTAssertEqual(created?["at"] as? String, "08:00")
        XCTAssertEqual(created?["days"] as? String, "mon,tue,wed,thu,fri")
        XCTAssertEqual(http.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer secret")
    }

    func testRunConflictShowsTheServersReason() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Self.data(["reason": "Ada is still working on this automation's chat."]), statusCode: 409))]
        let model = AutomationsModel(api: client(http))
        let ok = await model.runNow(Self.morningID)
        XCTAssertFalse(ok)
        XCTAssertEqual(model.errorMessage, "Ada is still working on this automation's chat.")
        XCTAssertEqual(model.failureCount, 1)
    }

    // MARK: Screen model

    func testModelRefreshRunSwitchAndDelete() async throws {
        let fake = FakeAutomationsAPI()
        fake.list = [try Self.entry(Self.automationJSON())]
        let model = AutomationsModel(api: fake)
        await model.refresh()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.entries.count, 1)

        fake.next = try Self.entry(Self.automationJSON(runs: [Self.run(status: "running", output: nil)]))
        let ran = await model.runNow(Self.morningID)
        XCTAssertTrue(ran)
        XCTAssertEqual(model.entry(id: Self.morningID)?.state, .running)

        fake.next = try Self.entry(Self.automationJSON(offAt: "2026-12-28T00:00:00Z"))
        let switched = await model.setOn(Self.morningID, false)
        XCTAssertTrue(switched)
        XCTAssertEqual(model.entry(id: Self.morningID)?.state, .off)
        XCTAssertEqual(fake.switches, [false])

        let removed = await model.delete(Self.morningID)
        XCTAssertTrue(removed)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(fake.deleted, [Self.morningID])
        XCTAssertEqual(model.successCount, 3)
    }

    func testSaveAddsANewAutomationAtTheTop() async throws {
        let fake = FakeAutomationsAPI()
        fake.list = [try Self.entry(Self.automationJSON())]
        let model = AutomationsModel(api: fake)
        await model.refresh()
        fake.next = try Self.entry(Self.automationJSON(id: Self.inboxID, name: "Inbox"))
        var draft = AutomationDraft()
        draft.prompt = "Inbox"
        let saved = await model.save(draft, editing: nil)
        XCTAssertEqual(saved?.id, Self.inboxID)
        XCTAssertEqual(model.entries.first?.id, Self.inboxID)
        XCTAssertEqual(fake.created.first?.prompt, "Inbox")
    }

    func testRevokedTokenSignsOut() async {
        let fake = FakeAutomationsAPI()
        fake.error = AdaAPIError.invalidCredentials
        var signedOut = false
        let model = AutomationsModel(api: fake, authenticationFailed: { signedOut = true })
        await model.refresh()
        XCTAssertTrue(signedOut)
        XCTAssertNil(model.errorMessage)
    }

    func testRefreshKeepsAWholeAnswerAlreadyRead() throws {
        let long = String(repeating: "word ", count: 200)
        let full = try Self.entry(Self.automationJSON(runs: [Self.run(status: "complete", output: long)]))
        let clipped = try Self.entry(Self.automationJSON(runs: [Self.run(status: "complete", output: String(long.prefix(600)) + "…")]))
        let merged = AutomationsModel.keepingFullOutputs([clipped], from: [full])
        XCTAssertEqual(merged.first?.automation.runs.first?.output, long)
    }
}

final class FakeAutomationsAPI: AdaAutomationsAPI {
    var list: [AutomationEntry] = []
    var next: AutomationEntry?
    var error: Error?
    private(set) var switches: [Bool] = []
    private(set) var deleted: [UUID] = []
    private(set) var created: [AutomationDraft.Body] = []

    private func reply() throws -> AutomationEntry {
        if let error { throw error }
        guard let next else { throw AdaAPIError.invalidResponse }
        return next
    }

    func automations() async throws -> [AutomationEntry] {
        if let error { throw error }
        return list
    }
    func automation(id: UUID) async throws -> AutomationEntry { try next ?? list.first { $0.id == id } ?? reply() }
    func createAutomation(_ body: AutomationDraft.Body) async throws -> AutomationEntry { created.append(body); return try reply() }
    func updateAutomation(id: UUID, _ body: AutomationDraft.Body) async throws -> AutomationEntry { try reply() }
    func switchAutomation(id: UUID, on: Bool) async throws -> AutomationEntry { switches.append(on); return try reply() }
    func runAutomation(id: UUID) async throws -> AutomationEntry { try reply() }
    func deleteAutomation(id: UUID) async throws {
        if let error { throw error }
        deleted.append(id)
    }
    func gmailConnected() async throws -> Bool { false }
    func automationChats() async throws -> [ConversationSummary] { [] }
}
