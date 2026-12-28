import Foundation

struct NumberedMarkdownItem: Equatable {
    let number: Int
    let text: String
}

enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case bullets([String])
    case numbered([NumberedMarkdownItem])
    case quote(String)
    case code(language: String?, text: String)
    case preformatted(String)
}

enum MarkdownBlockParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                blocks.append(.code(language: language.isEmpty ? nil : language, text: body.joined(separator: "\n")))
                continue
            }

            if let heading = heading(line) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                var quoted: [String] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var text = lines[index].trimmingCharacters(in: .whitespaces)
                    text.removeFirst()
                    if text.hasPrefix(" ") { text.removeFirst() }
                    quoted.append(text)
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }

            if let item = listItem(line), item.number == nil {
                var items: [String] = []
                while index < lines.count, let item = listItem(lines[index]), item.number == nil {
                    items.append(item.text)
                    index += 1
                }
                blocks.append(.bullets(items))
                continue
            }

            if let item = listItem(line), item.number != nil {
                var items: [NumberedMarkdownItem] = []
                while index < lines.count, let item = listItem(lines[index]), let number = item.number {
                    items.append(NumberedMarkdownItem(number: number, text: item.text))
                    index += 1
                }
                blocks.append(.numbered(items))
                continue
            }

            if isTableRow(trimmed), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                var table = [line, lines[index + 1]]
                index += 2
                while index < lines.count, isTableRow(lines[index].trimmingCharacters(in: .whitespaces)) {
                    table.append(lines[index])
                    index += 1
                }
                blocks.append(.preformatted(table.joined(separator: "\n")))
                continue
            }

            var paragraph: [String] = [line]
            index += 1
            while index < lines.count {
                let next = lines[index]
                let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty || nextTrimmed.hasPrefix("```") || nextTrimmed.hasPrefix(">") ||
                    heading(next) != nil || listItem(next) != nil ||
                    (isTableRow(nextTrimmed) && index + 1 < lines.count && isTableDivider(lines[index + 1])) {
                    break
                }
                paragraph.append(next)
                index += 1
            }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
        }
        return blocks
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let level = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ line: String) -> (number: Int?, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
            return (nil, String(trimmed.dropFirst(2)))
        }
        guard let dot = trimmed.firstIndex(of: ".") else { return nil }
        let prefix = trimmed[..<dot]
        guard !prefix.isEmpty, let number = Int(prefix), trimmed.index(after: dot) < trimmed.endIndex else { return nil }
        let afterDot = trimmed.index(after: dot)
        guard trimmed[afterDot] == " " else { return nil }
        return (number, trimmed[trimmed.index(after: afterDot)...].trimmingCharacters(in: .whitespaces))
    }

    private static func isTableRow(_ line: String) -> Bool {
        line.contains("|")
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return !cells.isEmpty && cells.allSatisfy { cell in
            let dashes = cell.filter { $0 == "-" }.count
            return dashes >= 3 && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }
}

/// A Markdown pipe table split into cells, for drawing as a grid.
/// The parser keeps tables as `.preformatted` text; this reads that text back into rows.
struct MarkdownTable: Equatable {
    enum Alignment: Equatable { case leading, center, trailing }

    let header: [String]
    let alignments: [Alignment]
    let rows: [[String]]

    var columnCount: Int { header.count }

    /// Returns nil when the text isn't a header row, a divider row and body rows.
    init?(_ source: String) {
        let lines = source.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return nil }
        let header = Self.cells(lines[0])
        let divider = Self.cells(lines[1])
        guard !header.isEmpty, divider.count == header.count else { return nil }
        self.header = header
        alignments = divider.map { cell in
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            if left && right { return .center }
            return right ? .trailing : .leading
        }
        rows = lines.dropFirst(2).map { line in
            var cells = Self.cells(line)
            if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
            return Array(cells.prefix(header.count))
        }
    }

    private static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
