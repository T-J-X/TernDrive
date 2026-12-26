import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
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

        let source = try #require(UpdateSource(URL(string: "https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml")))
        let items = try SparkleAppcastParser.parse(data: Data(sampleXML.utf8), source: source)
        #expect(items.count == 1)

        let item = try #require(items.first)
        #expect(item.title == "TernDrive 1.0.1")
        #expect(item.publicationDate != nil)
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

    private static let feed = "https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml"
    private static let releases = "https://github.com/terry/TernDrive/releases"
    private static let system = OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 2)

    private static func channel(_ items: String) -> String {
        """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><link>\(feed)</link>\(items)</channel></rss>
        """
    }

    private static func item(_ version: String = "1.0.1", _ build: String = "12", minimum: String = "27.0") -> String {
        """
        <item><title>TernDrive \(version)</title>
        <pubDate>Sun, 18 Oct 2026 18:32:41 +0000</pubDate>
        <sparkle:version>\(build)</sparkle:version>
        <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
        <sparkle:minimumSystemVersion>\(minimum)</sparkle:minimumSystemVersion>
        <enclosure url="\(releases)/download/v\(version)/TernDrive-\(version).dmg"
           sparkle:version="\(build)" sparkle:shortVersionString="\(version)"
           length="40052238" type="application/octet-stream"/>
        </item>
        """
    }

    private static func parse(_ xml: String) throws -> [AppcastItem] {
        let source = try #require(UpdateSource(URL(string: feed)))
        return try SparkleAppcastParser.parse(data: Data(xml.utf8), source: source)
    }

    @Test func versionComparisonRequiresCompleteDecimalValues() {
        let invalid = ["", ".1", "1.", "1..2", "2.0b", "1.2.3.4", "3-rc1", "-2", "+5", " 2", "２", String(repeating: "9", count: 40)]
        for value in invalid {
            #expect(!AppcastItem.isNewer(remoteShort: value, remoteBuild: "99", currentShort: "1", currentBuild: "1"))
            #expect(!AppcastItem.isNewer(remoteShort: "4", remoteBuild: "99", currentShort: value, currentBuild: "1"))
            #expect(!AppcastItem.isNewer(remoteShort: "4", remoteBuild: value, currentShort: "1", currentBuild: "1"))
            #expect(!AppcastItem.isNewer(remoteShort: "4", remoteBuild: "1", currentShort: "1", currentBuild: value))
        }
        #expect(!AppcastItem.isNewer(remoteShort: "1", remoteBuild: "12.1", currentShort: "1", currentBuild: "9"))
        #expect(AppcastItem.isNewer(remoteShort: "1", remoteBuild: "10", currentShort: "1.0.0", currentBuild: "9"))
        #expect(AppcastItem.isNewer(remoteShort: "1.10", remoteBuild: "1", currentShort: "1.9", currentBuild: "55"))
    }

    @Test func selectionUsesHighestCompatibleVersionRegardlessOfFeedOrder() throws {
        let listing = [
            Self.item("4", "1", minimum: "27.1.3"), Self.item("1.1", "2"),
            Self.item("1.10", "4"), Self.item("1.10", "15", minimum: "27.1.2"), Self.item("1.3", "8"),
        ]
        for items in [listing, Array(listing.reversed())] {
            let releases = try Self.parse(Self.channel(items.joined()))
            let best = try AppcastItem.latestCompatible(
                in: releases, currentShort: "1.0.0", currentBuild: "11", system: Self.system
            )
            #expect(best?.shortVersionString == "1.10")
            #expect(best?.version == "15")
            #expect(try AppcastItem.latestCompatible(
                in: releases, currentShort: "1.10", currentBuild: "15", system: Self.system
            ) == nil)
        }
    }

    @Test func ambiguousReleaseIdentitiesAreRefused() throws {
        let releases = try Self.parse(Self.channel(Self.item("1.0", "12") + Self.item("1.0.0", "12", minimum: "28")))
        #expect(throws: (any Error).self) {
            try AppcastItem.latestCompatible(
                in: releases, currentShort: "1", currentBuild: "11", system: Self.system
            )
        }
    }

    @Test func parserAccumulatesAllTextAndAcceptsMatchingEnclosureFields() throws {
        let xml = Self.channel(Self.item())
            .replacingOccurrences(of: ">12<", with: ">1<!-- boundary --><![CDATA[2]]><")
            .replacingOccurrences(of: ">1.0.1<", with: ">1.&#48;.1<")
            .replacingOccurrences(of: ">27.0<", with: ">27.<!-- boundary -->0<")
        let one = try #require(Self.parse(xml).first)
        #expect(one.version == "12")
        #expect(one.shortVersionString == "1.0.1")
        #expect(one.minimumSystemVersion == "27.0")
        #expect(one.publicationDate != nil)
        let elementsOnly = xml.replacingOccurrences(of: "sparkle:version=\"12\" sparkle:shortVersionString=\"1.0.1\"", with: "")
        #expect(try Self.parse(elementsOnly) == [one])
    }

    @Test func rejectsAmbiguousMalformedAndMissingMetadata() throws {
        let item = Self.item()
        let mutations: [(String, String)] = [
            ("sparkle:version=\"12\"", "sparkle:version=\"13\""),
            ("sparkle:shortVersionString=\"1.0.1\"", "sparkle:shortVersionString=\"1.0.2\""),
            ("</sparkle:version>", "</sparkle:version><sparkle:version>12</sparkle:version>"),
            (">12<", "><title>12</title><"),
            ("<sparkle:minimumSystemVersion>27.0</sparkle:minimumSystemVersion>", ""),
            (">27.0<", ">27.0-beta<"),
            ("<item>", "<item xmlns:sparkle=\"urn:wrong\">"),
            ("<item>", "<item><item/>"),
            ("</item>", "<enclosure/></item>"),
            ("length=\"40052238\"", "length=\"+123\""),
            ("length=\"40052238\"", "length=\"0\""),
            ("</item>", "<sparkle:releaseNotesLink>file:///invalid</sparkle:releaseNotesLink></item>"),
            ("</item>", "<sparkle:releaseNotesLink>https://elsewhere.invalid/</sparkle:releaseNotesLink></item>"),
            (Self.releases, "https://github.com/another/TernDrive/releases"),
            (Self.releases, "file:///no"),
            (Self.releases, "https://github.com.example.invalid/terry/TernDrive/releases"),
            ("TernDrive-1.0.1.dmg", "TernDrive-1.0.1.dmg?target=invalid"),
        ]
        for (key, replacement) in mutations {
            let changed = item.replacingOccurrences(of: key, with: replacement)
            #expect(changed != item)
            #expect(throws: (any Error).self, "Mutation of \(key)") {
                try Self.parse(Self.channel(changed))
            }
        }
    }

    @Test func rejectsPartialFeedsEntitiesAndUnboundedInput() throws {
        let good = Self.channel(Self.item())
        let invalid = [
            "", Self.channel(""), String(good.dropLast()), good + "<broken",
            Self.channel(Self.item() + "<item><title>unclosed"),
            Self.channel(Self.item() + Self.item("1.0.2", "bad")),
            good.replacingOccurrences(of: "www.andymatuschak.org", with: "example.invalid"),
            good.replacingOccurrences(of: Self.feed, with: "https://other.invalid/appcast.xml"),
            "<!DOCTYPE rss [<!ENTITY version '12'>]>" + good.replacingOccurrences(of: ">12<", with: ">&version;<"),
            good + String(repeating: " ", count: UpdateSource.maximumBytes),
        ]
        for candidate in invalid {
            #expect(throws: (any Error).self) { try Self.parse(candidate) }
        }
        #expect(try Self.parse(good).count == 1)
    }
}

private actor LocalAppcasts {
    private var entries: [Data]

    init(_ xml: [String]) {
        entries = xml.map { Data($0.utf8) }
    }

    func next() throws -> Data {
        try #require(!entries.isEmpty)
        return entries.removeFirst()
    }
}

extension UpdateStreamChecks {
    @Test func onlyConfiguredReleaseListingAndDirectFeedResponseAreEligible() throws {
        let source = try #require(UpdateSource(URL(string: Self.feed)))
        #expect(source.releases.absoluteString == Self.releases)
        #expect(UpdateSource(nil) == nil)
        let invalid = [
            "file:///appcast.xml", Self.feed + "?extra=1", Self.feed + "#x",
            Self.feed.replacingOccurrences(of: "https:", with: "http:"),
            Self.feed.replacingOccurrences(of: "com/", with: "com.example.invalid/"),
            Self.feed.replacingOccurrences(of: "com/", with: "com:443/"),
            Self.feed.replacingOccurrences(of: "/terry/", with: "/%74erry/"),
            Self.feed.replacingOccurrences(of: "main", with: "unreviewed"),
        ]
        for candidate in invalid {
            #expect(UpdateSource(URL(string: candidate)) == nil)
        }
        func response(_ url: URL, code: Int, length: Int = 1024) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                         headerFields: ["Content-Length": "\(length)"]))
        }
        #expect(try source.accepts(response(source.feed, code: 200)))
        #expect(try !source.accepts(response(source.feed, code: 302)))
        #expect(try !source.accepts(response(source.releases, code: 200)))
        #expect(try !source.accepts(response(source.feed, code: 200, length: UpdateSource.maximumBytes + 1)))
    }

    @Test func sizeLimitAppliesEvenWithoutAContentLength() async throws {
        let small = AsyncStream<UInt8> { stream in
            stream.yield(4)
            stream.finish()
        }
        #expect(try await UpdateCheck.readBounded(small) == Data([4]))
        let oversized = AsyncStream<UInt8>(unfolding: { 1 }).prefix(UpdateSource.maximumBytes + 1)
        await #expect(throws: (any Error).self) { try await UpdateCheck.readBounded(oversized) }
    }

    @Test @MainActor func managerDropsStaleLinksAndAlertsAcrossChecks() async throws {
        let local = LocalAppcasts([
            Self.channel(Self.item()), Self.channel("<item>"), Self.channel(Self.item("4", "5", minimum: "28")),
            Self.channel(Self.item("2", "13"))
        ])
        let manager = UpdateManager(check: UpdateCheck(
            source: UpdateSource(URL(string: Self.feed)), currentShort: "1.0", currentBuild: "11",
            system: Self.system, load: { _ in try await local.next() }
        ))
        #expect(manager.releasePage == nil)
        let checking = manager.checkForUpdates()
        #expect(manager.isCheckingForUpdates)
        #expect(manager.checkForUpdates() == nil)
        await checking?.value
        #expect(manager.showUpdateAlert)
        #expect(manager.availableUpdate?.version == "12")
        #expect(manager.releasePage?.absoluteString == Self.releases)
        let lastSuccess = try #require(manager.lastCheckedDate)

        let malformed = manager.checkForUpdates()
        #expect(manager.releasePage == nil)
        #expect(!manager.showUpdateAlert)
        await malformed?.value
        #expect(manager.availableUpdate == nil)
        #expect(manager.lastCheckedDate == lastSuccess)
        #expect(manager.statusMessage?.contains("failed") == true)
        #expect(!manager.isCheckingForUpdates)

        await manager.checkForUpdates()?.value
        #expect(manager.statusMessage?.contains("No newer compatible") == true)
        #expect(!manager.showUpdateAlert)
        #expect(manager.releasePage == nil)

        await manager.checkForUpdates(userInitiated: false)?.value
        #expect(manager.availableUpdate?.version == "13")
        #expect(!manager.showUpdateAlert)
    }

    @Test @MainActor func fixturesAndBadConfigurationNeverStartARequest() async throws {
        let fixture = UpdateManager(feedURL: URL(string: Self.feed), isFixture: true) { _ in
            Issue.record("Fixture mode attempted a request")
            return Data()
        }
        #expect(fixture.checkForUpdates() == nil)
        #expect(!fixture.isCheckingForUpdates)
        #expect(fixture.lastCheckedDate == nil)
        #expect(fixture.releasePage == nil)
        let valid = try #require(UpdateSource(URL(string: Self.feed)))
        for (source, version) in [(nil, "1.0"), (valid, "invalid")] as [(UpdateSource?, String)] {
            let manager = UpdateManager(check: UpdateCheck(
                source: source, currentShort: version, currentBuild: "11", system: Self.system,
                load: { _ in
                    Issue.record("Invalid configuration attempted a request")
                    return Data()
                }
            ))
            await manager.checkForUpdates()?.value
            #expect(manager.lastCheckedDate == nil)
            #expect(manager.releasePage == nil)
            #expect(manager.statusMessage?.contains("failed") == true)
        }
    }
}
