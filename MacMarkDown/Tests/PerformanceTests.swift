import AppKit
import XCTest

@testable import MacMarkDownKit

/// Coarse performance benchmarks for the document pipeline.
///
/// These tests assert correctness around each measured operation and record
/// timings through `XCTest.measure`. They are also the target of
/// `scripts/benchmark.sh`, which runs only this class and prints the measured
/// clock times for before/after comparisons.
@MainActor
final class PerformanceTests: XCTestCase {

    private static let options: MarkdownParseOptions = MarkdownParseOptions()

    private static func measureOptions(iterations: Int = 3) -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = iterations
        return options
    }

    /// A mixed document with headings, emphasis, lists, tables, code blocks,
    /// and inline links: enough structure to exercise every parser pass while
    /// staying fast enough for CI.
    static func makeDocument(paragraphs: Int = 320) -> String {
        var lines: [String] = ["# Benchmark Document", "", "Intro paragraph with **bold** and *italic* text.", ""]
        for index in 0..<paragraphs {
            switch index % 5 {
            case 0:
                lines.append("## Section \(index)")
                lines.append("")
                lines.append("A paragraph with `inline code`, [a link](https://example.com/\(index)), and *emphasis*.")
                lines.append("")
            case 1:
                lines.append("- item one for \(index)")
                lines.append("- item two for \(index)")
                lines.append("- item three for \(index)")
                lines.append("")
            case 2:
                lines.append("> A blockquote line \(index) with **strong** content.")
                lines.append("")
            case 3:
                lines.append("```swift")
                lines.append("let value\(index) = \"benchmark\"")
                lines.append("print(value\(index).count)")
                lines.append("```")
                lines.append("")
            default:
                lines.append("| Column A | Column B |")
                lines.append("| --- | --- |")
                lines.append("| cell \(index) | value \(index) |")
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    func testLargeDocumentParsesCorrectly() {
        let text = Self.makeDocument()
        let parser = MarkdownParser()
        let result = parser.parseDocument(text, options: Self.options)
        XCTAssertFalse(result.elements.isEmpty)
        XCTAssertFalse(result.anchors.isEmpty)
        XCTAssertEqual(result.outline.first?.title, "Benchmark Document")
        XCTAssertGreaterThan(result.outline.count, 50)

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            _ = parser.parseDocument(text, options: Self.options)
        }
    }

    func testIncrementalParseReusesSegmentsAcrossEdits() {
        let base = Self.makeDocument()
        let editedA = base.replacingOccurrences(of: "Intro paragraph", with: "Edited intro A")
        let editedB = base.replacingOccurrences(of: "Intro paragraph", with: "Edited intro B")
        let parser = MarkdownIncrementalParser()
        _ = parser.parse(base, options: Self.options)

        var useA = false
        var outcome: MarkdownIncrementalParser.Outcome?
        measure(metrics: [XCTClockMetric()], options: Self.measureOptions(iterations: 5)) {
            useA.toggle()
            outcome = parser.parse(useA ? editedA : editedB, options: Self.options)
        }
        XCTAssertEqual(outcome?.document, MarkdownParser().parseDocument(
            useA ? editedA : editedB,
            options: Self.options
        ))
        XCTAssertEqual(outcome?.usedIncremental, true)
        XCTAssertGreaterThan(outcome?.reusedSegments ?? 0, 100)
    }

    func testSyntaxHighlightingPerformance() throws {
        let text = Self.makeDocument()
        let highlighter = MarkdownSyntaxHighlighter(theme: .default)
        let storage = NSTextStorage(string: text)
        let font = NSFont.systemFont(ofSize: 14)
        let paragraphStyle = NSParagraphStyle.default
        let markers = highlighter.apply(to: storage, font: font, paragraphStyle: paragraphStyle)
        XCTAssertFalse(markers.isEmpty)

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            _ = highlighter.apply(to: storage, font: font, paragraphStyle: paragraphStyle)
        }
    }

    func testScrollSyncMappingPerformance() {
        let anchors = (0..<800).map { CGFloat($0) * 24 }
        let service = ScrollSyncService()
        service.updateEditorAnchors(anchors)
        service.updatePreviewAnchors(anchors.map { $0 * 1.3 })
        let offsets = stride(from: CGFloat(0), through: 19_000, by: 60).map { $0 }

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            for offset in offsets {
                _ = service.previewOffset(
                    forEditorOffset: offset,
                    editorContentHeight: 19_200,
                    editorVisibleHeight: 800,
                    previewContentHeight: 25_000,
                    previewVisibleHeight: 800
                )
            }
        }
        let mapped = service.previewOffset(
            forEditorOffset: 0,
            editorContentHeight: 19_200,
            editorVisibleHeight: 800,
            previewContentHeight: 25_000,
            previewVisibleHeight: 800
        )
        XCTAssertEqual(mapped, 0, accuracy: 1)
        XCTAssertTrue(offsets.count > 300)
    }

    func testFindNavigationPerformance() {
        let text = (0..<600)
            .map { "Line \($0): the needle appears here and once more as needle." }
            .joined(separator: "\n")
        let controller = FindController()
        controller.query = "needle"
        controller.updateText(text)
        XCTAssertEqual(controller.matches.count, 1200)

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            for _ in 0..<200 {
                _ = controller.nextMatch()
            }
        }
        XCTAssertTrue(controller.nextMatch() != nil)
    }

    func testOutlineLineOffsetLookupPerformance() {
        let text = Self.makeDocument()
        let index = LineOffsetIndex(text)
        let lineCount = text.components(separatedBy: "\n").count

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            for line in stride(from: 1, through: lineCount, by: 5) {
                _ = index.utf16Offset(forLine: line)
            }
        }
        XCTAssertEqual(index.utf16Offset(forLine: lineCount), (text as NSString).length)
    }

    func testPreviewAttributeRenderingPerformance() {
        let text = Self.makeDocument(paragraphs: 120)
        let elements = MarkdownParser().parseDocument(text, options: Self.options).elements
        let renderer = AttributedRenderer(theme: .clearness)
        let rendered = renderer.render(elements)
        XCTAssertGreaterThan(rendered.attributed.length, 0)
        XCTAssertFalse(rendered.ranges.isEmpty)

        measure(metrics: [XCTClockMetric()], options: Self.measureOptions()) {
            _ = renderer.render(elements)
        }
    }
}
