import AppKit
import Observation
import Security
import SwiftUI

/// A plug-in loaded from `~/Library/Application Support/MacMarkDown/PlugIns`.
/// A `.macmarkdown-plugin` bundle whose principal class implements the
/// optional `name` and required `run(_:)` members.
@MainActor
public protocol MacMarkDownPlugIn: AnyObject {
    /// The menu title. Defaults to the bundle name when omitted.
    var name: String { get }
    /// Invoked when the user selects the plug-in's menu item.
    func run(_ sender: Any?)
}

@MainActor
public extension MacMarkDownPlugIn {
    var name: String { "" }
}

/// Optional protocol for plug-ins that expose a settings UI. The Plug-ins
/// settings tab shows a Settings… button for conforming plug-ins and presents
/// this view in a sheet.
@MainActor
public protocol MacMarkDownConfigurablePlugIn: MacMarkDownPlugIn {
    func makeSettingsView() -> AnyView
}

/// Versioning constants for the plug-in ABI.
public enum PlugInAPI {
    /// The highest plug-in API version this build can load. Bundles declare
    /// their requirement in Info.plist under `MacMarkDownPlugInAPIVersion`
    /// (default `1` when omitted).
    public static let currentVersion = 1
    public static let apiVersionInfoKey = "MacMarkDownPlugInAPIVersion"
}

/// Provider-independent metadata read from a plug-in bundle's Info.plist.
public struct PlugInDescriptor: Sendable, Equatable, Identifiable {
    public var fileName: String
    public var identifier: String
    /// Resolved display name (the plug-in's own `name`, falling back to the
    /// bundle's display/name or the file stem).
    public var name: String
    public var version: String
    public var apiVersion: Int
    public var bundleURL: URL
    public var supportsSettings: Bool

    public var id: String { fileName }

    public init(
        fileName: String,
        identifier: String,
        name: String,
        version: String,
        apiVersion: Int,
        bundleURL: URL,
        supportsSettings: Bool
    ) {
        self.fileName = fileName
        self.identifier = identifier
        self.name = name
        self.version = version
        self.apiVersion = apiVersion
        self.bundleURL = bundleURL
        self.supportsSettings = supportsSettings
    }
}

/// A loaded plug-in and its bundle metadata.
public struct PlugInEntry: Identifiable {
    public let descriptor: PlugInDescriptor
    public let plugIn: MacMarkDownPlugIn
    public var id: String { descriptor.id }

    public init(descriptor: PlugInDescriptor, plugIn: MacMarkDownPlugIn) {
        self.descriptor = descriptor
        self.plugIn = plugIn
    }
}

/// Why a bundle was skipped during `reload()`.
public enum PlugInRejectionReason: Error, Sendable, Equatable, LocalizedError {
    case invalidSignature
    case unreadableBundle
    case invalidMetadata
    case unsupportedAPIVersion(found: Int, supported: Int)
    case invalidPrincipalClass

    public var errorDescription: String? { localizedDescription }

    public var localizedDescription: String {
        switch self {
        case .invalidSignature:
            return String(localized: "The code signature is missing or invalid.")
        case .unreadableBundle:
            return String(localized: "The bundle could not be loaded.")
        case .invalidMetadata:
            return String(localized: "The plug-in metadata is invalid.")
        case .unsupportedAPIVersion(let found, let supported):
            return String(
                format: String(localized: "Requires plug-in API version %lld; this app supports %lld."),
                Int64(found),
                Int64(supported)
            )
        case .invalidPrincipalClass:
            return String(localized: "The principal class does not conform to MacMarkDownPlugIn.")
        }
    }
}

/// A skipped bundle and the reason it was not loaded.
public struct PlugInRejection: Sendable, Equatable, Identifiable {
    public var fileName: String
    public var reason: PlugInRejectionReason
    public var id: String { fileName }

    public init(fileName: String, reason: PlugInRejectionReason) {
        self.fileName = fileName
        self.reason = reason
    }
}

/// Loads plug-in bundles and exposes their menu items.
///
/// Only bundles with a valid code signature are loaded: an unsigned or
/// tampered bundle is skipped (and recorded in `rejectedPlugIns`) so a
/// broken or malicious plug-in can never execute inside MacMarkDown. Local
/// development builds can be ad-hoc signed with `codesign --force -s -`.
/// Bundles also declare the plug-in API version they target; a newer version
/// than `PlugInAPI.currentVersion` is rejected rather than loaded blindly.
@MainActor
@Observable
public final class PlugInManager {

    public static let shared = PlugInManager()

    /// Loaded plug-ins together with their metadata, sorted by file name.
    public private(set) var entries: [PlugInEntry] = []
    /// The loaded plug-in instances in menu order.
    public var plugIns: [MacMarkDownPlugIn] { entries.map(\.plugIn) }
    /// Bundles skipped during the last reload.
    public private(set) var rejectedPlugIns: [PlugInRejection] = []
    /// File names of bundles skipped during the last reload.
    public var rejectedPlugInNames: [String] { rejectedPlugIns.map(\.fileName) }

    private let directory: URL

    private init() {
        self.directory = Self.plugInsDirectory
    }

    /// Test seam: load from a temporary directory instead of the user's
    /// Application Support folder.
    init(directory: URL) {
        self.directory = directory
    }

    /// The plug-ins directory (`~/Library/Application Support/MacMarkDown/PlugIns`).
    public static var plugInsDirectory: URL {
        URL(fileURLWithPath: Constants.dataDirectory(Constants.plugInsDirectoryName))
    }

    /// Scans the plug-ins directory and loads every valid `.macmarkdown-plugin` bundle.
    public func reload() {
        unloadAll()
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let contents = ((try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        for url in contents where url.pathExtension == Constants.plugInFileExtension {
            let fileName = url.lastPathComponent
            guard Self.isSignatureValid(at: url) else {
                rejectedPlugIns.append(PlugInRejection(fileName: fileName, reason: .invalidSignature))
                continue
            }
            guard let bundle = Bundle(url: url) else {
                rejectedPlugIns.append(PlugInRejection(fileName: fileName, reason: .unreadableBundle))
                continue
            }
            let metadata: PlugInBundleMetadata
            switch Self.readMetadata(from: bundle, fileName: fileName) {
            case .success(let value):
                metadata = value
            case .failure(let reason):
                rejectedPlugIns.append(PlugInRejection(fileName: fileName, reason: reason))
                continue
            }
            guard let principalClass = bundle.principalClass as? NSObject.Type,
                  let instance = principalClass.init() as? MacMarkDownPlugIn
            else {
                rejectedPlugIns.append(PlugInRejection(
                    fileName: fileName,
                    reason: .invalidPrincipalClass
                ))
                continue
            }
            let supportsSettings = instance is MacMarkDownConfigurablePlugIn
            let descriptor = PlugInDescriptor(
                fileName: fileName,
                identifier: metadata.identifier,
                name: instance.name.isEmpty ? metadata.name : instance.name,
                version: metadata.version,
                apiVersion: metadata.apiVersion,
                bundleURL: url,
                supportsSettings: supportsSettings
            )
            entries.append(PlugInEntry(descriptor: descriptor, plugIn: instance))
        }
    }

    /// Returns the plug-in's settings view when it implements
    /// `MacMarkDownConfigurablePlugIn`.
    public func settingsView(for entry: PlugInEntry) -> AnyView? {
        (entry.plugIn as? MacMarkDownConfigurablePlugIn)?.makeSettingsView()
    }

    /// Calls `plugInDidInitialize`-style setup if the plug-in exposes it.
    public func initializePlugIns() {
        reload()
    }

    private func unloadAll() {
        entries.removeAll()
        rejectedPlugIns.removeAll()
    }

    // MARK: - Validation and metadata

    /// Validates the bundle's code signature (including nested code and all
    /// architectures) with the Security framework.
    public nonisolated static func isSignatureValid(at url: URL) -> Bool {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(
            url as CFURL,
            SecCSFlags(rawValue: 0),
            &staticCode
        )
        guard createStatus == errSecSuccess, let staticCode else { return false }
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode
        )
        return SecStaticCodeCheckValidity(staticCode, flags, nil) == errSecSuccess
    }

    struct PlugInBundleMetadata: Sendable, Equatable {
        var fileName: String
        var identifier: String
        var name: String
        var version: String
        var apiVersion: Int
        var bundleURL: URL
    }

    /// Reads and validates a bundle's metadata without loading its code.
    nonisolated static func readMetadata(
        from bundle: Bundle,
        fileName: String
    ) -> Result<PlugInBundleMetadata, PlugInRejectionReason> {
        let rawAPIVersion = bundle.object(forInfoDictionaryKey: PlugInAPI.apiVersionInfoKey)
        let apiVersion: Int
        if rawAPIVersion == nil {
            apiVersion = 1
        } else if let number = rawAPIVersion as? NSNumber {
            apiVersion = number.intValue
        } else if let string = rawAPIVersion as? String, let parsed = Int(string) {
            apiVersion = parsed
        } else {
            return .failure(.invalidMetadata)
        }
        guard apiVersion >= 1 else { return .failure(.invalidMetadata) }
        guard apiVersion <= PlugInAPI.currentVersion else {
            return .failure(.unsupportedAPIVersion(
                found: apiVersion,
                supported: PlugInAPI.currentVersion
            ))
        }

        let identifier = bundle.bundleIdentifier ?? ""
        let stem = (fileName as NSString).deletingPathExtension
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? stem
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            ?? "1.0"
        let bundleURL = bundle.bundleURL

        return .success(PlugInBundleMetadata(
            fileName: fileName,
            identifier: identifier,
            name: name,
            version: version,
            apiVersion: apiVersion,
            bundleURL: bundleURL
        ))
    }
}
