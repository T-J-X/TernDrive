import DiskDomain
import Foundation
import Testing
@testable import FilesystemProviders

private let nativeTestProvider = ProviderBuildIdentity(identifier: "apple.diskutil", version: "26A428", digest: "fixture")

private func nativeRequest(filesystem: FilesystemKind = .exfat, label: String = "TEST",
                           partition: Bool = false, typeChange: String? = nil,
                           geometry: DiskGeometry? = nil) -> NativeFormatRequest {
    let epoch = UUID()
    let whole = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk42", registryEntryID: 42)
    let target = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk42s1", registryEntryID: 43)
    let sibling = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk42s2", registryEntryID: 44)
    let geometry = geometry ?? DiskGeometry(sizeBytes: partition ? 1_073_741_824 : 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512)
    return NativeFormatRequest(target: partition ? target : whole, wholeDisk: whole,
                               scope: partition ? .existingPartition : .wholeDisk, filesystem: filesystem,
                               scheme: .gpt, label: label, geometry: geometry,
                               currentPartitions: [
                                NativePartitionRecord(identity: target, extent: PartitionExtent(startBytes: 1_048_576, lengthBytes: 314_572_800, typeIdentifier: "Microsoft Basic Data")),
                                NativePartitionRecord(identity: sibling, extent: PartitionExtent(startBytes: 315_621_376, lengthBytes: 700_000_256, typeIdentifier: "Microsoft Basic Data"))
                               ], reviewedWholeDiskLayout: (try? NativeFormatPlanner.observedImageLayout(filesystem: filesystem, geometry: geometry)) ?? [],
                               reviewedTargetTypeIdentifier: typeChange)
}

@Test func nativePhysicalOperationsRemainUnavailableAfterPlanning() throws {
    let plan = try NativeFormatPlanner.plan(nativeRequest(), provider: nativeTestProvider)
    #expect(!NativeProviderReadiness.physicalFormattingEnabled)
    #expect(!plan.physicalExecutionEnabled)
    #expect(plan.requiresDurableCommitBeforeLaunch)
    #expect(!plan.canTerminateAfterDestructiveLaunch)
    #expect(plan.normalUnmount.arguments == ["unmountDisk", "/dev/disk42"])
    #expect(plan.destructiveInvocation.arguments == ["eraseDisk", "ExFAT", "TEST", "GPT", "/dev/disk42"])
}

@Test func wholeDiskCannotPromiseAnArbitraryReviewedLayout() throws {
    let base = nativeRequest()
    let request = NativeFormatRequest(target: base.target, wholeDisk: base.wholeDisk, scope: .wholeDisk,
                                      filesystem: .exfat, scheme: .gpt, label: "TEST", geometry: base.geometry,
                                      reviewedWholeDiskLayout: [PartitionExtent(startBytes: 1_048_576, lengthBytes: 200_000_000, typeIdentifier: "Microsoft Basic Data")])
    #expect(throws: NativePlanError.unqualifiedWholeDiskLayout) {
        try NativeFormatPlanner.plan(request, provider: nativeTestProvider)
    }
}

@Test func partitionNeverWidensToWholeErase() throws {
    let plan = try NativeFormatPlanner.plan(nativeRequest(filesystem: .fat32, partition: true), provider: nativeTestProvider)
    #expect(plan.normalUnmount.arguments == ["unmount", "/dev/disk42s1"])
    #expect(plan.destructiveInvocation.arguments == ["eraseVolume", "MS-DOS FAT32", "TEST", "/dev/disk42s1"])
    #expect(throws: NativePlanError.apfsPartitionCreationUnqualified) {
        try NativeFormatPlanner.plan(nativeRequest(filesystem: .apfs, partition: true), provider: nativeTestProvider)
    }
}

@Test(arguments: [FilesystemKind.fat32, .exfat])
func descriptorPartitionPlansHaveOnlyFixedFDOperand(_ filesystem: FilesystemKind) throws {
    let plan = try NativeDescriptorFormatPlanner.plan(nativeRequest(filesystem: filesystem, partition: true),
                                                      provider: nativeTestProvider)
    #expect(plan.arguments.last == "/dev/fd/3")
    #expect(!plan.arguments.contains(where: { $0.contains("disk42") }))
    #expect(!plan.physicalExecutionEnabled)
    #expect(plan.requiresDurableCommitBeforeLaunch)
    #expect(!plan.canTerminateAfterDestructiveLaunch)
    #expect(plan.targetExtent == nativeRequest(partition: true).currentPartitions[0].extent)
}

@Test func descriptorPlansRejectUnqualifiedToolsAndScopeExpansion() {
    #expect(throws: NativeDescriptorFormatError.requiresExistingPartition) {
        try NativeDescriptorFormatPlanner.plan(nativeRequest(), provider: nativeTestProvider)
    }
    for filesystem in [FilesystemKind.hfsPlusJournaled, .apfs, .ntfs] {
        #expect(throws: NativeDescriptorFormatError.filesystemUnqualified) {
            try NativeDescriptorFormatPlanner.plan(nativeRequest(filesystem: filesystem, partition: true),
                                                   provider: nativeTestProvider)
        }
    }
}

@Test func descriptorPlansCannotChangeGPTTypeEvenWhenReviewed() {
    let original = nativeRequest(partition: true)
    let partition = NativePartitionRecord(identity: original.target,
                                          extent: PartitionExtent(startBytes: 1_048_576, lengthBytes: 314_572_800,
                                                                  typeIdentifier: "Apple_HFS"))
    let request = NativeFormatRequest(target: original.target, wholeDisk: original.wholeDisk,
                                      scope: .existingPartition, filesystem: .exfat, scheme: .gpt,
                                      label: "TEST", geometry: original.geometry,
                                      currentPartitions: [partition, original.currentPartitions[1]],
                                      reviewedTargetTypeIdentifier: "Microsoft Basic Data")
    #expect(throws: NativeDescriptorFormatError.partitionTypeChangeUnqualified) {
        try NativeDescriptorFormatPlanner.plan(request, provider: nativeTestProvider)
    }
}

@Test func partitionTypeChangeRequiresReview() throws {
    #expect(throws: NativePlanError.targetTypeChangeNotReviewed) {
        try NativeFormatPlanner.plan(nativeRequest(filesystem: .hfsPlusJournaled, partition: true), provider: nativeTestProvider)
    }
    let plan = try NativeFormatPlanner.plan(nativeRequest(filesystem: .hfsPlusJournaled, partition: true, typeChange: "Apple_HFS"), provider: nativeTestProvider)
    #expect(plan.expectedPartitionType == "Apple_HFS")
}

@Test(arguments: ["", "-force", "BAD/NAME", "BAD\\NAME", "BAD\nNAME", "ABCDEFGHIJKL", "lowercase"])
func unsafeFATLabelsAreRejected(_ label: String) {
    #expect(throws: NativePlanError.invalidLabel) {
        try NativeFormatPlanner.plan(nativeRequest(filesystem: .fat32, label: label), provider: nativeTestProvider)
    }
}

@Test func unsupportedGeometryDoesNotUseFormatterDefaults() {
    #expect(throws: NativePlanError.unqualifiedGeometry) {
        try NativeFormatPlanner.plan(nativeRequest(geometry: DiskGeometry(sizeBytes: 1_073_741_824, logicalSectorSize: 0, physicalSectorSize: nil)), provider: nativeTestProvider)
    }
}

@Test func nativeMountHasNoNTFSWriteOrForcePath() throws {
    let identity = nativeRequest().wholeDisk
    let malformed = DiskIdentity(helperEpoch: identity.helperEpoch, attachmentID: identity.attachmentID,
                                 generation: 1, bsdName: "disk42\r\n", registryEntryID: identity.registryEntryID)
    #expect(throws: NativePlanError.invalidLocator) {
        try NativeMountPlanner.mount(target: malformed, filesystem: .ntfs, access: .readOnly)
    }
    #expect(throws: NativePlanError.unsupportedFilesystem) {
        try NativeMountPlanner.mount(target: identity, filesystem: .ntfs, access: .readWrite)
    }
    #expect(try NativeMountPlanner.mount(target: identity, filesystem: .ntfs, access: .readOnly).arguments == ["mount", "readOnly", "/dev/disk42"])
    #expect(try NativeMountPlanner.eject(target: identity).arguments == ["eject", "/dev/disk42"])
}

@Test func formatterSuccessCannotHideFAT16OrAttachmentReplacement() throws {
    let request = nativeRequest(filesystem: .fat32, partition: true)
    let plan = try NativeFormatPlanner.plan(request, provider: nativeTestProvider)
    let observation = NativeFormatObservation(wholeDisk: request.wholeDisk, provider: nativeTestProvider,
                                              geometry: request.geometry, scheme: .gpt,
                                              partitions: request.currentPartitions,
                                              volume: NativeVolumeProbe(bsdName: request.target.bsdName, filesystem: .fat16,
                                                                        label: "TEST", mountPath: "/Volumes/TEST", accessMode: .readWrite,
                                                                        filesystemCapacityBytes: 100),
                                              volumeBackingDisk: request.wholeDisk)
    #expect(NativeFormatVerifier.verify(plan: plan, observation: observation) == .uncertain([.filesystemMismatch]))
    let replacement = DiskIdentity(helperEpoch: request.wholeDisk.helperEpoch, attachmentID: UUID(), generation: 2, bsdName: request.wholeDisk.bsdName)
    let changed = NativeFormatObservation(wholeDisk: replacement, provider: nativeTestProvider, geometry: request.geometry,
                                         scheme: .gpt, partitions: request.currentPartitions,
                                         volume: NativeVolumeProbe(bsdName: request.target.bsdName, filesystem: .fat32,
                                                                   label: "TEST", mountPath: nil, accessMode: nil,
                                                                   filesystemCapacityBytes: 100), volumeBackingDisk: replacement)
    #expect(NativeFormatVerifier.verify(plan: plan, observation: changed) == .uncertain([.attachmentChanged]))
}

@Test func independentVerificationSeparatesFormatFromWritableMount() throws {
    let request = nativeRequest(partition: true)
    let plan = try NativeFormatPlanner.plan(request, provider: nativeTestProvider)
    let observation = NativeFormatObservation(wholeDisk: request.wholeDisk, provider: nativeTestProvider,
                                              geometry: request.geometry, scheme: .gpt, partitions: request.currentPartitions,
                                              volume: NativeVolumeProbe(bsdName: request.target.bsdName, filesystem: .exfat,
                                                                        label: "TEST", mountPath: "/Volumes/TEST", accessMode: .readOnly,
                                                                        filesystemCapacityBytes: 100), volumeBackingDisk: request.wholeDisk)
    #expect(NativeFormatVerifier.verify(plan: plan, observation: observation) == .formattedButNotMountedWritable)
    let shifted = NativePartitionRecord(identity: request.currentPartitions[1].identity,
                                         extent: PartitionExtent(startBytes: 315_621_888, lengthBytes: 700_000_256, typeIdentifier: "Microsoft Basic Data"))
    let changed = NativeFormatObservation(wholeDisk: request.wholeDisk, provider: nativeTestProvider, geometry: request.geometry,
                                         scheme: .gpt, partitions: [request.currentPartitions[0], shifted],
                                         volume: observation.volume, volumeBackingDisk: request.wholeDisk)
    #expect(NativeFormatVerifier.verify(plan: plan, observation: changed) == .uncertain([.partitionLayoutChanged, .siblingChanged]))
}

@Test func plistParserRequiresObservedWritableFlagAndExactFATPersonality() throws {
    let malformed = try PropertyListSerialization.data(fromPropertyList: ["DeviceIdentifier": "disk42s1\n"],
                                                       format: .binary, options: 0)
    #expect(throws: NativeProbeError.malformed) { try NativeVolumeProbe.decode(malformed) }
    let data = try PropertyListSerialization.data(fromPropertyList: ["DeviceIdentifier": "disk42s1", "FilesystemName": "MS-DOS FAT32",
                                                                   "VolumeName": "TEST", "MountPoint": "/Volumes/TEST", "WritableVolume": false,
                                                                   "TotalSize": 1234] as [String: Any], format: .xml, options: 0)
    let probe = try NativeVolumeProbe.decode(data)
    #expect(probe.filesystem == .fat32)
    #expect(probe.accessMode == .readOnly)
    #expect(probe.filesystemCapacityBytes == 1234)
    let unobserved = try PropertyListSerialization.data(fromPropertyList: ["DeviceIdentifier": "disk42s1", "FilesystemName": "MS-DOS",
                                                                         "MountPoint": "/Volumes/TEST"], format: .binary, options: 0)
    let unknown = try NativeVolumeProbe.decode(unobserved)
    #expect(unknown.filesystem == .unknown)
    #expect(unknown.accessMode == nil)
    #expect(throws: NativeProbeError.oversized) { try NativeVolumeProbe.decode(Data(repeating: 0, count: 1_048_577)) }
}
