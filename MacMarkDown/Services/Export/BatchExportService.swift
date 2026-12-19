import Foundation

/// Output format for batch export.
public enum BatchExportFormat: String, CaseIterable, Sendable {
    case html
    case pdf

    public var fileExtension: String {
        switch self {
        case .html: return "html"
        case .pdf: return "pdf"
        }
    }
}

/// One file that could not be exported.
public struct BatchExportFailure: Sendable, Equatable, Identifiable {
    public var sourceURL: URL
    public var message: String
    public var id: String { sourceURL.path + "|" + message }

    public init(sourceURL: URL, message: String) {
        self.sourceURL = sourceURL
        self.message = message
    }
}

/// Summary of a batch export run.
public struct BatchExportResult: Sendable, Equatable {
    public var exportedURLs: [URL]
    public var failures: [BatchExportFailure]
    public var wasCancelled: Bool
    public var totalCount: Int

    public init(
        exportedURLs: [URL],
        failures: [BatchExportFailure],
        wasCancelled: Bool,
        totalCount: Int
    ) {
        self.exportedURLs = exportedURLs
        self.failures = failures
        self.wasCancelled = wasCancelled
        self.totalCount = totalCount
    }
}

/// Exports multiple Markdown files in one pass.
///
/// Each source is decoded with the same normalization as document loading,
/// exported with the current theme/parse options, and written to a
/// non-destructive destination name (`name.html`, `name-2.html`, …) so an
/// existing export is never overwritten. Failures are recorded per file and do
/// not stop the rest of the batch.
@MainActor
public enum BatchExportService {

    public static func export(
        files: [URL],
        to directory: URL,
        format: BatchExportFormat,
        theme: Theme,
        parser: MarkdownParser = MarkdownParser(),
        options: MarkdownParseOptions = MarkdownParseOptions(),
        pageOptions: PDFPageOptions = PDFPageOptions(),
        inlineStyles: Bool = true,
        highlighting: Bool = true,
        progress: ((Int, Int, URL) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) throws -> BatchExportResult {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var exported: [URL] = []
        var failures: [BatchExportFailure] = []
        var cancelled = false
        let total = files.count

        for (index, source) in files.enumerated() {
            if isCancelled?() == true {
                cancelled = true
                break
            }
            do {
                let text = try MarkdownDocument.readText(from: source)
                let title = source.deletingPathExtension().lastPathComponent
                let destination = uniqueDestination(
                    name: title,
                    extension: format.fileExtension,
                    in: directory
                )
                switch format {
                case .html:
                    var exportOptions = options
                    exportOptions.enableSyntaxHighlighting = highlighting
                    try ExportService.exportHTML(
                        text: text,
                        title: title,
                        theme: theme,
                        parser: parser,
                        options: exportOptions,
                        to: destination,
                        inlineStyles: inlineStyles,
                        highlighting: highlighting
                    )
                case .pdf:
                    try ExportService.exportPDF(
                        text: text,
                        title: title,
                        theme: theme,
                        parser: parser,
                        options: options,
                        pageOptions: pageOptions,
                        to: destination
                    )
                }
                exported.append(destination)
                progress?(index + 1, total, source)
            } catch {
                failures.append(BatchExportFailure(
                    sourceURL: source,
                    message: error.localizedDescription
                ))
                progress?(index + 1, total, source)
            }
        }

        return BatchExportResult(
            exportedURLs: exported,
            failures: failures,
            wasCancelled: cancelled,
            totalCount: total
        )
    }

    /// `name.ext`, then `name-2.ext`, `name-3.ext`, … skipping existing files.
    public static func uniqueDestination(
        name: String,
        extension fileExtension: String,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let base = name.isEmpty ? "Untitled" : name
        var candidate = directory.appendingPathComponent("\(base).\(fileExtension)")
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }
}
