import DiskDomain

/// A closed formatter command for the retained raw partition capability at child fd 3.
/// The observed image subset does not enable privileged or physical execution.
public struct NativeDescriptorFormatPlan: Sendable {
    public let request: NativeFormatRequest
    public let provider: ProviderBuildIdentity
    public let executablePath: String
    public let arguments: [String]
    public let targetExtent: PartitionExtent
    public let requiresDurableCommitBeforeLaunch = true
    public let canTerminateAfterDestructiveLaunch = false
    public let physicalExecutionEnabled = false

    fileprivate init(request: NativeFormatRequest, provider: ProviderBuildIdentity,
                     executablePath: String, arguments: [String], targetExtent: PartitionExtent) {
        self.request = request
        self.provider = provider
        self.executablePath = executablePath
        self.arguments = arguments
        self.targetExtent = targetExtent
    }
}

/// Descriptor planning refuses unqualified tools, type changes and scope expansion.
public enum NativeDescriptorFormatError: Error, Sendable, Equatable {
    case filesystemUnqualified
    case requiresExistingPartition
    case partitionTypeChangeUnqualified
}

/// Qualified argv shape only; helper admission and exact installed-tool trust remain mandatory.
/// Keep a read-only whole-media pin and exclusive raw target lease through the child exit.
/// Release target ownership only for a separately validated mount transition.
public enum NativeDescriptorFormatPlanner {
    public static func plan(_ request: NativeFormatRequest,
                            provider: ProviderBuildIdentity) throws -> NativeDescriptorFormatPlan {
        guard request.scope == .existingPartition else {
            throw NativeDescriptorFormatError.requiresExistingPartition
        }
        guard request.filesystem == .fat32 || request.filesystem == .exfat else {
            // newfs_hfs rewrites /dev/fd/3 to /dev/r3 on the observed host.
            // APFS has no accepted inherited-descriptor creation contract.
            throw NativeDescriptorFormatError.filesystemUnqualified
        }
        let advisory = try NativeFormatPlanner.plan(request, provider: provider)
        guard let target = request.currentPartitions.first(where: { $0.identity == request.target }),
              target.extent.typeIdentifier == advisory.expectedPartitionType,
              request.reviewedTargetTypeIdentifier == nil
                || request.reviewedTargetTypeIdentifier == target.extent.typeIdentifier else {
            throw NativeDescriptorFormatError.partitionTypeChangeUnqualified
        }
        let executable: String
        let arguments: [String]
        switch request.filesystem {
        case .fat32:
            executable = "/sbin/newfs_msdos"
            arguments = ["-F", "32", "-v", request.label, "/dev/fd/3"]
        case .exfat:
            executable = "/sbin/newfs_exfat"
            // Derive layout afresh rather than inheriting stale exFAT parameters.
            arguments = ["-R", "-v", request.label, "/dev/fd/3"]
        default:
            throw NativeDescriptorFormatError.filesystemUnqualified
        }
        return NativeDescriptorFormatPlan(request: request, provider: provider,
                                          executablePath: executable, arguments: arguments,
                                          targetExtent: target.extent)
    }
}
