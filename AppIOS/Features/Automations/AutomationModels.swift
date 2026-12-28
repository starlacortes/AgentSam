import Foundation

/// Work Ada does without being asked: a prompt, when it runs, and where it runs.
/// Mirrors the server's `Automation` as `GET /api/automations` sends it.
struct Automation: Decodable, Identifiable, Equatable, Sendable {
    enum Workspace: String, Decodable, Sendable {
        /// A chat only this automation uses, hidden from the chat list.
        case own
        /// One of the person's chats.
        case chat
    }

    var id: UUID
    var name: String
    var prompt: String
    var language: String
    var schedule: AutomationSchedule?
    var trigger: AutomationTrigger?
    var workspace: Workspace
    var chatID: UUID?
    var projectName: String
    var timeZone: String?
    var createdAt: Date
    var updatedAt: Date
    /// Set while the person has it turned off. Run now still works.
    var offAt: Date?
    var origin: String?
    /// Newest first.
    var runs: [AutomationRun]

    private enum CodingKeys: String, CodingKey {
        case id, name, prompt, language, schedule, trigger, workspace, chatID, projectName, timeZone, createdAt, updatedAt, offAt, origin, runs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        prompt = try c.decode(String.self, forKey: .prompt)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        schedule = try c.decodeIfPresent(AutomationSchedule.self, forKey: .schedule)
        trigger = try c.decodeIfPresent(AutomationTrigger.self, forKey: .trigger)
        workspace = (try? c.decodeIfPresent(Workspace.self, forKey: .workspace)) ?? .own
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? "Personal"
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        offAt = try c.decodeIfPresent(Date.self, forKey: .offAt)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        runs = try c.decodeIfPresent([AutomationRun].self, forKey: .runs) ?? []
    }

    var isOff: Bool { offAt != nil }
    /// Paused by the server after failed runs in a row.
    var isPaused: Bool { schedule?.pausedAt != nil || trigger?.pausedAt != nil }
    var failures: Int { schedule?.failures ?? trigger?.failures ?? 3 }
    var isRunning: Bool { runs.first?.status == .running }
    /// The run that last ended, for the list's "last result".
    var lastFinishedRun: AutomationRun? { runs.first { $0.status != .running } }

    /// The next scheduled run, when it is on and has a schedule.
    var nextRunAt: Date? {
        guard let schedule, !isOff, schedule.pausedAt == nil else { return nil }
        return schedule.nextRunAt
    }
}

/// A recurring prompt: every `intervalMinutes`, or at a local time on chosen days.
struct AutomationSchedule: Decodable, Equatable, Sendable {
    var intervalMinutes: Int
    var nextRunAt: Date
    var lastRunAt: Date?
    var at: ScheduleTime?
    var failures: Int?
    var pausedAt: Date?
    var pauseReason: String?
}

/// "Weekdays at 08:00": a 24-hour time on ISO weekdays (1 = Monday … 7 = Sunday; empty = every day).
struct ScheduleTime: Codable, Equatable, Hashable, Sendable {
    var hour: Int
    var minute: Int
    var weekdays: [Int]
}

/// Something outside that starts a run: a new email matching a search, or a call to a private address.
struct AutomationTrigger: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case gmail, webhook }

    var id: UUID
    var kind: Kind
    var query: String?
    /// The webhook's secret. Anyone with the address can start a run.
    var token: String?
    var lastFiredAt: Date?
    var failures: Int?
    var pausedAt: Date?
    var pauseReason: String?
}

/// One run of an automation, with Ada's answer.
struct AutomationRun: Decodable, Identifiable, Equatable, Sendable {
    enum Reason: String, Decodable, Sendable { case manual, schedule, trigger }
    enum Status: String, Decodable, Sendable { case running, complete, failed, skipped }

    var id: UUID
    var reason: Reason
    var status: Status
    var startedAt: Date
    var finishedAt: Date?
    var chatID: UUID?
    var responseID: UUID?
    /// Shortened to about 600 characters in the list; whole when one automation is fetched.
    var output: String?
    var files: [String]
    var event: String?
    var note: String?

    private enum CodingKeys: String, CodingKey { case id, reason, status, startedAt, finishedAt, chatID, responseID, output, files, event, note }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        reason = (try? c.decode(Reason.self, forKey: .reason)) ?? .manual
        status = (try? c.decode(Status.self, forKey: .status)) ?? .complete
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        responseID = try c.decodeIfPresent(UUID.self, forKey: .responseID)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        event = try c.decodeIfPresent(String.self, forKey: .event)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// True when the list sent a shortened answer and opening the run should fetch the whole one.
    var isClipped: Bool { output?.hasSuffix("…") == true }
}

/// The chat an automation runs in.
struct AutomationChatRef: Decodable, Equatable, Sendable {
    var id: UUID
    var title: String
    var projectName: String
    var archived: Bool
    /// True for a chat only this automation uses.
    var own: Bool
}

/// One automation as the server shows it: settings and history, its chat, and approval cards its runs wait on.
struct AutomationEntry: Decodable, Identifiable, Equatable, Sendable {
    var automation: Automation
    var chat: AutomationChatRef?
    var pending: [ActionRequest]

    var id: UUID { automation.id }

    private enum CodingKeys: String, CodingKey { case automation, chat, pending }

    init(automation: Automation, chat: AutomationChatRef? = nil, pending: [ActionRequest] = []) {
        self.automation = automation
        self.chat = chat
        self.pending = pending
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        automation = try c.decode(Automation.self, forKey: .automation)
        chat = try c.decodeIfPresent(AutomationChatRef.self, forKey: .chat)
        pending = (try? c.decodeIfPresent([ActionRequest].self, forKey: .pending)) ?? []
    }

    /// The one status an automation shows, most urgent first, like the web's chip.
    var state: AutomationState {
        if pending.contains(where: \.isWaiting) { return .approval }
        if automation.isRunning { return .running }
        if automation.isPaused { return .paused }
        if automation.isOff { return .off }
        return .on
    }

    var waitingApprovals: Int { pending.filter(\.isWaiting).count }
}

enum AutomationState: String, Sendable {
    case approval, running, paused, off, on
}

/// What the create and edit form sends. `when` is manual, interval, time, gmail or webhook.
struct AutomationDraft: Encodable, Equatable, Sendable {
    enum When: String, Encodable, CaseIterable, Sendable { case manual, interval, time, gmail, webhook }
    enum Workspace: String, Encodable, Sendable { case own, chat }

    static let intervals = [15, 30, 60, 360, 720, 1440]
    static let weekdays = [1, 2, 3, 4, 5]
    static let weekends = [6, 7]

    var name = ""
    var prompt = ""
    var when: When = .time
    var intervalMinutes = 60
    var hour = 8
    var minute = 0
    /// ISO weekdays; empty means every day.
    var days: [Int] = AutomationDraft.weekdays
    var query = ""
    var workspace: Workspace = .own
    var chatID: UUID?
    var projectName = "Personal"

    init() {}

    /// Starts from an automation, for editing.
    init(_ automation: Automation) {
        name = automation.name
        prompt = automation.prompt
        workspace = automation.workspace == .chat ? .chat : .own
        chatID = automation.workspace == .chat ? automation.chatID : nil
        projectName = automation.projectName
        if let schedule = automation.schedule {
            if let at = schedule.at {
                when = .time
                hour = at.hour
                minute = at.minute
                days = at.weekdays
            } else {
                when = .interval
                intervalMinutes = schedule.intervalMinutes
            }
        } else if let trigger = automation.trigger {
            when = trigger.kind == .gmail ? .gmail : .webhook
            query = trigger.query ?? ""
        } else {
            when = .manual
        }
    }

    var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isReady: Bool {
        guard !trimmedPrompt.isEmpty, trimmedPrompt.count <= 4_000 else { return false }
        if when == .gmail, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if workspace == .chat, chatID == nil { return false }
        return true
    }

    /// The time as the server reads it: 24-hour "HH:MM".
    var clock: String { String(format: "%02d:%02d", hour, minute) }

    /// Days as the server reads them: "every day", or "mon,wed,fri".
    var daysParam: String {
        let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        let sorted = Array(Set(days)).sorted().filter { (1...7).contains($0) }
        return sorted.isEmpty || sorted.count == 7 ? "every day" : sorted.map { names[$0 - 1] }.joined(separator: ",")
    }

    /// The body for `POST /api/automations` or `PATCH /api/automations/:id`, as the web form sends it.
    struct Body: Encodable, Equatable {
        var name: String
        var prompt: String
        var language: String
        var when: String
        var intervalMinutes: Int?
        var at: String?
        var days: String?
        var query: String?
        var workspace: String
        var chatID: UUID?
        var projectName: String?
        var timeZone: String
    }

    func body(language: AppLanguage, timeZone: String = TimeZone.current.identifier) -> Body {
        Body(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: trimmedPrompt,
            language: language.rawValue,
            when: when.rawValue,
            intervalMinutes: when == .interval ? intervalMinutes : nil,
            at: when == .time ? clock : nil,
            days: when == .time ? daysParam : nil,
            query: when == .gmail ? query.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            workspace: workspace.rawValue,
            chatID: workspace == .chat ? chatID : nil,
            projectName: workspace == .own ? projectName : nil,
            timeZone: timeZone
        )
    }

    /// The schedule this draft describes, for the plain-language summary.
    var scheduleTime: ScheduleTime { ScheduleTime(hour: hour, minute: minute, weekdays: days.count == 7 ? [] : Array(Set(days)).sorted()) }
}
