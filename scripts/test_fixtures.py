#!/usr/bin/env python3
"""Run TernDrive's offline Linux fixtures with disposable SwiftPM and home directories."""

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SHELL_ENTRIES = [
    "Install-TernDrive.command", "scripts/install-local.sh", "scripts/build-pkg.sh",
    "scripts/package-release.sh", "scripts/publish-update.sh",
]

# Pure Swift checks and in-memory policy suites. Keep selection explicit so
# adding a new target or a similarly named file/descriptor test cannot opt it in.
READ_ONLY_CORE = frozenset({
    # The other stream tests create real temporary images.
    "testCarveJPEG", "testCarvePNG", "testCarvePDF", "testCarveZIP", "testCarveSQLite", "testCarveMP4",
    "RecoveryScanGuardChecks", "RecoveryFinalizationChecks", "RecoveryScanCancellationChecks",
    "RecoveryJPEGWindowChecks", "RecoveryExtensionBudgetChecks", "RecoveryMarkerSearchChecks",
    "RecoveryMP4BoundaryChecks", "RecoveryLookaheadChecks", "RecoveryRecordLengthChecks",
    "RecoverySQLiteHeaderChecks",
    "GPTLayoutChecks", "RecoveryReviewBindingChecks", "PartitionDoctorMBRAndEntriesChallengeTests",
    # Only the buffer tests in PartitionDoctorTests. Image creation and repair are separate.
    "testValidGPTHeaderParsingAndCRCCheck", "testRebuildBackupHeaderFromPrimary",
    "testRebuildPrimaryHeaderFromBackup", "testAnalyzeDetectsCorruptionAndRepairability",
    "testMBRParsingValidProtective", "testMBRParsingHybrid", "testMBRParsingLegacy",
    "testMBRParsingMissingSignature", "testMBRParsingCorrupted", "testInspectMBRMultipleEEWithLegacyReturnsCorrupted",
    "testParseEntriesGuardBoundsValidation", "testDynamicEntrySectorsCalculation", "testAnalysisSynchronizationStatus",
    "StorageScanResultsChecks", "StorageAnalysisReportChecks", "StorageByteComparisonChecks",
    "StorageTraversalChecks", "StorageDuplicateReviewChecks",
    "RecoveryPublicationChecks", "MountRegistrationChecks", "TransferInterruptionChecks", "BackupMountChecks", "HelperStatusChecks", "HelperReceiptActionChecks", "HelperReceiptStateChecks",
    "BackupJobChecks", "BackupManifestChecks", "SmartEvidenceChecks",
    "DescriptorSignatureChecks", "StorageBenchmarkPolicyTests",
    "fat32ActiveTableSelectorRequiresAnExistingFAT", "fat32MirroringIgnoresSelectorAndPreservesFAT16",
    "ntfsZeroAllocationDistinguishesEmptyMappedAndContinuationExtents",
    "ntfsSparseAndCompressedFirstExtentsCheckPhysicalAllocation",
    "FlatImageAdmissionChecks", "RecoveryMountBindingChecks", "RecoveryOutputObservationChecks", "RecoveryPathChecks",
    "ManualRefreshChecks", "APFSTopologyChecks", "backupRoleProtectsPhysicalAncestorAndSibling",
    "configuredLocalDestinationUsesCurrentMountMapping", "unmappedBackupConfigurationDoesNotGuessUUID",
    "offlineBackupUncertaintyIsScopedToPotentialBackupFilesystems", "currentBackupImageProtectsItsWindowsFormattedPhysicalBacking",
    "qualifiedBackupPreferencesCorrelateConfigurationIDToActualVolumeUUID", "ordinaryUnmappedImageDoesNotGloballyProtectUnrelatedPhysicalDisk",
    "missingAPFSBackingStoreFailsClosed", "unreadableFilesystemDoesNotEraseKnownPartitionTopology",
    "linuxFilesystemRecognitionPreservesBackupUncertainty", "boundLinuxSuperblockExcludesOnlyUnrelatedOfflineBackup",
    "partitionExtentComesFromIOMediaNotRoundedFilesystemSize", "hardwareProductIsSeparateFromVolumeLabelAndPartitionContent",
    "fileVaultKeyProtectsEncryptedAPFSWithoutEncryptionKey",
    "NTFSInspectionChecks", "ntfsProbeRecognizesValidVBR", "ntfsProbeRejectsCorruptedSignatures",
    "ntfsProbeRejectsConflictingLegacyGeometryThroughDiscovery",
    "boundedFilesystemProbeRecognizesNTFSFromPrefix", "ntfsFileRecordEncodingCoversEveryByte",
    "ntfsProbeChecksIndexBufferGeometry", "ntfsProbeRequiresDistinctInBoundsRecordLocations",
    "testFixupArrayUnpackValidAndDetectsTornWrites", "ntfsFixupStrideIsIndependentOfLogicalSectorSize",
    "testRunlistDecoderContiguousAndSparse", "testParseResidentStandardInformationAndFileName",
    "ntfsStandardInformationDistinguishesLegacyAndExtendedFields",
    "ntfsRecordDoesNotSupplyWritableQualification", "ntfsBufferReadsAndFixupsAreRecordRelative",
    "ntfsRunlistsRequireCompleteRepresentableExtents",
    "ntfsAttributesStayWithinTheirOwnHeaderAndUsedBytes",
    "ntfsNonresidentDataPropagatesInvalidMappingPairs", "ntfsContinuationExtentsDoNotPublishStreamSizes",
    "ntfsRejectsInvalidAttributeResidencyAndOverlappingMappings",
    "ntfsRejectsTruncatedOrContradictoryMetadata", "exfatRegionChecksumsMatchIndependentVectors",
    "exfatRegionChecksEveryChecksumWordAndExtendedSignature",
    "exfatRegionSeparatesStaleReportsFromProtectedParameters",
    "exfatRegionRequiresIndependentPartitionBounds",
    "inspectionBindsPartitionGeometryParentAndRegistryBeforeReading",
    "inspectionRefusesUncertainTopologyGeometryAndProtection",
    "inspectionRejectsMissingAndConflictingHeaders", "inspectionDiscardsAReplacedAttachmentDuringRead",
    "inspectionRequiresVerifiedExFATHeaderFromCatalogProbe",
    "inspectionReadRangesFollowOnlyTheSelectedGeometry",
    # These methods inject all discovery, mount and eject callbacks.
    "startupAppearanceBurstGetsBoundedCoherentRefreshRetry",
    "diskEventCancelsObsoleteInspectionAndRetriesWithoutInstallingItsFailure",
    "initialAppearanceEventsSettleBeforeImmediateRefreshStartsItsProbe",
    "stopDuringInitialSettlingNeverStartsAProbe", "cancellingSettlingCallerDoesNotPreventOtherRefreshes",
    "cancelledFlightRetainsOwnershipAndInitialInvalidationDoesNotFinishLoading",
    "refreshResumingAfterSettlementUsesAnotherCallersCoherentCache",
    "completedFailedProbeEndsInitialLoadingWithoutGrantingAdmission",
    "stoppingCatalogDrainsCancellationResistantFlightWithoutInstallingIt",
    "briefCoherentCacheNeverSurvivesADiskEvent",
    "disappearanceImmediatelyRemovesDescendantsAndReattachmentGetsNewIdentity",
    "unnamedChangeRetiresMountEvenWhenTheNextObservationLooksIdentical",
    "eventGapInvalidatesEveryAttachmentAndRemountRetiresMountIdentity",
    "coherentMountObservationRemainsCurrentWhenOnlyOfflineBackupMappingIsIncomplete",
    "busyUnmountNeverDispatchesEject", "protectedDiskNeverReachesOSBackend",
    "changedAttachmentAfterUnmountNeverDispatchesEject", "remountedDescendantPreventsEjection",
    "onlySuccessfulOSEjectReportsSafeRemoval", "pendingUnmountIsUncertainAndDoesNotDispatchEject",
    "cancellationDuringUnmountWaitsForOSAndDoesNotEject", "unknownFilesystemDoesNotHideCurrentMountFromEjectCheck",
    "readOnlyNativeMountMustBeObservedOnOriginalAttachment", "newNTFSMountsCannotSelectAnUnqualifiedProvider",
    "unexpectedWritableMountGetsNormalUnmountAndNoSuccess", "readOnlyFallbackCannotBeReportedAsWritable",
    "changedAttachmentAfterMountCannotReceiveCleanup", "volumeUnmountSuccessIsVerifiedAndBusyDoesNotClaimRemoval",
    "unknownAPFSEncryptionCannotReachNativeMount",
    "catalogReplacesMountIdentityWhenPathBytesChange",
    "invalidOrDuplicateBSDLocatorsAreRejected", "localMountNamesRequireBoundedLosslessBytes",
    "missingDetailAndMountMismatchCannotPassProtection", "DriveHealthTests",
    "FATProbeRequiresConsistentGeometryAndTableCapacity",
    "FATMagicOrLabelAloneCannotResolveBackupUncertainty", "testFAT32BPBInspectionAndTelemetry",
    "testExFATVBRInspectionCleanAndDirty", "testFAT32BPBCorruptionsAndBoundaries",
    "testExFATVBRCorruptionsAndBoundaries", "testSwift6ConcurrencyAndSendableSafety",
    "fatRecognitionNeedsIndependentBounds", "exfatRejectsInvalidUsageRevisionAndHeapGeometry",
    "bitlockerBoundedProbeCombinesExistingHeadersWithoutChoosingConflicts",
    "bitlockerBoundedRawHeaderOnlyExcludesUnrelatedOfflineDestination", "FinderVolumeSelectionTests",
    "TransferDestinationPolicyTests", "CopyDestinationPolicyTests", "SafetyPolicyTests",
    "GeometryAndLabelTests", "WholeDeviceSelectionTests", "PreparedPlanTests",
    "NTFSProviderPolicyTests", "NTFSMountLabelTests", "NativeGPTLayoutTests",
    "descriptorPartitionPlansHaveOnlyFixedFDOperand", "descriptorPlansCannotChangeGPTTypeEvenWhenReviewed",
    "descriptorPlansRejectUnqualifiedToolsAndScopeExpansion", "formatterSuccessCannotHideFAT16OrAttachmentReplacement",
    "independentVerificationSeparatesFormatFromWritableMount", "matchingButIncompleteNTFSIdentitiesDoNotQualify",
    "matchingObsoleteCommandEvidenceCannotEnableMounts", "nativeMountHasNoNTFSWriteOrForcePath",
    "nativePhysicalOperationsRemainUnavailableAfterPlanning", "partitionNeverWidensToWholeErase",
    "partitionTypeChangeRequiresReview", "plistParserRequiresObservedWritableFlagAndExactFATPersonality",
    "qualificationCannotOverrideInvalidSectorGeometry", "unsafeFATLabelsAreRejected",
    "unsupportedGeometryDoesNotUseFormatterDefaults", "wholeDiskCannotPromiseAnArbitraryReviewedLayout",
})
READ_ONLY_APP = frozenset({
    "DeviceInspectionChecks", "VolumeActionRoutingChecks", "VolumeAccessChecks", "RecoveryOutputRoutingChecks", "BackupJobStateChecks",
    "DriveHealthModelChecks", "StorageAnalysisModelChecks", "PartitionReviewModelChecks",
    "RecoveryHistoryObservationChecks", "UpdateStreamChecks",
})


def swift_result(report, name, required=None):
    # SwiftPM may create separate XCTest and Swift Testing documents. The
    # portable suites all use Swift Testing. Never count an empty XCTest run.
    path = report / f"{name}-swift-testing.xml"
    if not path.exists():
        path = report / f"{name}.xml"
    root = ET.parse(path).getroot()
    suites = list(root.iter("testsuite"))
    totals = {key: sum(int(s.get(key, "0")) for s in suites)
              for key in ("tests", "errors", "failures", "skipped")}
    cases = list(root.iter("testcase"))
    if not cases or totals["tests"] != len(cases) or any(totals[key] for key in ("errors", "failures", "skipped")):
        raise ValueError(f"{path.name} has missing, failed or skipped cases: {totals}")
    by_target = {}
    seen = set()
    for case in cases:
        target, _, suite = case.get("classname", "").partition(".")
        seen.add(suite or case.get("name", "").partition("(")[0])
        by_target[target] = by_target.get(target, 0) + 1
    if required is not None and seen != required:
        raise ValueError(f"{name} selection changed. Missing {sorted(required - seen)}, unexpected {sorted(seen - required)}")
    return {"passed": len(cases), "skipped": 0, "targets": by_target}


def python_result(log):
    count = re.search(r"^Ran (\d+) tests? in ", log, re.MULTILINE)
    outcome = re.search(r"^OK(?: \(skipped=(\d+)\))?$", log, re.MULTILINE)
    if not count or not outcome or not int(count[1]):
        raise ValueError("Expected a successful, nonempty unittest run")
    skipped = int(outcome[1] or 0)
    return {"passed": int(count[1]) - skipped, "skipped": skipped}


def check_helper_protocol():
    # The signed installer stages its own standalone Swift package. It cannot
    # import MacNTFSCore, so verify its expected protocol against the source.
    helper = ROOT / "Packages/MacNTFSCore/Sources/OperationContracts/HelperProtocol.swift"
    installer = ROOT / "LocalSetup/Installer/Sources/InstallerCore/InstallerContract.swift"
    versions = re.findall(r"^public enum HelperProtocolIdentity \{\s+public static let version = ([0-9]+)$",
                          helper.read_text(encoding="utf-8"), re.MULTILINE)
    expected = re.findall(r"^    static let helperProtocolVersion = ([0-9]+)$",
                          installer.read_text(encoding="utf-8"), re.MULTILINE)
    if len(versions) != 1 or versions != expected or int(versions[0]) < 1:
        raise ValueError("The new app and the standalone installer must agree on the helper protocol")
    return versions[0]


def run_all(work, report, jobs, native_read_only=False):
    # Allowlist the environment. Do not inherit live device proof flags, test
    # filters, signing variables, shell startup hooks or package settings.
    env = {"PATH": os.environ["PATH"], "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8"}
    for key, name in [("HOME", "home"), ("TMPDIR", "tmp"), ("XDG_CACHE_HOME", "cache"),
                      ("CLANG_MODULE_CACHE_PATH", "modules")]:
        path = work / name
        path.mkdir()
        env[key] = str(path)
    env["SWIFTPM_MODULECACHE_OVERRIDE"] = env["CLANG_MODULE_CACHE_PATH"]
    results = {}

    def run(name, command):
        print(f"Running {name}", flush=True)
        log = report / f"{name}.log"
        with log.open("x", encoding="utf-8") as stream:
            print("$", shlex.join(command), file=stream, flush=True)
            outcome = subprocess.run(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                     stdout=stream, stderr=subprocess.STDOUT)
        output = log.read_text(encoding="utf-8", errors="replace")
        if outcome.returncode:
            print(output[-3000:], file=sys.stderr)
            raise RuntimeError(f"{name} exited with {outcome.returncode}")
        return output

    run("swift-version", ["swift", "--version"])
    print(f"App and installer helper protocol  {check_helper_protocol()}", flush=True)
    for entry in SHELL_ENTRIES:
        run(f"syntax-{Path(entry).stem}", ["/bin/bash", "-n", entry])
    for name, arguments in [("setup-help", ["--help"]), ("setup-plan", ["--dry-run"]),
                            ("discovery-plan", ["--ad-hoc", "--dry-run"])]:
        output = run(name, ["./Install-TernDrive.command", *arguments])
        if "--dry-run" in arguments and "[Dry-Run]" not in output:
            raise ValueError(f"{name} did not confirm dry run")
        if name == "setup-plan" and "requires an existing protected app for the Finder alias" not in output:
            raise ValueError("The personal setup plan omitted the existing protected alias target requirement")
        if name == "discovery-plan" and "discovery-only" not in output:
            raise ValueError("The ad hoc plan omitted its discovery-only scope")
        if "--dry-run" in arguments and "Signing, installer readiness and installation have not been verified" not in output:
            raise ValueError(f"{name} omitted the installation verification limit")

    python = [sys.executable, "-IB"]
    python_suites = [("release", "Tests/Release", "test_*.py"),
                     ("packaging", "LocalSetup/Installer/Tests", "test_packaging.py")]
    if native_read_only:
        # No file-backed packaging cases, signing tools or artifact fixtures.
        output = run("bundle-metadata", [*python, "LocalSetup/Installer/Tests/test_packaging.py",
                                         "BundleMetadataTests", "-v"])
        results["bundle-metadata"] = python_result(output)
        if results["bundle-metadata"]["skipped"]:
            raise ValueError("Unexpected skip in bundle metadata checks")
        python_suites = [("update-contract", "Tests/Release", "test_update_contract.py")]
    for name, folder, pattern in python_suites:
        output = run(name, [*python, "-m", "unittest", "discover", "-v", "-s", folder, "-p", pattern])
        results[name] = python_result(output)
        # Only the CryptoKit signature fixture is expected to skip on Linux.
        allowed = 1 if name == "release" and "skipped 'CryptoKit needs a Mac'" in output else 0
        if results[name]["skipped"] != allowed:
            raise ValueError(f"Unexpected skip in {name}")

    for name, package in [("core", "Packages/MacNTFSCore"), ("installer", "LocalSetup/Installer"),
                          ("app-models", None)]:
        required = None
        options = ["--jobs", str(jobs), "--xunit-output", str(report / f"{name}.xml")]
        if package is None:
            if native_read_only:
                required = READ_ONLY_APP
                options.append("--device-inspection-only")
            command = [*python, "scripts/test_app_models.py", *options]
        else:
            if native_read_only and name == "installer":
                # Linux excludes InstallerTrust, InstallerService and the executable.
                # This actor only records method names in memory.
                required = {"InstallerFlowTests"}
                options += ["--filter", r"^InstallerCoreTests\.InstallerFlowTests/"]
            elif native_read_only:
                required = READ_ONLY_CORE
                modules = ("DiskDiscoveryTests|DiskDomainTests|FilesystemProvidersTests|TransferKitTests|"
                           "DriveHealthTests|RecoveryKitTests|OperationContractsTests")
                names = "|".join(sorted(required))
                options += ["--filter", rf"^({modules})\.({names})(\(|/)"]
            scratch = work / name
            command = ["swift", "test", "--package-path", package, "--disable-automatic-resolution",
                       "--scratch-path", str(scratch / "swift"), "--cache-path", str(scratch / "cache"),
                       "--config-path", str(scratch / "config"), "--security-path", str(scratch / "security"),
                       "-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-warnings-as-errors", *options]
        run(name, command)
        results[name] = swift_result(report, name, required)

    totals = {key: sum(result[key] for result in results.values()) for key in ("passed", "skipped")}
    summary = {"platform": sys.platform, "suites": results, "total": totals}
    if native_read_only:
        summary["scope"] = "native-read-only"
    (report / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    for name, result in results.items():
        print(f"{name}  {result['passed']} passed, {result['skipped']} skipped")
    print(f"Total  {totals['passed']} passed, {totals['skipped']} skipped")
    print("These are Linux fixtures only. Run scripts/release_preflight.py separately to check release metadata.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--native-read-only", action="store_true",
                        help="Limit execution to metadata, path policy, device model and launcher dry-run checks")
    parser.add_argument("--report-dir", type=Path, help="Keep logs and test XML in a new directory")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("On macOS use the full package and Xcode checks. This subset is Linux-only.")
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="terndrive-fixtures-") as root:
        work = Path(root)
        report = args.report_dir.absolute() if args.report_dir else work / "reports"
        report.mkdir(parents=True, exist_ok=False)
        if args.report_dir:
            print(f"Reports  {report}")
        run_all(work, report, args.jobs, args.native_read_only)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, ET.ParseError) as error:
        sys.exit(str(error))
