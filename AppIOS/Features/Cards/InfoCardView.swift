import Charts
import SwiftUI

/// The cards Ada showed below one reply, stacked.
struct InfoCardsView: View {
    let cards: [InfoCard]

    var body: some View {
        let drawable = cards.filter(\.isDrawable)
        if !drawable.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(drawable) { card in
                    InfoCardView(card: card)
                }
            }
        }
    }
}

/// One info card, drawn natively from its template. Every field is plain text.
struct InfoCardView: View {
    let card: InfoCard

    var body: some View {
        switch card.kind {
        case .callout:
            CalloutCard(card: card)
        case nil:
            EmptyView()
        default:
            VStack(alignment: .leading, spacing: 12) {
                if let title = card.title {
                    Text(title)
                        .font(AdaFont.headline)
                        .foregroundStyle(AdaTheme.bright)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                content
                if let note = card.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(AdaTheme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .adaCard(cornerRadius: 16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(card.title ?? cardText("Card"))
            .accessibilityIdentifier("card.\(card.template)")
        }
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .stats: StatsCard(items: card.items)
        case .comparison: ComparisonCard(card: card)
        case .ranking: RankingCard(card: card)
        case .chart: ChartCard(card: card)
        case .steps: StepsCard(items: card.items)
        case .timeline: TimelineCard(items: card.items)
        case .summary: SummaryCard(items: card.items)
        case .callout, nil: EmptyView()
        }
    }
}

// MARK: - Stats

/// Big numbers in tiles, two to a row, with the change under each in its tone's color.
private struct StatsCard: View {
    let items: [InfoCard.Item]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = items.count == 1 || dynamicTypeSize.isAccessibilitySize ? 1 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), alignment: .leading, spacing: 8) {
            ForEach(items.indices, id: \.self) { index in
                tile(items[index])
            }
        }
    }

    private func tile(_ item: InfoCard.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.label)
                .font(.footnote)
                .foregroundStyle(AdaTheme.secondaryText)
                .lineLimit(2)
            Text(item.value ?? "–")
                .font(AdaFont.display(24, weight: .bold, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(AdaTheme.bright)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let detail = item.detail {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if let arrow = CardFormat.trend(detail) {
                        Image(systemName: arrow).font(.caption2.weight(.bold))
                    }
                    Text(detail).fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(CardFormat.toneColor(item.tone))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue([item.value, item.detail].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - Comparison

/// Options side by side. On a phone a wide table gets cramped, so up to three options sit in columns
/// and four (or large text) stack as one block per option. The recommended one is marked in gold.
private struct ComparisonCard: View {
    let card: InfoCard
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func isBest(_ column: Int) -> Bool { card.highlight == column }

    var body: some View {
        if card.columns.count <= 3, !dynamicTypeSize.isAccessibilitySize {
            table
        } else {
            stacked
        }
    }

    @ViewBuilder private var table: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 0) {
            GridRow {
                Color.clear.frame(width: 1, height: 1).gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(card.columns.indices, id: \.self) { column in
                    VStack(alignment: .leading, spacing: 3) {
                        if isBest(column) {
                            Image(systemName: "star.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AdaTheme.gold2)
                                .accessibilityHidden(true)
                        }
                        Text(card.columns[column])
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isBest(column) ? AdaTheme.gold2 : AdaTheme.bright)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(isBest(column) ? cardText("\(card.columns[column]), recommended") : card.columns[column])
                }
            }
            ForEach(card.rows.indices, id: \.self) { index in
                let row = card.rows[index]
                Divider().overlay(AdaTheme.line)
                GridRow(alignment: .top) {
                    Text(row.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 78, alignment: .leading)
                    ForEach(card.columns.indices, id: \.self) { column in
                        Text(row.values.indices.contains(column) ? row.values[column] : "–")
                            .font(.subheadline)
                            .foregroundStyle(isBest(column) ? AdaTheme.bright : AdaTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.label)
                .accessibilityValue(spokenValues(row))
            }
        }
        .padding(.horizontal, 2)
        if card.highlight.map(card.columns.indices.contains) == true {
            Label(cardText("Recommended"), systemImage: "star.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AdaTheme.gold2)
                .accessibilityHidden(true)
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(card.columns.indices, id: \.self) { column in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(card.columns[column])
                            .font(.headline)
                            .foregroundStyle(isBest(column) ? AdaTheme.gold2 : AdaTheme.bright)
                            .fixedSize(horizontal: false, vertical: true)
                        if isBest(column) { RecommendedBadge() }
                    }
                    ForEach(card.rows.indices, id: \.self) { index in
                        let row = card.rows[index]
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.label).foregroundStyle(AdaTheme.secondaryText)
                                Spacer(minLength: 12)
                                Text(value(row, column)).foregroundStyle(AdaTheme.ink).multilineTextAlignment(.trailing)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.label).foregroundStyle(AdaTheme.secondaryText)
                                Text(value(row, column)).foregroundStyle(AdaTheme.ink)
                            }
                        }
                        .font(.subheadline)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isBest(column) ? AdaTheme.gold.opacity(0.07) : AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isBest(column) ? AdaTheme.gold.opacity(0.45) : AdaTheme.line, lineWidth: 1))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func value(_ row: InfoCard.Row, _ column: Int) -> String {
        row.values.indices.contains(column) ? row.values[column] : "–"
    }

    /// "Option A: $20, Option B, recommended: $35".
    private func spokenValues(_ row: InfoCard.Row) -> String {
        card.columns.indices.map { column in
            let name = isBest(column) ? cardText("\(card.columns[column]), recommended") : card.columns[column]
            return "\(name): \(value(row, column))"
        }.joined(separator: "; ")
    }
}

private struct RecommendedBadge: View {
    var body: some View {
        Label(cardText("Recommended"), systemImage: "star.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.bold))
            .foregroundStyle(AdaTheme.onAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(AdaTheme.gold2, in: Capsule())
            .fixedSize()
    }
}

// MARK: - Ranking

/// Best first, a rank number, the value at the end, and a bar when every entry has a number.
private struct RankingCard: View {
    let card: InfoCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    var body: some View {
        let numbers = card.items.compactMap(\.number)
        let bars = numbers.count == card.items.count && !numbers.isEmpty
        let top = numbers.map(abs).max() ?? 0
        VStack(alignment: .leading, spacing: 10) {
            ForEach(card.items.indices, id: \.self) { index in
                let item = card.items[index]
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(index == 0 ? AdaTheme.onAccent : AdaTheme.secondaryText)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(index == 0 ? AdaTheme.gold2 : AdaTheme.panel2, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.label)
                                .font(.subheadline.weight(index == 0 ? .semibold : .regular))
                                .foregroundStyle(AdaTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if let shown = shownValue(item, bars: bars) {
                                Text(shown)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(AdaTheme.bright)
                            }
                        }
                        if bars, let number = item.number {
                            GeometryReader { proxy in
                                let fraction = top > 0 ? max(0.02, abs(number) / top) : 0
                                Capsule()
                                    .fill(index == 0 ? AnyShapeStyle(LinearGradient(colors: [AdaTheme.gold, AdaTheme.gold2], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(AdaTheme.accent.opacity(0.75)))
                                    .frame(width: proxy.size.width * (grown || reduceMotion ? fraction : 0))
                            }
                            .frame(height: 6)
                            .background(AdaTheme.panel2, in: Capsule())
                        }
                        if let detail = item.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(AdaTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cardText("Rank \(index + 1): \(item.label)"))
                .accessibilityValue([shownValue(item, bars: bars), item.detail].compactMap { $0 }.joined(separator: ", "))
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.5)) { grown = true }
        }
    }

    private func shownValue(_ item: InfoCard.Item, bars: Bool) -> String? {
        if let value = item.value { return value }
        guard bars, let number = item.number else { return nil }
        return CardFormat.withUnit(CardFormat.number(number), unit: card.unit)
    }
}

// MARK: - Chart

/// A bar or line chart with Swift Charts. The readout above shows one point in big type: the latest
/// for a trend, the largest for categories, or whichever the person touches. VoiceOver reads each
/// point and offers the audio graph.
private struct ChartCard: View {
    let card: InfoCard
    @State private var selected: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Point: Identifiable {
        let id: Int
        let label: String
        let value: Double
    }

    private var points: [Point] {
        // Labels are the x axis, so repeated ones get a quiet suffix to stay apart.
        var seen: [String: Int] = [:]
        return card.items.enumerated().compactMap { index, item in
            guard let number = item.number else { return nil }
            let count = seen[item.label, default: 0]
            seen[item.label] = count + 1
            return Point(id: index, label: count == 0 ? item.label : "\(item.label) (\(count + 1))", value: number)
        }
    }

    private var isLine: Bool { card.chart == "line" }

    var body: some View {
        let points = points
        let fallback = isLine ? points.last : points.max { $0.value < $1.value }
        let shown = points.first { $0.label == selected } ?? fallback
        VStack(alignment: .leading, spacing: 10) {
            if let shown {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(formatted(shown.value))
                        .font(AdaFont.display(26, weight: .bold, relativeTo: .title2))
                        .monospacedDigit()
                        .foregroundStyle(AdaTheme.bright)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text(shown.label)
                        .font(.subheadline)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .lineLimit(1)
                }
                .accessibilityHidden(true)
            }
            Chart(points) { point in
                if isLine {
                    AreaMark(x: .value(cardText("Label"), point.label), y: .value(cardText("Value"), point.value))
                        .foregroundStyle(LinearGradient(colors: [AdaTheme.accent.opacity(0.28), AdaTheme.accent.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value(cardText("Label"), point.label), y: .value(cardText("Value"), point.value))
                        .foregroundStyle(AdaTheme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                        .accessibilityLabel(point.label)
                        .accessibilityValue(formatted(point.value))
                    if point.id == shown?.id {
                        PointMark(x: .value(cardText("Label"), point.label), y: .value(cardText("Value"), point.value))
                            .foregroundStyle(AdaTheme.gold2)
                            .symbolSize(90)
                            .accessibilityHidden(true)
                        RuleMark(x: .value(cardText("Label"), point.label))
                            .foregroundStyle(AdaTheme.line2)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .accessibilityHidden(true)
                    }
                } else {
                    BarMark(x: .value(cardText("Label"), point.label), y: .value(cardText("Value"), point.value))
                        .foregroundStyle(point.id == shown?.id ? AdaTheme.gold2 : AdaTheme.accent.opacity(0.7))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous))
                        .accessibilityLabel(point.label)
                        .accessibilityValue(formatted(point.value))
                }
            }
            .chartXSelection(value: $selected)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(AdaTheme.line)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(CardFormat.number(number, compact: true)).foregroundStyle(AdaTheme.dim)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel(collisionResolution: .greedy, orientation: .horizontal)
                        .foregroundStyle(AdaTheme.dim)
                }
            }
            .frame(height: 170)
            .sensoryFeedback(.selection, trigger: selected) { _, new in new != nil }
            .accessibilityLabel(card.title ?? cardText("Chart"))
        }
    }

    private func formatted(_ value: Double) -> String {
        CardFormat.withUnit(CardFormat.number(value), unit: card.unit)
    }
}

// MARK: - Steps

/// Progress through steps: a count and bar on top for a glance, then each step with its mark.
private struct StepsCard: View {
    let items: [InfoCard.Item]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private func stateName(_ state: String) -> String {
        switch state {
        case "done": cardText("Done")
        case "current": cardText("In progress")
        case "failed": cardText("Failed")
        default: cardText("To do")
        }
    }

    var body: some View {
        let done = items.filter { $0.state == "done" }.count
        VStack(alignment: .leading, spacing: 12) {
            if items.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(cardText("\(done) of \(items.count) done"))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AdaTheme.secondaryText)
                    ProgressView(value: Double(done), total: Double(items.count))
                        .tint(AdaTheme.accent)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    let state = item.state ?? "todo"
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 0) {
                            mark(state: state, number: index + 1)
                            if index < items.count - 1 {
                                Rectangle()
                                    .fill(state == "done" ? AdaTheme.accent.opacity(0.5) : AdaTheme.line2)
                                    .frame(width: 2)
                                    .frame(minHeight: 14)
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(item.label)
                                    .font(.subheadline.weight(state == "current" ? .semibold : .regular))
                                    .foregroundStyle(state == "todo" ? AdaTheme.secondaryText : AdaTheme.ink)
                                    .strikethrough(false)
                                    .fixedSize(horizontal: false, vertical: true)
                                if state == "current" || state == "failed" {
                                    Text(stateName(state))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(state == "failed" ? AdaTheme.danger : AdaTheme.gold2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((state == "failed" ? AdaTheme.danger : AdaTheme.gold).opacity(0.14), in: Capsule())
                                }
                            }
                            if let detail = item.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(AdaTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, 2)
                        .padding(.bottom, index < items.count - 1 ? 12 : 0)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cardText("Step \(index + 1): \(item.label)"))
                    .accessibilityValue([stateName(state), item.detail].compactMap { $0 }.joined(separator: ", "))
                }
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    @ViewBuilder private func mark(state: String, number: Int) -> some View {
        let side: CGFloat = 24
        switch state {
        case "done":
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(AdaTheme.onAccent)
                .frame(width: side, height: side)
                .background(AdaTheme.accent, in: Circle())
        case "failed":
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(AdaTheme.bright)
                .frame(width: side, height: side)
                .background(AdaTheme.danger, in: Circle())
        case "current":
            Circle()
                .fill(AdaTheme.gold2)
                .frame(width: 9, height: 9)
                .frame(width: side, height: side)
                .overlay(Circle().strokeBorder(AdaTheme.gold2, lineWidth: 2))
                .overlay(Circle().stroke(AdaTheme.gold.opacity(pulse ? 0 : 0.5), lineWidth: 4).scaleEffect(pulse ? 1.45 : 1))
        default:
            Text("\(number)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(AdaTheme.dim)
                .frame(width: side, height: side)
                .overlay(Circle().strokeBorder(AdaTheme.line2, lineWidth: 1.5))
        }
    }
}

// MARK: - Timeline

private struct TimelineCard: View {
    let items: [InfoCard.Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(index == 0 ? AdaTheme.gold2 : AdaTheme.accent)
                            .frame(width: 10, height: 10)
                            .padding(.top, 4)
                        if index < items.count - 1 {
                            Rectangle().fill(AdaTheme.line2).frame(width: 2).frame(minHeight: 12)
                        }
                    }
                    .frame(width: 12)
                    VStack(alignment: .leading, spacing: 3) {
                        if let when = item.when {
                            Text(when.uppercased())
                                .font(AdaFont.kicker)
                                .tracking(0.6)
                                .foregroundStyle(AdaTheme.gold2)
                        }
                        Text(item.label)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AdaTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(AdaTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, index < items.count - 1 ? 14 : 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([item.when, item.label].compactMap { $0 }.joined(separator: ", "))
                .accessibilityValue(item.detail ?? "")
            }
        }
    }
}

// MARK: - Summary

/// Label and value lines, value on the right; they stack when the text is large.
private struct SummaryCard: View {
    let items: [InfoCard.Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                if index > 0 { Divider().overlay(AdaTheme.line) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(item.label).foregroundStyle(AdaTheme.secondaryText)
                        Spacer(minLength: 12)
                        valueBlock(item, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label).foregroundStyle(AdaTheme.secondaryText)
                        valueBlock(item, alignment: .leading)
                    }
                }
                .font(.subheadline)
                .padding(.vertical, 9)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.label)
                .accessibilityValue([item.value, item.detail].compactMap { $0 }.joined(separator: ", "))
            }
        }
    }

    private func valueBlock(_ item: InfoCard.Item, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(item.value ?? "–")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AdaTheme.bright)
                .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            if let detail = item.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(AdaTheme.dim)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            }
        }
    }
}

// MARK: - Callout

/// A risk or deadline not to miss: tinted by its tone, with an icon and a heading.
private struct CalloutCard: View {
    let card: InfoCard

    private var tone: String { card.tone ?? "info" }

    private var color: Color {
        switch tone {
        case "warning": AdaTheme.gold2
        case "danger": AdaTheme.danger
        default: AdaTheme.accent
        }
    }

    private var icon: String {
        switch tone {
        case "success": "checkmark.circle.fill"
        case "warning": "exclamationmark.triangle.fill"
        case "danger": "exclamationmark.octagon.fill"
        default: "info.circle.fill"
        }
    }

    private var heading: String {
        if let title = card.title { return title }
        switch tone {
        case "success": return cardText("Done")
        case "warning": return cardText("Heads up")
        case "danger": return cardText("Important")
        default: return cardText("Note")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(heading)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(color)
                Text(card.text ?? "")
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = card.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(AdaTheme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                .fill(color)
                .frame(width: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(tone == "danger" || tone == "warning" ? .isHeader : [])
        .accessibilityIdentifier("card.callout")
    }
}
