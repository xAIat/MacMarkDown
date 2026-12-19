import XCTest

@testable import MacMarkDownKit

final class UpdateConfigurationTests: XCTestCase {

    func testValidHTTPSFeedAndKeyAreAccepted() throws {
        let config = try XCTUnwrap(UpdateConfiguration(
            feedURLString: "https://macmarkdown.example.org/appcast.xml",
            publicEDKey: "MCowBQYDK2VwAyEAtestkey"
        ))
        XCTAssertEqual(config.feedURL.absoluteString, "https://macmarkdown.example.org/appcast.xml")
        XCTAssertEqual(config.publicEDKey, "MCowBQYDK2VwAyEAtestkey")
    }

    func testRejectsMissingOrPlaceholderValues() {
        XCTAssertNil(UpdateConfiguration(feedURLString: nil, publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "", publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https://updates.example.org/appcast.xml", publicEDKey: ""))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https://updates.example.org/appcast.xml", publicEDKey: "PLACEHOLDER_KEY"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https://updates.example.org/appcast.xml", publicEDKey: "$(MACMARKDOWN_SU_UPDATE_PUBLIC_KEY)"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "$(MACMARKDOWN_SU_UPDATE_FEED_URL)", publicEDKey: "key"))
    }

    func testRejectsInsecureOrExampleFeeds() {
        XCTAssertNil(UpdateConfiguration(feedURLString: "http://updates.example.org/appcast.xml", publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https://example.com/appcast.xml", publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https://updates.example.com/appcast.xml", publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "https:///appcast.xml", publicEDKey: "key"))
        XCTAssertNil(UpdateConfiguration(feedURLString: "not a url", publicEDKey: "key"))
    }

    func testFromInfoDictionaryUsesSparkleKeys() {
        let config = UpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": "https://updates.example.org/appcast.xml",
            "SUPublicEDKey": "  real-key  "
        ])
        XCTAssertEqual(config?.publicEDKey, "real-key")
        XCTAssertNil(UpdateConfiguration.from(infoDictionary: [:]))
        XCTAssertNil(UpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": "https://updates.example.org/appcast.xml"
        ]))
    }
}
