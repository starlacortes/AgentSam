import AVFoundation
import Speech

/// Decides when someone has finished their turn, like the web's `createTurnDetector`: quiet for
/// `silence` after speaking ends the turn, and nothing said for `noSpeech` closes the microphone.
/// The speech threshold rises with a noisy room's background level. With `handsFree` off (hold to
/// talk) only the length cap ends the turn: letting go does the rest.
struct TurnDetector {
    enum State: Equatable { case listening, finished, noSpeech }

    var silence: TimeInterval = VoicePause.medium.seconds
    var threshold: Double = 0.12
    var noSpeech: TimeInterval = 8
    var minVoiced: TimeInterval = 0.12
    var maxLength: TimeInterval = 120
    var handsFree = true

    init(silence: TimeInterval = VoicePause.medium.seconds, handsFree: Bool = true) {
        self.silence = silence
        self.handsFree = handsFree
    }

    private var startedAt: TimeInterval?
    private var previous: TimeInterval?
    private var recent: [(at: TimeInterval, level: Double)] = []
    private var run: TimeInterval = 0
    private var lastVoice: TimeInterval?

    mutating func feed(_ level: Double, at now: TimeInterval) -> State {
        let start = startedAt ?? now
        startedAt = start
        let step = previous.map { now - $0 } ?? 0
        previous = now
        recent.append((now, level))
        recent.removeAll { now - $0.at > 3 }
        if now - start >= maxLength { return lastVoice == nil && handsFree ? .noSpeech : .finished }
        guard handsFree else { return .listening }
        // Learn the room for a moment before listening for words.
        guard now - start >= 0.3 else { return .listening }
        let sorted = recent.map(\.level).sorted()
        let floor = sorted[Int(Double(sorted.count - 1) * 0.2)]
        let loud = level >= max(threshold, floor * 1.8 + 0.04)
        run = loud ? run + step : 0
        // Once they have spoken, a shorter stretch keeps the turn going (a word after a pause).
        if run >= (lastVoice == nil ? minVoiced : minVoiced / 2) { lastVoice = now }
        if let lastVoice {
            return now - lastVoice >= silence ? .finished : .listening
        }
        return now - start >= noSpeech ? .noSpeech : .listening
    }
}

/// The microphone while Ada listens. Records to a file for the server's transcription, and, when the
/// server has none, transcribes on the iPhone instead. Ends on its own once the person stops talking,
/// unless they hold to talk.
@MainActor
final class VoiceListener {
    enum End {
        /// They finished talking. `audio` is the recording for the server; `transcript` is what the iPhone heard.
        case finished(audio: URL?, transcript: String)
        /// Nothing was said.
        case noSpeech
        case failed(VoiceText)
    }

    var onEnd: (End) -> Void = { _ in }
    var onTranscript: (String) -> Void = { _ in }
    private(set) var level: Double = 0
    private(set) var isRunning = false

    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var heard = ""
    private var detector = TurnDetector()
    private var startedAt = Date()
    private var ending = false

    /// Asks for the microphone and, when the iPhone will transcribe, speech recognition.
    static func requestAccess(onDevice: Bool) async -> VoiceText? {
        let mic = await AVAudioApplication.requestRecordPermission()
        guard mic else { return .errorMicDenied }
        guard onDevice else { return nil }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        return status == .authorized ? nil : .errorSpeechDenied
    }

    /// Opens the microphone. `record` keeps a file for the server; `onDevice` transcribes on the iPhone.
    /// `silence` is how long a pause ends the turn; with `handsFree` off, only `finish()` ends it.
    func start(language: AppLanguage, record: Bool, onDevice: Bool, silence: TimeInterval = VoicePause.medium.seconds, handsFree: Bool = true) throws {
        guard !isRunning else { return }
        ending = false
        heard = ""
        level = 0
        detector = TurnDetector(silence: silence, handsFree: handsFree)
        startedAt = Date()
        try VoiceAudioSession.activate()

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceListenerError.noMicrophone }

        if record {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ada-voice-\(UUID().uuidString).m4a")
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            fileURL = url
        }
        if onDevice, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == .spanish ? "es-ES" : "en-US")), recognizer.isAvailable {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, _ in
                guard let text = result?.bestTranscription.formattedString else { return }
                let isFinal = result?.isFinal ?? false
                Task { @MainActor in
                    guard let self else { return }
                    self.heard = text
                    self.onTranscript(text)
                    if isFinal, self.ending { self.deliver() }
                }
            }
        }

        let file = self.file
        let request = self.request
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            try? file?.write(from: buffer)
            request?.append(buffer)
            let peak = Self.peak(of: buffer)
            Task { @MainActor in self?.heardLevel(peak) }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    /// They tapped to finish: send what was said.
    func finish() {
        guard isRunning, !ending else { return }
        end()
    }

    /// Closes the microphone without sending anything.
    func cancel() {
        guard isRunning else { return }
        ending = true
        stopEngine()
        recognition?.cancel()
        cleanUp(removeFile: true)
    }

    private func heardLevel(_ peak: Double) {
        guard isRunning, !ending else { return }
        level = min(1, peak * 2)
        switch detector.feed(level, at: Date().timeIntervalSince(startedAt)) {
        case .listening: break
        case .finished: end()
        case .noSpeech:
            cancel()
            onEnd(.noSpeech)
        }
    }

    private func end() {
        ending = true
        stopEngine()
        guard let request else { return deliver() }
        // Let the iPhone finish its transcript; don't wait more than a moment for it.
        request.endAudio()
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            self?.deliver()
        }
    }

    private func deliver() {
        guard ending, isRunning || file != nil || request != nil else { return }
        let url = fileURL
        let transcript = heard
        recognition?.cancel()
        cleanUp(removeFile: false)
        onEnd(.finished(audio: url, transcript: transcript))
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        level = 0
    }

    private func cleanUp(removeFile: Bool) {
        isRunning = false
        file = nil
        if removeFile, let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        request = nil
        recognition = nil
    }

    nonisolated private static func peak(of buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        var peak: Float = 0
        for index in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channel[index])) }
        return Double(peak)
    }
}

enum VoiceListenerError: Error { case noMicrophone }

/// One audio session for listening and speaking, out of the speaker rather than the earpiece.
enum VoiceAudioSession {
    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .duckOthers])
        }
        try session.setActive(true)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
