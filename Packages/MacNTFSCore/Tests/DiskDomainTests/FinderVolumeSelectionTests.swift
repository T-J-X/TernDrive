import Foundation
import Testing
@testable import DiskDomain

@Suite("Finder volume selection")
struct FinderVolumeSelectionTests {
    @Test func `One local volume URL remains advisory`() throws {
        let path = try FinderVolumeSelectionPolicy.candidatePath(from: [URL(string: "file:///Volumes/Media%20Drive/")!])
        #expect(path == "/Volumes/Media Drive")
        let localhost = try #require(URL(string: "file://localhost/Volumes/Media%252FDrive"))
        #expect(try FinderVolumeSelectionPolicy.candidatePath(from: [localhost]) == "/Volumes/Media%2FDrive")
        let combining = try #require(URL(string: "file:///Volumes/%CC%81Media/"))
        let name = try FinderVolumeSelectionPolicy.candidatePath(from: [combining])
        #expect(name.utf8.elementsEqual("/Volumes/\u{301}Media".utf8))
    }

    @Test func `Multiple and absent selections are refused`() {
        let url = URL(string: "file:///Volumes/Media")!
        for urls in [[], [url, url]] {
            #expect(throws: FinderVolumeSelectionFailure.selectOneVolume) {
                try FinderVolumeSelectionPolicy.candidatePath(from: urls)
            }
        }
    }

    @Test(arguments: ["https://example.com/Volumes/Media", "file://server/Volumes/Media",
                      "smb://server/Volumes/Media", "s3://bucket/Volumes/Media",
                      "file://%FF/Volumes/Media", "file://%FF@/Volumes/Media", "file://:/Volumes/Media",
                      "file://localhost:999999999999999999999999/Volumes/Media",
                      "file:///Volumes/Media?other=1", "file:///Volumes/Media#fragment",
                      "file:///Volumes/Media?%FF", "file:///Volumes/Media#%FF"])
    func `Remote URLs and URL parameters are refused`(value: String) {
        guard let url = URL(string: value) else { return } // Some parsers reject malformed input up front.
        #expect(throws: FinderVolumeSelectionFailure.invalidURL) {
            try FinderVolumeSelectionPolicy.candidatePath(from: [url])
        }
    }

    @Test(arguments: ["file:///", "file:///Volumes/", "file:///tmp/Media", "file:///Volumes/Media/../Other",
                      "file:///Volumes/Media/./Other", "file:///Volumes//Media", "file:///Volumes/Media%00Other",
                      "file:///Volumes/Media%2fOther", "file:///Volumes/Media%FF", "file:////Volumes/Media",
                      "file:///Volumes/Media/../%CC%81Other",
                      "file:///Volumes/Media/./%CC%81Other", "file:///Volumes/Media//%CC%81Other"])
    func `Noncanonical paths do not become different selections`(value: String) {
        #expect(throws: FinderVolumeSelectionFailure.invalidPath) {
            try FinderVolumeSelectionPolicy.candidatePath(from: [URL(string: value)!])
        }
    }

    @Test func `Refreshed helper identities supply volume and whole device separately`() throws {
        let fixture = FinderSelectionFixture()
        let selected = try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(), now: fixture.now)
        #expect(selected.volume.identity == fixture.volume().identity)
        #expect(selected.physicalDevice.identity == fixture.physical().identity)
        #expect(selected.volume.identity != selected.physicalDevice.identity)
    }

    @Test func `Nested folder and stale mount path cannot select an ancestor volume`() {
        let fixture = FinderSelectionFixture()
        for path in ["/Volumes/Media/Subfolder", "/Volumes/Removed"] {
            #expect(throws: FinderVolumeSelectionFailure.notMountedVolume) {
                try FinderVolumeSelectionPolicy.select(fixture.request(path: path), in: fixture.catalog(), now: fixture.now)
            }
        }
    }

    @Test func `Same mount path with replacement filesystem is refused`() {
        let fixture = FinderSelectionFixture()
        #expect(throws: FinderVolumeSelectionFailure.notMountedVolume) {
            try FinderVolumeSelectionPolicy.select(fixture.request(filesystemID: "103:9"), in: fixture.catalog(), now: fixture.now)
        }
    }

    @Test func `Equivalent Unicode spelling cannot substitute for the observed mount path`() throws {
        let fixture = FinderSelectionFixture()
        let path = "/Volumes/Café"
        let other = "/Volumes/Cafe\u{301}"
        let catalog = fixture.catalog(volume: fixture.volume(path: path))
        let selected = try FinderVolumeSelectionPolicy.select(fixture.request(path: path), in: catalog, now: fixture.now)
        #expect(selected.volume.identity == fixture.volume().identity)
        #expect(throws: FinderVolumeSelectionFailure.notMountedVolume) {
            try FinderVolumeSelectionPolicy.select(fixture.request(path: other), in: catalog, now: fixture.now)
        }
        let duplicate = fixture.volume(path: other, filesystemID: "103:9", sibling: true)
        #expect(throws: FinderVolumeSelectionFailure.ambiguousVolume) {
            try FinderVolumeSelectionPolicy.select(fixture.request(path: path),
                in: fixture.catalog(volume: fixture.volume(path: path), extra: [duplicate]), now: fixture.now)
        }
    }

    @Test func `Duplicate path or filesystem observations are ambiguous`() {
        let fixture = FinderSelectionFixture()
        for duplicate in [fixture.volume(sibling: true), fixture.volume(path: "/Volumes/Other", sibling: true)] {
            #expect(throws: FinderVolumeSelectionFailure.ambiguousVolume) {
                try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(extra: [duplicate]), now: fixture.now)
            }
        }
    }

    @Test func `Expired or future requests require a new Finder selection`() {
        let fixture = FinderSelectionFixture()
        for offset in [-31.0, 1.0] {
            #expect(throws: FinderVolumeSelectionFailure.staleRequest) {
                try FinderVolumeSelectionPolicy.select(fixture.request(capturedAt: fixture.now.addingTimeInterval(offset)),
                                                      in: fixture.catalog(), now: fixture.now)
            }
        }
    }

    @Test func `Unrefreshed or incomplete catalog is refused`() {
        let fixture = FinderSelectionFixture()
        let catalogs = [fixture.catalog(observedAt: fixture.now.addingTimeInterval(-2)),
                        fixture.catalog(current: false), fixture.catalog(protectionComplete: false)]
        for catalog in catalogs {
            #expect(throws: FinderVolumeSelectionFailure.staleCatalog) {
                try FinderVolumeSelectionPolicy.select(fixture.request(), in: catalog, now: fixture.now)
            }
        }
    }

    @Test func `Internal protected virtual and incomplete devices remain denied`() {
        let fixture = FinderSelectionFixture()
        let devices = [fixture.physical(internalMedia: true), fixture.physical(protected: [.startup]),
                       fixture.physical(kind: .virtual), fixture.physical(complete: false)]
        for device in devices {
            #expect(throws: FinderVolumeSelectionFailure.ineligibleDevice) {
                try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(physical: device), now: fixture.now)
            }
        }
    }

    @Test func `Protected sibling prevents whole device escalation`() {
        let fixture = FinderSelectionFixture()
        #expect(throws: FinderVolumeSelectionFailure.ineligibleDevice) {
            try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(extra: [
                fixture.volume(path: "/Volumes/Backup", filesystemID: "104:10", sibling: true, protected: [.timeMachineDestination])
            ]), now: fixture.now)
        }
    }

    @Test func `Ambiguous physical ancestry is denied`() {
        let fixture = FinderSelectionFixture()
        let second = DiskSnapshot(identity: fixture.identity(UUID(), name: "disk9", registry: 99), displayName: "Second",
                                  kind: .physical, isInternal: false, isWritable: true, topologyComplete: true)
        #expect(throws: FinderVolumeSelectionFailure.ineligibleDevice) {
            try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(
                volume: fixture.volume(parents: [fixture.physicalID, second.id]), extra: [second]), now: fixture.now)
        }
    }

    @Test func `Mount identity must belong to its catalog attachment`() {
        let fixture = FinderSelectionFixture()
        #expect(throws: FinderVolumeSelectionFailure.ambiguousVolume) {
            try FinderVolumeSelectionPolicy.select(fixture.request(), in: fixture.catalog(
                volume: fixture.volume(mountDisk: fixture.physical().identity)), now: fixture.now)
        }
    }
}

private struct FinderSelectionFixture {
    let now = Date(timeIntervalSinceReferenceDate: 10_000)
    let epoch = UUID()
    let physicalID = UUID()
    let volumeID = UUID()
    let siblingID = UUID()

    func identity(_ id: UUID, name: String, registry: UInt64) -> DiskIdentity {
        DiskIdentity(helperEpoch: epoch, attachmentID: id, generation: 1, bsdName: name, registryEntryID: registry)
    }

    func request(path: String = "/Volumes/Media", filesystemID: String = "102:8", capturedAt: Date? = nil) -> FinderVolumeRequest {
        FinderVolumeRequest(mountPath: path, filesystemID: filesystemID, capturedAt: capturedAt ?? now.addingTimeInterval(-1))
    }

    func physical(internalMedia: Bool = false, protected: Set<ProtectionReason> = [], kind: DiskKind = .physical,
                  complete: Bool = true) -> DiskSnapshot {
        DiskSnapshot(identity: identity(physicalID, name: "disk8", registry: 80), displayName: "Fixture Drive", kind: kind,
                     geometry: DiskGeometry(sizeBytes: 64 * 1_024 * 1_024 * 1_024, logicalSectorSize: 512, physicalSectorSize: 4096),
                     isInternal: internalMedia, isWritable: true, partitionScheme: .gpt,
                     protectionReasons: protected, topologyComplete: complete)
    }

    func volume(path: String = "/Volumes/Media", filesystemID: String = "102:8", sibling: Bool = false,
                protected: Set<ProtectionReason> = [], parents: [UUID]? = nil, mountDisk: DiskIdentity? = nil) -> DiskSnapshot {
        let identity = identity(sibling ? siblingID : volumeID, name: sibling ? "disk8s2" : "disk8s1", registry: sibling ? 82 : 81)
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: mountDisk ?? identity,
                                  filesystemID: filesystemID, mountPath: path, accessMode: .readOnly, ownerUserID: 501)
        return DiskSnapshot(identity: identity, displayName: "Fixture Volume", kind: .partition, parentIDs: parents ?? [physicalID],
                            volume: VolumeSnapshot(filesystem: .exfat, mount: mount), protectionReasons: protected, topologyComplete: true)
    }

    func catalog(physical: DiskSnapshot? = nil, volume: DiskSnapshot? = nil, extra: [DiskSnapshot] = [],
                 observedAt: Date? = nil, current: Bool = true, protectionComplete: Bool = true) -> CatalogSnapshot {
        CatalogSnapshot(revision: 10, disks: [physical ?? self.physical(), volume ?? self.volume()] + extra,
                        observedAt: observedAt ?? now, protectionComplete: protectionComplete, observationsCurrent: current)
    }
}
