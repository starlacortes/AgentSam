import XCTest
@testable import AgentSamiOS

final class MarkdownTests: XCTestCase {
    func testParsesHeadingsListsQuotesAndParagraphs() {
        let source = """
        # Findings

        First **paragraph**.
        continued here.

        - One
        - Two

        1. First
        2. Second

        > A quoted note
        > continued
        """

        XCTAssertEqual(MarkdownBlockParser.parse(source), [
            .heading(level: 1, text: "Findings"),
            .paragraph("First **paragraph**.\ncontinued here."),
            .bullets(["One", "Two"]),
            .numbered([
                NumberedMarkdownItem(number: 1, text: "First"),
                NumberedMarkdownItem(number: 2, text: "Second")
            ]),
            .quote("A quoted note\ncontinued")
        ])
    }

    func testFencedCodePreservesTextAndLanguage() {
        let source = """
        ```swift
        let link = "https://example.com"
        print(link)
        ```
        """

        XCTAssertEqual(MarkdownBlockParser.parse(source), [
            .code(language: "swift", text: "let link = \"https://example.com\"\nprint(link)")
        ])
    }

    func testUnclosedCodeFenceRemainsReadable() {
        let blocks = MarkdownBlockParser.parse("```\nlet value = 1")
        XCTAssertEqual(blocks, [.code(language: nil, text: "let value = 1")])
    }

    func testTableStaysPreformatted() {
        let source = """
        | Name | Value |
        | --- | ---: |
        | One | 1 |
        | Two | 2 |
        """

        XCTAssertEqual(MarkdownBlockParser.parse(source), [
            .preformatted("| Name | Value |\n| --- | ---: |\n| One | 1 |\n| Two | 2 |")
        ])
    }

    func testTableTextSplitsIntoCellsAndAlignments() {
        let table = MarkdownTable("| Name | Value |\n| :--- | ---: |\n| One | 1 |\n| Two |")
        XCTAssertEqual(table?.header, ["Name", "Value"])
        XCTAssertEqual(table?.alignments, [.leading, .trailing])
        XCTAssertEqual(table?.rows, [["One", "1"], ["Two", ""]])
    }

    func testTableTextWithMismatchedDividerIsNotATable() {
        XCTAssertNil(MarkdownTable("| A | B |\n| --- |\n| 1 | 2 |"))
    }

    func testRawHTMLAndUnknownMarkupRemainPlainText() {
        let source = "<script>alert('no')</script>\n~~unknown~~"
        XCTAssertEqual(MarkdownBlockParser.parse(source), [.paragraph(source)])
    }

    func testPlainLinesAreNotMisreadAsNumbersOrTables() {
        let source = "Version 1.2 remains text\nA | B is not a table"
        XCTAssertEqual(MarkdownBlockParser.parse(source), [.paragraph(source)])
    }
}
