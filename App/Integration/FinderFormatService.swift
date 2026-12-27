import AppKit
import Darwin
import DiskDomain

/// Finder's service only captures advisory selection evidence and opens the app's existing review flow.
@MainActor
final class FinderFormatService: NSObject {
    private let receive: @MainActor (Result<FinderVolumeRequest, FinderVolumeSelectionFailure>) -> Void
    private var pendingRequest: UUID?
    private var deliveredTimeout = false
    private var timeoutTask: Task<Void, Never>?
    private var stopped = false

    init(receive: @escaping @MainActor (Result<FinderVolumeRequest, FinderVolumeSelectionFailure>) -> Void) {
        self.receive = receive
    }

    @objc(reviewNTFSFormat:userData:error:)
    func reviewNTFSFormat(_ pasteboard: NSPasteboard, userData: String?,
                          error serviceError: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard !stopped, pendingRequest == nil else {
            serviceError.pointee = FinderVolumeSelectionFailure.busy.localizedDescription as NSString
            return
        }
        // Never retain the Services error pointer beyond this synchronous call.
        let path: String
        do {
            guard userData == nil || userData == "", let items = pasteboard.pasteboardItems, items.count == 1,
                  let item = items.first else { throw FinderVolumeSelectionFailure.selectOneVolume }
            guard let value = item.string(forType: .fileURL), value.utf8.count <= 8192,
                  let url = URL(string: value, encodingInvalidCharacters: false) else {
                throw FinderVolumeSelectionFailure.invalidURL
            }
            path = try FinderVolumeSelectionPolicy.candidatePath(from: [url])
        } catch let failure as FinderVolumeSelectionFailure {
            serviceError.pointee = failure.localizedDescription as NSString
            receive(.failure(failure))
            return
        } catch {
            serviceError.pointee = FinderVolumeSelectionFailure.invalidURL.localizedDescription as NSString
            receive(.failure(.invalidURL))
            return
        }
        let identifier = UUID()
        pendingRequest = identifier
        deliveredTimeout = false
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, !stopped, pendingRequest == identifier else { return }
            deliveredTimeout = true
            receive(.failure(.timedOut))
            // An OS call cannot be safely interrupted. Keep admission closed until this one worker returns.
        }
        FinderVolumeInspection.capture(path: path) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, !stopped, pendingRequest == identifier else { return }
                timeoutTask?.cancel()
                timeoutTask = nil
                pendingRequest = nil
                if !deliveredTimeout { receive(result) }
            }
        }
    }

    /// Invalidates pending UI delivery; no worker ever owns a writable handle or disk operation.
    func stop() {
        stopped = true
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingRequest = nil
    }
}

private enum FinderVolumeInspection {
    private static let queue = DispatchQueue(label: "TernDrive.FinderVolumeInspection", qos: .userInitiated)

    static func capture(path: String,
                        completion: @escaping @Sendable (Result<FinderVolumeRequest, FinderVolumeSelectionFailure>) -> Void) {
        queue.async {
            do { completion(.success(try inspect(path: path))) }
            catch let failure as FinderVolumeSelectionFailure { completion(.failure(failure)) }
            catch { completion(.failure(.unavailable)) }
        }
    }

    private static func inspect(path: String) throws -> FinderVolumeRequest {
        let before = try mountedVolume(at: path)
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var descriptor = open("/", flags)
        guard descriptor >= 0 else { throw FinderVolumeSelectionFailure.unavailable }
        defer { close(descriptor) }
        for component in path.unicodeScalars.split(separator: "/") {
            let next = openat(descriptor, String(component), flags)
            guard next >= 0 else { throw FinderVolumeSelectionFailure.redirectedPath }
            close(descriptor)
            descriptor = next
        }
        var mounted = statfs()
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
              fstatfs(descriptor, &mounted) == 0 else { throw FinderVolumeSelectionFailure.unavailable }
        var resolvedPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &resolvedPath) == 0,
              let end = resolvedPath.firstIndex(of: 0),
              resolvedPath[..<end].map({ UInt8(bitPattern: $0) }).elementsEqual(path.utf8) else {
            throw FinderVolumeSelectionFailure.redirectedPath
        }
        let after = try mountedVolume(at: path)
        let descriptorMount = observation(mounted)
        guard before == after, after == descriptorMount else { throw FinderVolumeSelectionFailure.notMountedVolume }
        return FinderVolumeRequest(mountPath: path, filesystemID: after.filesystemID)
    }

    private struct MountObservation: Equatable {
        // Equality across the two observations and the descriptor must be
        // byte-exact, even when Swift considers two strings equivalent.
        let path: [UInt8]
        let filesystemID: String
        let source: [UInt8]
        let owner: UInt32
        let flags: UInt32
    }

    private static func observation(_ value: statfs) -> MountObservation {
        var value = value
        return MountObservation(
            path: withUnsafeBytes(of: &value.f_mntonname) { Array($0.prefix { $0 != 0 }) },
            filesystemID: "\(value.f_fsid.val.0):\(value.f_fsid.val.1)",
            source: withUnsafeBytes(of: &value.f_mntfromname) { Array($0.prefix { $0 != 0 }) },
            owner: value.f_owner, flags: value.f_flags)
    }

    private static func mountedVolume(at path: String) throws -> MountObservation {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard let pointer else { throw FinderVolumeSelectionFailure.unavailable }
        defer { free(pointer) }
        guard count > 0, count <= 4096 else { throw FinderVolumeSelectionFailure.unavailable }
        let matches = UnsafeBufferPointer(start: pointer, count: Int(count)).map(observation).filter {
            String(validating: $0.path, as: UTF8.self) == path
        }
        guard matches.count == 1, let match = matches.first, match.path.elementsEqual(path.utf8),
              match.flags & UInt32(MNT_LOCAL) != 0 else {
            throw FinderVolumeSelectionFailure.notMountedVolume
        }
        return match
    }
}
