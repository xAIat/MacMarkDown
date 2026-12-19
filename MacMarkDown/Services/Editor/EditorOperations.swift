import Foundation

/// Text-transformation helpers used by `ToolbarView` and key handlers.
/// These operate on plain strings, making them testable without a text view.
public enum EditorOperations {

    // MARK: - Markdown wrapping

    /// Toggles a Markdown prefix/suffix pair around the selected text.
    /// If the text is already wrapped, it removes the wrapper.
    /// If `text` is empty, inserts the wrapper with a placeholder.
    /// Returns `(result, selectedRangeAdjustment)`.
    public static func toggleMarkup(
        in text: String,
        selectedRange range: Range<String.Index>,
        prefix: String,
        suffix: String,
        placeholder: String = ""
    ) -> (text: String, newRange: Range<String.Index>) {
        let selection = String(text[range])

        // Selection is already marked up: remove the markup and keep the selection.
        if isSurrounded(byPrefix: prefix, suffix: suffix, at: range, in: text) {
            var result = text
            let contentStart = text.index(range.lowerBound, offsetBy: -prefix.count)
            let contentEnd = text.index(range.upperBound, offsetBy: suffix.count)
            result.replaceSubrange(contentStart..<contentEnd, with: selection)
            let newLower = result.index(result.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.lowerBound) - prefix.count)
            let newRange = newLower..<result.index(newLower, offsetBy: selection.count)
            return (result, newRange)
        }

        // Selection is empty: use the placeholder text (if any) so the user can
        // type over it; otherwise just insert prefix+suffix with the caret inside.
        let content = selection.isEmpty ? placeholder : selection
        var result = text
        result.replaceSubrange(range, with: prefix + content + suffix)
        let contentStart = text.distance(from: text.startIndex, to: range.lowerBound) + prefix.count
        let newLower = result.index(result.startIndex, offsetBy: contentStart)
        let newRange = newLower..<result.index(newLower, offsetBy: content.count)
        return (result, newRange)
    }

    // MARK: - Line block operations

    /// Toggles a block-level prefix (list, blockquote) at the start of the
    /// line containing `range`. If the line matches `pattern`, the matched
    /// prefix (capture group 1 when present, otherwise `prefix`) is removed;
    /// otherwise `prefix` is inserted.
    public static func toggleBlock(
        in text: String,
        selectedRange range: Range<String.Index>,
        pattern: String,
        prefix: String
    ) -> (text: String, newRange: Range<String.Index>) {
        let ns = text as NSString
        let fullLength = ns.length
        let lower = range.lowerBound.utf16Offset(in: text)
        let upper = range.upperBound.utf16Offset(in: text)
        let lineStart = lineStartOffset(before: lower, in: ns)
        // Include the rest of the line containing the selection end, matching
        // the previous multi-line selection behavior.
        let lastLineEnd = lineEndOffset(after: min(upper, fullLength), in: ns)
        let lineNSRange = NSRange(location: lineStart, length: max(0, lastLineEnd - lineStart))
        let line = ns.substring(with: lineNSRange)
        let lineNS = line as NSString

        let regex = try? NSRegularExpression(pattern: pattern)
        let match = regex?.firstMatch(
            in: line,
            range: NSRange(location: 0, length: lineNS.length)
        )
        if let match {
            var removal = prefix
            if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                let captured = lineNS.substring(with: match.range(at: 1))
                if !captured.isEmpty { removal = captured }
            }
            if line.hasPrefix(removal) {
                let removalLength = (removal as NSString).length
                var result = text
                let removeStart = result.index(result.startIndex, offsetBy: lineStart)
                let removeEnd = result.index(removeStart, offsetBy: removalLength)
                result.removeSubrange(removeStart..<removeEnd)
                func shifted(_ offset: Int) -> Int {
                    if offset >= lineStart + removalLength { return offset - removalLength }
                    if offset > lineStart { return lineStart }
                    return offset
                }
                let newLower = String.Index(utf16Offset: shifted(lower), in: result)
                let newUpper = String.Index(utf16Offset: shifted(upper), in: result)
                return (result, newLower..<newUpper)
            }
        }

        // Add the prefix at the start of the line.
        var result = text
        let insertAt = result.index(result.startIndex, offsetBy: lineStart)
        result.insert(contentsOf: prefix, at: insertAt)
        let prefixLength = (prefix as NSString).length
        let newLower = String.Index(utf16Offset: lower + prefixLength, in: result)
        let newUpper = String.Index(utf16Offset: upper + prefixLength, in: result)
        return (result, newLower..<newUpper)
    }

    /// Inserts a thematic break on its own line, padded with blank lines so it
    /// parses as a horizontal rule rather than a setext heading. Returns the
    /// caret position on the line after the rule.
    public static func insertHorizontalRule(
        in text: String,
        selectedRange range: Range<String.Index>
    ) -> (text: String, newRange: Range<String.Index>) {
        let ns = text as NSString
        let lower = range.lowerBound.utf16Offset(in: text)
        let upper = range.upperBound.utf16Offset(in: text)
        let before = ns.substring(to: lower)
        let after = ns.substring(from: upper)

        let prefix: String
        if before.isEmpty || before.hasSuffix("\n\n") {
            prefix = ""
        } else if before.hasSuffix("\n") {
            prefix = "\n"
        } else {
            prefix = "\n\n"
        }

        let suffix: String
        if after.isEmpty {
            suffix = "\n"
        } else if after.hasPrefix("\n\n") {
            suffix = ""
        } else if after.hasPrefix("\n") {
            suffix = "\n"
        } else {
            suffix = "\n\n"
        }

        let insertion = prefix + "---" + suffix
        var result = text
        result.replaceSubrange(range, with: insertion)
        let caret = min((result as NSString).length, lower + (insertion as NSString).length)
        let index = String.Index(utf16Offset: max(0, caret), in: result)
        return (result, index..<index)
    }

    // MARK: - Header level

    /// Makes the selected lines into headers at the specified level (0 = paragraph).
    /// A caret (empty selection) applies to the line it sits on, including an
    /// empty line and a caret at the end of a line.
    public static func setHeaderLevel(
        in text: String,
        selectedRange range: Range<String.Index>,
        level: Int
    ) -> (text: String, newRange: Range<String.Index>) {
        let ns = text as NSString
        let length = ns.length
        let lowerOffset = range.lowerBound.utf16Offset(in: text)
        let upperOffset = range.upperBound.utf16Offset(in: text)

        let (lineStarts, lineEnds, lines) = lineTable(for: ns)

        // Which lines does the selection touch?
        let touched: Set<Int>
        if lowerOffset == upperOffset {
            let clamped = min(max(lowerOffset, 0), length)
            touched = [lineIndex(containing: clamped, lineStarts: lineStarts)]
        } else {
            let startOffset = min(max(lowerOffset, 0), length)
            let endOffset = min(max(upperOffset, 0), length)
            if startOffset >= endOffset {
                touched = []
            } else {
                let first = lineIndex(containing: startOffset, lineStarts: lineStarts)
                let last = lineIndex(containing: endOffset - 1, lineStarts: lineStarts)
                touched = Set(first...last)
            }
        }

        var newLines: [String] = []
        newLines.reserveCapacity(lines.count)
        var deltas: [Int] = []
        for (index, line) in lines.enumerated() {
            guard touched.contains(index) else {
                newLines.append(line)
                deltas.append(0)
                continue
            }
            let stripped = line.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
            let newLine = level == 0
                ? stripped
                : String(repeating: "#", count: max(1, level)) + " " + stripped
            newLines.append(newLine)
            deltas.append((newLine as NSString).length - (line as NSString).length)
        }

        let newText = newLines.joined(separator: "\n")
        let newLength = (newText as NSString).length

        func shifted(_ offset: Int) -> Int {
            var shift = 0
            for (index, start) in lineStarts.enumerated() {
                if offset <= start { break }
                shift += deltas[index]
            }
            return min(newLength, max(0, offset + shift))
        }

        let newLower = String.Index(utf16Offset: shifted(lowerOffset), in: newText)
        let newUpper = String.Index(utf16Offset: shifted(upperOffset), in: newText)
        return (newText, newLower..<newUpper)
    }

    // MARK: - Indent / Unindent

    public static func indentLines(
        in text: String,
        selectedRange range: Range<String.Index>,
        padding: String = "    "
    ) -> (text: String, newRange: Range<String.Index>) {
        let ns = text as NSString
        let length = ns.length
        let lowerOffset = range.lowerBound.utf16Offset(in: text)
        let upperOffset = range.upperBound.utf16Offset(in: text)
        let (lineStarts, _, lines) = lineTable(for: ns)
        let touched = touchedLines(
            lowerOffset: lowerOffset,
            upperOffset: upperOffset,
            length: length,
            lineStarts: lineStarts
        )
        guard let touched else { return (text, range) }
        let firstTouched = touched.lowerBound
        let lastTouched = touched.upperBound

        let touchedSet = Set(firstTouched...lastTouched)
        var newLines = lines
        for index in touchedSet {
            newLines[index] = padding + lines[index]
        }
        let newText = newLines.joined(separator: "\n")
        let paddingLength = (padding as NSString).length

        // Lower maps after the indentation inserted on its own line; upper
        // shifts by every indentation inserted before it. Only lines actually
        // touched (not a following line merely starting at the selection end)
        // contribute.
        let newLowerOffset = min((newText as NSString).length, lowerOffset + paddingLength)
        let newUpperOffset = min(
            (newText as NSString).length,
            upperOffset + paddingLength * touchedSet.count
        )
        let newLower = String.Index(utf16Offset: max(0, newLowerOffset), in: newText)
        let newUpper = String.Index(utf16Offset: max(0, newUpperOffset), in: newText)
        return (newText, newLower..<newUpper)
    }

    public static func unindentLines(
        in text: String,
        selectedRange range: Range<String.Index>
    ) -> (text: String, newRange: Range<String.Index>) {
        let ns = text as NSString
        let length = ns.length
        let lowerOffset = range.lowerBound.utf16Offset(in: text)
        let upperOffset = range.upperBound.utf16Offset(in: text)
        let (lineStarts, _, lines) = lineTable(for: ns)
        let touched = touchedLines(
            lowerOffset: lowerOffset,
            upperOffset: upperOffset,
            length: length,
            lineStarts: lineStarts
        )
        guard let touched else { return (text, range) }
        let firstTouched = touched.lowerBound
        let lastTouched = touched.upperBound

        let touchedRange = firstTouched...lastTouched
        var removals: [Int] = Array(repeating: 0, count: lines.count)
        var newLines = lines
        for index in touchedRange {
            let line = lines[index]
            if line.hasPrefix("\t") {
                removals[index] = 1
                newLines[index] = String(line.dropFirst())
            } else if line.hasPrefix("    ") {
                removals[index] = 4
                newLines[index] = String(line.dropFirst(4))
            }
        }
        let newText = newLines.joined(separator: "\n")

        func shiftedOffset(_ offset: Int) -> Int {
            var shift = 0
            for index in touchedRange {
                let start = lineStarts[index]
                if offset <= start { break }
                shift += min(offset - start, removals[index])
            }
            return max(0, offset - shift)
        }

        let newLength = (newText as NSString).length
        let newLower = String.Index(utf16Offset: min(newLength, shiftedOffset(lowerOffset)), in: newText)
        let newUpper = String.Index(utf16Offset: min(newLength, shiftedOffset(upperOffset)), in: newText)
        return (newText, newLower..<newUpper)
    }

    // MARK: - Helpers

    private static func isSurrounded(
        byPrefix prefix: String,
        suffix: String,
        at range: Range<String.Index>,
        in text: String
    ) -> Bool {
        guard let contentStart = text.index(range.lowerBound, offsetBy: -prefix.count, limitedBy: text.startIndex),
              let contentEnd = text.index(range.upperBound, offsetBy: suffix.count, limitedBy: text.endIndex)
        else { return false }
        return String(text[contentStart..<range.lowerBound]) == prefix
            && String(text[range.upperBound..<contentEnd]) == suffix
    }

    /// Splits `ns` into lines by `\n`, returning UTF-16 line starts, ends
    /// (excluding the newline) and contents. A trailing newline yields a final
    /// empty line.
    private static func lineTable(for ns: NSString) -> (starts: [Int], ends: [Int], lines: [String]) {
        let length = ns.length
        var starts: [Int] = [0]
        var ends: [Int] = []
        var lines: [String] = []
        var cursor = 0
        var index = 0
        while index < length {
            if ns.character(at: index) == 10 {
                starts.append(index + 1)
                ends.append(index)
                lines.append(ns.substring(with: NSRange(location: cursor, length: index - cursor)))
                cursor = index + 1
            }
            index += 1
        }
        ends.append(length)
        lines.append(ns.substring(with: NSRange(location: cursor, length: length - cursor)))
        return (starts, ends, lines)
    }

    /// The index of the line containing `offset`. Offsets at a line's end
    /// (before the newline) belong to that line; offsets at a line start belong
    /// to the new line.
    private static func lineIndex(containing offset: Int, lineStarts: [Int]) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    /// The inclusive range of line indices touched by a selection.
    private static func touchedLines(
        lowerOffset: Int,
        upperOffset: Int,
        length: Int,
        lineStarts: [Int]
    ) -> ClosedRange<Int>? {
        let lower = min(max(lowerOffset, 0), length)
        let upper = min(max(upperOffset, 0), length)
        if lower == upper {
            let index = lineIndex(containing: lower, lineStarts: lineStarts)
            return index...index
        }
        let startOffset = min(lower, upper)
        let endOffset = max(lower, upper)
        guard startOffset < endOffset else { return nil }
        let first = lineIndex(containing: startOffset, lineStarts: lineStarts)
        let last = lineIndex(containing: endOffset - 1, lineStarts: lineStarts)
        return first...last
    }

    private static func lineStartOffset(before offset: Int, in ns: NSString) -> Int {
        var index = min(max(offset, 0), ns.length) - 1
        while index >= 0 {
            if ns.character(at: index) == 10 { return index + 1 }
            index -= 1
        }
        return 0
    }

    /// The end of the line(s) covered from `offset` to the next newline
    /// (including that newline, mirroring the old selection expansion).
    private static func lineEndOffset(after offset: Int, in ns: NSString) -> Int {
        var index = min(max(offset, 0), ns.length)
        while index < ns.length {
            if ns.character(at: index) == 10 { return index + 1 }
            index += 1
        }
        return ns.length
    }
}