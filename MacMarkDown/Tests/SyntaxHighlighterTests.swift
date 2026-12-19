import AppKit
import XCTest
@testable import MacMarkDownKit

@MainActor
final class SyntaxHighlighterTests: XCTestCase {

    private let theme = EditorTheme.defaultLight
    private let font = NSFont.systemFont(ofSize: 14)
    private var paragraph: NSParagraphStyle { NSParagraphStyle.default }

    private func attributed(_ text: String) -> NSAttributedString {
        MarkdownSyntaxHighlighter(theme: theme)
            .attributedString(for: text, font: font, paragraphStyle: paragraph)
    }

    private func color(at index: Int, in string: NSAttributedString) -> NSColor? {
        string.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
    }

    func testBaseColor() {
        let attrs = attributed("plain text")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsTextColor)
    }

    func testATXHeading() {
        let attrs = attributed("# Hello")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsHeadingColor)
        XCTAssertEqual(color(at: 6, in: attrs), theme.nsHeadingColor)
    }

    func testSetextHeading() {
        let attrs = attributed("Title\n=====")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsHeadingColor)
    }

    func testUnorderedListMarker() {
        let attrs = attributed("- Item")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsListMarkerColor)
        XCTAssertEqual(color(at: 2, in: attrs), theme.nsTextColor)
    }

    func testOrderedListMarker() {
        let attrs = attributed("1. Item")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsListMarkerColor)
    }

    func testBlockquoteMarker() {
        let attrs = attributed("> quoted")
        XCTAssertEqual(color(at: 0, in: attrs), theme.nsQuoteColor)
    }

    func testFencedCodeBlock() {
        let attrs = attributed("```swift\nlet x = 1\n```")
        XCTAssertEqual(color(at: 3, in: attrs), theme.nsCodeColor)
    }

    func testInlineCode() {
        let attrs = attributed("A `x` B")
        let x = (attrs.string as NSString).range(of: "x").location
        XCTAssertEqual(color(at: x, in: attrs), theme.nsCodeColor)
    }

    func testStrong() {
        let attrs = attributed("**bold**")
        XCTAssertEqual(color(at: 2, in: attrs), theme.nsStrongColor)
        let fontAt = attrs.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        let traits = NSFontManager.shared.traits(of: fontAt!)
        XCTAssertTrue(traits.contains(.boldFontMask))
    }

    func testEmphasis() {
        let attrs = attributed("*italic*")
        XCTAssertEqual(color(at: 1, in: attrs), theme.nsEmphasisColor)
    }

    func testLink() {
        let attrs = attributed("[Apple](https://apple.com)")
        let textRange = (attrs.string as NSString).range(of: "Apple")
        XCTAssertEqual(color(at: textRange.location, in: attrs), theme.nsLinkColor)
        let urlRange = (attrs.string as NSString).range(of: "https://apple.com")
        XCTAssertEqual(color(at: urlRange.location, in: attrs), theme.nsCodeColor)
    }

    func testStrikethrough() {
        let attrs = attributed("~~gone~~")
        let strikethrough = attrs.attribute(
            .strikethroughStyle, at: 2, effectiveRange: nil
        ) as? Int
        XCTAssertEqual(strikethrough, NSUnderlineStyle.single.rawValue)
    }

    func testInlineCodeSuppressesStrong() {
        let attrs = attributed("`**not bold**`")
        let loc = (attrs.string as NSString).range(of: "**not bold**").location
        XCTAssertEqual(color(at: loc, in: attrs), theme.nsCodeColor)
    }

    // MARK: - Incremental highlighting

    private func assertMatchesFullHighlight(
        _ storage: NSTextStorage,
        font: NSFont,
        paragraph: NSParagraphStyle,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expected = MarkdownSyntaxHighlighter(theme: theme)
            .attributedString(for: storage.string, font: font, paragraphStyle: paragraph)
        XCTAssertEqual(storage.string, expected.string, file: file, line: line)
        XCTAssertEqual(storage.length, expected.length, file: file, line: line)
        for index in 0..<min(storage.length, expected.length) {
            let actualColor = storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
            let expectedColor = expected.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
            XCTAssertEqual(actualColor, expectedColor, "foreground at \(index)", file: file, line: line)
            let actualFont = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
            let expectedFont = expected.attribute(.font, at: index, effectiveRange: nil) as? NSFont
            XCTAssertEqual(actualFont?.fontName, expectedFont?.fontName, "font at \(index)", file: file, line: line)
            XCTAssertEqual(actualFont?.pointSize, expectedFont?.pointSize, "size at \(index)", file: file, line: line)
            let actualStrike = storage.attribute(.strikethroughStyle, at: index, effectiveRange: nil) as? Int
            let expectedStrike = expected.attribute(.strikethroughStyle, at: index, effectiveRange: nil) as? Int
            XCTAssertEqual(actualStrike, expectedStrike, "strikethrough at \(index)", file: file, line: line)
        }
    }

    func testIncrementalEditMatchesFullHighlight() {
        let highlighter = MarkdownSyntaxHighlighter(theme: theme)
        let storage = NSTextStorage(string: "plain\ntext")
        let markers = highlighter.apply(to: storage, font: font, paragraphStyle: paragraph)

        storage.replaceCharacters(in: NSRange(location: 6, length: 4), with: "**bold**")
        let updated = highlighter.applyIncremental(
            to: storage,
            font: font,
            paragraphStyle: paragraph,
            changedRange: NSRange(location: 6, length: 8),
            changeInLength: 4,
            previousFenceMarkers: markers
        )
        XCTAssertNotNil(updated)
        assertMatchesFullHighlight(storage, font: font, paragraph: paragraph)
        XCTAssertEqual(color(at: 8, in: storage), theme.nsStrongColor)
    }

    func testIncrementalEditInsideFencedCodeBlockStaysCodeColored() {
        let highlighter = MarkdownSyntaxHighlighter(theme: theme)
        let source = "```swift\nlet x = 1\n```\nplain"
        let storage = NSTextStorage(string: source)
        let markers = highlighter.apply(to: storage, font: font, paragraphStyle: paragraph)

        let oldRange = (source as NSString).range(of: "let x = 1")
        storage.replaceCharacters(in: oldRange, with: "let y = 2")
        let updated = highlighter.applyIncremental(
            to: storage,
            font: font,
            paragraphStyle: paragraph,
            changedRange: oldRange,
            changeInLength: 0,
            previousFenceMarkers: markers
        )
        XCTAssertNotNil(updated, "an edit inside a code block keeps the fence structure")
        assertMatchesFullHighlight(storage, font: font, paragraph: paragraph)
        XCTAssertEqual(color(at: oldRange.location, in: storage), theme.nsCodeColor)
    }

    func testIncrementalFenceEditRequestsFullFallback() {
        let highlighter = MarkdownSyntaxHighlighter(theme: theme)
        let storage = NSTextStorage(string: "```\ncode\n```")
        let markers = highlighter.apply(to: storage, font: font, paragraphStyle: paragraph)

        storage.replaceCharacters(in: NSRange(location: 0, length: 3), with: "``")
        let updated = highlighter.applyIncremental(
            to: storage,
            font: font,
            paragraphStyle: paragraph,
            changedRange: NSRange(location: 0, length: 2),
            changeInLength: -1,
            previousFenceMarkers: markers
        )
        XCTAssertNil(updated, "editing a fence delimiter must fall back to a full pass")
    }

    func testIncrementalSetextEditMatchesFullHighlight() {
        let highlighter = MarkdownSyntaxHighlighter(theme: theme)
        let storage = NSTextStorage(string: "Title\n=====\n\nbody")
        let markers = highlighter.apply(to: storage, font: font, paragraphStyle: paragraph)

        storage.replaceCharacters(in: NSRange(location: 0, length: 5), with: "New Title")
        let updated = highlighter.applyIncremental(
            to: storage,
            font: font,
            paragraphStyle: paragraph,
            changedRange: NSRange(location: 0, length: 9),
            changeInLength: 4,
            previousFenceMarkers: markers
        )
        XCTAssertNotNil(updated)
        assertMatchesFullHighlight(storage, font: font, paragraph: paragraph)
        XCTAssertEqual(color(at: 0, in: storage), theme.nsHeadingColor)
    }
}
