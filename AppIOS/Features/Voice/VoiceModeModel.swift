import Foundation
import Observation

/// Voice mode, like the web's VoiceMode: tap the orb to talk, Ada answers out loud while the reply is
/// still being written, and the chat sits beside the orb. It opens listening, ends a turn on its own once
/// the person stops talking, and can replay the last answer.
@MainActor
@Observable
final class VoiceModeModel {
    enum Phase: Equatable { case idle, listening, thinking, speaking }
    /// Why the orb is idle, which decides the hint under it.
    enum Rest: Equatable { case start, replied, noSpeech, holdTip }

    /// While Ada works without saying anything, wait this long before a short acknowledgement.
    static let ackAfter: TimeInterval = 1.0
    /// If the server hasn't written an acknowledgement by now, say one of the app's own.
    static let ackFallback: TimeInterval = 2.6
    /// While Ada works quietly, say how it's going this often at most, and only a few times per answer.
    static let progressEvery: TimeInterval = 12
    static let maxProgressCues = 2
    /// A short pause between Ada going quiet and the microphone opening, so her voice isn't recorded.
    static let micAfterSpeech: Duration = .milliseconds(200)
    /// With hold to talk, a press shorter than this is a tap, not a message: nothing is sent.
    static let shortestHold: TimeInterval = 0.35

    private(set) var phase: Phase = .idle
    private(set) var rest: Rest = .start
    private(set) var error: VoiceText?
    var transcript = ""
    /// What they last said or typed, shown while Ada answers so they can check she heard them right.
    private(set) var said = ""
    private(set) var muted = false
    private(set) var canReplay = false
    private(set) var conversation: Conversation?
    /// What Ada is doing right now, such as "Searching Gmail"; nil while she isn't working.
    private(set) var activity: String?
    private(set) var setup: VoiceSetupInfo?
    /// True once the microphone and speech permissions are known to be usable.
    private(set) var canListen = true
    /// What Ada is saying right now, for the read-along caption.
    private(set) var speakingLine: String?
    /// An approval Ada is waiting on. Voice mode asks out loud and listens for a clear yes or no.
    private(set) var pendingAction: ActionRequest?
    private(set) var decidingAction = false
    /// When the current turn was sent, for the Live Activity's timer.
    private(set) var turnStartedAt = Date()
    /// True while the next thing they say answers the approval instead of being sent to Ada.
    private(set) var awaitingDecision = false

    let conversationID: UUID
    let language: AppLanguage
    /// How long a pause ends their turn, and whether they hold to talk.
    let preferences: VoicePreferences
    /// True while their finger is on the orb or the talk button, with hold to talk on.
    private(set) var holding = false
    private var holdStartedAt = Date()
    private let api: any AdaVoiceAPI
    private let actionsAPI: (any AdaActionsAPI)?
    private let conversationChanged: (Conversation) -> Void
    /// Voice mode opens listening; tests and screenshots turn that off.
    private let autoListen: Bool
    private let speaker = VoiceSpeaker()
    private let listener = VoiceListener()
    private var sending = false
    private var hushed = false
    private var active = false
    private var autoListened = false
    private var micTask: Task<Void, Never>?
    private var levelSource: (() -> Double)?
    /// What Ada said for the last reply, piece by piece, so Replay can read it the same way.
    private var spoken: [String] = []

    init(conversationID: UUID, conversation: Conversation?, api: any AdaVoiceAPI, actionsAPI: (any AdaActionsAPI)? = nil, language: AppLanguage = .preferred, preferences: VoicePreferences? = nil, autoListen: Bool = true, conversationChanged: @escaping (Conversation) -> Void = { _ in }) {
        self.autoListen = autoListen
        self.conversationID = conversationID
        self.conversation = conversation
        self.api = api
        self.actionsAPI = actionsAPI ?? (api as? any AdaActionsAPI)
        self.language = language
        self.preferences = preferences ?? VoicePreferences()
        self.conversationChanged = conversationChanged
        speaker.fetchAudio = { [api, conversationID] text, language in
            try await api.speech(for: text, conversationID: conversationID, language: language)
        }
        speaker.onChange = { [weak self] speaking in
            guard let self, self.active else { return }
            if speaking { self.closeMic() }
            self.phase = speaking ? .speaking : (self.sending || self.decidingAction ? .thinking : .idle)
            // Ada just asked "Should I go ahead?": listen for the answer.
            if !speaking, self.awaitingDecision, !self.sending, !self.muted, !self.holdToTalk { self.listenAfterSpeech() }
        }
        speaker.onSentence = { [weak self] line in self?.speakingLine = line }
        listener.onTranscript = { [weak self] text in
            guard let self, self.phase == .listening else { return }
            self.transcript = text
        }
        listener.onEnd = { [weak self] end in self?.listeningEnded(end) }
    }

    private var serverListens: Bool { setup?.stt != nil }
    var holdToTalk: Bool { preferences.holdToTalk }
    private var serverSpeaks: Bool { setup?.tts != nil }

    /// How loud things are right now (the microphone while listening, Ada while speaking), 0 to 1.
    func level() -> Double {
        switch phase {
        case .listening: listener.level
        case .speaking: speaker.level()
        default: 0
        }
    }

    // MARK: - Lifecycle

    /// Learns which voice services the server has, then opens listening once: voice mode is for talking.
    func start() async {
        active = true
        setup = (try? await api.voiceSetup()) ?? VoiceSetupInfo.none
        // An approval already waiting shows right away, without Ada saying it again.
        await checkActions(announce: false)
        // Hold to talk waits for a press instead of opening the microphone.
        guard active, autoListen, !autoListened, !holdToTalk else { return }
        autoListened = true
        if phase == .idle, transcript.isEmpty { await openMic() }
    }

    func close() {
        active = false
        micTask?.cancel()
        listener.cancel()
        speaker.stop()
        VoiceAudioSession.deactivate()
    }

    // MARK: - The orb

    /// Tap to talk, tap again to finish. Tapping while Ada speaks cuts her off and listens; while she is
    /// still writing the reply it only stops her talking, since a new message can't go until she finishes.
    func orbTapped() {
        autoListened = true
        if phase == .listening {
            if micTask != nil || !listener.isRunning { return stopListening() }
            listener.finish()
            return
        }
        if sending || decidingAction { return hush() }
        guard micTask == nil else { return }
        let wasSpeaking = speaker.speaking
        speaker.stop()
        guard wasSpeaking else {
            Task { await openMic() }
            return
        }
        // Give the speaker a moment to go quiet, so the end of Ada's sentence isn't recorded.
        phase = .listening
        micTask = Task { [weak self] in
            try? await Task.sleep(for: Self.micAfterSpeech)
            guard let self, !Task.isCancelled else { return }
            self.micTask = nil
            if self.active, !self.sending { await self.openMic() }
        }
    }

    /// Hold to talk: a finger goes down on the orb or the talk button. Opens the microphone, cutting
    /// Ada off if she is talking; while she is still writing the reply it only stops her voice.
    func pressBegan() {
        guard holdToTalk, !holding else { return }
        autoListened = true
        holding = true
        holdStartedAt = Date()
        if phase == .listening || micTask != nil { return }
        if sending || decidingAction { return hush() }
        let wasSpeaking = speaker.speaking
        speaker.stop()
        guard wasSpeaking else {
            Task { await openMic() }
            return
        }
        phase = .listening
        micTask = Task { [weak self] in
            try? await Task.sleep(for: Self.micAfterSpeech)
            guard let self, !Task.isCancelled else { return }
            self.micTask = nil
            if self.active, !self.sending, self.holding { await self.openMic() }
        }
    }

    /// Hold to talk: the finger lifts. Sends what was said, unless it was only a tap.
    func pressEnded() {
        guard holding else { return }
        holding = false
        guard phase == .listening else { return }
        if micTask != nil || !listener.isRunning || Date().timeIntervalSince(holdStartedAt) < Self.shortestHold {
            stopListening()
            rest = .holdTip
            return
        }
        listener.finish()
    }

    var orbLabel: VoiceText {
        if holdToTalk, phase != .listening, phase != .speaking { return .orbHold }
        switch phase {
        case .listening: return .orbFinish
        case .speaking: return sending ? .orbStopSpeaking : .orbStopAndTalk
        default: return .orbStart
        }
    }

    var orbDisabled: Bool { phase == .thinking }

    var orbState: AdaOrb.State {
        if error != nil, phase == .idle { return .error }
        switch phase {
        case .idle: return .idle
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        }
    }

    // MARK: - Words under the orb

    var stateLabel: VoiceText {
        switch orbState {
        case .listening: .stateListening
        case .thinking: .stateThinking
        case .speaking: .stateSpeaking
        case .error: .stateError
        case .idle: .stateReady
        }
    }

    var heading: VoiceText {
        if awaitingDecision, phase != .thinking { return .askHeading }
        switch phase {
        case .listening: return .headingListening
        case .thinking: return .headingThinking
        case .speaking: return sending && !canReplay ? .headingThinking : .headingFound
        case .idle: return rest == .replied ? .headingAgain : .headingStart
        }
    }

    var hint: VoiceText? {
        if awaitingDecision, phase == .listening || phase == .idle { return .askHint }
        switch phase {
        case .listening: return holdToTalk ? .hintHoldListening : .hintListening
        case .idle:
            if !canListen { return .hintKeyboardOnly }
            if holdToTalk { return rest == .holdTip ? .hintHoldTip : .hintHoldStart }
            switch rest {
            case .holdTip: return .hintStart
            case .replied: return .hintReplied
            case .noSpeech: return .hintNoSpeech
            case .start: return .hintStart
            }
        default: return nil
        }
    }

    /// The status pill: the server's current step while Ada works, or a plain fallback.
    var working: String? {
        if let activity, !activity.isEmpty { return activity }
        return phase == .thinking ? VoiceText.thinking.text(language) : nil
    }

    var showReplay: Bool { canReplay && phase != .thinking && !awaitingDecision }

    /// The read-along caption: what you're saying, what Ada is saying, or what you last said.
    var caption: (speaker: VoiceText, text: String)? {
        if phase == .listening, !transcript.isEmpty { return (.captionYou, transcript) }
        if phase == .speaking, let speakingLine { return (.captionAda, speakingLine) }
        if !said.isEmpty, phase != .listening { return (.captionYou, said) }
        return nil
    }

    var canSendTyped: Bool { phase != .thinking && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: - Controls

    func toggleMute() {
        muted.toggle()
        if muted { speaker.stop() }
    }

    /// Reads Ada's last reply again, through the same voice.
    func replay() {
        guard !spoken.isEmpty, !sending else { return }
        stopListening()
        speaker.stop()
        error = nil
        let language = SpeakableText.language(of: spoken.joined(separator: " "), fallback: self.language)
        for piece in spoken { speaker.enqueue(piece, language: language, useServer: serverSpeaks) }
    }

    /// Stops Ada talking. Mid-reply, the rest of that reply stays quiet too (it is still on screen).
    func hush() {
        if sending { hushed = true }
        speaker.stop()
    }

    /// Typing means they'd rather not talk: close the microphone, keeping what is in the box.
    func typing() {
        autoListened = true
        guard phase == .listening else { return }
        let draft = transcript
        stopListening()
        transcript = draft
    }

    func sendTyped() {
        let text = transcript
        Task { await submit(text) }
    }

    // MARK: - Listening

    private func openMic() async {
        // Never record over Ada, over a message on its way, or twice at once.
        guard active, !speaker.speaking, !sending, !listener.isRunning else { return }
        error = nil
        transcript = ""
        let onDevice = !serverListens
        if let denied = await VoiceListener.requestAccess(onDevice: onDevice) {
            canListen = false
            phase = .idle
            error = denied
            return
        }
        guard active, !speaker.speaking, !sending else { return }
        do {
            // Released while the microphone was still opening (or the permission prompt was up).
            if holdToTalk, !holding {
                phase = .idle
                return
            }
            try listener.start(language: language, record: serverListens, onDevice: onDevice, silence: preferences.pause.seconds, handsFree: !holdToTalk)
            canListen = true
            phase = .listening
            VoiceHaptics.listening()
        } catch {
            phase = .idle
            self.error = .errorMicUnavailable
        }
    }

    private func stopListening() {
        micTask?.cancel()
        micTask = nil
        listener.cancel()
        transcript = ""
        if phase == .listening { phase = .idle }
    }

    private func closeMic() {
        if listener.isRunning || micTask != nil { stopListening() }
    }

    private func listeningEnded(_ end: VoiceListener.End) {
        guard active else { return }
        switch end {
        case .noSpeech:
            phase = .idle
            rest = .noSpeech
        case .failed(let reason):
            phase = .idle
            error = reason
        case .finished(let audio, let heard):
            Task { await transcribeAndSend(audio: audio, heard: heard) }
        }
    }

    // MARK: - Approvals

    /// Looks for an approval Ada is waiting on. With `announce`, Ada asks about it out loud.
    func checkActions(announce: Bool) async {
        guard let actionsAPI, active else { return }
        guard let list = try? await actionsAPI.actions(conversationID: conversationID), active else { return }
        let waiting = list.filter(\.isWaiting).sorted { $0.createdAt < $1.createdAt }.first
        if let current = pendingAction, let updated = list.first(where: { $0.id == current.id }) {
            pendingAction = updated
            if updated.isWaiting { return }
        }
        guard let waiting else {
            if pendingAction?.isWaiting != true { awaitingDecision = false }
            return
        }
        let isNew = pendingAction?.id != waiting.id
        pendingAction = waiting
        awaitingDecision = true
        guard isNew, announce else { return }
        let question = waiting.title.trimmingCharacters(in: CharacterSet(charactersIn: " .")) + ". " + VoiceText.askHeading.text(language)
        if muted {
            listenAfterSpeech()
        } else {
            speaker.enqueue(question, language: language, useServer: serverSpeaks)
        }
    }

    /// Approves (runs it once) or denies the waiting approval.
    func decide(_ approve: Bool) {
        guard let action = pendingAction, action.isWaiting, !decidingAction, let actionsAPI else { return }
        stopListening()
        speaker.stop()
        awaitingDecision = false
        decidingAction = true
        error = nil
        phase = .thinking
        Task {
            defer { decidingAction = false }
            do {
                let list = try await actionsAPI.decide(actionID: action.id, approve: approve, conversationID: conversationID)
                guard active else { return }
                pendingAction = list.first(where: { $0.id == action.id }) ?? action
                approve ? VoiceHaptics.sent() : VoiceHaptics.listening()
                phase = .idle
                if !muted { speaker.enqueue((approve ? VoiceText.approvedSpoken : .deniedSpoken).text(language), language: language, useServer: serverSpeaks) }
                if let (conversation, _) = try? await api.voiceConversation(id: conversationID) { show(conversation) }
                await checkActions(announce: true)
            } catch {
                guard active else { return }
                phase = .idle
                awaitingDecision = pendingAction?.isWaiting == true
                self.error = .errorReply
            }
        }
    }

    private func listenAfterSpeech() {
        guard micTask == nil, !listener.isRunning, canListen else { return }
        micTask = Task { [weak self] in
            try? await Task.sleep(for: Self.micAfterSpeech)
            guard let self, !Task.isCancelled else { return }
            self.micTask = nil
            if self.active, !self.sending, !self.speaker.speaking { await self.openMic() }
        }
    }

    private func answerDecision(_ text: String) {
        transcript = text
        switch SpokenDecision.parse(text) {
        case .some(let approve): decide(approve)
        case .none:
            phase = .idle
            error = .askUnclear
        }
    }

    private func transcribeAndSend(audio: URL?, heard: String) async {
        phase = .thinking
        var text = heard
        if let audio {
            defer { try? FileManager.default.removeItem(at: audio) }
            do {
                let data = try Data(contentsOf: audio)
                if data.count > 1000 {
                    text = try await api.transcribe(data, mimeType: "audio/mp4", conversationID: conversationID)
                }
            } catch {
                guard active else { return }
                phase = .idle
                self.error = .errorHearing
                return
            }
        }
        guard active else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .idle
            error = .errorHearing
            return
        }
        if awaitingDecision { return answerDecision(text) }
        transcript = text
        await submit(text)
    }

    // MARK: - Sending and speaking the answer

    /// Sends the answers tapped on a choice card, so Ada answers out loud. `text` is shown as said.
    func answerChoice(_ reply: ChoiceReply, text: String) async {
        await submit(text, choice: reply)
    }

    /// True while a message is on its way, so a choice card waits.
    var isSending: Bool { sending }

    /// Sends a message and speaks the answer as it is written.
    func submit(_ raw: String, choice: ChoiceReply? = nil) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, active else { return }
        autoListened = true
        stopListening()
        speaker.stop()
        sending = true
        hushed = false
        spoken = []
        canReplay = false
        said = text
        transcript = ""
        error = nil
        turnStartedAt = Date()
        phase = .thinking
        VoiceHaptics.sent()
        defer {
            sending = false
            activity = nil
        }
        do {
            let sent = if let choice, let choiceAPI = api as? any AdaChoiceAPI {
                try await choiceAPI.sendChoice(choice, text: text, conversationID: conversationID, spoken: true)
            } else {
                try await api.sendSpokenMessage(text, conversationID: conversationID)
            }
            show(sent)
            let answer = try await followReply(after: sent)
            guard active else { return }
            guard let answer, answer.status == .complete, !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                phase = speaker.speaking ? .speaking : .idle
                error = .errorReply
                return
            }
            rest = .replied
            if !speaker.speaking { phase = .idle }
            await checkActions(announce: true)
        } catch {
            guard active else { return }
            phase = .idle
            self.error = .errorReply
        }
    }

    /// Polls the conversation while Ada writes, speaking each finished sentence as it arrives.
    private func followReply(after sent: Conversation) async throws -> ConversationMessage? {
        let knownIDs = Set(sent.messages.filter { $0.role == .assistant && $0.status != .running }.map(\.id))
        var stream = SpeechStream(language: language)
        let startedAt = Date()
        for attempt in 0..<700 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 150 : 250))
            guard active else { return nil }
            let (conversation, extras) = try await api.voiceConversation(id: conversationID)
            show(conversation)
            guard let answer = conversation.messages.last, answer.role == .assistant, !knownIDs.contains(answer.id) else { continue }
            let running = answer.status == .running
            activity = running ? Self.currentActivity(of: answer) : nil
            if running, attempt % 4 == 3 { await checkActions(announce: false) }
            speak(answer, extras: extras[answer.id], stream: &stream, startedAt: startedAt)
            if !running { return answer }
        }
        return nil
    }

    private struct SpeechStream {
        var from = 0
        var previous = ""
        var replyLanguage: AppLanguage?
        var spoke = false
        var acknowledged = false
        var lastVoiced = Date()
        var cues = 0
        var lastCue: String?
        let language: AppLanguage
        init(language: AppLanguage) { self.language = language }
    }

    private func speak(_ answer: ConversationMessage, extras: VoiceReplyExtras?, stream: inout SpeechStream, startedAt: Date) {
        let final = answer.status != .running
        // While nothing of the answer is ready, let them know she's on it, then how it's going.
        if !stream.spoke, !final, !speaker.speaking {
            let waited = Date().timeIntervalSince(startedAt)
            if !stream.acknowledged, waited >= Self.ackAfter, extras?.acknowledgement != nil || waited >= Self.ackFallback {
                stream.acknowledged = true
                fill(extras?.acknowledgement ?? VoiceText.fallbackAck(language), stream: &stream)
            } else if stream.acknowledged, stream.cues < Self.maxProgressCues, Date().timeIntervalSince(stream.lastVoiced) >= Self.progressEvery {
                if activity != stream.lastCue || stream.cues == 0 {
                    stream.cues += 1
                    stream.lastCue = activity
                    fill(VoiceText.progressCue(language, activity: activity), stream: &stream)
                }
            }
        }
        // A voice reply is read in full, so the chat and the voice say the same thing. Older replies kept a separate spoken part.
        let source = extras?.speech ?? answer.text
        let done = final || extras?.speech != nil
        if SpeakableText.startedOver(previous: stream.previous, next: source) {
            stream.from = 0
            stream.replyLanguage = nil
        }
        stream.previous = source
        let words = stream.replyLanguage ?? SpeakableText.language(of: source, fallback: language)
        while let next = SpeakableText.next(in: source, from: stream.from, final: done, language: words) {
            stream.from = next.end
            stream.replyLanguage = words
            guard !next.text.isEmpty else { continue }
            stream.spoke = true
            say(next.text, language: words)
        }
        if final, !stream.spoke, answer.status == .complete {
            stream.spoke = true
            say(VoiceText.readyInChat.text(language), language: language)
        }
    }

    /// Remembers a piece of the reply for Replay, and speaks it unless Ada is muted.
    private func say(_ text: String, language: AppLanguage) {
        spoken.append(text)
        canReplay = true
        if !muted, !hushed { speaker.enqueue(text, language: language, useServer: serverSpeaks) }
    }

    /// A short filler line while Ada works. Not part of the answer, so Replay skips it.
    private func fill(_ line: String, stream: inout SpeechStream) {
        guard !muted, !hushed else { return }
        stream.lastVoiced = Date()
        speaker.enqueue(line, language: language, useServer: serverSpeaks)
    }

    private func show(_ conversation: Conversation) {
        guard conversation.id == conversationID else { return }
        self.conversation = conversation
        conversationChanged(conversation)
    }

    #if DEBUG
    /// Puts the screen in one state without a microphone or server, for screenshots and previews.
    func showcase(phase: Phase, rest: Rest = .start, said: String = "", transcript: String = "", activity: String? = nil, canReplay: Bool = false, error: VoiceText? = nil, speakingLine: String? = nil, pendingAction: ActionRequest? = nil) {
        self.speakingLine = speakingLine
        self.pendingAction = pendingAction
        self.awaitingDecision = pendingAction?.isWaiting == true
        self.phase = phase
        self.rest = rest
        self.said = said
        self.transcript = transcript
        self.activity = activity
        self.canReplay = canReplay
        self.error = error
    }
    #endif

    /// What the Lock Screen Live Activity shows for voice mode right now; nil before the first turn.
    var liveActivityState: AdaActivityAttributes.ContentState? {
        LiveActivityFeed.voice(phase: phase, rest: rest, failed: error != nil, activity: activity, approval: pendingAction, since: turnStartedAt)
    }

    nonisolated static func currentActivity(of message: ConversationMessage) -> String? {
        message.steps?.last(where: { $0.state == "working" })?.label
            ?? message.activity.last(where: { $0.state != "done" })?.summary
    }
}
