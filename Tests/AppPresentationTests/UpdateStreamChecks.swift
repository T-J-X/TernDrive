import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import TernDrive

@Suite struct UpdateStreamChecks {
    // RFC 8032 §7.1 test 2, also in Tests/Release/test_release.py. Only the
    // encoding is exercised here. These values do not authenticate any release.
    private static let publicKey = "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="
    private static let signature = "kqAJqfDUyrhyDoILX2QlQKKye1QWUD+Ps3YiI+vbadoIWsHkPhWZbkWPNhPQ8R2MOHsurrQwKu6wDSkWErsMAA=="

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
              <sparkle:minimumSystemVersion>27.0</sparkle:minimumSystemVersion>
              <enclosure url="https://github.com/terry/TernDrive/releases/download/v1.0.1/TernDrive-1.0.1-build-9.pkg"
                         sparkle:version="9"
                         sparkle:shortVersionString="1.0.1"
                         sparkle:edSignature="\(Self.signature)"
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
        #expect(item.minimumSystemVersion == "27.0")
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
    private static let minimumHost = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
    private static let system = OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 2)

    private static func channel(_ items: String) -> String {
        """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><link>\(feed)</link>\(items)</channel></rss>
        """
    }

    private static func item(_ version: String = "1.0.1", _ build: String = "12", minimum: String = "27.0",
                             filename: String? = nil) -> String {
        let asset = filename ?? "TernDrive-\(version).dmg"
        return """
        <item><title>TernDrive \(version)</title>
        <pubDate>Sun, 18 Oct 2026 18:32:41 +0000</pubDate>
        <sparkle:version>\(build)</sparkle:version>
        <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
        <sparkle:minimumSystemVersion>\(minimum)</sparkle:minimumSystemVersion>
        <enclosure url="\(releases)/download/v\(version)/\(asset)"
           sparkle:version="\(build)" sparkle:shortVersionString="\(version)"
           sparkle:edSignature="\(signature)"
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
            Self.item("1.10", "4", filename: "TernDrive-1.10-build-4.pkg"),
            Self.item("1.10", "15", minimum: "27.1.2", filename: "TernDrive-1.10-build-15.pkg"),
            Self.item("1.3", "8"),
        ]
        for items in [listing, Array(listing.reversed())] {
            let releases = try Self.parse(Self.channel(items.joined()))
            let best = try AppcastItem.latestCompatible(
                in: releases, currentShort: "1.0.0", currentBuild: "11", system: Self.system
            )
            #expect(best?.shortVersionString == "1.10")
            #expect(best?.version == "15")
            #expect(best?.downloadURL?.lastPathComponent == "TernDrive-1.10-build-15.pkg")
            let olderHost = try AppcastItem.latestCompatible(
                in: releases, currentShort: "1.0.0", currentBuild: "11", system: Self.minimumHost
            )
            #expect(olderHost?.version == "4")
            #expect(olderHost?.downloadURL?.lastPathComponent == "TernDrive-1.10-build-4.pkg")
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
            (">12<", "> 12<"),
            (">1.0.1<", ">1.0.1 <"),
            (">27.0<", "> 27.0<"),
            (">27.0<", ">27.0-beta<"),
            (">27.0<", ">26.99.99<"),
            ("<item>", "<item xmlns:sparkle=\"urn:wrong\">"),
            ("<item>", "<item><item/>"),
            ("</item>", "<enclosure/></item>"),
            ("length=\"40052238\"", "length=\"+123\""),
            ("length=\"40052238\"", "length=\"0\""),
            ("length=\"40052238\"", "length=\"040052238\""),
            ("length=\"40052238\"", "length=\"18446744073709551616\""),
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

    @Test func rejectsMissingMalformedOrEmptySignatureBytesInAnyItem() throws {
        let attribute = "sparkle:edSignature=\"\(Self.signature)\""
        let malformed = [
            "", Self.publicKey, Data(repeating: 0, count: 64).base64EncodedString(),
            "eddsa-sha256-" + String(repeating: "a", count: 64),
            String(Self.signature.dropLast(2)), String(Self.signature.dropLast(3)) + "B==",
            " " + Self.signature
        ]
        for replacement in [""] + malformed.map({ "sparkle:edSignature=\"\($0)\"" }) {
            let invalid = Self.item("2", "13").replacingOccurrences(of: attribute, with: replacement)
            #expect(invalid != Self.item("2", "13"))
            #expect(throws: (any Error).self) { try Self.parse(Self.channel(Self.item() + invalid)) }
        }
    }

    @Test func requiresOneExactLinkOnTheConfiguredChannel() throws {
        let good = Self.channel(Self.item())
        let link = "<link>\(Self.feed)</link>"
        for replacement in ["", link + link, "<link> \(Self.feed)</link>", "<link>\(Self.feed)?other</link>"] {
            let invalid = good.replacingOccurrences(of: link, with: replacement)
            #expect(throws: (any Error).self) { try Self.parse(invalid) }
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
    private static func configuration() -> [String: Any] {
        ["SUFeedURL": feed, "SUPublicEDKey": publicKey, "LSMinimumSystemVersion": "27.0",
         "SUEnableAutomaticChecks": false,
         "SUAllowsAutomaticUpdates": false, "CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "11"]
    }

    @Test @MainActor func installedChannelCanOnlyCheckItsConfiguredFeedByRequest() async throws {
        let feed = try #require(URL(string: Self.feed))
        for requested in [nil, feed] {
            let manager = UpdateManager(configuration: Self.configuration(), requestedURL: requested,
                                        system: Self.system) { source in
                #expect(source.feed.absoluteString == Self.feed)
                return Data(Self.channel(Self.item()).utf8)
            }
            #expect(manager.hasConfiguredUpdates)
            #expect(manager.checkForUpdates(userInitiated: false) == nil)
            #expect(manager.lastCheckedDate == nil && manager.releasePage == nil)
            await manager.checkForUpdates()?.value
            #expect(manager.availableUpdate?.version == "12")
            #expect(manager.releasePage?.absoluteString == Self.releases)
        }
    }

    @Test @MainActor func missingOrInconsistentInstallationInputsNeverReachTheLoader() async throws {
        let alternate = try #require(URL(string: Self.feed.replacingOccurrences(of: "/terry/", with: "/other/")))
        let valid = Self.configuration()
        var invalid: [[String: Any]] = []
        for key in ["SUFeedURL", "SUPublicEDKey", "SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates", "LSMinimumSystemVersion"] {
            var missing = valid
            missing[key] = nil
            invalid.append(missing)
        }
        for key in ["SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates"] {
            for value in [true, "false", NSNumber(value: 0)] as [Any] {
                var changed = valid
                changed[key] = value
                invalid.append(changed)
            }
        }
        for value in ["", Self.signature, Data(repeating: 0, count: 32).base64EncodedString(),
                      String(Self.publicKey.dropLast(2)) + "x=", Self.publicKey + " "] {
            var changed = valid
            changed["SUPublicEDKey"] = value
            invalid.append(changed)
        }
        for value in ["26.0", "28.0", "$(MACOSX_DEPLOYMENT_TARGET)", "27.00"] {
            var changed = valid
            changed["LSMinimumSystemVersion"] = value
            invalid.append(changed)
        }
        for value in [Self.feed + "?release=1", "https://unrelated.invalid/TernDrive/main/appcast.xml"] {
            var changed = valid
            changed["SUFeedURL"] = value
            invalid.append(changed)
        }
        let cases = invalid.map { ($0, Optional<URL>.none) } + [(valid, alternate)]
        for (configuration, requested) in cases {
            let manager = UpdateManager(configuration: configuration, requestedURL: requested, system: Self.system) { _ in
                Issue.record("Invalid installation configuration reached the loader")
                return Data()
            }
            #expect(!manager.hasConfiguredUpdates)
            await manager.checkForUpdates()?.value
            #expect(manager.statusMessage?.contains("configuration") == true)
            #expect(manager.lastCheckedDate == nil && manager.releasePage == nil)
            #expect(manager.availableUpdate == nil && !manager.showUpdateAlert)
        }
    }

    @Test @MainActor func systemBelowTheBuildMinimumNeverReachesTheLoader() async {
        let manager = UpdateManager(configuration: Self.configuration(), requestedURL: nil,
                                    system: .init(majorVersion: 26, minorVersion: 9, patchVersion: 9)) { _ in
            Issue.record("An unsupported host must not request the release feed")
            return Data()
        }
        #expect(!manager.hasConfiguredUpdates)
        await manager.checkForUpdates()?.value
        #expect(manager.availableUpdate == nil && manager.lastCheckedDate == nil)
        #expect(!manager.showUpdateAlert && manager.releasePage == nil)
    }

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

    @Test @MainActor func oneEnclosureCannotAdvertiseDifferentBuildsOrCompatibility() async throws {
        let source = try #require(UpdateSource(URL(string: Self.feed)))
        for asset in ["TernDrive-1.10.dmg", "TernDrive-1.10.pkg"] {
            let first = Self.item("1.10", "4", filename: asset)
            let second = Self.item("1.10", "15", minimum: "27.1.2", filename: asset)
            for order in [first + second, second + first] {
                let conflicting = Self.channel(order)
                #expect(throws: (any Error).self) { try Self.parse(conflicting) }
                for host in [Self.minimumHost, Self.system] {
                    let local = LocalAppcasts([Self.channel(Self.item()), conflicting])
                    let check = UpdateCheck(source: source, currentShort: "1", currentBuild: "11",
                                            system: host, load: { _ in try await local.next() })
                    let manager = UpdateManager(check: check, isHomebrewManaged: true)
                    #expect(manager.homebrewCommand == nil)
                    await manager.checkForUpdates()?.value
                    let lastSuccess = try #require(manager.lastCheckedDate)
                    #expect(manager.availableUpdate?.version == "12")
                    #expect(manager.homebrewCommand == "brew upgrade --cask terndrive")
                    let retry = manager.checkForUpdates()
                    #expect(manager.homebrewCommand == nil && manager.releasePage == nil)
                    #expect(!manager.showUpdateAlert && manager.availableUpdate == nil)
                    await retry?.value
                    #expect(manager.statusMessage?.contains("invalid") == true)
                    #expect(manager.lastCheckedDate == lastSuccess && !manager.isCheckingForUpdates)
                    #expect(!manager.showUpdateAlert && manager.availableUpdate == nil)
                    #expect(manager.homebrewCommand == nil && manager.releasePage == nil)
                }
            }
        }
    }

    @Test @MainActor func settingsChecksRetainTheActionWithoutQueuingAMainWindowAlert() async throws {
        for homebrew in [false, true] {
            let local = LocalAppcasts([Self.channel(Self.item()), Self.channel(Self.item()), Self.channel("<item>")])
            let manager = UpdateManager(check: UpdateCheck(
                source: UpdateSource(URL(string: Self.feed)), currentShort: "1", currentBuild: "11",
                system: Self.system, load: { _ in try await local.next() }
            ), isHomebrewManaged: homebrew)
            await manager.checkForUpdates()?.value
            #expect(manager.showUpdateAlert)
            let manual = manager.checkForUpdates(presentAlert: false)
            #expect(!manager.showUpdateAlert && manager.releasePage == nil)
            await manual?.value
            #expect(!manager.showUpdateAlert && manager.releasePage?.absoluteString == Self.releases)
            #expect((manager.homebrewCommand != nil) == homebrew)
            await manager.checkForUpdates(presentAlert: false)?.value
            #expect(!manager.showUpdateAlert && manager.releasePage == nil && manager.homebrewCommand == nil)
        }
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
        #expect(manager.homebrewCommand == nil)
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

        #expect(manager.checkForUpdates(userInitiated: false) == nil)
        #expect(manager.availableUpdate == nil && !manager.showUpdateAlert)
        await manager.checkForUpdates()?.value
        #expect(manager.availableUpdate?.version == "13")
        #expect(manager.showUpdateAlert)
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
