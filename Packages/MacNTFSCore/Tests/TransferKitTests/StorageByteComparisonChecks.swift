import Testing
@testable import TransferKit

/// Deterministic byte streams only. No descriptors, URLs, or filesystem access.
@Suite struct StorageByteComparisonChecks {
    private final class Stream {
        let length: Int
        let pattern: [Int]
        let changedByte: Int?
        private(set) var position = 0
        private(set) var requests: [Int] = []

        init(_ length: Int, pattern: [Int] = [.max], changedByte: Int? = nil) {
            self.length = length
            self.pattern = pattern
            self.changedByte = changedByte
        }

        func read(_ buffer: inout [UInt8]) -> Int {
            let count = min(buffer.count, length - position, pattern[requests.count % pattern.count])
            requests.append(buffer.count)
            for index in 0..<count {
                let offset = position + index
                let byte = UInt8(truncatingIfNeeded: offset)
                buffer[index] = offset == changedByte ? byte ^ 1 : byte
            }
            position += count
            return count
        }
    }

    private func compare(_ left: Stream, _ right: Stream, expecting size: UInt64) throws -> Bool {
        try StorageByteComparison.equal(byteCount: size, readLeft: left.read, readRight: right.read,
                                        checkCancellation: {})
    }

    @Test func independentShortReadsPreserveEveryUnreadByte() throws {
        let left = Stream(37, pattern: [1, 4, 2, 8]), right = Stream(37, pattern: [7, 3])
        #expect(try compare(left, right, expecting: 37))
        #expect(left.position == 37 && right.position == 37)
        #expect(left.requests.last == 1 && right.requests.last == 1)
        for difference in [0, 1, 6, 7, 15, 36] {
            let changed = Stream(37, pattern: [7, 3], changedByte: difference)
            #expect(try !compare(Stream(37, pattern: [1, 4, 2, 8]), changed, expecting: 37))
        }
    }

    @Test func chunkBoundaryAndOddTailStayBounded() throws {
        let limit = 1_048_576
        let left = Stream(limit + 7), right = Stream(limit + 7, pattern: [limit - 3])
        #expect(try compare(left, right, expecting: UInt64(limit + 7)))
        #expect(left.requests == [limit, 7, 1])
        #expect(right.requests == [limit, 10, 1])
    }

    @Test func emptyFilesStillRequireBothEOFs() throws {
        let left = Stream(0), right = Stream(0)
        #expect(try compare(left, right, expecting: 0))
        #expect(left.requests == [1] && right.requests == [1])
        for (a, b) in [(1, 0), (0, 1), (1, 1)] {
            #expect(throws: TransferFailure.sourceChanged) {
                try compare(Stream(a), Stream(b), expecting: 0)
            }
        }
    }

    @Test func matchingPrefixesCannotHideTruncationOrGrowth() {
        for (a, b) in [(0, 9), (9, 8), (8, 9), (8, 8), (10, 9), (9, 10), (10, 10)] {
            #expect(throws: TransferFailure.sourceChanged) {
                try compare(Stream(a, pattern: [2, 1]), Stream(b, pattern: [3]), expecting: 9)
            }
        }
    }

    @Test func invalidCountsAndOversizedClaimsFailBeforeIndexing() {
        for count in [-1, 5, Int.max] {
            #expect(throws: TransferFailure.sourceChanged) {
                try StorageByteComparison.equal(byteCount: 4, readLeft: { _ in count },
                                                readRight: Stream(4).read, checkCancellation: {})
            }
        }
        let left = Stream(0), right = Stream(0)
        #expect(throws: TransferFailure.sourceChanged) { try compare(left, right, expecting: UInt64.max) }
        #expect(left.requests.isEmpty && right.requests.isEmpty)
        #expect(throws: TransferFailure.sourceChanged) { try compare(left, right, expecting: UInt64(Int64.max)) }
        #expect(left.requests == [1_048_576] && right.requests.isEmpty)
    }

    @Test func cancellationStopsBeforeAnotherReadIncludingFinalEOF() {
        for stop in 0...4 {
            let left = Stream(1), right = Stream(1)
            #expect(throws: TransferFailure.cancelled) {
                try StorageByteComparison.equal(byteCount: 1, readLeft: left.read, readRight: right.read,
                    checkCancellation: {
                        if left.requests.count + right.requests.count == stop { throw TransferFailure.cancelled }
                    })
            }
            #expect(left.requests.count + right.requests.count == stop)
        }
    }

    @Test func failedReadIsNotAnUnequalFileOrEOF() {
        let failure = TransferFailure.io(operation: "fixture read", code: 17)
        for failAt in [0, 2, 4] {
            let right = Stream(4, pattern: [2])
            #expect(throws: failure) {
                try StorageByteComparison.equal(byteCount: 4, readLeft: Stream(4).read, readRight: { buffer in
                    if right.position == failAt { throw failure }
                    return right.read(&buffer)
                }, checkCancellation: {})
            }
        }
    }
}
