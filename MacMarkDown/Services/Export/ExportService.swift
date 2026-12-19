import Foundation
import AppKit

/// Handles export operations: HTML file export, PDF export via printing,
/// printing, and copying HTML to the clipboard.
@MainActor
public enum ExportService {

    public enum ExportError: LocalizedError, Equatable {
        case renderFailed
        case printFailed
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .renderFailed:
                return String(localized: "The document could not be rendered for printing.")
            case .printFailed:
                return String(localized: "The PDF could not be written.")
            case .cancelled:
                return String(localized: "The print job was cancelled.")
            }
        }
    }

    /// Export the rendered HTML to a file.
    ///
    /// - Parameters:
    ///   - inlineStyles: Include the theme stylesheet in the output.
    ///   - highlighting: Include code syntax highlighting spans and CSS.
    public static func exportHTML(
        text: String,
        title: String,
        theme: Theme,
        parser: MarkdownParser,
        options: MarkdownParseOptions = MarkdownParseOptions(),
        to url: URL,
        inlineStyles: Bool = true,
        highlighting: Bool = true
    ) throws {
        var options = options
        options.enableSyntaxHighlighting = highlighting
        let renderer = Renderer(parser: parser, theme: theme, options: options)
        let html = renderer.renderToHTML(text, title: title, inlineStyles: inlineStyles)
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Copy the rendered HTML document to the clipboard (`public.html` and a
    /// plain-text fallback). The HTML includes inline styles so pasting into a
    /// rich-text target keeps the formatting; the plain-text flavor carries the
    /// Markdown source instead of raw HTML tags.
    public static func copyHTML(
        text: String,
        title: String = "",
        theme: Theme = .clearness,
        parser: MarkdownParser,
        options: MarkdownParseOptions = MarkdownParseOptions(),
        pasteboard: NSPasteboard = .general
    ) {
        let renderer = Renderer(parser: parser, theme: theme, options: options)
        let html = renderer.renderToHTML(text, title: title, inlineStyles: true)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let data = html.data(using: .utf8) {
            pasteboard.setData(data, forType: .html)
        }
    }

    /// Export to PDF by printing rendered HTML to a file via a print job.
    ///
    /// Works on a copy of the shared print info so the user's page setup and
    /// the global "save to file" destination are never mutated or left behind,
    /// and reports a failure when the print operation cannot run.
    public static func exportPDF(
        text: String,
        title: String,
        theme: Theme,
        parser: MarkdownParser = MarkdownParser(),
        options: MarkdownParseOptions = MarkdownParseOptions(),
        pageOptions: PDFPageOptions = PDFPageOptions(),
        to url: URL
    ) throws {
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobDisposition] =
            NSPrintInfo.JobDisposition.save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        try print(
            text: text,
            title: title,
            theme: theme,
            parser: parser,
            options: options,
            pageOptions: pageOptions,
            printInfo: printInfo,
            showsPanel: false
        )
    }

    /// Print the rendered document with the standard print panel.
    public static func print(
        text: String,
        title: String,
        theme: Theme,
        parser: MarkdownParser = MarkdownParser(),
        options: MarkdownParseOptions = MarkdownParseOptions(),
        pageOptions: PDFPageOptions = PDFPageOptions()
    ) throws {
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        try print(
            text: text,
            title: title,
            theme: theme,
            parser: parser,
            options: options,
            pageOptions: pageOptions,
            printInfo: printInfo,
            showsPanel: true
        )
    }

    // MARK: - Printing core

    private static func print(
        text: String,
        title: String,
        theme: Theme,
        parser: MarkdownParser,
        options: MarkdownParseOptions,
        pageOptions: PDFPageOptions,
        printInfo: NSPrintInfo,
        showsPanel: Bool
    ) throws {
        guard let attributed = attributedDocument(
            text: text,
            title: title,
            theme: theme,
            parser: parser,
            options: options
        ) else {
            throw ExportError.renderFailed
        }

        let pageWidth = max(1, printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin)
        let textView = PaginatedPrintTextView(
            frame: NSRect(x: 0, y: 0, width: pageWidth, height: printInfo.paperSize.height)
        )
        textView.pageOptions = pageOptions
        textView.documentTitle = title
        textView.textStorage?.setAttributedString(attributed)
        textView.sizeToFit()
        printInfo.dictionary()[NSPrintInfo.AttributeKey(rawValue: "NSPrintHeaderAndFooter")] =
            NSNumber(value: pageOptions.isEnabled)

        let operation = NSPrintOperation(view: textView, printInfo: printInfo)
        operation.showsPrintPanel = showsPanel
        operation.showsProgressPanel = showsPanel
        if !title.isEmpty {
            operation.jobTitle = title
        }
        if !operation.run() {
            throw showsPanel ? ExportError.cancelled : ExportError.printFailed
        }
    }

    /// `NSTextView` subclass that supplies page headers/footers to AppKit's
    /// print pagination. `NSPrintHeaderAndFooter` asks the view for these
    /// properties once per page.
    @MainActor
    private final class PaginatedPrintTextView: NSTextView {
        var pageOptions = PDFPageOptions()
        var documentTitle = ""

        override var pageHeader: NSAttributedString {
            pageAttributedString(pageOptions.headerTemplate)
        }

        override var pageFooter: NSAttributedString {
            pageAttributedString(pageOptions.footerTemplate)
        }

        private func pageAttributedString(_ template: String) -> NSAttributedString {
            guard !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return NSAttributedString()
            }
            let operation = NSPrintOperation.current
            let page = max(1, operation?.currentPage ?? 1)
            let range = operation?.pageRange ?? NSRange(location: page, length: page)
            var pageCount = range.length
            if pageCount <= 0 || pageCount > 100_000 {
                pageCount = page
            }
            let rendered = PDFPageTemplate.render(
                template,
                title: documentTitle,
                page: page,
                pageCount: pageCount
            )
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            return NSAttributedString(
                string: rendered,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9),
                    .foregroundColor: NSColor(calibratedWhite: 0.35, alpha: 1),
                    .paragraphStyle: style
                ]
            )
        }
    }

    /// HTML → `NSAttributedString` using AppKit's HTML importer.
    private static func attributedDocument(
        text: String,
        title: String,
        theme: Theme,
        parser: MarkdownParser,
        options: MarkdownParseOptions
    ) -> NSAttributedString? {
        let attrs: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]
        let renderer = Renderer(parser: parser, theme: theme, options: options)
        let html = renderer.renderToHTML(text, title: title, inlineStyles: true)
        guard let data = html.data(using: .utf8),
              let attributed = try? NSAttributedString(data: data, options: attrs, documentAttributes: nil)
        else { return nil }
        return attributed
    }
}