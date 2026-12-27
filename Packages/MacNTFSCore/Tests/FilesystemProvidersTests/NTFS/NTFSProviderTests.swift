import DiskDomain
import Testing
@testable import FilesystemProviders

private let engine = ProviderBuildIdentity(identifier: "ntfs-3g", version: "fixture", digest: String(repeating: "a", count: 64))
private let bridge = ProviderBuildIdentity(identifier: "macfuse", version: "fixture", digest: String(repeating: "b", count: 64))
private let host = NTFSHostIdentity(operatingSystemBuild: "26A428", architecture: "arm64")
private let geometry = DiskGeometry(sizeBytes: 64 * 1_024 * 1_024, logicalSectorSize: 512, physicalSectorSize: 4_096)
private let stack = NTFSStackIdentity(engine: engine, bridge: bridge, backend: .fskit, host: host)

private func qualified(
    installedStack: NTFSStackIdentity = stack,
    evidenceStack: NTFSStackIdentity = stack,
    checks: Set<NTFSQualificationCheck> = Set(NTFSQualificationCheck.allCases),
    engineInstallation: NTFSInstallationState = .protectedAndValidated,
    bridgeInstallation: NTFSInstallationState = .protectedAndValidated,
    approval: NTFSApprovalState = .approved,
    competingMount: Bool = false
) -> NTFSProviderState {
    NTFSProviderState(
        engine: engineInstallation, bridge: bridgeInstallation, approval: approval,
        stack: installedStack,
        qualification: NTFSQualification(
            stack: evidenceStack, passedChecks: checks,
            sectorProfiles: [NTFSSectorProfile(logical: 512, physical: 4_096)], minimumBytes: geometry.sizeBytes,
            maximumBytes: geometry.sizeBytes, evidenceReference: "synthetic-test-only"
        ), competingMount: competingMount
    )
}

@Suite("NTFS provider qualification and fixed commands")
struct NTFSProviderPolicyTests {
@Test func protectedNTFSPathHintsNeverQualifyWriting() {
    let macFUSE = "/Library/Filesystems/macfuse.fs"
    for enginePath in [
        "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8/bin/ntfs-3g",
        "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/bin/ntfs-3g"
    ] {
        let fixture = Set([enginePath, macFUSE])
        let inspection = NTFSInstallationInspector.inspect(exists: fixture.contains)
        #expect(inspection.engineCandidatePaths == [enginePath])
        #expect(inspection.hasTernDriveEngineCandidate)
        #expect(inspection.hasMacFUSECandidate)
        let state = inspection.providerState
        #expect(state.engine == .untrusted && state.bridge == .untrusted)
        #expect(state.approval == .unknown && state.stack == nil && state.qualification == nil)
        #expect(!state.competingMount)
        #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: state,
                    geometry: geometry, health: .cleanSupported) == .unavailable(.untrustedInstallation))
    }
}

@Test func missingExternalAndLegacyNTFSPathHintsRemainDistinct() {
    let missing = NTFSInstallationInspector.inspect { _ in false }
    #expect(missing.providerState.engine == .missing && missing.providerState.bridge == .missing)
    #expect(!missing.hasTernDriveEngineCandidate && !missing.hasMacFUSECandidate)

    let paths = Set(["/opt/homebrew/bin/ntfs-3g", "/Library/Filesystems/osxfuse.fs",
                     "/Library/Filesystems/tuxera_ntfs.fs"])
    let external = NTFSInstallationInspector.inspect(exists: paths.contains)
    #expect(!external.hasTernDriveEngineCandidate && !external.hasMacFUSECandidate)
    #expect(external.providerState.engine == .untrusted && external.providerState.bridge == .untrusted)
    #expect(external.providerState.competingMount)
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: external.providerState,
                geometry: geometry, health: .cleanSupported) == .unavailable(.untrustedInstallation))
}

@Test func missingStackNeverEnablesWriting() {
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: .unavailable,
                geometry: geometry, health: .cleanSupported) == .unavailable(.engineMissing))
    let state = NTFSProviderState(engine: .protectedAndValidated, bridge: .protectedAndValidated,
                                 approval: .approved, stack: stack, qualification: nil)
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: state,
                geometry: geometry, health: .cleanSupported) == .unavailable(.unqualifiedStack))
}

@Test(arguments: NTFSVolumeHealth.allCases.filter { $0 != .cleanSupported })
func everyUnsafeHealthStateRefusesWriting(health: NTFSVolumeHealth) {
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(), geometry: geometry,
                                      health: health) == .unavailable(.unsafeVolume(health)))
    #expect(throws: NTFSCommandPolicyError.unsafeVolume(health)) {
        try NTFSCommandPolicy.mount(readOnly: false, health: health, backend: .fskit,
                                    userID: 501, groupID: 20)
    }
}

@Test func formatEvidenceCannotEnableFinderWriting() {
    let checks = NTFSReadinessPolicy.requiredChecks(for: .format)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: qualified(checks: checks),
                geometry: geometry, health: .encrypted) == .available)
    let writing = NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(checks: checks),
                                              geometry: geometry, health: .cleanSupported)
    #expect(writing != .available)
}

@Test func formatQualificationDoesNotRequireAnInstalledBridge() {
    let engineOnly = NTFSStackIdentity(engine: engine, bridge: nil, backend: nil, host: host)
    let state = qualified(installedStack: engineOnly, evidenceStack: engineOnly,
                          checks: NTFSReadinessPolicy.requiredChecks(for: .format),
                          bridgeInstallation: .missing, approval: .unknown)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: state, geometry: geometry,
                                       health: .unknown) == .available)
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: state, geometry: geometry,
                                       health: .cleanSupported) == .unavailable(.bridgeMissing))
}

@Test func existingVolumeWritingDoesNotRequireFormatterQualification() {
    let checks = NTFSReadinessPolicy.requiredChecks(for: .mountReadWrite)
    #expect(!checks.contains(.formatAndLayout))
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(checks: checks),
                geometry: geometry, health: .cleanSupported) == .available)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: qualified(checks: checks),
                geometry: geometry, health: .cleanSupported) == .unavailable(.missingChecks([.formatAndLayout])))
}

@Test func sectorProfilesDoNotAdmitUntestedCrossProducts() {
    let evidence = NTFSQualification(
        stack: stack, passedChecks: Set(NTFSQualificationCheck.allCases),
        sectorProfiles: [NTFSSectorProfile(logical: 512, physical: 512),
                         NTFSSectorProfile(logical: 4_096, physical: 4_096)],
        minimumBytes: geometry.sizeBytes, maximumBytes: geometry.sizeBytes,
        evidenceReference: "synthetic-test-only"
    )
    let state = NTFSProviderState(engine: .protectedAndValidated, bridge: .protectedAndValidated,
                                 approval: .approved, stack: stack, qualification: evidence)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: state, geometry: geometry,
                health: .cleanSupported) == .unavailable(.unqualifiedGeometry))
    let unknown = DiskGeometry(sizeBytes: geometry.sizeBytes, logicalSectorSize: 512, physicalSectorSize: nil)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: state, geometry: unknown,
                health: .cleanSupported) == .unavailable(.unqualifiedGeometry))
}

@Test(arguments: NTFSReadinessPolicy.requiredChecks(for: .mountReadWrite))
func eachWritableQualificationCheckIsMandatory(check: NTFSQualificationCheck) {
    let state = qualified(checks: Set(NTFSQualificationCheck.allCases).subtracting([check]))
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: state, geometry: geometry,
                       health: .cleanSupported) == .unavailable(.missingChecks([check])))
}

@Test func changedHostEngineBridgeOrBackendInvalidatesQualification() {
    let variants = [
        NTFSStackIdentity(engine: engine, bridge: bridge, backend: .kernel, host: host),
        NTFSStackIdentity(engine: engine, bridge: bridge, backend: .fskit,
                          host: NTFSHostIdentity(operatingSystemBuild: "changed", architecture: "arm64")),
        NTFSStackIdentity(engine: ProviderBuildIdentity(identifier: "ntfs-3g", version: "changed", digest: "changed"),
                          bridge: bridge, backend: .fskit, host: host),
        NTFSStackIdentity(engine: engine, bridge: ProviderBuildIdentity(identifier: "macfuse", version: "changed", digest: "changed"),
                          backend: .fskit, host: host),
        NTFSStackIdentity(engine: engine, bridge: bridge, backend: .fskit, host: host,
                          configurationRevision: NTFSCommandPolicy.configurationRevision + 1)
    ]
    for variant in variants {
        #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(installedStack: variant),
                    geometry: geometry, health: .cleanSupported) == .unavailable(.changedStack))
    }
}

@Test func installedUntrustedAndCompetingProvidersFailClosed() {
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(engineInstallation: .untrusted),
                geometry: geometry, health: .cleanSupported) == .unavailable(.untrustedInstallation))
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(approval: .required),
                geometry: geometry, health: .cleanSupported) == .unavailable(.approvalRequired))
    #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: qualified(competingMount: true),
                geometry: geometry, health: .cleanSupported) == .unavailable(.conflictingMount))
}

@Test func geometryQualificationIsNotATheoreticalMaximum() {
    let untested = DiskGeometry(sizeBytes: geometry.sizeBytes * 2, logicalSectorSize: 512, physicalSectorSize: 4_096)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: qualified(), geometry: untested,
                                       health: .unknown) == .unavailable(.unqualifiedGeometry))
    let unknown = DiskGeometry(sizeBytes: geometry.sizeBytes, logicalSectorSize: 0, physicalSectorSize: 0)
    #expect(NTFSReadinessPolicy.evaluate(.format, state: qualified(), geometry: unknown,
                                       health: .unknown) == .unavailable(.unqualifiedGeometry))
}

@Test func workerProposalDisablesRecoveryAndBroadDefaultAccess() throws {
    let proposal = try NTFSCommandPolicy.mount(readOnly: false, health: .cleanSupported,
                                               backend: .fskit, userID: 501, groupID: 20)
    let options = try #require(proposal.arguments.compactMap { argument -> String? in
        guard case let .literal(value) = argument, value.contains(",") else { return nil }
        return value
    }.first)
    let fixed = Set(options.split(separator: ",").map(String.init))
    #expect(fixed.isSuperset(of: ["rw", "norecover", "no_def_opts", "no_detach", "backend=fskit", "uid=501", "gid=20", "usermapping=/dev/null"]))
    #expect(fixed.isDisjoint(with: ["recover", "remove_hiberfile", "force", "allow_other", "nonempty"]))
    #expect(proposal.arguments.suffix(2) == [.admittedPartitionDevice, .protectedMountpoint])
    #expect(proposal.requiredWorkerUID == 501)
    #expect(proposal.requiresDurableMutationBoundary)
    #expect(throws: NTFSCommandPolicyError.invalidUser) {
        try NTFSCommandPolicy.mount(readOnly: false, health: .cleanSupported, backend: .fskit, userID: 0, groupID: 0)
    }
}

@Test func partitionFormatterHasExplicitGeometryAndNoForceOption() throws {
    let proposal = try NTFSCommandPolicy.formatPartition(geometry: geometry, partitionStartSector: 2_048, label: "DATA")
    #expect(proposal.arguments.contains(.literal("--sector-size")))
    #expect(proposal.arguments.contains(.literal("512")))
    #expect(proposal.arguments.contains(.literal("--partition-start")))
    #expect(proposal.arguments.contains(.literal("2048")))
    #expect(proposal.arguments.contains(.admittedPartitionDevice))
    #expect(!proposal.arguments.contains(.literal("--force")))
    #expect(proposal.requiresDurableMutationBoundary)
    #expect(throws: NTFSCommandPolicyError.invalidPartitionStart) {
        try NTFSCommandPolicy.formatPartition(geometry: geometry, partitionStartSector: UInt64.max, label: "DATA")
    }
    #expect(throws: NTFSCommandPolicyError.invalidLabel) {
        try NTFSCommandPolicy.formatPartition(geometry: geometry, partitionStartSector: 2_048, label: "Bad\0Label")
    }
}

@Test(arguments: [false, true]) func kernelProposalPreservesLiteralCompanionFiles(readOnly: Bool) throws {
    let proposal = try NTFSCommandPolicy.mount(readOnly: readOnly, health: .cleanSupported,
                                               backend: .kernel, userID: 501, groupID: 20)
    let options = try #require(proposal.arguments.compactMap { argument -> String? in
        guard case let .literal(value) = argument, value.contains(",") else { return nil }
        return value
    }.first)
    let fixed = Set(options.split(separator: ",").map(String.init))
    #expect(fixed.isSuperset(of: ["local", "native_xattr", "streams_interface=openxattr",
                                "norecover", "no_def_opts", "usermapping=/dev/null",
                                "windows_names", "nosuid", "nodev", "noexec"]))
    #expect(fixed.isDisjoint(with: ["auto_xattr", "allow_other", "recover", "remove_hiberfile", "force"]))
    #expect(fixed.contains(readOnly ? "ro" : "rw"))
    #expect(!fixed.contains(readOnly ? "rw" : "ro"))
    #expect(proposal.requiresDurableMutationBoundary == !readOnly)
    #expect(NTFSCommandPolicy.configurationRevision == 2)
}

@Test func manifestRefusesTraversalAndUnpinnedDependencies() {
    func manifest(path: String, dependencies: [String]) -> NTFSBuildManifest {
        NTFSBuildManifest(source: .inspectedFormulaCandidate, build: engine, architecture: "arm64",
                          configureArguments: [], artifacts: [NTFSArtifactManifest(
                            relativePath: path, sha256: String(repeating: "c", count: 64),
                            codeSigningRequirement: nil, dependencyPaths: dependencies)])
    }
    #expect(manifest(path: "bin/ntfs-3g", dependencies: ["/usr/lib/libSystem.B.dylib"]).isStructurallyValid)
    #expect(!manifest(path: "../bin/ntfs-3g", dependencies: []).isStructurallyValid)
    #expect(!manifest(path: "/\u{301}bin/ntfs-3g", dependencies: []).isStructurallyValid)
    #expect(!manifest(path: "bin/../\u{301}ntfs-3g", dependencies: []).isStructurallyValid)
    #expect(!manifest(path: "bin/ntfs-3g", dependencies: ["/usr/lib/../\u{301}lib.dylib"]).isStructurallyValid)
    #expect(!manifest(path: "bin/ntfs-3g", dependencies: ["/opt/homebrew/lib/libfuse.dylib"]).isStructurallyValid)
    #expect(!manifest(path: "bin/ntfs-3g", dependencies: ["lib/unpinned.dylib"]).isStructurallyValid)
    #expect(!manifest(path: "bin/ntfs-3g", dependencies: ["/usr/lib/../../tmp/library.dylib"]).isStructurallyValid)
}
}

@Test func matchingObsoleteCommandEvidenceCannotEnableMounts() {
    let obsolete = NTFSStackIdentity(engine: engine, bridge: bridge, backend: .kernel, host: host,
        configurationRevision: NTFSCommandPolicy.configurationRevision - 1)
    let state = qualified(installedStack: obsolete, evidenceStack: obsolete)
    for operation in NTFSOperation.allCases {
        #expect(NTFSReadinessPolicy.evaluate(operation, state: state, geometry: geometry,
            health: .cleanSupported) == .unavailable(.changedStack))
    }
}

@Test func matchingButIncompleteNTFSIdentitiesDoNotQualify() {
    let incomplete = ProviderBuildIdentity(identifier: "engine", version: "fixture", digest: "not-a-digest")
    let incompleteHost = NTFSHostIdentity(operatingSystemBuild: " ", architecture: "arm64")
    for identity in [
        NTFSStackIdentity(engine: incomplete, bridge: bridge, backend: .kernel, host: host),
        NTFSStackIdentity(engine: engine, bridge: incomplete, backend: .kernel, host: host),
        NTFSStackIdentity(engine: engine, bridge: bridge, backend: .kernel, host: incompleteHost)
    ] {
        let state = qualified(installedStack: identity, evidenceStack: identity)
        #expect(NTFSReadinessPolicy.evaluate(.mountReadWrite, state: state, geometry: geometry,
            health: .cleanSupported) == .unavailable(.unqualifiedStack))
    }
}

@Test func qualificationCannotOverrideInvalidSectorGeometry() {
    for (logical, physical): (UInt32, UInt32) in [(1, 1), (512, 1536), (1024, 4096), (4096, 512)] {
        let candidate = DiskGeometry(sizeBytes: geometry.sizeBytes, logicalSectorSize: logical, physicalSectorSize: physical)
        let evidence = NTFSQualification(stack: stack, passedChecks: Set(NTFSQualificationCheck.allCases),
            sectorProfiles: [NTFSSectorProfile(logical: logical, physical: physical)],
            minimumBytes: geometry.sizeBytes, maximumBytes: geometry.sizeBytes, evidenceReference: "fixture")
        let state = NTFSProviderState(engine: .protectedAndValidated, bridge: .protectedAndValidated,
            approval: .approved, stack: stack, qualification: evidence)
        for operation in NTFSOperation.allCases {
            #expect(NTFSReadinessPolicy.evaluate(operation, state: state, geometry: candidate,
                health: .cleanSupported) == .unavailable(.unqualifiedGeometry))
        }
        #expect(throws: NTFSCommandPolicyError.invalidGeometry) {
            try NTFSCommandPolicy.formatPartition(geometry: candidate, partitionStartSector: 2048, label: "Fixture")
        }
    }
}
