import AVFoundation

/// Reads Ada's reply aloud, one sentence after another. Uses the server's voice when it has one, and the
/// iPhone's own voice otherwise or when a sentence can't be fetched. Sentences are fetched in order, ahead
/// of playback, so the next one is ready when the current one ends.
@MainActor
final class VoiceSpeaker: NSObject {
    /// Called with true when Ada starts talking and false once everything queued has been said.
    var onChange: (Bool) -> Void = { _ in }
    /// Fetches the server's voice for one sentence. Nil means the iPhone's own voice reads everything.
    var fetchAudio: ((String, AppLanguage) async throws -> Data)?

    private(set) var speaking = false
    /// The sentence being said right now, for the caption under the orb.
    private(set) var currentText: String?
    /// Called when the sentence being said changes.
    var onSentence: (String?) -> Void = { _ in }

    private struct Item {
        var text: String
        var language: AppLanguage
        var audio: Task<Data?, Never>?
    }

    private var queue: [Item] = []
    private var lastFetch: Task<Data?, Never>?
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var playing = false
    private var generation = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Adds a sentence to say after the ones already queued.
    func enqueue(_ text: String, language: AppLanguage, useServer: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var item = Item(text: text, language: language)
        if useServer, let fetchAudio {
            let previous = lastFetch
            let task = Task<Data?, Never> {
                // One request at a time, in order, so the voice server isn't flooded.
                _ = await previous?.value
                guard !Task.isCancelled else { return nil }
                return try? await fetchAudio(text, language)
            }
            lastFetch = task
            item.audio = task
        }
        queue.append(item)
        setSpeaking(true)
        pump()
    }

    /// Stops talking now and forgets everything queued.
    func stop() {
        generation += 1
        for item in queue { item.audio?.cancel() }
        queue.removeAll()
        lastFetch?.cancel()
        lastFetch = nil
        player?.stop()
        player = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        playing = false
        setCurrent(nil)
        setSpeaking(false)
    }

    /// How loud Ada is right now, 0 to 1. Zero for the iPhone's own voice, which can't be metered:
    /// the orb then sways on its own instead of following the level.
    func level() -> Double {
        guard let player, player.isPlaying else { return 0 }
        player.updateMeters()
        let power = Double(player.averagePower(forChannel: 0))
        return min(1, max(0, (power + 45) / 40))
    }

    private func pump() {
        guard !playing else { return }
        guard !queue.isEmpty else {
            setCurrent(nil)
            setSpeaking(false)
            return
        }
        playing = true
        let item = queue.removeFirst()
        let current = generation
        Task { [weak self] in
            let data = await item.audio?.value
            guard let self, current == self.generation else { return }
            self.setCurrent(item.text)
            if let data, self.play(data) { return }
            self.speakWithSystemVoice(item.text, language: item.language)
        }
    }

    private func play(_ data: Data) -> Bool {
        guard let player = try? AVAudioPlayer(data: data) else { return false }
        player.delegate = self
        player.isMeteringEnabled = true
        self.player = player
        return player.play()
    }

    private func speakWithSystemVoice(_ text: String, language: AppLanguage) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language == .spanish ? "es-ES" : "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    private func finishedOne() {
        player = nil
        playing = false
        pump()
    }

    private func setCurrent(_ text: String?) {
        guard currentText != text else { return }
        currentText = text
        onSentence(text)
    }

    private func setSpeaking(_ value: Bool) {
        guard speaking != value else { return }
        speaking = value
        onChange(value)
    }
}

extension VoiceSpeaker: AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.player else { return }
            self.finishedOne()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard player === self.player else { return }
            self.finishedOne()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.playing, self.player == nil else { return }
            self.finishedOne()
        }
    }
}
