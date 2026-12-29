import Foundation

/// Turns what the app knows into the Live Activity's state. Pure, so the tests can check every case.
enum LiveActivityFeed {
    typealias State = AdaActivityAttributes.ContentState

    /// A chat reply has to run this long before it gets a Live Activity, so quick answers stay quiet.
    static let jobAfter: TimeInterval = 10

    /// Voice mode: listening, thinking, speaking, working on a step, or waiting on an approval.
    /// Nil before the first turn, so opening voice mode alone doesn't put anything on the Lock Screen.
    static func voice(phase: VoiceModeModel.Phase, rest: VoiceModeModel.Rest, failed: Bool, activity: String?, approval: ActionRequest?, since now: Date) -> State? {
        if let approval, approval.isWaiting {
            return State(phase: .needsApproval, detail: approval.title, since: now)
        }
        switch phase {
        case .listening: return State(phase: .listening, detail: nil, since: now)
        case .speaking: return State(phase: .speaking, detail: nil, since: now)
        case .thinking:
            if let activity, !activity.isEmpty { return State(phase: .working, detail: activity, since: now) }
            return State(phase: .thinking, detail: nil, since: now)
        case .idle:
            if failed { return State(phase: .failed, detail: nil, since: now) }
            return rest == .replied ? State(phase: .done, detail: nil, since: now) : nil
        }
    }

    /// A chat reply: working (with its current step) once it has run for `jobAfter`, then done or failed.
    /// Returns nil when there's nothing worth showing.
    static func job(_ conversation: Conversation?, approval: ActionRequest?, now: Date = Date()) -> State? {
        guard let reply = conversation?.messages.last, reply.role == .assistant else { return nil }
        switch reply.status {
        case .running:
            if let approval, approval.isWaiting {
                return State(phase: .needsApproval, detail: approval.title, since: reply.createdAt)
            }
            guard now.timeIntervalSince(reply.createdAt) >= jobAfter else { return nil }
            return State(phase: .working, detail: VoiceModeModel.currentActivity(of: reply), since: reply.createdAt)
        case .complete:
            return State(phase: .done, detail: nil, since: reply.createdAt)
        case .failed:
            return State(phase: .failed, detail: nil, since: reply.createdAt)
        }
    }

    /// True for the states that end the activity.
    static func isFinal(_ state: State) -> Bool { state.phase == .done || state.phase == .failed }
}
