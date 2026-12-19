import XCTest

@testable import MacMarkDownKit

/// Guards the app-level launch policy that cannot be exercised in a headless
/// unit-test process: SwiftUI must not restore prior window scenes (their
/// documents are not persisted), and the suppress-untitled preference must be
/// installed before the first document view appears.
@MainActor
final class LaunchBehaviorTests: XCTestCase {

    private var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: projectRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    func testWindowGroupDisablesSceneRestoration() throws {
        let source = try source("MacMarkDown/Application/MacMarkDownApp.swift")
        XCTAssertTrue(
            source.contains("WindowGroup(\"MacMarkDown\", id: Constants.mainWindowID)"),
            "The main scene should remain a WindowGroup keyed by mainWindowID"
        )
        XCTAssertTrue(
            source.contains(".restorationBehavior(.disabled)"),
            "The main scene must disable restoration so old windows do not reopen as blanks"
        )
    }

    func testSuppressUntitledPreferenceIsAppliedBeforeScenesAppear() throws {
        let source = try source("MacMarkDown/Application/AppDelegate.swift")
        let willFinish = try XCTUnwrap(source.range(of: "func applicationWillFinishLaunching"))
        let suppress = try XCTUnwrap(
            source.range(of: "DocumentSession.shared.suppressNextBlankWindow =")
        )
        let didFinish = try XCTUnwrap(source.range(of: "func applicationDidFinishLaunching"))
        XCTAssertLessThan(
            suppress.lowerBound,
            didFinish.lowerBound,
            "suppressNextBlankWindow must be set before didFinishLaunching"
        )
        XCTAssertTrue(
            source[willFinish.lowerBound..<didFinish.lowerBound].contains("suppressNextBlankWindow"),
            "applicationWillFinishLaunching must configure launch-window suppression"
        )
    }
}
