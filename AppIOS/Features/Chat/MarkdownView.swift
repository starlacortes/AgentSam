import SwiftUI

struct MarkdownView: View {
    let source: String
    private var blocks: [MarkdownBlock] { MarkdownBlockParser.parse(source) }

    var body: some View {
        VStack(alignment: .leading, spacing: AdaSpace.blockGap) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let text):
            inlineText(text)
                .lineSpacing(AdaSpace.bodyLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            inlineText(text)
                .font(headingFont(level))
                .foregroundStyle(AdaTheme.bright)
                .padding(.top, level <= 2 ? AdaSpace.xs : AdaSpace.xxs)
                .fixedSize(horizontal: false, vertical: true)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .foregroundStyle(AdaTheme.accent)
                            .accessibilityHidden(true)
                        inlineText(item)
                            .lineSpacing(AdaSpace.bodyLineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .numbered(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(item.number).")
                            .monospacedDigit()
                            .foregroundStyle(AdaTheme.secondaryText)
                        inlineText(item.text)
                            .lineSpacing(AdaSpace.bodyLineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AdaTheme.gold.opacity(0.7))
                    .frame(width: 3)
                inlineText(text)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let language, let text):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text((language ?? String(localized: "Code")).uppercased())
                        .font(AdaFont.kicker)
                        .tracking(1)
                        .foregroundStyle(AdaTheme.dim)
                    Spacer()
                    Button("Copy") { UIPasteboard.general.string = text }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent2)
                        .accessibilityLabel("Copy code")
                }
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.callout.monospaced())
                        .foregroundStyle(AdaTheme.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .codeBlockBackground()
        case .preformatted(let text):
            if let table = MarkdownTable(text) {
                MarkdownTableView(table: table, inlineText: inlineText)
            } else {
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.footnote.monospaced())
                        .foregroundStyle(AdaTheme.ink)
                        .textSelection(.enabled)
                }
                .padding(12)
                .codeBlockBackground()
            }
        }
    }

    private func inlineText(_ source: String) -> Text {
        // Inline-only keeps single line breaks inside a paragraph (addresses, short lists).
        if let attributed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: AdaFont.title
        case 2: AdaFont.title2
        case 3: AdaFont.title3
        default: AdaFont.headline
        }
    }
}

private extension View {
    /// Code sits on Ada's deepest green with a hairline, so it stands apart from reply text.
    func codeBlockBackground() -> some View {
        background(AdaTheme.deep, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line, lineWidth: 1))
    }
}

/// A Markdown table drawn as a grid: bold header, hairline rules, scrolls sideways when wide.
private struct MarkdownTableView: View {
    let table: MarkdownTable
    let inlineText: (String) -> Text
    @ScaledMetric private var minColumnWidth: CGFloat = 72
    @ScaledMetric private var maxColumnWidth: CGFloat = 220

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<table.columnCount, id: \.self) { column in
                        cell(table.header[column], column: column)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AdaTheme.bright)
                    }
                }
                .background(AdaTheme.panel2)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Divider().overlay(AdaTheme.line)
                    GridRow {
                        ForEach(0..<table.columnCount, id: \.self) { column in
                            cell(row[column], column: column)
                                .font(.footnote)
                                .foregroundStyle(AdaTheme.ink)
                        }
                    }
                }
            }
            .background(AdaTheme.deep)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private func cell(_ text: String, column: Int) -> some View {
        inlineText(text)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(textAlignment(column))
            .frame(minWidth: minColumnWidth, maxWidth: maxColumnWidth, alignment: frameAlignment(column))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .gridColumnAlignment(gridAlignment(column))
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func frameAlignment(_ column: Int) -> Alignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func gridAlignment(_ column: Int) -> HorizontalAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
