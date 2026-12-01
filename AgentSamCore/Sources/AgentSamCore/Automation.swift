import Foundation

/// One run of an automation: why it started, how it ended, and what Ada answered. The panel
/// reads this instead of the chat transcript.
public struct AutomationRun: Codable, Identifiable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// The person pressed "Run now".
        case manual
        /// Its schedule came due.
        case schedule
        /// Its trigger fired (new matching email, a webhook call).
        case trigger
    }

    public enum Status: String, Codable, Sendable {
        case running
        case complete
        case failed
        /// It came due while its chat was still busy with another reply, so it did not run.
        case skipped
    }

    /// Answers are stored up to this many characters; the whole reply stays in the chat.
    public static let maxOutput = 20_000

    public var id: UUID
    public var reason: Reason
    public var status: Status
    public var startedAt: Date
    public var finishedAt: Date?
    /// The chat the run happened in, and Ada's reply there.
    public var chatID: UUID?
    public var responseID: UUID?
    /// Ada's answer, clipped to `maxOutput`.
    public var output: String?
    /// Files Ada wrote during the run (in the run's chat workspace).
    public var files: [String]
    /// For a trigger run: a short line about what happened.
    public var event: String?
    /// Why a run was skipped or failed before it started.
    public var note: String?

    public init(id: UUID = UUID(), reason: Reason, status: Status = .running, startedAt: Date = Date(), finishedAt: Date? = nil, chatID: UUID? = nil, responseID: UUID? = nil, output: String? = nil, files: [String] = [], event: String? = nil, note: String? = nil) {
        self.id = id
        self.reason = reason
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.chatID = chatID
        self.responseID = responseID
        self.output = output
        self.files = files
        self.event = event
        self.note = note
    }

    enum CodingKeys: String, CodingKey { case id, reason, status, startedAt, finishedAt, chatID, responseID, output, files, event, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        reason = try c.decode(Reason.self, forKey: .reason)
        status = try c.decode(Status.self, forKey: .status)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        responseID = try c.decodeIfPresent(UUID.self, forKey: .responseID)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        event = try c.decodeIfPresent(String.self, forKey: .event)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// Work Ada does without being asked, owned by one person and independent of any one chat: a
/// prompt, and when it runs (a schedule, a trigger, or only when the person runs it). Each run is
/// sent into the automation's chat as a message flagged `scheduled`, and Ada answers it with her
/// normal tools, so a write still asks on the normal approval card.
///
/// Where it runs (its execution context):
/// - `own`: a chat only this automation uses, created on its first run and hidden from the chat
///   list. Its files stay between runs. It sees the project's shared files and the person's memory.
/// - `chat`: an existing chat of the person's, with that chat's messages and files, the project's
///   shared files and the person's memory. Automations Ada sets up from a chat run there.
public struct Automation: Codable, Identifiable, Hashable, Sendable {
    public enum Workspace: String, Codable, Sendable, CaseIterable {
        case own
        case chat
    }

    public enum Origin: String, Codable, Sendable {
        /// Made on the Automations page.
        case panel
        /// Made by Ada's chat tools (`chat_schedule_run`, `chat_trigger_add`).
        case chat
        /// Moved from a chat's old schedule or trigger.
        case migrated
    }

    public static let maxPerOwner = 40
    /// Runs kept in history, newest first.
    public static let maxRuns = 30
    /// Triggers Ada can add from one chat.
    public static let maxTriggersPerChat = ConversationTrigger.maxPerConversation
    public static let maxNameLength = 80

    public var id: UUID
    public var ownerID: String
    public var name: String
    public var prompt: String
    /// The language Ada answers in (`en` or `es`).
    public var language: String
    /// At most one of `schedule` and `trigger` is set. With neither, it runs only when asked.
    public var schedule: ConversationSchedule?
    public var trigger: ConversationTrigger?
    public var workspace: Workspace
    /// The chat its runs go to. For `own`, nil until the first run makes one.
    public var chatID: UUID?
    /// The project whose shared files it sees (for `own`; a `chat` automation uses its chat's project).
    public var projectName: String
    /// The person's IANA time zone, for set-time schedules.
    public var timeZone: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// Set while the person has it turned off. It still runs when they press "Run now".
    public var offAt: Date?
    public var origin: Origin
    /// For a migrated automation: what it came from, so moving old chats over happens once.
    public var legacyKey: String?
    /// Newest first, at most `maxRuns`.
    public var runs: [AutomationRun]

    public init(id: UUID = UUID(), ownerID: String, name: String, prompt: String, language: String = "en", schedule: ConversationSchedule? = nil, trigger: ConversationTrigger? = nil, workspace: Workspace = .own, chatID: UUID? = nil, projectName: String = "Personal", timeZone: String? = nil, createdAt: Date = Date(), offAt: Date? = nil, origin: Origin = .panel, legacyKey: String? = nil, runs: [AutomationRun] = []) {
        self.id = id
        self.ownerID = ownerID
        self.name = Self.cleanName(name, fallback: prompt)
        self.prompt = prompt
        self.language = language.lowercased().hasPrefix("es") ? "es" : "en"
        self.schedule = schedule
        self.trigger = trigger
        self.workspace = workspace
        self.chatID = chatID
        self.projectName = projectName
        self.timeZone = timeZone
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.offAt = offAt
        self.origin = origin
        self.legacyKey = legacyKey
        self.runs = runs
    }

    enum CodingKeys: String, CodingKey { case id, ownerID, name, prompt, language, schedule, trigger, workspace, chatID, projectName, timeZone, createdAt, updatedAt, offAt, origin, legacyKey, runs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        ownerID = try c.decode(String.self, forKey: .ownerID)
        name = try c.decode(String.self, forKey: .name)
        prompt = try c.decode(String.self, forKey: .prompt)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        schedule = try c.decodeIfPresent(ConversationSchedule.self, forKey: .schedule)
        trigger = try c.decodeIfPresent(ConversationTrigger.self, forKey: .trigger)
        workspace = try c.decodeIfPresent(Workspace.self, forKey: .workspace) ?? .own
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? "Personal"
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        offAt = try c.decodeIfPresent(Date.self, forKey: .offAt)
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin) ?? .panel
        legacyKey = try c.decodeIfPresent(String.self, forKey: .legacyKey)
        runs = try c.decodeIfPresent([AutomationRun].self, forKey: .runs) ?? []
    }

    /// A short name: the given one, or the start of the prompt.
    public static func cleanName(_ name: String, fallback: String) -> String {
        let squash = { (text: String) in text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        let given = squash(name)
        if !given.isEmpty { return String(given.prefix(maxNameLength)) }
        let prompt = squash(fallback)
        guard prompt.count > 60 else { return prompt.isEmpty ? "Automation" : prompt }
        return String(prompt.prefix(57)) + "…"
    }

    public var zone: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "UTC")! }

    public var isOff: Bool { offAt != nil }

    /// Paused by the platform after failed runs in a row.
    public var isPaused: Bool { schedule?.isPaused == true || trigger?.isPaused == true }

    public var pauseReason: String? { schedule?.pauseReason ?? trigger?.pauseReason }

    public var isRunning: Bool { runs.first?.status == .running }

    /// "hourly", "weekdays at 08:00", "when a new email matches …", "only when you run it".
    public var whenLabel: String {
        if let schedule { return schedule.intervalLabel }
        if let trigger { return trigger.label }
        return "only when you run it"
    }

    /// Clears a failure pause and turns it back on. A schedule whose time passed while it was off
    /// waits for its next time instead of running at once.
    public mutating func resume(now: Date = Date()) {
        offAt = nil
        if var schedule {
            schedule.pausedAt = nil
            schedule.pauseReason = nil
            schedule.failures = nil
            if schedule.nextRunAt <= now { schedule.nextRunAt = schedule.next(after: now, in: zone) }
            self.schedule = schedule
        }
        trigger?.resume()
    }

    /// Adds a run at the top of the history, dropping the oldest past `maxRuns`.
    mutating func record(_ run: AutomationRun) {
        runs.removeAll { $0.id == run.id }
        runs.insert(run, at: 0)
        if runs.count > Self.maxRuns { runs = Array(runs.prefix(Self.maxRuns)) }
    }

    /// One line for Ada's workspace data.
    public var contextLine: String {
        var line = "\(id.uuidString.prefix(8)) — \(name): runs \(whenLabel); prompt: \(prompt)"
        if isOff { line += " [TURNED OFF by the user]" }
        if let pauseReason { line += " [PAUSED: \(pauseReason)]" }
        return line
    }
}

public enum AutomationError: Error, Equatable, Sendable {
    case invalid(String)
    case tooMany
    case notFound

    public var message: String {
        switch self {
        case .invalid(let reason): reason
        case .tooMany: "You already have \(Automation.maxPerOwner) automations. Delete one first."
        case .notFound: "Automation not found."
        }
    }
}

/// Every person's automations, one JSON file each under `automations/`. All reads and writes are
/// scoped to the owner, except the scheduler's scans and the webhook lookup by secret token.
public actor AutomationStore {
    public nonisolated let root: URL
    private nonisolated var directory: URL { root.appendingPathComponent("automations", isDirectory: true) }
    private var cache: [UUID: Automation]?

    public init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func loaded() -> [UUID: Automation] {
        if let cache { return cache }
        var found: [UUID: Automation] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let automation = try? Self.decoder.decode(Automation.self, from: data) else { continue }
            found[automation.id] = automation
        }
        cache = found
        return found
    }

    private func save(_ automation: Automation) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.encoder.encode(automation).write(to: directory.appendingPathComponent("\(automation.id.uuidString).json"), options: .atomic)
        } catch {
            throw AutomationError.invalid("The automation could not be saved. Check the server data directory.")
        }
        var all = loaded()
        all[automation.id] = automation
        cache = all
    }

    // MARK: Owner's view

    /// The owner's automations, newest first.
    public func list(ownerID: String) -> [Automation] {
        loaded().values.filter { $0.ownerID == ownerID }.sorted { $0.createdAt > $1.createdAt }
    }

    public func get(id: UUID, ownerID: String) -> Automation? {
        guard let automation = loaded()[id], automation.ownerID == ownerID else { return nil }
        return automation
    }

    /// The owner's automations whose runs go to this chat.
    public func inChat(ownerID: String, chatID: UUID) -> [Automation] {
        list(ownerID: ownerID).filter { $0.chatID == chatID }
    }

    public func create(_ automation: Automation) throws -> Automation {
        guard list(ownerID: automation.ownerID).count < Automation.maxPerOwner else { throw AutomationError.tooMany }
        try save(automation)
        return automation
    }

    /// Changes one automation. Returns nil when it is gone or someone else's.
    @discardableResult
    public func update(id: UUID, ownerID: String, now: Date = Date(), _ change: (inout Automation) -> Void) throws -> Automation? {
        guard var automation = get(id: id, ownerID: ownerID) else { return nil }
        change(&automation)
        automation.updatedAt = now
        try save(automation)
        return automation
    }

    @discardableResult
    public func delete(id: UUID, ownerID: String) -> Bool {
        guard get(id: id, ownerID: ownerID) != nil else { return false }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).json"))
        var all = loaded()
        all[id] = nil
        cache = all
        return true
    }

    // MARK: Runs

    /// Adds or replaces a run in the automation's history.
    @discardableResult
    public func record(id: UUID, ownerID: String, run: AutomationRun) throws -> Automation? {
        guard var automation = get(id: id, ownerID: ownerID) else { return nil }
        automation.record(run)
        try save(automation)
        return automation
    }

    /// Changes one run in place.
    @discardableResult
    public func updateRun(id: UUID, ownerID: String, runID: UUID, _ change: (inout AutomationRun) -> Void) throws -> Automation? {
        guard var automation = get(id: id, ownerID: ownerID), let index = automation.runs.firstIndex(where: { $0.id == runID }) else { return nil }
        change(&automation.runs[index])
        try save(automation)
        return automation
    }

    /// Runs left "running" when the server stopped are marked failed.
    public func reconcileInterrupted(now: Date = Date()) {
        for automation in loaded().values where automation.runs.contains(where: { $0.status == .running }) {
            var fixed = automation
            for index in fixed.runs.indices where fixed.runs[index].status == .running {
                fixed.runs[index].status = .failed
                fixed.runs[index].finishedAt = now
                fixed.runs[index].note = "The server restarted during this run."
            }
            try? save(fixed)
        }
    }

    // MARK: Scheduler scans (every owner)

    /// Automations whose schedule is due, that are on and not paused.
    public func due(now: Date = Date()) -> [Automation] {
        loaded().values.filter { automation in
            guard !automation.isOff, let schedule = automation.schedule, !schedule.isPaused else { return false }
            return schedule.nextRunAt <= now
        }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Gmail-triggered automations that are on and not paused.
    public func gmail() -> [Automation] {
        loaded().values.filter { !$0.isOff && $0.trigger?.kind == .gmail && $0.trigger?.isPaused == false }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The automation whose webhook has this secret token.
    public func webhook(token: String) -> Automation? {
        guard token.count == 64 else { return nil }
        return loaded().values.first { automation in
            guard automation.trigger?.kind == .webhook, let stored = automation.trigger?.token else { return false }
            return ConversationStore.constantTimeEqual(stored, token)
        }
    }

    // MARK: Ada's chat tools

    /// The schedule Ada set from this chat ("a chat has one schedule").
    public func chatSchedule(ownerID: String, chatID: UUID) -> Automation? {
        inChat(ownerID: ownerID, chatID: chatID).first { $0.workspace == .chat && $0.schedule != nil && $0.origin != .panel }
    }

    /// Sets or clears (nil) the schedule Ada manages from this chat. Returns the saved schedule.
    public func setChatSchedule(ownerID: String, chatID: UUID, schedule: ConversationSchedule?, name: String? = nil, projectName: String, timeZone: String?, now: Date = Date()) throws -> ConversationSchedule? {
        let existing = chatSchedule(ownerID: ownerID, chatID: chatID)
        guard let schedule else {
            if let existing { delete(id: existing.id, ownerID: ownerID) }
            return nil
        }
        if let existing {
            return try update(id: existing.id, ownerID: ownerID, now: now) { automation in
                automation.prompt = schedule.prompt
                automation.language = schedule.language
                automation.schedule = schedule
                automation.timeZone = timeZone ?? automation.timeZone
                automation.offAt = nil
                if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { automation.name = Automation.cleanName(name, fallback: schedule.prompt) }
            }?.schedule
        }
        let automation = Automation(ownerID: ownerID, name: name ?? "", prompt: schedule.prompt, language: schedule.language, schedule: schedule, workspace: .chat, chatID: chatID, projectName: projectName, timeZone: timeZone, createdAt: now, origin: .chat)
        return try create(automation).schedule
    }

    /// Adds a trigger from this chat as its own automation, up to `maxTriggersPerChat` per chat.
    public func addChatTrigger(ownerID: String, chatID: UUID, trigger: ConversationTrigger, name: String? = nil, projectName: String, timeZone: String?) -> Result<ConversationTrigger, TriggerError> {
        let count = inChat(ownerID: ownerID, chatID: chatID).filter { $0.trigger != nil }.count
        guard count < Automation.maxTriggersPerChat else { return .failure(.tooMany) }
        let automation = Automation(ownerID: ownerID, name: name ?? "", prompt: trigger.prompt, language: trigger.language, trigger: trigger, workspace: .chat, chatID: chatID, projectName: projectName, timeZone: timeZone, origin: .chat)
        do {
            _ = try create(automation)
        } catch let error as AutomationError {
            return .failure(.invalid(error.message))
        } catch {
            return .failure(.invalid("The trigger could not be saved."))
        }
        return .success(trigger)
    }

    /// Removes the automation of a trigger in this chat, by the trigger's full ID or a unique prefix.
    public func removeChatTrigger(ownerID: String, chatID: UUID, triggerID: String) -> Result<ConversationTrigger, TriggerError> {
        let needle = triggerID.trimmingCharacters(in: .whitespaces).uppercased()
        let matches = inChat(ownerID: ownerID, chatID: chatID).filter { automation in
            guard let trigger = automation.trigger else { return false }
            return !needle.isEmpty && (trigger.id.uuidString.hasPrefix(needle) || automation.id.uuidString.hasPrefix(needle))
        }
        guard matches.count == 1, let match = matches.first, let trigger = match.trigger else { return .failure(.notFound) }
        delete(id: match.id, ownerID: ownerID)
        return .success(trigger)
    }

    // MARK: Moving old per-chat schedules and triggers

    /// Moves every chat's old schedule and triggers into automations that run in that chat, then
    /// clears them from the chat. Safe to run on every start: each one moves once (by `legacyKey`),
    /// webhook addresses keep working, and those of archived chats arrive turned off, because an
    /// archived chat's schedule did not run.
    @discardableResult
    public func migrate(from conversations: ConversationStore, now: Date = Date()) async -> Int {
        let legacy = (try? await conversations.legacyAutomations()) ?? []
        var moved = 0
        for conversation in legacy {
            let known = Set(list(ownerID: conversation.ownerID).compactMap(\.legacyKey))
            var wanted: [Automation] = []
            if let schedule = conversation.schedule {
                wanted.append(Automation(ownerID: conversation.ownerID, name: conversation.title == "New conversation" ? "" : conversation.title, prompt: schedule.prompt, language: schedule.language, schedule: schedule, workspace: .chat, chatID: conversation.id, projectName: conversation.projectName, timeZone: conversation.timeZone, createdAt: schedule.createdAt, offAt: conversation.archivedAt.map { _ in now }, origin: .migrated, legacyKey: "schedule:\(conversation.id.uuidString)"))
            }
            for trigger in conversation.triggers {
                wanted.append(Automation(ownerID: conversation.ownerID, name: "", prompt: trigger.prompt, language: trigger.language, trigger: trigger, workspace: .chat, chatID: conversation.id, projectName: conversation.projectName, timeZone: conversation.timeZone, createdAt: trigger.createdAt, offAt: conversation.archivedAt.map { _ in now }, origin: .migrated, legacyKey: "trigger:\(trigger.id.uuidString)"))
            }
            var complete = true
            for automation in wanted where !known.contains(automation.legacyKey ?? "") {
                // Moving never fails on the per-person limit: these already existed.
                do { try save(automation); moved += 1 } catch { complete = false }
            }
            if complete { try? await conversations.clearLegacyAutomations(id: conversation.id, ownerID: conversation.ownerID) }
        }
        return moved
    }
}
