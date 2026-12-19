import Foundation

/// Find/replace state and matching logic for the editor. Pure value logic so
/// it can be unit-tested; the SwiftUI find bar only renders it.
@MainActor
@Observable
public final class FindController {

    public var query: String = "" {
        didSet { if query != oldValue { recomputeMatches() } }
    }
    public var replacement: String = ""
    public var caseSensitive = false {
        didSet { if caseSensitive != oldValue { recomputeMatches() } }
    }
    public var showsReplace = false

    /// All matches in the current document, in document order.
    public private(set) var matches: [NSRange] = []
    /// Index into `matches` of the currently selected match, if any.
    public private(set) var currentIndex: Int?

    private var text = ""
    /// True when the document text changed while the find bar was closed; the
    /// scan is deferred until the next query change or navigation action.
    private var matchesAreStale = false
    /// Number of full document scans performed. Internal so tests can verify
    /// that an inactive find bar does not rescan on every keystroke.
    private(set) var recomputeCount = 0

    public init() {}

    // MARK: - Document

    /// Updates the document text and recomputes matches (keeping the current
    /// match selected when possible).
    public func updateText(_ newText: String) {
        let changed = newText != text
        if changed {
            text = newText
            matchesAreStale = true
        }
        guard changed || matchesAreStale else { return }
        recomputeMatches()
    }

    /// Records a document edit without scanning for matches. Used while the
    /// find bar is closed: the next `updateText`, query/case change or
    /// navigation action recomputes once against the latest text.
    public func noteTextChanged(_ newText: String) {
        guard newText != text else { return }
        text = newText
        matchesAreStale = true
    }

    // MARK: - Matching

    private func ensureMatchesCurrent() {
        guard matchesAreStale else { return }
        recomputeMatches()
    }

    private func recomputeMatches() {
        matchesAreStale = false
        recomputeCount += 1
        guard !query.isEmpty else {
            matches = []
            currentIndex = nil
            return
        }
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let ns = text as NSString
        var result: [NSRange] = []
        var searchStart = 0
        while searchStart <= ns.length {
            let range = ns.range(
                of: query,
                options: options,
                range: NSRange(location: searchStart, length: ns.length - searchStart)
            )
            guard range.location != NSNotFound else { break }
            result.append(range)
            searchStart = range.location + max(1, range.length)
        }
        matches = result
        if let currentIndex, currentIndex >= result.count {
            self.currentIndex = result.isEmpty ? nil : result.count - 1
        }
        // A fresh query has no presented match yet; the first `nextMatch()`
        // selects the first one.
    }

    // MARK: - Navigation

    /// The match selected next, if any. `from` is the editor caret; searching
    /// forward starts after it, backward before it.
    public func nextMatch(after location: Int? = nil) -> NSRange? {
        ensureMatchesCurrent()
        guard !matches.isEmpty else { return nil }
        guard let location else {
            currentIndex = ((currentIndex ?? -1) + 1) % matches.count
            return matches[currentIndex!]
        }
        if let index = firstMatchStartingAfter(location) {
            currentIndex = index
        } else {
            currentIndex = 0
        }
        return matches[currentIndex!]
    }

    public func previousMatch(before location: Int? = nil) -> NSRange? {
        ensureMatchesCurrent()
        guard !matches.isEmpty else { return nil }
        guard let location else {
            currentIndex = ((currentIndex ?? matches.count) - 1 + matches.count) % matches.count
            return matches[currentIndex!]
        }
        if let index = lastMatchEndingBefore(location) {
            currentIndex = index
        } else {
            currentIndex = matches.count - 1
        }
        return matches[currentIndex!]
    }

    /// The match under/at the caret, if any. The caret at the exact end of a
    /// match is outside it (`match(at:)` uses a half-open range).
    public func match(at location: Int) -> NSRange? {
        ensureMatchesCurrent()
        var low = 0
        var high = matches.count - 1
        var candidate: Int?
        while low <= high {
            let mid = (low + high) / 2
            if matches[mid].location <= location {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard let candidate else { return nil }
        let match = matches[candidate]
        return location < NSMaxRange(match) ? match : nil
    }

    // MARK: - Replace

    /// Replaces the current match. Returns the new text and the selection to
    /// restore (a caret immediately after the replacement), or `nil` when
    /// nothing matched.
    public func replaceCurrent(in text: String) -> (text: String, selection: NSRange)? {
        ensureMatchesCurrent()
        guard let currentIndex, matches.indices.contains(currentIndex) else { return nil }
        let range = matches[currentIndex]
        let newText = (text as NSString).replacingCharacters(in: range, with: replacement)
        let selection = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        return (newText, selection)
    }

    /// Index of the first match whose start is strictly after `location`.
    private func firstMatchStartingAfter(_ location: Int) -> Int? {
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location <= location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < matches.count ? low : nil
    }

    /// Index of the last match whose end is strictly before `location`.
    private func lastMatchEndingBefore(_ location: Int) -> Int? {
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(matches[mid]) < location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let index = low - 1
        return index >= 0 ? index : nil
    }

    /// Replaces every match. Returns the new text and the number of
    /// replacements, or `nil` when there was nothing to do.
    public func replaceAll(in text: String) -> (text: String, count: Int)? {
        ensureMatchesCurrent()
        guard !matches.isEmpty else { return nil }
        let result = NSMutableString(string: text)
        var applied = 0
        // Back to front so earlier ranges stay valid.
        for range in matches.reversed() {
            result.replaceCharacters(in: range, with: replacement)
            applied += 1
        }
        return (result as String, applied)
    }
}