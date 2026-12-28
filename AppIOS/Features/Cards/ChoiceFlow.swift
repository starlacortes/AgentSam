import Foundation

/// What the person has picked on one question so far.
struct ChoicePick: Equatable, Sendable {
    var picked: [Int] = []
    var other = ""
    var otherOn = false

    var ownWords: String? {
        let trimmed = other.trimmingCharacters(in: .whitespacesAndNewlines)
        return otherOn && !trimmed.isEmpty ? String(trimmed.prefix(ChoiceFlow.maxOtherLength)) : nil
    }
}

/// The rules of a choice card, the same as the web's: which questions show given the picks so far,
/// when a question is answered, and what goes back to Ada. Kept apart from the view so it is tested.
struct ChoiceFlow: Equatable {
    static let maxOtherLength = 300

    let card: ChoiceCard
    var picks: [String: ChoicePick] = [:]

    /// Lowercased, without accents or surrounding spaces, for comparing labels.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func pick(_ question: ChoiceCard.Question) -> ChoicePick { picks[question.id] ?? ChoicePick() }

    /// The questions that show, in order: one with `showIf` waits for one of its answers.
    var visibleQuestions: [ChoiceCard.Question] {
        var shown: [ChoiceCard.Question] = []
        for question in card.questions {
            if let condition = question.showIf {
                guard let earlier = shown.first(where: { $0.id == condition.question }) else { continue }
                let chosen = Set((picks[earlier.id]?.picked ?? []).compactMap { earlier.options.indices.contains($0) ? Self.folded(earlier.options[$0].label) : nil })
                guard condition.anyOf.contains(where: { chosen.contains(Self.folded($0)) }) else { continue }
            }
            shown.append(question)
        }
        return shown
    }

    /// More than one question could show, so the card steps through them and ends on a review.
    var isMultiStep: Bool { card.questions.count > 1 }

    /// True once the question has what it needs: an option, or their own words where it takes them.
    func isAnswered(_ question: ChoiceCard.Question) -> Bool {
        let pick = pick(question)
        return !pick.picked.isEmpty || (question.other && pick.ownWords != nil)
    }

    /// Whether an option shows as chosen. On a one-pick question their own words replace the option.
    func isOn(_ option: Int, in question: ChoiceCard.Question) -> Bool {
        let pick = pick(question)
        return pick.picked.contains(option) && !(pick.otherOn && !question.multiple)
    }

    /// Taps an option: one pick replaces the last, several toggle.
    mutating func choose(_ option: Int, in question: ChoiceCard.Question) {
        guard question.options.indices.contains(option) else { return }
        var pick = pick(question)
        if question.multiple {
            if let at = pick.picked.firstIndex(of: option) { pick.picked.remove(at: at) } else { pick.picked = (pick.picked + [option]).sorted() }
        } else {
            pick.picked = [option]
            pick.otherOn = false
        }
        picks[question.id] = pick
    }

    /// Opens or closes the box for their own answer. On a one-pick question it clears the option.
    mutating func toggleOther(in question: ChoiceCard.Question) {
        guard question.other else { return }
        var pick = pick(question)
        pick.otherOn.toggle()
        if pick.otherOn, !question.multiple { pick.picked = [] }
        picks[question.id] = pick
    }

    mutating func setOther(_ text: String, in question: ChoiceCard.Question) {
        var pick = pick(question)
        pick.other = String(text.prefix(Self.maxOtherLength))
        picks[question.id] = pick
    }

    /// "Lisbon", "Planning, Rest", or their own words.
    func label(for question: ChoiceCard.Question) -> String {
        let pick = pick(question)
        let own = question.other ? pick.ownWords : nil
        var parts = question.multiple || own == nil
            ? pick.picked.compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            : []
        if let own { parts.append(own) }
        return parts.joined(separator: ", ")
    }

    /// Every question that shows is answered, so the card can be sent.
    var isComplete: Bool { visibleQuestions.allSatisfy(isAnswered) }

    /// What is sent for the questions that show. A one-pick question with their own words sends only those.
    var reply: ChoiceReply {
        ChoiceReply(cardID: card.id, answers: visibleQuestions.map { question in
            let pick = pick(question)
            let own = question.other ? pick.ownWords : nil
            return ChoiceReply.Pick(question: question.id, picked: own != nil && !question.multiple ? [] : pick.picked, other: own)
        })
    }

    /// The answers as words, the same lines the web writes: "Where to? → Lisbon".
    var answerText: String {
        visibleQuestions.map { "\($0.question) → \(label(for: $0))" }.joined(separator: "\n")
    }
}
