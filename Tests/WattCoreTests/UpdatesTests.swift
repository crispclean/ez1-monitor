import Foundation
import Testing
@testable import WattCore

@Suite struct UpdatesTests {
    @Test func versionsCompareNumberByNumber() {
        #expect(Updates.isNewer("2.9.0", than: "2.8.0"))
        #expect(Updates.isNewer("2.10.0", than: "2.9.1"))
        #expect(Updates.isNewer("3.0", than: "2.99.99"))
        #expect(!Updates.isNewer("2.8.0", than: "2.8.0"))
        #expect(!Updates.isNewer("2.8", than: "2.8.0"))
        #expect(!Updates.isNewer("2.7.9", than: "2.8.0"))
    }

    @Test func releaseFromGitHub() throws {
        let json = """
            {"tag_name": "v2.9.0", "html_url": "https://github.com/crispclean/wattbar/releases/tag/v2.9.0",
             "body": "- Update notifications.", "draft": false, "prerelease": false}
            """
        let release = try #require(Updates.parse(Data(json.utf8)))
        #expect(release.version == "2.9.0")
        #expect(release.page.absoluteString.hasSuffix("/v2.9.0"))
        #expect(release.notes == "- Update notifications.")
    }

    @Test func prereleasesAreSkipped() {
        let json = #"{"tag_name": "v3.0.0", "html_url": "https://example.com", "prerelease": true}"#
        #expect(Updates.parse(Data(json.utf8)) == nil)
        #expect(Updates.parse(Data("not json".utf8)) == nil)
    }
}
