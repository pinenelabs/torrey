//
//  RangeSearchIndexTests.swift
//  TorreyTests
//
//  `RangeSearchIndex` replaced linear scans in the tokenizer and soft-break
//  joining. Each query must answer exactly what the scan it replaced did.
//

import XCTest
@testable import Torrey

final class RangeSearchIndexTests: XCTestCase {

    /// The predicates the tokenizer and renderer used before the index.
    private func scanIntersects(_ ranges: [NSRange], _ range: NSRange) -> Bool {
        ranges.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    private func scanContainsLocation(_ ranges: [NSRange], _ location: Int) -> Bool {
        ranges.contains { NSLocationInRange(location, $0) }
    }

    private func scanContains(_ ranges: [NSRange], _ range: NSRange) -> Bool {
        ranges.contains { range.location >= $0.location && NSMaxRange(range) <= NSMaxRange($0) }
    }

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    }

    func testMatchesLinearScansOnRandomRanges() {
        var rng = SplitMix64(state: 42)
        for round in 0..<300 {
            // Unsorted, overlapping, nested, duplicated, and empty ranges.
            let ranges = (0..<rng.int(0...25)).map { _ in NSRange(location: rng.int(0...60), length: rng.int(0...12) * (rng.int(0...4) == 0 ? 0 : 1)) }
            let index = RangeSearchIndex(ranges + ranges.prefix(2))
            for _ in 0..<40 {
                let query = NSRange(location: rng.int(0...75), length: rng.int(0...10))
                XCTAssertEqual(index.intersects(query), scanIntersects(ranges, query), "round \(round) intersects \(query) in \(ranges)")
                XCTAssertEqual(index.contains(query), scanContains(ranges, query), "round \(round) contains \(query) in \(ranges)")
                XCTAssertEqual(index.containsLocation(query.location), scanContainsLocation(ranges, query.location),
                               "round \(round) location \(query.location) in \(ranges)")
            }
        }
    }

    func testEdgeCases() {
        let empty = RangeSearchIndex([])
        XCTAssertFalse(empty.intersects(NSRange(location: 0, length: 5)))
        XCTAssertFalse(empty.contains(NSRange(location: 0, length: 0)))
        XCTAssertFalse(empty.containsLocation(0))

        let index = RangeSearchIndex([NSRange(location: 10, length: 5), NSRange(location: 3, length: 0), NSRange(location: 0, length: 30)])
        // Touching is not intersecting; an empty query never intersects.
        XCTAssertTrue(index.intersects(NSRange(location: 29, length: 1)))
        XCTAssertFalse(index.intersects(NSRange(location: 30, length: 4)))
        XCTAssertFalse(index.intersects(NSRange(location: 12, length: 0)))
        // An empty range contains only the empty range at its location;
        // NSLocationInRange is false for it.
        let emptyOnly = RangeSearchIndex([NSRange(location: 3, length: 0)])
        XCTAssertTrue(emptyOnly.contains(NSRange(location: 3, length: 0)))
        XCTAssertFalse(emptyOnly.contains(NSRange(location: 3, length: 1)))
        XCTAssertFalse(emptyOnly.containsLocation(3))
        XCTAssertFalse(emptyOnly.intersects(NSRange(location: 2, length: 3)))
        // A long early range reaches past later, shorter ones.
        XCTAssertTrue(index.contains(NSRange(location: 20, length: 10)))
        XCTAssertFalse(index.contains(NSRange(location: 20, length: 11)))
        XCTAssertTrue(index.containsLocation(29))
        XCTAssertFalse(index.containsLocation(30))
    }

    // MARK: - Tokenizer filters

    func testTokensStartingInsideInlineCodeAreDropped() {
        // `**` inside the code span must not become bold; the span itself stays.
        let tokens = HighlightTokenizer().tokens(in: "a `x **b** y` **c**")
        let bold = tokens.filter { $0.kind == .bold }
        XCTAssertEqual(bold.map(\.range), [NSRange(location: 14, length: 5)])
        XCTAssertEqual(tokens.filter { $0.kind == .codeInline }.map(\.range), [NSRange(location: 2, length: 11)])
    }

    func testTokensInsideAnImageAreDropped() {
        let tokens = HighlightTokenizer().tokens(in: "![**alt** text](p.png) and **bold**")
        XCTAssertEqual(tokens.filter { $0.kind == .image }.map(\.range), [NSRange(location: 0, length: 22)])
        XCTAssertEqual(tokens.filter { $0.kind == .bold }.map(\.range), [NSRange(location: 27, length: 8)])
    }

    func testListLinesOverlappingTasksAreNotLists() {
        let tokens = HighlightTokenizer().tokens(in: "- [ ] one\n- two\n  - [x] three\n* four")
        XCTAssertEqual(tokens.filter { $0.kind == .list }.map(\.range), [NSRange(location: 10, length: 2), NSRange(location: 30, length: 2)])
        XCTAssertEqual(tokens.filter { $0.kind == .taskUnchecked || $0.kind == .taskChecked }.count, 2)
    }
}
