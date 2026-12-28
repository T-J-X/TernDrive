#!/usr/bin/env python3
"""Run real platform-independent app model sources in a temporary Linux SwiftPM package."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "Packages/MacNTFSCore"
MANIFEST = """// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "AppModelFixtures",
    targets: [
        .target(name: "DiskDomain"),
        .target(name: "BootMediaKit"),
        .target(name: "WindowsSetupKit"),
        .target(name: "DiskDiscovery", dependencies: ["DiskDomain"]),
        .target(name: "DriveHealth", dependencies: ["DiskDomain"]),
        .target(name: "TransferKit", dependencies: ["DiskDomain"]),
        .target(name: "RecoveryKit", dependencies: ["DiskDomain", "TransferKit"]),
        .target(name: "TernDrive", dependencies: ["DiskDomain", "DiskDiscovery", "TransferKit", "RecoveryKit", "BootMediaKit", "WindowsSetupKit", "DriveHealth"]),
        .testTarget(name: "AppModelChecks", dependencies: ["TernDrive", "DiskDomain", "DiskDiscovery", "TransferKit", "RecoveryKit", "BootMediaKit", "WindowsSetupKit", "DriveHealth"])
    ],
    swiftLanguageModes: [.v6]
)
"""


def stage(folder):
    """Copy production and test files verbatim. No installed service or dependency fetch is needed."""
    (folder / "Package.swift").write_text(MANIFEST)
    for module in ["DiskDomain", "DiskDiscovery", "TransferKit", "RecoveryKit", "BootMediaKit", "WindowsSetupKit", "DriveHealth", "TernDrive"]:
        (folder / "Sources" / module).mkdir(parents=True)
    for module in ["DiskDomain", "DiskDiscovery", "WindowsSetupKit", "DriveHealth"]:
        for source in (CORE / "Sources" / module).glob("*.swift"):
            if source.name not in {"DiskArbitrationEjectBackend.swift", "HelperDiskArbitrationOperations.swift",
                                   "StorageBenchmarkEngine.swift"}:
                shutil.copyfile(source, folder / "Sources" / module / source.name)
    for name in ["TransferTypes.swift", "BackupTypes.swift", "BackupJobs.swift",
                 "StorageAnalysisTypes.swift", "StorageDuplicateReview.swift"]:
        shutil.copyfile(CORE / "Sources/TransferKit" / name, folder / "Sources/TransferKit" / name)
    for name in ["BootMediaValues.swift", "ISO9660Parser.swift"]:
        shutil.copyfile(CORE / "Sources/BootMediaKit" / name, folder / "Sources/BootMediaKit" / name)
    for name in [
        "PartitionDoctor.swift", "ParallelFileCarver.swift", "RecoveryTypes.swift",
        "RecoveryImageSource.swift", "RecoveryCandidateWriter.swift", "RecoveryGallery.swift",
        "RecoveryScanGuard.swift",
    ]:
        shutil.copyfile(CORE / "Sources/RecoveryKit" / name, folder / "Sources/RecoveryKit" / name)
    for name in [
        "Composition/UpdateManager.swift",
        "Composition/FixtureLaunch.swift",
        "Composition/VolumeActionRouting.swift",
        "Features/Activity/ActivityHistory.swift",
        "Features/Backups/BackupJobState.swift",
        "Features/BootMedia/BootSourceAssessment.swift",
        "Features/BootMedia/WindowsSetupOptionsModel.swift",
        "Features/Devices/DeviceDetailModel.swift",
        "Features/DriveHealth/DriveHealthModel.swift",
        "Features/Recovery/PartitionReviewModel.swift",
        "Features/Recovery/RecoveryHistory.swift",
        "Features/Recovery/RecoveryOutputRouting.swift",
        "Features/Recovery/RecoveryGalleryModel.swift",
        "Features/StorageAnalysis/StorageAnalysisModel.swift",
    ]:
        shutil.copyfile(ROOT / "App" / name, folder / "Sources/TernDrive" / Path(name).name)
    tests = folder / "Tests/AppModelChecks"
    tests.mkdir(parents=True)
    for name in ["UpdateStreamChecks.swift", "DeviceInspectionChecks.swift", "VolumeActionRoutingChecks.swift", "VolumeAccessChecks.swift", "PartitionReviewChecks.swift",
                 "RecoveryGalleryChecks.swift", "RecoveryOutputRoutingChecks.swift", "BootSourceChecks.swift", "FixtureLaunchChecks.swift",
                 "DriveHealthModelChecks.swift", "BackupJobStateChecks.swift", "StorageAnalysisModelChecks.swift",
                 "PartitionReviewModelChecks.swift", "RecoveryHistoryObservationChecks.swift"]:
        shutil.copyfile(ROOT / "Tests/AppPresentationTests" / name, tests / name)
    shutil.copyfile(CORE / "Tests/RecoveryKitTests/SyntheticGPTFixture.swift", tests / "SyntheticGPTFixture.swift")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--device-inspection-only", action="store_true",
                        help="Run synthetic inspection, routing, recovery and local update metadata checks")
    parser.add_argument("--xunit-output", type=Path, help="Swift Testing inserts -swift-testing before the extension")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("This subset is for Linux. Run the macOS package and Xcode app checks on a Mac.")
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="terndrive-app-models-") as root:
        folder = Path(root)
        stage(folder)
        for name in ["tmp", "build", "config", "cache", "security"]:
            (folder / name).mkdir()
        command = [
            "swift", "test", "--package-path", root, "--scratch-path", str(folder / "build"),
            "--cache-path", str(folder / "cache"), "--config-path", str(folder / "config"),
            "--security-path", str(folder / "security"), "--disable-automatic-resolution", "--jobs", str(args.jobs),
            "-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-warnings-as-errors",
        ]
        if args.xunit_output:
            command += ["--xunit-output", str(args.xunit_output.absolute())]
        if args.device_inspection_only:
            command += ["--filter", r"^AppModelChecks\.(DeviceInspectionChecks|VolumeActionRoutingChecks|VolumeAccessChecks|"
                        r"RecoveryOutputRoutingChecks|BackupJobStateChecks|DriveHealthModelChecks|"
                        r"StorageAnalysisModelChecks|PartitionReviewModelChecks|RecoveryHistoryObservationChecks|"
                        r"UpdateStreamChecks)/"]
        return subprocess.run(command, cwd=root, env={**os.environ, "TMPDIR": str(folder / "tmp")}).returncode


if __name__ == "__main__":
    raise SystemExit(main())
