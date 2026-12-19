import Foundation
import Observation

/// Coordinates Markdown parsing and preview updates.
///
/// The render service debounces text changes (default 300 ms) and re-parses
/// the document on the main actor, publishing the `[MarkdownElement]` output
/// that `MarkdownPreviewSurface` observes. Export renders its own HTML through
/// `Renderer`, so the service deliberately does not parse a second time here.
@MainActor
@Observable
public final class RenderService: @unchecked Sendable {

    public private(set) var elements: [MarkdownElement] = []
    /// Ordered scroll anchors shared with the editor (see `ParsedDocument`).
    public private(set) var anchors: [DocumentAnchor] = []
    /// Headings for the outline sidebar, in document order.
    public private(set) var outline: [DocumentOutlineItem] = []
    public private(set) var isRendering = false

    private let parser: MarkdownParser
    private let incrementalParser: MarkdownIncrementalParser
    private var workItem: DispatchWorkItem?
    private var latestText: String = ""
    private var latestOptions: MarkdownParseOptions = .init()

    /// Metrics from the most recent parse, used by tests and benchmarks.
    private(set) var lastParseOutcome: MarkdownIncrementalParser.Outcome?

    public init(parser: MarkdownParser = MarkdownParser(), preferences: Preferences = .shared) {
        self.parser = parser
        self.incrementalParser = MarkdownIncrementalParser(parser: parser)
    }

    // MARK: - Scheduling

    /// Parse immediately (no debounce).
    ///
    /// Repeated calls with the same text and options return the cached result,
    /// and edits that leave top-level blocks intact reuse the unchanged
    /// segments through `MarkdownIncrementalParser`.
    public func parseNow(text: String, options: MarkdownParseOptions) {
        workItem?.cancel()
        let outcome = incrementalParser.parse(text, options: options)
        lastParseOutcome = outcome
        guard !outcome.wasCached else { return }
        isRendering = true
        self.elements = outcome.document.elements
        self.anchors = outcome.document.anchors
        self.outline = outcome.document.outline
        isRendering = false
    }

    /// Schedule a debounced parse.
    public func scheduleRender(text: String, options: MarkdownParseOptions) {
        workItem?.cancel()
        latestText = text
        latestOptions = options

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.parseNow(text: self.latestText, options: self.latestOptions)
        }
        workItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Constants.defaultDebounceInterval,
            execute: work
        )
    }
}

// MARK: - Preferences extension

extension Preferences {
    /// The selected preview theme.
    public var previewTheme: Theme {
        Theme.theme(named: htmlStyleName)
    }
}