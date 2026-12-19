import AppKit
import PDFKit
import XCTest

@testable import MacMarkDownKit

@MainActor
final class ExportServiceTests: XCTestCase {

    private func temporaryURL(_ name: String) -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacMarkDownTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    func testExportHTMLWritesRenderedSelfContainedDocument() throws {
        let url = temporaryURL("export.html")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try ExportService.exportHTML(
            text: "# Title\n\nA **bold** paragraph.\n\n```swift\nlet x = 1\n```",
            title: "Export",
            theme: .clearness,
            parser: MarkdownParser(),
            to: url,
            inlineStyles: true,
            highlighting: true
        )
        let html = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(html.contains("<title>Export</title>"))
        XCTAssertTrue(html.contains("<h1"))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
        XCTAssertTrue(html.contains("<span class=\"tok-"), "syntax highlighting spans should be emitted")
        XCTAssertFalse(html.contains("<script src="))
        XCTAssertFalse(html.contains("<link "))
    }

    func testExportHTMLWithoutStylesSkipsThemeStylesheet() throws {
        let url = temporaryURL("plain.html")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try ExportService.exportHTML(
            text: "hello",
            title: "",
            theme: .clearness,
            parser: MarkdownParser(),
            to: url,
            inlineStyles: false,
            highlighting: false
        )
        let html = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(html.contains("<p>hello</p>"))
        XCTAssertFalse(html.contains("--bg"), "theme variables should be omitted without inline styles")
    }

    func testExportHTMLWithHighlightingDisabledOmitsTokenSpans() throws {
        let url = temporaryURL("nohighlight.html")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try ExportService.exportHTML(
            text: "```swift\nlet x = 1\n```",
            title: "Code",
            theme: .clearness,
            parser: MarkdownParser(),
            to: url,
            inlineStyles: true,
            highlighting: false
        )
        let html = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(html.contains("<span class=\"tok-"))
    }

    func testCopyHTMLPlacesHTMLAndMarkdownOnPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        ExportService.copyHTML(
            text: "# Heading\n\n**bold**",
            title: "Copied",
            theme: .clearness,
            parser: MarkdownParser(),
            pasteboard: pasteboard
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "# Heading\n\n**bold**")
        let htmlData = pasteboard.data(forType: .html)
        let html = String(data: htmlData ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(html.contains("<h1"))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
    }

    func testExportPDFWritesPDFFile() throws {
        let url = temporaryURL("export.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try ExportService.exportPDF(
            text: "# PDF Title\n\nHello from the export test.",
            title: "PDF Export",
            theme: .clearness,
            parser: MarkdownParser(),
            to: url
        )
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 100)
        XCTAssertEqual(String(data: data.prefix(5), encoding: .ascii), "%PDF-")
    }

    // MARK: - PDF page templates

    func testPDFPageTemplateExpandsKnownPlaceholdersAndKeepsUnknown() {
        let options = PDFPageOptions(
            headerTemplate: "Draft {unknown}",
            footerTemplate: "{title} — {page}/{pages} · {date}"
        )
        let date = Date(timeIntervalSince1970: 0)
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        XCTAssertTrue(options.isEnabled)
        XCTAssertEqual(
            options.headerText(title: "Report", page: 1, pageCount: 3, date: date, timeZone: utc),
            "Draft {unknown}"
        )
        XCTAssertEqual(
            options.footerText(title: "Report", page: 2, pageCount: 3, date: date, timeZone: utc),
            "Report — 2/3 · 1970-01-01"
        )
    }

    func testPDFPageOptionsDisabledWhenTemplatesBlank() {
        let options = PDFPageOptions(headerTemplate: "  ", footerTemplate: "\n")
        XCTAssertFalse(options.isEnabled)
        XCTAssertEqual(PDFPageTemplate.render("", title: "T", page: 1, pageCount: 1), "")
    }

    func testExportPDFWritesHeaderAndFooterWithPageNumbers() throws {
        let url = temporaryURL("headers.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let body = (0..<140)
            .map { "Paragraph \($0): The quick brown fox jumps over the lazy dog." }
            .joined(separator: "\n\n")
        try ExportService.exportPDF(
            text: "# Long Document\n\n" + body,
            title: "Quarterly Report",
            theme: .clearness,
            parser: MarkdownParser(),
            pageOptions: PDFPageOptions(
                headerTemplate: "Header: {title}",
                footerTemplate: "Page {page} of {pages}"
            ),
            to: url
        )
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(document.pageCount, 1)
        let allText = (0..<document.pageCount)
            .compactMap { document.page(at: $0)?.string }
            .joined(separator: "\n")
        XCTAssertTrue(allText.contains("Header: Quarterly Report"))
        XCTAssertTrue(allText.contains("Page 1 of \(document.pageCount)"))
        XCTAssertTrue(allText.contains("Page \(document.pageCount) of \(document.pageCount)"))
    }

    // MARK: - Batch export

    func testBatchExportHTMLExportsAllFilesAndUsesUniqueNames() throws {
        let root = temporaryURL("batch").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let first = sources.appendingPathComponent("alpha.md")
        let second = sources.appendingPathComponent("beta.md")
        try "# Alpha\n\nBody".write(to: first, atomically: true, encoding: .utf8)
        try "# Beta\n\nBody".write(to: second, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "existing".write(
            to: output.appendingPathComponent("alpha.html"),
            atomically: true,
            encoding: .utf8
        )

        var progressCalls: [(Int, Int)] = []
        let result = try BatchExportService.export(
            files: [first, second],
            to: output,
            format: .html,
            theme: .clearness,
            parser: MarkdownParser(),
            progress: { done, total, _ in progressCalls.append((done, total)) }
        )

        XCTAssertFalse(result.wasCancelled)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.exportedURLs.map(\.lastPathComponent), ["alpha-2.html", "beta.html"])
        XCTAssertEqual(progressCalls.map(\.0), [1, 2])
        XCTAssertEqual(progressCalls.map(\.1), [2, 2])
        let alphaHTML = try String(
            contentsOf: output.appendingPathComponent("alpha-2.html"),
            encoding: .utf8
        )
        XCTAssertTrue(alphaHTML.contains("<h1"))
        XCTAssertTrue(alphaHTML.contains("Alpha"))
        let betaHTML = try String(contentsOf: result.exportedURLs[1], encoding: .utf8)
        XCTAssertTrue(betaHTML.contains("Beta"))
    }

    func testBatchExportRecordsFailureAndContinues() throws {
        let root = temporaryURL("batch-fail").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let good = sources.appendingPathComponent("good.md")
        try "# Good".write(to: good, atomically: true, encoding: .utf8)
        let missing = sources.appendingPathComponent("missing.md")

        let result = try BatchExportService.export(
            files: [missing, good],
            to: output,
            format: .html,
            theme: .clearness,
            parser: MarkdownParser()
        )

        XCTAssertEqual(result.exportedURLs.map(\.lastPathComponent), ["good.html"])
        XCTAssertEqual(result.failures.map(\.sourceURL.lastPathComponent), ["missing.md"])
        XCTAssertEqual(result.totalCount, 2)
    }

    func testBatchExportPDFWritesPDFFilesAndHonorsCancellation() throws {
        let root = temporaryURL("batch-pdf").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let first = sources.appendingPathComponent("one.md")
        let second = sources.appendingPathComponent("two.md")
        try "# One\n\nText".write(to: first, atomically: true, encoding: .utf8)
        try "# Two\n\nText".write(to: second, atomically: true, encoding: .utf8)

        let result = try BatchExportService.export(
            files: [first, second],
            to: output,
            format: .pdf,
            theme: .clearness,
            parser: MarkdownParser(),
            pageOptions: PDFPageOptions(headerTemplate: "{title}", footerTemplate: "{page}/{pages}")
        )
        XCTAssertEqual(result.exportedURLs.count, 2)
        for url in result.exportedURLs {
            let data = try Data(contentsOf: url)
            XCTAssertEqual(String(data: data.prefix(5), encoding: .ascii), "%PDF-")
        }

        let cancelOutput = root.appendingPathComponent("cancel", isDirectory: true)
        let cancelled = try BatchExportService.export(
            files: [first, second],
            to: cancelOutput,
            format: .html,
            theme: .clearness,
            parser: MarkdownParser(),
            isCancelled: { true }
        )
        XCTAssertTrue(cancelled.wasCancelled)
        XCTAssertTrue(cancelled.exportedURLs.isEmpty)
    }

    func testBatchExportThrowsWhenDestinationIsAFile() throws {
        let root = temporaryURL("batch-bad-dest").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.md")
        try "# Hi".write(to: source, atomically: true, encoding: .utf8)
        let blockingFile = root.appendingPathComponent("not-a-directory")
        try "x".write(to: blockingFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try BatchExportService.export(
            files: [source],
            to: blockingFile,
            format: .html,
            theme: .clearness,
            parser: MarkdownParser()
        ))
    }

    @MainActor
    func testPreferencesStorePDFPageTemplates() {
        let suiteName = "MacMarkDownTests.pdfPrefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.pdfPageOptions.footerTemplate, "{title} — {page}/{pages}")
        XCTAssertEqual(preferences.pdfPageOptions.headerTemplate, "")

        preferences.pdfHeaderTemplate = "{title}"
        preferences.pdfFooterTemplate = "Page {page}"
        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.pdfPageOptions.headerTemplate, "{title}")
        XCTAssertEqual(reloaded.pdfPageOptions.footerTemplate, "Page {page}")
    }
}
