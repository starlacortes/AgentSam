import Foundation
import Observation

/// How long Ada waits, once someone goes quiet, before she takes it that they've finished.
enum VoicePause: String, CaseIterable, Identifiable {
    case short, medium, long

    var id: String { rawValue }

    /// Seconds of quiet after speaking that end the turn. The web's voice mode uses the same values.
    var seconds: TimeInterval {
        switch self {
        case .short: 0.8
        case .medium: 1.5
        case .long: 2.5
        }
    }

    var label: VoiceText {
        switch self {
        case .short: .pauseShort
        case .medium: .pauseMedium
        case .long: .pauseLong
        }
    }
}

/// The person's voice mode choices, kept on the iPhone: how long a pause ends their turn, and whether
/// they'd rather hold to talk and let go to send.
@MainActor
@Observable
final class VoicePreferences {
    static let pauseKey = "ada.voice.pause"
    static let holdToTalkKey = "ada.voice.holdToTalk"

    var pause: VoicePause {
        didSet { defaults.set(pause.rawValue, forKey: Self.pauseKey) }
    }

    var holdToTalk: Bool {
        didSet { defaults.set(holdToTalk, forKey: Self.holdToTalkKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pause = defaults.string(forKey: Self.pauseKey).flatMap(VoicePause.init(rawValue:)) ?? .medium
        holdToTalk = defaults.bool(forKey: Self.holdToTalkKey)
    }
}
