import AppKit

/// Colors Markdown source text inside the editor pane using an `EditorTheme`.
///
/// This is a lightweight, order-based tokenizer that maps Markdown token
/// categories (title, emphasis, strong, code, link, quote, list marker,
/// heading, bold, italic) onto AppKit text attributes.
///
/// Approach:
/// 1. A base attribute set is applied to the whole document.
/// 2. Fenced code blocks are colored as a single unit and excluded from the
///    inline passes (a line-based approximation of Markdown's "code spans
///    suppress inline markup" rule).
/// 3. Each remaining line gets block-level tokens (headings, blockquotes,
///    list markers) and then inline tokens (code, links, strong, emphasis,
///    strikethrough), with an "occupied ranges" set so a later pass never
///    re-colors inside an earlier token (e.g. `**bold**` inside a code span).
public struct MarkdownSyntaxHighlighter {

    public let theme: EditorTheme

    public init(theme: EditorTheme) {
        self.theme = theme
    }

    // MARK: - Public API

    /// Produces a fully-attributed copy of `text`.
    public func attributedString(
        for text: String,
        font: NSFont,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let storage = NSTextStorage(string: text)
        apply(to: storage, font: font, paragraphStyle: paragraphStyle)
        return storage
    }

    /// Applies base + token attributes to `storage` (typically the editor's
    /// text storage). Nested calls are safe: the storage is wrapped in
    /// `beginEditing()`/`endEditing()`.
    ///
    /// Returns the ranges of the fenced-code delimiter lines so the caller can
    /// reuse them for incremental updates (`applyIncremental`).
    @discardableResult
    public func apply(to storage: NSTextStorage, font: NSFont, paragraphStyle: NSParagraphStyle) -> [NSRange] {
        let content = storage.string as NSString
        guard content.length > 0 else { return [] }

        let lines = Self.lineRanges(in: content)
        let fences = Self.scanFences(in: lines, content: content)

        storage.beginEditing()
        defer { storage.endEditing() }

        storage.setAttributes(
            baseAttributes(font: font, paragraphStyle: paragraphStyle),
            range: NSRange(location: 0, length: content.length)
        )

        for range in fences.blocks {
            storage.addAttributes(codeAttributes(inline: false), range: range)
        }

        // One pass over the lines, with a moving code-block cursor instead of
        // a linear `contains` per line.
        var blockIndex = 0
        for lineRange in lines {
            while blockIndex < fences.blocks.count,
                  NSMaxRange(fences.blocks[blockIndex]) <= lineRange.location {
                blockIndex += 1
            }
            if blockIndex < fences.blocks.count {
                let block = fences.blocks[blockIndex]
                if block.location <= lineRange.location, lineRange.location < NSMaxRange(block) {
                    continue
                }
            }
            highlightLine(content, lineRange: lineRange, storage: storage, font: font)
        }
        return fences.markers
    }

    /// Re-highlights only the lines affected by a text edit. Returns the new
    /// fence-delimiter marker ranges, or `nil` when the edit touched a fence
    /// delimiter (or the previous state is unknown) so the caller must fall
    /// back to a full `apply`.
    ///
    /// `changedRange` is the edited range in the *updated* text and
    /// `changeInLength` is `NSTextStorage.changeInLength`.
    @discardableResult
    public func applyIncremental(
        to storage: NSTextStorage,
        font: NSFont,
        paragraphStyle: NSParagraphStyle,
        changedRange: NSRange,
        changeInLength: Int,
        previousFenceMarkers: [NSRange]?
    ) -> [NSRange]? {
        guard let previousFenceMarkers else { return nil }
        let content = storage.string as NSString
        guard content.length > 0 else { return [] }
        guard changedRange.location != NSNotFound else { return nil }

        let editStart = min(max(0, changedRange.location), content.length)
        let editLength = min(max(0, changedRange.length), content.length - editStart)
        let oldLength = editLength - changeInLength
        guard oldLength >= 0 else { return nil }
        let oldEnd = editStart + oldLength

        // An edit on or immediately next to a fence delimiter line can alter
        // the fence pairing for the rest of the document: fall back to a full
        // pass so code-block membership can never drift.
        for marker in previousFenceMarkers {
            if oldLength == 0 {
                if editStart >= marker.location, editStart <= NSMaxRange(marker) { return nil }
            } else if editStart <= NSMaxRange(marker), oldEnd >= marker.location {
                return nil
            }
        }

        let lines = Self.lineRanges(in: content)
        guard !lines.isEmpty else { return [] }
        let fences = Self.scanFences(in: lines, content: content)

        // Shift the previous delimiters past the edit and verify the fence
        // structure is unchanged; otherwise the whole document may have
        // different code blocks.
        var shifted: [NSRange] = []
        shifted.reserveCapacity(previousFenceMarkers.count)
        for marker in previousFenceMarkers {
            if marker.location >= oldEnd {
                shifted.append(NSRange(
                    location: marker.location + changeInLength,
                    length: marker.length
                ))
            } else if NSMaxRange(marker) <= editStart {
                shifted.append(marker)
            } else {
                return nil
            }
        }
        guard shifted == fences.markers else { return nil }

        let firstLine = Self.lineIndex(containing: editStart, lines: lines)
        let lastProbe: Int
        if editLength == 0 {
            lastProbe = min(editStart, content.length - 1)
        } else {
            lastProbe = min(editStart + editLength - 1, content.length - 1)
        }
        let lastLine = Self.lineIndex(containing: lastProbe, lines: lines)
        // Include one context line on either side: a setext underline heading
        // styles the previous line, and an edit can change which line an
        // underline follows.
        let first = max(0, firstLine - 1)
        let last = min(lines.count - 1, lastLine + 1)
        let rangeStart = lines[first].location
        let rangeEnd = last + 1 < lines.count ? lines[last + 1].location : content.length

        storage.beginEditing()
        defer { storage.endEditing() }

        storage.setAttributes(
            baseAttributes(font: font, paragraphStyle: paragraphStyle),
            range: NSRange(location: rangeStart, length: rangeEnd - rangeStart)
        )

        var blockIndex = 0
        for index in first...last {
            let lineRange = lines[index]
            while blockIndex < fences.blocks.count,
                  NSMaxRange(fences.blocks[blockIndex]) <= lineRange.location {
                blockIndex += 1
            }
            if blockIndex < fences.blocks.count {
                let block = fences.blocks[blockIndex]
                if block.location <= lineRange.location, lineRange.location < NSMaxRange(block) {
                    var codeRange = lineRange
                    if NSMaxRange(lineRange) < NSMaxRange(block), NSMaxRange(lineRange) < content.length {
                        codeRange.length += 1
                    }
                    storage.addAttributes(codeAttributes(inline: false), range: codeRange)
                    continue
                }
            }
            highlightLine(content, lineRange: lineRange, storage: storage, font: font)
        }
        return fences.markers
    }

    // MARK: - Base / code attributes

    private func baseAttributes(font: NSFont, paragraphStyle: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: theme.nsTextColor,
        ]
    }

    private func codeAttributes(inline: Bool) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: theme.nsCodeColor,
        ]
        if inline {
            attributes[.backgroundColor] = theme.nsCodeColor.withAlphaComponent(0.14)
        }
        return attributes
    }

    // MARK: - Line highlighting

    private func highlightLine(
        _ content: NSString,
        lineRange: NSRange,
        storage: NSTextStorage,
        font: NSFont
    ) {
        let line = content.substring(with: lineRange)
        let lineNS = line as NSString
        let base = lineRange.location

        // ATX headings: `#` … `######` followed by whitespace or end-of-line.
        if Self.headingRegex.firstMatch(in: line, range: fullRange(of: lineNS)) != nil {
            storage.addAttributes(
                Self.headingAttributes(theme: theme, font: font),
                range: NSRange(location: base, length: lineNS.length)
            )
            return
        }

        // Setext headings: a line of `=`/`-` underlines the previous line.
        if Self.setextUnderlineRegex.firstMatch(in: line, range: fullRange(of: lineNS)) != nil {
            let titleStart = Self.locationOfFirstNewlineBefore(max(lineRange.location - 1, 0), in: content) + 1
            let titleLength = lineRange.location - titleStart
            if titleLength > 0 {
                storage.addAttributes(
                    Self.headingAttributes(theme: theme, font: font),
                    range: NSRange(location: titleStart, length: titleLength)
                )
            }
            storage.addAttributes(
                Self.headingAttributes(theme: theme, font: font),
                range: NSRange(location: base, length: lineNS.length)
            )
            return
        }

        var inlineStart = 0

        // Blockquote markers: `>`, `> >`, …
        if let match = Self.blockquoteRegex.firstMatch(in: line, range: fullRange(of: lineNS)) {
            let markerRange = match.range(at: 1)
            guard markerRange.location != NSNotFound else { return }
            storage.addAttributes(
                [.foregroundColor: theme.nsQuoteColor],
                range: shifted(base, markerRange)
            )
            inlineStart = max(inlineStart, markerRange.location + markerRange.length)
        }

        // Unordered list markers: `- item`, `* item`, `+ item`
        // Ordered list markers: `1. item`, `12) item`
        if let match = (Self.unorderedListRegex.firstMatch(in: line, range: fullRange(of: lineNS))
                        ?? Self.orderedListRegex.firstMatch(in: line, range: fullRange(of: lineNS))) {
            let markerRange = match.range(at: 1)
            guard markerRange.location != NSNotFound else { return }
            let markerFont = Self.withTrait(.boldFontMask, on: font)
            storage.addAttributes(
                [.foregroundColor: theme.nsListMarkerColor, .font: markerFont],
                range: shifted(base, markerRange)
            )
            inlineStart = max(inlineStart, markerRange.location + markerRange.length)
        }

        // Indented code lines (4 spaces or a tab) are colored wholesale.
        if Self.indentedLineRegex.firstMatch(in: line, range: fullRange(of: lineNS)) != nil {
            storage.addAttributes(
                codeAttributes(inline: false),
                range: NSRange(location: base, length: lineNS.length)
            )
            return
        }

        highlightInline(lineNS, start: inlineStart, base: base, storage: storage, font: font)
    }

    // MARK: - Inline tokens

    /// Applies code, links, strong, emphasis and strikethrough on a single
    /// line. Each pass consults `occupied` so tokens never overlap.
    private func highlightInline(
        _ line: NSString,
        start: Int,
        base: Int,
        storage: NSTextStorage,
        font: NSFont
    ) {
        var occupied: [NSRange] = []

        // Inline code spans.
        for match in Self.inlineCodeRegex.matches(in: line as String, range: fullRange(of: line)) {
            let range = match.range
            guard range.location >= start, !overlaps(range, occupied) else { continue }
            storage.addAttributes(codeAttributes(inline: true), range: shifted(base, range))
            occupied.append(range)
        }

        // Links and images: `[text](url)` and `![alt](url)`.
        for match in Self.linkRegex.matches(in: line as String, range: fullRange(of: line)) {
            let range = match.range
            guard range.location >= start, !overlaps(range, occupied) else { continue }
            let textRange = match.range(at: 1)
            if textRange.location != NSNotFound {
                storage.addAttributes(
                    [.foregroundColor: theme.nsLinkColor],
                    range: shifted(base, textRange)
                )
            }
            let urlRange = match.range(at: 2)
            if urlRange.location != NSNotFound && urlRange.length > 0 {
                storage.addAttributes(
                    [.foregroundColor: theme.nsCodeColor],
                    range: shifted(base, urlRange)
                )
            }
            occupied.append(range)
        }

        // Strong: `**bold**` or `__bold__`.
        for match in Self.strongRegex.matches(in: line as String, range: fullRange(of: line)) {
            let range = match.range
            guard range.location >= start, !overlaps(range, occupied) else { continue }
            let boldFont = Self.withTrait(.boldFontMask, on: font)
            storage.addAttributes(
                [.foregroundColor: theme.nsStrongColor, .font: boldFont],
                range: shifted(base, range)
            )
            occupied.append(range)
        }

        // Emphasis: `*italic*` or `_italic_`.
        for match in Self.emphasisRegex.matches(in: line as String, range: fullRange(of: line)) {
            let range = match.range
            guard range.location >= start, !overlaps(range, occupied) else { continue }
            let italicFont = Self.withTrait(.italicFontMask, on: font)
            storage.addAttributes(
                [.foregroundColor: theme.nsEmphasisColor, .font: italicFont],
                range: shifted(base, range)
            )
            occupied.append(range)
        }

        // Strikethrough: `~~gone~~`.
        for match in Self.strikethroughRegex.matches(in: line as String, range: fullRange(of: line)) {
            let range = match.range
            guard range.location >= start, !overlaps(range, occupied) else { continue }
            storage.addAttributes(
                [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: theme.nsQuoteColor,
                ],
                range: shifted(base, range)
            )
            occupied.append(range)
        }
    }

    // MARK: - Helpers

    private func fullRange(of ns: NSString) -> NSRange {
        NSRange(location: 0, length: ns.length)
    }

    private func shifted(_ base: Int, _ range: NSRange) -> NSRange {
        NSRange(location: base + range.location, length: range.length)
    }

    private func overlaps(_ range: NSRange, _ occupied: [NSRange]) -> Bool {
        occupied.contains { $0.intersection(range)?.length ?? 0 > 0 }
    }

    private static func withTrait(_ trait: NSFontTraitMask, on font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: trait)
    }

    private static func headingAttributes(theme: EditorTheme, font: NSFont) -> [NSAttributedString.Key: Any] {
        [
            .foregroundColor: theme.nsHeadingColor,
            .font: withTrait(.boldFontMask, on: font),
        ]
    }

    // MARK: - Line / block enumeration (internal for tests)

    /// Index of the newline before `location`, or `-1` when none exists.
    static func locationOfFirstNewlineBefore(_ location: Int, in content: NSString) -> Int {
        var i = min(location, content.length) - 1
        while i >= 0 {
            if content.character(at: i) == 10 { return i }
            i -= 1
        }
        return -1
    }

    static func lineRanges(in ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        let length = ns.length
        var lineStart = 0
        var index = 0
        while index < length {
            if ns.character(at: index) == 10 {
                ranges.append(NSRange(location: lineStart, length: index - lineStart))
                lineStart = index + 1
            }
            index += 1
        }
        if lineStart < length {
            ranges.append(NSRange(location: lineStart, length: length - lineStart))
        }
        return ranges
    }

    /// Index into `lines` of the line containing `location` (the last line
    /// whose start is at or before `location`).
    static func lineIndex(containing location: Int, lines: [NSRange]) -> Int {
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].location <= location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, low - 1)
    }

    /// A fenced-code delimiter token at the start of a line.
    private struct FenceToken {
        var character: unichar
        var count: Int
        var restStart: Int
    }

    private static func fenceToken(in lineRange: NSRange, content: NSString) -> FenceToken? {
        let end = NSMaxRange(lineRange)
        var index = lineRange.location
        var spaces = 0
        while index < end, spaces < 4, content.character(at: index) == 0x20 {
            index += 1
            spaces += 1
        }
        guard spaces <= 3, index < end else { return nil }
        let character = content.character(at: index)
        guard character == 0x60 || character == 0x7E else { return nil }
        let markerStart = index
        while index < end, content.character(at: index) == character {
            index += 1
        }
        let count = index - markerStart
        guard count >= 3 else { return nil }
        return FenceToken(character: character, count: count, restStart: index)
    }

    private static func isClosingFence(
        _ token: FenceToken,
        in lineRange: NSRange,
        content: NSString,
        openToken: FenceToken
    ) -> Bool {
        guard token.character == openToken.character, token.count >= openToken.count else { return false }
        let restLength = NSMaxRange(lineRange) - token.restStart
        guard restLength > 0 else { return true }
        let rest = content.substring(with: NSRange(location: token.restStart, length: restLength))
        return rest.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Scans fenced code blocks and their delimiter-line ranges in one pass.
    static func scanFences(
        in lines: [NSRange],
        content: NSString
    ) -> (blocks: [NSRange], markers: [NSRange]) {
        var blocks: [NSRange] = []
        var markers: [NSRange] = []
        var openIndex: Int?
        var openToken: FenceToken?

        for (index, lineRange) in lines.enumerated() {
            guard let token = fenceToken(in: lineRange, content: content) else { continue }
            if let oi = openIndex, let ot = openToken {
                if isClosingFence(token, in: lineRange, content: content, openToken: ot) {
                    blocks.append(NSRange(
                        location: lines[oi].location,
                        length: NSMaxRange(lineRange) - lines[oi].location
                    ))
                    markers.append(lineRange)
                    openIndex = nil
                    openToken = nil
                }
            } else {
                openIndex = index
                openToken = token
                markers.append(lineRange)
            }
        }
        if let openIndex {
            let start = lines[openIndex].location
            blocks.append(NSRange(location: start, length: content.length - start))
        }
        return (blocks, markers)
    }

    /// Ranges of fenced code blocks (``` or ~~~), including their fences.
    static func fencedCodeBlockRanges(in ns: NSString) -> [NSRange] {
        let lines = lineRanges(in: ns)
        return scanFences(in: lines, content: ns).blocks
    }

    /// Ranges of indented code-block lines (leading tab, or 4+ spaces).
    static func indentedCodeLineRanges(in ns: NSString) -> [NSRange] {
        lineRanges(in: ns).filter { lineRange in
            let line = ns.substring(with: lineRange)
            return indentedLineRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: (line as NSString).length)
            ) != nil
        }
    }

    // MARK: - Regular expressions

    private static let fenceRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}(`{3,}|~{3,})"#
    )

    private static let headingRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}(#{1,6})(?:[ \t]+.*|[ \t]*)$"#
    )

    private static let setextUnderlineRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}(=+)[ \t]*$"#
    )

    private static let blockquoteRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}((?:>[ \t]?)+)"#
    )

    private static let unorderedListRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}((?:[-*+])(?:[ \t]+|$))"#
    )

    private static let orderedListRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}((?:\d{1,9})(?:[.)])(?:[ \t]+|$))"#
    )

    private static let indentedLineRegex = try! NSRegularExpression(
        pattern: #"^(?: {4}|\t)"#
    )

    private static let inlineCodeRegex = try! NSRegularExpression(
        pattern: #"`+[^`\n]+`+"#
    )

    private static let linkRegex = try! NSRegularExpression(
        pattern: #"\!?\[([^\]\n]*)\]\(([^)\n]*)\)"#
    )

    private static let strongRegex = try! NSRegularExpression(
        pattern: #"(?:\*\*(.+?)\*\*|__(.+?)__)"#
    )

    private static let emphasisRegex = try! NSRegularExpression(
        pattern: #"(?<!\w)(\*|_)([^*_\n]+?)\1(?!\w)"#
    )

    private static let strikethroughRegex = try! NSRegularExpression(
        pattern: #"~~(.+?)~~"#
    )
}