import Foundation
import DiskDomain
import DiskDiscovery
import OperationContracts

/// Independent helper discovery is useful while every mutation capability remains unqualified.
public struct ProductionPlanning: HelperPlanning {
    private let discovery: DiskCatalog
    public init(discovery: DiskCatalog) { self.discovery = discovery }
    public func catalog() async throws -> CatalogSnapshot { await discovery.refresh() }
    public func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID,
                        now: Date) async throws -> PreparedOperation {
        // No available provider/exclusion proof: a GUI draft never creates authority on its own.
        throw HelperFailure.providerUnqualified
    }
    public func revalidate(_ plan: PreparedOperation) async throws { throw HelperFailure.providerUnqualified }
}

/// There is intentionally no raw-device invocation in the initial executable.
public struct UnavailableExecutor: HelperExecuting {
    public init() {}
    public func prepare(_ plan: PreparedOperation) async throws { throw HelperFailure.providerUnqualified }
    public func mutate(_ plan: PreparedOperation) async throws { throw HelperFailure.providerUnqualified }
    public func verify(_ plan: PreparedOperation) async throws { throw HelperFailure.providerUnqualified }
    public func release(_ plan: PreparedOperation) async {}
}
