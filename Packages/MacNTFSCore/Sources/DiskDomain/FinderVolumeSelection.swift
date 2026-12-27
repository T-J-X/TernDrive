import Foundation

/// Local file URL syntax only. Callers still validate components, mount identity and access.
public enum LocalFileURLSyntax {
    public enum Failure: Error, Equatable { case invalidURL, invalidPath }

    public static func absolutePath(of url: URL, allowingLocalhost: Bool = false) throws(Failure) -> String {
        guard url.baseURL == nil, url.isFileURL, let scheme = url.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw .invalidURL }
        // Decoded host/user/query fields and integer ports can be nil for malformed values.
        // Accept only a literal local prefix and the encoded path, with no other URL fields.
        let encoded = components.percentEncodedPath
        let raw = url.absoluteString
        guard raw == "\(scheme):\(encoded)" || raw == "\(scheme)://\(encoded)" ||
              (allowingLocalhost && raw == "\(scheme)://localhost\(encoded)") else { throw .invalidURL }
        guard !encoded.lowercased().contains("%2f"), let path = encoded.removingPercentEncoding,
              !path.utf8.contains(0), path.unicodeScalars.first == "/",
              !path.unicodeScalars.starts(with: ["/", "/"]) else { throw .invalidPath }
        return path
    }
}

/// Short-lived Finder selection evidence. It is never a disk identity or permission to erase.
public struct FinderVolumeRequest: Sendable, Equatable {
    public let mountPath: String
    public let filesystemID: String
    public let capturedAt: Date

    public init(mountPath: String, filesystemID: String, capturedAt: Date = Date()) {
        self.mountPath = mountPath
        self.filesystemID = filesystemID
        self.capturedAt = capturedAt
    }
}

/// The selected volume and its eligible whole-device ancestor, both from the helper's current catalog.
public struct FinderVolumeSelection: Sendable, Equatable {
    public let volume: DiskSnapshot
    public let physicalDevice: DiskSnapshot
}

/// Bounded reasons why a Finder selection cannot enter the app's format review.
public enum FinderVolumeSelectionFailure: Error, Sendable, Equatable, LocalizedError {
    case selectOneVolume, invalidURL, invalidPath, notMountedVolume, redirectedPath
    case staleRequest, staleCatalog, ambiguousVolume, ineligibleDevice, unavailable, busy, timedOut

    public var errorDescription: String? {
        switch self {
        case .selectOneVolume: "Select exactly one mounted drive in Finder."
        case .invalidURL, .invalidPath: "Select a local drive mounted in /Volumes."
        case .notMountedVolume: "Select the drive itself, rather than a file or folder inside it. The drive must still be mounted."
        case .redirectedPath: "This selection is an alias, a symbolic link, or a path that changed. Select the mounted drive itself."
        case .staleRequest: "The Finder selection expired. Select the drive again."
        case .staleCatalog: "Current drive protection information is unavailable. Refresh the device list and try again."
        case .ambiguousVolume: "The selected drive could not be identified unambiguously. Refresh the device list and try again."
        case .ineligibleDevice: "The selected volume is on a protected or unsupported device. It cannot be formatted here."
        case .unavailable: "The selected drive could not be inspected. Check that it is still connected."
        case .busy: "TernDrive is still inspecting a Finder selection. Wait for that inspection to finish."
        case .timedOut: "The selected drive did not respond. No format review was started."
        }
    }
}

/// Resolves Finder evidence into helper-issued identities without preparing or committing an operation.
public enum FinderVolumeSelectionPolicy {
    public static let maximumAge: TimeInterval = 30

    /// Checks URL syntax without following aliases, resolving symbolic links, or touching the filesystem.
    public static func candidatePath(from urls: [URL]) throws(FinderVolumeSelectionFailure) -> String {
        guard urls.count == 1, let url = urls.first else { throw .selectOneVolume }
        var path: String
        do { path = try LocalFileURLSyntax.absolutePath(of: url, allowingLocalhost: true) }
        catch { throw error == .invalidURL ? .invalidURL : .invalidPath }
        if path.hasSuffix("/") { path.removeLast() }
        guard validMountPath(path) else { throw .invalidPath }
        return path
    }

    /// Requires a newly refreshed authoritative catalog; the returned ancestor still needs explicit scope review.
    public static func select(_ request: FinderVolumeRequest, in catalog: CatalogSnapshot,
                              now: Date = Date()) throws(FinderVolumeSelectionFailure) -> FinderVolumeSelection {
        guard validMountPath(request.mountPath), MountObservationSyntax.validFilesystemID(request.filesystemID)
        else { throw .invalidPath }
        let age = now.timeIntervalSince(request.capturedAt)
        guard age.isFinite, age >= 0, age <= maximumAge else { throw .staleRequest }
        let catalogAge = now.timeIntervalSince(catalog.observedAt)
        guard catalog.observationsCurrent, catalog.protectionComplete,
              catalog.observedAt >= request.capturedAt, catalogAge.isFinite, catalogAge >= 0,
              catalogAge <= maximumAge, catalog.disks.count <= 4096 else { throw .staleCatalog }
        // Count canonically equivalent names as ambiguous, then require the exact observed bytes.
        let pathMatches = catalog.disks.filter { $0.volume?.mount?.mountPath == request.mountPath }
        guard pathMatches.count <= 1 else { throw .ambiguousVolume }
        guard let volume = pathMatches.first, let mount = volume.volume?.mount,
              mount.mountPath.utf8.elementsEqual(request.mountPath.utf8),
              mount.filesystemID == request.filesystemID else { throw .notMountedVolume }
        guard catalog.disks.count(where: { $0.volume?.mount?.filesystemID == request.filesystemID }) == 1,
              mount.disk == volume.identity, mount.generation > 0 else { throw .ambiguousVolume }
        let volumeDecision = EligibilityPolicy.evaluate(target: volume.identity, in: catalog)
        guard volumeDecision.isEligible, let physicalID = volumeDecision.physicalDiskID,
              let physical = catalog.disk(id: physicalID),
              EligibilityPolicy.evaluate(target: physical.identity, scope: .wholeDisk, in: catalog).isEligible else {
            throw .ineligibleDevice
        }
        return FinderVolumeSelection(volume: volume, physicalDevice: physical)
    }

    private static func validMountPath(_ path: String) -> Bool {
        // A combining mark at the start of the name can join the final slash into one Character.
        path.utf8.starts(with: "/Volumes/".utf8) && MountObservationSyntax.validAbsolutePath(path)
    }
}

extension MountIdentity {
    /// A syntactically complete observation grants no authority to access the volume.
    public func hasValidObservationSyntax(allowingRoot: Bool = false) -> Bool {
        generation > 0 && MountObservationSyntax.validFilesystemID(filesystemID) &&
            ((allowingRoot && mountPath == "/") || MountObservationSyntax.validAbsolutePath(mountPath))
    }
}

/// Catalog mount facts are checked as values only. No path traversal or filesystem access.
enum MountObservationSyntax {
    static func validAbsolutePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count < 1024,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let components = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return components.count >= 2 && components.count <= 64 && components.first == "" &&
            components.dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
    }

    static func validFilesystemID(_ value: String) -> Bool {
        guard value.utf8.count <= 23 else { return false }
        let components = value.split(separator: ":", omittingEmptySubsequences: false)
        guard components.count == 2, let first = Int32(components[0]), let second = Int32(components[1]),
              first != 0 || second != 0 else { return false }
        return value == "\(first):\(second)"
    }
}
