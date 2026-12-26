#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

/// Read-only parsing for helper admission. Call on a dedicated I/O queue,
/// retain this exact descriptor through the operation, and independently bind
/// its owner plus the physical target to the authenticated plan. No paths open.
public enum BootImageValidator {
    #if os(macOS)
    public static func validate(fd:Int32,descriptor:BootImageDescriptor,
                                targetByteCount:UInt64,logicalSectorSize:UInt32) throws {
        try descriptor.validate()
        let flags=fcntl(fd,F_GETFL),seal=try BootIO.seal(fd)
        guard flags>=0,flags&O_ACCMODE==O_RDONLY,UInt64(seal.size)==descriptor.logicalByteCount,
              logicalSectorSize==512,targetByteCount>=descriptor.logicalByteCount else {throw BootMediaError.invalidLayout}
        let control=BootJobControl()
        switch descriptor.kind {
        case .linuxHybrid:
            guard try BootMediaService.isHybrid(fd:fd,bytes:descriptor.logicalByteCount) else {throw BootMediaError.unsupportedMedia}
            let header=try BootIO.read(fd,offset:512,count:512)
            if header.prefix(8)==Data("EFI PART".utf8) {try validateLinuxGPT(fd:fd,bytes:descriptor.logicalByteCount,primary:header)}
        case .windowsUEFIGPT, .windowsMBR, .isoFAT32GPT, .isoFAT32MBR:
            guard targetByteCount == descriptor.logicalByteCount else { throw BootMediaError.invalidLayout }
            try validateFATLayout(fd: fd, descriptor: descriptor)
        }
        for range in descriptor.ranges {
            guard try BootIO.hash(fd,offset:range.offset,count:range.byteCount,control:control)==range.sha256 else {
                throw BootMediaError.sourceChanged
            }
        }
        try BootIO.unchanged(fd,seal)
    }

    #endif

    private static func checkedHeader(_ data:Data) throws {
        guard data.count==512,data.prefix(8)==Data("EFI PART".utf8),data.bootLE(8,4)==0x10000,
              data.bootLE(12,4)==92,data.bootLE(20,4)==0 else {throw BootMediaError.invalidLayout}
        var header=Data(data.prefix(92));let expected=header.bootLE(16,4);header.bootPut(0,at:16,count:4)
        guard BootFAT32Image.crc32(header)==UInt32(expected) else {throw BootMediaError.invalidLayout}
    }

    private static func validateLinuxGPT(fd:Int32,bytes:UInt64,primary:Data) throws {
        try checkedHeader(primary)
        let sectors=bytes/512,backupLBA=primary.bootLE(32,8),entriesLBA=primary.bootLE(72,8)
        let count=primary.bootLE(80,4),size=primary.bootLE(84,4)
        guard primary.bootLE(24,8)==1,backupLBA>1,backupLBA<sectors,
              count>0,count<=256,size==128,entriesLBA>=2,entriesLBA<sectors,
              count*size<=(sectors-entriesLBA)*512 else {throw BootMediaError.invalidLayout}
        let table=try BootIO.read(fd,offset:entriesLBA*512,count:Int(count*size))
        guard UInt64(BootFAT32Image.crc32(table))==primary.bootLE(88,4) else {throw BootMediaError.invalidLayout}
        for entry in stride(from:0,to:table.count,by:128) where table[entry..<entry+16].contains(where:{$0 != 0}) {
            let first=table.bootLE(entry+32,8),last=table.bootLE(entry+40,8)
            // xorriso/isohybrid can deliberately describe its ISO extent from
            // LBA zero and overlap an EFI image. Raw mode preserves this layout;
            // it never turns these entries into helper-selected write ranges.
            guard first<=last,last<sectors else {throw BootMediaError.invalidLayout}
        }
        let backup=try BootIO.read(fd,offset:backupLBA*512,count:512);try checkedHeader(backup)
        guard backup.bootLE(24,8)==backupLBA,backup.bootLE(32,8)==1,
              backup[40..<72]==primary[40..<72],backup[80..<92]==primary[80..<92] else {throw BootMediaError.invalidLayout}
        let backupTable=backup.bootLE(72,8)
        guard backupTable>1,backupTable<sectors,count*size<=(sectors-backupTable)*512,
              try BootIO.read(fd,offset:backupTable*512,count:table.count)==table else {throw BootMediaError.invalidLayout}
    }

    /// The builder checks the finished image and the helper runs the same
    /// checks on the retained read-only file before independently hashing it.
    static func validateFATLayout(fd: Int32, descriptor: BootImageDescriptor) throws {
        try descriptor.validate()
        guard let scheme = descriptor.kind.partitionScheme,
              UInt64(try BootIO.seal(fd).size) == descriptor.logicalByteCount else {
            throw BootMediaError.invalidLayout
        }
        let bytes=descriptor.logicalByteCount,sectors=bytes/512,prefix=descriptor.ranges[0].byteCount
        guard bytes>=512*1_024*1_024 else {throw BootMediaError.invalidLayout}
        let partition:UInt64=2048
        let partitionSectors:UInt64
        let maxPrefix:UInt64
        switch scheme {
        case .gpt:
            let mbr=try BootIO.read(fd,offset:0,count:512)
            guard mbr.prefix(446).allSatisfy({$0==0}),mbr[446]==0,mbr[450]==0xee,
                  mbr.bootLE(454,4)==1,mbr.bootLE(458,4)==min(sectors-1,UInt64(UInt32.max)),
                  mbr[462..<510].allSatisfy({$0==0}),mbr[510]==0x55,mbr[511]==0xaa else {throw BootMediaError.invalidLayout}
            let primary=try BootIO.read(fd,offset:512,count:512),backup=try BootIO.read(fd,offset:bytes-512,count:512)
            try checkedHeader(primary);try checkedHeader(backup)
            guard primary.bootLE(24,8)==1,primary.bootLE(32,8)==sectors-1,
                  primary.bootLE(40,8)==34,primary.bootLE(48,8)==sectors-34,
                  primary.bootLE(72,8)==2,primary.bootLE(80,4)==128,primary.bootLE(84,4)==128,
                  backup.bootLE(24,8)==sectors-1,backup.bootLE(32,8)==1,backup.bootLE(72,8)==sectors-33,
                  backup[40..<72]==primary[40..<72],backup[80..<92]==primary[80..<92],
                  descriptor.ranges[1].offset==(sectors-33)*512 else {throw BootMediaError.invalidLayout}
            let table=try BootIO.read(fd,offset:1024,count:16_384)
            let basicData=Data([0xa2,0xa0,0xd0,0xeb,0xe5,0xb9,0x33,0x44,0x87,0xc0,0x68,0xb6,0xb7,0x26,0x99,0xc7])
            guard UInt64(BootFAT32Image.crc32(table))==primary.bootLE(88,4),
                  try BootIO.read(fd,offset:descriptor.ranges[1].offset,count:16_384)==table,
                  table.prefix(16)==basicData,table.bootLE(32,8)==2048,table.bootLE(40,8)==sectors-34,
                  table.bootLE(48,8)==0,table[128...].allSatisfy({$0==0}) else {throw BootMediaError.invalidLayout}
            partitionSectors=sectors-partition-33
            maxPrefix=descriptor.ranges[1].offset
        case .mbr:
            let mbr=try BootIO.read(fd,offset:0,count:512)
            let lba1=try BootIO.read(fd,offset:512,count:512)
            let expectedPartitionSectors=min(sectors-partition,UInt64(UInt32.max))
            guard mbr.prefix(440).allSatisfy({$0==0}),mbr.bootLE(440,4) != 0,mbr[444]==0,mbr[445]==0,
                  mbr[446]==0x80,mbr[450]==0x0c,
                  mbr.bootLE(454,4)==partition,mbr.bootLE(458,4)==expectedPartitionSectors,
                  mbr[462..<510].allSatisfy({$0==0}),mbr[510]==0x55,mbr[511]==0xaa,
                  lba1.allSatisfy({$0==0}) else {throw BootMediaError.invalidLayout}
            partitionSectors=expectedPartitionSectors
            maxPrefix=bytes-1_048_576
        }
        let boot=try BootIO.read(fd,offset:partition*512,count:512)
        let spc=UInt64(boot[13]),fatSectors=boot.bootLE(36,4)
        guard boot[510]==0x55,boot[511]==0xaa,boot.bootLE(11,2)==512,
              [UInt64(8),32,64].contains(spc),boot.bootLE(14,2)==32,boot[16]==2,
              boot.bootLE(17,2)==0,boot.bootLE(19,2)==0,boot[21]==0xf8,boot.bootLE(22,2)==0,
              boot.bootLE(28,4)==partition,boot.bootLE(32,4)==partitionSectors,
              boot.bootLE(40,2)==0,boot.bootLE(42,2)==0,boot.bootLE(44,4)==2,
              boot.bootLE(48,2)==1,boot.bootLE(50,2)==6,fatSectors>0,fatSectors<=1_048_576,
              32+2*fatSectors<partitionSectors else {throw BootMediaError.invalidLayout}
        guard try BootIO.read(fd,offset:(partition+6)*512,count:512)==boot else {throw BootMediaError.invalidLayout}
        let clusters=(partitionSectors-32-2*fatSectors)/spc
        let dataOffset=(partition+32+2*fatSectors)*512,clusterBytes=spc*512
        guard clusters>=65_525,clusters<0x0fff_fff5,(clusters+2)*4<=fatSectors*512,
              prefix>=dataOffset+clusterBytes,prefix<=maxPrefix,
              (prefix-dataOffset)%clusterBytes==0 else {throw BootMediaError.invalidLayout}
        let allocated=(prefix-dataOffset)/clusterBytes
        guard allocated<=clusters else {throw BootMediaError.invalidLayout}
        let info=try BootIO.read(fd,offset:(partition+1)*512,count:512)
        guard info.bootLE(0,4)==0x41615252,info.bootLE(484,4)==0x61417272,
              info.bootLE(488,4)==clusters-allocated,info.bootLE(492,4)==allocated+2,
              info.bootLE(508,4)==0xaa550000,
              try BootIO.read(fd,offset:(partition+7)*512,count:512)==info else {throw BootMediaError.invalidLayout}
        // The source builder packs every used cluster. Validate both entire FATs,
        // including unused padding, so the omitted middle cannot hide allocation.
        var offset:UInt64=0,chainStart:UInt64=2
        var chains:[UInt64:UInt64]=[:]
        while offset<fatSectors*512 {
            let count=Int(min(1_024*1_024,fatSectors*512-offset))
            let fat=try BootIO.read(fd,offset:(partition+32)*512+offset,count:count)
            guard try BootIO.read(fd,offset:(partition+32+fatSectors)*512+offset,count:count)==fat else {throw BootMediaError.invalidLayout}
            for byte in stride(from:0,to:count,by:4) {
                let cluster=(offset+UInt64(byte))/4,value=fat.bootLE(byte,4)
                if cluster==0 {guard value==0x0fff_fff8 else {throw BootMediaError.invalidLayout}}
                else if cluster==1 {guard value==0x0fff_ffff else {throw BootMediaError.invalidLayout}}
                else if cluster<allocated+2 {
                    guard value==0x0fff_ffff || (value==cluster+1 && value<allocated+2) else {throw BootMediaError.invalidLayout}
                    if value==0x0fff_ffff {
                        guard chains.count<30_000 else {throw BootMediaError.invalidLayout}
                        chains[chainStart]=cluster-chainStart+1;chainStart=cluster+1
                    }
                } else {guard value==0 else {throw BootMediaError.invalidLayout}}
            }
            offset+=UInt64(count)
        }
        guard chainStart==allocated+2 else {throw BootMediaError.invalidLayout}
        let paths=try validateDirectoryTopology(fd:fd,dataOffset:dataOffset,clusterBytes:clusterBytes,chains:chains)
        guard BootFirmwareFiles.admits(descriptor.kind, files: paths) else { throw BootMediaError.invalidLayout }
    }

    /// A zero FAT entry alone does not stop a reader from reading a dirent's
    /// first cluster. Every live dirent must therefore own one proven chain;
    /// files have exact length coverage, directories are bounded and acyclic.
    private static func validateDirectoryTopology(fd:Int32,dataOffset:UInt64,clusterBytes:UInt64,
                                                  chains:[UInt64:UInt64]) throws -> Set<String> {
        var claimed=Set<UInt64>(),paths=Set<String>(),queue:[(start:UInt64,parent:UInt64,path:String)]=[(2,0,"")],cursor=0
        var directoryBytes:UInt64=0,totalEntries=0
        func claim(_ start:UInt64)->UInt64 {
            guard let count=chains[start],claimed.insert(start).inserted else {return 0}
            return count
        }
        guard claim(2)>0 else {throw BootMediaError.invalidLayout}
        while cursor<queue.count {
            let current=queue[cursor];cursor+=1
            guard let clusterCount=chains[current.start] else {throw BootMediaError.invalidLayout}
            let size=clusterCount*clusterBytes
            guard size<=4*1_024*1_024,directoryBytes<=64*1_024*1_024-size else {throw BootMediaError.invalidLayout}
            directoryBytes+=size
            let directory=try BootIO.read(fd,offset:dataOffset+(current.start-2)*clusterBytes,count:Int(size))
            var names=Set<String>(),aliases=Set<Data>(),ended=false,dots=0
            var aliasNames:[(alias:String,name:String)]=[]
            var expectedOrdinal:Int?,lfnChecksum:UInt8=0,units:[UInt16]=[]
            for offset in stride(from:0,to:directory.count,by:32) {
                let first=directory[offset],attr=directory[offset+11]
                if first==0 {
                    guard expectedOrdinal==nil,directory[offset...].allSatisfy({$0==0}) else {throw BootMediaError.invalidLayout}
                    ended=true;break
                }
                guard first != 0xe5 else {throw BootMediaError.invalidLayout}
                if attr==0x0f {
                    let ordinal=Int(first&0x1f),last=first&0x40 != 0
                    guard first&0xa0==0,(1...20).contains(ordinal),directory[offset+12]==0,
                          directory.bootLE(offset+26,2)==0 else {throw BootMediaError.invalidLayout}
                    if last {
                        guard expectedOrdinal==nil else {throw BootMediaError.invalidLayout}
                        expectedOrdinal=ordinal;lfnChecksum=directory[offset+13]
                        units=Array(repeating:0xffff,count:ordinal*13)
                    }
                    guard expectedOrdinal==ordinal,directory[offset+13]==lfnChecksum else {throw BootMediaError.invalidLayout}
                    for (index,position) in [1,3,5,7,9,14,16,18,20,22,24,28,30].enumerated() {
                        units[(ordinal-1)*13+index]=UInt16(directory.bootLE(offset+position,2))
                    }
                    expectedOrdinal=ordinal-1;continue
                }
                let alias=Data(directory[offset..<offset+11])
                let start=directory.bootLE(offset+26,2)|(directory.bootLE(offset+20,2)<<16)
                let bytes=directory.bootLE(offset+28,4)
                if alias==Data(".          ".utf8) || alias==Data("..         ".utf8) {
                    guard current.start != 2,expectedOrdinal==nil,attr==0x10,bytes==0,dots<2,
                          alias==Data((dots==0 ? ".          ":"..         ").utf8),
                          start==(dots==0 ? current.start:current.parent) else {throw BootMediaError.invalidLayout}
                    dots+=1;continue
                }
                if attr==8 {
                    guard current.start==2,offset==0,expectedOrdinal==nil,start==0,bytes==0 else {throw BootMediaError.invalidLayout}
                    continue
                }
                guard attr==0x10 || attr==0x20,expectedOrdinal==0,
                      aliases.insert(alias).inserted else {throw BootMediaError.invalidLayout}
                var checksum:UInt8=0
                for byte in alias {checksum=((checksum&1)<<7)|(checksum>>1);checksum=checksum &+ byte}
                guard checksum==lfnChecksum else {throw BootMediaError.invalidLayout}
                let end=units.firstIndex(of:0) ?? units.count
                guard end>0,end<=255,units.dropFirst(min(end+1,units.count)).allSatisfy({$0==0xffff}) else {throw BootMediaError.invalidLayout}
                var encoded=Data(count:end*2)
                for index in 0..<end {encoded.bootPut(UInt64(units[index]),at:index*2,count:2)}
                guard let name=String(data:encoded,encoding:.utf16LittleEndian),
                      try BootArchive.validatedComponents(name).count==1,names.insert(name.lowercased()).inserted else {throw BootMediaError.invalidLayout}
                let shortBase=String(decoding:alias.prefix(8),as:UTF8.self).trimmingCharacters(in:.whitespaces)
                let shortExtension=String(decoding:alias.suffix(3),as:UTF8.self).trimmingCharacters(in:.whitespaces)
                let shortName=shortBase+(shortExtension.isEmpty ? "":"."+shortExtension)
                guard BootFAT32Image.canonicalAlias(shortName).map({Data($0.utf8)})==alias else {throw BootMediaError.invalidLayout}
                aliasNames.append((shortName.lowercased(),name.lowercased()))
                let path=current.path.isEmpty ? name.lowercased():current.path+"/"+name.lowercased()
                expectedOrdinal=nil;units.removeAll(keepingCapacity:true)
                totalEntries+=1
                guard totalEntries<=30_000 else {throw BootMediaError.invalidLayout}
                if attr==0x10 {
                    guard bytes==0,claim(start)>0,queue.count<30_000 else {throw BootMediaError.invalidLayout}
                    queue.append((start,current.start==2 ? 0:current.start,path))
                } else if bytes==0 {
                    guard start==0 else {throw BootMediaError.invalidLayout}
                } else {
                    guard claim(start)==(bytes+clusterBytes-1)/clusterBytes else {throw BootMediaError.invalidLayout}
                    // A directory or empty file at a loader path cannot establish boot support.
                    paths.insert(path)
                }
            }
            guard ended,current.start==2 || dots==2,
                  aliasNames.allSatisfy({$0.alias==$0.name || !names.contains($0.alias)}) else {throw BootMediaError.invalidLayout}
        }
        guard claimed.count==chains.count else {throw BootMediaError.invalidLayout}
        return paths
    }
}
