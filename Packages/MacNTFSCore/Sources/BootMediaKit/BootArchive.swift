import Foundation
#if os(Linux)
import FoundationXML
#endif

struct BootArchiveEntry: Sendable {
    let path:String, isDirectory:Bool, byteCount:UInt64
}

enum BootArchive {
    private static let reserved = Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        + ["COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³"])

    static func validatedComponents(_ path:String) throws -> [String] {
        guard !path.isEmpty,path.utf8.count<=1_024,path.utf8.first != 47,path.utf8.first != 64,!path.utf8.contains(92),
              path.utf8.elementsEqual(path.precomposedStringWithCanonicalMapping.utf8) else { throw BootMediaError.unsafeArchivePath }
        let parts=path.unicodeScalars.split(separator:"/",omittingEmptySubsequences:false).map(String.init)
        guard parts.count<=32 else { throw BootMediaError.unsafeArchivePath }
        for part in parts {
            guard !part.isEmpty,part != ".",part != "..",part.utf16.count<=255,
                  !part.hasSuffix("."),!part.hasSuffix(" "),
                  !part.unicodeScalars.contains(where:{$0.value<32 || $0.value==127 || "\"*:<>?|".unicodeScalars.contains($0)}) else {
                throw BootMediaError.unsafeArchivePath
            }
            var stem = String(part.unicodeScalars.prefix { $0 != "." }).uppercased()
            while stem.last == " " { stem.removeLast() }
            guard !reserved.contains(stem) else {
                throw BootMediaError.unsafeArchivePath
            }
        }
        return parts
    }

    #if os(macOS)
    static func listing(fd:Int32,tool:URL,type:String,control:BootJobControl) throws -> [BootArchiveEntry] {
        var output=Data()
        try BootProcess.run(tool:tool,arguments:["l","-t"+type,"-slt","-ba","-sccUTF-8","--","/dev/fd/3"],
                            sourceFD:fd,control:control,maximumOutput:8*1_024*1_024) { output.append($0) }
        guard let text=String(data:output,encoding:.utf8) else { throw BootMediaError.malformedMedia }
        return try parseListing(text)
    }
    #endif

    static func parseListing(_ text:String) throws -> [BootArchiveEntry] {
        var entries:[BootArchiveEntry]=[], known=Set<String>(), fields:[String:String]=[:]
        func finish() throws {
            guard !fields.isEmpty else { return }
            guard let path=fields["Path"],let folder=fields["Folder"],folder=="+" || folder=="-",
                  fields["Symbolic Link",default:""]=="",fields["Hard Link",default:""]=="",
                  fields["Alternate Stream",default:"-"] != "+",
                  fields["Encrypted",default:"-"] != "+" else { throw BootMediaError.malformedMedia }
            _=try validatedComponents(path)
            guard known.insert(path.lowercased()).inserted,entries.count<20_000 else { throw BootMediaError.unsafeArchivePath }
            let size:UInt64
            if folder=="+" { size=0 }
            else {
                guard let parsed=UInt64(fields["Size",default:""]),parsed<=64*1_024*1_024*1_024 else {
                    throw BootMediaError.malformedMedia
                }
                size=parsed
            }
            entries.append(BootArchiveEntry(path:path,isDirectory:folder=="+",byteCount:size));fields.removeAll()
        }
        for line in text.components(separatedBy:.newlines) {
            if line.isEmpty { try finish();continue }
            guard let range=line.range(of:" = "),line.utf8.count<=4_096 else { throw BootMediaError.malformedMedia }
            let key=String(line[..<range.lowerBound]),value=String(line[range.upperBound...])
            guard fields.updateValue(value,forKey:key)==nil else { throw BootMediaError.malformedMedia }
        }
        try finish()
        guard !entries.isEmpty else { throw BootMediaError.unsupportedMedia }
        let files=Set(entries.filter{!$0.isDirectory}.map{$0.path.lowercased()})
        for entry in entries {
            let parts=entry.path.lowercased().unicodeScalars.split(separator:"/").map(String.init)
            for length in 1..<parts.count {
                guard !files.contains(parts.prefix(length).joined(separator:"/")) else { throw BootMediaError.unsafeArchivePath }
            }
        }
        return entries
    }

    #if os(macOS)
    static func stream(fd:Int32,tool:URL,type:String,entry:BootArchiveEntry,control:BootJobControl,
                       consume:(Data)throws->Void) throws {
        var count:UInt64=0
        try BootProcess.run(tool:tool,arguments:["x","-t"+type,"-so","-spd","-y","--","/dev/fd/3",entry.path],
                            sourceFD:fd,control:control,maximumOutput:entry.byteCount) { data in
            count+=UInt64(data.count);try consume(data)
        }
        guard count==entry.byteCount else { throw BootMediaError.malformedMedia }
    }

    static func windowsImages(fd:Int32,tool:URL,type:String,entry:BootArchiveEntry,
                              control:BootJobControl) throws -> [BootWindowsImage] {
        var header=Data(),xml=Data(),position:UInt64=0,xmlOffset:UInt64?,xmlCount:UInt64=0
        try stream(fd:fd,tool:tool,type:type,entry:entry,control:control) { chunk in
            if header.count<208 { header.append(chunk.prefix(208-header.count)) }
            if header.count==208,xmlOffset==nil {
                guard header.prefix(8)==Data([0x4d,0x53,0x57,0x49,0x4d,0,0,0]),
                      header.bootLE(8,4)==208,header.bootLE(40,2)==1,header.bootLE(42,2)==1,
                      (1...64).contains(header.bootLE(44,4)),[UInt8(0),2].contains(header[79]) else { throw BootMediaError.malformedMedia }
                xmlCount=header.bootLE(72,7);let offset=header.bootLE(80,8)
                guard xmlCount>0,xmlCount<=2*1_024*1_024,header.bootLE(88,8)==xmlCount,
                      offset>=208,offset<=entry.byteCount,xmlCount<=entry.byteCount-offset else {
                    throw BootMediaError.malformedMedia
                }
                xmlOffset=offset
            }
            if let xmlOffset {
                let low=max(position,xmlOffset),high=min(position+UInt64(chunk.count),xmlOffset+xmlCount)
                if high>low { xml.append(chunk[Int(low-position)..<Int(high-position)]) }
            }
            position+=UInt64(chunk.count)
        }
        guard UInt64(xml.count)==xmlCount else { throw BootMediaError.malformedMedia }
        let images=try BootWIMXML.parse(xml)
        guard images.count==Int(header.bootLE(44,4)) else { throw BootMediaError.malformedMedia }
        return images
    }
    #endif
}

enum BootWIMXML {
    static func parse(_ data:Data) throws -> [BootWindowsImage] {
        guard !data.isEmpty, data.count <= 2 * 1_024 * 1_024 else { throw BootMediaError.malformedMedia }
        // Guessing UTF-16 first can turn a valid UTF-8 declaration into
        // unrelated scalars, while XMLParser still honors the original bytes.
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { encoding = .utf16 }
        else if data.starts(with: [60, 0]) { encoding = .utf16LittleEndian }
        else if data.starts(with: [0, 60]) { encoding = .utf16BigEndian }
        else { encoding = .utf8 }
        guard let text = String(data: data, encoding: encoding), !text.utf8.contains(0),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw BootMediaError.malformedMedia
        }
        let delegate=Parser(),parser=XMLParser(data:data)
        parser.shouldResolveExternalEntities=false;parser.externalEntityResolvingPolicy = .never;parser.delegate=delegate
        guard parser.parse(),!delegate.invalid,!delegate.images.isEmpty,delegate.stack.isEmpty else {
            throw BootMediaError.malformedMedia
        }
        return delegate.images
    }
    private final class Parser:NSObject,XMLParserDelegate {
        var stack:[String]=[],images:[BootWindowsImage]=[],index:Int?,name="",architecture=BootMediaArchitecture.unknown
        var text="",invalid=false,seen=Set<Int>()
        var sawName = false, sawArchitecture = false
        func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]) {
            stack.append(elementName);text=""
            if stack.count>24 {invalid=true;parser.abortParsing()}
            if stack==["WIM","IMAGE"] {
                guard let raw=attributes["INDEX"],let value=Int(raw),(1...64).contains(value),seen.insert(value).inserted else {
                    invalid=true;parser.abortParsing();return
                }
                index=value;name="";architecture = .unknown
                sawName = false
                sawArchitecture = false
            } else if stack == ["WIM", "IMAGE", "NAME"] {
                guard !sawName else { invalid = true; parser.abortParsing(); return }
                sawName = true
            } else if stack == ["WIM", "IMAGE", "WINDOWS", "ARCH"] {
                guard !sawArchitecture else { invalid = true; parser.abortParsing(); return }
                sawArchitecture = true
            }
        }
        func parser(_ parser:XMLParser,foundCharacters string:String) {
            if text.utf8.count+string.utf8.count>16_384 {invalid=true;parser.abortParsing();return}
            text+=string
        }
        func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
            if stack==["WIM","IMAGE","NAME"] {name=text}
            if stack==["WIM","IMAGE","WINDOWS","ARCH"] {
                switch text {case "0":architecture = .x86;case "9":architecture = .amd64;case "12":architecture = .arm64;default:architecture = .unknown}
            }
            if stack==["WIM","IMAGE"] {
                guard let index,!name.isEmpty,name.utf8.count<=256,
                      !name.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}) else {
                    invalid=true;parser.abortParsing();return
                }
                images.append(BootWindowsImage(index:index,name:name,architecture:architecture))
            }
            if stack.last != elementName {invalid=true;parser.abortParsing();return}
            stack.removeLast();text=""
        }
    }
}
