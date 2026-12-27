/// Keep every explicit root until another traversal has actually measured it.
/// Node and filesystem observations are supplied by the descriptor owner.
struct StorageTraversalRoots<Node: Hashable, Filesystem: Equatable> {
    enum Selection: Equatable { case keep, duplicate, changed }

    private var selected: [Node: (filesystem: Filesystem, depth: Int)] = [:]
    private(set) var order: [Node] = []
    private(set) var covered: Set<Node> = []

    mutating func select(_ node: Node, filesystem: Filesystem, depth: Int) -> Selection {
        if let prior = selected[node] {
            return prior.filesystem == filesystem ? .duplicate : .changed
        }
        // Depth only determines visit order. A path prefix never proves coverage.
        let index = order.firstIndex { (selected[$0]?.depth ?? 0) > depth } ?? order.endIndex
        selected[node] = (filesystem, depth)
        order.insert(node, at: index)
        return .keep
    }

    func selectedSeparately(_ node: Node, from filesystem: Filesystem) -> Bool {
        guard let root = selected[node] else { return false }
        return root.filesystem != filesystem
    }

    /// A read error after the first entry leaves a partial result. A retry would
    /// count those same names as hard links and repeat the folder in the list.
    mutating func visitedDescendant(_ node: Node, filesystem: Filesystem) {
        if selected[node]?.filesystem == filesystem { covered.insert(node) }
    }
}

/// Charge every enumerated name before filtering. A failed no-follow lookup never
/// returns a child name for progress or diagnostics.
enum StorageTraversal {
    enum Entry<Value> { case limit, skipped, visible(Value) }

    /// Only claim coverage after this returns. A failed first read leaves an
    /// explicit root eligible for its own pass. Later errors keep partial totals.
    static func enumerate(names: (_ sawEntry: () -> Void) throws -> Void,
                          validate: () throws -> Void,
                          partial: (any Error) -> Void) throws {
        var began = false
        do {
            try names { began = true }
            began = true // Empty directories have an observation too.
            try validate()
        } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
        catch StorageAnalysisFailure.entryLimit { throw StorageAnalysisFailure.entryLimit }
        catch {
            guard began else { throw error }
            partial(error)
        }
    }

    static func inspect<Value>(_ name: String, includeHidden: Bool, examined: inout Int, limit: Int,
                               lookup: () throws -> (value: Value, hidden: Bool)) rethrows -> Entry<Value> {
        guard examined < limit else { return .limit }
        examined += 1
        guard includeHidden || name.utf8.first != 0x2e else { return .skipped }
        let observation = try lookup()
        guard includeHidden || !observation.hidden else { return .skipped }
        return .visible(observation.value)
    }
}
