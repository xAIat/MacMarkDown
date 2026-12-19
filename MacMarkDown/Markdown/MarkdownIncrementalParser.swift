import Foundation

/// Parses top-level document segments incrementally and reuses the unchanged
/// segments from the previous parse.
///
/// Only documents whose top-level blocks can be split safely at blank-line
/// boundaries (outside fenced code) and whose features are block-local are
/// eligible. Anything else (front matter, footnotes, math, TOCs, reference
/// link definitions, multi-line raw HTML blocks) falls back to a full parse,
/// so incremental parsing can never change the rendered output.
@MainActor
final class MarkdownIncrementalParser {

    struct Outcome {
        let document: ParsedDocument
        /// The parse reused at least one unchanged segment.
        let usedIncremental: Bool
        /// The cached document for the same text and options was returned.
        let wasCached: Bool
        /// Number of segments parsed from source in this call.
        let parsedSegments: Int
        /// Number of segments reused from the previous parse.
        let reusedSegments: Int
    }

    private struct Segment {
        let startLine: Int
        let source: String
        let parsed: ParsedDocument
    }

    private struct State {
        let text: String
        let options: MarkdownParseOptions
        let document: ParsedDocument
        /// Non-nil only when the document was split safely and the assembled
        /// segment output matched a full parse of the same text.
        let segments: [Segment]?
    }

    private let parser: MarkdownParser
    private var state: State?

    init(parser: MarkdownParser = MarkdownParser()) {
        self.parser = parser
    }

    /// Keeps the public parser's stateless contract while exposing reuse
    /// information to `RenderService` and its tests.
    func parse(_ text: String, options: MarkdownParseOptions) -> Outcome {
        if let state, state.text == text, state.options == options {
            return Outcome(
                document: state.document,
                usedIncremental: false,
                wasCached: true,
                parsedSegments: 0,
                reusedSegments: state.segments?.count ?? 0
            )
        }

        if let state,
           state.options == options,
           let cachedSegments = state.segments,
           Self.supportsIncrementalParsing(state.text, options: options),
           Self.supportsIncrementalParsing(text, options: options),
           let incremental = makeIncremental(
               oldSegments: cachedSegments,
               newText: text,
               options: options
           ) {
            let newState = State(
                text: text,
                options: options,
                document: incremental.document,
                segments: incremental.segments
            )
            self.state = newState
            return Outcome(
                document: incremental.document,
                usedIncremental: true,
                wasCached: false,
                parsedSegments: incremental.parsedSegments,
                reusedSegments: incremental.reusedSegments
            )
        }

        // Full parse. When the document is eligible, also parse its segments
        // and verify that they assemble to exactly the same result; only then
        // is the segment cache armed for future edits.
        let full = parser.parseDocument(text, options: options)
        let fragmentOptions = Self.fragmentOptions(from: options)
        var segments: [Segment]?
        var parsedSegments = 1
        if Self.supportsIncrementalParsing(text, options: options) {
            let ranges = Self.splitSegments(text)
            if ranges.count > 1 {
                var built: [Segment] = []
                built.reserveCapacity(ranges.count)
                for range in ranges {
                    let source = range.source
                    let fragment = parser.parseDocument(source, options: fragmentOptions)
                    built.append(Segment(startLine: range.startLine, source: source, parsed: fragment))
                }
                let assembled = Self.assemble(built)
                if assembled == full {
                    segments = built
                }
                parsedSegments = ranges.count + 1
            }
        }
        state = State(text: text, options: options, document: full, segments: segments)
        return Outcome(
            document: full,
            usedIncremental: false,
            wasCached: false,
            parsedSegments: parsedSegments,
            reusedSegments: 0
        )
    }

    // MARK: - Incremental assembly

    private struct NewSegment {
        let startLine: Int
        let source: String
    }

    private func makeIncremental(
        oldSegments: [Segment],
        newText: String,
        options: MarkdownParseOptions
    ) -> (document: ParsedDocument, segments: [Segment], parsedSegments: Int, reusedSegments: Int)? {
        let newRanges = Self.splitSegments(newText)
        let newSources = newRanges.map(\.source)

        var prefix = 0
        let maxPrefix = min(oldSegments.count, newSources.count)
        while prefix < maxPrefix, oldSegments[prefix].source == newSources[prefix] {
            prefix += 1
        }
        var suffix = 0
        let maxSuffix = min(oldSegments.count, newSources.count) - prefix
        while suffix < maxSuffix,
              oldSegments[oldSegments.count - 1 - suffix].source
                == newSources[newSources.count - 1 - suffix] {
            suffix += 1
        }

        if prefix + suffix == 0 {
            return nil
        }

        let fragmentOptions = Self.fragmentOptions(from: options)
        var built: [Segment] = []
        built.reserveCapacity(newRanges.count)
        var parsedSegments = 0
        var reusedSegments = 0

        for (index, range) in newRanges.enumerated() {
            let fragment: ParsedDocument
            if index < prefix {
                fragment = oldSegments[index].parsed
                reusedSegments += 1
            } else if index >= newRanges.count - suffix {
                let oldIndex = oldSegments.count - (newRanges.count - index)
                fragment = oldSegments[oldIndex].parsed
                reusedSegments += 1
            } else {
                fragment = parser.parseDocument(range.source, options: fragmentOptions)
                parsedSegments += 1
            }
            built.append(Segment(startLine: range.startLine, source: range.source, parsed: fragment))
        }

        let document = Self.assemble(built)
        return (document, built, parsedSegments, reusedSegments)
    }

    private static func assemble(_ segments: [Segment]) -> ParsedDocument {
        var elements: [MarkdownElement] = []
        var anchors: [DocumentAnchor] = []
        var outline: [DocumentOutlineItem] = []
        for segment in segments {
            let topIndex = elements.count
            let lineOffset = segment.startLine - 1
            elements.append(contentsOf: segment.parsed.elements)
            for anchor in segment.parsed.anchors {
                var path = anchor.path
                if !path.isEmpty {
                    path[0] += topIndex
                }
                anchors.append(DocumentAnchor(path: path, line: anchor.line + lineOffset))
            }
            for item in segment.parsed.outline {
                outline.append(DocumentOutlineItem(
                    level: item.level,
                    title: item.title,
                    line: item.line + lineOffset
                ))
            }
        }
        return ParsedDocument(elements: elements, anchors: anchors, outline: outline)
    }

    // MARK: - Segmentation

    private struct SegmentRange {
        let startLine: Int
        let source: String
    }

    private static func fragmentOptions(from options: MarkdownParseOptions) -> MarkdownParseOptions {
        var fragment = options
        // Front matter is only valid at the very start of the document and is
        // rejected by `supportsIncrementalParsing`; disabling detection keeps
        // a segment that starts with `---` from being misread as front matter.
        fragment.enableFrontMatter = false
        return fragment
    }

    private static func splitSegments(_ text: String) -> [SegmentRange] {
        let lines = text.components(separatedBy: "\n")
        guard !lines.isEmpty else { return [] }
        var starts = [0]
        var fence: (character: Character, length: Int)?

        for (index, line) in lines.enumerated() {
            if let active = fence {
                if MarkdownParser.isFenceClose(
                    line,
                    character: active.character,
                    length: active.length
                ) {
                    fence = nil
                }
                continue
            }
            if let opening = MarkdownParser.fenceOpening(line) {
                fence = opening
                continue
            }
            guard index > 0 else { continue }
            let previous = lines[index - 1]
            guard previous.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let first = line.first,
                  first != " ",
                  first != "\t",
                  !MarkdownParser.isListMarkerLine(trimmed)
            else { continue }
            starts.append(index)
        }

        var result: [SegmentRange] = []
        result.reserveCapacity(starts.count)
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1] : lines.count
            let source = lines[start..<end].joined(separator: "\n")
            result.append(SegmentRange(startLine: start + 1, source: source))
        }
        return result
    }

    // MARK: - Eligibility

    static func supportsIncrementalParsing(
        _ text: String,
        options: MarkdownParseOptions
    ) -> Bool {
        if options.enableFrontMatter, FrontMatter.extract(from: text) != nil {
            return false
        }
        if options.enableFootnotes, text.contains("[^") {
            return false
        }
        if options.enableTOC, text.range(of: "[toc]", options: .caseInsensitive) != nil {
            return false
        }
        if options.enableMath || options.enableInlineMath {
            if text.contains("\\[") || text.contains("\\(") || text.contains("$$") {
                return false
            }
            if options.enableInlineMath, text.contains("$") {
                return false
            }
        }

        let referenceDefinition = try? NSRegularExpression(pattern: #"^ {0,3}\[[^\]]+\]:"#)
        let multiLineHTML = try? NSRegularExpression(
            pattern: #"^ {0,3}<(?:!|\?|(?i:script|pre|style|textarea)(?:\s|>|$))"#
        )
        let lines = text.components(separatedBy: "\n")
        var fence: (character: Character, length: Int)?
        for line in lines {
            if let active = fence {
                if MarkdownParser.isFenceClose(
                    line,
                    character: active.character,
                    length: active.length
                ) {
                    fence = nil
                }
                continue
            }
            if let opening = MarkdownParser.fenceOpening(line) {
                fence = opening
                continue
            }
            let range = NSRange(location: 0, length: (line as NSString).length)
            if referenceDefinition?.firstMatch(in: line, range: range) != nil {
                return false
            }
            if multiLineHTML?.firstMatch(in: line, range: range) != nil {
                return false
            }
        }
        return true
    }
}
