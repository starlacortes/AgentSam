import Foundation

/// Voice mode's words in English and Spanish, the same lines the web's voice mode uses.
/// The voice screen follows the iPhone's language, since Ada also listens and speaks in it.
enum VoiceText: String, CaseIterable {
    case title, subtitle
    case stateReady, stateListening, stateThinking, stateSpeaking, stateError
    case headingStart, headingListening, headingThinking, headingFound, headingAgain
    case hintListening, hintStart, hintReplied, hintNoSpeech, hintKeyboardOnly
    case orbStart, orbFinish, orbStopAndTalk, orbStopSpeaking
    case replay, stop, mute, unmute, finishSpeaking, returnToChat
    case typePlaceholder, typeLabel, send
    case thinking, you, conversation
    case errorHearing, errorReply, errorMicDenied, errorMicUnavailable, errorSpeechDenied
    case readyInChat
    case openVoice
    case approveOnce, deny, approvalRunsOnce, approvalCard
    case statusWaiting, statusRunning, statusDone, statusDenied, statusExpired, statusFailed, statusAutomatic
    case askHeading, askHint, askUnclear, approvedSpoken, deniedSpoken, chat, typeInstead, finishAndSend, startTalking, captionYou, captionAda
    case settings, pauseHeading, pauseShort, pauseMedium, pauseLong, holdToTalk
    case orbHold, hintHoldStart, hintHoldListening, hintHoldTip

    func text(_ language: AppLanguage = .preferred) -> String {
        let pair = Self.table[self] ?? ("", "")
        return language == .spanish ? pair.es : pair.en
    }

    private static let table: [VoiceText: (en: String, es: String)] = [
        .title: ("Voice with Ada", "Voz con Ada"),
        .subtitle: ("One conversation, brought to life", "Una conversación que cobra vida"),
        .stateReady: ("Ready", "Lista"),
        .stateListening: ("Listening…", "Escuchando…"),
        .stateThinking: ("Thinking…", "Pensando…"),
        .stateSpeaking: ("Speaking", "Hablando"),
        .stateError: ("Something went wrong", "Algo salió mal"),
        .headingStart: ("What can I help with?", "¿En qué puedo ayudarte?"),
        .headingListening: ("I’m listening", "Te escucho"),
        .headingThinking: ("Finding your answer", "Buscando tu respuesta"),
        .headingFound: ("Here’s what I found", "Esto es lo que encontré"),
        .headingAgain: ("Anything else?", "¿Algo más?"),
        .hintListening: ("Speak naturally. I’ll send your message when you finish.", "Habla con naturalidad. Enviaré tu mensaje cuando termines."),
        .hintStart: ("Tap the orb to talk, or use the keyboard below.", "Toca el orbe para hablar o usa el teclado de abajo."),
        .hintReplied: ("Tap the orb to reply.", "Toca el orbe para responder."),
        .hintNoSpeech: ("I stopped listening. Tap the orb when you’re ready.", "Dejé de escuchar. Toca el orbe cuando quieras."),
        .hintKeyboardOnly: ("Use the keyboard below.", "Usa el teclado de abajo."),
        .orbStart: ("Start listening", "Empezar a escuchar"),
        .orbFinish: ("Finish speaking", "Terminar de hablar"),
        .orbStopAndTalk: ("Stop Ada and talk", "Interrumpir a Ada y hablar"),
        .orbStopSpeaking: ("Stop speaking", "Detener la voz"),
        .replay: ("Replay answer", "Repetir respuesta"),
        .stop: ("Stop", "Detener"),
        .mute: ("Mute Ada", "Silenciar a Ada"),
        .unmute: ("Unmute Ada", "Activar la voz de Ada"),
        .finishSpeaking: ("Finish speaking", "Terminar de hablar"),
        .returnToChat: ("Return to chat", "Volver al chat"),
        .typePlaceholder: ("Type a message to Ada…", "Escribe un mensaje a Ada…"),
        .typeLabel: ("Message Ada with your keyboard", "Escribe un mensaje a Ada con el teclado"),
        .send: ("Send message", "Enviar mensaje"),
        .thinking: ("Thinking", "Pensando"),
        .you: ("You", "Tú"),
        .conversation: ("Conversation", "Conversación"),
        .errorHearing: ("I couldn’t hear that. Check microphone access, or type your message instead.", "No pude escucharte. Comprueba el acceso al micrófono o escribe tu mensaje."),
        .errorReply: ("Ada couldn’t complete that response. Return to chat for details, or try again.", "Ada no pudo completar la respuesta. Vuelve al chat para ver los detalles o inténtalo de nuevo."),
        .errorMicDenied: ("Microphone access is off. Turn it on for Ada in Settings, or type your message instead.", "El acceso al micrófono está desactivado. Actívalo para Ada en Ajustes o escribe tu mensaje."),
        .errorMicUnavailable: ("Couldn’t start the microphone. You can type your message instead.", "No se pudo iniciar el micrófono. Puedes escribir tu mensaje."),
        .errorSpeechDenied: ("Speech recognition is off. Turn it on for Ada in Settings, or type your message instead.", "El reconocimiento de voz está desactivado. Actívalo para Ada en Ajustes o escribe tu mensaje."),
        .readyInChat: ("Your response is ready in the chat.", "Tu respuesta está lista en el chat."),
        .openVoice: ("Talk to Ada", "Hablar con Ada"),
        .approveOnce: ("Approve once", "Aprobar una vez"),
        .deny: ("Deny", "Denegar"),
        .approvalRunsOnce: ("Approving runs this once. Nothing happens until you do.", "Al aprobarla, se ejecuta una sola vez. No pasa nada hasta entonces."),
        .approvalCard: ("Action approval", "Aprobación de acción"),
        .statusWaiting: ("waiting", "pendiente"),
        .statusRunning: ("running", "en curso"),
        .statusDone: ("done", "hecho"),
        .statusDenied: ("denied", "denegada"),
        .statusExpired: ("expired", "caducada"),
        .statusFailed: ("failed", "falló"),
        .statusAutomatic: ("ran automatically", "hecho automáticamente"),
        .askHeading: ("Should I go ahead?", "¿Sigo adelante?"),
        .askHint: ("Say “yes” or “no”, or tap below.", "Di «sí» o «no», o toca abajo."),
        .askUnclear: ("I didn’t catch a clear yes or no. Tap Approve once or Deny.", "No entendí un sí o un no claro. Toca Aprobar una vez o Denegar."),
        .approvedSpoken: ("Done, going ahead.", "Hecho, sigo adelante."),
        .deniedSpoken: ("Okay, I won’t do that.", "De acuerdo, no lo haré."),
        .chat: ("Chat", "Chat"),
        .typeInstead: ("Type instead", "Escribir"),
        .finishAndSend: ("Finish and send", "Terminar y enviar"),
        .startTalking: ("Talk", "Hablar"),
        .captionYou: ("You", "Tú"),
        .captionAda: ("Ada", "Ada"),
        .settings: ("Voice settings", "Ajustes de voz"),
        .pauseHeading: ("Wait after I stop talking", "Esperar cuando dejo de hablar"),
        .pauseShort: ("Short pause", "Pausa corta"),
        .pauseMedium: ("Medium pause", "Pausa media"),
        .pauseLong: ("Long pause", "Pausa larga"),
        .holdToTalk: ("Hold to talk", "Mantener para hablar"),
        .orbHold: ("Hold to talk", "Mantén pulsado para hablar"),
        .hintHoldStart: ("Press and hold the orb to talk. Let go to send.", "Mantén pulsado el orbe para hablar. Suelta para enviar."),
        .hintHoldListening: ("Let go when you’re done and I’ll send it.", "Suelta cuando termines y lo enviaré."),
        .hintHoldTip: ("Keep holding while you talk, then let go to send.", "Mantén pulsado mientras hablas y suelta para enviar."),
    ]

    private static let fallbackAcks: [AppLanguage: [String]] = [
        .english: ["Let me check that.", "One moment.", "On it.", "Let me look into that.", "Give me a second."],
        .spanish: ["Déjame revisarlo.", "Un momento.", "Ahora mismo.", "Voy a mirarlo.", "Dame un segundo."],
    ]
    nonisolated(unsafe) private static var ackTurn = 0

    /// The app's own acknowledgement while Ada works, a different one each time.
    static func fallbackAck(_ language: AppLanguage) -> String {
        let lines = fallbackAcks[language] ?? fallbackAcks[.english]!
        ackTurn += 1
        return lines[ackTurn % lines.count]
    }

    /// A short spoken progress line from what Ada is doing right now ("Searching Gmail").
    static func progressCue(_ language: AppLanguage, activity: String?) -> String {
        let step = activity?.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".…"))
        guard let step, let first = step.first else {
            return language == .spanish ? "Sigo trabajando en ello." : "Still working on it."
        }
        let lowered = first.lowercased() + step.dropFirst()
        return language == .spanish ? "Sigo en ello: \(lowered)." : "Still on it, \(lowered)."
    }
}
