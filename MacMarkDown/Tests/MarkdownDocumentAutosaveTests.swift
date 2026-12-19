import XCTest

@testable import MacMarkDownKit

/// Autosave is opt-in: `Preferences.editorAutosaveEnabled` defaults to `false`
/// and gates both the debounced writes and the quit/close flush.
@MainActor
final class MarkdownDocumentAutosaveTests: XCTestCase {

    private func makePreferences() -> Preferences {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.autosave.\(UUID().uuidString)")
        return Preferences(defaults: suite ?? .standard)
    }

    private func makeTempFile(contents: String = "original") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("autosave-\(UUID().uuidString).md")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func contents(of url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    func testAutosaveIsDisabledByDefault() {
        XCTAssertFalse(makePreferences().editorAutosaveEnabled)
    }

    func testUpdateTextDoesNotWriteWhenDisabled() throws {
        let url = try makeTempFile()
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("changed")
        document.autosaveNow()

        XCTAssertEqual(try contents(of: url), "original")
        XCTAssertTrue(document.isEdited)
    }

    func testAutosaveNowWritesWhenEnabled() throws {
        let url = try makeTempFile()
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        preferences.editorAutosaveEnabled = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("changed")
        document.autosaveNow()

        XCTAssertEqual(try contents(of: url), "changed")
        XCTAssertFalse(document.isEdited)
    }

    func testManualSaveIsUnaffectedByAutosavePreference() throws {
        let url = try makeTempFile()
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("manually saved")
        try document.save(to: url, checkConflict: false)

        XCTAssertEqual(try contents(of: url), "manually saved")
        XCTAssertFalse(document.isEdited)
    }

    // MARK: - Edited flag tracks the saved content (undo clears it)

    func testUndoBackToSavedContentClearsEditedFlag() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        XCTAssertFalse(document.isEdited)
        document.updateText("changed")
        XCTAssertTrue(document.isEdited)

        // ⌘Z brings the buffer back to the saved content.
        document.updateText("original")
        XCTAssertFalse(document.isEdited)
    }

    func testPartialUndoKeepsEditedFlag() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("changed")
        document.updateText("changed again")
        // Still ahead of the saved content after a partial undo.
        document.updateText("changed")
        XCTAssertTrue(document.isEdited)
    }

    func testLoadedFileWithoutTrailingNewlineIsCleanWhenSettingOn() throws {
        let url = try makeTempFile(contents: "line1")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        XCTAssertFalse(document.isEdited)
    }

    func testTrailingNewlineIsNotAnEditWhenSettingOn() throws {
        let url = try makeTempFile(contents: "line1")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        // Typing Return at the end produces "line1\n" — the same normalized
        // form the file will be saved in, so it is not an edit.
        document.updateText("line1\n")
        XCTAssertFalse(document.isEdited)

        document.updateText("line1\nchanged")
        XCTAssertTrue(document.isEdited)
    }

    func testSaveClearsEditedFlagWhenSettingOn() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("changed")
        XCTAssertTrue(document.isEdited)
        try document.save(to: url, checkConflict: false)
        XCTAssertFalse(document.isEdited)
        XCTAssertEqual(try contents(of: url), "changed\n")
    }
    // MARK: - Save conflict detection

    func testSaveDetectsExternalChangeWhenLocalBufferIsUnedited() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        try "changed on disk".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try document.save(to: url)) { error in
            XCTAssertEqual(error as? MarkdownDocument.SaveError, .fileChangedExternally(url))
        }
        XCTAssertEqual(try contents(of: url), "changed on disk")
    }

    func testSaveAllowsWhenLocalBufferMatchesExternalChange() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("changed on disk")
        try "changed on disk".write(to: url, atomically: true, encoding: .utf8)
        try document.save(to: url)
        XCTAssertFalse(document.isEdited)
    }

    func testSaveDoesNotReportConflictAfterEarlierSaveWithEOFNewline() throws {
        let url = try makeTempFile(contents: "original")
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        document.updateText("first")
        try document.save(to: url)
        document.updateText("second")
        try document.save(to: url)
        XCTAssertEqual(try contents(of: url), "second\n")
    }

    // MARK: - Empty document EOF normalization

    func testEmptyDocumentStaysEmptyAndCleanWhenEOFNewlineEnabled() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString).md")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        try document.save(to: url)
        XCTAssertFalse(document.isEdited)
        XCTAssertEqual(try contents(of: url), "")
    }

    func testEnsureNewlineAtEOFLeavesEmptyTextAlone() {
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences)
        document.ensureNewlineAtEOF()
        XCTAssertEqual(document.text, "")
    }

    // MARK: - Encoding, BOM and line endings

    func testLoadStripsUTF8BOMAndNormalizesCRLF() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crlf-\(UUID().uuidString).md")
        let raw = "\u{FEFF}# Title\r\n\r\nBody\r\n"
        try raw.write(to: url, atomically: true, encoding: .utf8)
        let preferences = makePreferences()
        preferences.editorEnsuresNewlineAtEndOfFile = true
        let document = MarkdownDocument(preferences: preferences, url: url)

        XCTAssertEqual(document.text, "# Title\n\nBody\n")
        XCTAssertEqual(document.fileURL, url)
        XCTAssertFalse(document.isEdited)
        XCTAssertNotNil(FrontMatter.extract(from: "\u{FEFF}---\r\ntitle: Hi\r\n---\r\nBody"))
    }

    func testLoadDecodesUTF16WithBOM() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utf16-\(UUID().uuidString).md")
        let text = "# 你好\n"
        let data = text.data(using: .utf16)!
        try data.write(to: url)
        let document = MarkdownDocument(preferences: makePreferences(), url: url)
        XCTAssertEqual(document.text, text)
        XCTAssertEqual(document.fileURL, url)
    }

    func testLoadDecodesGB18030() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("gb-\(UUID().uuidString).md")
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let original = "中文内容"
        let data = original.data(using: gbEncoding)!
        try data.write(to: url)
        let document = MarkdownDocument(preferences: makePreferences(), url: url)
        XCTAssertEqual(document.text, original)
        XCTAssertEqual(document.fileURL, url)
    }

    func testUnreadableFileInitLeavesDocumentUntitled() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("unreadable-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let document = MarkdownDocument(preferences: makePreferences(), url: directory)
        XCTAssertNil(document.fileURL)
        XCTAssertNotNil(document.loadError)
        XCTAssertTrue(document.text.isEmpty)
    }

    // MARK: - Display title

    func testDisplayTitleRemovesOnlyTrailingExtension() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("title-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("my.md.backup.md")
        try "x".write(to: url, atomically: true, encoding: .utf8)
        let document = MarkdownDocument(preferences: makePreferences(), url: url)
        XCTAssertEqual(document.displayTitle, "my.md.backup")

        let upper = directory.appendingPathComponent("UPPER.MD")
        try "x".write(to: upper, atomically: true, encoding: .utf8)
        let upperDocument = MarkdownDocument(preferences: makePreferences(), url: upper)
        XCTAssertEqual(upperDocument.displayTitle, "UPPER")
    }

}
// MARK: - Blank-buffer routing

@MainActor
final class MarkdownDocumentBlankStateTests: XCTestCase {

    func testFreshDocumentIsBlankAndUnedited() {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.blank.\(UUID().uuidString)")
        let document = MarkdownDocument(preferences: Preferences(defaults: suite ?? .standard))
        XCTAssertTrue(document.isBlankAndUnedited)
    }

    func testEditedDocumentIsNotBlank() {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.blank.\(UUID().uuidString)")
        let document = MarkdownDocument(preferences: Preferences(defaults: suite ?? .standard))
        document.updateText("x")
        XCTAssertFalse(document.isBlankAndUnedited)
    }

    func testFileBoundDocumentIsNotBlank() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("blank-\(UUID().uuidString).md")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let suite = UserDefaults(suiteName: "MacMarkDownTests.blank.\(UUID().uuidString)")
        let document = MarkdownDocument(preferences: Preferences(defaults: suite ?? .standard), url: url)
        XCTAssertFalse(document.isBlankAndUnedited)
    }

}
