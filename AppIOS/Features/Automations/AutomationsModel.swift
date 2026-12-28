import Foundation
import Observation

/// The Automations screen's state: the list, what is busy, and the last error. Every change goes
/// through the server, and the screen shows what the server sent back.
@MainActor
@Observable
final class AutomationsModel {
    private(set) var entries: [AutomationEntry] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    /// Automations with a request in flight, so their buttons wait.
    private(set) var busy: Set<UUID> = []
    private(set) var gmailConnected = false
    private(set) var chats: [ConversationSummary] = []
    var errorMessage: String?
    /// Bumped after a change lands, for haptics.
    private(set) var successCount = 0
    private(set) var failureCount = 0

    let api: any AdaAutomationsAPI
    let actionsAPI: (any AdaActionsAPI)?
    private var authenticationFailed: () -> Void
    private var generation = 0

    init(api: any AdaAutomationsAPI, actionsAPI: (any AdaActionsAPI)? = nil, authenticationFailed: @escaping () -> Void = {}) {
        self.api = api
        self.actionsAPI = actionsAPI ?? (api as? any AdaActionsAPI)
        self.authenticationFailed = authenticationFailed
    }

    func setAuthenticationFailedHandler(_ handler: @escaping () -> Void) { authenticationFailed = handler }

    var waitingApprovals: Int { entries.reduce(0) { $0 + $1.waitingApprovals } }
    var anyRunning: Bool { entries.contains { $0.automation.isRunning } }

    /// Sorted for a glance: what needs you first, then what is running, then the rest by next run.
    var sorted: [AutomationEntry] { Self.sort(entries) }

    static func sort(_ entries: [AutomationEntry]) -> [AutomationEntry] {
        func rank(_ state: AutomationState) -> Int {
            switch state {
            case .approval: 0
            case .running: 1
            case .paused: 2
            case .on: 3
            case .off: 4
            }
        }
        return entries.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if rank(a.state) != rank(b.state) { return rank(a.state) < rank(b.state) }
            switch (a.automation.nextRunAt, b.automation.nextRunAt) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    func entry(id: UUID) -> AutomationEntry? { entries.first { $0.id == id } }

    func refresh(quiet: Bool = false) async {
        guard !isLoading else { return }
        generation += 1
        let current = generation
        isLoading = true
        if !quiet { errorMessage = nil }
        defer { if current == generation { isLoading = false } }
        do {
            let list = try await api.automations()
            guard current == generation, !Task.isCancelled else { return }
            entries = Self.keepingFullOutputs(list, from: entries)
            hasLoaded = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard current == generation else { return }
            if !quiet || !hasLoaded { handle(error) }
        }
    }

    /// Chats and Gmail, for the form. Failures leave the form usable with what it has.
    func loadFormOptions() async {
        if let chats = try? await api.automationChats() { self.chats = chats.filter { $0.archivedAt == nil } }
        if let gmail = try? await api.gmailConnected() { gmailConnected = gmail }
    }

    /// The whole automation, with every run's full answer.
    func loadFull(id: UUID) async {
        do {
            replace(try await api.automation(id: id))
        } catch is CancellationError {
        } catch AdaAPIError.notFound {
            entries.removeAll { $0.id == id }
        } catch {
            if (error as? AdaAPIError) == .invalidCredentials { authenticationFailed() }
        }
    }

    @discardableResult
    func runNow(_ id: UUID) async -> Bool {
        await act(id) { try await self.api.runAutomation(id: id) }
    }

    @discardableResult
    func setOn(_ id: UUID, _ on: Bool) async -> Bool {
        await act(id) { try await self.api.switchAutomation(id: id, on: on) }
    }

    @discardableResult
    func delete(_ id: UUID) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        errorMessage = nil
        defer { busy.remove(id) }
        do {
            try await api.deleteAutomation(id: id)
            entries.removeAll { $0.id == id }
            successCount += 1
            return true
        } catch AdaAPIError.notFound {
            entries.removeAll { $0.id == id }
            return true
        } catch {
            handle(error)
            return false
        }
    }

    /// Creates or saves an automation. Returns the saved one, or nil with `errorMessage` set.
    func save(_ draft: AutomationDraft, editing id: UUID?, language: AppLanguage = .preferred) async -> AutomationEntry? {
        errorMessage = nil
        do {
            let body = draft.body(language: language)
            let saved = if let id { try await api.updateAutomation(id: id, body) } else { try await api.createAutomation(body) }
            replace(saved)
            successCount += 1
            return saved
        } catch {
            handle(error)
            return nil
        }
    }

    /// Approves or denies an approval card a run is waiting on, then reloads that automation.
    func decide(_ action: ActionRequest, approve: Bool, automationID: UUID) async {
        guard let actionsAPI else { return }
        busy.insert(automationID)
        defer { busy.remove(automationID) }
        do {
            _ = try await actionsAPI.decide(actionID: action.id, approve: approve, conversationID: action.conversationID)
            successCount += 1
        } catch {
            handle(error)
        }
        await loadFull(id: automationID)
    }

    private func act(_ id: UUID, _ work: @escaping () async throws -> AutomationEntry) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        errorMessage = nil
        defer { busy.remove(id) }
        do {
            replace(try await work())
            successCount += 1
            return true
        } catch {
            handle(error)
            return false
        }
    }

    func replace(_ entry: AutomationEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.insert(entry, at: 0)
        }
    }

    private func handle(_ error: Error) {
        if error is CancellationError { return }
        if (error as? AdaAPIError) == .invalidCredentials {
            authenticationFailed()
            return
        }
        errorMessage = error.localizedDescription
        failureCount += 1
    }

    /// The list sends shortened answers. Keep a whole answer already fetched while the run is unchanged.
    static func keepingFullOutputs(_ fresh: [AutomationEntry], from old: [AutomationEntry]) -> [AutomationEntry] {
        let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return fresh.map { entry in
            guard let before = previous[entry.id] else { return entry }
            var merged = entry
            let fullRuns = Dictionary(before.automation.runs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in merged.automation.runs.indices {
                let run = merged.automation.runs[index]
                if run.isClipped, let full = fullRuns[run.id], full.status == run.status, let output = full.output, !full.isClipped,
                   output.count >= (run.output?.count ?? 0) - 1 {
                    merged.automation.runs[index].output = output
                }
            }
            return merged
        }
    }
}
