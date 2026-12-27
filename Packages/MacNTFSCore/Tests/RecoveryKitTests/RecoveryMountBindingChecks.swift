#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Testing
import TransferKit
@testable import RecoveryKit

/// No file opens or coordinator runs. The registry and both observations
/// are independent, in-memory values, as they are at the worker boundary.
struct RecoveryMountBindingChecks {
    private let source = URL(filePath: "/fixture-only/input.img", directoryHint: .notDirectory)
    private let directory = URL(filePath: "/fixture-only/output", directoryHint: .isDirectory)

    private func mount(path: String = "/Volumes/Café", fsid: String = "8:1", owner: UInt32? = 501,
                       access: MountAccessMode = .readWrite, captured: Bool = false) -> MountIdentity {
        let token = UUID()
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: token, generation: captured ? 1 : 3,
            bsdName: captured ? "recovery-output" : "disk8s1", registryEntryID: captured ? nil : 801)
        return MountIdentity(mountID: captured ? token : UUID(), generation: captured ? 1 : 5, disk: disk,
            filesystemID: fsid, mountPath: path, accessMode: access, ownerUserID: owner)
    }

    private func folder(_ captured: MountIdentity) -> RecoveryOutputFolder {
        RecoveryOutputFolder(id: captured.mountID, directory: directory, mount: captured,
            observation: RecoveryDirectoryIdentity(stat()))
    }

    @Test func aLateDestinationChangeRevokesAccessWithoutLosingRecordedWork() throws {
        let target = mount(captured: true)
        let job = RecoveryRequest(sourceImage: source, destinationDirectory: directory, destinationMount: target)
        let scan = try NativeRecoveryScan(job)
        let registry = TransferMountRegistry()
        for changedSource in [false, true] {
            let receipt = RecoveryReceipt(jobID: job.id, destinationMount: target, directory: directory,
                candidateFiles: 1, candidateBytes: 22, scanCompleted: !changedSource, cancelled: changedSource,
                sourceObservationUnchanged: !changedSource, issue: nil, directoryDevice: 1, directoryInode: 2,
                requiresDiscoveryRegistry: false, candidateStamps: ["example": RecoveryFileStamp(stat())])
            #expect(receipt.isCurrent(in: registry))
            let revoked = receipt.recordingDestinationChange()
            #expect(!revoked.isCurrent(in: registry) && !revoked.destinationObservationUnchanged)
            #expect(revoked.jobID == job.id && revoked.candidateFiles == 1 && revoked.candidateBytes == 22)
            #expect(!revoked.scanCompleted && !revoked.cancelled && revoked.sourceObservationUnchanged == !changedSource)
            #expect(revoked.issue != nil && revoked.candidateStamps == nil)
            #expect(throws: RecoveryFailure.destinationChanged) { try scan.receiptData(revoked) }
            #expect(revoked.recordingDestinationChange().issue == revoked.issue)
        }
    }

    @Test func receiptIdentifiesItsObservationPhaseAndPreservesPublicationWarnings() throws {
        let target = mount(captured: true)
        let job = RecoveryRequest(sourceImage: source, destinationDirectory: directory, destinationMount: target)
        let scan = try NativeRecoveryScan(job)
        let receipt = RecoveryReceipt(jobID: job.id, destinationMount: target, directory: directory,
            candidateFiles: 2, candidateBytes: 4096, scanCompleted: true, cancelled: false,
            sourceObservationUnchanged: true, issue: nil, directoryDevice: 1, directoryInode: 2,
            requiresDiscoveryRegistry: false)
        let contents = try #require(JSONSerialization.jsonObject(with: scan.receiptData(receipt)) as? [String: Any])
        #expect(contents["observationPhase"] as? String == "beforeReceiptPublication")
        #expect(contents["scanCompleted"] as? Bool == true)
        let unconfirmed = RecoveryReceipt(jobID: job.id, destinationMount: target, directory: directory,
            candidateFiles: 2, candidateBytes: 4096, scanCompleted: false, cancelled: true,
            sourceObservationUnchanged: true, issue: RecoveryScanGuard.Outcome.publicationIssue,
            directoryDevice: 1, directoryInode: 2, requiresDiscoveryRegistry: false, publicationUnconfirmed: true)
        let revoked = unconfirmed.recordingDestinationChange()
        #expect(revoked.issue?.contains(RecoveryScanGuard.Outcome.publicationIssue) == true)
        #expect(revoked.issue?.contains(RecoveryScanGuard.Outcome.destinationIssue) == true)
        #expect(revoked.publicationUnconfirmed && !revoked.cancelled && !revoked.scanCompleted)
    }

    @Test func capturedExternalOutputAndReceiptRequireTheExactRegistryEntry() throws {
        let output = folder(mount(captured: true))
        let discovery = mount()
        let selection = RecoveryImageSelection(image: source, stamp: RecoveryFileStamp(stat()))
        for useSelectedSource in [false, true] {
            let registry = TransferMountRegistry()
            registry.update([discovery])
            func requestForCurrentMount() throws -> RecoveryRequest {
                let selected = try #require(registry.registration(for: discovery))
                return useSelectedSource
                    ? RecoveryRequest(selectedSource: selection, output: output, discoveryMount: selected, allowedKinds: [.jpeg])
                    : RecoveryRequest(sourceImage: source, output: output, discoveryMount: selected)
            }
            let request = try requestForCurrentMount()
            #expect(request.outputCaptureID == output.id)
            #expect(request.destinationMount == output.mount)
            let binding = try RecoveryMountBinding(request, hasRetainedOutput: true, registry: registry)
            #expect(binding.mount == discovery)
            #expect(binding.mount != request.destinationMount)
            #expect(binding.requiresDiscoveryRegistry)
            let receipt = RecoveryReceipt(jobID: request.id, destinationMount: binding.mount, directory: directory,
                candidateFiles: 0, candidateBytes: 0, scanCompleted: true, cancelled: false,
                sourceObservationUnchanged: true, issue: nil, directoryDevice: 1, directoryInode: 2,
                requiresDiscoveryRegistry: true, registration: binding.registration)
            registry.update([discovery])
            #expect(binding.isCurrent(in: registry))
            #expect(receipt.isCurrent(in: registry))
            registry.update([])
            #expect(!binding.isCurrent(in: registry))
            registry.update([discovery])
            #expect(!binding.isCurrent(in: registry))
            #expect(!receipt.isCurrent(in: registry))
            #expect(throws: RecoveryFailure.destinationChanged) {
                try RecoveryMountBinding(request, hasRetainedOutput: true, registry: registry)
            }
            let replacement = try RecoveryMountBinding(requestForCurrentMount(), hasRetainedOutput: true, registry: registry)
            #expect(replacement.isCurrent(in: registry))
            #expect(replacement.registration != binding.registration)
            registry.update([mount()])
            #expect(!replacement.isCurrent(in: registry))
            registry.update([discovery, mount(path: "/Volumes/Cafe\u{301}")])
            #expect(!replacement.isCurrent(in: registry))
            #expect(throws: RecoveryFailure.destinationChanged) {
                try RecoveryMountBinding(request, hasRetainedOutput: false, registry: registry)
            }
        }
    }

    @Test func discoveryCannotSubstituteDifferentMountFactsForTheRetainedFolder() throws {
        let output = folder(mount(captured: true))
        for other in [mount(path: "/Volumes/Cafe\u{301}"), mount(path: "/Volumes/New"), mount(fsid: "8:2"),
                      mount(owner: 502), mount(owner: nil), mount(access: .readOnly)] {
            let registry = TransferMountRegistry()
            registry.update([other])
            let selected = try #require(registry.registration(for: other))
            let request = RecoveryRequest(sourceImage: source, output: output, discoveryMount: selected)
            #expect(throws: RecoveryFailure.destinationChanged) {
                try RecoveryMountBinding(request, hasRetainedOutput: true, registry: registry)
            }
        }
    }

    @Test func standaloneFolderAndRawRequestKeepSeparateAuthority() throws {
        let registry = TransferMountRegistry()
        let output = folder(mount(path: "/", owner: 0, captured: true))
        let standalone = RecoveryRequest(sourceImage: source, output: output)
        let retained = try RecoveryMountBinding(standalone, hasRetainedOutput: true, registry: registry)
        #expect(retained.mount == output.mount)
        #expect(!retained.requiresDiscoveryRegistry)
        #expect(retained.isCurrent(in: registry))
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryMountBinding(standalone, hasRetainedOutput: false, registry: registry)
        }

        let raw = RecoveryRequest(sourceImage: source, destinationDirectory: directory, destinationMount: output.mount)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryMountBinding(raw, hasRetainedOutput: false, registry: registry)
        }
        registry.update([output.mount])
        let registered = try RecoveryMountBinding(raw, hasRetainedOutput: false, registry: registry)
        #expect(registered.mount == output.mount)
        #expect(registered.requiresDiscoveryRegistry)
        #expect(registered.isCurrent(in: registry))
        registry.update([])
        #expect(!registered.isCurrent(in: registry))
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryMountBinding(raw, hasRetainedOutput: true, registry: registry)
        }
    }
}
