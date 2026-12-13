//
//  GridTableEditPolicy.swift
//  TorreyEditor
//
//  How a Render-mode edit inside a table shown as an aligned grid becomes
//  a source edit that keeps the table a table.
//

import Torrey
import Foundation

/// Rewrites a proposed source edit that touches a GFM table Render mode
/// shows as an aligned grid (`MarkdownRenderer.TableLayout.isGrid`), so the
/// edit lands inside cells and never breaks the table's structure.
///
/// A grid shows each row as tab-separated cells with the pipes, padding and
/// the delimiter row hidden, so several source positions share one rendered
/// position and a mapped edit can land on structure the user cannot see.
/// Callers map the rendered edit to source as usual, then pass it here; a
/// `nil` result means the edit does not concern a grid and proceeds unchanged.
///
/// Rules, in source terms (cell content is a cell's text between its pipes,
/// spaces trimmed; see `MarkdownTableSource.cellRange`):
/// - **Typing** (no line break) on a row's line but outside its cells —
///   before the leading pipe, after the trailing pipe, at the end of the
///   document, or in the hidden delimiter row — goes to the start of the
///   row's first cell (before) or the end of its last cell (after; the
///   delimiter row counts as the end of the header). A `|` typed or pasted
///   into a cell is written `\|`; line breaks in pasted text become one space.
/// - **Return** never splits a row: the caret moves to the end of the same
///   column's cell on the next row, and on the last row an empty row is
///   appended (`MarkdownTableSource` re-serializes the table) with the
///   caret in it, as one edit. Return at the very start of the header
///   inserts a line break before the table instead. Return with a
///   selection inside one row moves the same way without deleting it.
/// - **A collapsed Backspace or forward Delete** that would remove
///   structure — a cell-boundary pipe, a line break between table lines,
///   anything in the delimiter row, or the line break joining a non-blank
///   neighbouring line to the table — changes nothing: the caret moves to
///   the end of the previous cell (Backspace) or the start of the next one
///   (Delete), or across that outer line break. Deleting a shown `|` of
///   an escaped `\|` removes its backslash too.
/// - **A selection edit** keeps its mapped range, except: within one row
///   its ends are clamped into the row's cells (the outer pipes stay); and
///   the delimiter row is never left half-deleted or merged. When the
///   range covers the whole header line, the delimiter row (with its line
///   break) is removed too and the table dissolves into text; otherwise a
///   range reaching into the header's line break or the delimiter row
///   keeps the header's last cell end, its trailing pipe, its line break
///   and the delimiter row, deleting only the selected text on either side.
///
/// A Tab (`"\t"`) is left to the caller's own rules.
public nonisolated enum GridTableEditPolicy {

    /// Which way a collapsed (single caret) deletion deletes.
    public enum Deletion: Sendable, Equatable {
        /// Backspace: the deleted text is before the caret.
        case backward
        /// Forward Delete: the deleted text is after the caret.
        case forward
    }

    /// The source edit to make instead of replacing `range` of `source` with
    /// `replacement`, or nil when the edit touches no table in `gridTables`.
    ///
    /// The result's `selectionAfter` is always set: the source selection to
    /// show afterwards. A result with an empty range and replacement changes
    /// nothing but the caret (no undo step is needed).
    ///
    /// - Parameters:
    ///   - range: The proposed edit's source range (from the rendered edit's mapping).
    ///   - replacement: The text typed, pasted or dictated; empty for a deletion.
    ///   - deletion: The direction of a collapsed deletion (the rendered
    ///     selection was a caret and `replacement` is empty), else nil.
    ///   - source: The source the edit applies to.
    ///   - gridTables: `sourceRange` of every table the current render shows
    ///     as a grid (`TableLayout.isGrid`), for this `source`.
    public static func edit(replacing range: NSRange, with replacement: String, deletion: Deletion? = nil,
                            in source: String, gridTables: [NSRange],
                            recognizesWikiLinks: Bool = false,
                            recognizesFrontmatter: Bool = true) -> MarkdownEditing.Change? {
        let ns = source as NSString
        guard replacement != "\t", range.location >= 0, NSMaxRange(range) <= ns.length,
              let span = gridTables.first(where: { table in
                  range.location <= NSMaxRange(table) + 1 && NSMaxRange(range) + 1 >= table.location
              }),
              let grid = Grid(source: source, tableAt: span, recognizesWikiLinks: recognizesWikiLinks,
                              recognizesFrontmatter: recognizesFrontmatter) else { return nil }

        if let deletion, replacement.isEmpty, range.length > 0 {
            let candidate = grid.collapsedDeletion(range, direction: deletion)
            guard recognizesWikiLinks, let candidate else { return candidate }
            return grid.preservingWikiLinkCellCount(candidate, originalRange: range, deletion: deletion)
        }
        let range = deletion == nil ? grid.extendingWholeRows(range) : range
        if range.length > 0, let edit = grid.delimiterSafeEdit(range, replacement: replacement) {
            return edit
        }
        guard let row = grid.row(containing: range.location),
              grid.row(containing: NSMaxRange(range)) == row else {
            // Spanning lines (or outside the table entirely): mapped semantics.
            return grid.touches(range) ? change(range, replacement) : nil
        }
        if replacement == "\n" || replacement == "\r\n" || replacement == "\r" || replacement == "\u{2028}" {
            return grid.returnEdit(at: range, row: row)
        }
        var clamped = grid.clamped(range, row: row)
        if clamped.length == 0, !replacement.isEmpty,
           let empty = grid.cells[row].first(where: { $0.content.length == 0 && $0.content.location == clamped.location }),
           empty.raw.length >= 2 {
            // Typing into an empty cell starts after its opening pipe's space, not against its closing pipe.
            clamped.location = empty.raw.location + 1
        }
        let text = escapingPipes(in: replacement, at: clamped, of: ns)
        let candidate = change(clamped, text)
        guard recognizesWikiLinks else { return candidate }
        return grid.preservingWikiLinkCellCount(candidate, originalRange: clamped, deletion: nil)
    }

    // MARK: - Helpers

    private static func change(_ range: NSRange, _ replacement: String, caret: Int? = nil) -> MarkdownEditing.Change {
        MarkdownEditing.Change(range: range, replacement: replacement,
                               selectionAfter: NSRange(location: caret ?? range.location + replacement.utf16.count, length: 0))
    }

    private static let pipe: unichar = 0x7C
    private static let backslash: unichar = 0x5C

    /// `text` as one cell's content replacing `range` of `source`: line
    /// breaks become single spaces and each `|` not already escaped (by
    /// backslashes before it, in `source` or `text`) gains a backslash. A
    /// trailing odd run of backslashes that would escape a pipe right after
    /// `range` is doubled, so it cannot join two cells.
    static func escapingPipes(in text: String, at range: NSRange, of source: NSString) -> String {
        guard !text.isEmpty else { return text }
        let flat = text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
        var run = 0
        var index = range.location - 1
        while index >= 0, source.character(at: index) == backslash { run += 1; index -= 1 }
        var result: [unichar] = []
        for unit in flat.utf16 {
            if unit == pipe, run.isMultiple(of: 2) { result.append(backslash) }
            result.append(unit)
            run = unit == backslash ? run + 1 : 0
        }
        let after = NSMaxRange(range)
        if !run.isMultiple(of: 2), after < source.length, source.character(at: after) == pipe {
            result.append(backslash)
        }
        return String(utf16CodeUnits: result, count: result.count)
    }

    /// One grid table's lines and cells, in source offsets.
    private struct Grid {
        let source: String
        let ns: NSString
        /// Header, delimiter, then each row: content ranges (no line break).
        let lines: [NSRange]
        /// Each line's cells (for the delimiter: empty), offsets absolute.
        let cells: [[(raw: NSRange, content: NSRange)]]
        let recognizesWikiLinks: Bool
        let recognizesFrontmatter: Bool

        init?(source: String, tableAt span: NSRange, recognizesWikiLinks: Bool = false, recognizesFrontmatter: Bool = true) {
            guard let table = MarkdownTableSource.locateTable(in: source, at: span.location,
                                                              recognizesWikiLinks: recognizesWikiLinks,
                                                              recognizesFrontmatter: recognizesFrontmatter),
                  table.lineRanges.first?.location == span.location, table.lineRanges.count >= 2 else { return nil }
            self.source = source
            self.recognizesWikiLinks = recognizesWikiLinks
            self.recognizesFrontmatter = recognizesFrontmatter
            ns = source as NSString
            lines = table.lineRanges
            cells = zip(table.lines, table.lineRanges).enumerated().map { index, line in
                guard index != 1 else { return [] }
                return MarkdownTableSource.cellSpans(in: line.0, recognizesWikiLinks: recognizesWikiLinks).map { span in
                    (NSRange(location: line.1.location + span.raw.location, length: span.raw.length),
                     NSRange(location: line.1.location + span.content.location, length: span.content.length))
                }
            }
            guard cells.enumerated().allSatisfy({ $0.offset == 1 || !$0.element.isEmpty }) else { return nil }
        }

        var start: Int { lines[0].location }
        var end: Int { NSMaxRange(lines[lines.count - 1]) }

        /// Where line `index` ends, past its line break (if any).
        func lineEnd(_ index: Int) -> Int {
            var lineEnd = 0
            ns.getLineStart(nil, end: &lineEnd, contentsEnd: nil, for: NSRange(location: lines[index].location, length: 0))
            return lineEnd
        }

        /// Whether `range` meets the table or the line breaks either side of it.
        func touches(_ range: NSRange) -> Bool {
            let outer = NSRange(location: max(0, start - 1), length: min(ns.length, end + 1) - max(0, start - 1))
            return NSIntersectionRange(range, outer).length > 0
                || (range.length == 0 && range.location >= start && range.location <= end)
        }

        /// The line (not the delimiter) whose content `location` lies in, its
        /// ends included; a location in the delimiter row counts as the header's.
        func row(containing location: Int) -> Int? {
            if location >= lines[1].location, location <= lineEnd(1), location < (lines.count > 2 ? lines[2].location : Int.max) {
                return 0
            }
            return lines.indices.first { $0 != 1 && location >= lines[$0].location && location <= NSMaxRange(lines[$0]) }
        }

        /// Every cell in reading order (header, then rows), content ranges.
        var orderedContents: [NSRange] { cells.flatMap { $0.map(\.content) } }

        /// The end of the last cell of `row`'s content.
        func lastContentEnd(_ row: Int) -> Int { NSMaxRange(cells[row][cells[row].count - 1].content) }

        /// `range` with its ends moved into `row`'s cells: before the first
        /// cell's raw text to its content start, past the last cell's to its
        /// content end. A location in the delimiter row goes to the header's end.
        func clamped(_ range: NSRange, row: Int) -> NSRange {
            func clamp(_ location: Int) -> Int {
                if location > NSMaxRange(lines[row]) { return lastContentEnd(row) }  // delimiter row
                let first = cells[row][0], last = cells[row][cells[row].count - 1]
                if location < first.raw.location { return first.content.location }
                if location > NSMaxRange(last.raw) { return NSMaxRange(last.content) }
                // Between an escaped pipe's (hidden) backslash and the pipe:
                // text there would unescape it, so it goes before the backslash.
                if location > 0, location < ns.length, ns.character(at: location) == GridTableEditPolicy.pipe {
                    var run = 0
                    while location - run - 1 >= 0, ns.character(at: location - run - 1) == GridTableEditPolicy.backslash { run += 1 }
                    if !run.isMultiple(of: 2) { return location - 1 }
                }
                return location
            }
            let lower = clamp(range.location)
            let upper = max(lower, clamp(NSMaxRange(range)))
            return NSRange(location: lower, length: upper - lower)
        }

        /// `range` with its end past the trailing pipe of a row it selects
        /// whole (from the row's start or before to its last cell's end), so
        /// deleting whole rows leaves no orphan pipe.
        func extendingWholeRows(_ range: NSRange) -> NSRange {
            guard range.length > 0, let row = lines.indices.first(where: {
                $0 != 1 && NSMaxRange(range) == lastContentEnd($0) && range.location <= lines[$0].location
            }) else { return range }
            return NSRange(location: range.location, length: NSMaxRange(lines[row]) - range.location)
        }

        // MARK: Return

        func returnEdit(at range: NSRange, row: Int) -> MarkdownEditing.Change {
            let location = NSMaxRange(range)
            if row == 0, range.length == 0, location < cells[0][0].raw.location {
                // At the very start of the table: open a line before it.
                return GridTableEditPolicy.change(NSRange(location: start, length: 0), "\n", caret: start + 1)
            }
            let spans = cells[row]
            let lineStart = lines[row].location
            let column = location > NSMaxRange(lines[row])
                ? spans.count - 1
                : MarkdownTableSource.columnIndex(forLocalOffset: location - lineStart,
                                                  in: spans.map { MarkdownTableSource.CellSpan(
                                                      raw: NSRange(location: $0.raw.location - lineStart, length: $0.raw.length),
                                                      content: NSRange(location: $0.content.location - lineStart, length: $0.content.length)) })
            let next = row == 0 ? 2 : row + 1
            if next < lines.count {
                let target = cells[next][min(column, cells[next].count - 1)]
                return GridTableEditPolicy.change(NSRange(location: location, length: 0), "", caret: NSMaxRange(target.content))
            }
            // The last row: append an empty one and go to its cell in this column.
            let rowIndex = row == 0 ? 0 : row - 1
            guard let appended = MarkdownTableSource.applying(.insertRowAfter(rowIndex), toTableAt: start, in: source,
                                                              recognizesWikiLinks: recognizesWikiLinks,
                                                              recognizesFrontmatter: recognizesFrontmatter),
                  let difference = MarkdownEditing.difference(from: source, to: appended.source) else {
                return GridTableEditPolicy.change(NSRange(location: location, length: 0), "", caret: location)
            }
            let caret = MarkdownTableSource.cellRange(in: appended.source, tableAt: start, row: rowIndex + 1, column: column,
                                                      recognizesWikiLinks: recognizesWikiLinks,
                                                      recognizesFrontmatter: recognizesFrontmatter)?.location
                ?? appended.cursorLocation
            return GridTableEditPolicy.change(difference.range, difference.replacement, caret: caret)
        }

        // MARK: Deletion

        /// The source offsets of structure a collapsed deletion must not remove.
        private func isStructural(_ index: Int) -> Bool {
            let character = ns.character(at: index)
            // The delimiter row and the line break after it.
            if index >= lines[1].location, index < lineEnd(1) { return true }
            // Line breaks between table lines.
            if index >= start, index < end, character == 0x0A || character == 0x0D { return true }
            // Cell-boundary pipes.
            if character == GridTableEditPolicy.pipe, let row = lines.indices.first(where: {
                $0 != 1 && index >= lines[$0].location && index < NSMaxRange(lines[$0])
            }) {
                return !cells[row].contains { NSLocationInRange(index, $0.raw) }
            }
            // The line break joining a non-blank neighbouring line to the table.
            if index == start - 1 || index == end, character == 0x0A || character == 0x0D {
                let neighbour = ns.lineRange(for: NSRange(location: index == end ? min(ns.length, end + 1) : max(0, start - 2), length: 0))
                let isTableLine = index == end ? false : NSMaxRange(neighbour) > start
                return !isTableLine && !ns.substring(with: neighbour).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }

        func collapsedDeletion(_ range: NSRange, direction: Deletion) -> MarkdownEditing.Change? {
            guard touches(range) else { return nil }
            let structural = (range.location..<NSMaxRange(range)).contains { isStructural($0) }
            guard structural else {
                // A shown `|` of an escaped `\|` goes with its backslash.
                if range.length == 1, ns.character(at: range.location) == GridTableEditPolicy.pipe, range.location > 0,
                   ns.character(at: range.location - 1) == GridTableEditPolicy.backslash {
                    return GridTableEditPolicy.change(NSRange(location: range.location - 1, length: 2), "")
                }
                return GridTableEditPolicy.change(range, "")
            }
            let contents = orderedContents
            let caret: Int
            switch direction {
            case .backward:
                if let previous = contents.last(where: { NSMaxRange($0) <= range.location && $0.location >= start }) {
                    caret = NSMaxRange(previous)
                } else {
                    caret = range.location < start ? range.location : contents[0].location
                }
            case .forward:
                if let next = contents.first(where: { $0.location >= NSMaxRange(range) }) {
                    caret = next.location
                } else {
                    caret = NSMaxRange(range) > end ? NSMaxRange(range) : range.location
                }
            }
            return GridTableEditPolicy.change(NSRange(location: caret, length: 0), "", caret: caret)
        }

        // MARK: Selections and the delimiter row

        /// The edit for a selection that reaches the header's line break or
        /// the delimiter row, or covers the whole header; nil for any other.
        func delimiterSafeEdit(_ range: NSRange, replacement: String) -> MarkdownEditing.Change? {
            let headerBreak = NSMaxRange(lines[0])
            let delimiterEnd = lineEnd(1)
            let guarded = NSRange(location: headerBreak, length: delimiterEnd - headerBreak)
            let coversHeader = range.location <= start && NSMaxRange(range) >= headerBreak
            if coversHeader {
                // The header goes, so the delimiter row goes with it.
                let removed = NSRange(location: range.location, length: max(NSMaxRange(range), delimiterEnd) - range.location)
                return GridTableEditPolicy.change(removed, replacement)
            }
            guard NSIntersectionRange(range, guarded).length > 0 else { return nil }
            let headerEnd = lastContentEnd(0)
            let insertion = min(range.location, headerEnd)
            let text = GridTableEditPolicy.escapingPipes(in: replacement, at: NSRange(location: insertion, length: headerEnd - insertion), of: ns)
            let preserved = ns.substring(with: NSRange(location: headerEnd, length: delimiterEnd - headerEnd))
            let replaced = NSRange(location: insertion, length: max(NSMaxRange(range), delimiterEnd) - insertion)
            return GridTableEditPolicy.change(replaced, text + preserved, caret: insertion + text.utf16.count)
        }

        // MARK: Wikilink cell-count safety

        /// Ensures a single-row grid edit neither splits a cell (when breaking an
        /// unescaped `[[Page|Alias]]` exposes its bare `|`) nor merges cells (when
        /// completing `[[...]]` captures a structural column-boundary `|`).
        func preservingWikiLinkCellCount(_ candidate: MarkdownEditing.Change,
                                         originalRange: NSRange,
                                         deletion: Deletion?) -> MarkdownEditing.Change {
            guard !(candidate.range.length == 0 && candidate.replacement.isEmpty),
                  let row = lines.indices.first(where: {
                      $0 != 1 && candidate.range.location >= lines[$0].location && NSMaxRange(candidate.range) <= NSMaxRange(lines[$0])
                  }) else { return candidate }
            let lineRange = lines[row]
            if candidate.range.location <= lineRange.location,
               NSMaxRange(candidate.range) >= NSMaxRange(lineRange),
               candidate.replacement.isEmpty {
                return candidate
            }

            let rowCells = cells[row]
            let removedBoundaryPipes = (0..<max(0, rowCells.count - 1))
                .filter { NSLocationInRange(NSMaxRange(rowCells[$0].raw), candidate.range) }
                .count
            let expectedCellCount = rowCells.count - removedBoundaryPipes

            let oldLine = ns.substring(with: lineRange) as NSString
            let localRange = NSRange(location: candidate.range.location - lineRange.location, length: candidate.range.length)
            let newLine = oldLine.replacingCharacters(in: localRange, with: candidate.replacement)
            let newSpans = MarkdownTableSource.cellSpans(in: newLine, recognizesWikiLinks: true)
            if newSpans.count == expectedCellCount {
                return candidate
            }

            let delta = (candidate.replacement as NSString).length - localRange.length

            if newSpans.count > expectedCellCount {
                // Splitting case: find pre-edit wikilink-protected bare pipes on `oldLine`
                // that became unescaped cell-splitting pipes in `newLine`, and escape them.
                let oldBackticks = MarkdownWikiLink.closedBacktickSpans(in: oldLine)
                var preWikiPipes: [Int] = []
                var codeFence = 0
                var backslashes = 0
                var idx = 0
                while idx < oldLine.length {
                    let ch = oldLine.character(at: idx)
                    if ch == 0x60, backslashes.isMultiple(of: 2) {
                        var runEnd = idx + 1
                        while runEnd < oldLine.length, oldLine.character(at: runEnd) == 0x60 { runEnd += 1 }
                        let runLen = runEnd - idx
                        if codeFence == 0 { codeFence = runLen }
                        else if codeFence == runLen { codeFence = 0 }
                        idx = runEnd
                        backslashes = 0
                        continue
                    }
                    if codeFence == 0, ch == 0x5B,
                       let wiki = MarkdownWikiLink.parse(in: oldLine, at: idx, limit: oldLine.length),
                       !oldBackticks.contains(where: { NSLocationInRange(NSMaxRange(wiki.range) - 1, $0) }) {
                        var wbs = 0
                        for k in wiki.range.location..<NSMaxRange(wiki.range) {
                            let wch = oldLine.character(at: k)
                            if wch == GridTableEditPolicy.pipe, wbs.isMultiple(of: 2),
                               !oldBackticks.contains(where: { NSLocationInRange(k, $0) }) {
                                preWikiPipes.append(k)
                            }
                            wbs = wch == GridTableEditPolicy.backslash ? wbs + 1 : 0
                        }
                        idx = NSMaxRange(wiki.range)
                        backslashes = 0
                        continue
                    }
                    backslashes = ch == GridTableEditPolicy.backslash ? backslashes + 1 : 0
                    idx += 1
                }

                let newSplitPipes = Set(newSpans.dropLast().map { NSMaxRange($0.raw) })
                let toEscape = preWikiPipes.filter { p in
                    guard p < localRange.location || p >= NSMaxRange(localRange) else { return false }
                    let pInNew = p < localRange.location ? p : p + delta
                    return newSplitPipes.contains(pInNew)
                }

                if !toEscape.isEmpty {
                    let escapeSet = Set(toEscape)
                    let unionStart = min(localRange.location, toEscape.first!)
                    let unionEnd = max(NSMaxRange(localRange), toEscape.last! + 1)
                    var units: [unichar] = []
                    units.reserveCapacity((unionEnd - unionStart) + toEscape.count + (candidate.replacement as NSString).length)
                    for k in unionStart..<localRange.location {
                        if escapeSet.contains(k) { units.append(GridTableEditPolicy.backslash) }
                        units.append(oldLine.character(at: k))
                    }
                    units.append(contentsOf: candidate.replacement.utf16)
                    for k in NSMaxRange(localRange)..<unionEnd {
                        if escapeSet.contains(k) { units.append(GridTableEditPolicy.backslash) }
                        units.append(oldLine.character(at: k))
                    }
                    let rewritten = String(utf16CodeUnits: units, count: units.count)
                    let oldCaret = candidate.selectionAfter?.location ?? (candidate.range.location + candidate.replacement.utf16.count)
                    let escapedBeforeCaret = toEscape.filter { $0 < localRange.location && lineRange.location + $0 < oldCaret }.count
                    return GridTableEditPolicy.change(
                        NSRange(location: lineRange.location + unionStart, length: unionEnd - unionStart),
                        rewritten,
                        caret: oldCaret + escapedBeforeCaret
                    )
                }
                return candidate
            }

            // Merging case (`newSpans.count < expectedCellCount`): only intervene when a wikilink
            // parsed in `newLine` actually spans a surviving column-boundary pipe. Non-wikilink
            // cell-count drops (such as emptying a trailing cell on a row without an outer pipe,
            // or deleting a closing backtick) keep `candidate` unchanged.
            let survivingBoundaryPipesInNew: [Int] = (0..<max(0, rowCells.count - 1)).compactMap { idx in
                let oldPipe = NSMaxRange(rowCells[idx].raw) - lineRange.location
                if NSLocationInRange(oldPipe, localRange) { return nil }
                return oldPipe < localRange.location ? oldPipe : oldPipe + delta
            }

            func capturingEscapePoints(in line: NSString, pipes: [Int], editStart: Int, editEnd: Int) -> [Int] {
                guard !pipes.isEmpty else { return [] }
                let backticks = MarkdownWikiLink.closedBacktickSpans(in: line)
                var points: [Int] = []
                var nIdx = 0
                var nFence = 0
                var nBs = 0
                while nIdx < line.length {
                    let ch = line.character(at: nIdx)
                    if ch == 0x60, nBs.isMultiple(of: 2) {
                        var runEnd = nIdx + 1
                        while runEnd < line.length, line.character(at: runEnd) == 0x60 { runEnd += 1 }
                        let runLen = runEnd - nIdx
                        if nFence == 0 { nFence = runLen }
                        else if nFence == runLen { nFence = 0 }
                        nIdx = runEnd
                        nBs = 0
                        continue
                    }
                    if nFence == 0, ch == 0x5B,
                       let wiki = MarkdownWikiLink.parse(in: line, at: nIdx, limit: line.length),
                       !backticks.contains(where: { NSLocationInRange(NSMaxRange(wiki.range) - 1, $0) }) {
                        if pipes.contains(where: { NSLocationInRange($0, wiki.range) }) {
                            let closeStart = NSMaxRange(wiki.range) - 2
                            // If `[[` predates the edit in an earlier cell and the edit supplied/completed
                            // the closing `]]`, escape between `]` and `]` (`]\]`) so the edit stays inside
                            // the edited cell and preserves any complete `[[link]]` pasted alongside it.
                            if wiki.range.location < editStart,
                               editEnd > editStart,
                               closeStart + 2 > editStart,
                               closeStart < editEnd {
                                points.append(closeStart + 1)
                            } else {
                                points.append(wiki.range.location)
                            }
                        }
                        nIdx = NSMaxRange(wiki.range)
                        nBs = 0
                        continue
                    }
                    nBs = ch == GridTableEditPolicy.backslash ? nBs + 1 : 0
                    nIdx += 1
                }
                return points
            }

            let replLen = (candidate.replacement as NSString).length
            let initialPoints = capturingEscapePoints(
                in: newLine as NSString,
                pipes: survivingBoundaryPipesInNew,
                editStart: localRange.location,
                editEnd: localRange.location + replLen
            )
            guard !initialPoints.isEmpty else {
                return candidate
            }

            if let deletion {
                // Step the caret without mutating text (matching `collapsedDeletion` on structural pipes),
                // so Backspace across `\` in `\[[a | b]]` steps left rather than re-inserting `\` in place.
                let caret = deletion == .backward ? originalRange.location : NSMaxRange(originalRange)
                return GridTableEditPolicy.change(NSRange(location: caret, length: 0), "", caret: caret)
            }

            let oldCaretGlobal = candidate.selectionAfter?.location ?? (candidate.range.location + candidate.replacement.utf16.count)
            var caretInCurrent = oldCaretGlobal - lineRange.location
            var currentLine = newLine
            var currentPipes = survivingBoundaryPipesInNew
            var editStart = localRange.location
            var editEnd = localRange.location + replLen

            // Insert backslashes in `currentLine` coordinates (at most 3 passes in case escaping one
            // outer delimiter exposes an adjacent `[[[...]]`), then verify the final cell count.
            for _ in 0..<3 {
                let nsCurrent = currentLine as NSString
                let points = capturingEscapePoints(in: nsCurrent, pipes: currentPipes, editStart: editStart, editEnd: editEnd)
                if points.isEmpty { break }
                let pointSet = Set(points)
                var units: [unichar] = []
                units.reserveCapacity(nsCurrent.length + pointSet.count)
                for k in 0..<nsCurrent.length {
                    if pointSet.contains(k) { units.append(GridTableEditPolicy.backslash) }
                    units.append(nsCurrent.character(at: k))
                }
                currentLine = String(utf16CodeUnits: units, count: units.count)
                let sortedPoints = pointSet.sorted()
                caretInCurrent += sortedPoints.filter { $0 < caretInCurrent }.count
                currentPipes = currentPipes.map { pipe in
                    pipe + sortedPoints.filter { $0 <= pipe }.count
                }
                editStart += sortedPoints.filter { $0 < editStart }.count
                editEnd += sortedPoints.filter { $0 <= editEnd }.count
                if MarkdownTableSource.cellSpans(in: currentLine, recognizesWikiLinks: true).count == expectedCellCount {
                    break
                }
            }

            guard MarkdownTableSource.cellSpans(in: currentLine, recognizesWikiLinks: true).count == expectedCellCount else {
                let caret = originalRange.location
                return GridTableEditPolicy.change(NSRange(location: caret, length: 0), "", caret: caret)
            }

            guard let diff = MarkdownEditing.codeUnitDifference(from: oldLine, to: currentLine as NSString) else {
                return GridTableEditPolicy.change(NSRange(location: lineRange.location + caretInCurrent, length: 0), "",
                                                  caret: lineRange.location + caretInCurrent)
            }
            return GridTableEditPolicy.change(
                NSRange(location: lineRange.location + diff.range.location, length: diff.range.length),
                diff.replacement,
                caret: lineRange.location + caretInCurrent
            )
        }
    }
}
