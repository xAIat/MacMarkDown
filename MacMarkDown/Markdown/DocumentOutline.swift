import Foundation

/// One heading entry in the document outline sidebar.
public struct DocumentOutlineItem: Sendable, Hashable, Identifiable {
    /// Stable within one parse: a Markdown heading starts on its own line.
    public var id: Int { line }
    public var level: Int
    public var title: String
    /// 1-based line in the original document text (respecting front matter and
    /// parser rewrites such as math spans).
    public var line: Int

    public init(level: Int, title: String, line: Int) {
        self.level = level
        self.title = title
        self.line = line
    }
}

/// Precomputed UTF-16 offsets for every line start in a document.
///
/// The outline sidebar maps heading line numbers to editor `NSRange`s. Without
/// an index every click rescans the whole document; `LineOffsetIndex` builds
/// the table once per text change and answers each jump with a single lookup.
public struct LineOffsetIndex: Sendable, Equatable {
    private let lineStarts: [Int]
    private let totalLength: Int

    public init(_ text: String) {
        let ns = text as NSString
        totalLength = ns.length
        var starts: [Int] = [0]
        var index = 0
        while index < ns.length {
            if ns.character(at: index) == 10 {
                starts.append(index + 1)
            }
            index += 1
        }
        lineStarts = starts
    }

    /// UTF-16 offset of the start of `line` (1-based). Out-of-range lines
    /// clamp to the end of the document.
    public func utf16Offset(forLine line: Int) -> Int {
        guard line > 1 else { return 0 }
        let index = line - 1
        guard index < lineStarts.count else { return totalLength }
        return lineStarts[index]
    }
}

/// Source-position helpers shared by the outline sidebar and its navigation.
public enum DocumentOutline {

    /// UTF-16 offset of the start of `line` (1-based) in `text`.
    ///
    /// The editor's selection ranges are UTF-16 `NSRange`s, while parser
    /// anchors use 1-based line numbers. Out-of-range lines clamp to the end of
    /// the document.
    public static func utf16Offset(forLine line: Int, in text: String) -> Int {
        LineOffsetIndex(text).utf16Offset(forLine: line)
    }
}
