// swift-tools-version: 6.2
import PackageDescription

#if os(Linux)
// Fixture tests only. No device I/O, live discovery, helper or installable products.
// Keep the macOS production graph and its full qualification suite separate.
let package = Package(
    name: "MacNTFSCore",
    targets: [
        .target(name: "LocalTrust", exclude: ["ProtectedInstallation.swift"]),
        // Compile the request allowlist only. No XPC or privileged client code runs on Linux.
        .target(name: "HelperClient", dependencies: ["LocalTrust", "OperationContracts"], path: "Sources/HelperClient/Policy"),
        .testTarget(name: "LocalTrustTests", dependencies: ["LocalTrust", "HelperClient", "OperationContracts"]),
        .target(name: "DiskDomain"),
        .target(name: "DiskDiscovery", dependencies: ["DiskDomain"], exclude: [
            "DiskArbitrationEjectBackend.swift", "HelperDiskArbitrationOperations.swift",
        ]),
        .target(name: "FilesystemProviders", dependencies: ["DiskDomain"], exclude: [
            "Native/NativeDeviceLease.swift", "NTFS/NTFSInstallationInspection.swift",
        ]),
        .target(name: "DriveHealth", dependencies: ["DiskDomain"], exclude: ["StorageBenchmarkEngine.swift"]),
        .target(name: "BitLockerAccess", dependencies: ["DiskDomain"]),
        .target(name: "WindowsSetupKit"),
        .target(name: "BootMediaKit", exclude: [
            "BootArchive.swift", "BootFAT32Image.swift", "BootImageValidator.swift",
            "BootMediaIO.swift", "BootMediaService.swift",
        ]),
        .target(name: "RecoveryKit", dependencies: ["DiskDomain"], exclude: [
            "RecoveryCoordinator.swift", "RecoveryFileSystem.swift", "RecoveryProvider.swift",
        ]),
        // Destination policy and mount admission only. No filesystem or transfer jobs.
        .target(name: "TransferKit", dependencies: ["DiskDomain"], exclude: [
            "BackupCoordinator.swift", "BackupTypes.swift", "BackupWorker.swift",
            "StorageAnalysisService.swift", "StorageAnalysisTypes.swift", "StorageAnalysisWorker.swift",
            "TransferCoordinator.swift", "TransferExistingNTFSQualification.swift", "TransferFileSystem.swift",
            "TransferNTFSQualification.swift", "TransferWorker.swift",
        ]),
        .target(name: "OperationContracts", dependencies: ["DiskDomain", "DriveHealth", "BitLockerAccess", "BootMediaKit"],
                exclude: ["PlanFingerprint.swift"]),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit", "DiskDomain"], exclude: [
            "BackupTests.swift", "ExistingNTFSCaptureTests.swift", "HardLinkPublicationTests.swift",
            "StorageAnalysisTests.swift", "TransferTests.swift",
        ]),
        .testTarget(name: "OperationContractsTests", dependencies: ["OperationContracts", "DiskDomain"]),
        .testTarget(name: "DiskDomainTests", dependencies: ["DiskDomain"]),
        .testTarget(name: "DiskDiscoveryTests", dependencies: ["DiskDiscovery", "DiskDomain"], exclude: [
            "Fixtures", "InspectionProcessTests.swift", "OwnedImageEjectTests.swift",
        ]),
        .testTarget(name: "FilesystemProvidersTests", dependencies: ["FilesystemProviders", "DiskDomain"]),
        .testTarget(name: "DriveHealthTests", dependencies: ["DriveHealth", "DiskDomain"], exclude: [
            "StorageBenchmarkEngineDeviceSafetyChallengeTests.swift",
            "StorageBenchmarkEngineEmpiricalChallengeTests.swift", "StorageBenchmarkEngineTests.swift",
        ]),
        .testTarget(name: "BitLockerAccessTests", dependencies: ["BitLockerAccess", "DiskDomain"]),
        .testTarget(name: "WindowsSetupKitTests", dependencies: ["WindowsSetupKit"]),
        .testTarget(name: "BootMediaKitTests", dependencies: ["BootMediaKit"], exclude: ["BootMediaKitTests.swift"]),
        .testTarget(name: "RecoveryKitTests", dependencies: ["RecoveryKit", "DiskDomain"], exclude: [
            "RecoveryAdmissionTests.swift", "RecoveryOwnedImageTests.swift",
        ]),
    ],
    swiftLanguageModes: [.v6]
)
#else
let package = Package(
    name: "MacNTFSCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "BootMediaKit", targets: ["BootMediaKit"]),
        .library(name: "WindowsSetupKit", targets: ["WindowsSetupKit"]),
        .library(name: "RecoveryKit", targets: ["RecoveryKit"]),
        .library(name: "BitLockerAccess", targets: ["BitLockerAccess"]),
        .library(name: "DriveHealth", targets: ["DriveHealth"]),
        .library(name: "DiskDomain", targets: ["DiskDomain"]),
        .library(name: "DiskDiscovery", targets: ["DiskDiscovery"]),
        .library(name: "FilesystemProviders", targets: ["FilesystemProviders"]),
        .library(name: "OperationContracts", targets: ["OperationContracts"]),
        .library(name: "HelperClient", targets: ["HelperClient"]),
        .library(name: "TransferKit", targets: ["TransferKit"]),
        .library(name: "HelperRuntime", targets: ["HelperRuntime"]),
        .executable(name: "MacNTFSProbe", targets: ["MacNTFSProbe"]),
    ],
    targets: [
        .target(name: "DiskDomain"),
        .target(name: "DiskDiscovery", dependencies: ["DiskDomain", "NativeDeviceIO"],
                linkerSettings: [.linkedFramework("DiskArbitration"), .linkedFramework("IOKit")]),
        .target(name: "NativeDeviceIO"),
        .target(name: "FilesystemProviders", dependencies: ["DiskDomain", "NativeDeviceIO"],
                linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "BootMediaKit"),
        .target(name: "WindowsSetupKit"),
        .target(name: "RecoveryKit", dependencies: ["DiskDomain", "TransferKit"]),
        .target(name: "BitLockerAccess", dependencies: ["DiskDomain"]),
        .target(name: "DriveHealth", dependencies: ["DiskDomain"]),
        .target(name: "OperationContracts", dependencies: ["DiskDomain", "DriveHealth", "BitLockerAccess", "BootMediaKit"]),
        .target(name: "LocalTrust", linkerSettings: [.linkedFramework("Security")]),
        .target(name: "HelperClient", dependencies: ["DiskDomain", "OperationContracts", "LocalTrust", "BitLockerAccess", "BootMediaKit"],
                linkerSettings: [.linkedFramework("Security"), .linkedFramework("ServiceManagement")]),
        .target(name: "TransferKit", dependencies: ["DiskDomain"]),
        .target(name: "HelperRuntime", dependencies: [
            "DiskDomain", "DiskDiscovery", "OperationContracts", "LocalTrust", "FilesystemProviders", "DriveHealth", "BitLockerAccess", "BootMediaKit", "NativeDeviceIO",
        ], linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("Security")]),
        .executableTarget(name: "MacNTFSProbe", dependencies: ["DiskDomain", "DiskDiscovery", "TransferKit"]),
        .testTarget(name: "BootMediaKitTests", dependencies: ["BootMediaKit"]),
        .testTarget(name: "WindowsSetupKitTests", dependencies: ["WindowsSetupKit"]),
        .testTarget(name: "RecoveryKitTests", dependencies: ["RecoveryKit", "DiskDomain", "TransferKit"]),
        .testTarget(name: "BitLockerAccessTests", dependencies: ["BitLockerAccess", "DiskDomain"]),
        .testTarget(name: "DriveHealthTests", dependencies: ["DriveHealth", "DiskDomain"]),
        .testTarget(name: "DiskDomainTests", dependencies: ["DiskDomain"]),
        .testTarget(name: "DiskDiscoveryTests", dependencies: ["DiskDiscovery", "DiskDomain", "FilesystemProviders"],
                    exclude: ["Fixtures"]),
        .testTarget(name: "FilesystemProvidersTests", dependencies: ["FilesystemProviders", "DiskDomain"]),
        .testTarget(name: "OperationContractsTests", dependencies: ["OperationContracts", "DiskDomain"]),
        .testTarget(name: "LocalTrustTests", dependencies: ["LocalTrust", "HelperClient", "OperationContracts"]),
        .testTarget(name: "HelperRuntimeTests", dependencies: ["HelperRuntime", "OperationContracts", "DiskDomain", "LocalTrust"]),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit", "DiskDomain"]),
    ],
    swiftLanguageModes: [.v6]
)
#endif
