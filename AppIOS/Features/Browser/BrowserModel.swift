import Foundation
import Observation

/// Where the live picture is.
enum BrowserSessionPhase: Equatable {
    case closed
    case starting
    /// The browser runs, but this iPhone has no browser session for the live picture yet.
    case signIn
    case connecting
    case live
    case ended(String?)
}

/// Ada's browser for one chat: whether the person has one, the live window's state, who is in
/// control, approvals Ada is waiting on, and the sheet that rises when she starts browsing.
@MainActor
@Observable
final class BrowserModel {
    // Availability and the sheet
    private(set) var available = false
    var isPresented = false
    private(set) var phase: BrowserSessionPhase = .closed

    // The browser
    private(set) var drivable = true
    private(set) var control: BrowserControl = .ada
    private(set) var isChangingControl = false
    private(set) var isStopping = false
    private(set) var errorMessage: String?

    // What Ada is doing
    private(set) var activity: BrowserActivity = .none
    private(set) var approvals: [ActionRequest] = []
    private(set) var decidingAction = false
    /// Seconds left before the sheet folds away by itself, once Ada is done with it.
    private(set) var countdown: Int?

    // The one-time sign-in for the live picture
    var signInEmail = ""
    private(set) var signInError: String?
    private(set) var isSigningIn = false

    /// The person typing into the page while in control.
    var typedText = ""

    var autoOpenEnabled: Bool {
        didSet { defaults.set(!autoOpenEnabled, forKey: Self.autoOpenOffKey) }
    }

    let conversationID: UUID
    private let api: any AdaBrowserAPI
    private let actionsAPI: (any AdaActionsAPI)?
    private let defaults: UserDefaults
    private let sleep: @Sendable (Duration) async throws -> Void
    private let makeViewer: @MainActor () -> any BrowserViewing
    private(set) var viewer: (any BrowserViewing)?

    private var autoOpen = BrowserAutoOpen()
    private var session: BrowserSession?
    private var pollTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var isActive = false
    private var lastConversation: Conversation?

    static let autoOpenOffKey = "ada.browser.autoOpenOff"
    static let closeSeconds = 10

    init(
        conversationID: UUID,
        api: any AdaBrowserAPI,
        actionsAPI: (any AdaActionsAPI)? = nil,
        defaults: UserDefaults = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makeViewer: @escaping @MainActor () -> any BrowserViewing = { BrowserViewer() }
    ) {
        self.conversationID = conversationID
        self.api = api
        self.actionsAPI = actionsAPI
        self.defaults = defaults
        self.sleep = sleep
        self.makeViewer = makeViewer
        autoOpenEnabled = !defaults.bool(forKey: Self.autoOpenOffKey)
    }

    // MARK: What the screens show

    var approvalWaiting: Bool { approvals.contains(where: \.isWaiting) }

    var glance: BrowserGlance {
        BrowserGlance.make(
            phase: phase,
            control: control,
            drivable: drivable,
            activity: activity,
            approvalTitle: approvals.first(where: \.isWaiting)?.title,
            done: countdown != nil
        )
    }

    /// The person can click and type only while they are in control, or when Ada cannot drive at all.
    var personDrives: Bool { !drivable || control == .person }

    /// Shows the small strip at the top of the chat: Ada is browsing or waiting, and the sheet is down.
    var showsMiniStrip: Bool { available && !isPresented && (activity.replyID != nil || approvalWaiting) }

    // MARK: Lifecycle

    /// Asks once whether this person has a browser; the sheet and its button only appear when they do.
    func start() async {
        isActive = true
        do {
            available = try await api.browserAvailability().available
        } catch {
            available = false
        }
        if available { update(conversation: lastConversation) }
        schedulePolling()
        if signInEmail.isEmpty, available { signInEmail = await api.accountEmail() ?? "" }
    }

    func stop() {
        isActive = false
        pollTask?.cancel()
        pollTask = nil
    }

    /// Call whenever the conversation changes: it can open the sheet, or start the fold-away countdown.
    func update(conversation: Conversation?) {
        lastConversation = conversation
        let next = BrowserActivity(conversation: conversation)
        let replyChanged = next.replyID != activity.replyID
        activity = next
        if autoOpen.update(activity: next, available: available, enabled: autoOpenEnabled, isOpen: isPresented) == .open {
            present(byPerson: false)
        }
        if replyChanged { schedulePolling() }
        updateCountdown()
    }

    // MARK: The sheet

    /// Raises the sheet and starts the live window. Opening by hand keeps it up until the person closes it.
    func present(byPerson: Bool) {
        if byPerson { autoOpen.keepOpen() }
        isPresented = true
        openSession()
        schedulePolling()
        updateCountdown()
    }

    /// The sheet went down: hand control back if the person had it, so Ada is never locked out by accident.
    func sheetDismissed() {
        isPresented = false
        autoOpen.keepOpen()
        countdownTask?.cancel()
        countdownTask = nil
        countdown = nil
        openTask?.cancel()
        openTask = nil
        if drivable, control == .person {
            control = .ada
            let api = api
            Task { _ = try? await api.setBrowserControl(.ada) }
        }
        viewer?.disconnect()
        phase = .closed
        signInError = nil
        typedText = ""
    }

    func close() {
        guard isPresented else { return }
        sheetDismissed()
    }

    /// Keep open: the person wants the sheet to stay, so it no longer folds away by itself.
    func keepOpen() {
        autoOpen.keepOpen()
        updateCountdown()
    }

    func reconnect() {
        phase = .closed
        openSession()
    }

    // MARK: The live window

    private func openSession() {
        switch phase {
        case .closed, .ended: break
        default: return
        }
        errorMessage = nil
        phase = .starting
        openTask?.cancel()
        openTask = Task { [weak self] in await self?.runOpen() }
    }

    private func runOpen() async {
        do {
            let started = try await api.startBrowser()
            guard !Task.isCancelled, isPresented else { return }
            session = started
            drivable = started.drivable ?? false
            if let next = started.control { control = next }
            let viewer = ensureViewer()
            await viewer.load(serverURL: api.serverURL)
            guard !Task.isCancelled, isPresented else { return }
            if await viewer.hasSession() {
                await connect()
            } else {
                phase = .signIn
            }
        } catch is CancellationError {
            return
        } catch {
            guard isPresented else { return }
            phase = .ended(error.localizedDescription)
        }
    }

    private func ensureViewer() -> any BrowserViewing {
        if let viewer { return viewer }
        let made = makeViewer()
        made.onEvent = { [weak self] event in self?.viewerEvent(event) }
        viewer = made
        return made
    }

    private func connect() async {
        guard let session, let viewer else { return }
        phase = .connecting
        await viewer.connect(password: session.password, viewOnly: !personDrives)
    }

    private func viewerEvent(_ event: BrowserViewerEvent) {
        guard isPresented else { return }
        switch event {
        case .connected:
            phase = .live
        case .disconnected:
            if phase != .closed { phase = .ended(nil) }
        case .refused:
            phase = .ended(browserText("The browser refused the connection. Check the browser password on the server."))
        }
    }

    /// The one-time sign-in for the live picture, with the person's Ada password. The password is
    /// passed straight to the server's sign-in and not kept.
    func signIn(password: String) async {
        let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty, !isSigningIn, let viewer else { return }
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }
        if let problem = await viewer.signIn(email: email, password: password) {
            signInError = problem
            return
        }
        await connect()
    }

    /// Ends the live window's browser session on this iPhone, so the next watch asks for the password.
    func signOutOfLiveWindow() async {
        guard let viewer else { return }
        viewer.disconnect()
        await viewer.signOut()
        if isPresented { phase = .signIn }
    }

    // MARK: Control

    func setControl(_ next: BrowserControl) async {
        guard !isChangingControl else { return }
        // Taking over, pausing or handing back means the person is using the window: keep it open.
        autoOpen.keepOpen()
        isChangingControl = true
        errorMessage = nil
        defer { isChangingControl = false }
        do {
            control = try await api.setBrowserControl(next)
            viewer?.setViewOnly(!personDrives)
        } catch {
            errorMessage = error.localizedDescription
        }
        updateCountdown()
    }

    func eraseSignIns() async {
        guard !isChangingControl else { return }
        isChangingControl = true
        errorMessage = nil
        defer { isChangingControl = false }
        do {
            control = try await api.eraseBrowserSignIns()
            viewer?.setViewOnly(!personDrives)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopBrowser() async {
        guard !isStopping else { return }
        isStopping = true
        errorMessage = nil
        defer { isStopping = false }
        viewer?.disconnect()
        do {
            try await api.stopBrowser()
            sheetDismissed()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sendTyped() {
        guard personDrives, phase == .live else { return }
        viewer?.type(typedText)
        typedText = ""
    }

    func dismissError() { errorMessage = nil }

    // MARK: Approvals

    func decide(_ action: ActionRequest, approve: Bool) async {
        guard let actionsAPI, !decidingAction else { return }
        decidingAction = true
        defer { decidingAction = false }
        do {
            let all = try await actionsAPI.decide(actionID: action.id, approve: approve, conversationID: conversationID)
            approvals = Self.browserApprovals(all)
        } catch {
            errorMessage = error.localizedDescription
        }
        updateCountdown()
    }

    static func browserApprovals(_ all: [ActionRequest]) -> [ActionRequest] {
        all.filter { $0.kind == "browser" && $0.isWaiting }
    }

    // MARK: Polling and the countdown

    /// While Ada browses or the sheet is up, checks for browser approvals and who is in control.
    private func schedulePolling() {
        guard isActive, available, pollTask == nil, isPresented || activity.replyID != nil else { return }
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.pollOnce()
                guard self.isActive, self.available, self.isPresented || self.activity.replyID != nil || self.approvalWaiting else { break }
                do { try await self.sleep(.seconds(2)) } catch { break }
            }
            self?.pollTask = nil
        }
    }

    func pollOnce() async {
        if let actionsAPI, let all = try? await actionsAPI.actions(conversationID: conversationID) {
            approvals = Self.browserApprovals(all)
        }
        if isPresented, drivable, phase == .live || phase == .signIn, !isChangingControl,
           let current = try? await api.browserControl(), !isChangingControl {
            if current != control {
                control = current
                viewer?.setViewOnly(!personDrives)
            }
        }
        updateCountdown()
    }

    private func updateCountdown() {
        let done = isPresented && control != .person && autoOpen.isDone(activity: activity, approvalWaiting: approvalWaiting)
        if !done {
            countdownTask?.cancel()
            countdownTask = nil
            countdown = nil
            return
        }
        guard countdownTask == nil else { return }
        countdown = Self.closeSeconds
        countdownTask = Task { [weak self] in
            while let self, let left = self.countdown, left > 0 {
                do { try await self.sleep(.seconds(1)) } catch { return }
                guard !Task.isCancelled, self.countdown != nil else { return }
                self.countdown = left - 1
            }
            guard let self, !Task.isCancelled, self.countdown == 0 else { return }
            self.countdownTask = nil
            self.close()
        }
    }

    // MARK: Screenshots and previews

    /// Puts the model in a given state without a server, for screenshots.
    func showcase(
        phase: BrowserSessionPhase,
        control: BrowserControl = .ada,
        activity: BrowserActivity = .none,
        approvals: [ActionRequest] = [],
        countdown: Int? = nil,
        presented: Bool = true
    ) {
        available = true
        isPresented = presented
        self.phase = phase
        self.control = control
        self.activity = activity
        self.approvals = approvals
        self.countdown = countdown
        drivable = true
        if signInEmail.isEmpty { signInEmail = "star@example.com" }
    }
}
