import XCTest
@testable import AgentSamiOS

final class LiveActivityFeedTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func approval(waiting: Bool = true) -> ActionRequest {
        ActionRequest(id: UUID(), conversationID: UUID(), kind: "connectorWrite", title: "Send email to Marta",
                      detail: "Gmail", toolName: "gmail_send", status: waiting ? .pending : .completed,
                      createdAt: Date(), expiresAt: Date().addingTimeInterval(900), result: nil, automatic: nil)
    }

    private func reply(_ status: ConversationMessage.Status, step: String? = nil, createdAt: Date) -> Conversation {
        var message = makeMessage(status: status, text: "")
        message.createdAt = createdAt
        if let step {
            message.steps = [MessageStep(id: UUID(), label: step, state: "working", startedAt: createdAt, finishedAt: nil)]
        }
        return makeConversation(messages: [makeMessage(role: .user, text: "Find the invoice"), message])
    }

    // MARK: Voice

    func testVoiceShowsEachPhase() {
        XCTAssertEqual(LiveActivityFeed.voice(phase: .listening, rest: .start, failed: false, activity: nil, approval: nil, since: start)?.phase, .listening)
        XCTAssertEqual(LiveActivityFeed.voice(phase: .thinking, rest: .start, failed: false, activity: nil, approval: nil, since: start)?.phase, .thinking)
        XCTAssertEqual(LiveActivityFeed.voice(phase: .speaking, rest: .start, failed: false, activity: nil, approval: nil, since: start)?.phase, .speaking)
    }

    func testVoiceThinkingWithAStepIsWorkingOnIt() {
        let state = LiveActivityFeed.voice(phase: .thinking, rest: .start, failed: false, activity: "Searching Gmail", approval: nil, since: start)
        XCTAssertEqual(state?.phase, .working)
        XCTAssertEqual(state?.detail, "Searching Gmail")
        XCTAssertEqual(state?.since, start)
    }

    func testVoiceApprovalWinsOverEverythingElse() {
        let state = LiveActivityFeed.voice(phase: .speaking, rest: .replied, failed: false, activity: nil, approval: approval(), since: start)
        XCTAssertEqual(state?.phase, .needsApproval)
        XCTAssertEqual(state?.detail, "Send email to Marta")
        // A decided approval no longer counts.
        XCTAssertEqual(LiveActivityFeed.voice(phase: .speaking, rest: .replied, failed: false, activity: nil, approval: approval(waiting: false), since: start)?.phase, .speaking)
    }

    func testVoiceIdleIsNothingBeforeTheFirstTurnThenDoneOrFailed() {
        XCTAssertNil(LiveActivityFeed.voice(phase: .idle, rest: .start, failed: false, activity: nil, approval: nil, since: start))
        XCTAssertNil(LiveActivityFeed.voice(phase: .idle, rest: .noSpeech, failed: false, activity: nil, approval: nil, since: start))
        XCTAssertEqual(LiveActivityFeed.voice(phase: .idle, rest: .replied, failed: false, activity: nil, approval: nil, since: start)?.phase, .done)
        XCTAssertEqual(LiveActivityFeed.voice(phase: .idle, rest: .start, failed: true, activity: nil, approval: nil, since: start)?.phase, .failed)
    }

    // MARK: Jobs

    func testQuickRepliesStayOffTheLockScreen() {
        let conversation = reply(.running, step: "Searching Gmail", createdAt: start)
        XCTAssertNil(LiveActivityFeed.job(conversation, approval: nil, now: start.addingTimeInterval(LiveActivityFeed.jobAfter - 1)))
    }

    func testALongReplyShowsItsCurrentStepAndTimer() {
        let conversation = reply(.running, step: "Reading 3 emails", createdAt: start)
        let state = LiveActivityFeed.job(conversation, approval: nil, now: start.addingTimeInterval(30))
        XCTAssertEqual(state?.phase, .working)
        XCTAssertEqual(state?.detail, "Reading 3 emails")
        XCTAssertEqual(state?.since, start)
    }

    func testAnApprovalShowsRightAwayEvenOnAQuickReply() {
        let conversation = reply(.running, createdAt: start)
        let state = LiveActivityFeed.job(conversation, approval: approval(), now: start.addingTimeInterval(1))
        XCTAssertEqual(state?.phase, .needsApproval)
        XCTAssertEqual(state?.detail, "Send email to Marta")
    }

    func testFinishedRepliesAreDoneOrFailed() {
        XCTAssertEqual(LiveActivityFeed.job(reply(.complete, createdAt: start), approval: nil)?.phase, .done)
        XCTAssertEqual(LiveActivityFeed.job(reply(.failed, createdAt: start), approval: nil)?.phase, .failed)
        XCTAssertTrue(LiveActivityFeed.isFinal(.init(phase: .done, detail: nil, since: start)))
        XCTAssertFalse(LiveActivityFeed.isFinal(.init(phase: .needsApproval, detail: nil, since: start)))
    }

    func testNoReplyYetIsNothing() {
        XCTAssertNil(LiveActivityFeed.job(nil, approval: nil))
        XCTAssertNil(LiveActivityFeed.job(makeConversation(messages: [makeMessage(role: .user, text: "Hi")]), approval: nil))
    }

    // MARK: Words

    func testEveryPhaseHasEnglishAndSpanishWordsAndASymbol() {
        let phases: [AdaActivityAttributes.ContentState.Phase] = [.listening, .thinking, .speaking, .working, .needsApproval, .done, .failed]
        for phase in phases {
            for language in ["en", "es"] {
                XCTAssertFalse(AdaActivityText.title(phase, language: language).isEmpty)
                XCTAssertFalse(AdaActivityText.short(phase, language: language).isEmpty)
                XCTAssertFalse(AdaActivityText.fallbackDetail(phase, kind: .job, language: language).isEmpty)
            }
            XCTAssertNotEqual(AdaActivityText.title(phase, language: "en"), AdaActivityText.title(phase, language: "es"), "\(phase)")
            XCTAssertFalse(AdaActivityText.symbol(phase).isEmpty)
        }
        XCTAssertEqual(AdaActivityText.title(.listening, language: "es"), "Escuchando")
        XCTAssertEqual(AdaActivityText.stale(language: "es"), "Abre Ada para ver lo último")
    }

    func testVoiceOverReadsTheWholeStatus() {
        let state = AdaActivityAttributes.ContentState(phase: .working, detail: "Searching Gmail", since: start)
        XCTAssertEqual(AdaActivityText.spoken(state, kind: .job, language: "en"), "Ada, Working. Searching Gmail")
        let waiting = AdaActivityAttributes.ContentState(phase: .needsApproval, detail: nil, since: start)
        XCTAssertEqual(AdaActivityText.spoken(waiting, kind: .voice, language: "es"), "Ada, Necesita tu visto bueno. Abre Ada para decidir")
    }

    // MARK: Controller

    @MainActor
    func testTheControllerDoesNothingUnderTests() {
        // Under XCTest the controller never asks iOS for an activity, so these just must not crash.
        let id = UUID()
        LiveActivityController.shared.update(.voice, conversationID: id, state: .init(phase: .listening, detail: nil, since: start))
        LiveActivityController.shared.update(.job, conversationID: id, state: .init(phase: .working, detail: nil, since: start))
        LiveActivityController.shared.end(.voice, conversationID: id)
    }
}
