import XCTest

@testable import MacMarkDownKit

/// Source-level accessibility and localization audit.
///
/// Runtime VoiceOver trees require a live window server, so this suite guards
/// the parts that can be verified deterministically in CI: every key control
/// keeps explicit accessibility annotations, and every string catalog entry
/// carries both Simplified and Traditional Chinese translations.
@MainActor
final class AccessibilityAuditTests: XCTestCase {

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

    func testKeyInterfaceFilesKeepAccessibilityAnnotations() throws {
        let required: [String: [String]] = [
            "MacMarkDown/UI/Shared/Document/ToolbarView.swift": [
                ".accessibilityLabel(Text(\"Toggle Outline\"))",
                ".accessibilityLabel(Text(\"Toggle Editor Pane\"))",
                ".accessibilityLabel(Text(\"Toggle Preview Pane\"))",
                ".accessibilityLabel(Text(\"Export HTML\"))",
                ".accessibilityLabel(Text(\"Render Preview\"))"
            ],
            "MacMarkDown/UI/Shared/Document/OutlineSidebar.swift": [
                ".accessibilityAddTraits(.isHeader)",
                ".accessibilityLabel(Text(",
                ".accessibilityValue(Text(",
                ".accessibilityHint(Text(\"Jump to Heading\"))"
            ],
            "MacMarkDown/UI/Shared/Document/FindBar.swift": [
                ".accessibilityLabel(Text(\"Find\"))",
                ".accessibilityLabel(Text(\"Find Previous\"))",
                ".accessibilityLabel(Text(\"Find Next\"))",
                ".accessibilityLabel(Text(\"Replace\"))",
                ".accessibilityLabel(Text(\"Close Find Bar\"))"
            ],
            "MacMarkDown/UI/Shared/Document/DocumentView.swift": [
                ".accessibilityElement(children: .combine)",
                ".accessibilityLabel(Text(\"Document Statistics\"))",
                ".accessibilityValue(Text(text))"
            ],
            "MacMarkDown/UI/Shared/Settings/SettingsView.swift": [
                ".accessibilityLabel(Text(\"PDF Header\"))",
                ".accessibilityLabel(Text(\"PDF Footer\"))",
                ".accessibilityHint(Text(\"Use {title}, {page}, {pages} and {date} in header and footer templates. Leave a field empty to hide it.\"))",
                ".accessibilityLabel(Text(\n                                    String(\n                                        format: String(localized: \"Settings for %@\"),"
            ]
        ]

        for (path, needles) in required {
            let contents = try source(path)
            for needle in needles {
                XCTAssertTrue(
                    contents.contains(needle),
                    "\(path) should contain accessibility annotation \(needle)"
                )
            }
        }
    }

    func testEveryLocalizedStringHasBothChineseTranslations() throws {
        let url = projectRoot.appendingPathComponent("Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 200)

        for (key, rawEntry) in strings {
            let entry = try XCTUnwrap(rawEntry as? [String: Any], "Invalid entry for \(key)")
            let localizations = try XCTUnwrap(
                entry["localizations"] as? [String: Any],
                "Missing localizations for \(key)"
            )
            for language in ["zh-Hans", "zh-Hant"] {
                let localization = try XCTUnwrap(
                    localizations[language] as? [String: Any],
                    "Missing \(language) for \(key)"
                )
                let unit = try XCTUnwrap(
                    localization["stringUnit"] as? [String: Any],
                    "Missing stringUnit for \(key) (\(language))"
                )
                let value = try XCTUnwrap(
                    unit["value"] as? String,
                    "Missing value for \(key) (\(language))"
                )
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty \(language) translation for \(key)"
                )
            }
        }

        let accessibilityKeys = [
            "Toggle Outline",
            "Toggle Editor Pane",
            "Toggle Preview Pane",
            "Export HTML",
            "Render Preview",
            "Heading Level %lld",
            "Jump to Heading",
            "Document Statistics",
            "Find Previous",
            "Find Next",
            "Replace",
            "Close Find Bar",
            "PDF Header",
            "PDF Footer",
            "Settings for %@"
        ]
        for key in accessibilityKeys {
            XCTAssertNotNil(strings[key], "Missing accessibility string key \(key)")
        }
    }
}
