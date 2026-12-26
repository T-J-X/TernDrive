import CryptoKit
import Darwin
import Foundation
import Testing
@testable import BootMediaKit

@Test func boundedProcessReapsAndClosesParentPipeWriters() throws {
    var output=Data()
    try BootProcess.run(tool:URL(fileURLWithPath:"/usr/bin/printf"),arguments:["%s","ok"],
        control:BootJobControl(),maximumOutput:2){output.append($0)}
    #expect(output==Data("ok".utf8))
    #expect(throws:BootMediaError.malformedMedia) {
        try BootProcess.run(tool:URL(fileURLWithPath:"/usr/bin/printf"),arguments:["%s","too long"],
            control:BootJobControl(),maximumOutput:2){_ in}
    }
}

@Test func cleanupReceiptRefusesReplacementDirectoryAndSymlinks() async throws {
    let token=UUID(),parent=FileManager.default.temporaryDirectory
    let directory=parent.appendingPathComponent("terndrive-boot-"+token.uuidString)
    let moved=parent.appendingPathComponent("boot-cleanup-original-"+token.uuidString)
    guard mkdir(directory.path,0o700)==0 else {throw BootMediaError.fileIO}
    defer{try? FileManager.default.removeItem(at:directory);try? FileManager.default.removeItem(at:moved)}
    var s=stat();#expect(lstat(directory.path,&s)==0)
    let receipt=BootImageCleanupReceipt(token:token,device:UInt64(UInt32(bitPattern:s.st_dev)),inode:UInt64(s.st_ino))
    try FileManager.default.moveItem(at:directory,to:moved)
    #expect(mkdir(directory.path,0o700)==0)
    try Data("replacement user file".utf8).write(to:directory.appendingPathComponent("installer.img"))
    await #expect(throws:BootMediaError.fileIO){try await receipt.discard()}
    #expect(FileManager.default.fileExists(atPath:directory.appendingPathComponent("installer.img").path))
    try FileManager.default.removeItem(at:directory)
    try FileManager.default.moveItem(at:moved,to:directory)
    #expect(symlink("/dev/null",directory.appendingPathComponent("installer.img").path)==0)
    await #expect(throws:BootMediaError.fileIO){try await receipt.discard()}
    #expect(unlink(directory.appendingPathComponent("installer.img").path)==0)
    try Data("owned generated file".utf8).write(to:directory.appendingPathComponent("installer.img"))
    try await receipt.discard()
    #expect(!FileManager.default.fileExists(atPath:directory.path))
}

@Test func imageRangesRejectOverlapsAndNoncanonicalHashes() throws {
    let hash=String(repeating:"a",count:64)
    let descriptor=BootImageDescriptor(kind:.windowsUEFIGPT,logicalByteCount:512*1_024*1_024,
        ranges:[BootImageRange(offset:0,byteCount:512*1_024*1_024,sha256:hash),
                BootImageRange(offset:512*1_024*1_024-33*512,byteCount:33*512,sha256:hash)],sourceISOHash:hash)
    #expect(throws:BootMediaError.invalidLayout){try descriptor.validate()}
    let linux=BootImageDescriptor(kind:.linuxHybrid,logicalByteCount:512,
        ranges:[BootImageRange(offset:0,byteCount:512,sha256:hash.uppercased())],sourceISOHash:hash)
    #expect(throws:BootMediaError.invalidLayout){try linux.validate()}
}

@Test(arguments:["@local-listfile","../escape","/absolute","a//b","a/../b","a\\b","a\nb","a/b.","a/b ","a/CON.txt","a/*.efi"])
func archiveNamesCannotBecomeUnsafeOutputPaths(_ path:String) {
    #expect(throws:BootMediaError.unsafeArchivePath){try BootArchive.validatedComponents(path)}
}

@Test func archiveListingRejectsLinksDuplicatesAndParentFiles() throws {
    let entry="Path = efi/boot/bootx64.efi\nFolder = -\nSize = 10\n\n"
    #expect(try BootArchive.parseListing(entry).count==1)
    #expect(throws:BootMediaError.unsafeArchivePath){try BootArchive.parseListing(entry+entry.uppercased().replacingOccurrences(of:"PATH",with:"Path").replacingOccurrences(of:"FOLDER",with:"Folder").replacingOccurrences(of:"SIZE",with:"Size"))}
    #expect(throws:BootMediaError.malformedMedia){try BootArchive.parseListing("Path = link\nFolder = -\nSize = 1\nSymbolic Link = /etc\n\n")}
    #expect(throws:BootMediaError.unsafeArchivePath){try BootArchive.parseListing("Path = efi\nFolder = -\nSize = 1\n\n"+entry)}
}

@Test func wimImagesUseProbedArchitectureAndRejectEntityExpansion() throws {
    let xml="<WIM><IMAGE INDEX=\"1\"><NAME>Windows Fixture</NAME><WINDOWS><ARCH>9</ARCH></WINDOWS></IMAGE></WIM>"
    let values=try BootWIMXML.parse(Data(xml.utf8))
    #expect(values==[BootWindowsImage(index:1,name:"Windows Fixture",architecture:.amd64)])
    #expect(throws:BootMediaError.malformedMedia){try BootWIMXML.parse(Data("<!DOCTYPE WIM [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><WIM>&e;</WIM>".utf8))}
    #expect(throws:BootMediaError.malformedMedia){try BootWIMXML.parse(Data(xml.replacingOccurrences(of:"INDEX=\"1\"",with:"INDEX=\"999\"").utf8))}
}

@Test func sparseWindowsImageHasMirroredTablesAndRefusesAllocationInSkippedGap() throws {
    let directory=FileManager.default.temporaryDirectory.appendingPathComponent("boot-test-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer{try? FileManager.default.removeItem(at:directory)}
    let url=directory.appendingPathComponent("fixture.img")
    let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);defer{close(fd)}
    let payload=Data("owned boot image fixture".utf8),control=BootJobControl(),capacity:UInt64=512*1_024*1_024
    let files=[BootContentEntry(path:"EFI/BOOT/BOOTX64.EFI",byteCount:UInt64(payload.count),source:.bytes(payload)),
               BootContentEntry(path:"sources/a long Unicode é name.txt",byteCount:UInt64(payload.count),source:.bytes(payload))]
    let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,files:files,control:control){entry,out,offset in
        if case .bytes(let data)=entry.source {try BootIO.write(out,offset:offset,data:data)}
    }
    #expect(layout.prefixByteCount<4*1_024*1_024)
    let descriptor=BootImageDescriptor(kind:.windowsUEFIGPT,logicalByteCount:capacity,
        ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control)),
                BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:try BootIO.hash(fd,offset:layout.tailOffset,count:33*512,control:control))],sourceISOHash:String(repeating:"0",count:64))
    let readonly=try BootIO.openSource(url);defer{close(readonly)}
    try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)
    #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:fd,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)}
    #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity+512,logicalSectorSize:512)}
    let boot=try BootIO.read(fd,offset:2048*512,count:512)
    let fatSectors=boot.bootLE(36,4),dataOffset=(2048+32+2*fatSectors)*512
    let allocated=(layout.prefixByteCount-dataOffset)/(UInt64(boot[13])*512)
    var eoc=Data(count:4);eoc.bootPut(0x0fff_ffff,at:0,count:4)
    for fat:UInt64 in [0,1] {try BootIO.write(fd,offset:(2048+32+fat*fatSectors)*512+(allocated+2)*4,data:eoc)}
    #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)}
}

@Test func compactImageRejectsUnsafeDirectoryReachabilityAfterRehash() throws {
    let directory=FileManager.default.temporaryDirectory.appendingPathComponent("boot-topology-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer{try? FileManager.default.removeItem(at:directory)}
    let url=directory.appendingPathComponent("fixture.img")
    let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);defer{close(fd)}
    let payload=Data("owned bytes".utf8),control=BootJobControl(),capacity:UInt64=512*1_024*1_024
    let files=["a.txt","b.txt","folder/child.txt"].map{BootContentEntry(path:$0,byteCount:UInt64(payload.count),source:.bytes(payload))}
    let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,files:files,control:control){_,out,offset in
        try BootIO.write(out,offset:offset,data:payload)
    }
    let original=try BootIO.read(fd,offset:0,count:Int(layout.prefixByteCount))
    let boot=try BootIO.read(fd,offset:2048*512,count:512),fatSectors=boot.bootLE(36,4)
    let dataOffset=Int((2048+32+2*fatSectors)*512),clusterBytes=Int(boot[13])*512
    let allocated=(original.count-dataOffset)/clusterBytes
    let entries=stride(from:dataOffset,to:dataOffset+clusterBytes,by:32).filter{original[$0+11]==0x20}
    let dir=try #require(stride(from:dataOffset,to:dataOffset+clusterBytes,by:32).first{original[$0+11]==0x10})
    #expect(entries.count==2)
    let file=entries[0],other=entries[1]
    func pointer(_ bytes:inout Data,_ offset:Int,_ cluster:UInt64){bytes.bootPut(cluster&0xffff,at:offset+26,count:2);bytes.bootPut(cluster>>16,at:offset+20,count:2)}
    var mutations:[Data]=[]
    var bad=original;pointer(&bad,file,UInt64(allocated+2));mutations.append(bad) // free gap file
    bad=original;pointer(&bad,dir,UInt64(allocated+2));mutations.append(bad) // free gap directory
    bad=original;pointer(&bad,dir,2);mutations.append(bad) // root cycle
    bad=original;pointer(&bad,other,original.bootLE(file+26,2));mutations.append(bad) // crosslink
    bad=original;bad.bootPut(UInt64(clusterBytes+1),at:file+28,count:4);mutations.append(bad) // short chain
    bad=original;bad[file-32+13] ^= 1;mutations.append(bad) // LFN checksum
    bad=original;pointer(&bad,file,0);bad.bootPut(0,at:file+28,count:4);mutations.append(bad) // unclaimed allocation
    let readonly=try BootIO.openSource(url);defer{close(readonly)}
    for mutated in mutations {
        try BootIO.write(fd,offset:0,data:mutated)
        let descriptor=BootImageDescriptor(kind:.windowsUEFIGPT,logicalByteCount:capacity,
            ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control)),
                    BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:try BootIO.hash(fd,offset:layout.tailOffset,count:33*512,control:control))],sourceISOHash:String(repeating:"0",count:64))
        #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)}
    }
}

@Test func stageDescriptorSurvivesRenameAndCleanupRefusesChangedChild() throws {
    let token=UUID().uuidString,parent=FileManager.default.temporaryDirectory
    let original=parent.appendingPathComponent("boot-cwd-"+token),moved=parent.appendingPathComponent("boot-moved-"+token)
    try FileManager.default.createDirectory(at:original,withIntermediateDirectories:false)
    defer{try? FileManager.default.removeItem(at:original);try? FileManager.default.removeItem(at:moved)}
    let dir=open(original.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
    #expect(dir>=0);defer{close(dir)}
    let fd=openat(dir,"install.wim",O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);try BootIO.write(fd,offset:0,data:Data("original".utf8))
    let seal=try BootIO.seal(fd);close(fd)
    try FileManager.default.moveItem(at:original,to:moved)
    try FileManager.default.createDirectory(at:original,withIntermediateDirectories:false)
    var output=Data()
    try BootProcess.run(tool:URL(fileURLWithPath:"/bin/pwd"),arguments:[],workingDirectoryFD:dir,
        control:BootJobControl(),maximumOutput:4096){output.append($0)}
    let reported=String(decoding:output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
    var actual=stat(),expected=stat()
    #expect(stat(reported,&actual)==0);#expect(fstat(dir,&expected)==0)
    #expect(actual.st_dev==expected.st_dev && actual.st_ino==expected.st_ino)
    #expect(unlinkat(dir,"install.wim",0)==0)
    #expect(mkdirat(dir,"install.wim",0o700)==0)
    try Data("keep".utf8).write(to:moved.appendingPathComponent("install.wim/user-file"))
    #expect(throws:BootMediaError.sourceChanged){try BootIO.unlinkRegular(directory:dir,name:"install.wim",expected:seal)}
    #expect(FileManager.default.fileExists(atPath:moved.appendingPathComponent("install.wim/user-file").path))
}

@Test func sourceFIFOIsRejectedWithoutBlocking() throws {
    let path=FileManager.default.temporaryDirectory.appendingPathComponent("boot-fifo-"+UUID().uuidString+".iso")
    #expect(mkfifo(path.path,0o600)==0);defer{unlink(path.path)}
    #expect(throws:BootMediaError.fileIO){_ = try BootIO.openSource(path)}
}

@Test func shortAliasesCannotShadowAnotherLongFileName() throws {
    let path=FileManager.default.temporaryDirectory.appendingPathComponent("boot-alias-"+UUID().uuidString+".img")
    let fd=open(path.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);defer{close(fd);unlink(path.path)}
    let control=BootJobControl(),capacity:UInt64=512*1_024*1_024,payload=Data("payload".utf8)
    let files=["A long name.txt","T0000001"].map{BootContentEntry(path:$0,byteCount:UInt64(payload.count),source:.bytes(payload))}
    let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,files:files,control:control){_,out,offset in
        try BootIO.write(out,offset:offset,data:payload)
    }
    let readonly=try BootIO.openSource(path);defer{close(readonly)}
    func descriptor()throws->BootImageDescriptor {
        BootImageDescriptor(kind:.windowsUEFIGPT,logicalByteCount:capacity,
            ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control)),
                    BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:try BootIO.hash(fd,offset:layout.tailOffset,count:33*512,control:control))],sourceISOHash:String(repeating:"0",count:64))
    }
    try BootImageValidator.validate(fd:readonly,descriptor:descriptor(),targetByteCount:capacity,logicalSectorSize:512)
    var bytes=try BootIO.read(fd,offset:0,count:Int(layout.prefixByteCount))
    let fatSectors=bytes.bootLE(2048*512+36,4),dataOffset=Int((2048+32+2*fatSectors)*512)
    let entries=stride(from:dataOffset,to:dataOffset+4096,by:32).filter{bytes[$0+11]==0x20}
    #expect(entries.count==2)
    #expect(Data(bytes[entries[0]..<entries[0]+11]) != Data("T0000001   ".utf8))
    #expect(Data(bytes[entries[1]..<entries[1]+11]) == Data("T0000001   ".utf8))
    for (offset,alias) in zip(entries,["T0000001   ","T0000003   "]) {
        bytes.replaceSubrange(offset..<offset+11,with:alias.utf8)
        var checksum:UInt8=0
        for byte in alias.utf8 {checksum=((checksum&1)<<7)|(checksum>>1);checksum=checksum &+ byte}
        var lfn=offset-32
        while lfn>=dataOffset,bytes[lfn+11]==0x0f {bytes[lfn+13]=checksum;lfn-=32}
    }
    try BootIO.write(fd,offset:0,data:bytes)
    #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:readonly,descriptor:descriptor(),targetByteCount:capacity,logicalSectorSize:512)}
}

@Test func windowsMBRImageValidatesActiveFAT32EntryAndZeroedLBA1() throws {
    let directory=FileManager.default.temporaryDirectory.appendingPathComponent("boot-mbr-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer{try? FileManager.default.removeItem(at:directory)}
    let url=directory.appendingPathComponent("fixture-mbr.img")
    let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);defer{close(fd)}
    let payload=Data("owned mbr boot fixture".utf8),control=BootJobControl(),capacity:UInt64=512*1_024*1_024
    let files=[BootContentEntry(path:"bootmgr",byteCount:UInt64(payload.count),source:.bytes(payload)),
               BootContentEntry(path:"boot/bcd",byteCount:UInt64(payload.count),source:.bytes(payload)),
               BootContentEntry(path:"EFI/BOOT/BOOTX64.EFI",byteCount:UInt64(payload.count),source:.bytes(payload))]
    let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,scheme:.mbr,files:files,control:control){entry,out,offset in
        if case .bytes(let data)=entry.source {try BootIO.write(out,offset:offset,data:data)}
    }
    #expect(layout.tailOffset==0)
    #expect(layout.prefixByteCount<4*1_024*1_024)
    let descriptor=BootImageDescriptor(kind:.windowsMBR,logicalByteCount:capacity,
        ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control))],
        sourceISOHash:String(repeating:"0",count:64))
    let mbr=try BootIO.read(fd,offset:0,count:512)
    #expect(mbr.bootLE(440,4) != 0)
    #expect(mbr.bootLE(440,4) != 0x5445_524e)
    #expect(layout.prefixByteCount <= capacity-1_048_576)
    #expect(descriptor.expectedTrailingClearByteCount(targetBytes:capacity)==1_048_576)
    let readonly=try BootIO.openSource(url);defer{close(readonly)}
    try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)
    // Tampering LBA 1 with residual GPT signature must be rejected even if re-hashed.
    var lba1=Data(count:512);lba1.replaceSubrange(0..<8,with:"EFI PART".utf8)
    try BootIO.write(fd,offset:512,data:lba1)
    let badDescriptor=BootImageDescriptor(kind:.windowsMBR,logicalByteCount:capacity,
        ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control))],
        sourceISOHash:String(repeating:"0",count:64))
    #expect(throws:BootMediaError.invalidLayout){try BootImageValidator.validate(fd:readonly,descriptor:badDescriptor,targetByteCount:capacity,logicalSectorSize:512)}
}

@Test func extractedUEFIISOImagesValidateForGPTAndMBRAndRequireAnEFIEntry() throws {
    let capacity:UInt64=512*1_024*1_024,control=BootJobControl(),payload=Data("owned UEFI loader fixture".utf8)
    for scheme in [BootPartitionScheme.gpt,.mbr] {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("boot-iso-\(UUID().uuidString).img")
        let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
        #expect(fd>=0);defer{close(fd);unlink(url.path)}
        let files=[BootContentEntry(path:"EFI/BOOT/BOOTX64.EFI",byteCount:UInt64(payload.count),source:.bytes(payload)),
                   BootContentEntry(path:"README.TXT",byteCount:UInt64(payload.count),source:.bytes(payload))]
        let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,scheme:scheme,files:files,control:control){entry,out,offset in
            if case .bytes(let data)=entry.source {try BootIO.write(out,offset:offset,data:data)}
        }
        let ranges: [BootImageRange]
        let kind: BootImageKind
        if scheme == .gpt {
            kind = .isoFAT32GPT
            ranges=[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control)),
                    BootImageRange(offset:layout.tailOffset,byteCount:33*512,sha256:try BootIO.hash(fd,offset:layout.tailOffset,count:33*512,control:control))]
        } else {
            kind = .isoFAT32MBR
            ranges=[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control))]
        }
        let descriptor=BootImageDescriptor(kind:kind,logicalByteCount:capacity,ranges:ranges,
                                           sourceISOHash:String(repeating:"0",count:64))
        let readonly=try BootIO.openSource(url);defer{close(readonly)}
        try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)
    }

    let url=FileManager.default.temporaryDirectory.appendingPathComponent("boot-nonuefi-iso-\(UUID().uuidString).img")
    let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
    #expect(fd>=0);defer{close(fd);unlink(url.path)}
    let file=BootContentEntry(path:"README.TXT",byteCount:UInt64(payload.count),source:.bytes(payload))
    let layout=try BootFAT32Image.create(fd:fd,capacity:capacity,scheme:.mbr,files:[file],control:control){_,out,offset in
        try BootIO.write(out,offset:offset,data:payload)
    }
    let descriptor=BootImageDescriptor(kind:.isoFAT32MBR,logicalByteCount:capacity,
        ranges:[BootImageRange(offset:0,byteCount:layout.prefixByteCount,sha256:try BootIO.hash(fd,count:layout.prefixByteCount,control:control))],
        sourceISOHash:String(repeating:"0",count:64))
    let readonly=try BootIO.openSource(url);defer{close(readonly)}
    #expect(throws:BootMediaError.invalidLayout){
        try BootImageValidator.validate(fd:readonly,descriptor:descriptor,targetByteCount:capacity,logicalSectorSize:512)
    }
}

