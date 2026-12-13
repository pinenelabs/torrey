//
//  MarkdownSegmentsTests.swift
//  TorreyTests
//
//  `MarkdownSegments` scans lines lazily; these tests compare it with an
//  explicit list of lines and segments built for the whole source.
//

import XCTest
@testable import Torrey

final class MarkdownSegmentsTests: XCTestCase {

    // MARK: - Oracle

    /// Every line of `source` with its blank flag, split independently of
    /// `MarkdownSegments`: terminators are LF, CR, CRLF, U+0085, U+2028 and
    /// U+2029, and a source that is empty or ends in a terminator has an
    /// empty last line.
    private struct Lines {
        var starts: [Int] = [], ends: [Int] = [], blank: [Bool] = []

        init(_ source: String) {
            let units = Array(source.utf16)
            var start = 0, index = 0
            func add(contentsEnd: Int, end: Int) {
                starts.append(start)
                ends.append(end)
                let contents = String(utf16CodeUnits: Array(units[start..<contentsEnd]), count: contentsEnd - start)
                blank.append(contents.trimmingCharacters(in: .whitespaces).isEmpty
                             && contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                start = end
            }
            while index < units.count {
                let unit = units[index]
                if unit == 0x0D, index + 1 < units.count, units[index + 1] == 0x0A {
                    add(contentsEnd: index, end: index + 2)
                    index += 2
                } else if [0x0A, 0x0D, 0x85, 0x2028, 0x2029].contains(unit) {
                    add(contentsEnd: index, end: index + 1)
                    index += 1
                } else {
                    index += 1
                }
            }
            // The last line: text without a terminator, or empty after one.
            add(contentsEnd: units.count, end: units.count)
        }

        func index(containing location: Int) -> Int {
            // The last line starting at or before `location`.
            var low = 0, high = starts.count
            while low < high {
                let middle = (low + high) / 2
                if starts[middle] <= location { low = middle + 1 } else { high = middle }
            }
            return low - 1
        }

        /// The window of the segment holding line `index` (non-blank).
        func segmentWindow(of index: Int) -> NSRange {
            var first = index, last = index
            while first > 0, !blank[first - 1] { first -= 1 }
            while last + 1 < starts.count, !blank[last + 1] { last += 1 }
            let start = first > 0 ? starts[first - 1] : 0
            return NSRange(location: start, length: ends[last] - start)
        }
    }

    /// The expected window: the union of the windows of the segments
    /// whose lines `range` touches (with the line at its end), each touched
    /// blank line as itself, and the segment right after a blank last line.
    private static func expectedWindow(covering range: NSRange, in lines: Lines) -> NSRange? {
        let first = lines.index(containing: range.location), last = lines.index(containing: NSMaxRange(range))
        var parts: [NSRange] = []
        for index in first...last {
            parts.append(lines.blank[index] ? NSRange(location: lines.starts[index], length: lines.ends[index] - lines.starts[index])
                                            : lines.segmentWindow(of: index))
        }
        if lines.blank[last], last + 1 < lines.starts.count, !lines.blank[last + 1] {
            parts.append(lines.segmentWindow(of: last + 1))
        }
        let start = parts.map(\.location).min()!, end = parts.map(NSMaxRange).max()!
        return end - start <= MarkdownSegments.maximumWindowLength ? NSRange(location: start, length: end - start) : nil
    }

    // MARK: - window(covering:)

    func testWindowCoveringMatchesTheDefinition() {
        var random = WindowRandom(seed: 0x5E6_0001)
        var sources = WindowSpliceCorpus.all
        for _ in 0..<150 { sources.append(WindowSpliceCorpus.randomDocument(using: &random)) }
        sources.append(LargeMarkdownFixture.document(targetLength: 6_000))
        for source in sources {
            let ns = source as NSString
            let lines = Lines(source)
            for location in 0...ns.length {
                for length in Set([0, 1, 3, 9].filter { location + $0 <= ns.length }) {
                    let range = NSRange(location: location, length: length)
                    let actual = MarkdownSegments.window(covering: range, in: ns)
                    let expected = Self.expectedWindow(covering: range, in: lines)
                    guard actual == expected else {
                        return XCTFail("window(covering: \(range)) = \(String(describing: actual)), expected \(String(describing: expected)) in \(WindowSpliceCorpus.escaped(source))")
                    }
                }
            }
        }
    }

    func testWindowExamples() {
        let source = "# Title\n\nPara one\nmore\n\n\n- item\n\nEnd" as NSString
        // Inside "Para one": from the blank line before it to the end of "more\n".
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 11, length: 0), in: source), NSRange(location: 8, length: 15))
        // The first segment has no blank line before it.
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 2, length: 0), in: source), NSRange(location: 0, length: 8))
        // A blank line right before a segment covers that segment.
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 8, length: 0), in: source), NSRange(location: 8, length: 15))
        // A blank line followed by a blank line is its own window.
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 23, length: 0), in: source), NSRange(location: 23, length: 1))
        // The last segment ends at the source's end.
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: source.length, length: 0), in: source),
                       NSRange(location: 32, length: 4))
        // A range touching two segments covers both and what lies between.
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 3, length: 10), in: source), NSRange(location: 0, length: 23))
        // A form-feed line is not blank (it holds no `.whitespaces` only), so it joins segments.
        let feed = "a\n\u{0C}\nb\n\nc" as NSString
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 0, length: 0), in: feed), NSRange(location: 0, length: 6))
    }

    func testWindowsOverTheLimitAreNil() {
        let long = String(repeating: "word ", count: 14_000) as NSString  // one 70K line
        XCTAssertNil(MarkdownSegments.window(covering: NSRange(location: 10, length: 0), in: long))
        let short = ("Para\n\n" + String(repeating: "word ", count: 14_000)) as NSString
        XCTAssertEqual(MarkdownSegments.window(covering: NSRange(location: 1, length: 0), in: short), NSRange(location: 0, length: 5))
    }

    // MARK: - windows(old:new:)

    /// For random edits, line breaks included: the pair starts together,
    /// differs by the edit's delta, covers the edit, is the text outside it
    /// shared, and each side is a valid window (a fixed point of covering
    /// its own lines) that the definition gives for an unchanged structure.
    func testWindowPairsOfEdits() {
        var random = WindowRandom(seed: 0x5E6_0002)
        var sources = WindowSpliceCorpus.all
        for _ in 0..<120 { sources.append(WindowSpliceCorpus.randomDocument(using: &random)) }
        let replacements = ["", "x", "\n", "\n\n", "a\nb", " ", "\r\n", "\u{2028}", "word\n\nword"]
        for source in sources {
            let old = source as NSString
            for _ in 0..<12 {
                let location = random.int(0...old.length)
                let length = random.chance(40) ? random.int(0...min(6, old.length - location)) : 0
                let range = NSRange(location: location, length: length)
                let replacement = random.element(replacements)
                let new = old.replacingCharacters(in: range, with: replacement) as NSString
                let delta = (replacement as NSString).length - length
                let context = "\(range) → \(WindowSpliceCorpus.escaped(replacement)) in \(WindowSpliceCorpus.escaped(source))"
                guard let (o, n) = MarkdownSegments.windows(old: old, new: new, replacing: range, with: (replacement as NSString).length) else {
                    return XCTFail("nil windows for \(context)")
                }
                XCTAssertEqual(o.location, n.location, context)
                XCTAssertEqual(NSMaxRange(n), NSMaxRange(o) + delta, context)
                XCTAssertLessThanOrEqual(o.location, range.location, context)
                XCTAssertGreaterThanOrEqual(NSMaxRange(o), NSMaxRange(range), context)
                XCTAssertEqual(old.substring(to: o.location), new.substring(to: n.location), context)
                XCTAssertEqual(old.substring(from: NSMaxRange(o)), new.substring(from: NSMaxRange(n)), context)
                for (window, text) in [(o, old), (n, new)] {
                    XCTAssertTrue(Self.isWindow(window, in: text), "\(window) is no window: \(context)")
                }
                if !(replacement + old.substring(with: range)).contains(where: \.isNewline) {
                    // Same line structure: the windows covering the edit, unless a line (un)blanked.
                    let line = MarkdownSegments.line(containing: range.location, in: old)
                    let newLine = MarkdownSegments.line(containing: range.location, in: new)
                    if MarkdownSegments.isBlank(line, in: old) == MarkdownSegments.isBlank(newLine, in: new) {
                        XCTAssertEqual(o, MarkdownSegments.window(covering: range, in: old), context)
                    }
                }
            }
        }
    }

    /// A window starts at 0 or at a blank line, and ends at the source's end
    /// or at the end of a line followed by a blank line.
    private static func isWindow(_ window: NSRange, in source: NSString) -> Bool {
        let lines = Lines(source as String)
        guard let first = lines.starts.firstIndex(of: window.location) else { return false }
        guard window.location == 0 || lines.blank[first] || window.length == 0 else { return false }
        if NSMaxRange(window) == source.length { return true }
        guard let next = lines.starts.firstIndex(of: NSMaxRange(window)) else { return false }
        return lines.blank[next]
    }
}
