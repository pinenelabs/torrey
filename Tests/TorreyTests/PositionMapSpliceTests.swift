//
//  PositionMapSpliceTests.swift
//  TorreyTests
//
//  `PositionMap.splice` must answer exactly as rebuilding the stage from the
//  spliced edit list would: every position, both directions, both affinities,
//  range conversions, and every stage of a composed map.
//

import XCTest
@testable import Torrey

final class PositionMapSpliceTests: XCTestCase {
    typealias Span = PositionMap.EditSpan

    func testSpliceMatchesRebuildOnRandomSingleStageMaps() {
        var random = SpliceRandom(seed: 0x5911CE)
        for _ in 0..<1500 {
            let edits = Self.randomEdits(using: &random)
            var map = PositionMap(edits: edits)
            let (indices, replacement, delta) = Self.randomSplice(of: edits, using: &random)
            map.splice(stage: 0, replacingEditsAt: indices, with: replacement, shiftingLaterBy: delta)
            let rebuilt = PositionMap(edits: Self.spliced(edits, indices, replacement, delta))
            Self.assertSameAnswers(map, rebuilt, edits: edits)
        }
    }

    func testRepeatedSplicesMatchRebuild() {
        var random = SpliceRandom(seed: 0xA11CE)
        for _ in 0..<200 {
            var edits = Self.randomEdits(using: &random)
            var map = PositionMap(edits: edits)
            for _ in 0..<20 {
                let (indices, replacement, delta) = Self.randomSplice(of: edits, using: &random)
                map.splice(stage: 0, replacingEditsAt: indices, with: replacement, shiftingLaterBy: delta)
                edits = Self.spliced(edits, indices, replacement, delta)
            }
            XCTAssertEqual(map.edits(inStage: 0, indices: 0..<map.editCount(inStage: 0)).map(Self.key), edits.map(Self.key))
            Self.assertSameAnswers(map, PositionMap(edits: edits), edits: edits)
        }
    }

    func testSpliceOfOneStageLeavesTheOthersAndComposes() {
        var random = SpliceRandom(seed: 0x57A6E)
        for _ in 0..<400 {
            let first = Self.randomEdits(using: &random), second = Self.randomEdits(using: &random)
            var map = PositionMap(edits: first).followed(by: PositionMap(edits: second))
            XCTAssertEqual(map.stageCount, 2)
            let stage = random.int(0...1)
            let edits = stage == 0 ? first : second
            let (indices, replacement, delta) = Self.randomSplice(of: edits, using: &random)
            map.splice(stage: stage, replacingEditsAt: indices, with: replacement, shiftingLaterBy: delta)
            let rebuiltStage = Self.spliced(edits, indices, replacement, delta)
            let rebuilt = stage == 0
                ? PositionMap(edits: rebuiltStage).followed(by: PositionMap(edits: second))
                : PositionMap(edits: first).followed(by: PositionMap(edits: rebuiltStage))
            Self.assertSameAnswers(map, rebuilt, edits: first + second)
        }
    }

    func testSpliceDoesNotChangeACopy() {
        let edits: [Span] = [(2, 2, 0), (6, 1, 3), (10, 0, 1)]
        var map = PositionMap(edits: edits)
        let copy = map
        map.splice(stage: 0, replacingEditsAt: 1..<2, with: [(6, 4, 0)], shiftingLaterBy: 3)
        Self.assertSameAnswers(copy, PositionMap(edits: edits), edits: edits)
        Self.assertSameAnswers(map, PositionMap(edits: [(2, 2, 0), (6, 4, 0), (13, 0, 1)]), edits: edits)
    }

    func testEditIndicesSelectOffsetsInRange() {
        let map = PositionMap(edits: [(1, 1, 0), (4, 0, 2), (4, 2, 0), (9, 1, 1)])
        XCTAssertEqual(map.editIndices(inStage: 0, sourceOffsets: 0..<4), 0..<1)
        XCTAssertEqual(map.editIndices(inStage: 0, sourceOffsets: 4..<5), 1..<3)
        XCTAssertEqual(map.editIndices(inStage: 0, sourceOffsets: 5..<9), 3..<3)
        XCTAssertEqual(map.editIndices(inStage: 0, sourceOffsets: 0..<100), 0..<4)
        XCTAssertEqual(map.edits(inStage: 0, indices: 1..<3).map(Self.key), [[4, 0, 2], [4, 2, 0]])
    }

    /// 100k edits: a splice near the start updates every later edit in place.
    func testSpliceOnHundredThousandEditsIsFast() {
        let edits: [Span] = (0..<100_000).map { (sourceOffset: $0 * 20, sourceLength: 2, renderedLength: $0 % 3) }
        var map = PositionMap(edits: edits)
        let start = ContinuousClock.now
        for round in 0..<20 {
            let index = 100 + round
            map.splice(stage: 0, replacingEditsAt: index..<(index + 1), with: [(index * 20 + 1, 1, 0)], shiftingLaterBy: 1)
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .seconds(4), "20 splices took \(elapsed)")
        XCTAssertEqual(map.renderedPosition(fromSource: 2_000_000 + 20), PositionMap(edits: Self.spliceTwenty(edits)).renderedPosition(fromSource: 2_000_000 + 20))
    }

    // MARK: - Helpers

    private static func spliceTwenty(_ edits: [Span]) -> [Span] {
        var edits = edits
        for round in 0..<20 {
            let index = 100 + round
            edits = spliced(edits, index..<(index + 1), [(index * 20 + 1, 1, 0)], 1)
        }
        return edits
    }

    private static func key(_ edit: Span) -> [Int] { [edit.sourceOffset, edit.sourceLength, edit.renderedLength] }

    /// Sorted edits as a stage stores them: zero-length insertions, ties, and
    /// occasional overlaps, as the stripper and compact produce.
    private static func randomEdits(using random: inout SpliceRandom) -> [Span] {
        var offset = random.int(0...3)
        return (0..<random.int(0...14)).map { _ in
            if !random.chance(20) { offset += random.int(0...4) }
            return (sourceOffset: offset, sourceLength: random.int(0...3), renderedLength: random.int(0...3))
        }
    }

    /// A splice that keeps the stage sorted: a contiguous index range, new edits
    /// between its neighbours, and a shift that keeps the later edits after them.
    private static func randomSplice(of edits: [Span], using random: inout SpliceRandom) -> (Range<Int>, [Span], Int) {
        let lower = random.int(0...edits.count)
        let upper = random.int(lower...edits.count)
        let floor = lower > 0 ? edits[lower - 1].sourceOffset : 0
        var offset = floor + (random.chance(30) ? 0 : random.int(0...3))
        let replacement: [Span] = (0..<random.int(0...4)).map { _ in
            defer { offset += random.int(0...3) }
            return (sourceOffset: offset, sourceLength: random.int(0...3), renderedLength: random.int(0...3))
        }
        let last = replacement.last?.sourceOffset ?? floor
        guard upper < edits.count else { return (lower..<upper, replacement, random.int(-3...3)) }
        let minimum = last - edits[upper].sourceOffset
        return (lower..<upper, replacement, max(minimum, random.int(-3...4)))
    }

    private static func spliced(_ edits: [Span], _ indices: Range<Int>, _ replacement: [Span], _ delta: Int) -> [Span] {
        Array(edits[..<indices.lowerBound]) + replacement
            + edits[indices.upperBound...].map { (sourceOffset: $0.sourceOffset + delta, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) }
    }

    private static func assertSameAnswers(_ map: PositionMap, _ expected: PositionMap, edits: [Span],
                                          file: StaticString = #filePath, line: UInt = #line) {
        let reach = (edits.map { $0.sourceOffset + $0.sourceLength + $0.renderedLength }.max() ?? 0) + 12
        for position in -2...reach {
            XCTAssertEqual(map.renderedPosition(fromSource: position), expected.renderedPosition(fromSource: position),
                           "renderedPosition(\(position))", file: file, line: line)
            for upstream in [false, true] {
                XCTAssertEqual(map.sourcePosition(fromRendered: position, upstream: upstream),
                               expected.sourcePosition(fromRendered: position, upstream: upstream),
                               "sourcePosition(\(position), upstream: \(upstream))", file: file, line: line)
            }
            for length in [0, 1, 3] {
                let range = NSRange(location: max(0, position), length: length)
                XCTAssertEqual(map.sourceRange(fromRendered: range), expected.sourceRange(fromRendered: range), file: file, line: line)
                XCTAssertEqual(map.renderedRange(fromSource: range), expected.renderedRange(fromSource: range), file: file, line: line)
            }
        }
    }
}

/// SplitMix64, so randomised cases are reproducible.
private struct SpliceRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func chance(_ percent: Int) -> Bool { int(0...99) < percent }
}
