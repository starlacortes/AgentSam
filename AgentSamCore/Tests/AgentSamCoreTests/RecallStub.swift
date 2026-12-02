@testable import AgentSamCore

/// The within-chat recall calls (findings note, earlier summary) that run after a reply. Test stubs
/// answer them with NONE so they don't count as one of Ada's own calls.
func isRecallCall(_ system: String) -> Bool {
    system == ChatRecall.findingsSystem || system == ChatRecall.summarySystem
}
