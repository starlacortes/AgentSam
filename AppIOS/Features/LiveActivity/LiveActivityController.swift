import ActivityKit
import Foundation

/// Starts, updates and ends Ada's one Live Activity. Voice mode wins over a chat job: while voice is
/// open its activity is the one shown, and job updates wait. Updates come from the app while it runs;
/// once it is suspended the activity goes stale and says to open Ada for the latest.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    typealias State = AdaActivityAttributes.ContentState
    typealias Kind = AdaActivityAttributes.Kind

    /// With no update for this long, the Lock Screen shows the activity as out of date.
    static let staleAfter: TimeInterval = 120
    /// How long a finished job stays on the Lock Screen.
    static let doneLingers: TimeInterval = 5 * 60

    private var activity: Activity<AdaActivityAttributes>?
    private var shown: State?

    private var enabled: Bool {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        #endif
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// Ends activities left from an earlier launch: nothing updates them anymore.
    func endLeftovers() {
        for leftover in Activity<AdaActivityAttributes>.activities where leftover.id != activity?.id {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Shows `state` for one chat. Nil ends that kind's activity right away.
    func update(_ kind: Kind, conversationID: UUID, state: State?, language: AppLanguage = .preferred) {
        if let current = activity {
            let attributes = current.attributes
            let sameOwner = attributes.kind == kind && attributes.conversationID == conversationID
            if !sameOwner {
                // A job never replaces voice mode. Voice mode replaces a job, and a new chat replaces an old one.
                if attributes.kind == .voice, kind == .job { return }
                guard let state, !LiveActivityFeed.isFinal(state) else { return }
                end(dismissal: .immediate)
            }
        }
        guard let state else { return end(dismissal: .immediate) }
        let merged = carryingStart(state)
        if let activity {
            guard merged.phase != shown?.phase || merged.detail != shown?.detail else { return }
            shown = merged
            if LiveActivityFeed.isFinal(merged), kind == .job {
                self.activity = nil
                shown = nil
                Task { await activity.end(content(merged), dismissalPolicy: .after(Date().addingTimeInterval(Self.doneLingers))) }
            } else {
                Task { await activity.update(content(merged)) }
            }
            return
        }
        // Don't start an activity just to say it already finished.
        guard !LiveActivityFeed.isFinal(merged), enabled else { return }
        let attributes = AdaActivityAttributes(conversationID: conversationID, kind: kind, language: language.rawValue)
        do {
            activity = try Activity.request(attributes: attributes, content: content(merged), pushType: nil)
            shown = merged
        } catch {
            activity = nil
            shown = nil
        }
    }

    /// Ends one kind's activity, if it's the one showing.
    func end(_ kind: Kind, conversationID: UUID) {
        guard let current = activity, current.attributes.kind == kind, current.attributes.conversationID == conversationID else { return }
        end(dismissal: .immediate)
    }

    private func end(dismissal: ActivityUIDismissalPolicy) {
        guard let current = activity else { return }
        activity = nil
        let last = shown
        shown = nil
        let final = last.map { content($0) }
        Task { await current.end(final, dismissalPolicy: dismissal) }
    }

    /// Keeps the timer running from the first moment of thinking or working, instead of restarting it each step.
    private func carryingStart(_ state: State) -> State {
        var state = state
        let busy: Set<State.Phase> = [.thinking, .working, .needsApproval]
        if let shown, busy.contains(shown.phase), busy.contains(state.phase) { state.since = min(shown.since, state.since) }
        return state
    }

    private func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: LiveActivityFeed.isFinal(state) ? nil : Date().addingTimeInterval(Self.staleAfter))
    }
}

/// Follows one chat's replies and keeps a Live Activity on the Lock Screen while a long one runs:
/// its current step, an approval it's waiting on, and the moment it's done.
@MainActor
final class JobLiveActivity {
    private let conversationID: UUID
    private let actionsAPI: (any AdaActionsAPI)?
    private var conversation: Conversation?
    private var approval: ActionRequest?
    private var loop: Task<Void, Never>?
    private var following = false

    init(conversationID: UUID, actionsAPI: (any AdaActionsAPI)?) {
        self.conversationID = conversationID
        self.actionsAPI = actionsAPI
    }

    /// Call with each new copy of the chat.
    func observe(_ conversation: Conversation?) {
        self.conversation = conversation
        publish()
        let running = conversation?.messages.last?.status == .running
        if running, loop == nil {
            // Keep checking while it runs: to cross the start threshold, and for approvals.
            loop = Task { [weak self] in
                var tick = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, !Task.isCancelled else { return }
                    if tick % 2 == 0 { await self.checkApproval() }
                    tick += 1
                    self.publish()
                    if self.conversation?.messages.last?.status != .running { break }
                }
                self?.loop = nil
            }
        }
    }

    /// Leaving the chat ends its activity, since nothing follows the reply from the chat list.
    func stop() {
        loop?.cancel()
        loop = nil
        following = false
        LiveActivityController.shared.end(.job, conversationID: conversationID)
    }

    private func publish() {
        let state = LiveActivityFeed.job(conversation, approval: approval)
        // Done or failed only matter for an activity already showing; a nil before the threshold changes nothing.
        guard let state else { return }
        if LiveActivityFeed.isFinal(state) {
            guard following else { return }
            following = false
            approval = nil
        } else {
            following = true
        }
        LiveActivityController.shared.update(.job, conversationID: conversationID, state: state)
    }

    private func checkApproval() async {
        guard let actionsAPI, let list = try? await actionsAPI.actions(conversationID: conversationID) else { return }
        approval = list.filter(\.isWaiting).min { $0.createdAt < $1.createdAt }
    }
}
