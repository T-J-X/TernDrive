import Testing
@testable import TransferKit

/// Synthetic nodes, filesystems and no-follow lookup replies. No folders are opened.
struct StorageTraversalChecks {
    private typealias Roots = StorageTraversalRoots<Int, Int>

    @Test(arguments: [true, false])
    func parentOnlyCoversActuallyVisitedDescendants(childFirst: Bool) {
        var roots = Roots()
        for node in (childFirst ? [2, 1] : [1, 2]) {
            let selected = roots.select(node, filesystem: 7, depth: node)
            #expect(selected == .keep)
        }
        #expect(roots.order == [1, 2])
        #expect(roots.covered.isEmpty)
        roots.visitedDescendant(2, filesystem: 7)
        #expect(roots.covered == [2])
        let alias = roots.select(2, filesystem: 7, depth: 4)
        let changed = roots.select(2, filesystem: 8, depth: 2)
        #expect(alias == .duplicate && changed == .changed)
        #expect(roots.order == [1, 2])
    }

    @Test func explicitlySelectedNestedVolumeRetainsItsOwnRoot() {
        var roots = Roots()
        _ = roots.select(2, filesystem: 8, depth: 2)
        _ = roots.select(1, filesystem: 7, depth: 1)
        #expect(roots.selectedSeparately(2, from: 7))
        #expect(!roots.selectedSeparately(2, from: 8))
        #expect(!roots.selectedSeparately(99, from: 7))
        roots.visitedDescendant(2, filesystem: 7)
        #expect(roots.order == [1, 2] && roots.covered.isEmpty)
    }

    @Test(arguments: [true, false])
    func hiddenAncestorNeverSilentlyDropsAnExplicitRoot(includeHidden: Bool) {
        for (name, hidden) in [(".vault", false), (".\u{301}vault", false), ("vault", true)] {
            var roots = Roots()
            _ = roots.select(2, filesystem: 7, depth: 3)
            _ = roots.select(1, filesystem: 7, depth: 1)
            var examined = 0, lookups = 0
            let entry = StorageTraversal.inspect(name, includeHidden: includeHidden, examined: &examined, limit: 2) {
                lookups += 1
                return (2, hidden)
            }
            if case .visible(let node) = entry {
                roots.visitedDescendant(node, filesystem: 7)
            }
            #expect(examined == 1)
            #expect(lookups == ((includeHidden || hidden) ? 1 : 0))
            #expect(roots.covered.contains(2) == includeHidden)
        }
    }

    @Test func anUnreadChildCanRetryButAPartialReadRetainsItsFirstPass() throws {
        var roots = Roots()
        _ = roots.select(1, filesystem: 7, depth: 1)
        _ = roots.select(2, filesystem: 7, depth: 2)
        var names: [String] = []
        var failures = 0
        func measure(_ read: (_ sawEntry: () -> Void) throws -> Void) throws {
            try StorageTraversal.enumerate(names: read, validate: {}, partial: { _ in failures += 1 })
            roots.visitedDescendant(2, filesystem: 7)
        }
        #expect(throws: StorageAnalysisFailure.sourceChanged) {
            try measure { _ in throw StorageAnalysisFailure.sourceChanged }
        }
        #expect(roots.covered.isEmpty && names.isEmpty && failures == 0)
        try measure { sawEntry in
            sawEntry()
            names.append("measured")
            throw StorageAnalysisFailure.sourceChanged
        }
        #expect(roots.covered == [2] && names == ["measured"] && failures == 1)
    }

    @Test func entryLimitsAndCancellationStopEvenAfterNamesWereRead() throws {
        var issues = 0
        func scan(_ error: any Error) throws {
            try StorageTraversal.enumerate(names: { sawEntry in sawEntry(); throw error },
                validate: { Issue.record("Invalid post-scan validation") }, partial: { _ in issues += 1 })
        }
        #expect(throws: StorageAnalysisFailure.entryLimit) { try scan(StorageAnalysisFailure.entryLimit) }
        #expect(throws: TransferFailure.cancelled) { try scan(TransferFailure.cancelled) }
        try StorageTraversal.enumerate(names: { _ in },
            validate: { throw StorageAnalysisFailure.sourceChanged }, partial: { _ in issues += 1 })
        #expect(issues == 1)
    }

    @Test func filteredNamesConsumeTheEntryBudgetBeforeLookup() {
        var examined = 0, lookups = 0
        for _ in 0..<100_000 {
            _ = StorageTraversal.inspect(".private", includeHidden: false, examined: &examined, limit: 100_000) {
                lookups += 1
                return (1, false)
            }
        }
        let next = StorageTraversal.inspect("visible", includeHidden: false, examined: &examined, limit: 100_000) {
            lookups += 1
            return (1, false)
        }
        guard case .limit = next else { Issue.record("Exceeded the entry budget"); return }
        #expect(examined == 100_000 && lookups == 0)
    }

    @Test func lookupErrorsCountWithoutPublishingAnUnverifiedName() {
        enum Missing: Error { case entry }
        var examined = 0
        var published: [String] = []
        for name in ["unverified", "visible"] {
            do {
                let entry = try StorageTraversal.inspect(name, includeHidden: false, examined: &examined, limit: 2) {
                    if name == "unverified" { throw Missing.entry }
                    return (name, false)
                }
                if case .visible(let confirmed) = entry { published.append(confirmed) }
            } catch {
                #expect(name == "unverified")
            }
        }
        #expect(examined == 2 && published == ["visible"])
    }
}
