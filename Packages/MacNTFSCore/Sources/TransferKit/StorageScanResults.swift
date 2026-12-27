import Foundation

/// The worker supplies each measured file once. Display limits and the duplicate
/// candidate budget never change the count or stop traversal.
struct StorageScanResults: Sendable {
    private let findDuplicates: Bool
    private var remainingPathBytes: Int
    private(set) var fileCount = 0
    private(set) var largestFiles: [StorageFile] = []
    private(set) var largestFolders: [StorageFolder] = []
    private(set) var candidates: [StorageFile] = []
    private(set) var pathLimitReached = false

    init(findDuplicates: Bool, maximumPathBytes: Int = 32 * 1024 * 1024) {
        self.findDuplicates = findDuplicates
        remainingPathBytes = max(0, maximumPathBytes)
    }

    mutating func add(_ file: StorageFile) {
        fileCount += 1
        Self.retain(file, in: &largestFiles, limit: 200) { ($0.bytes, $0.url) }
        guard findDuplicates, !pathLimitReached else { return }
        // Count the encoded file URL once. A rejected path ends the retained prefix.
        let cost = file.url.absoluteString.utf8.count
        guard cost <= remainingPathBytes else {
            pathLimitReached = true
            return
        }
        remainingPathBytes -= cost
        candidates.append(file)
    }

    mutating func add(_ folder: StorageFolder) {
        Self.retain(folder, in: &largestFolders, limit: 100) { ($0.bytes, $0.url) }
    }

    /// Descending logical size, then ascending exact URL bytes, independent of enumeration order.
    private static func retain<Item>(_ item: Item, in list: inout [Item], limit: Int,
                                     rank: (Item) -> (bytes: UInt64, url: URL)) {
        let value = rank(item)
        func precedes(_ other: Item) -> Bool {
            let existing = rank(other)
            if value.bytes != existing.bytes { return value.bytes > existing.bytes }
            return value.url.absoluteString.utf8.lexicographicallyPrecedes(existing.url.absoluteString.utf8)
        }
        if list.count == limit, let last = list.last {
            guard precedes(last) else { return }
            list.removeLast()
        }
        var low = 0, high = list.count
        while low < high {
            let middle = (low + high) / 2
            if precedes(list[middle]) { high = middle }
            else { low = middle + 1 }
        }
        list.insert(item, at: low)
    }
}
