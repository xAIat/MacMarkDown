import Foundation

/// Validated Sparkle update configuration loaded from Info.plist.
///
/// Automatic updates are enabled only when both a real HTTPS feed URL and a
/// non-placeholder EdDSA public key are present at build time. Builds without
/// them hide the Check for Updates menu item and never start Sparkle's updater.
public struct UpdateConfiguration: Sendable, Equatable {
    public let feedURL: URL
    public let publicEDKey: String

    public init?(feedURLString: String?, publicEDKey: String?) {
        guard let rawFeed = feedURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawFeed.isEmpty,
              !rawFeed.contains("$("),
              let url = URL(string: rawFeed),
              url.scheme == "https",
              let host = url.host,
              !host.isEmpty,
              host != "example.com",
              !host.hasSuffix(".example.com")
        else { return nil }

        guard let key = publicEDKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty,
              !key.contains("$("),
              !key.uppercased().hasPrefix("PLACEHOLDER")
        else { return nil }

        self.feedURL = url
        self.publicEDKey = key
    }

    public static func from(infoDictionary: [String: Any]) -> UpdateConfiguration? {
        guard let feed = infoDictionary["SUFeedURL"] as? String,
              let key = infoDictionary["SUPublicEDKey"] as? String
        else { return nil }
        return UpdateConfiguration(feedURLString: feed, publicEDKey: key)
    }

    public static func current(bundle: Bundle = .main) -> UpdateConfiguration? {
        from(infoDictionary: bundle.infoDictionary ?? [:])
    }

    public static func isConfigured(bundle: Bundle = .main) -> Bool {
        current(bundle: bundle) != nil
    }
}
