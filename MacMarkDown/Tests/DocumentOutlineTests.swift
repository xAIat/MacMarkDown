import XCTest

@testable import MacMarkDownKit

@MainActor
final class DocumentOutlineTests: XCTestCase {

    func testParserCollectsHeadingOutlineInDocumentOrder() {
        let text = """
        ---
        title: Notes
        ---
        # Title

        ## Subtitle

        > ### Quoted

        Setext
        ======

        ```md
        # Not a heading
        ```
        """
        let parsed = MarkdownParser().parseDocument(text, options: MarkdownParseOptions())

        XCTAssertEqual(parsed.outline.map(\.level), [1, 2, 3, 1])
        XCTAssertEqual(parsed.outline.map(\.title), ["Title", "Subtitle", "Quoted", "Setext"])
        // Lines map back to the original document, past the front matter.
        XCTAssertEqual(parsed.outline.map(\.line), [4, 6, 8, 10])
    }

    func testOutlineIncludesNestedHeadingsInsideLists() throws {
        let parsed = MarkdownParser().parseDocument(
            "- Intro\n  - ### Nested\n",
            options: MarkdownParseOptions()
        )
        let nested = try XCTUnwrap(parsed.outline.first { $0.title == "Nested" })
        XCTAssertEqual(nested.level, 3)
        XCTAssertEqual(nested.line, 2)
    }

    func testRenderServicePublishesOutlineOnParse() {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.outline.\(UUID().uuidString)")
        let preferences = Preferences(defaults: suite ?? .standard)
        let service = RenderService(preferences: preferences)
        service.parseNow(text: "# One\n\n## Two", options: preferences.parseOptions)

        XCTAssertEqual(service.outline.map(\.title), ["One", "Two"])
    }

    func testUTF16OffsetForLineHandlesCJKAndEmoji() {
        let text = "第一行\n🙂 line\nlast"
        XCTAssertEqual(DocumentOutline.utf16Offset(forLine: 1, in: text), 0)
        // "第一行\n" is 4 UTF-16 units (1 + 1 + 1 + 1).
        XCTAssertEqual(DocumentOutline.utf16Offset(forLine: 2, in: text), 4)
        // "🙂 line\n" is 2 + 1 + 4 + 1 = 8 units.
        XCTAssertEqual(DocumentOutline.utf16Offset(forLine: 3, in: text), 12)
        XCTAssertEqual(DocumentOutline.utf16Offset(forLine: 99, in: text), (text as NSString).length)
        XCTAssertEqual(DocumentOutline.utf16Offset(forLine: 0, in: text), 0)
    }
}
