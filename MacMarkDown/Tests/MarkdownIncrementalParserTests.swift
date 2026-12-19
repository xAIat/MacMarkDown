import XCTest

@testable import MacMarkDownKit

@MainActor
final class MarkdownIncrementalParserTests: XCTestCase {

    private let baseDocument = """
    # Title

    First paragraph with **bold** text.

    ## Section One

    - item a
    - item b

    ```swift
    let x = 1
    ```

    ## Section Two

    Closing paragraph.
    """

    private func fullParse(_ text: String, options: MarkdownParseOptions = MarkdownParseOptions()) -> ParsedDocument {
        MarkdownParser().parseDocument(text, options: options)
    }

    func testEditReusesUnchangedSegmentsAndMatchesFullParse() {
        let parser = MarkdownIncrementalParser()
        let initial = parser.parse(baseDocument, options: MarkdownParseOptions())
        XCTAssertEqual(initial.document, fullParse(baseDocument))
        XCTAssertFalse(initial.usedIncremental)

        let edited = baseDocument.replacingOccurrences(
            of: "First paragraph with **bold** text.",
            with: "First paragraph with *italic* text.\nIt now has a second line."
        )
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertTrue(outcome.usedIncremental)
        XCTAssertGreaterThan(outcome.reusedSegments, 0)
        XCTAssertEqual(outcome.parsedSegments, 1)
        XCTAssertEqual(outcome.document, fullParse(edited))
    }

    func testLineShiftsUpdateAnchorsAndOutlineAfterInsertion() {
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(baseDocument, options: MarkdownParseOptions())
        let edited = "# Title\n\nNew intro line.\n\nAnother intro line.\n\n" +
            baseDocument.replacingOccurrences(of: "# Title\n\n", with: "")
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertTrue(outcome.usedIncremental)
        XCTAssertEqual(outcome.document, fullParse(edited))
        XCTAssertEqual(outcome.document.outline.map(\.line), [1, 9, 18])
    }

    func testInsertingBlockShiftsLaterAnchorPaths() {
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(baseDocument, options: MarkdownParseOptions())
        let edited = baseDocument.replacingOccurrences(
            of: "## Section One",
            with: "Inserted paragraph.\n\nAnother inserted paragraph.\n\n## Section One"
        )
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertTrue(outcome.usedIncremental)
        let expected = fullParse(edited)
        XCTAssertEqual(outcome.document, expected)
        XCTAssertEqual(outcome.document.anchors, expected.anchors)
    }

    func testMultipleSequentialEditsStayAligned() {
        let parser = MarkdownIncrementalParser()
        var text = baseDocument
        _ = parser.parse(text, options: MarkdownParseOptions())
        let edits = [
            ("Closing paragraph.", "Closing paragraph, edited."),
            ("## Section Two", "## Renamed Section"),
            ("- item b", "- item b\n- item c"),
            ("First paragraph", "Opening paragraph"),
            ("Closing paragraph, edited.", "Final paragraph.")
        ]
        for (old, new) in edits {
            text = text.replacingOccurrences(of: old, with: new)
            let outcome = parser.parse(text, options: MarkdownParseOptions())
            XCTAssertTrue(outcome.usedIncremental, "Edit \(old) -> \(new) should reuse segments")
            XCTAssertEqual(outcome.document, fullParse(text), "Mismatch after \(old) -> \(new)")
        }
    }

    func testDeletingBlockShiftsLaterAnchorPathsBack() {
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(baseDocument, options: MarkdownParseOptions())
        let edited = baseDocument.replacingOccurrences(
            of: "## Section One\n\n- item a\n- item b\n\n```swift\nlet x = 1\n```\n\n",
            with: ""
        )
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertTrue(outcome.usedIncremental)
        XCTAssertEqual(outcome.document, fullParse(edited))
    }

    func testSameTextReturnsCachedDocument() {
        let parser = MarkdownIncrementalParser()
        let first = parser.parse(baseDocument, options: MarkdownParseOptions())
        let second = parser.parse(baseDocument, options: MarkdownParseOptions())
        XCTAssertTrue(second.wasCached)
        XCTAssertEqual(second.document, first.document)
        XCTAssertEqual(second.parsedSegments, 0)
    }

    func testOptionsChangeForcesFullParse() {
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(baseDocument, options: MarkdownParseOptions())
        let options = MarkdownParseOptions(enableIntraEmphasis: false)
        let outcome = parser.parse(baseDocument, options: options)
        XCTAssertFalse(outcome.usedIncremental)
        XCTAssertFalse(outcome.wasCached)
        XCTAssertEqual(outcome.document, fullParse(baseDocument, options: options))
    }

    func testDocumentsWithGlobalFeaturesFallBackToFullParse() {
        let cases: [(String, MarkdownParseOptions)] = [
            ("---\ntitle: Doc\n---\n\n# One\n\nParagraph.", MarkdownParseOptions()),
            ("# One\n\nA footnote[^1].\n\nParagraph.\n\n[^1]: Note.", MarkdownParseOptions()),
            ("# One\n\nInline $x^2$ math.\n\nParagraph.", MarkdownParseOptions(enableInlineMath: true)),
            ("# One\n\n[toc]\n\nParagraph.", MarkdownParseOptions(enableTOC: true)),
            ("# One\n\nSee [link][ref].\n\n[ref]: https://example.com", MarkdownParseOptions()),
            ("# One\n\n<!--\nmultiline\n-->\n\nParagraph.", MarkdownParseOptions())
        ]
        for (text, options) in cases {
            let parser = MarkdownIncrementalParser()
            let initial = parser.parse(text, options: options)
            XCTAssertFalse(initial.usedIncremental)
            let edited = text + "\n\nExtra paragraph."
            let outcome = parser.parse(edited, options: options)
            XCTAssertFalse(outcome.usedIncremental, "Should fall back for: \(text)")
            XCTAssertEqual(outcome.document, fullParse(edited, options: options))
        }
    }

    func testLooseListAcrossBlankLinesIsNotSplit() {
        // `- a\n\n- b` is a single loose list; splitting at the blank line
        // would turn it into two separate lists.
        let text = "- a\n\n- b"
        let segments = MarkdownIncrementalParser.supportsIncrementalParsing(text, options: MarkdownParseOptions())
        XCTAssertTrue(segments)
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(text, options: MarkdownParseOptions())
        let edited = "- a\n\n- b\n\nParagraph."
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertEqual(outcome.document, fullParse(edited))
    }

    func testFencedCodeWithBlankLinesStaysInOneSegment() {
        let parser = MarkdownIncrementalParser()
        let text = "Before.\n\n```\nline one\n\nline two\n```\n\nAfter."
        _ = parser.parse(text, options: MarkdownParseOptions())
        let edited = text.replacingOccurrences(of: "Before.", with: "Changed before.")
        let outcome = parser.parse(edited, options: MarkdownParseOptions())
        XCTAssertTrue(outcome.usedIncremental)
        XCTAssertEqual(outcome.document, fullParse(edited))
    }

    func testRenderServiceCachesIdenticalParseAndReportsIncrementalOutcome() {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.incremental.\(UUID().uuidString)")
        let preferences = Preferences(defaults: suite ?? .standard)
        let service = RenderService(preferences: preferences)
        service.parseNow(text: baseDocument, options: preferences.parseOptions)
        XCTAssertFalse(service.lastParseOutcome?.wasCached ?? false)
        XCTAssertEqual(service.outline.map(\.title), ["Title", "Section One", "Section Two"])

        service.parseNow(text: baseDocument, options: preferences.parseOptions)
        XCTAssertTrue(service.lastParseOutcome?.wasCached ?? false)

        let edited = baseDocument.replacingOccurrences(of: "Closing paragraph.", with: "Closing.")
        service.parseNow(text: edited, options: preferences.parseOptions)
        XCTAssertTrue(service.lastParseOutcome?.usedIncremental ?? false)
        XCTAssertEqual(service.elements, fullParse(edited, options: preferences.parseOptions).elements)
    }

    func testLineOffsetIndexMatchesLineScan() {
        let text = "第一行\n🙂 line\n\nlast"
        let index = LineOffsetIndex(text)
        XCTAssertEqual(index.utf16Offset(forLine: 1), 0)
        XCTAssertEqual(index.utf16Offset(forLine: 2), 4)
        XCTAssertEqual(index.utf16Offset(forLine: 3), 12)
        XCTAssertEqual(index.utf16Offset(forLine: 4), 13)
        XCTAssertEqual(index.utf16Offset(forLine: 99), (text as NSString).length)
        XCTAssertEqual(index.utf16Offset(forLine: 0), 0)
        XCTAssertEqual(LineOffsetIndex("").utf16Offset(forLine: 2), 0)
    }
}
