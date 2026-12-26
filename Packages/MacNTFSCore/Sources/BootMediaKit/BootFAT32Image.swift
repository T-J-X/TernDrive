#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

struct BootContentEntry: Sendable {
    enum Source: Sendable { case archive(String), file(URL,BootFileSeal), bytes(Data) }
    let path: String
    let byteCount: UInt64
    let source: Source
}

/// Creates a fresh FAT32 volume, not an editor for existing filesystems.
/// Allocations are contiguous and packed at the beginning; the only other
/// written extent is the backup GPT. The helper verifies this property itself.
enum BootFAT32Image {
    private final class Node {
        let name:String, parent:Int, entry:BootContentEntry?
        var children:[Int]=[], alias:[UInt8]=[], first:UInt32=0, clusters:UInt32=0
        init(name:String,parent:Int,entry:BootContentEntry?) { self.name=name;self.parent=parent;self.entry=entry }
    }
    struct Layout { let prefixByteCount:UInt64; let tailOffset:UInt64 }

    static func create(fd:Int32, capacity:UInt64, scheme:BootPartitionScheme = .gpt, files:[BootContentEntry], control:BootJobControl,
                       writeContent:(BootContentEntry,Int32,UInt64)throws->Void) throws -> Layout {
        // This writer may only initialize a new, private staging file.
        var file = stat()
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, flags & O_ACCMODE == O_RDWR, flags & O_APPEND == 0,
              fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
              file.st_uid == getuid(), file.st_mode & 0o077 == 0, file.st_size == 0 else {
            throw BootMediaError.invalidLayout
        }
        guard capacity>=512*1_024*1_024, capacity<=2*1_024*1_024*1_024*1_024,
              capacity%512==0, files.count<=20_000 else { throw BootMediaError.invalidLayout }
        var payload:UInt64=0
        for file in files {
            guard file.byteCount<=capacity-payload else {throw BootMediaError.invalidLayout}
            payload+=file.byteCount
        }
        let sectors=capacity/512, start:UInt64=2048
        let availablePartitionSectors=sectors-start-(scheme == .gpt ? 33:0)
        let partitionSectors=min(availablePartitionSectors,UInt64(UInt32.max))
        guard partitionSectors>0 else { throw BootMediaError.invalidLayout }
        let spc:UInt64=capacity<=32*1_024*1_024*1_024 ? 8 : (capacity<=256*1_024*1_024*1_024 ? 32:64)
        var fatSectors:UInt64=1
        for _ in 0..<32 {
            let clusters=(partitionSectors-32-2*fatSectors)/spc
            let needed=((clusters+2)*4+511)/512
            if needed<=fatSectors { break }
            fatSectors=needed
        }
        let totalClusters=(partitionSectors-32-2*fatSectors)/spc
        guard totalClusters>=65_525,totalClusters<0x0fff_fff5,fatSectors*512<512*1_024*1_024 else {
            throw BootMediaError.invalidLayout
        }
        let clusterBytes=spc*512, dataOffset=(start+32+2*fatSectors)*512
        var nodes=[Node(name:"",parent:0,entry:nil)], paths:[String:Int]=["":0]
        for file in files.sorted(by:{$0.path<$1.path}) {
            let components=try BootArchive.validatedComponents(file.path)
            guard file.byteCount<=UInt32.max else { throw BootMediaError.fileTooLarge }
            var parent=0, path=""
            for (index,component) in components.enumerated() {
                path += (path.isEmpty ? "":"/")+component.lowercased()
                let isFile=index==components.count-1
                if let existing=paths[path] {
                    guard !isFile,nodes[existing].entry==nil else { throw BootMediaError.unsafeArchivePath }
                    parent=existing
                } else {
                    let node=Node(name:component,parent:parent,entry:isFile ? file:nil)
                    guard nodes.count<30_000 else {throw BootMediaError.invalidLayout}
                    nodes.append(node); let new=nodes.count-1
                    nodes[parent].children.append(new); paths[path]=new; parent=new
                }
            }
        }
        for node in nodes where node.entry==nil {
            var aliases=Set<String>()
            let reserved=Set(node.children.compactMap{canonicalAlias(nodes[$0].name)})
            for (position,child) in node.children.enumerated() {
                let own=canonicalAlias(nodes[child].name)
                var alias=own ?? String(format:"T%07d",position+1)+"   "
                var ordinal=position+1
                while aliases.contains(alias) || (reserved.contains(alias) && alias != own) {
                    ordinal+=1;alias=String(format:"T%07d",ordinal)+"   "
                }
                aliases.insert(alias);nodes[child].alias=Array(alias.utf8)
            }
        }

        var next:UInt64=2
        for node in nodes where node.entry==nil {
            let entries=node.children.reduce(node===nodes[0] ? 1:2) { result,child in
                result+1+(nodes[child].name.utf16.count+12)/13
            }+1
            node.clusters=UInt32((UInt64(entries)*32+clusterBytes-1)/clusterBytes)
            node.first=UInt32(next);next+=UInt64(node.clusters)
        }
        for node in nodes {
            if let file=node.entry {
                node.clusters=UInt32((file.byteCount+clusterBytes-1)/clusterBytes)
                node.first=file.byteCount==0 ? 0:UInt32(next);next+=UInt64(node.clusters)
            }
        }
        guard next-2<=totalClusters else { throw BootMediaError.invalidLayout }
        let prefix=dataOffset+(next-2)*clusterBytes
        // MBR plans clear this one-MiB suffix after writing the verified prefix,
        // which removes a stale backup GPT without reserving GPT sectors in the
        // FAT32 partition itself.
        let tail=scheme == .gpt ? (sectors-33)*512 : capacity-1_048_576
        guard prefix<=tail else { throw BootMediaError.invalidLayout }
        guard ftruncate(fd,off_t(capacity))==0 else { throw BootMediaError.fileIO }
        var fat=Data(count:Int(fatSectors*512))
        fat.bootPut(0x0fff_fff8,at:0,count:4);fat.bootPut(0x0fff_ffff,at:4,count:4)
        for node in nodes where node.clusters>0 {
            for c in 0..<node.clusters {
                fat.bootPut(UInt64(c+1==node.clusters ? 0x0fff_ffff:node.first+c+1),at:Int(node.first+c)*4,count:4)
            }
        }
        try BootIO.write(fd,offset:(start+32)*512,data:fat)
        try BootIO.write(fd,offset:(start+32+fatSectors)*512,data:fat)
        var boot=Data(count:512)
        boot.replaceSubrange(0..<11,with:Data([0xeb,0x58,0x90])+Data("TERNDRV ".utf8))
        boot.bootPut(512,at:11,count:2);boot[13]=UInt8(spc);boot.bootPut(32,at:14,count:2);boot[16]=2
        boot[21]=0xf8;boot.bootPut(63,at:24,count:2);boot.bootPut(255,at:26,count:2)
        boot.bootPut(start,at:28,count:4);boot.bootPut(partitionSectors,at:32,count:4)
        boot.bootPut(fatSectors,at:36,count:4);boot.bootPut(2,at:44,count:4)
        boot.bootPut(1,at:48,count:2);boot.bootPut(6,at:50,count:2)
        boot[64]=0x80;boot[66]=0x29;boot.bootPut(0x5445524e,at:67,count:4)
        boot.replaceSubrange(71..<82,with:Data("TERNDRIVE  ".utf8))
        boot.replaceSubrange(82..<90,with:Data("FAT32   ".utf8))
        boot[510]=0x55;boot[511]=0xaa
        var info=Data(count:512)
        info.bootPut(0x41615252,at:0,count:4);info.bootPut(0x61417272,at:484,count:4)
        info.bootPut(totalClusters-(next-2),at:488,count:4);info.bootPut(next,at:492,count:4)
        info.bootPut(0xaa550000,at:508,count:4)
        for sector:UInt64 in [0,6] { try BootIO.write(fd,offset:(start+sector)*512,data:boot) }
        for sector:UInt64 in [1,7] { try BootIO.write(fd,offset:(start+sector)*512,data:info) }
        for (index,node) in nodes.enumerated() where node.entry==nil {
            var directory=Data()
            if index==0 {
                var label=Data(count:32);label.replaceSubrange(0..<11,with:Data("TERNDRIVE  ".utf8));label[11]=8
                directory.append(label)
            } else {
                directory.append(shortEntry(alias:Array(".          ".utf8),directory:true,cluster:node.first,size:0))
                directory.append(shortEntry(alias:Array("..         ".utf8),directory:true,
                    cluster:node.parent==0 ? 0:nodes[node.parent].first,size:0))
            }
            for child in node.children {
                let value=nodes[child]
                directory.append(longEntries(name:value.name,alias:value.alias))
                directory.append(shortEntry(alias:value.alias,directory:value.entry==nil,cluster:value.first,size:value.entry?.byteCount ?? 0))
            }
            directory.append(Data(count:Int(UInt64(node.clusters)*clusterBytes)-directory.count))
            try BootIO.write(fd,offset:dataOffset+UInt64(node.first-2)*clusterBytes,data:directory)
        }
        for node in nodes {
            try control.check()
            if let file=node.entry,file.byteCount>0 {
                try writeContent(file,fd,dataOffset+UInt64(node.first-2)*clusterBytes)
            }
        }
        switch scheme {
        case .gpt:
            var protective=Data(count:512)
            protective[446+1]=0;protective[446+2]=2;protective[446+4]=0xee
            protective[446+5]=0xff;protective[446+6]=0xff;protective[446+7]=0xff
            protective.bootPut(1,at:446+8,count:4);protective.bootPut(min(sectors-1,UInt64(UInt32.max)),at:446+12,count:4)
            protective[510]=0x55;protective[511]=0xaa
            var table=Data(count:128*128)
            // Windows installer media uses a mountable Microsoft Basic Data FAT32
            // partition. An ESP boots WinPE but is hidden from its media discovery.
            table.replaceSubrange(0..<16,with:Data([0xa2,0xa0,0xd0,0xeb,0xe5,0xb9,0x33,0x44,0x87,0xc0,0x68,0xb6,0xb7,0x26,0x99,0xc7]))
            table.replaceSubrange(16..<32,with:guid())
            table.bootPut(start,at:32,count:8);table.bootPut(sectors-34,at:40,count:8)
            for (i,c) in "TernDrive UEFI".utf16.enumerated() { table.bootPut(UInt64(c),at:56+i*2,count:2) }
            let diskGUID=guid(), tableCRC=crc32(table)
            func header(current:UInt64,backup:UInt64,tableLBA:UInt64)->Data {
                var h=Data(count:512);h.replaceSubrange(0..<8,with:Data("EFI PART".utf8))
                h.bootPut(0x10000,at:8,count:4);h.bootPut(92,at:12,count:4)
                h.bootPut(current,at:24,count:8);h.bootPut(backup,at:32,count:8)
                h.bootPut(34,at:40,count:8);h.bootPut(sectors-34,at:48,count:8)
                h.replaceSubrange(56..<72,with:diskGUID);h.bootPut(tableLBA,at:72,count:8)
                h.bootPut(128,at:80,count:4);h.bootPut(128,at:84,count:4);h.bootPut(UInt64(tableCRC),at:88,count:4)
                h.bootPut(UInt64(crc32(Data(h.prefix(92)))),at:16,count:4);return h
            }
            try BootIO.write(fd,offset:0,data:protective)
            try BootIO.write(fd,offset:512,data:header(current:1,backup:sectors-1,tableLBA:2))
            try BootIO.write(fd,offset:1024,data:table)
            try BootIO.write(fd,offset:tail,data:table)
            try BootIO.write(fd,offset:capacity-512,data:header(current:sectors-1,backup:1,tableLBA:sectors-33))
            guard fsync(fd)==0 else { throw BootMediaError.fileIO }
            return Layout(prefixByteCount:prefix,tailOffset:tail)
        case .mbr:
            var mbr=Data(count:512)
            let signature=UInt32.random(in:1...UInt32.max)
            mbr.bootPut(UInt64(signature),at:440,count:4)
            mbr[446]=0x80
            mbr[446+1]=0xfe;mbr[446+2]=0xff;mbr[446+3]=0xff
            mbr[446+4]=0x0c
            mbr[446+5]=0xfe;mbr[446+6]=0xff;mbr[446+7]=0xff
            mbr.bootPut(start,at:446+8,count:4)
            mbr.bootPut(partitionSectors,at:446+12,count:4)
            mbr[510]=0x55;mbr[511]=0xaa
            try BootIO.write(fd,offset:0,data:mbr)
            try BootIO.write(fd,offset:512,data:Data(count:512))
            guard fsync(fd)==0 else { throw BootMediaError.fileIO }
            return Layout(prefixByteCount:prefix,tailOffset:0)
        }
    }

    static func canonicalAlias(_ name:String)->String? {
        let parts=name.split(separator:".",omittingEmptySubsequences:false)
        let base=String(parts.first ?? "").uppercased(),ext=parts.count==2 ? String(parts[1]).uppercased():""
        let allowed=Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$~!#%&-{}()@'`".utf8)
        guard parts.count<=2,!base.isEmpty,base.utf8.count<=8,ext.utf8.count<=3,
              (base+ext).utf8.allSatisfy({allowed.contains($0)}) else {return nil}
        return base.padding(toLength:8,withPad:" ",startingAt:0)+ext.padding(toLength:3,withPad:" ",startingAt:0)
    }
    private static func shortEntry(alias:[UInt8],directory:Bool,cluster:UInt32,size:UInt64)->Data {
        var d=Data(count:32);d.replaceSubrange(0..<11,with:alias);d[11]=directory ? 0x10:0x20
        d.bootPut(UInt64(cluster>>16),at:20,count:2);d.bootPut(UInt64(cluster&0xffff),at:26,count:2)
        d.bootPut(size,at:28,count:4)
        // A valid fixed FAT timestamp: 2026-01-01, midnight.
        d.bootPut(UInt64((2026-1980)<<9|1<<5|1),at:16,count:2)
        d.bootPut(UInt64((2026-1980)<<9|1<<5|1),at:24,count:2)
        return d
    }
    private static func longEntries(name:String,alias:[UInt8])->Data {
        let units=Array(name.utf16), count=(units.count+12)/13
        var sum:UInt8=0
        for byte in alias { sum=((sum&1)<<7)|(sum>>1);sum=sum &+ byte }
        var all=Data()
        for ordinal in stride(from:count,through:1,by:-1) {
            var entry=Data(repeating:0xff,count:32)
            entry[0]=UInt8(ordinal)|(ordinal==count ? 0x40:0);entry[11]=0x0f;entry[12]=0;entry[13]=sum
            entry.bootPut(0,at:26,count:2)
            for (i,offset) in [1,3,5,7,9,14,16,18,20,22,24,28,30].enumerated() {
                let index=(ordinal-1)*13+i
                let unit:UInt16=index<units.count ? units[index]:(index==units.count ? 0:0xffff)
                entry.bootPut(UInt64(unit),at:offset,count:2)
            }
            all.append(entry)
        }
        return all
    }
    private static func guid()->Data {
        var u=UUID().uuid
        return withUnsafeBytes(of:&u) { b in
            Data([b[3],b[2],b[1],b[0],b[5],b[4],b[7],b[6]]+Array(b[8..<16]))
        }
    }
    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c >> 1) ^ ((c & 1) == 0 ? 0 : 0xedb8_8320)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        let table = crc32Table
        data.withUnsafeBytes { raw in
            for b in raw {
                crc = table[Int((crc ^ UInt32(b)) & 0xff)] ^ (crc >> 8)
            }
        }
        return ~crc
    }
}
