// swift-tools-version: 6.2
import PackageDescription

#if os(Linux)
// Contract and state-machine fixtures only. No installer executable or system service.
let package = Package(
    name: "TernDriveInstaller",
    targets: [
        .target(name: "InstallerCore", exclude: ["InstallerService.swift", "InstallerTrust.swift"]),
        .testTarget(name: "InstallerCoreTests", dependencies: ["InstallerCore"]),
    ],
    swiftLanguageModes: [.v6]
)
#else
let package = Package(
    name: "TernDriveInstaller",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "InstallTernDrive", targets: ["InstallTernDrive"])],
    targets: [
        .target(name: "InstallerCore", linkerSettings: [.linkedFramework("Security"), .linkedFramework("AppKit")]),
        .executableTarget(name: "InstallTernDrive", dependencies: ["InstallerCore"], linkerSettings: [.linkedFramework("AppKit")]),
        .testTarget(name: "InstallerCoreTests", dependencies: ["InstallerCore"]),
    ],
    swiftLanguageModes: [.v6]
)
#endif
