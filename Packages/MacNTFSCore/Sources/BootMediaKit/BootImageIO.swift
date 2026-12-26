#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Synchronization

final class BootJobControl: Sendable {
    private let cancelled = Mutex(false)
    func cancel() { cancelled.withLock { $0 = true } }
    func check() throws { if cancelled.withLock({ $0 }) { throw BootMediaError.cancelled } }
}

struct BootFileSeal: Equatable, Sendable {
    let device: dev_t, inode: ino_t, size: off_t, mode: mode_t, owner: uid_t
    let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
    init(_ s: stat) {
        device=s.st_dev; inode=s.st_ino; size=s.st_size; mode=s.st_mode; owner=s.st_uid
        #if os(Linux)
        modifiedSeconds=s.st_mtim.tv_sec; modifiedNanos=s.st_mtim.tv_nsec
        changedSeconds=s.st_ctim.tv_sec; changedNanos=s.st_ctim.tv_nsec
        #else
        modifiedSeconds=s.st_mtimespec.tv_sec; modifiedNanos=s.st_mtimespec.tv_nsec
        changedSeconds=s.st_ctimespec.tv_sec; changedNanos=s.st_ctimespec.tv_nsec
        #endif
    }
}

/// Descriptor-only I/O shared by the image builder and read-only layout checks.
/// The toolchain, subprocess and digest boundaries remain in the macOS target.
enum BootIO {
    static func seal(_ fd: Int32) throws -> BootFileSeal {
        var s=stat()
        guard fstat(fd,&s)==0, s.st_mode&S_IFMT==S_IFREG, s.st_size>=0,
              s.st_size<=2*1_024*1_024*1_024*1_024 else { throw BootMediaError.fileIO }
        return BootFileSeal(s)
    }
    static func unchanged(_ fd: Int32, _ original: BootFileSeal) throws {
        guard try seal(fd)==original else { throw BootMediaError.sourceChanged }
    }
    static func read(_ fd: Int32, offset: UInt64, count: Int) throws -> Data {
        guard count>=0, offset<=UInt64(Int64.max), UInt64(count)<=UInt64(Int64.max)-offset else {
            throw BootMediaError.fileIO
        }
        var bytes=Data(count:count), done=0
        try bytes.withUnsafeMutableBytes { buffer in
            while done<count {
                let n=pread(fd,buffer.baseAddress!.advanced(by:done),count-done,off_t(offset)+off_t(done))
                if n<0 && errno==EINTR { continue }
                guard n>0 else { throw BootMediaError.fileIO }; done+=n
            }
        }
        return bytes
    }
    static func write(_ fd: Int32, offset: UInt64, data: Data) throws {
        guard offset <= UInt64(Int64.max), UInt64(data.count) <= UInt64(Int64.max) - offset else {
            throw BootMediaError.fileIO
        }
        var done=0
        try data.withUnsafeBytes { b in
            while done<data.count {
                let n=pwrite(fd,b.baseAddress!.advanced(by:done),data.count-done,off_t(offset)+off_t(done))
                if n<0 && errno==EINTR { continue }
                guard n>0 else { throw BootMediaError.fileIO }; done+=n
            }
        }
    }
}

extension Data {
    func bootLE(_ at: Int, _ count: Int) -> UInt64 {
        var value:UInt64=0
        for i in 0..<count { value |= UInt64(self[at+i]) << (8*i) }
        return value
    }
    mutating func bootPut(_ value: UInt64, at: Int, count: Int) {
        for i in 0..<count { self[at+i]=UInt8(truncatingIfNeeded:value >> (8*i)) }
    }
}
