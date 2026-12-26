import Darwin
import Foundation

/// Nonsecret receipt for one newly created private stage. It carries no source
/// URL and cannot select an arbitrary cleanup location.
public struct BootImageCleanupReceipt: Codable, Equatable, Sendable {
    public let token:UUID
    public let device:UInt64
    public let inode:UInt64

    public func discard() async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,any Error>) in
            DispatchQueue.global(qos:.utility).async {
                do {try removeOwnedStage();continuation.resume()} catch {continuation.resume(throwing:error)}
            }
        }
    }

    /// The stage is flat: no recursive pathname deletion, and no traversal of
    /// directories or symlinks inserted after creation. Every unlink is relative
    /// to the retained original directory inode, even if its name is replaced.
    fileprivate func removeOwnedStage() throws {
        guard getuid() != 0,geteuid()==getuid() else {throw BootMediaError.fileIO}
        let name="terndrive-boot-"+token.uuidString
        let parent=open(FileManager.default.temporaryDirectory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard parent>=0 else {throw BootMediaError.fileIO};defer{close(parent)}
        let fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        if fd<0,errno==ENOENT {return}
        guard fd>=0 else {throw BootMediaError.fileIO};defer{close(fd)}
        var s=stat()
        guard fstat(fd,&s)==0,s.st_uid==getuid(),s.st_mode&0o077==0,
              UInt64(UInt32(bitPattern:s.st_dev))==device,UInt64(s.st_ino)==inode else {throw BootMediaError.fileIO}
        let copy=dup(fd)
        guard copy>=0 else {throw BootMediaError.fileIO}
        guard let stream=fdopendir(copy) else {close(copy);throw BootMediaError.fileIO}
        defer{closedir(stream)}
        var files:[String]=[]
        while let entry=readdir(stream) {
            let child=withUnsafePointer(to:&entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to:CChar.self,capacity:Int(entry.pointee.d_namlen)+1) {String(cString:$0)}
            }
            if child=="." || child==".." {continue}
            let middle=child.hasPrefix("install") && child.hasSuffix(".swm") ? child.dropFirst(7).dropLast(4):nil
            let split=middle.map{$0.isEmpty || ($0.utf8.count<=2 && $0.utf8.allSatisfy{(48...57).contains($0)})} ?? false
            guard files.count<68,child=="installer.img" || child=="install.wim" || child=="install.esd" || split else {throw BootMediaError.fileIO}
            var value=stat()
            guard fstatat(fd,child,&value,AT_SYMLINK_NOFOLLOW)==0,value.st_mode&S_IFMT==S_IFREG,
                  value.st_uid==getuid(),value.st_nlink==1 else {throw BootMediaError.fileIO}
            files.append(child)
        }
        for child in files {guard unlinkat(fd,child,0)==0 else {throw BootMediaError.fileIO}}
        var final=stat()
        guard fstatat(parent,name,&final,AT_SYMLINK_NOFOLLOW)==0,final.st_dev==s.st_dev,final.st_ino==s.st_ino,
              final.st_mode&S_IFMT==S_IFDIR else {throw BootMediaError.fileIO}
        // AT_REMOVEDIR can remove only an empty directory. A concurrent name
        // replacement can never redirect deletion into its contents.
        guard unlinkat(parent,name,AT_REMOVEDIR)==0 else {throw BootMediaError.fileIO}
    }
}

/// Local source and derived-file owner. Explicitly discard only after the
/// helper has finished consuming its independent read-only descriptor.
public struct PreparedBootImage: Sendable {
    public let url:URL
    public let descriptor:BootImageDescriptor
    public let cleanupReceipt:BootImageCleanupReceipt?

    public func openReadOnly() async throws -> FileHandle {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos:.utility).async {
                do { continuation.resume(returning:FileHandle(fileDescriptor:try BootIO.openSource(url),closeOnDealloc:true)) }
                catch { continuation.resume(throwing:error) }
            }
        }
    }

    public func discard() async throws {
        try await cleanupReceipt?.discard()
    }
}

/// Runs archive parsing, hashing and image construction on its own serial I/O
/// queue. Cancellation kills only local preparation tools and never a helper
/// write. A GUI disconnect cannot cancel a committed physical operation here.
public actor BootMediaService {
    private let toolchain:BootMediaToolchain
    private let queue=DispatchQueue(label:"TernDrive.BootMedia",qos:.utility)
    private var active=false

    public init(toolchain:BootMediaToolchain) { self.toolchain=toolchain }

    public func inspect(source:URL,
                        progress:@escaping @Sendable(BootMediaProgress)->Void={_ in}) async throws -> BootMediaInspection {
        let tools=toolchain
        return try await perform { control in
            let fd=try BootIO.openSource(source);defer{close(fd)}
            let seal=try BootIO.seal(fd),count=UInt64(seal.size)
            guard count>=32_768,count<=64*1_024*1_024*1_024,count%512==0 else {throw BootMediaError.unsupportedMedia}
            progress(BootMediaProgress(phase:.inspecting))
            // Raw hybrid media is preserved verbatim. Its Unix symlinks and
            // archive names never become local paths and need no extraction.
            if try Self.isHybrid(fd:fd,bytes:count) {
                let digest=try BootIO.hash(fd,count:count,control:control) {
                    progress(BootMediaProgress(phase:.hashing,completedBytes:$0,totalBytes:count))
                }
                try BootIO.unchanged(fd,seal)
                return BootMediaInspection(sourceByteCount:count,sourceSHA256:digest,
                    volumeLabel:String(source.deletingPathExtension().lastPathComponent.prefix(128)),
                    isLinuxHybrid:true,isWindowsInstaller:false,windowsImages:[],bootArchitectures:[],
                    extractedByteCount:0,largestFileByteCount:0,requiresWIMSplit:false,fileCount:0,
                    // A raw hybrid partition map cannot attest firmware support.
                    supportsBIOSBoot:false,supportsUEFIBoot:false)
            }
            try tools.validate(control:control)
            let archive=try Self.archive(fd:fd,tools:tools,control:control)
            let files=archive.entries.filter{!$0.isDirectory}
            let byName=Dictionary(uniqueKeysWithValues:files.map{($0.path.lowercased(),$0)})
            let install=byName["sources/install.wim"] ?? byName["sources/install.esd"]
            var architectures:[BootMediaArchitecture]=[]
            for (name,architecture):(String,BootMediaArchitecture) in [("efi/boot/bootx64.efi",.amd64),("efi/boot/bootia32.efi",.x86),("efi/boot/bootaa64.efi",.arm64)] {
                if byName[name] != nil { architectures.append(architecture) }
            }
            let supportsBIOSBoot = byName["bootmgr"] != nil && byName["boot/bcd"] != nil
            let hasUEFILoader = !architectures.isEmpty
            let windowsUEFI = hasUEFILoader && byName["boot/bcd"] != nil
            let supportsUEFIBoot = windowsUEFI || (install == nil && hasUEFILoader)
            let windows=install != nil && byName["sources/boot.wim"] != nil && byName["boot/bcd"] != nil && (windowsUEFI || supportsBIOSBoot)
            let genericUEFIISO = !windows && install == nil && supportsUEFIBoot
            if windows {try Self.refuseExistingAnswers(archive.entries)}
            let images=try windows ? BootArchive.windowsImages(fd:fd,tool:tools.sevenZip,type:archive.type,entry:install!,control:control):[]
            guard windows || genericUEFIISO else {throw BootMediaError.unsupportedMedia}
            let digest=try BootIO.hash(fd,count:count,control:control) {
                progress(BootMediaProgress(phase:.hashing,completedBytes:$0,totalBytes:count))
            }
            try BootIO.unchanged(fd,seal)
            let total=files.reduce(UInt64(0)){$0+$1.byteCount}
            guard total<=128*1_024*1_024*1_024 else {throw BootMediaError.malformedMedia}
            return BootMediaInspection(sourceByteCount:count,sourceSHA256:digest,volumeLabel:source.deletingPathExtension().lastPathComponent,
                isLinuxHybrid:false,isWindowsInstaller:windows,windowsImages:images,bootArchitectures:architectures,
                extractedByteCount:total,largestFileByteCount:files.map(\.byteCount).max() ?? 0,
                requiresWIMSplit:(install?.byteCount ?? 0)>UInt32.max,fileCount:files.count,
                supportsBIOSBoot:supportsBIOSBoot,supportsUEFIBoot:supportsUEFIBoot,
                isUEFIBootableISO:genericUEFIISO)
        }
    }

    public func prepareLinux(source:URL,inspection:BootMediaInspection,
                             progress:@escaping @Sendable(BootMediaProgress)->Void={_ in}) async throws -> PreparedBootImage {
        try await perform { control in
            guard inspection.isLinuxHybrid else {throw BootMediaError.unsupportedMedia}
            let fd=try BootIO.openSource(source);defer{close(fd)}
            let seal=try BootIO.seal(fd)
            guard UInt64(seal.size)==inspection.sourceByteCount,try Self.isHybrid(fd:fd,bytes:UInt64(seal.size)),
                  try BootIO.hash(fd,count:UInt64(seal.size),control:control,progress:{
                      progress(BootMediaProgress(phase:.verifying,completedBytes:$0,totalBytes:UInt64(seal.size)))
                  })==inspection.sourceSHA256 else {throw BootMediaError.sourceChanged}
            try BootIO.unchanged(fd,seal)
            return PreparedBootImage(url:source,descriptor:BootImageDescriptor(kind:.linuxHybrid,
                logicalByteCount:inspection.sourceByteCount,ranges:[BootImageRange(offset:0,byteCount:inspection.sourceByteCount,sha256:inspection.sourceSHA256)],
                sourceISOHash:inspection.sourceSHA256),cleanupReceipt:nil)
        }
    }

    public func prepareWindows(source:URL,inspection:BootMediaInspection,targetByteCount:UInt64,
                               scheme:BootPartitionScheme = .gpt,answerFile:Data?=nil,
                               progress:@escaping @Sendable(BootMediaProgress)->Void={_ in}) async throws -> PreparedBootImage {
        let tools=toolchain
        return try await perform { control in
            guard inspection.isWindowsInstaller else {throw BootMediaError.unsupportedMedia}
            if let answerFile {
                guard !answerFile.isEmpty,answerFile.count<=256*1_024 else {throw BootMediaError.invalidAnswerFile}
            }
            try tools.validate(control:control)
            let fd=try BootIO.openSource(source);defer{close(fd)}
            let seal=try BootIO.seal(fd)
            guard UInt64(seal.size)==inspection.sourceByteCount,
                  try BootIO.hash(fd,count:UInt64(seal.size),control:control)==inspection.sourceSHA256 else {throw BootMediaError.sourceChanged}
            let archive=try Self.archive(fd:fd,tools:tools,control:control)
            try Self.refuseExistingAnswers(archive.entries)
            var files=archive.entries.filter{!$0.isDirectory}.map{BootContentEntry(path:$0.path,byteCount:$0.byteCount,source:.archive($0.path))}
            let hasUEFI = files.contains(where:{$0.path.lowercased().hasPrefix("efi/boot/boot") && $0.path.lowercased().hasSuffix(".efi")})
            let hasBIOS = files.contains(where:{$0.path.lowercased()=="bootmgr"}) && files.contains(where:{$0.path.lowercased()=="boot/bcd"})
            guard files.contains(where:{$0.path.lowercased()=="sources/boot.wim"}),
                  (scheme == .gpt ? hasUEFI : (hasBIOS || hasUEFI)) else {throw BootMediaError.sourceChanged}
            let temp=FileManager.default.temporaryDirectory
            let oversized=files.filter{$0.byteCount>UInt32.max}
            let splitBytes=oversized.reduce(UInt64(0)){$0+$1.byteCount}
            // The unsplit WIM is removed before image assembly. Budget the
            // maximum simultaneously retained files, not their lifetime sum.
            let needed=max(2*splitBytes,inspection.extractedByteCount+splitBytes)+128*1_024*1_024
            try BootIO.freeSpace(at:temp,required:needed)
            let token=UUID(),directory=temp.appendingPathComponent("terndrive-boot-"+token.uuidString,isDirectory:true)
            guard mkdir(directory.path,0o700)==0 else {throw BootMediaError.fileIO}
            let stageFD=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard stageFD>=0 else {throw BootMediaError.fileIO};defer{close(stageFD)}
            var directoryStat=stat()
            guard fstat(stageFD,&directoryStat)==0,directoryStat.st_mode&S_IFMT==S_IFDIR,
                  directoryStat.st_uid==getuid(),directoryStat.st_mode&0o777==0o700 else {throw BootMediaError.fileIO}
            let cleanup=BootImageCleanupReceipt(token:token,device:UInt64(UInt32(bitPattern:directoryStat.st_dev)),inode:UInt64(directoryStat.st_ino))
            var completed=false
            defer {if !completed {try? cleanup.removeOwnedStage()}}
            for large in oversized {
                let lowerPath = large.path.lowercased()
                guard lowerPath=="sources/install.wim" || lowerPath=="sources/install.esd" else {throw BootMediaError.fileTooLarge}
                let stagedInput = lowerPath=="sources/install.esd" ? "install.esd" : "install.wim"
                try tools.validate(control:control)
                let inputFD=openat(stageFD,stagedInput,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
                guard inputFD>=0 else {throw BootMediaError.fileIO}
                var inputSeal:BootFileSeal?
                do {
                    var offset:UInt64=0,checked:UInt64=0
                    progress(BootMediaProgress(phase:.extracting,totalBytes:large.byteCount))
                    try BootArchive.stream(fd:fd,tool:tools.sevenZip,type:archive.type,
                        entry:BootArchiveEntry(path:large.path,isDirectory:false,byteCount:large.byteCount),control:control) { data in
                        if offset>=checked {try BootIO.freeSpace(at:temp,required:64*1_024*1_024);checked=offset+32*1_024*1_024}
                        try BootIO.write(inputFD,offset:offset,data:data);offset+=UInt64(data.count)
                        progress(BootMediaProgress(phase:.extracting,completedBytes:offset,totalBytes:large.byteCount))
                    }
                    inputSeal=try BootIO.seal(inputFD);close(inputFD)
                } catch {close(inputFD);throw error}
                progress(BootMediaProgress(phase:.splittingWIM))
                if stagedInput == "install.esd" {
                    try BootProcess.run(tool:tools.wimlib,arguments:["export","install.esd","all","install.wim","--compress=LZX","--check"],
                                        workingDirectoryFD:stageFD,control:control,maximumOutput:4*1_024*1_024) {_ in}
                    guard let esdSeal = inputSeal else {throw BootMediaError.fileIO}
                    try BootIO.unlinkRegular(directory:stageFD,name:"install.esd",expected:esdSeal)
                    let exportedFD=openat(stageFD,"install.wim",O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
                    guard exportedFD>=0 else {throw BootMediaError.fileIO}
                    inputSeal = try? BootIO.seal(exportedFD); close(exportedFD)
                }
                try BootProcess.run(tool:tools.wimlib,arguments:["split","install.wim","install.swm","3800","--check"],workingDirectoryFD:stageFD,
                                    control:control,maximumOutput:4*1_024*1_024) {_ in}
                files.removeAll{$0.path==large.path}
                let split=try BootIO.names(directory:stageFD).filter{$0.hasSuffix(".swm")}
                    .map{directory.appendingPathComponent($0)}.sorted{$0.lastPathComponent<$1.lastPathComponent}
                guard !split.isEmpty,split.count<=64,split.contains(where:{$0.lastPathComponent=="install.swm"}) else {throw BootMediaError.processFailed}
                for url in split {
                    let partFD=openat(stageFD,url.lastPathComponent,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
                    guard partFD>=0 else {throw BootMediaError.fileIO};defer{close(partFD)}
                    let partSeal=try BootIO.seal(partFD)
                    guard partSeal.size>0,UInt64(partSeal.size)<=UInt32.max else {throw BootMediaError.fileTooLarge}
                    files.append(BootContentEntry(path:"sources/"+url.lastPathComponent,byteCount:UInt64(partSeal.size),source:.file(url,partSeal)))
                }
                guard let inputSeal else {throw BootMediaError.fileIO}
                try BootIO.unlinkRegular(directory:stageFD,name:"install.wim",expected:inputSeal)
            }
            if let answerFile {
                guard !files.contains(where:{$0.path.lowercased()=="autounattend.xml"}) else {throw BootMediaError.invalidAnswerFile}
                files.append(BootContentEntry(path:"Autounattend.xml",byteCount:UInt64(answerFile.count),source:.bytes(answerFile)))
            }
            let image=directory.appendingPathComponent("installer.img")
            let imageFD=openat(stageFD,"installer.img",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard imageFD>=0 else {throw BootMediaError.fileIO};defer{close(imageFD)}
            progress(BootMediaProgress(phase:.assembling,totalBytes:inspection.extractedByteCount))
            var written:UInt64=0
            var checkedFreeAt:UInt64=0
            let layout=try BootFAT32Image.create(fd:imageFD,capacity:targetByteCount,scheme:scheme,files:files,control:control) { entry,destination,position in
                try control.check()
                var consumed:UInt64=0
                func consume(_ data:Data)throws {
                    guard UInt64(data.count)<=entry.byteCount-consumed else {throw BootMediaError.malformedMedia}
                    if written>=checkedFreeAt {try BootIO.freeSpace(at:temp,required:64*1_024*1_024);checkedFreeAt=written+32*1_024*1_024}
                    try BootIO.write(destination,offset:position+consumed,data:data)
                    consumed+=UInt64(data.count);written+=UInt64(data.count)
                    progress(BootMediaProgress(phase:.assembling,completedBytes:written,totalBytes:inspection.extractedByteCount))
                }
                switch entry.source {
                case .archive(let path):
                    try BootArchive.stream(fd:fd,tool:tools.sevenZip,type:archive.type,
                        entry:BootArchiveEntry(path:path,isDirectory:false,byteCount:entry.byteCount),control:control,consume:consume)
                case .file(let url,let expected):
                    let part=openat(stageFD,url.lastPathComponent,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
                    guard part>=0 else {throw BootMediaError.fileIO};defer{close(part)}
                    let original=try BootIO.seal(part)
                    guard original==expected,UInt64(original.size)==entry.byteCount else {throw BootMediaError.sourceChanged}
                    while consumed<entry.byteCount {
                        try control.check()
                        try consume(BootIO.read(part,offset:consumed,count:Int(min(4*1_024*1_024,entry.byteCount-consumed))))
                    }
                    try BootIO.unchanged(part,original)
                case .bytes(let data):try consume(data)
                }
                guard consumed==entry.byteCount else {throw BootMediaError.fileIO}
            }
            try BootIO.unchanged(fd,seal)
            let descriptor:BootImageDescriptor
            switch scheme {
            case .gpt:
                progress(BootMediaProgress(phase:.verifying,totalBytes:layout.prefixByteCount+33*512))
                let prefixHash=try BootIO.hash(imageFD,count:layout.prefixByteCount,control:control)
                let tailHash=try BootIO.hash(imageFD,offset:layout.tailOffset,count:33*512,control:control)
                descriptor=BootImageDescriptor(kind:.windowsUEFIGPT,logicalByteCount:targetByteCount,
                    ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:prefixHash),
                            BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:tailHash)],sourceISOHash:inspection.sourceSHA256)
            case .mbr:
                progress(BootMediaProgress(phase:.verifying,totalBytes:layout.prefixByteCount))
                let prefixHash=try BootIO.hash(imageFD,count:layout.prefixByteCount,control:control)
                descriptor=BootImageDescriptor(kind:.windowsMBR,logicalByteCount:targetByteCount,
                    ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:prefixHash)],sourceISOHash:inspection.sourceSHA256)
            }
            try descriptor.validate()
            for entry in files {if case .file(let url,let seal)=entry.source {
                try BootIO.unlinkRegular(directory:stageFD,name:url.lastPathComponent,expected:seal)
            }}
            var finalDirectory=stat()
            guard lstat(directory.path,&finalDirectory)==0,finalDirectory.st_dev==directoryStat.st_dev,
                  finalDirectory.st_ino==directoryStat.st_ino,finalDirectory.st_mode&S_IFMT==S_IFDIR else {throw BootMediaError.sourceChanged}
            completed=true
            return PreparedBootImage(url:image,descriptor:descriptor,cleanupReceipt:cleanup)
        }
    }

    /// Extracts a non-hybrid UEFI ISO into a reviewed FAT32 partition image.
    /// BIOS boot is not claimed because an ISO's El Torito boot image is not
    /// reproduced by copying its ordinary files into a FAT32 filesystem.
    public func prepareUEFIISO(source:URL,inspection:BootMediaInspection,targetByteCount:UInt64,
                               scheme:BootPartitionScheme = .gpt,
                               progress:@escaping @Sendable(BootMediaProgress)->Void={_ in}) async throws -> PreparedBootImage {
        let tools=toolchain
        return try await perform { control in
            guard inspection.isUEFIBootableISO,inspection.supportsUEFIBoot else {throw BootMediaError.unsupportedMedia}
            try tools.validate(control:control)
            let fd=try BootIO.openSource(source);defer{close(fd)}
            let seal=try BootIO.seal(fd)
            guard UInt64(seal.size)==inspection.sourceByteCount,
                  try BootIO.hash(fd,count:UInt64(seal.size),control:control)==inspection.sourceSHA256 else {throw BootMediaError.sourceChanged}
            let archive=try Self.archive(fd:fd,tools:tools,control:control)
            let entries=archive.entries.filter{!$0.isDirectory}
            let names=Set(entries.map{$0.path.lowercased()})
            guard ["efi/boot/bootx64.efi","efi/boot/bootia32.efi","efi/boot/bootaa64.efi"].contains(where:names.contains),
                  !entries.contains(where:{$0.path.lowercased().split(separator:"/").last == "autounattend.xml" ||
                                           $0.path.lowercased().split(separator:"/").last == "unattend.xml"}) else {
                throw BootMediaError.sourceChanged
            }
            guard entries.allSatisfy({$0.byteCount<=UInt32.max}) else {throw BootMediaError.fileTooLarge}
            let total=entries.reduce(UInt64(0)){$0+$1.byteCount}
            guard total==inspection.extractedByteCount,total<=128*1_024*1_024*1_024 else {throw BootMediaError.sourceChanged}
            let temp=FileManager.default.temporaryDirectory
            try BootIO.freeSpace(at:temp,required:total+128*1_024*1_024)
            let token=UUID(),directory=temp.appendingPathComponent("terndrive-boot-"+token.uuidString,isDirectory:true)
            guard mkdir(directory.path,0o700)==0 else {throw BootMediaError.fileIO}
            let stageFD=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard stageFD>=0 else {throw BootMediaError.fileIO};defer{close(stageFD)}
            var directoryStat=stat()
            guard fstat(stageFD,&directoryStat)==0,directoryStat.st_mode&S_IFMT==S_IFDIR,
                  directoryStat.st_uid==getuid(),directoryStat.st_mode&0o777==0o700 else {throw BootMediaError.fileIO}
            let cleanup=BootImageCleanupReceipt(token:token,device:UInt64(UInt32(bitPattern:directoryStat.st_dev)),inode:UInt64(directoryStat.st_ino))
            var completed=false
            defer{if !completed {try? cleanup.removeOwnedStage()}}
            let image=directory.appendingPathComponent("installer.img")
            let imageFD=openat(stageFD,"installer.img",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard imageFD>=0 else {throw BootMediaError.fileIO};defer{close(imageFD)}
            let files=entries.map{BootContentEntry(path:$0.path,byteCount:$0.byteCount,source:.archive($0.path))}
            var written:UInt64=0,checkedFreeAt:UInt64=0
            progress(BootMediaProgress(phase:.assembling,totalBytes:total))
            let layout=try BootFAT32Image.create(fd:imageFD,capacity:targetByteCount,scheme:scheme,files:files,control:control) { entry,destination,position in
                var consumed:UInt64=0
                try BootArchive.stream(fd:fd,tool:tools.sevenZip,type:archive.type,
                    entry:BootArchiveEntry(path:entry.path,isDirectory:false,byteCount:entry.byteCount),control:control) { data in
                    guard UInt64(data.count)<=entry.byteCount-consumed else {throw BootMediaError.malformedMedia}
                    if written>=checkedFreeAt {try BootIO.freeSpace(at:temp,required:64*1_024*1_024);checkedFreeAt=written+32*1_024*1_024}
                    try BootIO.write(destination,offset:position+consumed,data:data)
                    consumed+=UInt64(data.count);written+=UInt64(data.count)
                    progress(BootMediaProgress(phase:.assembling,completedBytes:written,totalBytes:total))
                }
                guard consumed==entry.byteCount else {throw BootMediaError.fileIO}
            }
            guard written==total else {throw BootMediaError.fileIO}
            try BootIO.unchanged(fd,seal)
            let kind:BootImageKind=scheme == .gpt ? .isoFAT32GPT:.isoFAT32MBR
            var ranges:[BootImageRange]
            if scheme == .gpt {
                progress(BootMediaProgress(phase:.verifying,totalBytes:layout.prefixByteCount+33*512))
                ranges=[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(imageFD,count:layout.prefixByteCount,control:control)),
                        BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:try BootIO.hash(imageFD,offset:layout.tailOffset,count:33*512,control:control))]
            } else {
                progress(BootMediaProgress(phase:.verifying,totalBytes:layout.prefixByteCount))
                ranges=[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(imageFD,count:layout.prefixByteCount,control:control))]
            }
            let descriptor=BootImageDescriptor(kind:kind,logicalByteCount:targetByteCount,ranges:ranges,sourceISOHash:inspection.sourceSHA256)
            try descriptor.validate()
            var finalDirectory=stat()
            guard lstat(directory.path,&finalDirectory)==0,finalDirectory.st_dev==directoryStat.st_dev,
                  finalDirectory.st_ino==directoryStat.st_ino,finalDirectory.st_mode&S_IFMT==S_IFDIR else {throw BootMediaError.sourceChanged}
            completed=true
            return PreparedBootImage(url:image,descriptor:descriptor,cleanupReceipt:cleanup)
        }
    }

    private func perform<T:Sendable>(_ operation:@escaping @Sendable(BootJobControl)throws->T) async throws -> T {
        guard getuid() != 0,geteuid()==getuid(),getegid()==getgid() else {throw BootMediaError.unavailableTool}
        guard !active else {throw BootMediaError.busy};active=true;defer{active=false}
        let control=BootJobControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {do {try control.check();continuation.resume(returning:try operation(control))}
                    catch {continuation.resume(throwing:error)}}
            }
        } onCancel:{control.cancel()}
    }

    private static func archive(fd:Int32,tools:BootMediaToolchain,control:BootJobControl) throws -> (type:String,entries:[BootArchiveEntry]) {
        do {return ("Udf",try BootArchive.listing(fd:fd,tool:tools.sevenZip,type:"Udf",control:control))}
        catch BootMediaError.processFailed {return ("Iso",try BootArchive.listing(fd:fd,tool:tools.sevenZip,type:"Iso",control:control))}
    }

    private static func refuseExistingAnswers(_ entries:[BootArchiveEntry]) throws {
        guard !entries.contains(where:{ entry in
            let name=entry.path.split(separator:"/").last?.lowercased()
            return name=="autounattend.xml" || name=="unattend.xml"
        }) else {throw BootMediaError.invalidAnswerFile}
    }

    /// Conservative hybrid disk-image admission: partition entries are bounded
    /// inside the source, and a genuine ISO9660 primary descriptor is present.
    static func isHybrid(fd:Int32,bytes:UInt64) throws -> Bool {
        let mbr=try BootIO.read(fd,offset:0,count:512)
        guard mbr[510]==0x55,mbr[511]==0xaa,mbr.prefix(440).contains(where:{$0 != 0}) else{return false}
        var used=false
        for offset in stride(from:446,to:510,by:16) where mbr[offset+4] != 0 {
            let start=mbr.bootLE(offset+8,4),count=mbr.bootLE(offset+12,4)
            guard count>0,start<bytes/512,count<=bytes/512-start,
                  [UInt8(0),0x80].contains(mbr[offset]),![UInt8(5),0x0f,0x85].contains(mbr[offset+4]) else{return false}
            used=true
        }
        guard used,bytes>=17*2048 else{return false}
        do {
            let observed = try ISO9660Parser.inspect(fd: fd)
            return observed.isIsohybrid && observed.totalBytes == bytes
        } catch ISO9660Parser.ISOParserError.readFailed {
            throw BootMediaError.fileIO
        } catch is ISO9660Parser.ISOParserError {
            // This is not a supported verbatim hybrid. UDF archive inspection
            // can still qualify an independently validated Windows image.
            return false
        }
    }
}
