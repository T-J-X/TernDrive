import CoreFoundation
import Foundation
import Observation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(AppKit)
import AppKit
#endif

/// TernDrive publishes one to three numeric components and an integer build.
/// Normalize trailing zeros but never drop a malformed component.
private struct ReleaseVersion: Comparable, Hashable, Sendable {
    static let minimumSystem = ReleaseVersion(system: .init(majorVersion: 27, minorVersion: 0, patchVersion: 0))
    private let components: [Int]

    init?(_ version: String, build: String = "0") {
        func decimal(_ field: Substring) -> Int? {
            guard (1...10).contains(field.utf8.count), field.utf8.allSatisfy({ (48...57).contains($0) }) else {
                return nil
            }
            return Int(field)
        }
        let fields = version.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count), let number = decimal(build[...]) else { return nil }
        var parts = [0, 0, 0, number]
        for (index, field) in fields.enumerated() {
            guard let value = decimal(field) else { return nil }
            parts[index] = value
        }
        components = parts
    }

    init(system: OperatingSystemVersion) {
        components = [system.majorVersion, system.minorVersion, system.patchVersion, 0]
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

public struct AppcastItem: Sendable, Equatable {
    public let title: String
    public let version: String
    public let shortVersionString: String
    /// Descriptive metadata only. The app never opens an enclosure or a feed-provided link.
    public let releaseNotesURL: URL?
    public let downloadURL: URL?
    public let publicationDate: Date?
    public let minimumSystemVersion: String?

    public init(
        title: String,
        version: String,
        shortVersionString: String,
        releaseNotesURL: URL? = nil,
        downloadURL: URL? = nil,
        publicationDate: Date? = nil,
        minimumSystemVersion: String? = nil
    ) {
        self.title = title
        self.version = version
        self.shortVersionString = shortVersionString
        self.releaseNotesURL = releaseNotesURL
        self.downloadURL = downloadURL
        self.publicationDate = publicationDate
        self.minimumSystemVersion = minimumSystemVersion
    }

    public static func isNewer(
        remoteShort: String, remoteBuild: String, currentShort: String, currentBuild: String
    ) -> Bool {
        guard let remote = ReleaseVersion(remoteShort, build: remoteBuild),
              let current = ReleaseVersion(currentShort, build: currentBuild) else { return false }
        return remote > current
    }

    static func latestCompatible(
        in items: [Self], currentShort: String, currentBuild: String, system: OperatingSystemVersion
    ) throws -> Self? {
        guard !items.isEmpty, var best = ReleaseVersion(currentShort, build: currentBuild) else {
            throw UpdateError.invalidVersion
        }
        let os = ReleaseVersion(system: system)
        var seen = Set<ReleaseVersion>()
        var latest: Self?
        for item in items {
            guard let version = ReleaseVersion(item.shortVersionString, build: item.version),
                  let minimum = item.minimumSystemVersion.flatMap({ ReleaseVersion($0) }),
                  seen.insert(version).inserted else { throw UpdateError.invalidVersion }
            if version > best, minimum <= os {
                best = version
                latest = item
            }
        }
        return latest
    }
}

private enum UpdateError: Error {
    case invalidVersion, invalidFeed, invalidResponse, invalidConfiguration
}

/// Structural checks only. Authentication requires verifying the actual release
/// bytes with the owner's public key during release preparation.
private func hasCanonicalEncoding(_ value: String?, bytes: Int) -> Bool {
    guard let value, value.utf8.count == 4 * ((bytes + 2) / 3),
          let data = Data(base64Encoded: value), data.count == bytes else { return false }
    return data.contains(where: { $0 != 0 }) && data.base64EncodedString() == value
}

/// Only the installed configuration can select a repository. The update check is advisory.
/// It never downloads, verifies or installs an artifact.
struct UpdateSource: Sendable {
    static let maximumBytes = 512 * 1024
    let feed: URL
    let releases: URL

    init?(_ url: URL?) {
        guard let url, url.pathComponents.count == 5 else { return nil }
        let owner = url.pathComponents[1]
        guard !owner.isEmpty,
              owner.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              url.absoluteString == "https://raw.githubusercontent.com/\(owner)/TernDrive/main/appcast.xml",
              let page = URL(string: "https://github.com/\(owner)/TernDrive/releases") else { return nil }
        feed = url
        releases = page
    }

    init?(configuration: [String: Any]?, requestedURL: URL?) {
        func explicitlyDisabled(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
            return !number.boolValue
        }
        guard let configuration, let configured = configuration["SUFeedURL"] as? String,
              configuration["LSMinimumSystemVersion"] as? String == "27.0",
              let url = URL(string: configured), url.absoluteString == configured,
              requestedURL == nil || requestedURL?.absoluteString == configured,
              explicitlyDisabled(configuration["SUEnableAutomaticChecks"]),
              explicitlyDisabled(configuration["SUAllowsAutomaticUpdates"]),
              hasCanonicalEncoding(configuration["SUPublicEDKey"] as? String, bytes: 32) else { return nil }
        self.init(url)
    }

    func accepts(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.url?.absoluteString == feed.absoluteString && http.statusCode == 200 &&
            http.expectedContentLength <= Self.maximumBytes
    }
}

/// The publisher emits an RSS 2 channel with a single Sparkle namespace and flat items.
/// Each parse owns its delegate. No partial results escape a failed parse.
final class SparkleAppcastParser: NSObject, XMLParserDelegate {
    private let source: UpdateSource
    private var stack = [String]()
    private var text = ""
    private var channelSeen = false
    private var linkSeen = false
    private var fields = [String: String]()
    private var enclosure = [String: String]()
    private var items = [AppcastItem]()
    private var enclosureURLs = Set<String>()
    private var invalid = false

    private init(source: UpdateSource) {
        self.source = source
    }

    static func parse(data: Data, source: UpdateSource) throws -> [AppcastItem] {
        guard !data.isEmpty, data.count <= UpdateSource.maximumBytes,
              let xml = String(data: data, encoding: .utf8), !xml.utf8.contains(0),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw UpdateError.invalidFeed }
        let delegate = SparkleAppcastParser(source: source)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), parser.parserError == nil, !delegate.invalid, delegate.linkSeen,
              delegate.stack.isEmpty, !delegate.items.isEmpty else { throw UpdateError.invalidFeed }
        return delegate.items
    }

    private func reject(_ parser: XMLParser) {
        invalid = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        // Match qualified names only after checking the prefix and refusing namespace rebinding.
        switch stack.last {
        case nil:
            guard name == "rss", attributes["version"] == "2.0", attributes["xmlns"] == nil,
                  attributes["xmlns:sparkle"] == "http://www.andymatuschak.org/xml-namespaces/sparkle"
            else { return reject(parser) }
        case "rss":
            guard name == "channel", attributes.isEmpty, !channelSeen else { return reject(parser) }
            channelSeen = true
        case "channel":
            guard ["item", "title", "link", "description", "language"].contains(name),
                  attributes.isEmpty else { return reject(parser) }
            if name == "item" {
                fields.removeAll()
                enclosure.removeAll()
            }
        case "item":
            guard !fields.keys.contains(name) else { return reject(parser) }
            if name == "enclosure" {
                let allowed = ["url", "length", "type", "sparkle:version", "sparkle:shortVersionString", "sparkle:edSignature"]
                guard attributes.keys.allSatisfy(allowed.contains) else { return reject(parser) }
                enclosure = attributes
            } else {
                guard ["title", "pubDate", "description", "sparkle:version", "sparkle:shortVersionString",
                       "sparkle:minimumSystemVersion", "sparkle:releaseNotesLink"].contains(name),
                      attributes.isEmpty else { return reject(parser) }
            }
        default:
            return reject(parser)
        }
        stack.append(name)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch stack.last {
        case nil, "rss", "channel", "item":
            guard string.allSatisfy(\.isWhitespace) else { return reject(parser) }
        default:
            text += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA bytes: Data) {
        guard let value = String(data: bytes, encoding: .utf8) else { return reject(parser) }
        self.parser(parser, foundCharacters: value)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard stack.popLast() == name else { return reject(parser) }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stack.last == "item" {
            guard name != "enclosure" || value.isEmpty else { return reject(parser) }
            if ["sparkle:version", "sparkle:shortVersionString", "sparkle:minimumSystemVersion"].contains(name),
               text != value { return reject(parser) }
            fields[name] = value
        } else if name == "item" {
            // The same download cannot represent different builds or system
            // requirements. Reject the entire feed before filtering by host OS.
            guard let item = makeItem(), let asset = item.downloadURL,
                  enclosureURLs.insert(asset.absoluteString).inserted else { return reject(parser) }
            items.append(item)
        } else if name == "link" {
            guard !linkSeen, text == source.feed.absoluteString else { return reject(parser) }
            linkSeen = true
        }
        text = ""
    }

    private func makeItem() -> AppcastItem? {
        func consistent(_ key: String) -> String? {
            if let field = fields[key], let attribute = enclosure[key], field != attribute { return nil }
            return fields[key] ?? enclosure[key]
        }
        guard let title = fields["title"], !title.isEmpty,
              let build = consistent("sparkle:version"), let version = consistent("sparkle:shortVersionString"),
              ReleaseVersion(version, build: build) != nil,
              let minimum = fields["sparkle:minimumSystemVersion"], let declared = ReleaseVersion(minimum),
              declared >= .minimumSystem,
              let asset = enclosure["url"], let length = enclosure["length"],
              length.utf8.count <= 20, let size = UInt64(length), size > 0, String(size) == length,
              hasCanonicalEncoding(enclosure["sparkle:edSignature"], bytes: 64),
              enclosure["type"] == "application/octet-stream" else { return nil }

        let base = source.releases.absoluteString
        let stem = "\(base)/download/v\(version)/TernDrive-\(version)"
        let notes = fields["sparkle:releaseNotesLink"]
        guard notes == nil || notes == "\(base)/tag/v\(version)",
              ["\(stem).dmg", "\(stem).pkg", "\(stem)-build-\(build).pkg"].contains(asset) else { return nil }

        return AppcastItem(
            title: title, version: build, shortVersionString: version,
            releaseNotesURL: notes.flatMap(URL.init(string:)), downloadURL: URL(string: asset),
            publicationDate: fields["pubDate"].flatMap(Self.parseDate), minimumSystemVersion: minimum
        )
    }

    private static func parseDate(_ value: String) -> Date? {
        if let date = try? Date(value, strategy: .iso8601) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: value)
    }
}

struct UpdateCheck: Sendable {
    let source: UpdateSource?
    let currentShort: String
    let currentBuild: String
    let system: OperatingSystemVersion
    typealias Loader = @Sendable (UpdateSource) async throws -> Data
    let load: Loader

    var hasConfiguration: Bool {
        source != nil && ReleaseVersion(currentShort, build: currentBuild) != nil &&
            ReleaseVersion(system: system) >= .minimumSystem
    }

    @concurrent
    func latest() async throws -> AppcastItem? {
        guard hasConfiguration, let source else {
            throw UpdateError.invalidConfiguration
        }
        try Task.checkCancellation()
        let data = try await load(source)
        let items = try SparkleAppcastParser.parse(data: data, source: source)
        return try AppcastItem.latestCompatible(
            in: items, currentShort: currentShort, currentBuild: currentBuild, system: system
        )
    }

    static func readBounded<Bytes: AsyncSequence>(_ bytes: Bytes) async throws -> Data where Bytes.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < UpdateSource.maximumBytes else { throw UpdateError.invalidResponse }
            data.append(byte)
        }
        return data
    }

    #if canImport(AppKit)
    static func loadFeed(_ source: UpdateSource) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: source.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (bytes, response) = try await session.bytes(for: request)
        guard source.accepts(response) else { throw UpdateError.invalidResponse }
        return try await readBounded(bytes)
    }
    #endif
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
@Observable
public final class UpdateManager: Equatable {
    public private(set) var isCheckingForUpdates = false
    public private(set) var availableUpdate: AppcastItem?
    public private(set) var statusMessage: String?
    public private(set) var lastCheckedDate: Date?
    public private(set) var isHomebrewManaged = false
    public var showUpdateAlert = false
    public var hasConfiguredUpdates: Bool { check?.hasConfiguration == true }

    private let check: UpdateCheck?
    @ObservationIgnored private var installationCheck: Task<Void, Never>?

    public nonisolated static func == (lhs: UpdateManager, rhs: UpdateManager) -> Bool { lhs === rhs }

    init(check: UpdateCheck?, isHomebrewManaged: Bool = false) {
        self.check = check
        self.isHomebrewManaged = isHomebrewManaged
    }

    #if canImport(AppKit)
    public convenience init(feedURL: URL? = nil, isFixture: Bool = false) {
        self.init(feedURL: feedURL, isFixture: isFixture, load: UpdateCheck.loadFeed)
    }
    #endif

    convenience init(feedURL: URL?, isFixture: Bool, load: @escaping UpdateCheck.Loader) {
        if isFixture {
            self.init(check: nil)
            return
        }
        self.init(configuration: Bundle.main.infoDictionary, requestedURL: feedURL,
                  system: ProcessInfo.processInfo.operatingSystemVersion, load: load)
        if hasConfiguredUpdates {
            installationCheck = Task { isHomebrewManaged = await Self.detectHomebrew() }
        }
    }

    convenience init(configuration: [String: Any]?, requestedURL: URL?,
                     system: OperatingSystemVersion, load: @escaping UpdateCheck.Loader) {
        self.init(check: UpdateCheck(
            source: UpdateSource(configuration: configuration, requestedURL: requestedURL),
            currentShort: configuration?["CFBundleShortVersionString"] as? String ?? "",
            currentBuild: configuration?["CFBundleVersion"] as? String ?? "",
            system: system,
            load: load
        ))
    }

    @concurrent
    public static func detectHomebrew() async -> Bool {
        let bundle = Bundle.main.bundlePath
        if bundle.contains("/Caskroom/terndrive/") { return true }
        let fm = FileManager.default
        return bundle == "/Applications/TernDrive.app" &&
            (fm.fileExists(atPath: "/opt/homebrew/Caskroom/terndrive") ||
             fm.fileExists(atPath: "/usr/local/Caskroom/terndrive"))
    }

    @discardableResult
    public func checkForUpdates(userInitiated: Bool = true, presentAlert: Bool = true) -> Task<Void, Never>? {
        guard userInitiated, !isCheckingForUpdates else { return nil }
        availableUpdate = nil
        showUpdateAlert = false
        guard let check else {
            statusMessage = "Update checks are disabled in fixture mode."
            return nil
        }
        isCheckingForUpdates = true
        statusMessage = "Checking for updates…"

        return Task {
            defer { isCheckingForUpdates = false }
            do {
                let latest = try await check.latest()
                await installationCheck?.value
                try Task.checkCancellation()
                availableUpdate = latest
                if let latest {
                    statusMessage = "The feed lists version \(latest.shortVersionString) (Build \(latest.version))."
                    showUpdateAlert = presentAlert
                } else {
                    statusMessage = "No newer compatible release is listed."
                }
                lastCheckedDate = Date()
            } catch UpdateError.invalidConfiguration {
                statusMessage = "The update check failed. This app has no valid update configuration."
            } catch UpdateError.invalidFeed, UpdateError.invalidVersion {
                statusMessage = "The update check failed. The release feed is invalid."
            } catch {
                statusMessage = "The update check failed. Try again later."
            }
        }
    }

    var releasePage: URL? {
        guard availableUpdate != nil, !isCheckingForUpdates else { return nil }
        return check?.source?.releases
    }

    var homebrewCommand: String? {
        guard isHomebrewManaged, releasePage != nil else { return nil }
        return "brew upgrade --cask terndrive"
    }

    #if canImport(AppKit)
    public func copyHomebrewCommand() {
        guard let homebrewCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(homebrewCommand, forType: .string)
    }

    public func openReleaseOrDownload() {
        guard let releasePage else { return }
        NSWorkspace.shared.open(releasePage)
    }
    #endif
}
