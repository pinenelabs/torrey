//
//  PositionMapOracleTests.swift
//  TorreyTests
//
//  Checks the binary-search `PositionMap` against the original linear implementation
//  (kept below as `ReferencePositionMap`) on randomised edit lists, and guards the
//  O(log n) lookup cost with a coarse time bound.
//

import XCTest
@testable import Torrey

// MARK: - Reference implementation

/// The linear-walk `PositionMap` this package shipped before lookups became O(log n).
/// Kept verbatim (renamed) as the oracle; do not "improve" it.
nonisolated private struct ReferencePositionMap {

    private struct Edit {
        let sourceOffset: Int
        let sourceLength: Int
        let renderedLength: Int

        var delta: Int { renderedLength - sourceLength }
    }

    private let edits: [Edit]
    private let stages: [ReferencePositionMap]

    init(edits: [(sourceOffset: Int, sourceLength: Int, renderedLength: Int)]) {
        stages = []
        self.edits = edits
            .map { Edit(sourceOffset: $0.sourceOffset, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) }
            .sorted { $0.sourceOffset < $1.sourceOffset }
    }

    func followed(by next: ReferencePositionMap) -> ReferencePositionMap {
        ReferencePositionMap(stages: (stages.isEmpty ? [self] : stages) + (next.stages.isEmpty ? [next] : next.stages))
    }

    private init(stages: [ReferencePositionMap]) {
        self.stages = stages
        edits = []
    }

    func renderedPosition(fromSource source: Int) -> Int {
        if !stages.isEmpty { return stages.reduce(source) { $1.renderedPosition(fromSource: $0) } }
        var cumDelta = 0
        for e in edits {
            if source < e.sourceOffset {
                break
            }
            if source < e.sourceOffset + e.sourceLength {
                return e.sourceOffset + cumDelta
            }
            cumDelta += e.delta
        }
        return source + cumDelta
    }

    func sourcePosition(fromRendered rendered: Int, upstream: Bool = false) -> Int {
        if !stages.isEmpty { return stages.reversed().reduce(rendered) { $1.sourcePosition(fromRendered: $0, upstream: upstream) } }
        var cumDelta = 0
        for e in edits {
            let renderedOffset = e.sourceOffset + cumDelta
            if rendered < renderedOffset || (upstream && rendered == renderedOffset) {
                break
            }
            if rendered < renderedOffset + e.renderedLength {
                return e.sourceOffset
            }
            cumDelta += e.delta
        }
        return rendered - cumDelta
    }

    func sourceRange(fromRendered range: NSRange) -> NSRange {
        let start = sourcePosition(fromRendered: range.location)
        let end = sourcePosition(fromRendered: range.location + range.length, upstream: range.length > 0)
        return NSRange(location: start, length: end - start)
    }

    func renderedRange(fromSource range: NSRange) -> NSRange {
        let start = renderedPosition(fromSource: range.location)
        let end = renderedPosition(fromSource: range.location + range.length)
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Randomness

/// Deterministic SplitMix64, so a failing seed reproduces.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private typealias EditSpec = (sourceOffset: Int, sourceLength: Int, renderedLength: Int)

// MARK: - Tests

final class PositionMapOracleTests: XCTestCase {

    // MARK: Oracle (randomised)

    /// Strictly ordered, non-overlapping edits: what `SyntaxStripper` produces.
    func testMatchesReferenceOnWellFormedEdits() {
        var rng = SplitMix64(seed: 1)
        for _ in 0..<400 {
            var offset = Int.random(in: 0...3, using: &rng)
            var edits: [EditSpec] = []
            for _ in 0..<Int.random(in: 0...10, using: &rng) {
                let length = Int.random(in: 0...5, using: &rng)
                edits.append((offset, length, Int.random(in: 0...5, using: &rng)))
                offset += length + Int.random(in: 0...4, using: &rng)
            }
            assertMatchesReference(edits, domain: -3...(offset + 12))
        }
    }

    /// The same shape as above, handed over in random order.
    func testMatchesReferenceOnUnsortedEdits() {
        var rng = SplitMix64(seed: 2)
        for _ in 0..<400 {
            var offset = Int.random(in: 0...3, using: &rng)
            var edits: [EditSpec] = []
            for _ in 0..<Int.random(in: 0...10, using: &rng) {
                let length = Int.random(in: 0...5, using: &rng)
                edits.append((offset, length, Int.random(in: 0...5, using: &rng)))
                offset += length + Int.random(in: 0...4, using: &rng)
            }
            edits.shuffle(using: &rng)
            assertMatchesReference(edits, domain: -3...(offset + 12))
        }
    }

    /// Many edits crowded onto a few offsets, mixing pure insertions, removals and
    /// replacements: the tie order must be the input order.
    func testMatchesReferenceOnSameOffsetEdits() {
        var rng = SplitMix64(seed: 3)
        for _ in 0..<400 {
            let edits: [EditSpec] = (0..<Int.random(in: 1...10, using: &rng)).map { _ in
                (Int.random(in: 0...3, using: &rng), Int.random(in: 0...3, using: &rng), Int.random(in: 0...4, using: &rng))
            }
            assertMatchesReference(edits, domain: -3...14)
        }
    }

    /// Spans that overlap or nest, in any order.
    func testMatchesReferenceOnOverlappingEdits() {
        var rng = SplitMix64(seed: 4)
        for _ in 0..<400 {
            let edits: [EditSpec] = (0..<Int.random(in: 1...10, using: &rng)).map { _ in
                (Int.random(in: 0...20, using: &rng), Int.random(in: 0...12, using: &rng), Int.random(in: 0...12, using: &rng))
            }
            assertMatchesReference(edits, domain: -3...36)
        }
    }

    /// Nonsense lengths (negative, huge) still resolve exactly as the linear walk did.
    func testMatchesReferenceOnDegenerateEdits() {
        var rng = SplitMix64(seed: 5)
        for _ in 0..<300 {
            let edits: [EditSpec] = (0..<Int.random(in: 1...8, using: &rng)).map { _ in
                (Int.random(in: -3...15, using: &rng), Int.random(in: -4...20, using: &rng), Int.random(in: -4...20, using: &rng))
            }
            assertMatchesReference(edits, domain: -8...40)
        }
    }

    /// Maps composed with `followed(by:)`, left-nested, right-nested and balanced.
    func testMatchesReferenceOnStagedMaps() {
        var rng = SplitMix64(seed: 6)
        for _ in 0..<400 {
            let stageEdits: [[EditSpec]] = (0..<Int.random(in: 1...4, using: &rng)).map { _ in
                (0..<Int.random(in: 0...6, using: &rng)).map { _ in
                    (Int.random(in: 0...16, using: &rng), Int.random(in: 0...5, using: &rng), Int.random(in: 0...5, using: &rng))
                }
            }
            let (map, reference) = compose(stageEdits[...], using: &rng)
            assertMatchesReference(map, reference, domain: -3...(16 + 6 * 5 + 10))
        }
    }

    // MARK: Hand-computed

    /// Edits sharing an offset apply in input order; reversing the input changes the answer.
    func testSameOffsetEditsKeepInputOrder() {
        let insertion: EditSpec = (sourceOffset: 2, sourceLength: 0, renderedLength: 3)
        let removal: EditSpec = (sourceOffset: 2, sourceLength: 2, renderedLength: 0)

        // Insertion first: the removal then starts after the 3 inserted characters.
        let insertThenRemove = PositionMap(edits: [insertion, removal])
        XCTAssertEqual(insertThenRemove.renderedPosition(fromSource: 2), 5)
        XCTAssertEqual(insertThenRemove.renderedPosition(fromSource: 4), 5)
        XCTAssertEqual(insertThenRemove.sourcePosition(fromRendered: 3), 2)
        XCTAssertEqual(insertThenRemove.sourcePosition(fromRendered: 5), 4)
        XCTAssertEqual(insertThenRemove.sourcePosition(fromRendered: 5, upstream: true), 2)

        // Removal first: the shared offset lies inside the removal, so it clamps to the removal's start.
        let removeThenInsert = PositionMap(edits: [removal, insertion])
        XCTAssertEqual(removeThenInsert.renderedPosition(fromSource: 2), 2)
        XCTAssertEqual(removeThenInsert.renderedPosition(fromSource: 4), 5)
        XCTAssertEqual(removeThenInsert.sourcePosition(fromRendered: 5), 4)
    }

    /// A pure insertion resolves downstream for source -> rendered, and `upstream` stops before it.
    func testZeroLengthInsertionResolvesDownstream() {
        let map = PositionMap(edits: [(sourceOffset: 4, sourceLength: 0, renderedLength: 3)])
        XCTAssertEqual(map.renderedPosition(fromSource: 3), 3)
        XCTAssertEqual(map.renderedPosition(fromSource: 4), 7)
        XCTAssertEqual(map.renderedPosition(fromSource: 5), 8)

        XCTAssertEqual(map.sourcePosition(fromRendered: 4), 4)
        XCTAssertEqual(map.sourcePosition(fromRendered: 4, upstream: true), 4)
        XCTAssertEqual(map.sourcePosition(fromRendered: 5), 4)
        XCTAssertEqual(map.sourcePosition(fromRendered: 7), 4)
        XCTAssertEqual(map.sourcePosition(fromRendered: 8), 5)
    }

    /// A long span that contains later, shorter ones decides the answer for every position inside it.
    func testOverlappingEditsFollowTheFirstContainingSpan() {
        let map = PositionMap(edits: [
            (sourceOffset: 0, sourceLength: 10, renderedLength: 0),
            (sourceOffset: 2, sourceLength: 1, renderedLength: 0),
        ])
        XCTAssertEqual(map.renderedPosition(fromSource: 5), 0)
        XCTAssertEqual(map.renderedPosition(fromSource: 9), 0)
        XCTAssertEqual(map.renderedPosition(fromSource: 11), 0)
        XCTAssertEqual(map.renderedPosition(fromSource: 14), 3)
    }

    /// The `upstream` flag only matters when the position sits exactly on an edit's rendered start.
    func testUpstreamBoundaryRule() {
        // "**bold**": two removals; rendered "bold".
        let map = PositionMap(removals: [(sourceOffset: 0, length: 2), (sourceOffset: 6, length: 2)])
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0, upstream: true), 0)
        XCTAssertEqual(map.sourcePosition(fromRendered: 4), 8)
        XCTAssertEqual(map.sourcePosition(fromRendered: 4, upstream: true), 6)
        XCTAssertEqual(map.sourcePosition(fromRendered: 2), 4)
        XCTAssertEqual(map.sourcePosition(fromRendered: 2, upstream: true), 4)
    }

    // MARK: Performance

    /// 100k edits and 100k lookups per direction must stay far from the quadratic walk
    /// (about 10^10 steps, minutes in a debug build).
    func testLookupsOnHundredThousandEditsAreFast() {
        let editCount = 100_000
        // Per 20-character line: a 2-character prefix removed, a 1 -> 4 replacement and a pure insertion.
        var edits: [EditSpec] = []
        edits.reserveCapacity(editCount)
        for line in 0..<(editCount / 3) {
            let base = line * 20
            edits.append((base, 2, 0))
            edits.append((base + 8, 1, 4))
            edits.append((base + 15, 0, 1))
        }
        let sourceLength = (editCount / 3) * 20
        let reference = ReferencePositionMap(edits: Array(edits.prefix(60)))

        let start = ContinuousClock.now
        let map = PositionMap(edits: edits)
        let staged = map.followed(by: PositionMap(edits: edits.filter { $0.sourceLength == 0 }))
        var checksum = 0
        for i in 0..<100_000 {
            let source = (i &* 7_919) % sourceLength
            let rendered = map.renderedPosition(fromSource: source)
            checksum &+= rendered
            checksum &+= map.sourcePosition(fromRendered: rendered)
            checksum &+= map.sourcePosition(fromRendered: rendered, upstream: true)
            checksum &+= staged.renderedPosition(fromSource: source)
            checksum &+= map.sourceRange(fromRendered: NSRange(location: rendered, length: 5)).length
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .seconds(20), "checksum \(checksum)")

        // The prefix of the big map agrees with the oracle, so the timing above measured correct answers.
        let small = PositionMap(edits: Array(edits.prefix(60)))
        for position in 0...(20 * 20 + 3) {
            XCTAssertEqual(small.renderedPosition(fromSource: position), reference.renderedPosition(fromSource: position))
            XCTAssertEqual(small.sourcePosition(fromRendered: position), reference.sourcePosition(fromRendered: position))
            XCTAssertEqual(small.sourcePosition(fromRendered: position, upstream: true),
                           reference.sourcePosition(fromRendered: position, upstream: true))
        }
    }

    /// Unsorted input is sorted once at construction, not per lookup.
    func testConstructionFromShuffledEditsIsFast() {
        var rng = SplitMix64(seed: 7)
        var edits: [EditSpec] = (0..<100_000).map { (sourceOffset: $0 * 10, sourceLength: 2, renderedLength: $0 % 3) }
        let sorted = PositionMap(edits: edits)
        edits.shuffle(using: &rng)

        var shuffled: PositionMap!
        let start = ContinuousClock.now
        shuffled = PositionMap(edits: edits)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))

        for position in stride(from: -5, to: 1_000_010, by: 997) {
            XCTAssertEqual(shuffled.renderedPosition(fromSource: position), sorted.renderedPosition(fromSource: position))
            XCTAssertEqual(shuffled.sourcePosition(fromRendered: position), sorted.sourcePosition(fromRendered: position))
        }
    }

    /// Opt-in: prints old vs new lookup cost at the size of the 2 MB Lists fixture (85k edits).
    /// `TORREY_LISTS_PERF=1 swift test -c release -Xswiftc -enable-testing --filter PositionMapOracleTests/testLookupSpeedup 2>&1 | grep LISTSPERF`
    func testLookupSpeedupAgainstReference() throws {
        guard ProcessInfo.processInfo.environment["TORREY_LISTS_PERF"] == "1" else {
            throw XCTSkip("Set TORREY_LISTS_PERF=1 to print the PositionMap lookup comparison.")
        }
        var edits: [EditSpec] = []
        for line in 0..<28_000 {
            let base = line * 70
            edits.append((base, 2, 0))
            edits.append((base + 30, 2, 0))
            edits.append((base + 50, 1, 4))
        }
        let length = 28_000 * 70
        let map = PositionMap(edits: edits)
        let reference = ReferencePositionMap(edits: edits)
        let calls = 2_000
        let positions = (0..<calls).map { ($0 &* 104_729) % length }

        func seconds(_ body: () -> Int) -> (Double, Int) {
            let start = ContinuousClock.now
            let result = body()
            let elapsed = ContinuousClock.now - start
            return (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18, result)
        }
        let (oldForward, a) = seconds { positions.reduce(0) { $0 &+ reference.renderedPosition(fromSource: $1) } }
        let (newForward, b) = seconds { positions.reduce(0) { $0 &+ map.renderedPosition(fromSource: $1) } }
        let (oldReverse, c) = seconds { positions.reduce(0) { $0 &+ reference.sourcePosition(fromRendered: $1) } }
        let (newReverse, d) = seconds { positions.reduce(0) { $0 &+ map.sourcePosition(fromRendered: $1) } }
        XCTAssertEqual(a, b)
        XCTAssertEqual(c, d)

        let perCall = { (total: Double) in String(format: "%.3f", total / Double(calls) * 1e6) }
        FileHandle.standardError.write(Data(
            "LISTSPERF PositionMap edits=\(edits.count) microseconds per lookup: renderedPosition old \(perCall(oldForward)) new \(perCall(newForward)); sourcePosition old \(perCall(oldReverse)) new \(perCall(newReverse))\n".utf8))
    }

    // MARK: - Helpers

    /// Builds the same random composition of `followed(by:)` calls on both implementations.
    private func compose(_ stages: ArraySlice<[EditSpec]>, using rng: inout SplitMix64) -> (PositionMap, ReferencePositionMap) {
        guard stages.count > 1 else {
            let edits = stages.first ?? []
            return (PositionMap(edits: edits), ReferencePositionMap(edits: edits))
        }
        let split = stages.startIndex + Int.random(in: 1..<stages.count, using: &rng)
        let (left, leftReference) = compose(stages[..<split], using: &rng)
        let (right, rightReference) = compose(stages[split...], using: &rng)
        return (left.followed(by: right), leftReference.followed(by: rightReference))
    }

    private func assertMatchesReference(
        _ edits: [EditSpec], domain: ClosedRange<Int>, file: StaticString = #filePath, line: UInt = #line
    ) {
        assertMatchesReference(PositionMap(edits: edits), ReferencePositionMap(edits: edits),
                               domain: domain, context: "\(edits)", file: file, line: line)
    }

    /// Compares every position in `domain` (which callers extend past both ends of the
    /// edits), both `upstream` values, and the range conversions.
    private func assertMatchesReference(
        _ map: PositionMap, _ reference: ReferencePositionMap, domain: ClosedRange<Int>,
        context: String = "", file: StaticString = #filePath, line: UInt = #line
    ) {
        for position in domain {
            guard map.renderedPosition(fromSource: position) == reference.renderedPosition(fromSource: position),
                  map.sourcePosition(fromRendered: position) == reference.sourcePosition(fromRendered: position),
                  map.sourcePosition(fromRendered: position, upstream: true)
                    == reference.sourcePosition(fromRendered: position, upstream: true)
            else {
                XCTFail("position \(position) differs from the reference for edits \(context)", file: file, line: line)
                return
            }
            for length in [0, 1, 2, 3, 5, 9, domain.count] {
                let range = NSRange(location: position, length: length)
                guard map.renderedRange(fromSource: range) == reference.renderedRange(fromSource: range),
                      map.sourceRange(fromRendered: range) == reference.sourceRange(fromRendered: range)
                else {
                    XCTFail("range \(range) differs from the reference for edits \(context)", file: file, line: line)
                    return
                }
            }
        }
    }
}
