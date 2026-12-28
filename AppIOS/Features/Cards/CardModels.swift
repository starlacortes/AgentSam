import Foundation

// Ada's in-chat cards, as the server sends them on a conversation message. Both kinds are data only:
// plain-text fields the app draws itself, never markup. Decoding is forgiving, so a card from a newer
// server (a template or state this build doesn't know) never breaks the conversation it sits in.

/// A small card Ada shows below her reply (`show_card`): a few numbers, options side by side,
/// a ranking, a chart, steps, dates, a summary or a callout.
struct InfoCard: Codable, Identifiable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var label: String
        /// Text shown as the item's value ("$4,210", "Yes", "3 days").
        var value: String?
        /// A number for bars and charts.
        var number: Double?
        /// A second, smaller line: a change ("+12% vs May"), a note, a reason.
        var detail: String?
        /// `good`, `bad` or `neutral`, for stat changes.
        var tone: String?
        /// For steps: `done`, `current`, `todo` or `failed`.
        var state: String?
        /// For timelines: when it happened or will ("Mon 3 Dec", "Q1", "09:30").
        var when: String?

        init(label: String, value: String? = nil, number: Double? = nil, detail: String? = nil, tone: String? = nil, state: String? = nil, when: String? = nil) {
            self.label = label
            self.value = value
            self.number = number
            self.detail = detail
            self.tone = tone
            self.state = state
            self.when = when
        }

        private enum CodingKeys: String, CodingKey { case label, value, number, detail, tone, state, when }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
            value = try? c.decodeIfPresent(String.self, forKey: .value)
            number = (try? c.decodeIfPresent(Double.self, forKey: .number)).flatMap { $0?.isFinite == true ? $0 : nil }
            detail = try? c.decodeIfPresent(String.self, forKey: .detail)
            tone = try? c.decodeIfPresent(String.self, forKey: .tone)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            when = try? c.decodeIfPresent(String.self, forKey: .when)
        }
    }

    struct Row: Codable, Equatable, Sendable {
        var label: String
        var values: [String]
    }

    enum Template: String, CaseIterable, Sendable {
        case stats, comparison, ranking, chart, steps, timeline, summary, callout
    }

    var id: UUID
    /// Kept as text so an unknown template decodes; `kind` is nil for one this build can't draw.
    var template: String
    var title: String?
    /// A short source or footnote under the card.
    var note: String?
    var items: [Item]
    /// Comparison: the options compared, one column each.
    var columns: [String]
    /// Comparison: one row per aspect, a value per column.
    var rows: [Row]
    /// Comparison: the column marked as recommended.
    var highlight: Int?
    /// Chart: `bar` or `line`.
    var chart: String?
    /// Chart and ranking: the unit numbers are in ("$", "%", "visits").
    var unit: String?
    /// Callout: `info`, `success`, `warning` or `danger`.
    var tone: String?
    /// Callout: the message.
    var text: String?

    var kind: Template? { Template(rawValue: template) }

    init(id: UUID = UUID(), template: String, title: String? = nil, note: String? = nil, items: [Item] = [], columns: [String] = [], rows: [Row] = [], highlight: Int? = nil, chart: String? = nil, unit: String? = nil, tone: String? = nil, text: String? = nil) {
        self.id = id
        self.template = template
        self.title = title
        self.note = note
        self.items = items
        self.columns = columns
        self.rows = rows
        self.highlight = highlight
        self.chart = chart
        self.unit = unit
        self.tone = tone
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case id, template, title, note, items, columns, rows, highlight, chart, unit, tone, text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        template = try c.decode(String.self, forKey: .template)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        items = ((try? c.decodeIfPresent([Item].self, forKey: .items)) ?? []).filter { !$0.label.isEmpty }
        columns = (try? c.decodeIfPresent([String].self, forKey: .columns)) ?? []
        rows = (try? c.decodeIfPresent([Row].self, forKey: .rows)) ?? []
        highlight = try? c.decodeIfPresent(Int.self, forKey: .highlight)
        chart = try? c.decodeIfPresent(String.self, forKey: .chart)
        unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        tone = try? c.decodeIfPresent(String.self, forKey: .tone)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
    }

    /// Something to draw: a known template with the data it needs.
    var isDrawable: Bool {
        switch kind {
        case nil: false
        case .callout: !(text ?? "").isEmpty
        case .comparison: columns.count >= 2 && !rows.isEmpty
        case .chart: items.contains { $0.number != nil }
        default: !items.isEmpty
        }
    }
}

/// A card of tappable choices Ada asks with `ask_choice`; her reply ends with it.
struct ChoiceCard: Codable, Identifiable, Equatable, Sendable {
    struct Option: Codable, Equatable, Sendable {
        var label: String
        /// One short line under the label: what picking it means.
        var detail: String?
    }

    /// A question shows only when an earlier one was answered with one of `anyOf`.
    struct Condition: Codable, Equatable, Sendable {
        var question: String
        var anyOf: [String]
    }

    struct Question: Codable, Identifiable, Equatable, Sendable {
        var id: String
        var question: String
        var options: [Option]
        var multiple: Bool
        var other: Bool
        var showIf: Condition?

        init(id: String, question: String, options: [Option], multiple: Bool = false, other: Bool = false, showIf: Condition? = nil) {
            self.id = id
            self.question = question
            self.options = options
            self.multiple = multiple
            self.other = other
            self.showIf = showIf
        }

        private enum CodingKeys: String, CodingKey { case id, question, options, multiple, other, showIf }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            question = try c.decode(String.self, forKey: .question)
            options = (try? c.decodeIfPresent([Option].self, forKey: .options)) ?? []
            multiple = (try? c.decodeIfPresent(Bool.self, forKey: .multiple)) ?? false
            other = (try? c.decodeIfPresent(Bool.self, forKey: .other)) ?? false
            showIf = try? c.decodeIfPresent(Condition.self, forKey: .showIf)
        }
    }

    enum State: String, Codable, Sendable {
        /// Waiting for the person.
        case pending
        /// Answered, on the card or in words that matched its options.
        case answered
        /// The person wrote something else instead; the card no longer takes answers.
        case closed
    }

    var id: UUID
    var title: String?
    var questions: [Question]
    var state: State
    var answer: ChoiceAnswer?

    init(id: UUID = UUID(), title: String? = nil, questions: [Question], state: State = .pending, answer: ChoiceAnswer? = nil) {
        self.id = id
        self.title = title
        self.questions = questions
        self.state = state
        self.answer = answer
    }

    private enum CodingKeys: String, CodingKey { case id, title, questions, state, answer }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        questions = (try? c.decodeIfPresent([Question].self, forKey: .questions)) ?? []
        // A state a later server adds reads as closed, which never takes answers, as on the web.
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .closed
        answer = try? c.decodeIfPresent(ChoiceAnswer.self, forKey: .answer)
    }
}

/// The person's answers to a choice card, saved on their message and on the card.
struct ChoiceAnswer: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var questionID: String
        var question: String
        var picked: [String]
        /// Their own words, when the question took them.
        var other: String?

        /// "Lisbon", "Friday, Saturday", or their own words after the picks.
        var value: String { (picked + (other.map { [$0] } ?? [])).joined(separator: ", ") }
    }

    var cardID: UUID
    var items: [Item]
    /// Answered by writing or saying it, not on the card.
    var inWords: Bool

    init(cardID: UUID, items: [Item], inWords: Bool = false) {
        self.cardID = cardID
        self.items = items
        self.inWords = inWords
    }

    private enum CodingKeys: String, CodingKey { case cardID, items, inWords }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cardID = try c.decode(UUID.self, forKey: .cardID)
        items = (try? c.decodeIfPresent([Item].self, forKey: .items)) ?? []
        inWords = (try? c.decodeIfPresent(Bool.self, forKey: .inWords)) ?? false
    }

    /// The answers as one short line, for the folded card: "Lisbon · Old town · Planning".
    var summary: String { items.map(\.value).filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// What the app sends when the person answers on the card: option numbers from 0, per question id.
/// The same shape the web app sends as `choice` on a new message.
struct ChoiceReply: Codable, Equatable, Sendable {
    struct Pick: Codable, Equatable, Sendable {
        var question: String
        var picked: [Int]
        var other: String?
    }

    var cardID: UUID
    var answers: [Pick]
}

/// Decodes one card of a list, or nil, so one bad card doesn't hide the others.
struct FailableCard: Decodable {
    let card: InfoCard?

    init(from decoder: Decoder) throws {
        card = try? InfoCard(from: decoder)
    }
}
