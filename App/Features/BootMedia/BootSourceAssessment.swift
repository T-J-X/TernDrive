import BootMediaKit
import Foundation

/// Only the complete inspection service may provide the identity used by the
/// preparation and erase-review flow. The native ISO parser provides metadata
/// without inventing a digest, an OS, an edition or a processor architecture.
struct BootSourceAssessment: Sendable {
    typealias Inspector = @Sendable (URL) async throws -> BootMediaInspection
    typealias Reader = @Sendable (URL) throws -> ISO9660Parser.ISOInspection

    struct Preview: Sendable {
        let metadata: ISO9660Parser.ISOInspection
        let reason: BootMediaError
    }

    let source: URL
    let inspection: BootMediaInspection?
    let preview: Preview?

    private init(source: URL, inspection: BootMediaInspection? = nil, preview: Preview? = nil) {
        self.source = source
        self.inspection = inspection
        self.preview = preview
    }

    static func inspect(
        _ source: URL, using inspector: Inspector?,
        reader: @escaping Reader = { try ISO9660Parser.inspect(fileURL: $0) }
    ) async throws -> Self {
        try Task.checkCancellation()
        guard source.isFileURL, (source.host ?? "").isEmpty, !source.path.utf8.contains(0),
              source.path.hasPrefix("/"), source.query == nil, source.fragment == nil else { throw BootMediaError.fileIO }
        let reason: BootMediaError
        if let inspector {
            do {
                let result = try await inspector(source)
                try Task.checkCancellation()
                try validate(result)
                return Self(source: source, inspection: result)
            } catch let error as BootMediaError {
                // Only a missing or unsupported preparation path permits a
                // metadata-only retry. Never hide changed sources or cancellation.
                switch error {
                case .unavailableTool, .unsupportedMedia, .processFailed: reason = error
                default: throw error
                }
            }
        } else {
            reason = .unavailableTool
        }
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try reader(source)
        }
        let metadata: ISO9660Parser.ISOInspection
        do {
            metadata = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
        } catch {
            try Task.checkCancellation()
            if inspector != nil { throw reason }
            throw BootMediaError.unsupportedMedia
        }
        try Task.checkCancellation()
        return Self(source: source, preview: Preview(metadata: metadata, reason: reason))
    }

    private static func validate(_ result: BootMediaInspection) throws {
        let hash = result.sourceSHA256.utf8
        guard hash.count == 64, hash.contains(where: { $0 != 48 }),
              hash.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (32_768...68_719_476_736).contains(result.sourceByteCount), result.sourceByteCount % 512 == 0,
              [result.isWindowsInstaller, result.isLinuxHybrid, result.isUEFIBootableISO].filter({ $0 }).count == 1
        else { throw BootMediaError.malformedMedia }
        if result.isLinuxHybrid {
            guard result.fileCount == 0, result.extractedByteCount == 0, result.windowsImages.isEmpty,
                  !result.requiresWIMSplit else { throw BootMediaError.malformedMedia }
        } else {
            if result.isWindowsInstaller && !result.supportsUEFIBoot && result.supportsBIOSBoot {
                throw BootMediaError.unsupportedMedia
            }
            guard result.fileCount > 0, result.extractedByteCount > 0,
                  result.largestFileByteCount <= result.extractedByteCount,
                  result.extractedByteCount <= 137_438_953_472,
                  result.supportsFAT32Preparation,
                  result.isWindowsInstaller || (result.windowsImages.isEmpty && !result.requiresWIMSplit)
            else { throw BootMediaError.malformedMedia }
        }
    }

    func kind(for scheme: BootPartitionScheme) -> BootImageKind? {
        guard let inspection else { return nil }
        if inspection.isLinuxHybrid { return .linuxHybrid }
        guard inspection.supportsFAT32Preparation else { return nil }
        if inspection.isWindowsInstaller { return scheme == .mbr ? .windowsMBR : .windowsUEFIGPT }
        return scheme == .mbr ? .isoFAT32MBR : .isoFAT32GPT
    }

    func admits(_ image: BootImageDescriptor, source current: URL, scheme: BootPartitionScheme,
                targetBytes: UInt64) -> Bool {
        guard current == source, let inspection, kind(for: scheme) == image.kind,
              inspection.sourceSHA256 == image.sourceISOHash, (try? image.validate()) != nil,
              targetBytes >= max(inspection.sourceByteCount, inspection.extractedByteCount),
              targetBytes % 512 == 0 else { return false }
        if image.kind.requiresExactTargetCapacity { return image.logicalByteCount == targetBytes }
        return image.logicalByteCount == inspection.sourceByteCount && image.ranges.first?.sha256 == inspection.sourceSHA256
    }
}
