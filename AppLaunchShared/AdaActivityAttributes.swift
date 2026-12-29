import ActivityKit
import Foundation

/// The Lock Screen and Dynamic Island Live Activity: what Ada is doing in one chat, during voice mode
/// or while she works on a longer job. Compiled into the app (which starts and updates it) and the
/// AdaWidgets extension (which draws it, AppWidgets/AdaLiveActivityWidget.swift). Only short status text goes in here, never message content.
struct AdaActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Hashable, Sendable {
            case listening, thinking, speaking, working, needsApproval, done, failed
        }

        var phase: Phase
        /// The step label ("Searching Gmail") or the approval's title. Already in the person's language.
        var detail: String?
        /// When the current job started, for the running timer while Ada works.
        var since: Date
    }

    enum Kind: String, Codable, Hashable, Sendable { case voice, job }

    var conversationID: UUID
    var kind: Kind
    /// "en" or "es": the app's language when the activity started, so both ends use the same words.
    var language: String
}

/// The words and symbols for each phase, shared so the widget, VoiceOver and the tests agree.
enum AdaActivityText {
    static func isSpanish(_ language: String) -> Bool { language.lowercased().hasPrefix("es") }

    static func title(_ phase: AdaActivityAttributes.ContentState.Phase, language: String) -> String {
        let es = isSpanish(language)
        switch phase {
        case .listening: return es ? "Escuchando" : "Listening"
        case .thinking: return es ? "Pensando" : "Thinking"
        case .speaking: return es ? "Hablando" : "Speaking"
        case .working: return es ? "Trabajando" : "Working"
        case .needsApproval: return es ? "Necesita tu visto bueno" : "Needs your OK"
        case .done: return es ? "Lista" : "Done"
        case .failed: return es ? "Algo salió mal" : "Something went wrong"
        }
    }

    /// The short word for the Dynamic Island's compact side.
    static func short(_ phase: AdaActivityAttributes.ContentState.Phase, language: String) -> String {
        let es = isSpanish(language)
        switch phase {
        case .listening: return es ? "Oye" : "Hears"
        case .thinking: return es ? "Piensa" : "Thinks"
        case .speaking: return es ? "Habla" : "Talks"
        case .working: return es ? "Trabaja" : "Works"
        case .needsApproval: return es ? "¿Sí?" : "OK?"
        case .done: return es ? "Lista" : "Done"
        case .failed: return es ? "Error" : "Error"
        }
    }

    /// The line under the title when Ada didn't give a step label.
    static func fallbackDetail(_ phase: AdaActivityAttributes.ContentState.Phase, kind: AdaActivityAttributes.Kind, language: String) -> String {
        let es = isSpanish(language)
        switch phase {
        case .listening: return es ? "Habla con naturalidad" : "Go ahead, I’m listening"
        case .thinking: return es ? "Buscando tu respuesta" : "Finding your answer"
        case .speaking: return es ? "Respondiendo en voz alta" : "Answering out loud"
        case .working: return es ? "En ello" : "On it"
        case .needsApproval: return es ? "Abre Ada para decidir" : "Open Ada to decide"
        case .done: return kind == .voice ? (es ? "Respuesta lista" : "Answer ready") : (es ? "Tu respuesta está lista en Ada" : "Your answer is ready in Ada")
        case .failed: return es ? "Abre Ada para ver qué pasó" : "Open Ada to see what happened"
        }
    }

    /// Shown once the app hasn't updated the activity in a while (it was closed or the phone slept).
    static func stale(language: String) -> String {
        isSpanish(language) ? "Abre Ada para ver lo último" : "Open Ada for the latest"
    }

    static func symbol(_ phase: AdaActivityAttributes.ContentState.Phase) -> String {
        switch phase {
        case .listening: return "waveform"
        case .thinking: return "ellipsis"
        case .speaking: return "speaker.wave.2.fill"
        case .working: return "gearshape.2.fill"
        case .needsApproval: return "hand.raised.fill"
        case .done: return "checkmark"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    /// What VoiceOver reads for the whole activity.
    static func spoken(_ state: AdaActivityAttributes.ContentState, kind: AdaActivityAttributes.Kind, language: String) -> String {
        let detail = state.detail ?? fallbackDetail(state.phase, kind: kind, language: language)
        return "Ada, \(title(state.phase, language: language)). \(detail)"
    }
}
