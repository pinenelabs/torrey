//
//  MarkdownSegments.swift
//  Torrey
//
//  Lines, blank lines, segments and windows: the units an incremental
//  Highlight, Text or Render pass re-tokenizes after an edit.
//

import Foundation

/// Lines, blank lines, segments and windows of Markdown source, in UTF-16.
///
/// - A *line* follows `getLineStart` semantics: it ends after LF, CR, CRLF,
///   U+0085, U+2028 or U+2029. A source ending in a line break has an empty
///   line at its end.
/// - A line is *blank* when its contents (without the terminator) hold only
///   `.whitespaces`, the test the stripper and the renderer use. Such a line
///   is also blank by `.whitespacesAndNewlines` (`MarkdownBlock`'s test);
///   requiring both makes a form-feed line non-blank.
/// - A *segment* is a maximal run of non-blank lines.
/// - The *window* of a segment runs from the start of the blank line before
///   it (0 when there is none) to the end of its last line, terminator
///   included. A window therefore starts at 0 or at a blank line, and ends at
///   the source's end or before a blank line: no token that stays on one line
///   can see past it, and the leading blank line keeps a first heading off
///   location 0 (header spacing), keeps frontmatter detection off, and gives
///   lookbehinds the same line break the full source does.
///
/// Every operation scans only the lines it returns (and one line on either
/// side); nothing is indexed.
nonisolated public enum MarkdownSegments {
    /// Windows longer than this (UTF-16 code units) are not worth splicing.
    public static let maximumWindowLength = 65_536

    /// One line: `start..<end` includes the terminator, `start..<contentsEnd` excludes it.
    public struct Line: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let contentsEnd: Int

        public var range: NSRange { NSRange(location: start, length: end - start) }
        public var contents: NSRange { NSRange(location: start, length: contentsEnd - start) }
    }

    /// The line containing `location` (0...length). At the length of a source
    /// ending in a line break, the empty line after it.
    public static func line(containing location: Int, in source: NSString) -> Line {
        var start = 0, end = 0, contentsEnd = 0
        source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return Line(start: start, end: end, contentsEnd: contentsEnd)
    }

    static func hasBlankLine(before start: Int, in source: NSString) -> Bool {
        start > 0 && isBlank(line(containing: start - 1, in: source), in: source)
    }

    /// Whether `line` holds only `.whitespaces` (tab and Unicode space separators).
    public static func isBlank(_ line: Line, in source: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd {
            guard isSpace(source.character(at: index)) else { return false }
            index += 1
        }
        return true
    }

    /// Whether `unit` is in `.whitespaces`. Every member is in the BMP.
    static func isSpace(_ unit: unichar) -> Bool {
        if unit == 0x20 || unit == 0x09 { return true }
        if unit < 0x80 { return false }
        return Unicode.Scalar(unit).map { CharacterSet.whitespaces.contains($0) } ?? false
    }

    /// Whether `unit` is a regular expression `\s` (tab, line breaks, vertical
    /// tab, form feed, Unicode spaces): `.whitespacesAndNewlines`.
    static func isRegexWhitespace(_ unit: unichar) -> Bool {
        if unit == 0x20 || (0x09...0x0D).contains(unit) { return true }
        if unit < 0x80 { return false }
        return Unicode.Scalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    /// Whether `unit` ends a line for `getLineStart`: LF, CR, U+0085, U+2028, U+2029.
    static func isLineBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Whether `unit` ends a paragraph for `paragraphRange(for:)`: LF, CR, U+2029.
    static func isParagraphBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2029
    }

    // MARK: - Windows

    /// The window covering `range`: the union of the windows of the segments
    /// whose lines `range` touches, including the line at its end. A touched
    /// blank line is covered as itself; when the last touched line is blank,
    /// the segment right after it is covered too, so the window still ends at
    /// the source's end or before a blank line.
    ///
    /// - Returns: nil when the window would exceed `maximumWindowLength`.
    public static func window(covering range: NSRange, in source: NSString) -> NSRange? {
        let length = source.length
        guard range.location >= 0, NSMaxRange(range) <= length else { return nil }
        let first = line(containing: range.location, in: source)
        let last = NSMaxRange(range) == range.location ? first : line(containing: NSMaxRange(range), in: source)
        return window(from: first, through: last, in: source)
    }

    /// The window of the lines `first` through `last`: from the first line's
    /// segment window start (the line itself when blank) to the last line's
    /// segment end (when blank, its end, or the following segment's end).
    /// Applied to a window's own first and last lines, it returns that window.
    static func window(from first: Line, through last: Line, in source: NSString) -> NSRange? {
        let length = source.length
        let limit = maximumWindowLength

        var start = first.start
        if !isBlank(first, in: source) {
            // Up to the segment's first line, then the blank line before it.
            var current = first
            while current.start > 0 {
                let previous = line(containing: current.start - 1, in: source)
                if isBlank(previous, in: source) {
                    current = previous
                    break
                }
                current = previous
                guard last.end - current.start <= limit else { return nil }
            }
            start = current.start
        }

        var end = last.end
        var current = last
        if isBlank(last, in: source) {
            if last.end < length {
                let next = line(containing: last.end, in: source)
                if !isBlank(next, in: source) { current = next } else { return checked(start, end) }
            } else {
                return checked(start, end)
            }
        }
        // Down to the segment's last line.
        while current.end < length {
            let next = line(containing: current.end, in: source)
            if isBlank(next, in: source) { break }
            current = next
            guard current.end - start <= limit else { return nil }
        }
        end = current.end
        return checked(start, end)
    }

    private static func checked(_ start: Int, _ end: Int) -> NSRange? {
        end - start <= maximumWindowLength ? NSRange(location: start, length: end - start) : nil
    }

    /// The windows an edit replacing `range` of `old` with `length` code units
    /// changes, in `old` and in `new` (the source after the edit): starting
    /// with the windows covering the edit in each, both grow until they start
    /// at the same location and the new one ends `length - range.length`
    /// later than the old one. The text before and after them is then the
    /// same in both sources. Edits that add or remove line breaks, or blank
    /// or unblank a line, merge or split segments; the pair covers that.
    ///
    /// - Returns: nil when either window would exceed `maximumWindowLength`.
    public static func windows(old: NSString, new: NSString, replacing range: NSRange, with length: Int) -> (old: NSRange, new: NSRange)? {
        let delta = length - range.length
        guard range.location >= 0, NSMaxRange(range) <= old.length, new.length == old.length + delta else { return nil }
        guard var oldWindow = window(covering: range, in: old),
              var newWindow = window(covering: NSRange(location: range.location, length: length), in: new) else { return nil }
        while true {
            let start = min(oldWindow.location, newWindow.location)
            let oldEnd = max(NSMaxRange(oldWindow), NSMaxRange(newWindow) - delta)
            if oldWindow.location == start, newWindow.location == start,
               NSMaxRange(oldWindow) == oldEnd, NSMaxRange(newWindow) == oldEnd + delta {
                return (oldWindow, newWindow)
            }
            guard let grownOld = window(lines: start..<oldEnd, in: old),
                  let grownNew = window(lines: start..<(oldEnd + delta), in: new) else { return nil }
            oldWindow = grownOld
            newWindow = grownNew
        }
    }

    /// The window of the lines holding the code units of `span` (a window's
    /// own span returns that window); an empty span covers its line.
    private static func window(lines span: Range<Int>, in source: NSString) -> NSRange? {
        let first = line(containing: span.lowerBound, in: source)
        let last = span.upperBound > span.lowerBound ? line(containing: span.upperBound - 1, in: source) : first
        return window(from: first, through: last, in: source)
    }

    /// The lines `range` touches, including the line at its end (an empty
    /// range touches its line).
    public static func lines(touching range: NSRange, in source: NSString) -> NSRange {
        let start = source.lineRange(for: NSRange(location: min(range.location, source.length), length: 0)).location
        let end = NSMaxRange(source.lineRange(for: NSRange(location: min(NSMaxRange(range), source.length), length: 0)))
        return NSRange(location: start, length: end - start)
    }
}
