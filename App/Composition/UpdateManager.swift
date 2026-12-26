import Foundation
import Observation
import AppKit

public struct AppcastItem: Sendable, Equatable {
    public let title: String
    public let version: String
    public let shortVersionString: String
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
        remoteShort: String,
        remoteBuild: String,
        currentShort: String,
        currentBuild: String
    ) -> Bool {
        let remoteComponents = remoteShort.split(separator: ".").compactMap { Int($0) }
        let currentComponents = currentShort.split(separator: ".").compactMap { Int($0) }

        let count = max(remoteComponents.count, currentComponents.count)
        for i in 0..<count {
            let remote = i < remoteComponents.count ? remoteComponents[i] : 0
            let current = i < currentComponents.count ? currentComponents[i] : 0
            if remote > current { return true }
            if remote < current { return false }
        }

        // If short versions are identical, compare integer build numbers if possible.
        if let rBuild = Int(remoteBuild), let cBuild = Int(currentBuild) {
            return rBuild > cBuild
        }
        return remoteBuild.compare(currentBuild, options: .numeric) == .orderedDescending
    }
}

final class SparkleAppcastParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    private var currentElement = ""
    private var currentTitle = ""
    private var currentReleaseNotes = ""
    private var currentPubDate = ""
    private var currentEnclosureURL = ""
    private var currentEnclosureVersion = ""
    private var currentEnclosureShortVersion = ""
    private var currentMinSysVersion = ""

    private(set) var items: [AppcastItem] = []
    private var insideItem = false

    func parse(data: Data) -> [AppcastItem] {
        items.removeAll()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String : String] = [:]
    ) {
        currentElement = elementName
        if elementName == "item" {
            insideItem = true
            currentTitle = ""
            currentReleaseNotes = ""
            currentPubDate = ""
            currentEnclosureURL = ""
            currentEnclosureVersion = ""
            currentEnclosureShortVersion = ""
            currentMinSysVersion = ""
        } else if insideItem && elementName == "enclosure" {
            currentEnclosureURL = attributeDict["url"] ?? ""
            if let attrVer = attributeDict["sparkle:version"], !attrVer.isEmpty {
                currentEnclosureVersion = attrVer
            }
            if let attrShort = attributeDict["sparkle:shortVersionString"], !attrShort.isEmpty {
                currentEnclosureShortVersion = attrShort
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        switch currentElement {
        case "title":
            currentTitle += string
        case "sparkle:releaseNotesLink":
            currentReleaseNotes += string
        case "pubDate":
            currentPubDate += string
        case "sparkle:version":
            if currentEnclosureVersion.isEmpty {
                currentEnclosureVersion += string
            }
        case "sparkle:shortVersionString":
            if currentEnclosureShortVersion.isEmpty {
                currentEnclosureShortVersion += string
            }
        case "sparkle:minimumSystemVersion":
            currentMinSysVersion += string
        default:
            break
        }
    }

    private func parseDate(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: .iso8601) {
            return date
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "item" {
            insideItem = false
            let pubDateStr = currentPubDate.trimmingCharacters(in: .whitespacesAndNewlines)
            let date = parseDate(pubDateStr)
            let item = AppcastItem(
                title: currentTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                version: currentEnclosureVersion.trimmingCharacters(in: .whitespacesAndNewlines),
                shortVersionString: currentEnclosureShortVersion.trimmingCharacters(in: .whitespacesAndNewlines),
                releaseNotesURL: URL(string: currentReleaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)),
                downloadURL: URL(string: currentEnclosureURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                publicationDate: date,
                minimumSystemVersion: currentMinSysVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : currentMinSysVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            items.append(item)
        }
    }
}

@MainActor
@Observable
public final class UpdateManager: Equatable {
    public private(set) var isCheckingForUpdates = false
    public private(set) var availableUpdate: AppcastItem?
    public private(set) var statusMessage: String?
    public private(set) var lastCheckedDate: Date?
    public private(set) var isHomebrewManaged: Bool = false
    public var showUpdateAlert = false

    private let feedURL: URL
    private let isFixture: Bool

    public nonisolated static func == (lhs: UpdateManager, rhs: UpdateManager) -> Bool { lhs === rhs }

    public init(
        feedURL: URL? = nil,
        isFixture: Bool = false
    ) {
        self.isFixture = isFixture
        if let feedURL {
            self.feedURL = feedURL
        } else if let plistFeed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
                  let parsed = URL(string: plistFeed) {
            self.feedURL = parsed
        } else {
            self.feedURL = URL(string: "https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml")!
        }
        self.isHomebrewManaged = Self.detectHomebrew()
    }

    public static func detectHomebrew() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: "/opt/homebrew/Caskroom/terndrive") ||
           fm.fileExists(atPath: "/usr/local/Caskroom/terndrive") {
            return true
        }
        let bundle = Bundle.main.bundlePath
        if bundle.contains("/Caskroom/terndrive") {
            return true
        }
        return false
    }

    public func checkForUpdates(userInitiated: Bool = true) {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        statusMessage = "Checking for updates…"

        Task {
            if isFixture {
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.isCheckingForUpdates = false
                self.statusMessage = "TernDrive is up to date."
                self.lastCheckedDate = Date()
                return
            }

            let currentShort = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
            let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "8"

            do {
                var request = URLRequest(url: self.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                request.setValue("TernDrive/\(currentShort) (Macintosh; Apple Silicon)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw NSError(domain: "TernDriveUpdateError", code: http.statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "Server returned status code \(http.statusCode)"
                    ])
                }

                let parser = SparkleAppcastParser()
                let items = parser.parse(data: data)

                if let latest = items.first(where: {
                    AppcastItem.isNewer(
                        remoteShort: $0.shortVersionString,
                        remoteBuild: $0.version,
                        currentShort: currentShort,
                        currentBuild: currentBuild
                    )
                }) {
                    self.availableUpdate = latest
                    self.statusMessage = "Version \(latest.shortVersionString) (Build \(latest.version)) is available."
                    if userInitiated {
                        self.showUpdateAlert = true
                    }
                } else {
                    self.availableUpdate = nil
                    self.statusMessage = "TernDrive is up to date."
                }
                self.lastCheckedDate = Date()
            } catch {
                self.statusMessage = "Update check failed: \(error.localizedDescription)"
            }
            self.isCheckingForUpdates = false
        }
    }

    public func copyHomebrewCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew upgrade --cask terndrive", forType: .string)
    }

    public func openReleaseOrDownload() {
        if let download = availableUpdate?.downloadURL {
            NSWorkspace.shared.open(download)
        } else if let release = availableUpdate?.releaseNotesURL {
            NSWorkspace.shared.open(release)
        } else {
            NSWorkspace.shared.open(URL(string: "https://github.com/terry/TernDrive/releases")!)
        }
    }
}
