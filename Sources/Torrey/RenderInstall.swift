//
//  RenderInstall.swift
//  Torrey
//
//  Where a full render differs from the text a provisional Render state
//  shows, so installing it replaces only those parts.
//

import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Compares two renderings of one source slice by slice, aligned through
/// their position maps, without reading a text storage.
///
/// The source is cut at its *boundaries*: its start and end, and the start
/// of every blank line. Each map turns the boundaries into a partition of its
/// rendered text (maps are monotone), so slice *i* of one rendering shows the
/// same source as slice *i* of the other. Replacing every differing slice of
/// the shown text by the full render's leaves the full render's text: the
/// other slices are already equal, string and attributes. A rendered
/// paragraph never crosses a blank line, so a slice holds whole paragraphs
/// (photos' paragraph styles included).
nonisolated package enum RenderInstall {
    /// The source ranges (between boundaries, merged, in location order)
    /// whose slices of `shown` (rendered as `shownMap` describes) and `full`
    /// (as `fullMap` does) differ in text or attributes. Attachments compare
    /// by value, fonts by name, size and descriptor, everything else by
    /// `isEqual`. Nil when a map does not partition its text (the caller
    /// replaces everything).
    package static func differingRanges(source: NSString, shown: NSAttributedString, shownMap: PositionMap,
                                       full: NSAttributedString, fullMap: PositionMap) -> [NSRange]? {
        let length = source.length
        guard shownMap.renderedPosition(fromSource: length) == shown.length,
              fullMap.renderedPosition(fromSource: length) == full.length else { return nil }
        let shownText = units(of: shown.string as NSString), fullText = units(of: full.string as NSString)
        let a = shown as CFAttributedString, b = full as CFAttributedString

        func sameSlice(_ x: Range<Int>, _ y: Range<Int>) -> Bool {
            guard x.count == y.count else { return false }
            guard x.isEmpty || shownText.withUnsafeBufferPointer({ p in
                fullText.withUnsafeBufferPointer { q in
                    memcmp(p.baseAddress! + x.lowerBound, q.baseAddress! + y.lowerBound, x.count * 2) == 0
                }
            }) else { return false }
            var offset = 0
            while offset < x.count {
                var runA = CFRange(), runB = CFRange()
                let first = CFAttributedStringGetAttributes(a, x.lowerBound + offset, &runA)
                let second = CFAttributedStringGetAttributes(b, y.lowerBound + offset, &runB)
                if let first, let second, !CFEqual(first, second),
                   !attributesEqual(first as NSDictionary, second as NSDictionary) { return false }
                let next = min(runA.location + runA.length - x.lowerBound, runB.location + runB.length - y.lowerBound)
                guard next > offset else { return false }
                offset = next
            }
            return true
        }

        var ranges: [NSRange] = []
        var previous = 0, shownStart = 0, fullStart = 0
        var location = 0
        while true {
            let boundary = nextBoundary(after: location, in: source)
            let shownEnd = shownMap.renderedPosition(fromSource: boundary)
            let fullEnd = fullMap.renderedPosition(fromSource: boundary)
            guard shownEnd >= shownStart, fullEnd >= fullStart, shownEnd <= shown.length, fullEnd <= full.length else { return nil }
            if !sameSlice(shownStart..<shownEnd, fullStart..<fullEnd) {
                if let last = ranges.last, NSMaxRange(last) == previous {
                    ranges[ranges.count - 1].length = boundary - last.location
                } else {
                    ranges.append(NSRange(location: previous, length: boundary - previous))
                }
            }
            if boundary >= length { break }
            previous = boundary
            shownStart = shownEnd
            fullStart = fullEnd
            location = boundary
        }
        return ranges
    }

    /// `range` grown to the boundaries `differingRanges` cuts the source at.
    package static func boundaries(around range: NSRange, in source: NSString) -> NSRange {
        let start = previousBoundary(atOrBefore: min(max(0, range.location), source.length), in: source)
        let end = NSMaxRange(range) <= start ? start : nextBoundary(after: NSMaxRange(range) - 1, in: source)
        return NSRange(location: start, length: max(start, end) - start)
    }

    /// The last boundary at or before `location`.
    static func previousBoundary(atOrBefore location: Int, in source: NSString) -> Int {
        var line = MarkdownSegments.line(containing: location, in: source)
        while true {
            if MarkdownSegments.isBlank(line, in: source) || line.start == 0 { return line.start }
            line = MarkdownSegments.line(containing: line.start - 1, in: source)
        }
    }

    /// Merges `ranges` (any order) into disjoint ranges in location order; touching ones join.
    package static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// The first boundary after `location`: the start of the next blank
    /// line (a line that starts after `location`), or the source's length.
    static func nextBoundary(after location: Int, in source: NSString) -> Int {
        let length = source.length
        guard location < length else { return length }
        var line = MarkdownSegments.line(containing: location, in: source)
        while line.end < length {
            let next = MarkdownSegments.line(containing: line.end, in: source)
            if MarkdownSegments.isBlank(next, in: source) { return next.start }
            guard next.end > next.start else { break }
            line = next
        }
        return length
    }

    private static func units(of string: NSString) -> [unichar] {
        var buffer = [unichar](repeating: 0, count: string.length)
        if string.length > 0 { string.getCharacters(&buffer, range: NSRange(location: 0, length: string.length)) }
        return buffer
    }

    /// Two attribute dictionaries compared value by value (`RenderPresentation.valuesEqual`).
    static func attributesEqual(_ a: NSDictionary, _ b: NSDictionary) -> Bool {
        guard a.count == b.count else { return false }
        for (key, value) in a {
            guard let name = key as? String, let other = b[key],
                  RenderPresentation.valuesEqual(NSAttributedString.Key(name), value, other) else { return false }
        }
        return true
    }
}
