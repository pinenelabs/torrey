//
//  FindReplacePlanner.swift
//  TorreyEditor
//
//  Plans literal single-match and batch (Replace All) edits in source UTF-16
//  coordinates, preserving GFM table structure and alignments while executing
//  in a single O(n + k) forward pass.
//

import Torrey
import Foundation

/// A planned single or batch Find & Replace operation in source UTF-16 coordinates.
public nonisolated struct FindReplacePlan: Equatable, Sendable {
    /// One contiguous pre-edit source replacement, sorted ascending and disjoint.
    public struct SourceEdit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String

        public init(range: NSRange, replacement: String) {
            self.range = range
            self.replacement = replacement
        }
    }

    /// Sorted, disjoint edits in pre-edit source UTF-16 coordinates.
    public let edits: [SourceEdit]
    /// Full post-edit source string built in one linear pass.
    public let result: String
    /// Post-edit UTF-16 range covering the first match's inserted replacement
    /// (used to advance past the replacement without re-matching expanded text).
    public let insertedRange: NSRange
    /// Grapheme-safe collapsed caret after `insertedRange`.
    public let selectionAfter: NSRange

    public init(edits: [SourceEdit], result: String, insertedRange: NSRange, selectionAfter: NSRange) {
        self.edits = edits
        self.result = result
        self.insertedRange = insertedRange
        self.selectionAfter = selectionAfter
    }
}

/// Pure, cross-platform planner for Find & Replace across plain Markdown and GFM tables.
public nonisolated enum FindReplacePlanner {

    /// Plans literal replacement of `matches` (1 match for Replace, all matches for Replace All)
    /// with `replacement` in `source`.
    ///
    /// Matches wholly inside GFM table cells are cell-encoded (flattening line breaks,
    /// escaping bare pipes outside code spans/wikilinks, closing dangling backtick runs,
    /// and doubling odd trailing backslashes) and committed once per table in aligned form.
    /// Matches touching table syntax (`|`, delimiter row, or crossing table bounds) stay
    /// raw source edits.
    public static func plan(
        in source: String,
        matches: [NSRange],
        replacement: String,
        recognizesWikiLinks: Bool = false,
        recognizesFrontmatter: Bool = true
    ) -> FindReplacePlan? {
        guard !matches.isEmpty else { return nil }
        let nsSource = source as NSString
        let totalLength = nsSource.length

        // Validate sorted, disjoint, in-bounds matches.
        var previousEnd = 0
        for match in matches {
            guard match.location >= previousEnd,
                  match.length >= 0,
                  NSMaxRange(match) <= totalLength else { return nil }
            previousEnd = NSMaxRange(match)
        }

        let tables: [MarkdownTableSource.TableLocation]
        if source.contains("|") {
            tables = MarkdownTableSource.allTables(
                in: source,
                recognizesWikiLinks: recognizesWikiLinks,
                recognizesFrontmatter: recognizesFrontmatter
            )
        } else {
            tables = []
        }

        // Group matches overlapping each table via a linear sweep.
        var tableGroups: [(tableIndex: Int, matchIndices: [Int])] = []
        if !tables.isEmpty {
            var tIdx = 0
            for (mIdx, match) in matches.enumerated() {
                while tIdx < tables.count && NSMaxRange(tables[tIdx].sourceRange) <= match.location {
                    tIdx += 1
                }
                var probe = tIdx
                while probe < tables.count {
                    let tableRange = tables[probe].sourceRange
                    let matchEnd = NSMaxRange(match)
                    let overlaps = (match.length == 0)
                        ? (match.location >= tableRange.location && match.location <= NSMaxRange(tableRange))
                        : (match.location < NSMaxRange(tableRange) && matchEnd > tableRange.location)
                    if !overlaps { break }
                    if let last = tableGroups.last, last.tableIndex == probe {
                        tableGroups[tableGroups.count - 1].matchIndices.append(mIdx)
                    } else {
                        tableGroups.append((probe, [mIdx]))
                    }
                    probe += 1
                }
            }
        }

        var claimedMatchIndices = Set<Int>()
        var edits: [FindReplacePlan.SourceEdit] = []
        var firstTableInsertedRelative: NSRange?

        for group in tableGroups {
            let table = tables[group.tableIndex]
            guard let plannedTable = planTableCommit(
                table: table,
                matchIndices: group.matchIndices,
                allMatches: matches,
                replacement: replacement,
                nsSource: nsSource,
                recognizesWikiLinks: recognizesWikiLinks
            ) else {
                continue
            }
            edits.append(plannedTable.edit)
            for idx in group.matchIndices { claimedMatchIndices.insert(idx) }
            if let rel = plannedTable.firstMatchInsertedRelative {
                firstTableInsertedRelative = rel
            }
        }

        for (idx, match) in matches.enumerated() where !claimedMatchIndices.contains(idx) {
            edits.append(.init(range: match, replacement: replacement))
        }
        edits.sort { $0.range.location < $1.range.location }

        let result = applyEdits(edits, to: source)

        let insertedRange: NSRange
        if let rel = firstTableInsertedRelative, let firstEdit = edits.first {
            insertedRange = NSRange(location: firstEdit.range.location + rel.location, length: rel.length)
        } else if let firstEdit = edits.first {
            insertedRange = NSRange(location: firstEdit.range.location, length: (firstEdit.replacement as NSString).length)
        } else {
            return nil
        }

        let caretLocation = graphemeSafeCaret(atOrAfter: NSMaxRange(insertedRange), in: result)
        return FindReplacePlan(
            edits: edits,
            result: result,
            insertedRange: insertedRange,
            selectionAfter: NSRange(location: caretLocation, length: 0)
        )
    }

    // MARK: - Table Commit Planning

    private struct TableCommitResult {
        let edit: FindReplacePlan.SourceEdit
        /// Relative to `edit.range.location` when `matchIndices` contains match `0`.
        let firstMatchInsertedRelative: NSRange?
    }

    private struct CellCoordinate: Hashable {
        let row: Int
        let column: Int
    }

    private struct LocalCellMatch {
        let matchIndex: Int
        let rangeInRaw: NSRange
    }

    private static func planTableCommit(
        table: MarkdownTableSource.TableLocation,
        matchIndices: [Int],
        allMatches: [NSRange],
        replacement: String,
        nsSource: NSString,
        recognizesWikiLinks: Bool
    ) -> TableCommitResult? {
        guard table.lines.count >= 2 else { return nil }
        let delimiterCells = MarkdownTableSource.splitRow(table.lines[1], recognizesWikiLinks: recognizesWikiLinks)
        guard var alignments = MarkdownTableSource.parseAlignments(delimiterCells, minimumHyphens: 1) else {
            return nil
        }

        // Precompute cell spans for every data physical line (header = 0, data rows = 2...).
        let physicalIndices = [0] + Array(2..<table.lines.count)
        let rowSpans: [[MarkdownTableSource.CellSpan]] = physicalIndices.map {
            MarkdownTableSource.cellSpans(in: table.lines[$0], recognizesWikiLinks: recognizesWikiLinks)
        }
        guard !rowSpans.isEmpty, !rowSpans[0].isEmpty else { return nil }

        let columnCount = max(rowSpans.map(\.count).max() ?? 0, alignments.count)
        guard columnCount > 0 else { return nil }

        // Map every overlapping match to an exact cell raw span.
        // If any match touches table syntax (pipes, delimiter line, trailing newline, or outside table),
        // bail out so this table's matches stay raw source edits.
        var cellMatches: [CellCoordinate: [LocalCellMatch]] = [:]
        for mIdx in matchIndices {
            let match = allMatches[mIdx]
            let matchEnd = NSMaxRange(match)
            var foundCoord: CellCoordinate?
            var foundLocal = NSRange(location: 0, length: 0)

            for (rowIndex, physical) in physicalIndices.enumerated() {
                let lineRange = table.lineRanges[physical]
                let lineEnd = NSMaxRange(lineRange)
                guard match.location >= lineRange.location && matchEnd <= lineEnd else { continue }
                let localStart = match.location - lineRange.location
                let localEnd = matchEnd - lineRange.location
                for (colIndex, span) in rowSpans[rowIndex].enumerated() {
                    if localStart >= span.raw.location && localEnd <= NSMaxRange(span.raw) {
                        foundCoord = CellCoordinate(row: rowIndex, column: colIndex)
                        foundLocal = NSRange(location: localStart - span.raw.location, length: localEnd - localStart)
                        break
                    }
                }
                break
            }

            guard let coord = foundCoord else { return nil }
            cellMatches[coord, default: []].append(LocalCellMatch(matchIndex: mIdx, rangeInRaw: foundLocal))
        }

        let flatReplacement = MarkdownTableSource.flattenCellLineBreaks(replacement)
        let flatReplacementLen = (flatReplacement as NSString).length

        var committedRows: [[String]] = []
        committedRows.reserveCapacity(physicalIndices.count)

        var firstMatchTracked: (coord: CellCoordinate, startInCommitted: Int, endInCommitted: Int)?

        for (rowIndex, physical) in physicalIndices.enumerated() {
            let lineNS = table.lines[physical] as NSString
            let spans = rowSpans[rowIndex]
            var rowValues: [String] = []
            rowValues.reserveCapacity(columnCount)

            for colIndex in 0..<columnCount {
                let coord = CellCoordinate(row: rowIndex, column: colIndex)
                var rawCell = colIndex < spans.count ? lineNS.substring(with: spans[colIndex].raw) : ""
                var firstInRawRange: NSRange?

                if let matchesInCell = cellMatches[coord], !matchesInCell.isEmpty {
                    let sorted = matchesInCell.sorted { $0.rangeInRaw.location < $1.rangeInRaw.location }
                    let mutable = NSMutableString(string: rawCell)
                    for item in sorted.reversed() {
                        mutable.replaceCharacters(in: item.rangeInRaw, with: flatReplacement)
                    }
                    rawCell = mutable as String
                    if let firstItem = sorted.first(where: { $0.matchIndex == 0 }) {
                        // Compute match 0's start/end in `rawCell` accounting for any earlier matches in this cell.
                        // Since matchIndex 0 is the earliest match globally, no earlier match precedes it.
                        firstInRawRange = NSRange(location: firstItem.rangeInRaw.location, length: flatReplacementLen)
                    }
                }

                let committed = MarkdownTableSource.committedCellWithMapping(rawCell, recognizesWikiLinks: recognizesWikiLinks)
                rowValues.append(committed.text)

                if let rawRange = firstInRawRange {
                    let clampedStart = max(0, min(rawRange.location - committed.trimStart, committed.trimmedLength))
                    let clampedEnd = max(clampedStart, min(NSMaxRange(rawRange) - committed.trimStart, committed.trimmedLength))
                    let mappedStart = committed.offsetMap[clampedStart]
                    let mappedEnd = committed.offsetMap[clampedEnd]
                    firstMatchTracked = (coord, mappedStart, mappedEnd)
                }
            }
            committedRows.append(rowValues)
        }

        MarkdownTableSource.normalizeRows(&committedRows, columnCount: columnCount)
        MarkdownTableSource.normalizeAlignments(&alignments, columnCount: columnCount)

        let serializedLines = MarkdownTableSource.serialize(rows: committedRows, alignments: alignments)

        // Preserve original line separator (LF or CRLF) and trailing line ending.
        let line0End = NSMaxRange(table.lineRanges[0])
        let line1Start = table.lineRanges[1].location
        let separator = line1Start > line0End
            ? nsSource.substring(with: NSRange(location: line0End, length: line1Start - line0End))
            : "\n"
        let lastContentEnd = NSMaxRange(table.lineRanges[table.lineRanges.count - 1])
        let tableEnd = NSMaxRange(table.sourceRange)
        let trailingEnding = tableEnd > lastContentEnd
            ? nsSource.substring(with: NSRange(location: lastContentEnd, length: tableEnd - lastContentEnd))
            : ""

        let serializedTable = serializedLines.joined(separator: separator) + trailingEnding

        var firstRelative: NSRange?
        if let tracked = firstMatchTracked {
            let targetPhysical = tracked.coord.row == 0 ? 0 : tracked.coord.row + 1
            if serializedLines.indices.contains(targetPhysical) {
                let sepLen = (separator as NSString).length
                var lineOffset = 0
                for idx in 0..<targetPhysical {
                    lineOffset += (serializedLines[idx] as NSString).length + sepLen
                }
                let newSpans = MarkdownTableSource.cellSpans(
                    in: serializedLines[targetPhysical],
                    recognizesWikiLinks: recognizesWikiLinks
                )
                if newSpans.indices.contains(tracked.coord.column) {
                    let cellContent = newSpans[tracked.coord.column].content
                    let start = min(tracked.startInCommitted, cellContent.length)
                    let end = max(start, min(tracked.endInCommitted, cellContent.length))
                    firstRelative = NSRange(location: lineOffset + cellContent.location + start, length: end - start)
                }
            }
        }

        return TableCommitResult(
            edit: .init(range: table.sourceRange, replacement: serializedTable),
            firstMatchInsertedRelative: firstRelative
        )
    }

    // MARK: - Single-Pass O(n + k) Builder

    private static func applyEdits(_ edits: [FindReplacePlan.SourceEdit], to source: String) -> String {
        guard !edits.isEmpty else { return source }
        let isNative = source.utf8.withContiguousStorageIfAvailable { _ in true } ?? false
        if isNative, let built = applyNativeEdits(edits, to: source) {
            return built
        }
        let ns = source as NSString
        let rebuilt = NSMutableString()
        var cursor = 0
        for edit in edits {
            if edit.range.location > cursor {
                rebuilt.append(ns.substring(with: NSRange(location: cursor, length: edit.range.location - cursor)))
            }
            rebuilt.append(edit.replacement)
            cursor = NSMaxRange(edit.range)
        }
        if cursor < ns.length {
            rebuilt.append(ns.substring(from: cursor))
        }
        return rebuilt as String
    }

    private static func applyNativeEdits(_ edits: [FindReplacePlan.SourceEdit], to source: String) -> String? {
        let utf16 = source.utf16
        var capacity = source.utf8.count
        for edit in edits { capacity += edit.replacement.utf8.count - edit.range.length }
        var result = String()
        result.reserveCapacity(max(0, capacity))
        var cursorUTF16 = 0
        var cursorIndex = utf16.startIndex
        for edit in edits {
            let editStart = utf16.index(cursorIndex, offsetBy: edit.range.location - cursorUTF16)
            let editEnd = utf16.index(editStart, offsetBy: edit.range.length)
            guard editStart.samePosition(in: source.unicodeScalars) != nil,
                  editEnd.samePosition(in: source.unicodeScalars) != nil else {
                return nil
            }
            if cursorIndex < editStart {
                result.append(contentsOf: source[cursorIndex..<editStart])
            }
            result.append(edit.replacement)
            cursorIndex = editEnd
            cursorUTF16 = NSMaxRange(edit.range)
        }
        if cursorIndex < utf16.endIndex {
            result.append(contentsOf: source[cursorIndex..<utf16.endIndex])
        }
        return result
    }

    /// Snaps `offset` forward to a legal composed-character / CRLF boundary in `text`.
    private static func graphemeSafeCaret(atOrAfter offset: Int, in text: String) -> Int {
        let ns = text as NSString
        let length = ns.length
        guard length > 0 else { return 0 }
        let clamped = max(0, min(offset, length))
        if clamped == 0 || clamped == length { return clamped }
        if ns.character(at: clamped) == 0x0A, ns.character(at: clamped - 1) == 0x0D {
            return clamped + 1
        }
        let seq = ns.rangeOfComposedCharacterSequence(at: clamped)
        if clamped > seq.location {
            return min(length, NSMaxRange(seq))
        }
        return clamped
    }
}
