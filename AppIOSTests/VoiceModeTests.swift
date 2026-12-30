import XCTest
import SwiftUI
@testable import AgentSamiOS

final class SpeakableTextTests: XCTestCase {
    private func pieces(_ text: String, final: Bool = true, language: AppLanguage = .english) -> [String] {
        var from = 0
        var out: [String] = []
        while let next = SpeakableText.next(in: text, from: from, final: final, language: language) {
            from = next.end
            if !next.text.isEmpty { out.append(next.text) }
        }
        return out
    }

    func testJoinsShortSentencesAndSpeaksTheRestWhenFinal() {
        let reply = "Yes. I found three flights to Madrid next week. The cheapest leaves Tuesday at 9."
        XCTAssertEqual(pieces(reply), ["Yes. I found three flights to Madrid next week.", "The cheapest leaves Tuesday at 9."])
    }

    func testWaitsForTheEndOfASentenceWhileStreaming() {
        let partial = "I found three flights to Madrid next week. The cheapest lea"
        XCTAssertEqual(pieces(partial, final: false), ["I found three flights to Madrid next week."])
    }

    func testCodeTablesLinksAndSuggestionsAreNotReadOut() {
        let reply = """
        Here is the summary you asked for, with the [booking page](https://example.com/book).

        | Day | Price |
        |-----|-------|
        | Tue | 120 |

        ```suggestions
        Book it
        ```
        """
        let spoken = pieces(reply).joined(separator: " ")
        XCTAssertTrue(spoken.contains("booking page"))
        XCTAssertFalse(spoken.contains("https"))
        XCTAssertTrue(spoken.contains("The table is on screen."))
        XCTAssertFalse(spoken.contains("Book it"))
    }

    func testUnfinishedCodeIsHeldBackWhileStreaming() {
        let partial = "Run this command to see the logs right now:\n```bash\ntail -f"
        XCTAssertFalse(pieces(partial, final: false).joined().contains("tail"))
    }

    func testSpanishScreenWordsAndLanguageGuess() {
        let reply = "La tabla tiene los precios de los vuelos para la próxima semana.\n\n| Día | Precio |\n|---|---|\n| mar | 120 |"
        XCTAssertEqual(SpeakableText.language(of: reply, fallback: .english), .spanish)
        XCTAssertTrue(pieces(reply, language: .spanish).joined(separator: " ").contains("La tabla está en pantalla."))
    }

    func testStartedOverWhenTheReplyIsReplaced() {
        XCTAssertFalse(SpeakableText.startedOver(previous: "", next: "Hello"))
        XCTAssertFalse(SpeakableText.startedOver(previous: "Let me check", next: "Let me check that for you."))
        XCTAssertTrue(SpeakableText.startedOver(previous: "Let me check", next: "Your flight leaves at 9."))
    }
}

final class TurnDetectorTests: XCTestCase {
    func testFinishesAfterQuietFollowingSpeech() {
        var detector = TurnDetector(silence: 0.8)
        var time = 0.0
        func feed(_ level: Double, for seconds: Double) -> TurnDetector.State {
            var state = TurnDetector.State.listening
            let end = time + seconds
            while time < end {
                state = detector.feed(level, at: time)
                if state != .listening { return state }
                time += 0.02
            }
            return state
        }
        XCTAssertEqual(feed(0.01, for: 0.5), .listening)
        XCTAssertEqual(feed(0.6, for: 1.0), .listening)
        XCTAssertEqual(feed(0.01, for: 0.5), .listening)
        XCTAssertEqual(feed(0.01, for: 0.5), .finished)
    }

    func testGivesUpWhenNothingIsSaid() {
        var detector = TurnDetector()
        var state = TurnDetector.State.listening
        var time = 0.0
        while state == .listening, time < 10 {
            state = detector.feed(0.02, at: time)
            time += 0.05
        }
        XCTAssertEqual(state, .noSpeech)
        XCTAssertEqual(time, 8, accuracy: 0.1)
    }

    private func quietAfterSpeech(_ detector: inout TurnDetector) -> TimeInterval? {
        var time = 0.0
        for _ in 0..<25 { _ = detector.feed(0.01, at: time); time += 0.02 }
        for _ in 0..<50 { _ = detector.feed(0.6, at: time); time += 0.02 }
        let stopped = time
        while time < stopped + 10 {
            if detector.feed(0.01, at: time) == .finished { return time - stopped }
            time += 0.02
        }
        return nil
    }

    func testTheDefaultPauseWaitsLongerThanTheOldOne() throws {
        var detector = TurnDetector()
        let waited = try XCTUnwrap(quietAfterSpeech(&detector))
        XCTAssertEqual(waited, VoicePause.medium.seconds, accuracy: 0.1)
        XCTAssertGreaterThan(waited, 1.2)
    }

    func testALongPauseWaitsLonger() throws {
        var detector = TurnDetector(silence: VoicePause.long.seconds)
        XCTAssertEqual(try XCTUnwrap(quietAfterSpeech(&detector)), 2.5, accuracy: 0.1)
    }

    func testHoldToTalkNeverEndsOnSilence() {
        var detector = TurnDetector(handsFree: false)
        XCTAssertNil(quietAfterSpeech(&detector))
        var quiet = TurnDetector(handsFree: false)
        var time = 0.0
        while time < 20 {
            XCTAssertEqual(quiet.feed(0.01, at: time), .listening)
            time += 0.05
        }
    }

    func testAClickIsNotSpeech() {
        var detector = TurnDetector()
        var time = 0.0
        for _ in 0..<20 { _ = detector.feed(0.01, at: time); time += 0.02 }
        _ = detector.feed(0.9, at: time)
        time += 0.02
        var state = TurnDetector.State.listening
        while state == .listening, time < 3 {
            state = detector.feed(0.01, at: time)
            time += 0.02
        }
        XCTAssertEqual(state, .listening)
    }
}

@MainActor
final class VoiceModeModelTests: XCTestCase {
    func testSpokenMessageIsSentAndTheReplyFollowed() async throws {
        let id = UUID()
        let api = FakeVoiceAPI(conversationID: id)
        let model = VoiceModeModel(conversationID: id, conversation: nil, api: api, language: .english, autoListen: false)
        model.toggleMute()
        await model.start()
        await model.submit("  What's on my calendar?  ")
        XCTAssertEqual(api.sent, ["What's on my calendar?"])
        XCTAssertEqual(model.said, "What's on my calendar?")
        XCTAssertEqual(model.conversation?.messages.last?.status, .complete)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.rest, .replied)
        XCTAssertTrue(model.canReplay)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.heading, .headingAgain)
        model.close()
    }

    func testAFailedReplyShowsAnError() async {
        let id = UUID()
        let api = FakeVoiceAPI(conversationID: id)
        api.finalStatus = "failed"
        let model = VoiceModeModel(conversationID: id, conversation: nil, api: api, language: .english, autoListen: false)
        model.toggleMute()
        await model.start()
        await model.submit("Hello")
        XCTAssertEqual(model.error, .errorReply)
        XCTAssertEqual(model.orbState, .error)
        model.close()
    }

    func testPreferencesAreSavedAndDefaultToAMediumPause() {
        let defaults = UserDefaults(suiteName: "voice-prefs-\(UUID().uuidString)")!
        let first = VoicePreferences(defaults: defaults)
        XCTAssertEqual(first.pause, .medium)
        XCTAssertFalse(first.holdToTalk)
        first.pause = .long
        first.holdToTalk = true
        let again = VoicePreferences(defaults: defaults)
        XCTAssertEqual(again.pause, .long)
        XCTAssertTrue(again.holdToTalk)
    }

    func testHoldToTalkDoesNotOpenTheMicrophoneOnItsOwn() async {
        let id = UUID()
        let api = FakeVoiceAPI(conversationID: id)
        let defaults = UserDefaults(suiteName: "voice-hold-\(UUID().uuidString)")!
        let preferences = VoicePreferences(defaults: defaults)
        preferences.holdToTalk = true
        let model = VoiceModeModel(conversationID: id, conversation: nil, api: api, language: .english, preferences: preferences, autoListen: true)
        model.toggleMute()
        await model.start()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.hint, .hintHoldStart)
        XCTAssertEqual(model.orbLabel, .orbHold)
        // Letting go without a press does nothing.
        model.pressEnded()
        XCTAssertEqual(model.phase, .idle)
        model.close()
    }

    func testSpanishWords() {
        XCTAssertEqual(VoiceText.headingListening.text(.spanish), "Te escucho")
        XCTAssertEqual(VoiceText.replay.text(.spanish), "Repetir respuesta")
        for key in VoiceText.allCases {
            XCTAssertFalse(key.text(.english).isEmpty, "\(key)")
            XCTAssertFalse(key.text(.spanish).isEmpty, "\(key)")
        }
    }
}

final class SpokenDecisionTests: XCTestCase {
    func testClearYesAndNo() {
        XCTAssertEqual(SpokenDecision.parse("Yes"), true)
        XCTAssertEqual(SpokenDecision.parse("yeah go ahead"), true)
        XCTAssertEqual(SpokenDecision.parse("Sí, adelante"), true)
        XCTAssertEqual(SpokenDecision.parse("No."), false)
        XCTAssertEqual(SpokenDecision.parse("not now"), false)
        XCTAssertEqual(SpokenDecision.parse("Cancélalo"), false)
    }

    func testMixedOrLongAnswersNeverApprove() {
        XCTAssertNil(SpokenDecision.parse("don't do it"))
        XCTAssertNil(SpokenDecision.parse("yes no"))
        XCTAssertNil(SpokenDecision.parse("send it to Marta but change the subject first please"))
        XCTAssertNil(SpokenDecision.parse("what's the weather"))
        XCTAssertNil(SpokenDecision.parse(""))
    }
}

@MainActor
final class VoiceApprovalTests: XCTestCase {
    func testWaitingApprovalShowsAndCanBeApproved() async throws {
        let id = UUID()
        let api = FakeVoiceAPI(conversationID: id)
        api.waitingAction = true
        let model = VoiceModeModel(conversationID: id, conversation: nil, api: api, language: .english, autoListen: false)
        model.toggleMute()
        await model.start()
        XCTAssertEqual(model.pendingAction?.title, "Send email to Marta")
        XCTAssertTrue(model.awaitingDecision)
        XCTAssertEqual(model.heading, .askHeading)
        model.decide(true)
        for _ in 0..<50 where model.decidingAction || model.pendingAction?.status == .pending {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(api.decisions, [true])
        XCTAssertEqual(model.pendingAction?.status, .completed)
        XCTAssertFalse(model.awaitingDecision)
        model.close()
    }
}

/// A voice server that answers one message: running on the first poll, finished on the second.
final class FakeVoiceAPI: AdaVoiceAPI, AdaActionsAPI, @unchecked Sendable {
    var waitingAction = false
    var decisions: [Bool] = []
    let actionID = UUID()

    func actions(conversationID: UUID) async throws -> [ActionRequest] {
        waitingAction ? [action(status: .pending)] : []
    }

    func decide(actionID: UUID, approve: Bool, conversationID: UUID) async throws -> [ActionRequest] {
        decisions.append(approve)
        waitingAction = false
        return [action(status: approve ? .completed : .denied)]
    }

    func action(status: ActionRequest.Status) -> ActionRequest {
        ActionRequest(id: actionID, conversationID: conversationID, kind: "connectorWrite", title: "Send email to Marta",
                      detail: "Gmail: send “Supplier calls on Thursday” to marta@example.com.", toolName: "gmail_send",
                      status: status, createdAt: Date(), expiresAt: Date().addingTimeInterval(900), result: nil, automatic: nil)
    }

    let conversationID: UUID
    var sent: [String] = []
    var finalStatus = "complete"
    private var polls = 0
    private let userID = UUID()
    private let replyID = UUID()

    init(conversationID: UUID) { self.conversationID = conversationID }

    func voiceSetup() async throws -> VoiceSetupInfo { .none }

    func sendSpokenMessage(_ text: String, conversationID: UUID) async throws -> Conversation {
        sent.append(text)
        return try conversation(reply: nil)
    }

    func voiceConversation(id: UUID) async throws -> (Conversation, [UUID: VoiceReplyExtras]) {
        polls += 1
        let reply = polls == 1 ? ("Let me check your calendar", "running") : ("You have two meetings today. The first is at ten.", finalStatus)
        return (try conversation(reply: reply), [:])
    }

    func transcribe(_ audio: Data, mimeType: String, conversationID: UUID) async throws -> String { "" }
    func speech(for text: String, conversationID: UUID, language: AppLanguage) async throws -> Data { Data() }

    func conversation(reply: (String, String)?) throws -> Conversation {
        var messages: [[String: Any]] = [["id": userID.uuidString, "role": "user", "text": sent.last ?? "", "createdAt": "2026-12-28T03:00:00Z", "status": "complete"]]
        if let reply {
            messages.append(["id": replyID.uuidString, "role": "assistant", "text": reply.0, "createdAt": "2026-12-28T03:00:01Z", "status": reply.1])
        }
        let json: [String: Any] = [
            "id": conversationID.uuidString, "ownerID": "owner", "title": "Voice", "projectName": "Personal",
            "createdAt": "2026-12-28T03:00:00Z", "updatedAt": "2026-12-28T03:00:01Z", "messages": messages,
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Conversation.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
