//
//  MarkdownTableLine.swift
//  Torrey
//
//  The cell structure of one GFM table line, shared by the stripper (which
//  turns a row into tab-separated cells) and the renderer (which reads the
//  delimiter row's alignment colons).
//

import Foundation

/// The cells of one GFM table line, located in that line's own UTF-16 offsets.
///
/// Splits exactly as `MarkdownTableSource.cellSpans(in:)` in TorreyEditor
/// does, so Render mode and the table commands agree on what a cell is: a
/// backslash-escaped `|` does not split, nor does a `|` inside a matched run
/// of backticks (an inline code span). A blank segment before a leading pipe
/// or after a trailing pipe is not a cell.
nonisolated struct MarkdownTableLine {
    /// The tokenizer's delimiter row syntax. A leading pipe is required.
    static let delimiterPattern = try! NSRegularExpression(
        pattern: "^[ \\t]*\\|[ \\t]*:?-+:?[ \\t]*(\\|[ \\t]*:?-*:?[ \\t]*)*\\|?[ \\t]*$",
        options: .anchorsMatchLines
    )

    /// Each cell's content with surrounding spaces and tabs trimmed. An
    /// empty cell's content is the empty range just before its closing pipe.
    let cells: [NSRange]
    /// Whether the line's first non-blank character is `|`.
    let hasLeadingPipe: Bool
    /// The backslash of each escaped pipe (`\|`, an odd run of backslashes
    /// before a `|`), wherever it is: Render shows the pipe without it.
    let escapedPipeBackslashes: [Int]
    /// Whether some cell's content holds a tab, which the grid's tab stops cannot show.
    let hasTabInContent: Bool

    private static let backtick: unichar = 0x60
    private static let pipe: unichar = 0x7C
    private static let backslash: unichar = 0x5C
    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let openBracket: unichar = 0x5B

    /// Splits `line`, the content of one line (no line terminator).
    init(_ line: NSString, recognizesWikiLinks: Bool = false) {
        let length = line.length
        let closedBackticks = recognizesWikiLinks ? RangeSearchIndex(MarkdownWikiLink.closedBacktickSpans(in: line)) : RangeSearchIndex([])
        var raw: [NSRange] = []
        var escapes: [Int] = []
        var cellStart = 0
        var backslashCount = 0
        var codeFenceLength = 0
        var index = 0
        while index < length {
            let character = line.character(at: index)
            if character == Self.backtick, backslashCount.isMultiple(of: 2) {
                var runEnd = index + 1
                while runEnd < length, line.character(at: runEnd) == Self.backtick { runEnd += 1 }
                let runLength = runEnd - index
                if codeFenceLength == 0 {
                    codeFenceLength = runLength
                } else if codeFenceLength == runLength {
                    codeFenceLength = 0
                }
                index = runEnd
                backslashCount = 0
                continue
            }
            if recognizesWikiLinks, codeFenceLength == 0, character == Self.openBracket,
               let wiki = MarkdownWikiLink.parse(in: line, at: index, limit: length),
               !closedBackticks.containsLocation(NSMaxRange(wiki.range) - 1) {
                // Inside a valid wikilink, neither `|` nor `\|` splits a cell.
                // Backslashes before `keptRange` (e.g. `\` in `[[Page\|Alias]]`)
                // are removed by the wikilink prefix edit; only an escaped `\|`
                // inside `keptRange` needs its backslash stripped separately.
                var keptBackslashes = 0
                for k in wiki.keptRange.location..<NSMaxRange(wiki.keptRange) {
                    let ch = line.character(at: k)
                    if ch == Self.pipe, !keptBackslashes.isMultiple(of: 2), !closedBackticks.containsLocation(k) {
                        escapes.append(k - 1)
                    }
                    keptBackslashes = ch == Self.backslash ? keptBackslashes + 1 : 0
                }
                index = NSMaxRange(wiki.range)
                backslashCount = 0
                continue
            }
            if character == Self.pipe {
                if !backslashCount.isMultiple(of: 2) {
                    escapes.append(index - 1)
                } else if codeFenceLength == 0 {
                    raw.append(NSRange(location: cellStart, length: index - cellStart))
                    cellStart = index + 1
                }
            }
            backslashCount = character == Self.backslash ? backslashCount + 1 : 0
            index += 1
        }
        raw.append(NSRange(location: cellStart, length: length - cellStart))

        func isBlank(_ range: NSRange) -> Bool {
            (range.location..<NSMaxRange(range)).allSatisfy {
                let character = line.character(at: $0)
                return character == Self.space || character == Self.tab
            }
        }
        var first = 0
        while first < length, [Self.space, Self.tab].contains(line.character(at: first)) { first += 1 }
        var last = length - 1
        while last >= 0, [Self.space, Self.tab].contains(line.character(at: last)) { last -= 1 }
        hasLeadingPipe = first < length && line.character(at: first) == Self.pipe
        let hasTrailingPipe = last >= 0 && line.character(at: last) == Self.pipe
            && !escapes.contains(last - 1)
        if hasLeadingPipe, let cell = raw.first, isBlank(cell) { raw.removeFirst() }
        if hasTrailingPipe, let cell = raw.last, isBlank(cell) { raw.removeLast() }

        cells = raw.map { range in
            var start = range.location
            var end = NSMaxRange(range)
            while start < end, [Self.space, Self.tab].contains(line.character(at: start)) { start += 1 }
            while end > start, [Self.space, Self.tab].contains(line.character(at: end - 1)) { end -= 1 }
            return NSRange(location: start, length: end - start)
        }
        escapedPipeBackslashes = escapes
        hasTabInContent = cells.contains { cell in
            (cell.location..<NSMaxRange(cell)).contains { line.character(at: $0) == Self.tab }
        }
    }

    /// The alignment each cell of a delimiter row (`| :--- | ---: |`) asks for.
    func alignments(in line: NSString) -> [MarkdownRenderer.TableLayout.ColumnAlignment] {
        cells.map { cell in
            let text = line.substring(with: cell)
            let left = text.hasPrefix(":")
            let right = text.hasSuffix(":") && text.count > 1
            switch (left, right) {
            case (true, true): return .center
            case (false, true): return .right
            default: return .left
            }
        }
    }
}
