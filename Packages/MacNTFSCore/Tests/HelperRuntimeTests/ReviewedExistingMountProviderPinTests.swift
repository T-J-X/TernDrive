import DiskDomain
import Testing
@testable import HelperRuntime

@Suite struct ReviewedExistingMountProviderPinTests {
    @Test func linuxVolumeIconPinsUseTheStagedManifestDestinations() {
        let candidates = ReviewedExistingMountProviders.candidates
        let ext = candidates.first { $0.backend.supports(.ext2) }
        let btrfs = candidates.first { $0.backend.supports(.btrfs) }
        #expect(ext?.backend.supports(.ext2) == true)
        #expect(btrfs?.backend.supports(.btrfs) == true)

        func volumeIconPaths(_ configuration: ExistingMountProviderConfiguration?) -> Set<String> {
            Set((configuration?.dependencies ?? []).compactMap { artifact in
                guard case .volumeIcon = artifact.kind else { return nil }
                return artifact.path
            })
        }

        #expect(volumeIconPaths(ext) == Set([
            "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT2.icns",
            "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT3.icns",
            "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT4.icns",
        ]))
        #expect(volumeIconPaths(btrfs) == Set([
            "/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/resources/BTRFS.icns",
        ]))
    }
}
