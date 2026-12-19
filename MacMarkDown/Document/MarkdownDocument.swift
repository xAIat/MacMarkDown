import Foundation
import SwiftUI
import Observation

/// The document model for MacMarkDown. Each opened Markdown file is backed by
/// one instance of this class, which owns the text content and coordinates
/// parsing, rendering, and rendering services.
///
/// The app uses a single-window, single-document "session" architecture:
/// `DocumentView` owns one document and `DocumentSession` keeps a reference to
/// it so the app delegate can flush a pending autosave on quit. Saving is
/// driven by the File menu (Save / Save As) and — when the user opts in via
/// Settings ("Auto Save Changes", off by default) — by a debounced autosave
/// that writes back to disk a short while after editing stops.
@MainActor
@Observable
public final class MarkdownDocument: Identifiable {

    public enum SaveError: Error, Equatable {
        /// The file changed on disk since this document was last written;
        /// the caller should ask the user before overwriting.
        case fileChangedExternally(URL)
    }

    public let id = UUID()
    public var text: String = ""
    public var fileURL: URL?
    /// The last content written to (or read from) disk. Used to detect
    /// external modification for the save-conflict check.
    public private(set) var lastSavedText: String = ""
    /// Whether the buffer differs from what is on disk. Derived, so undo back
    /// to the saved content clears the "modified" dot and the close prompt the
    /// same way a saved `NSDocument` would.
    public var isEdited: Bool {
        canonical(text) != canonical(lastSavedText)
    }

    /// The canonical form used for change and save-conflict comparisons:
    /// line endings are normalized to LF, and (when enabled) an empty file is
    /// left untouched while a non-empty file gains a trailing newline.
    private func canonical(_ string: String) -> String {
        var result = Self.normalizedLineEndings(string)
        if preferences.editorEnsuresNewlineAtEndOfFile,
           !result.isEmpty,
           !result.hasSuffix("\n") {
            result += "\n"
        }
        return result
    }

    /// Error captured when the initializer could not read `url`. In that case
    /// the document is left untitled so saving can never overwrite the
    /// unreadable original file.
    public private(set) var loadError: Error?

    // Child services (observed by views)
    public let preferences: Preferences
    public let renderService: RenderService
    public let parser: MarkdownParser

    /// Heading locations cached for sync-scroll. Updated on text changes.
    public var editorHeaderLocations: [CGFloat] = []

    private var autosaveTask: Task<Void, Never>?

    /// Cached result of the AppleScript `html` getter. Invalidation is by
    /// value (text + theme + parse options + title), so changing any input
    /// re-renders on the next access. Marked observation-ignored because the
    /// cache is an implementation detail and must not trigger view updates.
    @ObservationIgnored private var scriptingHTMLCache: ScriptingHTMLCache?

    private struct ScriptingHTMLCache {
        let text: String
        let theme: Theme
        let options: MarkdownParseOptions
        let title: String
        let html: String
    }

    public init(preferences: Preferences = .shared, url: URL? = nil) {
        self.preferences = preferences
        self.parser = MarkdownParser()
        self.renderService = RenderService(parser: parser, preferences: preferences)
        if let url {
            do {
                let content = try Self.readText(from: url)
                self.text = content
                self.lastSavedText = content
                self.fileURL = url
            } catch {
                self.loadError = error
            }
        }
    }

    // MARK: - Text decoding

    /// Converts CRLF and lone CR line endings to LF.
    static func normalizedLineEndings(_ string: String) -> String {
        guard string.unicodeScalars.contains("\r") else { return string }
        return string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// Decodes UTF-8 (including BOM), UTF-16/UTF-32 (BOM-aware) and GB18030,
    /// strips a leading BOM, and normalizes line endings to LF.
    static func decodeText(_ data: Data) throws -> String {
        let nsData = data as NSData
        if nsData.length >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]
            if (b0 == 0xFF && b1 == 0xFE && b2 == 0 && b3 == 0)
                || (b0 == 0 && b1 == 0 && b2 == 0xFE && b3 == 0xFF),
               let text = String(data: data, encoding: .utf32) {
                return normalizedLineEndings(stripBOM(text))
            }
        }
        if nsData.length >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF),
               let text = String(data: data, encoding: .utf16) {
                return normalizedLineEndings(stripBOM(text))
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return normalizedLineEndings(stripBOM(text))
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        if let text = String(data: data, encoding: gb18030) {
            return normalizedLineEndings(stripBOM(text))
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    private static func stripBOM(_ string: String) -> String {
        guard string.unicodeScalars.first == "\u{FEFF}" else { return string }
        return String(string.unicodeScalars.dropFirst())
    }

    static func readText(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return try decodeText(data)
    }

    // MARK: - Text operations

    public func updateText(_ newText: String) {
        guard newText != text else { return }
        text = newText
        // `isEdited` is derived from `text != lastSavedText`, so undo back to
        // the saved content marks the document clean again automatically.
        // Manual render keeps the preview frozen until the user asks for it.
        if !preferences.markdownManualRender {
            renderService.scheduleRender(text: newText, options: preferences.parseOptions)
        }
        scheduleAutosave()
    }

    // MARK: - File I/O

    public func load(from url: URL) throws {
        let content = try Self.readText(from: url)
        autosaveTask?.cancel()
        loadError = nil
        self.text = content
        self.fileURL = url
        self.lastSavedText = content
        renderService.scheduleRender(text: content, options: preferences.parseOptions)
    }

    /// Resets the document to an empty, unsaved buffer.
    public func resetToUntitled() {
        autosaveTask?.cancel()
        text = ""
        fileURL = nil
        lastSavedText = ""
        renderService.parseNow(text: "", options: preferences.parseOptions)
    }

    /// Writes the buffer to `url`, optionally detecting external changes.
    ///
    /// - Parameters:
    ///   - url: The destination.
    ///   - checkConflict: When `true` (manual saves) and `url` matches the
    ///     document's current file, an on-disk change that did not come from
    ///     this document throws `SaveError.fileChangedExternally` instead of
    ///     blindly overwriting it. Autosaves pass `false`.
    public func save(to url: URL, checkConflict: Bool = true) throws {
        let content = canonical(text)
        if checkConflict, let currentURL = fileURL, currentURL.path == url.path,
           FileManager.default.fileExists(atPath: url.path) {
            let onDisk = try Self.readText(from: url)
            if canonical(onDisk) != canonical(lastSavedText),
               canonical(onDisk) != content {
                throw SaveError.fileChangedExternally(url)
            }
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
        self.fileURL = url
        self.lastSavedText = content
        loadError = nil
    }

    /// Persists the buffer to the document's current file, if it has one. Used
    /// by the app delegate and window teardown so pending edits are not lost —
    /// only when the user opted into autosave; otherwise edits stay unsaved.
    @discardableResult
    public func autosaveNow() -> Bool {
        autosaveTask?.cancel()
        guard preferences.editorAutosaveEnabled, isEdited, let url = fileURL else { return false }
        do {
            try save(to: url, checkConflict: false)
            return true
        } catch {
            loadError = error
            return false
        }
    }

    /// Schedules a debounced autosave for a file-bound document. No-op unless
    /// autosave is enabled in Settings.
    public func scheduleAutosave() {
        autosaveTask?.cancel()
        guard preferences.editorAutosaveEnabled, isEdited, fileURL != nil else { return }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(
                Constants.autosaveDebounceInterval * 1_000_000_000
            ))
            guard !Task.isCancelled else { return }
            self?.autosaveNow()
        }
    }

    public func ensureNewlineAtEOF() {
        if preferences.editorEnsuresNewlineAtEndOfFile,
           !text.isEmpty,
           !text.hasSuffix("\n") {
            text += "\n"
        }
    }

    /// Whether this document is an untouched blank buffer — the state in which
    /// a Finder-open can reuse its window instead of spawning a new one.
    public var isBlankAndUnedited: Bool {
        text.isEmpty && !isEdited && fileURL == nil
    }

    // MARK: - Formatted title

    public var displayTitle: String {
        if let fileURL {
            return fileURL.deletingPathExtension().lastPathComponent
        }
        if preferences.htmlDetectFrontMatter, let fm = FrontMatter.extract(from: text) {
            if let title = fm.title { return title }
        }
        return text.firstHeading ?? String(localized: "Untitled")
    }

    /// Renders the full HTML document for the AppleScript `html` property,
    /// reusing the previous result when none of its inputs changed.
    func scriptingHTML() -> String {
        let theme = preferences.previewTheme
        let options = preferences.parseOptions
        let title = displayTitle
        if let cache = scriptingHTMLCache,
           cache.text == text,
           cache.theme == theme,
           cache.options == options,
           cache.title == title {
            return cache.html
        }
        let html = Renderer(parser: parser, theme: theme, options: options)
            .renderToHTML(text, title: title)
        scriptingHTMLCache = ScriptingHTMLCache(
            text: text,
            theme: theme,
            options: options,
            title: title,
            html: html
        )
        return html
    }
}