import Foundation
import Testing
@testable import BootMediaKit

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
    #expect(throws:BootMediaError.malformedMedia){try BootWIMXML.parse(Data("<!DOCTYPE WIM [<!ENTITY e SYSTEM 'urn:fixture:blocked'>]><WIM>&e;</WIM>".utf8))}
    #expect(throws:BootMediaError.malformedMedia){try BootWIMXML.parse(Data(xml.replacingOccurrences(of:"INDEX=\"1\"",with:"INDEX=\"999\"").utf8))}
}

@Test func archivePathsKeepEveryPOSIXBoundaryAndRefuseReservedNames() throws {
    #expect(try BootArchive.validatedComponents("dir/\u{301}leaf") == ["dir", "\u{301}leaf"])
    for path in ["/\u{301}leaf", "a/../\u{301}leaf", "a//\u{301}leaf", "a\\\u{301}file",
                 "a/COM¹.ini", "a/NUL.\u{301}txt", "a/CONOUT$.log", "a/PRN .txt"] {
        #expect(throws: BootMediaError.unsafeArchivePath) { try BootArchive.validatedComponents(path) }
    }
    let file = "Path = parent\nFolder = -\nSize = 6\n\n"
    let nested = "Path = parent/\u{301}child\nFolder = -\nSize = 6\n\n"
    #expect(throws: BootMediaError.unsafeArchivePath) { try BootArchive.parseListing(file + nested) }
}

@Test func wimMetadataCannotRedefineAnEditionOrUseAnEntityDeclaration() throws {
    let prefix = "<WIM><IMAGE INDEX=\"1\"><NAME>Fixture</NAME>"
    let suffix = "<WINDOWS><ARCH>9</ARCH></WINDOWS></IMAGE></WIM>"
    let plain = prefix + suffix
    for encoding in [String.Encoding.utf8, .utf16] {
        let valid = try #require(plain.data(using: encoding))
        #expect(try BootWIMXML.parse(valid) == [.init(index: 1, name: "Fixture", architecture: .amd64)])
        for text in [prefix + "<NAME>Other</NAME>" + suffix,
                     prefix + "<WINDOWS><ARCH>12</ARCH></WINDOWS>" + suffix,
                     "<!DOCTYPE WIM [<!ENTITY label 'unneeded'>]>" + plain,
                     "<!DOCTYPE WIM [<!ENTITY label 'unneeded'>]> " + plain] {
            let bytes = try #require(text.data(using: encoding))
            #expect(throws: BootMediaError.malformedMedia) { try BootWIMXML.parse(bytes) }
        }
    }
}
