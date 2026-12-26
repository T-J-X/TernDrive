import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

private func superblockFixture(_ name: String) throws -> Data {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/LinuxSuperblocks")
    return try Data(contentsOf: directory.appending(path: name + ".bin"))
}

@Test(arguments: [FilesystemKind.ext2, .ext3, .ext4])
func recognizesActualE2fsprogsSuperblocks(_ kind: FilesystemKind) throws {
    let bytes = try superblockFixture(kind.rawValue)
    #expect(LinuxSuperblockProbe.ext(bytes, partitionSize: 134_217_728) == kind)
    #expect(LinuxSuperblockProbe.ext(bytes, partitionSize: 1_048_576) == nil)
    #expect(LinuxSuperblockProbe.ext(bytes.dropLast(), partitionSize: 134_217_728) == nil)
    var wrongMagic = bytes
    wrongMagic[56] ^= 1
    #expect(LinuxSuperblockProbe.ext(wrongMagic, partitionSize: 134_217_728) == nil)
    var hugeBlocks = bytes
    hugeBlocks[24] = 255
    #expect(LinuxSuperblockProbe.ext(hugeBlocks, partitionSize: .max) == nil)
}

@Test func ext4SuperblockChecksumIsRequiredWhenAdvertised() throws {
    var bytes = try superblockFixture("ext4")
    #expect(bytes[100] & 4 != 0 || bytes[101] & 4 != 0)
    bytes[120] ^= 1 // label changes are covered too, not just fields used by recognition.
    #expect(LinuxSuperblockProbe.ext(bytes, partitionSize: 134_217_728) == nil)
}

@Test func randomBytesDoNotIdentifyLinuxFilesystems() {
    #expect(LinuxSuperblockProbe.ext(Data(repeating: 0, count: 1024), partitionSize: .max) == nil)
    #expect(LinuxSuperblockProbe.btrfs(Data(repeating: 0, count: 4096), partitionSize: .max) == nil)
}

@Test func recognizesActualLinuxBtrfsSuperblockAndRejectsChangedBytes() throws {
    let bytes = try superblockFixture("btrfs")
    #expect(LinuxSuperblockProbe.btrfs(bytes, partitionSize: 268_435_456) == .btrfs)
    #expect(LinuxSuperblockProbe.btrfs(bytes, partitionSize: 134_217_728) == nil)
    #expect(LinuxSuperblockProbe.btrfs(bytes.dropLast(), partitionSize: 268_435_456) == nil)
    for offset in [0, 32, 48, 64, 112, 136, 144, 196, 4095] {
        var damaged = bytes
        damaged[offset] ^= 1
        #expect(LinuxSuperblockProbe.btrfs(damaged, partitionSize: 268_435_456) == nil)
    }
}
