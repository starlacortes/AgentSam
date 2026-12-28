import SwiftUI

/// How a choice card can be answered where it is shown: only the latest reply's pending card takes
/// answers, and not while a message is on its way.
struct ChoiceCardContext {
    /// The card is on Ada's latest reply and nothing is running.
    var active: Bool
    /// A message is being sent.
    var busy: Bool
    let answer: (ChoiceReply, String) -> Void
}

/// Ada's choice card. Pending and active, it takes answers one question at a time, with Back to
/// change one and a review before a card of several questions is sent. Answered, it folds to one
/// line with the answers; a card the person moved past shows as no longer open.
struct ChoiceCardView: View {
    let card: ChoiceCard
    var context: ChoiceCardContext?
    /// For screenshots: picks already made, and whether the card opens on its review.
    var showcase: (picks: [String: ChoicePick], reviewing: Bool)?

    var body: some View {
        if card.state == .pending, let context, context.active {
            PendingChoiceCard(card: card, context: context, showcase: showcase)
        } else if card.state == .pending || card.state == .closed, card.answer == nil {
            ClosedChoiceCard(card: card)
        } else {
            AnsweredChoiceCard(card: card)
        }
    }
}

private struct PendingChoiceCard: View {
    let card: ChoiceCard
    let context: ChoiceCardContext

    @State private var flow: ChoiceFlow
    @State private var step = 0
    @State private var reviewing = false
    @State private var sent = false
    @State private var advance: Task<Void, Never>?
    @FocusState private var otherFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var questionFocused: Bool

    init(card: ChoiceCard, context: ChoiceCardContext, showcase: (picks: [String: ChoicePick], reviewing: Bool)? = nil) {
        self.card = card
        self.context = context
        _flow = State(initialValue: ChoiceFlow(card: card, picks: showcase?.picks ?? [:]))
        _reviewing = State(initialValue: showcase?.reviewing ?? false)
    }

    private var shown: [ChoiceCard.Question] { flow.visibleQuestions }
    private var index: Int { min(step, max(0, shown.count - 1)) }
    private var question: ChoiceCard.Question? { shown.indices.contains(index) ? shown[index] : nil }
    private var several: Bool { flow.isMultiStep }
    private var disabled: Bool { context.busy || sent }
    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.28) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if several { stepDots }
            Group {
                if reviewing {
                    review
                } else if let question {
                    questionView(question)
                        .id(question.id)
                }
            }
            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            if !disabled {
                Text(cardText("Or just reply in your own words."))
                    .font(.caption)
                    .foregroundStyle(AdaTheme.dim)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [AdaTheme.gold.opacity(0.06), .clear], startPoint: .top, endPoint: .center),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .background(AdaTheme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(AdaTheme.gold.opacity(0.42), lineWidth: 1))
        .sensoryFeedback(.selection, trigger: flow.picks)
        .onChange(of: context.busy) { _, busy in
            // A send that failed leaves the card pending: let the person try again.
            if !busy { sent = false }
        }
        .onDisappear { advance?.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cardText("Choice card"))
        .accessibilityIdentifier("choice.card")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AdaTheme.gold2)
                .accessibilityHidden(true)
            Text(card.title ?? cardText("Ada asks"))
                .font(AdaFont.headline)
                .foregroundStyle(AdaTheme.bright)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if several {
                Text(reviewing ? cardText("Review") : cardText("\(index + 1) of \(shown.count)"))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AdaTheme.gold2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AdaTheme.gold.opacity(0.12), in: Capsule())
                    .accessibilityLabel(reviewing ? cardText("Review") : cardText("Question \(index + 1) of \(shown.count)"))
            }
        }
    }

    private var stepDots: some View {
        HStack(spacing: 5) {
            ForEach(shown.indices, id: \.self) { i in
                Capsule()
                    .fill(reviewing || i < index ? AdaTheme.accent : i == index ? AdaTheme.gold2 : AdaTheme.line2)
                    .frame(height: 4)
                    .frame(maxWidth: i == index && !reviewing ? 28 : 16)
            }
        }
        .animation(motion, value: index)
        .animation(motion, value: reviewing)
        .accessibilityHidden(true)
    }

    // MARK: Question

    private func questionView(_ question: ChoiceCard.Question) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(question.question)
                    .font(AdaFont.title3)
                    .foregroundStyle(AdaTheme.bright)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($questionFocused)
                if question.multiple {
                    Text(cardText("Pick any that apply"))
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                }
            }
            VStack(spacing: 8) {
                ForEach(question.options.indices, id: \.self) { option in
                    ChoiceOptionButton(
                        label: question.options[option].label,
                        detail: question.options[option].detail,
                        multiple: question.multiple,
                        on: flow.isOn(option, in: question),
                        action: { choose(option, in: question) }
                    )
                    .accessibilityIdentifier("choice.option.\(option)")
                }
                if question.other {
                    ChoiceOptionButton(
                        label: cardText("Something else"),
                        detail: nil,
                        multiple: question.multiple,
                        on: flow.pick(question).otherOn,
                        action: { toggleOther(question) }
                    )
                    .accessibilityIdentifier("choice.other")
                    if flow.pick(question).otherOn {
                        TextField(cardText("Type your answer"), text: Binding(
                            get: { flow.pick(question).other },
                            set: { flow.setOther($0, in: question) }
                        ), axis: .vertical)
                        .lineLimit(1...4)
                        .focused($otherFocused)
                        .submitLabel(.done)
                        .onSubmit { next(question) }
                        .adaField(focused: otherFocused)
                        .accessibilityLabel(cardText("Your own answer"))
                        .accessibilityIdentifier("choice.otherField")
                    }
                }
            }
            .disabled(disabled)
            if several || question.multiple || question.other {
                HStack(spacing: 10) {
                    if index > 0 {
                        Button(cardText("Back")) { back() }
                            .buttonStyle(ChoiceSecondaryButtonStyle())
                            .accessibilityIdentifier("choice.back")
                    }
                    Button {
                        next(question)
                    } label: {
                        Text(primaryTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .disabled(!flow.isAnswered(question))
                    .accessibilityIdentifier("choice.next")
                }
                .disabled(disabled)
            }
        }
    }

    private var primaryTitle: String {
        if !several { return sent ? cardText("Sending…") : cardText("Send") }
        return index == shown.count - 1 ? cardText("Review") : cardText("Next")
    }

    // MARK: Review

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(cardText("Check your answers"))
                .font(AdaFont.title3)
                .foregroundStyle(AdaTheme.bright)
                .accessibilityFocused($questionFocused)
            VStack(spacing: 0) {
                ForEach(shown.indices, id: \.self) { i in
                    let item = shown[i]
                    if i > 0 { Divider().overlay(AdaTheme.line) }
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.question)
                                .font(.footnote)
                                .foregroundStyle(AdaTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(flow.label(for: item))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AdaTheme.bright)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        Button(cardText("Change")) {
                            withAnimation(motion) {
                                reviewing = false
                                step = i
                            }
                            questionFocused = true
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent2)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityHint(item.question)
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(spacing: 10) {
                Button(cardText("Back")) { back() }
                    .buttonStyle(ChoiceSecondaryButtonStyle())
                    .accessibilityIdentifier("choice.back")
                Button {
                    send()
                } label: {
                    Label(sent ? cardText("Sending…") : cardText("Send answers"), systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AdaPrimaryButtonStyle())
                .disabled(!flow.isComplete)
                .accessibilityIdentifier("choice.send")
            }
            .disabled(disabled)
        }
    }

    // MARK: Actions

    private func choose(_ option: Int, in question: ChoiceCard.Question) {
        guard !disabled else { return }
        flow.choose(option, in: question)
        otherFocused = false
        guard !question.multiple else { return }
        if !several {
            // One question, one pick: the tap is the answer. A short pause so the pick is seen.
            advance?.cancel()
            sent = true
            advance = Task {
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 80 : 220))
                guard !Task.isCancelled else { return }
                sendNow()
            }
            return
        }
        advance?.cancel()
        advance = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 260))
            guard !Task.isCancelled else { return }
            moveOn(from: question)
        }
    }

    private func toggleOther(_ question: ChoiceCard.Question) {
        guard !disabled else { return }
        flow.toggleOther(in: question)
        otherFocused = flow.pick(question).otherOn
    }

    private func moveOn(from question: ChoiceCard.Question) {
        let nowShown = flow.visibleQuestions
        let at = nowShown.firstIndex { $0.id == question.id } ?? index
        withAnimation(motion) {
            if at < nowShown.count - 1 { step = at + 1 } else { reviewing = true }
        }
        questionFocused = true
    }

    private func next(_ question: ChoiceCard.Question) {
        guard flow.isAnswered(question), !disabled else { return }
        otherFocused = false
        if !several { send(); return }
        moveOn(from: question)
    }

    private func back() {
        advance?.cancel()
        withAnimation(motion) {
            if reviewing {
                reviewing = false
                step = max(0, shown.count - 1)
            } else {
                step = max(0, index - 1)
            }
        }
        questionFocused = true
    }

    private func send() {
        guard !disabled, flow.isComplete else { return }
        sent = true
        sendNow()
    }

    private func sendNow() {
        guard !context.busy, flow.isComplete else {
            sent = false
            return
        }
        context.answer(flow.reply, flow.answerText)
    }
}

/// A full-width option: big tap target, a radio dot or a checkbox, the label and one line under it.
private struct ChoiceOptionButton: View {
    let label: String
    let detail: String?
    let multiple: Bool
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(on ? AdaTheme.bright : AdaTheme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 54)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(ChoiceOptionStyle(on: on))
        .opacity(isEnabled ? 1 : 0.55)
        .accessibilityLabel(detail.map { "\(label), \($0)" } ?? label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(multiple ? cardText("Pick any that apply") : "")
    }

    private var mark: some View {
        ZStack {
            if multiple {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(on ? AdaTheme.accent : .clear)
                    .strokeBorder(on ? AdaTheme.accent : AdaTheme.line2, lineWidth: 1.5)
                if on {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(AdaTheme.onAccent)
                }
            } else {
                Circle().strokeBorder(on ? AdaTheme.accent : AdaTheme.line2, lineWidth: 1.5)
                if on { Circle().fill(AdaTheme.accent).padding(5) }
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

private struct ChoiceOptionStyle: ButtonStyle {
    let on: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                on ? AdaTheme.accent.opacity(0.12) : AdaTheme.panel2.opacity(configuration.isPressed ? 0.6 : 1),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? AdaTheme.accent.opacity(0.7) : AdaTheme.line2, lineWidth: on ? 1.5 : 1))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

private struct ChoiceSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(AdaTheme.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .background(AdaTheme.panel2.opacity(configuration.isPressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
    }
}

// MARK: - Folded cards

/// Answered: one line with the answers, open to see each question.
private struct AnsweredChoiceCard: View {
    let card: ChoiceCard
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heading: String { card.title ?? card.questions.first?.question ?? cardText("Choices") }
    private var chip: String { card.state == .answered && card.answer?.inWords != true ? cardText("Answered") : cardText("Answered in your message") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AdaTheme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(heading)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AdaTheme.ink)
                            .lineLimit(open ? nil : 1)
                        if let summary = card.answer?.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.footnote)
                                .foregroundStyle(AdaTheme.accent2)
                                .lineLimit(open ? nil : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(chip)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AdaTheme.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AdaTheme.panel2, in: Capsule())
                        .fixedSize()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.dim)
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(open ? cardText("Expanded") : cardText("Collapsed"))
            .accessibilityHint(cardText("Shows each question and your answer."))
            .accessibilityIdentifier("choice.answered")
            if open {
                Divider().overlay(AdaTheme.line)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(card.questions) { question in
                        let item = card.answer?.items.first { $0.questionID == question.id }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(question.question)
                                .font(.footnote)
                                .foregroundStyle(AdaTheme.secondaryText)
                            Text(item?.value ?? "–")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AdaTheme.bright)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .adaCard(cornerRadius: 14)
    }
}

/// Moved past without an answer on it.
private struct ClosedChoiceCard: View {
    let card: ChoiceCard

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .foregroundStyle(AdaTheme.dim)
                .accessibilityHidden(true)
            Text(card.title ?? card.questions.first?.question ?? cardText("Choices"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AdaTheme.secondaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(cardText("No longer open"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AdaTheme.dim)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AdaTheme.panel2, in: Capsule())
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .adaCard(cornerRadius: 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("choice.closed")
    }
}

/// The person's answers, drawn in place of their message text.
struct ChoiceReplyCard: View {
    let answer: ChoiceAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(cardText("Your answers"), systemImage: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AdaTheme.accent2)
            ForEach(answer.items.indices, id: \.self) { index in
                let item = answer.items[index]
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.question)
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                    Text(item.value)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AdaTheme.bright)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cardText("Your answers"))
        .accessibilityIdentifier("choice.reply")
    }
}
