import Darwin
import Foundation

/// Opt-in owned-fixture/read-only inspection harness. No device opening.
@main struct BootMediaProbe {
    static func main() async throws {
        let args=CommandLine.arguments
        guard args.count==5,!args[2].hasPrefix("/dev/") else {fatalError("usage: probe inspect|prepare-fixture source.iso tool-stage result.json")}
        let stage=URL(fileURLWithPath:args[3]),source=URL(fileURLWithPath:args[2])
        let record=try JSONSerialization.jsonObject(with:Data(contentsOf:stage.appendingPathComponent("build-record.json"))) as! [String:Any]
        let files=record["files"] as! [String:[String:Any]]
        let tools=BootMediaToolchain(sevenZip:stage.appendingPathComponent("bin/7zz"),wimlib:stage.appendingPathComponent("bin/wimlib-imagex"),
            sevenZipSHA256:files["bin/7zz"]!["sha256"] as! String,wimlibSHA256:files["bin/wimlib-imagex"]!["sha256"] as! String,
            wimlibLibrarySHA256:files["lib/libwim.15.dylib"]!["sha256"] as! String,requiresProtectedInstallation:false)
        if args[1]=="validate-prepared" {
            guard source.path.contains("/.local/BootMedia/") else {fatalError("only owned preparation receipt")}
            let result=try JSONSerialization.jsonObject(with:Data(contentsOf:source)) as! [String:Any]
            let url=URL(fileURLWithPath:result["preparedURL"] as! String)
            let descriptor=try JSONDecoder().decode(BootImageDescriptor.self,from:JSONSerialization.data(withJSONObject:result["descriptor"]!))
            guard url.lastPathComponent=="installer.img",url.deletingLastPathComponent().lastPathComponent.hasPrefix("terndrive-boot-") else {fatalError("owned generated image required")}
            let fd=try BootIO.openSource(url);defer{close(fd)}
            try BootImageValidator.validate(fd:fd,descriptor:descriptor,targetByteCount:descriptor.logicalByteCount,logicalSectorSize:512)
            let output:[String:Any]=["readOnlyValidationPassed":true,"preparedReceipt":source.path,"descriptor":result["descriptor"]!]
            try JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:args[4]))
            print("Prepared image validation passed");return
        }
        let service=BootMediaService(toolchain:tools)
        let inspection=try await service.inspect(source:source)
        var result:[String:Any]=["sourceByteCount":inspection.sourceByteCount,"sourceSHA256":inspection.sourceSHA256,
            "windows":inspection.isWindowsInstaller,"linuxHybrid":inspection.isLinuxHybrid,"fileCount":inspection.fileCount,
            "extractedByteCount":inspection.extractedByteCount,"requiresWIMSplit":inspection.requiresWIMSplit,
            "images":inspection.windowsImages.map{["index":$0.index,"name":$0.name,"architecture":$0.architecture.rawValue] as [String:Any]}]
        if inspection.isLinuxHybrid {
            let prepared=try await service.prepareLinux(source:source,inspection:inspection)
            let handle=try await prepared.openReadOnly();defer{try? handle.close()}
            try BootImageValidator.validate(fd:handle.fileDescriptor,descriptor:prepared.descriptor,
                targetByteCount:inspection.sourceByteCount+1_024*1_024,logicalSectorSize:512)
            result["rawDescriptorValidated"]=true
        }
        if args[1]=="prepare-fixture" || args[1]=="prepare-windows-qualification" {
            let real=args[1]=="prepare-windows-qualification"
            if real {
                guard inspection.sourceSHA256=="3e4fa6d8507b554856fc9ca6079cc402df11a8b79344871669f0251535255325",
                      source.path.contains("/.local/WindowsQualification/") else {fatalError("only recorded owned evaluation source")}
            } else {
                guard inspection.sourceByteCount<64*1_024*1_024,source.path.contains("/.local/BootMedia/") else {fatalError("only harness-owned small fixture")}
            }
            let capacity:UInt64=real ? 8*1_024*1_024*1_024:512*1_024*1_024
            let prepared=try await service.prepareWindows(source:source,inspection:inspection,targetByteCount:capacity,
                answerFile:real ? nil:Data("<?xml version=\"1.0\"?><unattend xmlns=\"urn:schemas-microsoft-com:unattend\"/>".utf8))
            let input=try await prepared.openReadOnly();defer{try? input.close()}
            try BootImageValidator.validate(fd:input.fileDescriptor,descriptor:prepared.descriptor,targetByteCount:capacity,logicalSectorSize:512)
            result["preparedURL"]=prepared.url.path
            result["descriptor"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(prepared.descriptor))
            result["cleanupReceipt"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(prepared.cleanupReceipt))
        } else if args[1] != "inspect" {fatalError("unknown mode")}
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:args[4]))
        print("Boot media probe passed; result: "+args[4])
    }
}
