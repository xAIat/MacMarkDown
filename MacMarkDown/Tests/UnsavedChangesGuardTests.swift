import XCTest

@testable import MacMarkDownKit

/// The guard's decision logic is separated from the modal alert so it can be
/// exercised headlessly.
@MainActor
final class UnsavedChangesGuardTests: XCTestCase {

    private func makeDocument(edited: Bool, url: URL? = nil) -> MarkdownDocument {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.guard.\(UUID().uuidString)")
        let preferences = Preferences(defaults: suite ?? .standard)
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences, url: url)
        if edited {
            document.updateText("dirty")
        }
        return document
    }

    func testCleanDocumentClosesWithoutPrompt() {
        let guardObject = UnsavedChangesGuard()
        let document = makeDocument(edited: false)
        guardObject.document = document
        var prompted = false
        guardObject.promptOverride = { _ in
            prompted = true
            return .cancel
        }
        XCTAssertTrue(guardObject.confirmClose())
        XCTAssertFalse(prompted)
    }

    func testDiscardClosesWithoutSaving() {
        let guardObject = UnsavedChangesGuard()
        let document = makeDocument(edited: true)
        guardObject.document = document
        var saved = false
        guardObject.promptOverride = { _ in .discard }
        guardObject.saveOverride = { _ in
            saved = true
            return true
        }
        XCTAssertTrue(guardObject.confirmClose())
        XCTAssertFalse(saved)
    }

    func testCancelVetoesClose() {
        let guardObject = UnsavedChangesGuard()
        let document = makeDocument(edited: true)
        guardObject.document = document
        guardObject.promptOverride = { _ in .cancel }
        XCTAssertFalse(guardObject.confirmClose())
    }

    func testSaveClosesWhenSaveSucceeds() {
        let guardObject = UnsavedChangesGuard()
        let document = makeDocument(edited: true)
        guardObject.document = document
        guardObject.promptOverride = { _ in .save }
        guardObject.saveOverride = { _ in true }
        XCTAssertTrue(guardObject.confirmClose())
    }

    func testSaveFailureVetoesClose() {
        let guardObject = UnsavedChangesGuard()
        let document = makeDocument(edited: true)
        guardObject.document = document
        guardObject.promptOverride = { _ in .save }
        guardObject.saveOverride = { _ in false }
        XCTAssertFalse(guardObject.confirmClose())
    }

    func testSaveWritesDocumentToDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("guard-\(UUID().uuidString).md")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let document = makeDocument(edited: true, url: url)

        let guardObject = UnsavedChangesGuard()
        guardObject.document = document
        guardObject.promptOverride = { _ in .save }

        XCTAssertTrue(guardObject.confirmClose())
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "dirty")
        XCTAssertFalse(document.isEdited)
    }
}
@MainActor
final class UnsavedChangesGuardMultiDocumentTests: XCTestCase {

    private func makeDocument(edited: Bool, title: String) -> MarkdownDocument {
        let suite = UserDefaults(suiteName: "MacMarkDownTests.multiguard.\(UUID().uuidString)")
        let preferences = Preferences(defaults: suite ?? .standard)
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let document = MarkdownDocument(preferences: preferences)
        document.updateText(edited ? title : "")
        return document
    }

    func testConfirmCloseAllPromptsEveryDirtyDocument() {
        let guardObject = UnsavedChangesGuard()
        let first = makeDocument(edited: true, title: "first")
        let second = makeDocument(edited: true, title: "second")
        let clean = makeDocument(edited: false, title: "clean")
        var promptedTitles: [String] = []
        guardObject.promptOverride = { document in
            promptedTitles.append(document.displayTitle)
            return .discard
        }

        XCTAssertTrue(guardObject.confirmCloseAll([first, second, clean]))
        XCTAssertEqual(promptedTitles.count, 2)
    }

    func testConfirmCloseAllCancelsWhenAnyDocumentCancels() {
        let guardObject = UnsavedChangesGuard()
        let first = makeDocument(edited: true, title: "first")
        let second = makeDocument(edited: true, title: "second")
        let third = makeDocument(edited: true, title: "third")
        var promptCount = 0
        guardObject.promptOverride = { _ in
            promptCount += 1
            return promptCount == 2 ? .cancel : .discard
        }

        XCTAssertFalse(guardObject.confirmCloseAll([first, second, third]))
        XCTAssertEqual(promptCount, 2)
    }

    func testConfirmCloseAllSavesEveryDocument() throws {
        let directory = FileManager.default.temporaryDirectory
        let firstURL = directory.appendingPathComponent("multi-first-\(UUID().uuidString).md")
        let secondURL = directory.appendingPathComponent("multi-second-\(UUID().uuidString).md")
        try "a".write(to: firstURL, atomically: true, encoding: .utf8)
        try "b".write(to: secondURL, atomically: true, encoding: .utf8)
        let suite = UserDefaults(suiteName: "MacMarkDownTests.multiguard.save.\(UUID().uuidString)")
        let preferences = Preferences(defaults: suite ?? .standard)
        preferences.editorEnsuresNewlineAtEndOfFile = false
        let first = MarkdownDocument(preferences: preferences, url: firstURL)
        let second = MarkdownDocument(preferences: preferences, url: secondURL)
        first.updateText("first-edited")
        second.updateText("second-edited")

        let guardObject = UnsavedChangesGuard()
        guardObject.promptOverride = { _ in .save }

        XCTAssertTrue(guardObject.confirmCloseAll([first, second]))
        XCTAssertEqual(try String(contentsOf: firstURL, encoding: .utf8), "first-edited")
        XCTAssertEqual(try String(contentsOf: secondURL, encoding: .utf8), "second-edited")
    }
}
