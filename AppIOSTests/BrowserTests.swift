import XCTest
@testable import AgentSamiOS

/// Ada's browser on iPhone: reading what she is doing, the glance strip, opening and folding away,
/// the live window's sign-in, control, approvals, the API and the Spanish catalog.
@MainActor
final class BrowserTests: XCTestCase {
    // MARK: Reading the conversation

    func testSiteComesFromAdaStepsAndDropsWWWAndFileNames() {
        XCTAssertEqual(BrowserActivity.site(in: "Opening github.com in my browser"), "github.com")
        XCTAssertEqual(BrowserActivity.site(in: "Opening https://www.Example.co.uk/path?q=1 in my browser"), "example.co.uk")
        XCTAssertEqual(BrowserActivity.site(in: "Abriendo mail.google.com en mi navegador"), "mail.google.com")
        XCTAssertNil(BrowserActivity.site(in: "Reading report.pdf"))
        XCTAssertNil(BrowserActivity.site(in: "Scrolling down the page"))
        XCTAssertEqual(BrowserActivity.site(in: "Saving notes.md, then opening news.ycombinator.com"), "news.ycombinator.com")
    }

    func testActivityFindsTheRunningReplyThatUsedTheBrowser() throws {
        let fixture = BrowserFixture()
        let browsing = try fixture.conversation(status: "running", usedBrowser: true, steps: [("Thinking", "done"), ("Opening github.com in my browser", "done"), ("Scrolling down the page", "working")])
        let activity = BrowserActivity(conversation: browsing)
        XCTAssertEqual(activity.replyID, fixture.replyID)
        XCTAssertEqual(activity.step, "Scrolling down the page")
        XCTAssertEqual(activity.site, "github.com", "The site stays known after later steps that name none")

        XCTAssertNil(BrowserActivity(conversation: try fixture.conversation(status: "running", usedBrowser: false)).replyID)
        XCTAssertNil(BrowserActivity(conversation: try fixture.conversation(status: "complete", usedBrowser: true)).replyID)
        XCTAssertFalse(try fixture.conversation(status: "complete", usedBrowser: nil).messages[1].usedBrowser, "Older servers send no usedBrowser")
    }

    // MARK: The glance

    func testGlancePutsApprovalFirstThenControlThenActivity() {
        let busy = BrowserActivity(replyID: UUID(), step: "Opening github.com in my browser", site: "github.com")
        func glance(_ phase: BrowserSessionPhase = .live, _ control: BrowserControl = .ada, drivable: Bool = true, activity: BrowserActivity = busy, approval: String? = nil, done: Bool = false) -> BrowserGlance {
            BrowserGlance.make(phase: phase, control: control, drivable: drivable, activity: activity, approvalTitle: approval, done: done)
        }
        XCTAssertEqual(glance(approval: "Sign in to github.com").kind, .approval)
        XCTAssertEqual(glance(approval: "Sign in to github.com").detail, "Sign in to github.com")
        XCTAssertEqual(glance(.live, .person).kind, .person)
        XCTAssertEqual(glance(.live, .paused).kind, .paused)
        XCTAssertEqual(glance().kind, .adaWorking)
        XCTAssertEqual(glance().detail, "Opening github.com in my browser")
        XCTAssertEqual(glance().site, "github.com")
        XCTAssertEqual(glance(activity: .none, done: true).kind, .done)
        XCTAssertEqual(glance(activity: .none).kind, .adaReady)
        XCTAssertEqual(glance(.starting).kind, .starting)
        XCTAssertEqual(glance(.ended(nil)).kind, .disconnected)
        XCTAssertEqual(glance(.signIn, activity: .none).kind, .signIn)
        XCTAssertEqual(glance(.signIn).kind, .adaWorking, "While Ada works, the strip says so even before the sign-in")
        XCTAssertEqual(glance(drivable: false, activity: .none).kind, .person, "A window Ada can't drive is the person's")
    }

    func testEveryGlanceHasAnIconAndWordsNotJustColor() {
        let kinds: [BrowserGlance.Kind] = [.starting, .signIn, .adaWorking, .adaReady, .paused, .person, .approval, .done, .disconnected]
        XCTAssertEqual(Set(kinds.map { BrowserGlance(kind: $0, title: "x").symbol }).count, kinds.count, "Each state has its own icon")
        let glance = BrowserGlance(kind: .adaWorking, title: "Ada is browsing", detail: "Opening github.com in my browser", site: "github.com")
        let expected = [browserText("Ada’s browser"), "Ada is browsing", "Opening github.com in my browser", browserText("Site: \("github.com")")].joined(separator: ". ")
        XCTAssertEqual(glance.accessibilityText, expected)
    }

    // MARK: Opening by itself and folding away

    func testAutoOpenOncePerReplyAndOnlyWhenOn() {
        var auto = BrowserAutoOpen()
        let reply = UUID()
        let busy = BrowserActivity(replyID: reply)
        XCTAssertEqual(auto.update(activity: busy, available: false, enabled: true, isOpen: false), .none, "No browser, no sheet")
        XCTAssertEqual(auto.update(activity: busy, available: true, enabled: true, isOpen: false), .open)
        XCTAssertEqual(auto.update(activity: busy, available: true, enabled: true, isOpen: false), .none, "Only once per reply")
        XCTAssertFalse(auto.isDone(activity: busy, approvalWaiting: false))
        XCTAssertTrue(auto.isDone(activity: .none, approvalWaiting: false))
        XCTAssertFalse(auto.isDone(activity: .none, approvalWaiting: true), "An approval keeps it up")
        auto.keepOpen()
        XCTAssertFalse(auto.isDone(activity: .none, approvalWaiting: false), "Kept open by the person")

        var off = BrowserAutoOpen()
        XCTAssertEqual(off.update(activity: BrowserActivity(replyID: UUID()), available: true, enabled: false, isOpen: false), .none)
    }

    func testSheetRisesWhenAdaBrowsesAndFoldsAwayAfterTheCountdown() async throws {
        let fixture = BrowserFixture()
        let api = FakeBrowserAPI()
        let viewer = FakeBrowserViewer(session: true)
        let model = fixture.model(api: api, viewer: viewer)
        await model.start()
        model.update(conversation: try fixture.conversation(status: "running", usedBrowser: true, steps: [("Opening github.com in my browser", "working")]))
        XCTAssertTrue(model.isPresented, "The sheet rises by itself")
        try await waitUntil { model.phase == .connecting }
        viewer.onEvent?(.connected)
        XCTAssertEqual(model.phase, .live)
        XCTAssertEqual(viewer.connects, [.init(password: "vnc-secret", viewOnly: true)], "Watching only while Ada drives")
        XCTAssertEqual(model.glance.kind, .adaWorking)
        XCTAssertEqual(model.glance.site, "github.com")

        model.update(conversation: try fixture.conversation(status: "complete", usedBrowser: true))
        try await waitUntil { !model.isPresented }
        XCTAssertEqual(model.phase, .closed)
        XCTAssertNil(model.countdown)
    }

    func testKeepOpenStopsTheCountdownAndAutoOpenCanBeTurnedOff() async throws {
        let fixture = BrowserFixture()
        let model = fixture.model(api: FakeBrowserAPI(), viewer: FakeBrowserViewer(session: true), sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        await model.start()
        model.update(conversation: try fixture.conversation(status: "running", usedBrowser: true))
        model.update(conversation: try fixture.conversation(status: "complete", usedBrowser: true))
        XCTAssertEqual(model.countdown, BrowserModel.closeSeconds)
        XCTAssertEqual(model.glance.kind, .done)
        model.keepOpen()
        XCTAssertNil(model.countdown)
        XCTAssertTrue(model.isPresented)
        model.close()

        model.autoOpenEnabled = false
        XCTAssertTrue(fixture.defaults.bool(forKey: BrowserModel.autoOpenOffKey))
        model.update(conversation: try fixture.conversation(status: "running", usedBrowser: true, replyID: UUID()))
        XCTAssertFalse(model.isPresented)
        XCTAssertTrue(model.showsMiniStrip, "With the sheet down, the strip at the top of the chat shows Ada browsing")
    }

    // MARK: The live window

    func testFirstWatchAsksForASignInThenConnects() async throws {
        let fixture = BrowserFixture()
        let viewer = FakeBrowserViewer(session: false)
        let model = fixture.model(api: FakeBrowserAPI(), viewer: viewer)
        await model.start()
        XCTAssertEqual(model.signInEmail, "star@example.com", "The email is filled in")
        model.present(byPerson: true)
        try await waitUntil { model.phase == .signIn }
        XCTAssertEqual(viewer.loadedURL, URL(string: "https://ada.example.com")!, "The viewer page is one of the server's own pages")
        XCTAssertTrue(viewer.connects.isEmpty)

        viewer.signInProblem = "Email or password is incorrect"
        await model.signIn(password: "wrong")
        XCTAssertEqual(model.signInError, "Email or password is incorrect")
        XCTAssertEqual(model.phase, .signIn)

        viewer.signInProblem = nil
        await model.signIn(password: "right")
        XCTAssertNil(model.signInError)
        XCTAssertEqual(viewer.signIns.map(\.email), ["star@example.com", "star@example.com"])
        XCTAssertEqual(model.phase, .connecting)
        XCTAssertEqual(viewer.connects.count, 1)
        viewer.onEvent?(.refused)
        guard case .ended(let message) = model.phase else { return XCTFail("Expected ended") }
        XCTAssertNotNil(message)
    }

    func testStartFailureShowsReconnect() async throws {
        let fixture = BrowserFixture()
        let api = FakeBrowserAPI()
        api.startError = AdaAPIError.server(status: 502, message: "The workstation did not answer.")
        let model = fixture.model(api: api, viewer: FakeBrowserViewer(session: true))
        await model.start()
        model.present(byPerson: true)
        try await waitUntil { if case .ended = model.phase { true } else { false } }
        XCTAssertEqual(model.phase, .ended("The workstation did not answer."))
        XCTAssertEqual(model.glance.kind, .disconnected)

        api.startError = nil
        model.reconnect()
        try await waitUntil { model.phase == .connecting }
    }

    // MARK: Control

    func testTakeOverMakesThePictureTouchableAndClosingHandsBack() async throws {
        let fixture = BrowserFixture()
        let api = FakeBrowserAPI()
        let viewer = FakeBrowserViewer(session: true)
        let model = fixture.model(api: api, viewer: viewer)
        await model.start()
        model.present(byPerson: true)
        try await waitUntil { model.phase == .connecting }
        viewer.onEvent?(.connected)

        await model.setControl(.person)
        XCTAssertEqual(model.control, .person)
        XCTAssertEqual(viewer.viewOnly.last, false)
        XCTAssertTrue(model.personDrives)
        XCTAssertEqual(model.glance.kind, .person)

        model.typedText = "hello"
        model.sendTyped()
        model.sendTyped()
        XCTAssertEqual(viewer.typed, ["hello", ""], "Sending with nothing typed presses Enter")

        model.close()
        try await waitUntil { api.controls.last == .ada }
        XCTAssertEqual(api.controls, [.person, .ada], "Closing while in control hands the browser back")
        XCTAssertEqual(model.control, .ada)
    }

    func testPauseResumeEraseAndStop() async throws {
        let fixture = BrowserFixture()
        let api = FakeBrowserAPI()
        let model = fixture.model(api: api, viewer: FakeBrowserViewer(session: true))
        await model.start()
        model.present(byPerson: true)
        try await waitUntil { model.phase == .connecting }
        await model.setControl(.paused)
        XCTAssertEqual(model.glance.kind, .paused)
        await model.setControl(.ada)
        await model.eraseSignIns()
        XCTAssertEqual(api.erases, 1)
        await model.stopBrowser()
        XCTAssertEqual(api.stops, 1)
        XCTAssertFalse(model.isPresented)

        api.controlError = AdaAPIError.server(status: 502, message: "The browser did not answer.")
        await model.setControl(.person)
        XCTAssertEqual(model.errorMessage, "The browser did not answer.")
        XCTAssertEqual(model.control, .ada)
    }

    // MARK: Approvals

    func testOnlyBrowserApprovalsShowAndDecideOnce() async throws {
        let fixture = BrowserFixture()
        let api = FakeBrowserAPI()
        let actions = FakeBrowserActions(conversationID: fixture.conversationID)
        let model = fixture.model(api: api, viewer: FakeBrowserViewer(session: true), actions: actions)
        await model.start()
        await model.pollOnce()
        XCTAssertEqual(model.approvals.map(\.title), ["Sign in to github.com"], "Other kinds stay in the chat")
        XCTAssertTrue(model.approvalWaiting)
        XCTAssertEqual(model.glance.kind, .approval)
        XCTAssertTrue(model.showsMiniStrip, "A waiting approval shows the strip even with the sheet down")

        await model.decide(model.approvals[0], approve: true)
        XCTAssertEqual(actions.decisions, [true])
        XCTAssertTrue(model.approvals.isEmpty)
    }

    // MARK: API

    func testAPIUsesTheTokenRoutesAndDecodes() async throws {
        let http = FakeHTTPClient()
        func ok(_ json: String) -> Result<HTTPResponse, Error> { .success(HTTPResponse(data: Data(json.utf8), statusCode: 200)) }
        http.results = [
            ok(#"{"available":true,"state":"stopped","idleMinutes":15,"drivable":true}"#),
            ok(#"{"state":"running","password":"pw","drivable":true,"control":"ada"}"#),
            ok(#"{"control":"person"}"#),
            ok(#"{"control":"paused"}"#),
            ok(#"{"control":"ada"}"#),
            ok(#"{"available":true,"state":"stopped"}"#),
        ]
        let client = AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "unit-test-secret", httpClient: http)
        let availability = try await client.browserAvailability()
        XCTAssertTrue(availability.available)
        XCTAssertEqual(availability.idleMinutes, 15)
        let session = try await client.startBrowser()
        XCTAssertEqual(session, BrowserSession(state: "running", password: "pw", drivable: true, control: .ada))
        let person = try await client.setBrowserControl(.person)
        XCTAssertEqual(person, .person)
        let paused = try await client.browserControl()
        XCTAssertEqual(paused, .paused)
        let erased = try await client.eraseBrowserSignIns()
        XCTAssertEqual(erased, .ada)
        try await client.stopBrowser()

        XCTAssertEqual(http.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }, [
            "GET /api/browser", "POST /api/browser/start", "POST /api/browser/control", "GET /api/browser/control", "POST /api/browser/erase", "POST /api/browser/stop",
        ])
        XCTAssertEqual(http.requests[2].httpBody.flatMap { String(data: $0, encoding: .utf8) }, #"{"control":"person"}"#)
        XCTAssertTrue(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer unit-test-secret" })
        XCTAssertEqual(client.serverURL, URL(string: "https://ada.example.com")!)
    }

    func testViewerPageInlinesNoVNCAndTheViewer() throws {
        let page = BrowserViewer.page()
        XCTAssertTrue(page.contains("window.RFB"), "noVNC is bundled with the app")
        XCTAssertTrue(page.contains("window.adaViewer"))
        XCTAssertTrue(page.contains("/api/browser/live"))
        XCTAssertEqual(page.components(separatedBy: "</script>").count - 1, 2, "Nothing inside the scripts closes them early")
        XCTAssertFalse(page.contains("Bearer"), "The page never carries the app token")
    }

    // MARK: Spanish

    func testBrowserCatalogHasSpanishForEveryString() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppIOS/Resources/Browser.xcstrings")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 50)
        let placeholders = try NSRegularExpression(pattern: "%(lld|ld|d|@)")
        func specifiers(_ text: String) -> [String] {
            placeholders.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
        }
        for (key, entry) in strings {
            let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any]
            let value = ((localizations?["es"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            let spanish = try XCTUnwrap(value, "No Spanish for \"\(key)\"")
            XCTAssertFalse(spanish.isEmpty)
            XCTAssertEqual(specifiers(spanish), specifiers(key), "Placeholders differ for \"\(key)\"")
        }
        // Every string the browser screens use is in the catalog.
        let folder = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Features/Browser")
        let sources = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let call = try NSRegularExpression(pattern: #"browserText\("((?:[^"\\]|\\\([^)]*\)\)?)*)"\)"#)
        for source in sources {
            let text = try String(contentsOf: source, encoding: .utf8)
            for match in call.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                var key = (text as NSString).substring(with: match.range(at: 1))
                key = key.replacingOccurrences(of: #"\\\(max\(seconds, 0\)\)"#, with: "%lld", options: .regularExpression)
                key = key.replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression)
                XCTAssertNotNil(strings[key], "\(source.lastPathComponent): \"\(key)\" is not in Browser.xcstrings")
            }
        }
    }

    func testBuiltAppCarriesTheBrowserSpanish() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanish.localizedString(forKey: "Take over", value: nil, table: "Browser"), "Tomar el control")
        XCTAssertEqual(spanish.localizedString(forKey: "Ada is browsing", value: nil, table: "Browser"), "Ada está navegando")
    }

    // MARK: Helpers

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("Timed out waiting", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
struct BrowserFixture {
    let conversationID = UUID()
    let replyID = UUID()
    let userMessageID = UUID()
    let defaults: UserDefaults = {
        let name = "BrowserTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }()

    func model(api: FakeBrowserAPI, viewer: FakeBrowserViewer, actions: FakeBrowserActions? = nil, sleep: (@Sendable (Duration) async throws -> Void)? = nil) -> BrowserModel {
        BrowserModel(
            conversationID: conversationID,
            api: api,
            actionsAPI: actions,
            defaults: defaults,
            sleep: sleep ?? { _ in await Task.yield() },
            makeViewer: { viewer }
        )
    }

    func conversation(status: String, usedBrowser: Bool?, steps: [(String, String)] = [], replyID: UUID? = nil) throws -> Conversation {
        var reply: [String: Any] = [
            "id": (replyID ?? self.replyID).uuidString, "role": "assistant", "text": "", "createdAt": "2026-12-28T03:00:01Z", "status": status,
            "steps": steps.map { ["id": UUID().uuidString, "label": $0.0, "state": $0.1, "startedAt": "2026-12-28T03:00:01Z"] },
        ]
        if let usedBrowser { reply["usedBrowser"] = usedBrowser }
        let json: [String: Any] = [
            "id": conversationID.uuidString, "ownerID": "owner", "title": "Browsing", "projectName": "Personal",
            "createdAt": "2026-12-28T03:00:00Z", "updatedAt": "2026-12-28T03:00:01Z",
            "messages": [["id": userMessageID.uuidString, "role": "user", "text": "Check my GitHub notifications", "createdAt": "2026-12-28T03:00:00Z", "status": "complete"], reply],
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Conversation.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

final class FakeBrowserAPI: AdaBrowserAPI {
    var serverURL = URL(string: "https://ada.example.com")!
    var available = true
    var control: BrowserControl = .ada
    var startError: Error?
    var controlError: Error?
    private(set) var controls: [BrowserControl] = []
    private(set) var stops = 0
    private(set) var erases = 0

    func browserAvailability() async throws -> BrowserAvailability { BrowserAvailability(available: available, state: "stopped", idleMinutes: 15, drivable: true) }
    func startBrowser() async throws -> BrowserSession {
        if let startError { throw startError }
        return BrowserSession(state: "running", password: "vnc-secret", drivable: true, control: control)
    }
    func stopBrowser() async throws { stops += 1 }
    func browserControl() async throws -> BrowserControl { control }
    func setBrowserControl(_ control: BrowserControl) async throws -> BrowserControl {
        if let controlError { throw controlError }
        controls.append(control)
        self.control = control
        return control
    }
    func eraseBrowserSignIns() async throws -> BrowserControl { erases += 1; return .ada }
    func accountEmail() async -> String? { "star@example.com" }
}

@MainActor
final class FakeBrowserViewer: BrowserViewing {
    struct Connect: Equatable { var password: String; var viewOnly: Bool }

    var onEvent: ((BrowserViewerEvent) -> Void)?
    var session: Bool
    var signInProblem: String?
    private(set) var loadedURL: URL?
    private(set) var signIns: [(email: String, password: String)] = []
    private(set) var connects: [Connect] = []
    private(set) var viewOnly: [Bool] = []
    private(set) var typed: [String] = []
    private(set) var disconnects = 0

    init(session: Bool) { self.session = session }

    func load(serverURL: URL) async { loadedURL = serverURL }
    func hasSession() async -> Bool { session }
    func signIn(email: String, password: String) async -> String? {
        signIns.append((email, password))
        if signInProblem == nil { session = true }
        return signInProblem
    }
    func signOut() async { session = false }
    func connect(password: String, viewOnly: Bool) async { connects.append(Connect(password: password, viewOnly: viewOnly)) }
    func setViewOnly(_ viewOnly: Bool) { self.viewOnly.append(viewOnly) }
    func type(_ text: String) { typed.append(text) }
    func disconnect() { disconnects += 1 }
}

final class FakeBrowserActions: AdaActionsAPI {
    let conversationID: UUID
    private(set) var decisions: [Bool] = []
    private var decided = false
    let browserAction: ActionRequest
    let mailAction: ActionRequest

    init(conversationID: UUID) {
        self.conversationID = conversationID
        browserAction = ActionRequest(id: UUID(), conversationID: conversationID, kind: "browser", title: "Sign in to github.com",
                                      detail: "Press “Sign in” on github.com/login.", toolName: "browser_click", status: .pending,
                                      createdAt: Date(), expiresAt: Date().addingTimeInterval(900), result: nil, automatic: nil)
        mailAction = ActionRequest(id: UUID(), conversationID: conversationID, kind: "connectorWrite", title: "Send email",
                                   detail: "", toolName: "gmail_send", status: .pending,
                                   createdAt: Date(), expiresAt: Date().addingTimeInterval(900), result: nil, automatic: nil)
    }

    func actions(conversationID: UUID) async throws -> [ActionRequest] { decided ? [mailAction] : [browserAction, mailAction] }
    func decide(actionID: UUID, approve: Bool, conversationID: UUID) async throws -> [ActionRequest] {
        decisions.append(approve)
        decided = true
        return [mailAction]
    }
}

/// Signs the real viewer page in to a local Ada server and opens the live socket. Skipped unless
/// ADA_BROWSER_LIVE_URL, ADA_BROWSER_LIVE_EMAIL and ADA_BROWSER_LIVE_PASSWORD name a local test server
/// and its test account (pass them with the TEST_RUNNER_ prefix to xcodebuild).
@MainActor
final class BrowserLiveServerTests: XCTestCase {
    func testViewerSignsInWithASessionAndRunsNoVNC() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["ADA_BROWSER_LIVE_URL"], let url = URL(string: raw),
              let email = env["ADA_BROWSER_LIVE_EMAIL"], let password = env["ADA_BROWSER_LIVE_PASSWORD"] else {
            throw XCTSkip("Set ADA_BROWSER_LIVE_URL, _EMAIL and _PASSWORD to try a local server.")
        }
        let viewer = BrowserViewer()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 260)
        let host = UIViewController()
        viewer.webView.frame = window.bounds
        host.view.addSubview(viewer.webView)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        await viewer.load(serverURL: url)
        try await Task.sleep(for: .milliseconds(500))
        let rfb = try await viewer.webView.evaluateJavaScript("typeof window.RFB") as? String
        XCTAssertEqual(rfb, "function", "noVNC runs in the web view")
        await viewer.signOut()
        let before = await viewer.hasSession()
        XCTAssertFalse(before)
        let wrong = await viewer.signIn(email: email, password: password + "-wrong")
        XCTAssertNotNil(wrong)
        let problem = await viewer.signIn(email: email, password: password)
        XCTAssertNil(problem)
        let after = await viewer.hasSession()
        XCTAssertTrue(after, "The session cookie is kept and sent from the viewer page")

        var events: [BrowserViewerEvent] = []
        viewer.onEvent = { events.append($0) }
        await viewer.connect(password: "not-a-real-display", viewOnly: true)
        let deadline = Date().addingTimeInterval(10)
        while !events.contains(.disconnected), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(events.contains(.disconnected), "A server with no browser ends the socket")
        await viewer.signOut()
    }
}
