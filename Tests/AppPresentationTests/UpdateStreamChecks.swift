import Foundation
import Testing
@testable import TernDrive

@Suite struct UpdateStreamChecks {
    @Test func appcastParsingExtractsAllFields() throws {
        let sampleXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <title>TernDrive Updates</title>
            <link>https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml</link>
            <item>
              <title>TernDrive 1.0.1</title>
              <pubDate>2026-10-20T12:00:00Z</pubDate>
              <sparkle:releaseNotesLink>https://github.com/terry/TernDrive/releases/tag/v1.0.1</sparkle:releaseNotesLink>
              <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
              <enclosure url="https://github.com/terry/TernDrive/releases/download/v1.0.1/TernDrive-1.0.1-build-9.pkg"
                         sparkle:version="9"
                         sparkle:shortVersionString="1.0.1"
                         length="52428800"
                         type="application/octet-stream" />
            </item>
          </channel>
        </rss>
        """

        let parser = SparkleAppcastParser()
        let items = parser.parse(data: Data(sampleXML.utf8))
        #expect(items.count == 1)

        let item = try #require(items.first)
        #expect(item.title == "TernDrive 1.0.1")
        #expect(item.shortVersionString == "1.0.1")
        #expect(item.version == "9")
        #expect(item.releaseNotesURL?.absoluteString == "https://github.com/terry/TernDrive/releases/tag/v1.0.1")
        #expect(item.downloadURL?.absoluteString == "https://github.com/terry/TernDrive/releases/download/v1.0.1/TernDrive-1.0.1-build-9.pkg")
        #expect(item.minimumSystemVersion == "26.0")
    }

    @Test func versionComparisonCorrectlyDetectsUpdates() {
        // Newer patch version
        #expect(AppcastItem.isNewer(remoteShort: "1.0.1", remoteBuild: "8", currentShort: "1.0.0", currentBuild: "8"))
        // Newer minor version
        #expect(AppcastItem.isNewer(remoteShort: "1.1.0", remoteBuild: "8", currentShort: "1.0.0", currentBuild: "8"))
        // Newer major version
        #expect(AppcastItem.isNewer(remoteShort: "2.0.0", remoteBuild: "8", currentShort: "1.0.0", currentBuild: "8"))
        // Same short version, higher build number
        #expect(AppcastItem.isNewer(remoteShort: "1.0.0", remoteBuild: "9", currentShort: "1.0.0", currentBuild: "8"))

        // Same short and build
        #expect(!AppcastItem.isNewer(remoteShort: "1.0.0", remoteBuild: "8", currentShort: "1.0.0", currentBuild: "8"))
        // Older short version
        #expect(!AppcastItem.isNewer(remoteShort: "0.7.0", remoteBuild: "7", currentShort: "1.0.0", currentBuild: "8"))
        // Same short version, lower build number
        #expect(!AppcastItem.isNewer(remoteShort: "1.0.0", remoteBuild: "7", currentShort: "1.0.0", currentBuild: "8"))
    }
}
