import Foundation

/// Runs the person's automations: when a schedule comes due, when a trigger fires (new matching
/// email, a webhook call), and when the person presses "Run now". The server, not Ada, wakes
/// them. Each run is sent through the normal `ConversationEngine.send` into the automation's chat:
/// Ada receives it exactly as if the user had typed it (a user message flagged `scheduled`), runs
/// it with her full tools, and a write still asks on the normal approval card. Each run is
/// recorded in the automation's history with Ada's answer, so the Automations page can show it.
///
/// The loop is deliberately lazy: a single ticker task wakes every 30 seconds, scans for due
/// schedules, starts one run per due automation, and records a skipped run when its chat is still
/// busy. Persisted `nextRunAt` survives restarts; on boot, overdue schedules fire promptly (one
/// catch-up run each, no backlog pile-up). Gmail triggers are checked every five minutes.
///
/// A schedule or trigger that fails `pauseAfterFailures` times in a row pauses itself until the
/// person resumes it. Runs the person starts by hand don't count toward that.
public actor ConversationScheduler {
    public static let tickSeconds: TimeInterval = 30

    /// Looks up recent emails for a Gmail search. Details are only needed for IDs not in the
    /// seen set; nil means this is the first check. Throws when Gmail isn't connected.
    public typealias GmailSearch = @Sendable (_ query: String, _ seen: Set<String>?) async throws -> [TriggerEmail]

    private let conversations: ConversationStore
    private let engine: ConversationEngine
    public nonisolated let automations: AutomationStore
    private let gmail: GmailSearch?
    private var ticker: Task<Void, Never>?
    private var outcomes: [UUID: Task<Void, Never>] = [:]
    /// Expired archives are swept at most this often (and on the first tick after boot).
    public static let archivePurgeSeconds: TimeInterval = 3_600
    private var lastArchivePurge: Date?

    /// Whether an owner may use the server's shared Gmail; triggers of other owners are skipped.
    private let mayUseGmail: (@Sendable (String) async -> Bool)?

    public init(conversations: ConversationStore, engine: ConversationEngine, mayUseGmail: (@Sendable (String) async -> Bool)? = nil, gmail: GmailSearch? = nil) {
        self.mayUseGmail = mayUseGmail
        self.conversations = conversations
        self.engine = engine
        self.automations = engine.automations
        self.gmail = gmail
    }

    /// Moves chats' old schedules and triggers into automations, then starts the loop.
    public func start() async {
        await automations.reconcileInterrupted()
        await automations.migrate(from: conversations)
        ensureTicker()
    }

    public func shutdown() async {
        ticker?.cancel()
        await ticker?.value
        ticker = nil
        for task in outcomes.values { task.cancel() }
        outcomes = [:]
    }

    /// Waits until every run this scheduler started has finished and its outcome is recorded. For tests.
    public func settle() async {
        // Each task removes itself from `outcomes` before it ends.
        while let task = outcomes.values.first { await task.value }
    }

    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Task { await run() }
    }

    private func run() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: UInt64(Self.tickSeconds * 1_000_000_000))
                await tick()
            } catch is CancellationError {
                return
            } catch {
                // A failed tick (disk error, engine refusal) must not stop the loop.
            }
        }
    }

    /// One scan-and-dispatch pass, public for tests: due schedules fire, not-due ones don't,
    /// and automations whose chat is busy record a skipped run.
    public func tick(now: Date = Date()) async {
        if lastArchivePurge.map({ now.timeIntervalSince($0) >= Self.archivePurgeSeconds }) ?? true {
            lastArchivePurge = now
            _ = try? await conversations.purgeExpiredArchives(now: now)
        }
        for automation in await automations.due(now: now) {
            // Advance first, run second: a crash mid-run still counts as the run happening, and a
            // busy chat leaves the schedule advanced, so it fires next time instead of retry-looping.
            _ = try? await automations.update(id: automation.id, ownerID: automation.ownerID, now: now) { item in
                guard var schedule = item.schedule else { return }
                schedule.lastRunAt = now
                schedule.nextRunAt = schedule.next(after: now, in: item.zone)
                item.schedule = schedule
            }
            _ = await start(automation, reason: .schedule, event: nil, now: now)
        }
        await checkGmail(now: now)
    }

    // MARK: Runs

    public enum FireResult: Equatable, Sendable {
        case started
        case busy
        case rateLimited
        case paused
        case notFound
    }

    /// Runs an automation now because the person asked. It runs even when turned off or paused.
    public func runNow(automationID: UUID, ownerID: String, now: Date = Date()) async -> FireResult {
        guard let automation = await automations.get(id: automationID, ownerID: ownerID) else { return .notFound }
        return await start(automation, reason: .manual, event: nil, now: now)
    }

    /// Starts a trigger's run with what happened attached. The webhook route and the Gmail check call this.
    public func fire(automationID: UUID, ownerID: String, data: String, now: Date = Date()) async -> FireResult {
        guard let automation = await automations.get(id: automationID, ownerID: ownerID), let trigger = automation.trigger else { return .notFound }
        if trigger.isPaused || automation.isOff { return .paused }
        guard trigger.canFire(now: now) else { return .rateLimited }
        let event = TriggerEvent(triggerID: trigger.id, kind: trigger.kind, data: data)
        let result = await start(automation, reason: .trigger, event: event, now: now)
        if result == .started {
            _ = try? await automations.update(id: automationID, ownerID: ownerID, now: now) { $0.trigger?.recordFire(now: now) }
        }
        return result
    }

    /// The chat a run goes to. An automation with its own workspace gets a hidden chat on its first
    /// run; one whose chat was deleted moves to its own workspace instead of stopping.
    private func chat(for automation: Automation) async throws -> UUID {
        if let id = automation.chatID, (try? await conversations.get(id: id, ownerID: automation.ownerID)) != nil { return id }
        let made = try await conversations.create(ownerID: automation.ownerID, projectName: automation.projectName, automationID: automation.id, title: automation.name)
        if let zone = automation.timeZone { _ = try? await conversations.setTimeZone(id: made.id, ownerID: automation.ownerID, timeZone: zone) }
        _ = try? await automations.update(id: automation.id, ownerID: automation.ownerID) { item in
            item.chatID = made.id
            item.workspace = .own
        }
        return made.id
    }

    private func start(_ automation: Automation, reason: AutomationRun.Reason, event: TriggerEvent?, now: Date) async -> FireResult {
        let owner = automation.ownerID
        let eventLine = event.map { String($0.data.replacingOccurrences(of: "\n", with: " ").prefix(240)) }
        let chatID: UUID
        do {
            chatID = try await chat(for: automation)
        } catch {
            let failed = AutomationRun(reason: reason, status: .failed, startedAt: now, finishedAt: now, event: eventLine, note: "Its chat could not be made.")
            _ = try? await automations.record(id: automation.id, ownerID: owner, run: failed)
            return .notFound
        }
        let sent: Conversation
        do {
            sent = try await engine.send(
                conversationID: chatID,
                ownerID: owner,
                text: automation.prompt,
                launchedBy: reason == .manual ? "Automation (run now)" : "Automation",
                language: automation.language,
                scheduled: true,
                trigger: event
            )
        } catch ConversationError.alreadyRunning {
            // A schedule that comes due while its chat is busy says so in the history; a trigger
            // tries again later (Gmail) or the caller is told (webhook, Run now).
            if reason == .schedule {
                let skipped = AutomationRun(reason: reason, status: .skipped, startedAt: now, finishedAt: now, chatID: chatID, note: "Its chat was still busy with another reply.")
                _ = try? await automations.record(id: automation.id, ownerID: owner, run: skipped)
            }
            return .busy
        } catch {
            let failed = AutomationRun(reason: reason, status: .failed, startedAt: now, finishedAt: now, chatID: chatID, event: eventLine, note: (error as? LocalizedError)?.errorDescription ?? "The run could not start.")
            _ = try? await automations.record(id: automation.id, ownerID: owner, run: failed)
            if reason != .manual { await recordOutcome(automation: automation, reason: reason, succeeded: false) }
            return .notFound
        }
        guard let responseID = sent.messages.last?.id else { return .started }
        let run = AutomationRun(reason: reason, startedAt: now, chatID: chatID, responseID: responseID, event: eventLine)
        _ = try? await automations.record(id: automation.id, ownerID: owner, run: run)
        follow(conversationID: chatID, ownerID: owner, responseID: responseID) { conversations, status in
            let message = (try? await conversations.get(id: chatID, ownerID: owner))?.messages.first { $0.id == responseID }
            let succeeded = status == .complete
            _ = try? await self.automations.updateRun(id: automation.id, ownerID: owner, runID: run.id) { item in
                item.status = succeeded ? .complete : .failed
                item.finishedAt = message?.completedAt ?? Date()
                item.output = message.map { String($0.text.prefix(AutomationRun.maxOutput)) }
                item.files = message?.fileIDs ?? []
            }
            if reason != .manual { await self.recordOutcome(automation: automation, reason: reason, succeeded: succeeded) }
        }
        return .started
    }

    private func recordOutcome(automation: Automation, reason: AutomationRun.Reason, succeeded: Bool) async {
        _ = try? await automations.update(id: automation.id, ownerID: automation.ownerID) { item in
            switch reason {
            case .schedule: item.schedule?.recordOutcome(succeeded: succeeded)
            case .trigger: item.trigger?.recordOutcome(succeeded: succeeded, now: Date())
            case .manual: break
            }
        }
    }

    /// Looks for new mail for each Gmail trigger that is due a check. The first check of a
    /// trigger only records what is already there. New mail that can't run yet (the chat is busy
    /// or hit its hourly limit) stays unseen and is picked up by a later check.
    public func checkGmail(now: Date = Date()) async {
        guard let gmail else { return }
        for automation in await automations.gmail() {
            guard let trigger = automation.trigger else { continue }
            if let mayUseGmail, !(await mayUseGmail(automation.ownerID)) { continue }
            if let last = trigger.lastCheckedAt, now.timeIntervalSince(last) < ConversationTrigger.gmailPollSeconds { continue }
            guard let query = trigger.query, let emails = try? await gmail(query, trigger.seenIDs.map(Set.init)) else { continue }
            guard let seen = trigger.seenIDs else {
                _ = try? await automations.update(id: automation.id, ownerID: automation.ownerID, now: now) {
                    $0.trigger?.seenIDs = Array(emails.map(\.id).prefix(ConversationTrigger.maxSeenIDs))
                    $0.trigger?.lastCheckedAt = now
                }
                continue
            }
            let known = Set(seen)
            let fresh = emails.filter { !known.contains($0.id) }
            var result: FireResult?
            if !fresh.isEmpty {
                result = await fire(automationID: automation.id, ownerID: automation.ownerID, data: Self.describe(fresh), now: now)
            }
            _ = try? await automations.update(id: automation.id, ownerID: automation.ownerID, now: now) {
                $0.trigger?.lastCheckedAt = now
                if result == .started {
                    $0.trigger?.seenIDs = Array((fresh.map(\.id) + seen).prefix(ConversationTrigger.maxSeenIDs))
                }
            }
        }
    }

    static func describe(_ emails: [TriggerEmail]) -> String {
        let shown = emails.prefix(10)
        var lines = ["\(emails.count) new email\(emails.count == 1 ? "" : "s") matched (read one with gmail_read and its message ID):"]
        for email in shown {
            lines.append("- ID \(email.id) | From: \(email.from.prefix(200)) | Subject: \(email.subject.prefix(300)) | \(email.snippet.prefix(400))")
        }
        if emails.count > shown.count { lines.append("…and \(emails.count - shown.count) more.") }
        return lines.joined(separator: "\n")
    }

    /// Records the outcome of a run once Ada's reply finishes.
    private func follow(conversationID: UUID, ownerID: String, responseID: UUID, record: @escaping @Sendable (ConversationStore, ConversationMessageStatus) async -> Void) {
        let engine = engine
        let conversations = conversations
        let key = UUID()
        outcomes[key] = Task {
            let status = await engine.waitForReply(conversationID: conversationID, ownerID: ownerID, responseID: responseID)
            if !Task.isCancelled, let status { await record(conversations, status) }
            await self.forget(key)
        }
    }

    private func forget(_ key: UUID) { outcomes[key] = nil }
}
