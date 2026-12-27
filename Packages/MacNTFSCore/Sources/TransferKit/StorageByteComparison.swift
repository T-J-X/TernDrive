/// Compare two independently paced streams. Each reader fills the supplied buffer
/// from its start and returns the number of available bytes, or zero at EOF.
enum StorageByteComparison {
    static let maximumRead = 1_048_576
    typealias Reader = (inout [UInt8]) throws -> Int

    static func equal(byteCount: UInt64, readLeft: Reader, readRight: Reader,
                      checkCancellation: () throws -> Void) throws -> Bool {
        try checkCancellation()
        guard byteCount <= UInt64(Int64.max) else { throw TransferFailure.sourceChanged }
        let capacity = max(1, Int(min(byteCount, UInt64(maximumRead))))
        var left = [UInt8](repeating: 0, count: capacity)
        var right = [UInt8](repeating: 0, count: capacity)
        var a = 0..<0, b = 0..<0
        var remaining = byteCount

        func refill(_ buffer: inout [UInt8], using read: Reader) throws -> Range<Int> {
            // Shrink to the observed tail. One final byte distinguishes EOF from growth.
            let requested = max(1, Int(min(remaining, UInt64(maximumRead))))
            if buffer.count > requested { buffer.removeLast(buffer.count - requested) }
            try checkCancellation()
            let count = try read(&buffer)
            try checkCancellation()
            guard buffer.count == requested, count >= 0, count <= requested,
                  (count == 0) == (remaining == 0) else { throw TransferFailure.sourceChanged }
            return 0..<count
        }

        while remaining > 0 {
            if a.isEmpty { a = try refill(&left, using: readLeft) }
            if b.isEmpty { b = try refill(&right, using: readRight) }
            let shared = min(a.count, b.count)
            guard left[a.prefix(shared)].elementsEqual(right[b.prefix(shared)]) else { return false }
            a = a.dropFirst(shared)
            b = b.dropFirst(shared)
            remaining -= UInt64(shared)
        }
        _ = try refill(&left, using: readLeft)
        _ = try refill(&right, using: readRight)
        return true
    }
}
