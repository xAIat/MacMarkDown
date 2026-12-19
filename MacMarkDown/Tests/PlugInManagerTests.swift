import AppKit
import SwiftUI
import XCTest

@testable import MacMarkDownKit

@MainActor
final class PlugInManagerTests: XCTestCase {

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacMarkDownTests.plugins.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeBundle(
        at url: URL,
        identifier: String,
        apiVersion: String? = nil,
        shortVersion: String? = nil,
        bundleName: String? = nil
    ) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var extra = ""
        if let apiVersion {
            extra += "<key>MacMarkDownPlugInAPIVersion</key><string>\(apiVersion)</string>"
        }
        if let shortVersion {
            extra += "<key>CFBundleShortVersionString</key><string>\(shortVersion)</string>"
        }
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>\(identifier)</string>
        <key>CFBundleName</key><string>\(bundleName ?? identifier)</string>
        <key>CFBundlePackageType</key><string>BNDL</string>
        <key>CFBundleVersion</key><string>1</string>
        <key>NSPrincipalClass</key><string>NSObject</string>
        \(extra)
        </dict></plist>
        """
        try plist.write(
            to: contents.appendingPathComponent("Info.plist"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func sign(_ bundle: URL) throws {
        let codesign = "/usr/bin/codesign"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: codesign))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codesign)
        process.arguments = ["--force", "--sign", "-", bundle.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        try XCTSkipUnless(process.terminationStatus == 0, "codesign unavailable: \(output)")
    }

    func testUnsignedBundleIsRejected() throws {
        let directory = try makeTemporaryDirectory()
        let bundle = directory.appendingPathComponent("Unsigned.macmarkdown-plugin", isDirectory: true)
        try writeBundle(at: bundle, identifier: "test.unsigned")
        XCTAssertFalse(PlugInManager.isSignatureValid(at: bundle))

        let manager = PlugInManager(directory: directory)
        manager.reload()
        XCTAssertTrue(manager.plugIns.isEmpty)
        XCTAssertEqual(manager.rejectedPlugInNames, ["Unsigned.macmarkdown-plugin"])
    }

    func testReloadSkipsInvalidBundlesAndIgnoresOtherFiles() throws {
        let directory = try makeTemporaryDirectory()
        try writeBundle(
            at: directory.appendingPathComponent("Zeta.macmarkdown-plugin", isDirectory: true),
            identifier: "test.zeta"
        )
        try writeBundle(
            at: directory.appendingPathComponent("Alpha.macmarkdown-plugin", isDirectory: true),
            identifier: "test.alpha"
        )
        try "not a plugin".write(
            to: directory.appendingPathComponent("notes.txt"),
            atomically: true,
            encoding: .utf8
        )

        let manager = PlugInManager(directory: directory)
        manager.reload()
        XCTAssertTrue(manager.plugIns.isEmpty)
        XCTAssertEqual(
            manager.rejectedPlugInNames,
            ["Alpha.macmarkdown-plugin", "Zeta.macmarkdown-plugin"]
        )
    }

    func testSignatureValidatorAcceptsAdHocSignedBundle() throws {
        let codesign = "/usr/bin/codesign"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: codesign))
        let directory = try makeTemporaryDirectory()
        let bundle = directory.appendingPathComponent("Signed.macmarkdown-plugin", isDirectory: true)
        try writeBundle(at: bundle, identifier: "test.signed")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: codesign)
        process.arguments = ["--force", "--sign", "-", bundle.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        try XCTSkipUnless(process.terminationStatus == 0, "codesign unavailable: \(output)")

        XCTAssertTrue(PlugInManager.isSignatureValid(at: bundle))
    }

    // MARK: - Metadata, versioning and settings

    func testReadMetadataDefaultsAndFields() throws {
        let directory = try makeTemporaryDirectory()
        let bundleURL = directory.appendingPathComponent("Example.macmarkdown-plugin", isDirectory: true)
        try writeBundle(
            at: bundleURL,
            identifier: "test.example",
            shortVersion: "2.1",
            bundleName: "Example Plug-in"
        )
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let result = PlugInManager.readMetadata(from: bundle, fileName: bundleURL.lastPathComponent)
        let metadata = try result.get()
        XCTAssertEqual(metadata.apiVersion, 1)
        XCTAssertEqual(metadata.version, "2.1")
        XCTAssertEqual(metadata.name, "Example Plug-in")
        XCTAssertEqual(metadata.identifier, "test.example")
        XCTAssertEqual(metadata.fileName, "Example.macmarkdown-plugin")
    }

    func testReadMetadataRejectsNewerAPIVersionAndInvalidMetadata() throws {
        let directory = try makeTemporaryDirectory()
        let newer = directory.appendingPathComponent("Newer.macmarkdown-plugin", isDirectory: true)
        try writeBundle(at: newer, identifier: "test.newer", apiVersion: "99")
        let newerBundle = try XCTUnwrap(Bundle(url: newer))
        let newerResult = PlugInManager.readMetadata(
            from: newerBundle,
            fileName: newer.lastPathComponent
        )
        XCTAssertEqual(
            newerResult.getErrorOrNil(),
            .unsupportedAPIVersion(found: 99, supported: PlugInAPI.currentVersion)
        )

        let invalid = directory.appendingPathComponent("Invalid.macmarkdown-plugin", isDirectory: true)
        try writeBundle(at: invalid, identifier: "test.invalid", apiVersion: "not-a-number")
        let invalidBundle = try XCTUnwrap(Bundle(url: invalid))
        let invalidResult = PlugInManager.readMetadata(
            from: invalidBundle,
            fileName: invalid.lastPathComponent
        )
        XCTAssertEqual(invalidResult.getErrorOrNil(), .invalidMetadata)
    }

    func testSignedBundleWithNewerAPIVersionIsRejectedBeforeLoading() throws {
        let directory = try makeTemporaryDirectory()
        let bundle = directory.appendingPathComponent("TooNew.macmarkdown-plugin", isDirectory: true)
        try writeBundle(at: bundle, identifier: "test.toonew", apiVersion: "99")
        try sign(bundle)

        let manager = PlugInManager(directory: directory)
        manager.reload()
        XCTAssertTrue(manager.entries.isEmpty)
        XCTAssertEqual(manager.rejectedPlugInNames, ["TooNew.macmarkdown-plugin"])
        XCTAssertEqual(
            manager.rejectedPlugIns.first?.reason,
            .unsupportedAPIVersion(found: 99, supported: PlugInAPI.currentVersion)
        )
    }

    func testSettingsViewIsAvailableOnlyForConfigurablePlugIns() {
        let manager = PlugInManager(directory: FileManager.default.temporaryDirectory)
        let configurable = ConfigurableTestPlugIn()
        let plain = PlainTestPlugIn()
        let descriptor = PlugInDescriptor(
            fileName: "Test.macmarkdown-plugin",
            identifier: "test.entry",
            name: "Test",
            version: "1.0",
            apiVersion: 1,
            bundleURL: URL(fileURLWithPath: "/tmp/Test.macmarkdown-plugin"),
            supportsSettings: true
        )
        XCTAssertNotNil(manager.settingsView(for: PlugInEntry(
            descriptor: descriptor,
            plugIn: configurable
        )))
        XCTAssertNil(manager.settingsView(for: PlugInEntry(
            descriptor: descriptor,
            plugIn: plain
        )))
    }

    func testReloadClearsPreviousRejections() throws {
        let directory = try makeTemporaryDirectory()
        try writeBundle(
            at: directory.appendingPathComponent("Bad.macmarkdown-plugin", isDirectory: true),
            identifier: "test.bad"
        )
        let manager = PlugInManager(directory: directory)
        manager.reload()
        XCTAssertEqual(manager.rejectedPlugInNames.count, 1)

        try FileManager.default.removeItem(
            at: directory.appendingPathComponent("Bad.macmarkdown-plugin")
        )
        manager.reload()
        XCTAssertTrue(manager.rejectedPlugInNames.isEmpty)
    }
}


@MainActor
private final class ConfigurableTestPlugIn: NSObject, MacMarkDownConfigurablePlugIn {
    var name: String { "Configurable" }
    func run(_ sender: Any?) {}
    func makeSettingsView() -> AnyView {
        AnyView(Text("Settings"))
    }
}

@MainActor
private final class PlainTestPlugIn: NSObject, MacMarkDownPlugIn {
    var name: String { "Plain" }
    func run(_ sender: Any?) {}
}

private extension Result {
    func getErrorOrNil() -> Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
