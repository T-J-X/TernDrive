import Foundation

/// Filled from the frozen personal-signed payload only after its exact qualification.
/// Missing or mismatched provider bytes are reported as unavailable by the inspector.
enum ReviewedDriveHealthProvider {
    static var configuration: DriveHealthProviderConfiguration? {
        guard ReviewedLocalProvider.currentHostIsQualified() else { return nil }
        return DriveHealthProviderConfiguration(
            expectedSHA256: "6d46ee3a373c8b4ae10680c8bc782cadbb197fcd88dd3fd38af40882c15e9500",
            qualified: true
        )
    }
}
