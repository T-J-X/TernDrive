import CryptoKit
import Darwin
import Foundation
import LocalTrust
import OperationContracts

/// One frozen build-3 operation, independently reviewed in legacy-external-removal-review.md.
/// Its retained operation permanently blocks new mutation. This is not general quiescence.
actor LegacyExternalRemovalRecovery {
    static let shared = LegacyExternalRemovalRecovery()
    static let operationID = UUID(uuidString: "B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8")!
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.legacy-removal", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Explicit diagnostic only. Elevation runs fixed read-only Apple tools and SQLite.
    /// Reboot establishes loss of the old resources; the retained-record admission invariant
    /// handles a demand-launch race. A dormant launchctl snapshot is not an admission lock.
    func verify() throws {
        try verifyRebootAndDormantService()
        let sql = "SELECT (SELECT count(*) FROM operations) AS record_count, id, principal, request_id, digest, hex(record) AS record_hex FROM operations LIMIT 2;"
        let checks = #"""
        set -eu
        for p in / /Library '/Library/Application Support' '/Library/Application Support/MacNTFS' '/Library/Application Support/MacNTFS/Journal' '/Library/Application Support/MacNTFS/Journal/operations.sqlite'; do
            [ ! -L "$p" ] && [ -e "$p" ] || exit 31
            [ "$(/usr/bin/stat -f %u "$p")" = 0 ] || exit 32
            mode=$(/usr/bin/stat -f %Lp "$p")
            [ $((0$mode & 022)) -eq 0 ] || exit 33
            [ "$(/bin/ls -lde "$p" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 1 ] || exit 34
        done
        [ "$(/usr/bin/stat -f '%l:%HT' '/Library/Application Support/MacNTFS/Journal/operations.sqlite')" = '1:Regular File' ] || exit 35
        """#
        let shell = checks + "\n/usr/bin/sqlite3 -noinit -nofollow -readonly -json '/Library/Application Support/MacNTFS/Journal/operations.sqlite' " + shellQuote(sql)
        let command = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=C LC_ALL=C /bin/sh -c " + shellQuote(shell)
        let script = "do shell script " + appleScriptQuote(command) + " with administrator privileges"
        let result = try readFixed("/usr/bin/osascript", ["-e", script])
        struct Row: Decodable {
            let record_count: Int
            let id: String
            let principal: String
            let request_id: String
            let digest: String
            let record_hex: String
        }
        let rows = try JSONDecoder().decode([Row].self, from: Data(result.utf8))
        guard rows.count == 1, let row = rows.first, row.record_count == 1,
              row.id == Self.operationID.uuidString, row.principal == "501:100022",
              row.request_id == "84674755-42E0-4356-82B3-22E2ED520448",
              row.digest == "abe1a7fd167353d36e3560832eb03fdc59eb6cddcd8c461e9965afcbcc3dc97c",
              row.record_hex.count == 5866 else { throw HelperFailure.operationBusy }
        var record = Data()
        let hex = Array(row.record_hex.utf8)
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let byte = UInt8(String(decoding: hex[index...index + 1], as: UTF8.self), radix: 16) else {
                throw HelperFailure.malformedRequest
            }
            record.append(byte)
        }
        // Full raw bytes bind every plan, target, mount, timestamp and prior event, not merely
        // the current phase. A re-encoded or changed record requires a separate review.
        guard SHA256.hash(data: record).map({ String(format: "%02x", $0) }).joined()
                == "c3b5fce71c06663eeb66266198559f76fb0cfaf206bfb9df85381c1da79f0e25" else {
            throw HelperFailure.operationBusy
        }
        try verifyRebootAndDormantService()
    }

    private func verifyRebootAndDormantService() throws {
        let boot = try readFixed("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])
        let time = try readFixed("/usr/sbin/sysctl", ["-n", "kern.boottime"])
        guard boot.trimmingCharacters(in: .whitespacesAndNewlines) == "A5CAFD30-C52C-48BF-B47B-E11CEDB6FEEC",
              time.hasPrefix("{ sec = 1790464165, usec = 490844 }") else { throw HelperFailure.operationBusy }
        let executable = try protectedFile(PersonalInstallation.helperPath, limit: 128 * 1024 * 1024)
        let digest = SHA256.hash(data: executable).map { String(format: "%02x", $0) }.joined()
        guard digest == "d08955f046f9af7b122b77b03d58871f00243afb9480e181d9b50f845df3093c" else {
            throw HelperFailure.serviceUnavailable
        }
        struct Startup: Decodable { let helperSHA256: String; let epoch: UUID; let schema: Int }
        let startup = try JSONDecoder().decode(Startup.self, from: protectedFile(
            "/Library/Application Support/TernDrive/helper-startup.json", limit: 4096))
        guard startup.schema == 1, startup.helperSHA256 == digest,
              startup.epoch == UUID(uuidString: "8E008ACE-2815-44CA-9EBC-5AB645BD8C2B") else {
            throw HelperFailure.operationBusy
        }
        let service = try readFixed("/bin/launchctl", ["print", "system/personal.macntfs.helper"])
        for pattern in [#"(?m)^\s*runs = 0$"#, #"(?m)^\s*state = not running$"#,
                        #"(?m)^\s*parent bundle version = 3$"#,
                        #"(?m)^\s*last exit code = \(never exited\)$"#] {
            guard service.range(of: pattern, options: .regularExpression) != nil else { throw HelperFailure.operationBusy }
        }
        guard service.range(of: #"(?m)^\s*pid = "#, options: .regularExpression) == nil else {
            throw HelperFailure.operationBusy
        }
        let processes = try readFixed("/bin/ps", ["-axo", "comm="])
        guard !processes.split(separator: "\n").contains(where: {
            let name = $0.trimmingCharacters(in: .whitespaces)
            return ["/MacNTFSHelper", "/ntfs-3g", "/ntfs-worker-launcher", "/mount_macfuse", "/MFMount"].contains { name.hasSuffix($0) }
        }) else { throw HelperFailure.operationBusy }
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { throw HelperFailure.serviceUnavailable }
        defer { free(mounts) }
        for index in 0..<Int(count) {
            var item = mounts[index]
            let path = withUnsafeBytes(of: &item.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let fsid = "\(item.f_fsid.val.0):\(item.f_fsid.val.1)"
            guard path != "/Volumes/TernDrive", !path.hasPrefix("/Volumes/TernDrive/"),
                  !path.contains("355ea36e0c944bffade8665113f671f5"),
                  fsid != "905969687:30" else { throw HelperFailure.operationBusy }
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private func appleScriptQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func protectedFile(_ path: String, limit: Int) throws -> Data {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw HelperFailure.serviceUnavailable }
        defer { close(fd) }
        try validateMetadata(fd)
        let components = path.split(separator: "/")
        for (index, component) in components.enumerated() {
            let next = openat(fd, String(component), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
                              | (index == components.count - 1 ? 0 : O_DIRECTORY))
            guard next >= 0 else { throw HelperFailure.serviceUnavailable }
            close(fd); fd = next
            try validateMetadata(fd)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= limit else { throw HelperFailure.serviceUnavailable }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw HelperFailure.serviceUnavailable }
            guard data.count + count <= limit else { throw HelperFailure.limitExceeded }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }

    private func validateMetadata(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
              info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR else {
            throw HelperFailure.serviceUnavailable
        }
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return }
            throw HelperFailure.serviceUnavailable
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else {
            throw HelperFailure.serviceUnavailable
        }
    }

    private func readFixed(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
        process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        var data = Data()
        while let bytes = try output.fileHandleForReading.read(upToCount: 65_536), !bytes.isEmpty {
            guard data.count + bytes.count <= 16 * 1024 * 1024 else {
                process.terminate(); process.waitUntilExit(); throw HelperFailure.limitExceeded
            }
            data.append(bytes)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HelperFailure.serviceUnavailable }
        return String(decoding: data, as: UTF8.self)
    }
}
