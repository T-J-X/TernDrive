import CryptoKit
import Darwin
import Foundation
import Synchronization

/// User-context tools. These paths never cross the privileged helper interface.
public struct BootMediaToolchain: Sendable {
    /// Reviewed, signed local1 boot-media toolchain pins.
    public static let reviewedCandidate = BootMediaToolchain(
        sevenZip: URL(fileURLWithPath: "/Library/Application Support/TernDrive/Providers/boot-media-local1/bin/7zz"),
        wimlib: URL(fileURLWithPath: "/Library/Application Support/TernDrive/Providers/boot-media-local1/bin/wimlib-imagex"),
        sevenZipSHA256: "0b059d73ae90801205fa4b26b63eb6a250856258f61017f0e50e71cd3a4b280f",
        wimlibSHA256: "77eb18d272e97b2d206e6f59f786aefdf1b5b941d7cf973bd6c0fb915c9784a2",
        wimlibLibrarySHA256: "803ff2f44f978a86b62d151bbc0e1dc853cfadd600832ab226cee1c9bb07d5a9",
        requiresProtectedInstallation: true
    )

    /// Enabled only when the complete reviewed tool payload has been frozen,
    /// installed and its signed hashes recorded. There is no PATH fallback.
    public static var installedQualified: BootMediaToolchain? {
        (try? reviewedCandidate.validate(control: BootJobControl())) != nil ? reviewedCandidate : nil
    }

    public let sevenZip: URL
    public let wimlib: URL
    public let sevenZipSHA256: String
    public let wimlibSHA256: String
    public let wimlibLibrarySHA256: String
    public let requiresProtectedInstallation: Bool
    public var wimlibLibrary:URL {wimlib.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/libwim.15.dylib")}

    public init(sevenZip: URL, wimlib: URL, sevenZipSHA256: String, wimlibSHA256: String,
                wimlibLibrarySHA256:String,requiresProtectedInstallation:Bool=true) {
        self.sevenZip = sevenZip; self.wimlib = wimlib
        self.sevenZipSHA256 = sevenZipSHA256; self.wimlibSHA256 = wimlibSHA256
        self.wimlibLibrarySHA256=wimlibLibrarySHA256;self.requiresProtectedInstallation=requiresProtectedInstallation
    }

    func validate(control:BootJobControl) throws {
        if requiresProtectedInstallation {
            let base="/Library/Application Support/TernDrive/Providers/boot-media-local1/"
            guard sevenZip.path==base+"bin/7zz",wimlib.path==base+"bin/wimlib-imagex" else {throw BootMediaError.unavailableTool}
        }
        try BootIO.trustedTool(sevenZip,hash:sevenZipSHA256,control:control,protected:requiresProtectedInstallation)
        // Both payload dependencies are checked even when this operation will
        // only inspect an ISO. Readiness describes the complete local provider.
        try BootIO.trustedTool(wimlib,hash:wimlibSHA256,control:control,protected:requiresProtectedInstallation)
        try BootIO.trustedTool(wimlibLibrary,hash:wimlibLibrarySHA256,control:control,protected:requiresProtectedInstallation,executable:false)
    }
}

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
        modifiedSeconds=s.st_mtimespec.tv_sec; modifiedNanos=s.st_mtimespec.tv_nsec
        changedSeconds=s.st_ctimespec.tv_sec; changedNanos=s.st_ctimespec.tv_nsec
    }
}

enum BootIO {
    static func unlinkRegular(directory:Int32,name:String,expected:BootFileSeal) throws {
        guard !name.isEmpty,!name.utf8.contains(0),!name.utf8.contains(47),name != ".",name != ".." else {throw BootMediaError.fileIO}
        var value=stat()
        guard fstatat(directory,name,&value,AT_SYMLINK_NOFOLLOW)==0,value.st_mode&S_IFMT==S_IFREG,
              value.st_uid==getuid(),value.st_nlink==1,BootFileSeal(value)==expected else {throw BootMediaError.sourceChanged}
        guard unlinkat(directory,name,0)==0 else {throw BootMediaError.fileIO}
    }
    static func names(directory:Int32) throws -> [String] {
        let copy=dup(directory)
        guard copy>=0 else {throw BootMediaError.fileIO}
        guard let stream=fdopendir(copy) else {close(copy);throw BootMediaError.fileIO}
        defer{closedir(stream)}
        var names:[String]=[]
        while true {
            errno=0
            guard let item=readdir(stream) else {
                guard errno==0 else {throw BootMediaError.fileIO};break
            }
            let name=withUnsafePointer(to:&item.pointee.d_name) {p in
                p.withMemoryRebound(to:CChar.self,capacity:Int(item.pointee.d_namlen)+1){String(cString:$0)}
            }
            if name=="." || name==".." {continue}
            guard names.count<68 else {throw BootMediaError.fileIO};names.append(name)
        }
        return names
    }
    static func openSource(_ url: URL) throws -> Int32 {
        var before = stat()
        guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.utf8.contains(0),
              url.query == nil, url.fragment == nil, lstat(url.path, &before) == 0,
              before.st_mode & S_IFMT == S_IFREG else { throw BootMediaError.fileIO }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BootMediaError.fileIO }
        do {
            guard try seal(fd) == BootFileSeal(before) else { throw BootMediaError.sourceChanged }
            return fd
        } catch { close(fd); throw error }
    }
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
        var done=0
        try data.withUnsafeBytes { b in
            while done<data.count {
                let n=pwrite(fd,b.baseAddress!.advanced(by:done),data.count-done,off_t(offset)+off_t(done))
                if n<0 && errno==EINTR { continue }
                guard n>0 else { throw BootMediaError.fileIO }; done+=n
            }
        }
    }
    static func hash(_ fd: Int32, offset: UInt64=0, count: UInt64,
                     control: BootJobControl, progress: ((UInt64)->Void)?=nil) throws -> String {
        var hasher=SHA256(), done:UInt64=0
        while done<count {
            try control.check()
            let bytes=try read(fd,offset:offset+done,count:Int(min(4*1_024*1_024,count-done)))
            hasher.update(data:bytes); done+=UInt64(bytes.count); progress?(done)
        }
        return hasher.finalize().map { String(format:"%02x",$0) }.joined()
    }
    static func trustedTool(_ url: URL, hash: String, control: BootJobControl,protected:Bool,executable:Bool=true) throws {
        guard hash.utf8.count==64,hash.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else {throw BootMediaError.unavailableTool}
        let fd=try protected ? openProtected(url,executable:executable):openSource(url); defer { close(fd) }
        let initial=try seal(fd)
        guard initial.size>0, initial.size<64*1_024*1_024,
              try self.hash(fd,count:UInt64(initial.size),control:control)==hash else {
            throw BootMediaError.unavailableTool
        }
        try unchanged(fd,initial)
    }
    private static func openProtected(_ url:URL,executable:Bool) throws -> Int32 {
        guard url.isFileURL else {throw BootMediaError.unavailableTool}
        let components=url.path.split(separator:"/").map(String.init)
        var current=open("/",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard current>=0 else {throw BootMediaError.unavailableTool}
        do {
            for (index,component) in components.enumerated() {
                guard component != ".",component != ".." else {throw BootMediaError.unavailableTool}
                let last=index==components.count-1
                let next=openat(current,component,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|(last ? 0:O_DIRECTORY))
                guard next>=0 else {throw BootMediaError.unavailableTool}
                close(current);current=next
                var s=stat()
                guard fstat(current,&s)==0,s.st_uid==0,s.st_mode&0o022==0,s.st_mode&0o6000==0,
                      !last || (s.st_mode&S_IFMT==S_IFREG && (!executable || s.st_mode&0o111 != 0)) else {
                    throw BootMediaError.unavailableTool
                }
                if let acl=acl_get_fd_np(current,ACL_TYPE_EXTENDED) {
                    defer{acl_free(UnsafeMutableRawPointer(acl))}
                    var entry:acl_entry_t?,result=acl_get_entry(acl,Int32(ACL_FIRST_ENTRY.rawValue),&entry)
                    while result==0 {
                        guard let active=entry else {throw BootMediaError.unavailableTool}
                        var tag=ACL_UNDEFINED_TAG
                        guard acl_get_tag_type(active,&tag)==0,tag==ACL_EXTENDED_DENY else {throw BootMediaError.unavailableTool}
                        result=acl_get_entry(acl,Int32(ACL_NEXT_ENTRY.rawValue),&entry)
                    }
                    guard result == -1 else {throw BootMediaError.unavailableTool}
                } else if errno != ENOENT {throw BootMediaError.unavailableTool}
            }
            return current
        } catch {close(current);throw error}
    }
    static func freeSpace(at url: URL, required: UInt64) throws {
        var s=statfs()
        guard statfs(url.path,&s)==0 else { throw BootMediaError.fileIO }
        let free=UInt64(s.f_bavail)*UInt64(s.f_bsize)
        guard free>=8*1_024*1_024*1_024, required<=free-8*1_024*1_024*1_024 else {
            throw BootMediaError.insufficientSpace
        }
    }
}

/// Bounded direct spawn on the caller's dedicated I/O queue. Only readonly
/// source fd3, fixed environment and captured stdout/stderr reach the child.
enum BootProcess {
    static func run(tool: URL, arguments: [String], sourceFD: Int32?=nil,workingDirectoryFD:Int32?=nil,
                    control: BootJobControl, maximumOutput: UInt64,
                    consume: (Data)throws->Void) throws {
        guard getuid() != 0,geteuid()==getuid(),getegid()==getgid() else {throw BootMediaError.unavailableTool}
        var output:[Int32]=[-1,-1], errors:[Int32]=[-1,-1]
        guard pipe(&output)==0 else { throw BootMediaError.fileIO }
        guard pipe(&errors)==0 else { close(output[0]); close(output[1]); throw BootMediaError.fileIO }
        defer { for fd in output+errors where fd>=0 { close(fd) } }
        var stdoutSource=fcntl(output[1],F_DUPFD_CLOEXEC,10)
        var stderrSource=fcntl(errors[1],F_DUPFD_CLOEXEC,10)
        let sourceCopy=sourceFD.map { fcntl($0,F_DUPFD_CLOEXEC,10) } ?? -1
        let directoryCopy=workingDirectoryFD.map {fcntl($0,F_DUPFD_CLOEXEC,10)} ?? -1
        defer { for fd in [stdoutSource,stderrSource,sourceCopy,directoryCopy] where fd>=0 { close(fd) } }
        guard stdoutSource>=0,stderrSource>=0,(sourceFD==nil || sourceCopy>=0),
              workingDirectoryFD==nil || directoryCopy>=0 else { throw BootMediaError.fileIO }
        var actions:posix_spawn_file_actions_t?, attr:posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions)==0 else { throw BootMediaError.fileIO }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attr)==0 else { throw BootMediaError.fileIO }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawnattr_setflags(&attr,Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))==0,
              posix_spawn_file_actions_addopen(&actions,0,"/dev/null",O_RDONLY,0)==0,
              posix_spawn_file_actions_adddup2(&actions,stdoutSource,1)==0,
              posix_spawn_file_actions_adddup2(&actions,stderrSource,2)==0 else { throw BootMediaError.fileIO }
        if sourceCopy>=0, posix_spawn_file_actions_adddup2(&actions,sourceCopy,3) != 0 { throw BootMediaError.fileIO }
        if directoryCopy>=0,posix_spawn_file_actions_addfchdir(&actions,directoryCopy) != 0 {throw BootMediaError.fileIO}
        let strings=([tool.path]+arguments).map { value in value.withCString { strdup($0) } }
        let environment:[UnsafeMutablePointer<CChar>?]=["PATH=/usr/bin:/bin","LC_ALL=C","LANG=C","HOME=/var/empty"].map { value in
            value.withCString { strdup($0) }
        }
        defer { for p in strings+environment { free(p) } }
        var argv=strings+[nil], env=environment+[nil], pid:pid_t=0
        try control.check()
        guard posix_spawn(&pid,tool.path,&actions,&attr,&argv,&env)==0 else { throw BootMediaError.processFailed }
        close(output[1]); output[1] = -1; close(errors[1]); errors[1] = -1
        close(stdoutSource);stdoutSource = -1;close(stderrSource);stderrSource = -1
        _=fcntl(output[0],F_SETFL,O_NONBLOCK); _=fcntl(errors[0],F_SETFL,O_NONBLOCK)
        var outputEOF=false, errorEOF=false, reaped=false, status:Int32=0, bytes:UInt64=0
        var failure:(any Error)?, killed=false,reapedAt:Date?
        let started=Date()
        while !reaped || !outputEOF || !errorEOF {
            if failure==nil {
                do { try control.check() } catch { failure=error }
                if Date().timeIntervalSince(started)>3_600 { failure=BootMediaError.processFailed }
            }
            if failure != nil && !killed && !reaped { _=kill(pid,SIGKILL); killed=true }
            for channel in 0..<2 {
                if channel==0 ? outputEOF : errorEOF { continue }
                let fd=channel==0 ? output[0]:errors[0]
                for _ in 0..<16 {
                    var chunk=[UInt8](repeating:0,count:65_536)
                    let n=Darwin.read(fd,&chunk,chunk.count)
                    if n==0 { if channel==0 {outputEOF=true} else {errorEOF=true}; break }
                    if n<0 {
                        if errno==EINTR {continue}
                        if errno != EAGAIN && errno != EWOULDBLOCK { failure=BootMediaError.fileIO }
                        break
                    }
                    if channel==0 && failure==nil {
                        if UInt64(n)>maximumOutput-bytes { failure=BootMediaError.malformedMedia }
                        else {
                            bytes+=UInt64(n)
                            do { try consume(Data(chunk.prefix(n))) } catch { failure=error }
                        }
                    }
                }
            }
            if !reaped {
                let result=waitpid(pid,&status,WNOHANG)
                if result==pid { reaped=true;reapedAt=Date() }
                else if result<0 && errno != EINTR { reaped=true; failure=BootMediaError.processFailed }
            }
            if let reapedAt,Date().timeIntervalSince(reapedAt)>5,(!outputEOF || !errorEOF) {
                failure=BootMediaError.processFailed;break
            }
            if !reaped || !outputEOF || !errorEOF {
                var polls=[pollfd(fd:output[0],events:Int16(POLLIN),revents:0),pollfd(fd:errors[0],events:Int16(POLLIN),revents:0)]
                _=poll(&polls,2,20)
            }
        }
        if let failure { throw failure }
        guard status==0 else { throw BootMediaError.processFailed }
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
