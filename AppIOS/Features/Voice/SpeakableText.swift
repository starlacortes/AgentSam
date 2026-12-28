import Foundation

/// Turns Ada's markdown reply into sentences to speak while it is still being written.
/// A port of the web's `takeSpeakable` and `voiceTranscript` (Web/src/lib/coordinator.ts); the server's
/// `SpeechClient.spokenText` says the same words in place of code, tables and links. Change them together.
enum SpeakableText {
    /// How long the first spoken piece may get before it is cut at a pause, so the first words play quickly.
    static let firstClauseLimit = 140
    /// Short sentences are joined until a piece has at least this many characters.
    static let minLength = 40

    private static let screenWords: [AppLanguage: (code: String, table: String, link: String)] = [
        .english: ("Code example omitted from speech.", "The table is on screen.", "the link on screen"),
        .spanish: ("Hay un ejemplo de código en pantalla.", "La tabla está en pantalla.", "el enlace en pantalla"),
    ]

    /// The next piece worth speaking after character `from` (an offset into `speakableBody`), or nil until there is one.
    static func next(in raw: String, from: Int, final: Bool, language: AppLanguage) -> (text: String, end: Int)? {
        let body = speakableBody(raw, final: final, language: language)
        let characters = Array(body)
        guard from < characters.count else { return nil }
        let clauseLimit = from == 0 ? firstClauseLimit : 0
        var index = from
        while index < characters.count {
            // A sentence ends at . ! or ? (and any closing quote or bracket) followed by space, or at a line break.
            let character = characters[index]
            var end: Int?
            if character == "\n" {
                var cursor = index
                while cursor < characters.count, characters[cursor] == "\n" { cursor += 1 }
                end = cursor
            } else if ".!?".contains(character) {
                var cursor = index
                while cursor < characters.count, ".!?".contains(characters[cursor]) { cursor += 1 }
                while cursor < characters.count, "\"')]”’".contains(characters[cursor]) { cursor += 1 }
                if cursor < characters.count, characters[cursor].isWhitespace {
                    while cursor < characters.count, characters[cursor].isWhitespace, characters[cursor] != "\n" { cursor += 1 }
                    end = cursor
                } else if cursor == characters.count, final {
                    end = cursor
                }
            }
            if let end {
                let text = transcript(String(characters[from..<end]), language: language)
                if text.count >= minLength {
                    if clauseLimit > 0, text.count > clauseLimit,
                       let clause = clause(in: characters, from: from, limit: min(end, from + clauseLimit), language: language) {
                        return clause
                    }
                    return (text, end)
                }
                index = max(end, index + 1)
                continue
            }
            index += 1
        }
        // No sentence end yet: a long opening sentence can still start at its first pause.
        if clauseLimit > 0, characters.count - from > clauseLimit,
           let early = clause(in: characters, from: from, limit: from + clauseLimit, language: language) {
            return early
        }
        guard final else { return nil }
        let rest = transcript(String(characters[from...]), language: language)
        return (rest, characters.count)
    }

    /// The reply as it will be read: without the suggestions or details block, unfinished code, or tables.
    static func speakableBody(_ raw: String, final: Bool, language: AppLanguage) -> String {
        let words = screenWords[language]!
        var body = cutTrailingBlocks(raw)
        if !final, body.components(separatedBy: "```").count % 2 == 0, let last = body.range(of: "```", options: .backwards) {
            body = String(body[..<last.lowerBound])
        }
        body = body.replacing(/```[\s\S]*?```/, with: " \(words.code) ")
        body = body.replacing(/```[\s\S]*$/, with: "")
        body = body.replacing(/(?m)(?:^[ \t]*\|.*(?:\n|$))+/, with: "\(words.table)\n")
        return body
    }

    /// Markdown made into plain words to say.
    static func transcript(_ markdown: String, language: AppLanguage) -> String {
        let words = screenWords[language]!
        var text = cutTrailingBlocks(markdown)
        text = text.replacing(/```[\s\S]*?```/, with: " \(words.code) ")
        text = text.replacing(/```[\s\S]*$/, with: " ")
        text = text.replacing(/(?m)(?:^[ \t]*\|.*(?:\n|$))+/, with: " \(words.table)\n")
        text = text.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.output.1) }
        text = text.replacing(/https?:\/\/[^\s)]*[^\s).,!?;:]/, with: words.link)
        text = text.replacing(/(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/, with: "")
        text = text.replacing(/(?:[\w.~-]+\/)+([\w-]+\.[A-Za-z0-9]+)/) { String($0.output.1) }
        text = text.replacing(/(?m)^[ \t]*(?:#{1,6}|[-*+]|\d+[.)])[ \t]+(.*[^.!?:;,\s])[ \t]*$/) { "\($0.output.1)." }
        text = text.replacing(/(?m)^[ \t]*(?:#{1,6}|[-*+]|\d+[.)])[ \t]+/, with: "")
        text = text.replacing(/[*_#>`|]/, with: "")
        text = text.replacing(/\s+/, with: " ")
        text = text.replacing(/\ ([.,!?])/) { String($0.output.1) }
        // A doubled period (not an ellipsis) becomes one.
        text = text.replacingOccurrences(of: "...", with: "\u{2026}").replacingOccurrences(of: "..", with: ".").replacingOccurrences(of: "\u{2026}", with: "...")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The language a reply is written in, judged from its prose, like the web's `replyLanguage`.
    static func language(of markdown: String, fallback: AppLanguage) -> AppLanguage {
        var prose = markdown.replacing(/```[\s\S]*?(?:```|$)/, with: " ")
        prose = prose.replacing(/(?m)(?:^[ \t]*\|.*(?:\n|$))+/, with: " ")
        prose = prose.replacing(/https?:\/\/\S+/, with: " ").lowercased()
        var spanish = prose.filter { "áéíóúñ¿¡".contains($0) }.count * 2
        var english = 0
        for word in prose.split(whereSeparator: { !$0.isLetter }) {
            if spanishMarkers.contains(String(word)) { spanish += 1 }
            if englishMarkers.contains(String(word)) { english += 1 }
        }
        if spanish > english { return .spanish }
        if english > spanish { return .english }
        return fallback
    }

    /// True when a streaming reply no longer continues what came before: it was cleared, or new text replaced it.
    static func startedOver(previous: String, next: String) -> Bool {
        guard !previous.isEmpty else { return false }
        if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        let shared = min(previous.count, next.count, 60)
        return String(previous.prefix(shared)).trimmingTrailingWhitespace() != String(next.prefix(shared)).trimmingTrailingWhitespace()
    }

    private static func cutTrailingBlocks(_ text: String) -> String {
        var text = text
        for fence in ["```suggestions", "```details"] {
            if let range = text.range(of: fence, options: .caseInsensitive) { text = String(text[..<range.lowerBound]) }
        }
        return text
    }

    /// The longest run from `from` that ends at a pause (comma, semicolon, colon or dash) before `limit`.
    private static func clause(in characters: [Character], from: Int, limit: Int, language: AppLanguage) -> (text: String, end: Int)? {
        var best: (String, Int)?
        var index = from
        while index < min(limit, characters.count) {
            let character = characters[index]
            var end: Int?
            if ",;:".contains(character), index + 1 < characters.count, characters[index + 1].isWhitespace {
                end = index + 2
            } else if "–—".contains(character), index > from, characters[index - 1].isWhitespace,
                      index + 1 < characters.count, characters[index + 1].isWhitespace {
                end = index + 2
            }
            if let end {
                let text = transcript(String(characters[from..<end]), language: language)
                if text.count >= minLength { best = (text, end) }
            }
            index += 1
        }
        return best
    }

    private static let spanishMarkers: Set<String> = ["el", "la", "los", "las", "de", "del", "que", "y", "en", "un", "una", "por", "con", "para", "es", "son",
        "está", "esta", "este", "pero", "como", "más", "tu", "su", "lo", "le", "se", "al", "hay", "cuesta",
        "dólares", "pesos", "euros", "mil", "millones", "sí", "muy", "también", "precio"]
    private static let englishMarkers: Set<String> = ["the", "and", "is", "are", "of", "to", "you", "for", "with", "that", "this", "it", "on", "your", "be",
        "was", "have", "has", "will", "can", "costs", "dollars", "price", "thousand", "million", "at"]
}

private extension String {
    func trimmingTrailingWhitespace() -> String {
        var copy = self
        while copy.last?.isWhitespace == true { copy.removeLast() }
        return copy
    }
}
