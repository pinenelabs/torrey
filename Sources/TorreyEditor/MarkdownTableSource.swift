//
//  MarkdownTableSource.swift
//  TorreyEditor
//
//  Structural edits to GFM table source (cells, rows, columns), plus
//  cursor-position table detection and cell source-range lookup.
//

import Torrey
import Foundation

/// A single structural edit to a GFM table's source representation.
///
/// Row indices follow the scheme documented on `TableContext`: row `0` is
/// the header row, rows `1...dataRowCount` are data rows (the separator row
/// is structural and has no index of its own). Column indices are 0-based,
/// left to right.
public nonisolated enum MarkdownTableEdit: Equatable {
    case setCell(row: Int, column: Int, markdown: String)
    case insertRowBefore(Int)
    case insertRowAfter(Int)
    case deleteRow(Int)
    case insertColumnBefore(Int)
    case insertColumnAfter(Int)
    case deleteColumn(Int)
}

/// Describes the GFM table (if any) enclosing a cursor position, plus the
/// coordinates and capability flags needed to drive table-editing UI.
///
/// **Row indexing**: row `0` is always the header row. Rows `1...dataRowCount`
/// are data rows, in document order. The separator line (`| --- | --- |`) is
/// structural and never addressable by index — a cursor resting on it is
/// treated as if it were on the header row (`cursorRow == 0`), since the
/// separator has no independent identity once parsed. This matches the row
/// numbering `MarkdownTableEdit` expects, so `cursorRow`/`cursorColumn` can
/// be passed straight into an edit case.
public nonisolated struct TableContext: Equatable {
    /// Full source range of the table's physical lines (header line start
    /// through the end of the last row's line, including that line's
    /// trailing newline if present). Mirrors the range convention used by
    /// `MarkdownBlock.editingBlock(in:at:)`.
    public let sourceRange: NSRange
    /// Number of columns, after ragged-row normalization.
    public let columnCount: Int
    /// Number of data rows (excludes the header and separator rows).
    public let dataRowCount: Int
    /// Row the cursor is on. `0` = header (or separator); `1...dataRowCount` = data rows.
    public let cursorRow: Int
    /// Column the cursor is on, clamped to `0..<columnCount`.
    public let cursorColumn: Int
    /// `true` only when the cursor is on a data row (row deletion is undefined for the header).
    public let canDeleteRow: Bool
    /// `true` only when more than one column remains (a table needs at least one column).
    public let canDeleteColumn: Bool

    public init(sourceRange: NSRange, columnCount: Int, dataRowCount: Int,
                cursorRow: Int, cursorColumn: Int, canDeleteRow: Bool, canDeleteColumn: Bool) {
        self.sourceRange = sourceRange
        self.columnCount = columnCount
        self.dataRowCount = dataRowCount
        self.cursorRow = cursorRow
        self.cursorColumn = cursorColumn
        self.canDeleteRow = canDeleteRow
        self.canDeleteColumn = canDeleteColumn
    }
}

/// Parses, edits, and serializes GFM table source text.
///
/// Pure Markdown string manipulation — no rendering, no HTML, no UI. Handles
/// alignment markers (`:---`, `---:`, `:---:`), ragged-row normalization,
/// pipe escaping inside cells, and padded-column serialization for
/// readability.
public nonisolated enum MarkdownTableSource {

    enum Alignment {
        case none, left, center, right
    }

    // MARK: - Line-Range Editing

    /// Applies `edit` to the table spanning source lines `startLine...endLine`
    /// (1-based, inclusive) and returns the full document with the table's
    /// lines replaced. Returns `nil` if the range doesn't describe a valid
    /// table or the edit is out of bounds for it (e.g. deleting the last
    /// column).
    public static func applying(_ edit: MarkdownTableEdit,
                          fromLine startLine: Int,
                          throughLine endLine: Int,
                          in markdown: String,
                          recognizesWikiLinks: Bool = false) -> String? {
        guard startLine > 0, endLine >= startLine else { return nil }
        var sourceLines = markdown.components(separatedBy: "\n")
        let startIndex = startLine - 1
        let endIndex = endLine - 1
        guard sourceLines.indices.contains(startIndex),
              sourceLines.indices.contains(endIndex) else { return nil }

        let tableLines = Array(sourceLines[startIndex...endIndex])
        guard tableLines.count >= 2 else { return nil }
        var rows = tableLines.map { splitRow($0, recognizesWikiLinks: recognizesWikiLinks) }
        guard rows.count >= 2,
              !rows[0].isEmpty,
              let alignments = parseAlignments(rows[1]) else { return nil }

        // The delimiter row is structural rather than an editable data row.
        rows.remove(at: 1)
        var tableAlignments = alignments
        let initialColumnCount = max(rows.map(\.count).max() ?? 0, tableAlignments.count)
        guard initialColumnCount > 0 else { return nil }
        normalizeRows(&rows, columnCount: initialColumnCount)
        normalizeAlignments(&tableAlignments, columnCount: initialColumnCount)

        switch edit {
        case let .setCell(row, column, value):
            guard rows.indices.contains(row), rows[row].indices.contains(column) else { return nil }
            rows[row][column] = escapedCell(value)
        case let .insertRowAfter(after):
            guard after >= 0, after < rows.count else { return nil }
            rows.insert(Array(repeating: "", count: tableAlignments.count), at: after + 1)
        case let .insertRowBefore(before):
            // A row cannot precede the Markdown header.
            guard before > 0, before < rows.count else { return nil }
            rows.insert(Array(repeating: "", count: tableAlignments.count), at: before)
        case let .deleteRow(row):
            // Header deletion would make the table invalid. Keep at least the
            // header; a table with no body rows is still valid Markdown.
            guard row > 0, rows.indices.contains(row) else { return nil }
            rows.remove(at: row)
        case let .insertColumnAfter(after):
            guard after >= 0, after < tableAlignments.count else { return nil }
            for index in rows.indices {
                rows[index].insert("", at: after + 1)
            }
            tableAlignments.insert(.none, at: after + 1)
        case let .insertColumnBefore(before):
            guard before >= 0, before < tableAlignments.count else { return nil }
            for index in rows.indices {
                rows[index].insert("", at: before)
            }
            tableAlignments.insert(.none, at: before)
        case let .deleteColumn(column):
            guard tableAlignments.count > 1,
                  column >= 0,
                  column < tableAlignments.count else { return nil }
            for index in rows.indices {
                rows[index].remove(at: column)
            }
            tableAlignments.remove(at: column)
        }

        if recognizesWikiLinks {
            rows = rows.map { $0.map { escapedCell($0) } }
        }
        let replacement = serialize(rows: rows, alignments: tableAlignments)
        sourceLines.replaceSubrange(startIndex...endIndex, with: replacement)
        return sourceLines.joined(separator: "\n")
    }

    /// Returns the exact Markdown source for each data cell (header row plus
    /// data rows; the delimiter row is structural and is omitted), normalized
    /// so every row has the same column count.
    public static func sourceRows(from tableLines: [String], recognizesWikiLinks: Bool = false) -> [[String]]? {
        guard tableLines.count >= 2 else { return nil }
        var rows = tableLines.map { splitRow($0, recognizesWikiLinks: recognizesWikiLinks) }
        guard !rows[0].isEmpty,
              let alignments = parseAlignments(rows[1]) else { return nil }
        rows.remove(at: 1)
        let columnCount = max(rows.map(\.count).max() ?? 0, alignments.count)
        guard columnCount > 0 else { return nil }
        normalizeRows(&rows, columnCount: columnCount)
        return rows
    }

    // MARK: - Cursor-Position Detection

    /// Finds the GFM table (if any) enclosing `location`, using the same
    /// grouping rules as `HighlightTokenizer`'s table extraction (header
    /// line immediately before a separator line, followed by consecutive
    /// `|`-containing data-row lines) — so this always agrees with what
    /// the highlighter treats as a table.
    public static func tableContext(in source: String, at location: Int,
                                    recognizesWikiLinks: Bool = false,
                                    recognizesFrontmatter: Bool = true) -> TableContext? {
        guard let table = locateTable(in: source, at: location, recognizesWikiLinks: recognizesWikiLinks,
                                      recognizesFrontmatter: recognizesFrontmatter),
              let rows = sourceRows(from: table.lines, recognizesWikiLinks: recognizesWikiLinks) else { return nil }

        let columnCount = rows.first?.count ?? 0
        guard columnCount > 0 else { return nil }
        let dataRowCount = max(rows.count - 1, 0)

        let cursorRow: Int
        switch table.cursorPhysicalIndex {
        case 0, 1: cursorRow = 0   // header line, or the structural separator line
        default: cursorRow = table.cursorPhysicalIndex - 1
        }

        let spans = cellSpans(in: table.lines[table.cursorPhysicalIndex], recognizesWikiLinks: recognizesWikiLinks)
        let rawColumn = columnIndex(forLocalOffset: table.cursorLocalOffset, in: spans)
        let cursorColumn = columnCount > 0 ? max(0, min(rawColumn, columnCount - 1)) : 0

        return TableContext(
            sourceRange: table.sourceRange,
            columnCount: columnCount,
            dataRowCount: dataRowCount,
            cursorRow: cursorRow,
            cursorColumn: cursorColumn,
            canDeleteRow: cursorRow > 0,
            canDeleteColumn: columnCount > 1
        )
    }

    /// Finds the table enclosing `location`, applies `edit` to just its
    /// lines, splices the result back into the full document, and returns a
    /// sensible new cursor location (the start of the affected cell's
    /// content, clamped to the post-edit table shape).
    ///
    /// Returns `nil` when `location` isn't inside a table, or when the edit
    /// is invalid for that table (see `applying(_:fromLine:throughLine:in:)`).
    public static func applying(_ edit: MarkdownTableEdit,
                          toTableAt location: Int,
                          in source: String,
                          recognizesWikiLinks: Bool = false,
                          recognizesFrontmatter: Bool = true) -> (source: String, cursorLocation: Int)? {
        guard let table = locateTable(in: source, at: location, recognizesWikiLinks: recognizesWikiLinks,
                                      recognizesFrontmatter: recognizesFrontmatter) else { return nil }
        guard let updated = applying(edit, fromLine: table.startLine, throughLine: table.endLine, in: source,
                                     recognizesWikiLinks: recognizesWikiLinks) else {
            return nil
        }

        let updatedNS = updated as NSString
        guard let headerLocation = documentLocation(ofLine: table.startLine, in: updatedNS) else {
            return (updated, location)
        }
        guard let postEdit = locateTable(in: updated, at: headerLocation, recognizesWikiLinks: recognizesWikiLinks,
                                         recognizesFrontmatter: recognizesFrontmatter),
              let rows = sourceRows(from: postEdit.lines, recognizesWikiLinks: recognizesWikiLinks) else {
            return (updated, headerLocation)
        }

        let columnCountAfter = rows.first?.count ?? 0
        let dataRowCountAfter = max(rows.count - 1, 0)

        var (targetRow, targetColumn) = targetCoordinate(for: edit)
        targetRow = max(0, min(targetRow, dataRowCountAfter))
        targetColumn = columnCountAfter > 0 ? max(0, min(targetColumn, columnCountAfter - 1)) : 0

        let cursorLocation = cellRange(in: updated, tableAt: headerLocation, row: targetRow, column: targetColumn,
                                       recognizesWikiLinks: recognizesWikiLinks,
                                       recognizesFrontmatter: recognizesFrontmatter)?.location
            ?? headerLocation
        return (updated, cursorLocation)
    }

    /// Source range of a cell's trimmed content (the text between its pipes,
    /// with surrounding whitespace removed) — for Tab/cursor navigation.
    /// Returns `nil` when `location` isn't inside a table, `row`/`column` are
    /// out of bounds, or (for a ragged row) that column has no literal
    /// source text at that physical line yet.
    public static func cellRange(in source: String, tableAt location: Int, row: Int, column: Int,
                                 recognizesWikiLinks: Bool = false,
                                 recognizesFrontmatter: Bool = true) -> NSRange? {
        guard let table = locateTable(in: source, at: location, recognizesWikiLinks: recognizesWikiLinks,
                                      recognizesFrontmatter: recognizesFrontmatter),
              let rows = sourceRows(from: table.lines, recognizesWikiLinks: recognizesWikiLinks),
              rows.indices.contains(row), rows[row].indices.contains(column) else { return nil }

        // Row 0 is the header (physical line 0); data row N sits at physical
        // line N + 1 once the structural separator (physical line 1) is
        // accounted for.
        let physicalIndex = row == 0 ? 0 : row + 1
        guard table.lines.indices.contains(physicalIndex) else { return nil }

        let spans = cellSpans(in: table.lines[physicalIndex], recognizesWikiLinks: recognizesWikiLinks)
        guard spans.indices.contains(column) else { return nil }

        let lineStart = table.lineRanges[physicalIndex].location
        let content = spans[column].content
        return NSRange(location: lineStart + content.location, length: content.length)
    }

    // MARK: - Tab/Shift-Tab Cell Navigation

    /// The next (or previous) cell coordinate for Tab/Shift-Tab navigation,
    /// in the same `(row, column)` scheme as `TableContext` — row `0` is the
    /// header, `1...dataRowCount` are data rows, the separator row has no
    /// index. Traversal order is left-to-right across a row, then column `0`
    /// of the next row; the header row participates like any other row.
    ///
    /// Returns `nil` at the two navigation boundaries the caller must handle
    /// specially rather than by moving the cursor:
    /// - `forward == true` from the last column of the last data row: there
    ///   is no next cell — the caller should insert a new row below and
    ///   target its first cell instead.
    /// - `forward == false` from column `0` of the header row (the very
    ///   first cell): there is no previous cell — the caller should swallow
    ///   the keypress.
    public static func nextCellCoordinate(
        from current: (row: Int, column: Int),
        context: TableContext,
        forward: Bool
    ) -> (row: Int, column: Int)? {
        guard context.columnCount > 0 else { return nil }
        if forward {
            if current.column + 1 < context.columnCount {
                return (current.row, current.column + 1)
            }
            if current.row < context.dataRowCount {
                return (current.row + 1, 0)
            }
            return nil
        } else {
            if current.column - 1 >= 0 {
                return (current.row, current.column - 1)
            }
            if current.row > 0 {
                return (current.row - 1, context.columnCount - 1)
            }
            return nil
        }
    }

    // MARK: - Table Location (private)

    /// A table found at a cursor location, described in terms of its
    /// physical source lines.
    struct TableLocation {
        /// Header line start through the end of the last physical line
        /// (including its trailing newline, if any).
        let sourceRange: NSRange
        /// Physical line contents, in order: header, separator, data rows...
        let lines: [String]
        /// Absolute, content-only (no line terminator) range for each physical line.
        let lineRanges: [NSRange]
        /// 1-based document line number of the header line.
        let startLine: Int
        /// 1-based document line number of the last physical table line.
        let endLine: Int
        /// Index into `lines`/`lineRanges` for the line the cursor is on.
        let cursorPhysicalIndex: Int
        /// Cursor offset relative to the start of `lines[cursorPhysicalIndex]`.
        let cursorLocalOffset: Int
    }

    /// Locates all GFM tables in `source` in ascending source order using a
    /// single tokenization pass (matching `HighlightTokenizer`'s table rules).
    static func allTables(in source: String,
                          recognizesWikiLinks: Bool = false,
                          recognizesFrontmatter: Bool = true) -> [TableLocation] {
        guard !source.isEmpty else { return [] }
        let ns = source as NSString

        let tableTokens = HighlightTokenizer(recognizesWikiLinks: recognizesWikiLinks)
            .tokens(in: source, recognizesFrontmatter: recognizesFrontmatter)
            .filter { $0.kind == .tableHeader || $0.kind == .tableSeparator || $0.kind == .tableRow }
            .sorted { $0.range.location < $1.range.location }
        guard !tableTokens.isEmpty else { return [] }

        var results: [TableLocation] = []
        var lineCounter = 1
        var lineCursor = 0
        var i = 0
        while i < tableTokens.count {
            guard tableTokens[i].kind == .tableHeader else { i += 1; continue }
            let headerToken = tableTokens[i]
            i += 1
            guard i < tableTokens.count, tableTokens[i].kind == .tableSeparator else { continue }
            let separatorToken = tableTokens[i]
            i += 1

            var rowTokens: [Token] = []
            while i < tableTokens.count, tableTokens[i].kind == .tableRow {
                rowTokens.append(tableTokens[i])
                i += 1
            }

            let physicalTokens = [headerToken, separatorToken] + rowTokens
            let lineRanges = physicalTokens.map(\.range)
            let lastRange = lineRanges[lineRanges.count - 1]

            var lastLineStart = 0, lastLineEnd = 0, lastLineContentsEnd = 0
            ns.getLineStart(&lastLineStart, end: &lastLineEnd, contentsEnd: &lastLineContentsEnd,
                             for: NSRange(location: lastRange.location, length: 0))
            let sourceRange = NSRange(location: headerToken.range.location,
                                      length: lastLineEnd - headerToken.range.location)

            while lineCursor < headerToken.range.location {
                if ns.character(at: lineCursor) == 0x0A { lineCounter += 1 }
                lineCursor += 1
            }
            let startLine = lineCounter
            let lines = physicalTokens.map { ns.substring(with: $0.range) }

            results.append(TableLocation(
                sourceRange: sourceRange,
                lines: lines,
                lineRanges: lineRanges,
                startLine: startLine,
                endLine: startLine + lineRanges.count - 1,
                cursorPhysicalIndex: 0,
                cursorLocalOffset: 0
            ))
        }
        return results
    }

    /// Locates the table enclosing `location`, detected using the same
    /// header/separator/row grouping as `HighlightTokenizer.tokens(in:)`.
    static func locateTable(in source: String, at location: Int,
                            recognizesWikiLinks: Bool = false,
                            recognizesFrontmatter: Bool = true) -> TableLocation? {
        guard !source.isEmpty else { return nil }
        let ns = source as NSString
        let clampedLocation = max(0, min(location, ns.length))

        for table in allTables(in: source, recognizesWikiLinks: recognizesWikiLinks,
                               recognizesFrontmatter: recognizesFrontmatter) {
            let lastRange = table.lineRanges[table.lineRanges.count - 1]
            let lastContentEnd = lastRange.location + lastRange.length
            guard clampedLocation >= table.sourceRange.location, clampedLocation <= lastContentEnd else {
                continue
            }
            var cursorPhysicalIndex = table.lineRanges.count - 1
            for (idx, range) in table.lineRanges.enumerated() {
                let contentEnd = range.location + range.length
                if idx == table.lineRanges.count - 1 {
                    if clampedLocation <= contentEnd { cursorPhysicalIndex = idx }
                } else if clampedLocation < table.lineRanges[idx + 1].location {
                    cursorPhysicalIndex = idx
                    break
                }
            }
            let lineStart = table.lineRanges[cursorPhysicalIndex].location
            let lineLength = table.lineRanges[cursorPhysicalIndex].length
            let cursorLocalOffset = max(0, min(clampedLocation - lineStart, lineLength))
            return TableLocation(
                sourceRange: table.sourceRange,
                lines: table.lines,
                lineRanges: table.lineRanges,
                startLine: table.startLine,
                endLine: table.endLine,
                cursorPhysicalIndex: cursorPhysicalIndex,
                cursorLocalOffset: cursorLocalOffset
            )
        }
        return nil
    }

    /// The sensible target cell for an edit, in pre-edit-shape row/column
    /// coordinates. Callers clamp this against the post-edit table shape.
    private static func targetCoordinate(for edit: MarkdownTableEdit) -> (row: Int, column: Int) {
        switch edit {
        case let .setCell(row, column, _):
            return (row, column)
        case let .insertRowBefore(before):
            return (before, 0)
        case let .insertRowAfter(after):
            return (after + 1, 0)
        case let .deleteRow(row):
            return (row, 0)
        case let .insertColumnBefore(before):
            return (0, before)
        case let .insertColumnAfter(after):
            return (0, after + 1)
        case let .deleteColumn(column):
            return (0, column)
        }
    }

    /// 1-based line number containing `location` (counts newlines before it).
    private static func lineNumber(at location: Int, in ns: NSString) -> Int {
        var count = 1
        var i = 0
        let bound = min(location, ns.length)
        while i < bound {
            if ns.character(at: i) == 0x0A { count += 1 }
            i += 1
        }
        return count
    }

    /// Absolute character offset of the start of 1-based `lineNumber`, or
    /// `nil` if the document has fewer lines.
    private static func documentLocation(ofLine lineNumber: Int, in ns: NSString) -> Int? {
        guard lineNumber >= 1 else { return nil }
        if lineNumber == 1 { return 0 }
        var currentLine = 1
        var loc = 0
        while loc < ns.length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: loc, length: 0))
            currentLine += 1
            loc = end
            if currentLine == lineNumber { return loc }
            if end == start { break }  // safety: avoid infinite loop
        }
        return nil
    }

    // MARK: - Cell Splitting (source-range aware)

    /// A single pipe-delimited cell segment of a table line.
    struct CellSpan {
        /// The raw, untrimmed segment between pipes (used for cursor→column mapping).
        let raw: NSRange
        /// The same segment with leading/trailing whitespace trimmed (the addressable cell content).
        let content: NSRange
    }

    private static let backtick: unichar = 0x60     // `
    private static let pipeChar: unichar = 0x7C     // |
    private static let backslash: unichar = 0x5C    // \
    private static let openBracket: unichar = 0x5B  // [

    /// Splits `line` into untrimmed cell `NSRange`s (with empty outer segments
    /// before a leading `|` or after an unescaped trailing `|` removed), honoring
    /// backslash-escaped pipes, backtick code spans, and (when `recognizesWikiLinks`
    /// is true) valid `[[...]]` wikilink spans.
    private static func rawCellRanges(in line: String, ns: NSString, recognizesWikiLinks: Bool) -> [NSRange] {
        let length = ns.length
        let closedBackticks = recognizesWikiLinks ? MarkdownWikiLink.closedBacktickSpans(in: ns) : []
        var rawRanges: [NSRange] = []
        var cellStart = 0
        var backslashCount = 0
        var codeFenceLength = 0
        var i = 0

        while i < length {
            let ch = ns.character(at: i)
            if ch == backtick, backslashCount.isMultiple(of: 2) {
                var runEnd = i + 1
                while runEnd < length, ns.character(at: runEnd) == backtick {
                    runEnd += 1
                }
                let runLength = runEnd - i
                if codeFenceLength == 0 {
                    codeFenceLength = runLength
                } else if codeFenceLength == runLength {
                    codeFenceLength = 0
                }
                i = runEnd
                backslashCount = 0
                continue
            }
            if recognizesWikiLinks, codeFenceLength == 0, ch == openBracket,
               let wiki = MarkdownWikiLink.parse(in: ns, at: i, limit: length),
               !closedBackticks.contains(where: { NSLocationInRange(NSMaxRange(wiki.range) - 1, $0) }) {
                i = NSMaxRange(wiki.range)
                backslashCount = 0
                continue
            }
            if ch == pipeChar, backslashCount.isMultiple(of: 2), codeFenceLength == 0 {
                rawRanges.append(NSRange(location: cellStart, length: i - cellStart))
                cellStart = i + 1
            }
            backslashCount = (ch == backslash) ? backslashCount + 1 : 0
            i += 1
        }
        rawRanges.append(NSRange(location: cellStart, length: length - cellStart))

        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        if trimmedLine.hasPrefix("|"), let first = rawRanges.first, isBlank(first, in: ns) {
            rawRanges.removeFirst()
        }
        if trimmedLine.hasSuffix("|"), let last = rawRanges.last, isBlank(last, in: ns) {
            rawRanges.removeLast()
        }
        return rawRanges
    }

    /// Splits a table line into pipe-delimited cell spans, honoring the same
    /// escaping rules as `splitRow`/`escapedCell`: a backslash-escaped `|`
    /// does not split, `|` inside a matched run of backticks (an inline code
    /// span) does not split, and when `recognizesWikiLinks` is true, neither
    /// `|` nor `\|` inside a valid `[[...]]` wikilink splits.
    static func cellSpans(in line: String, recognizesWikiLinks: Bool = false) -> [CellSpan] {
        let ns = line as NSString
        return rawCellRanges(in: line, ns: ns, recognizesWikiLinks: recognizesWikiLinks)
            .map { CellSpan(raw: $0, content: trimmedRange($0, in: ns)) }
    }

    /// Index of the cell span whose raw (untrimmed) segment contains `offset`.
    /// A cursor sitting exactly on a `|` is grouped with the preceding cell.
    static func columnIndex(forLocalOffset offset: Int, in spans: [CellSpan]) -> Int {
        guard !spans.isEmpty else { return 0 }
        for (idx, span) in spans.enumerated() {
            let end = span.raw.location + span.raw.length
            if offset <= end || idx == spans.count - 1 {
                return idx
            }
        }
        return spans.count - 1
    }

    private static func isBlank(_ range: NSRange, in ns: NSString) -> Bool {
        ns.substring(with: range).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func trimmedRange(_ range: NSRange, in ns: NSString) -> NSRange {
        var start = range.location
        var end = range.location + range.length
        func isWhitespace(_ u: unichar) -> Bool { u == 0x20 || u == 0x09 }
        while start < end, isWhitespace(ns.character(at: start)) { start += 1 }
        while end > start, isWhitespace(ns.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Row Parsing

    static func splitRow(_ source: String, recognizesWikiLinks: Bool = false) -> [String] {
        let ns = source as NSString
        return rawCellRanges(in: source, ns: ns, recognizesWikiLinks: recognizesWikiLinks)
            .map { ns.substring(with: $0).trimmingCharacters(in: .whitespaces) }
    }

    static func parseAlignments(_ cells: [String], minimumHyphens: Int = 3) -> [Alignment]? {
        guard !cells.isEmpty else { return nil }
        var result: [Alignment] = []
        for cell in cells {
            let token = cell.trimmingCharacters(in: .whitespaces)
            let left = token.hasPrefix(":")
            let right = token.hasSuffix(":") && token.count > 1
            let hyphens = token.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard hyphens.count >= minimumHyphens, hyphens.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(left && right ? .center : left ? .left : right ? .right : .none)
        }
        return result
    }

    static func normalizeRows(_ rows: inout [[String]], columnCount: Int) {
        for index in rows.indices {
            if rows[index].count < columnCount {
                rows[index].append(contentsOf: repeatElement("", count: columnCount - rows[index].count))
            } else if rows[index].count > columnCount {
                rows[index] = Array(rows[index].prefix(columnCount))
            }
        }
    }

    static func normalizeAlignments(_ alignments: inout [Alignment], columnCount: Int) {
        if alignments.count < columnCount {
            alignments.append(contentsOf: repeatElement(.none, count: columnCount - alignments.count))
        } else if alignments.count > columnCount {
            alignments = Array(alignments.prefix(columnCount))
        }
    }

    /// Flattens line breaks (CRLF, CR, LF, U+2028, U+2029) to single spaces for table cells.
    static func flattenCellLineBreaks(_ text: String) -> String {
        guard text.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) else {
            return text
        }
        return text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
    }

    /// Encodes a table cell for safe commit: trims outer ASCII whitespace, escapes
    /// unclosed backtick opener runs, doubles an odd trailing backslash run before
    /// the closing `|`, and escapes bare `|` outside matched code spans (and outside
    /// valid wikilinks when `recognizesWikiLinks` is true).
    /// Also returns `offsetMap` mapping trimmed input UTF-16 offsets `0...trimmedLen`
    /// to committed output UTF-16 offsets, plus `trimStart` and `trimmedLength`.
    static func committedCellWithMapping(_ rawCell: String, recognizesWikiLinks: Bool = false)
        -> (text: String, trimStart: Int, trimmedLength: Int, offsetMap: [Int]) {
        let flattened = flattenCellLineBreaks(rawCell)
        let rawNS = flattened as NSString
        var trimStart = 0
        var trimEnd = rawNS.length
        while trimStart < trimEnd, rawNS.character(at: trimStart) == 0x20 || rawNS.character(at: trimStart) == 0x09 {
            trimStart += 1
        }
        while trimEnd > trimStart, rawNS.character(at: trimEnd - 1) == 0x20 || rawNS.character(at: trimEnd - 1) == 0x09 {
            trimEnd -= 1
        }
        let trimmedLen = trimEnd - trimStart
        guard trimmedLen > 0 else { return ("", trimStart, 0, [0]) }

        let trimmed = rawNS.substring(with: NSRange(location: trimStart, length: trimmedLen))
        let ns = trimmed as NSString
        let length = ns.length

        // Detect an unclosed backtick opener run so it cannot swallow later `|` delimiters.
        var unclosedOpening: (at: Int, count: Int)?
        var scanSlashes = 0
        var scanIdx = 0
        while scanIdx < length {
            let ch = ns.character(at: scanIdx)
            if ch == backtick, scanSlashes.isMultiple(of: 2) {
                var runEnd = scanIdx + 1
                while runEnd < length, ns.character(at: runEnd) == backtick { runEnd += 1 }
                let runLen = runEnd - scanIdx
                if let opening = unclosedOpening {
                    if opening.count == runLen { unclosedOpening = nil }
                } else {
                    unclosedOpening = (scanIdx, runLen)
                }
                scanIdx = runEnd
                scanSlashes = 0
                continue
            }
            scanSlashes = (ch == backslash) ? scanSlashes + 1 : 0
            scanIdx += 1
        }

        // Count trailing backslashes so an odd run cannot escape the cell's closing `|`.
        var trailingBackslashes = 0
        var tail = length - 1
        while tail >= 0, ns.character(at: tail) == backslash {
            trailingBackslashes += 1
            tail -= 1
        }
        let needsTrailingBackslash = !trailingBackslashes.isMultiple(of: 2)

        let closedBackticks = recognizesWikiLinks ? MarkdownWikiLink.closedBacktickSpans(in: ns) : []
        var output: [unichar] = []
        output.reserveCapacity(length + 4)
        var offsetMap = [Int](repeating: 0, count: length + 1)
        var backslashCount = 0
        var codeFenceLength = 0
        var i = 0

        while i < length {
            offsetMap[i] = output.count
            let ch = ns.character(at: i)

            if let opening = unclosedOpening, i >= opening.at, i < opening.at + opening.count {
                output.append(backslash)
                output.append(ch)
                backslashCount = 0
                i += 1
                continue
            }

            if ch == backtick, backslashCount.isMultiple(of: 2) {
                var runEnd = i + 1
                while runEnd < length, ns.character(at: runEnd) == backtick { runEnd += 1 }
                let runLength = runEnd - i
                if codeFenceLength == 0 { codeFenceLength = runLength }
                else if codeFenceLength == runLength { codeFenceLength = 0 }
                for k in i..<runEnd {
                    offsetMap[k] = output.count
                    output.append(ns.character(at: k))
                }
                i = runEnd
                backslashCount = 0
                continue
            }

            if recognizesWikiLinks, codeFenceLength == 0, ch == openBracket,
               let wiki = MarkdownWikiLink.parse(in: ns, at: i, limit: length),
               !closedBackticks.contains(where: { NSLocationInRange(NSMaxRange(wiki.range) - 1, $0) }) {
                let wikiEnd = NSMaxRange(wiki.range)
                for k in i..<wikiEnd {
                    offsetMap[k] = output.count
                    output.append(ns.character(at: k))
                }
                i = wikiEnd
                backslashCount = 0
                continue
            }

            if ch == pipeChar, backslashCount.isMultiple(of: 2), codeFenceLength == 0 {
                output.append(backslash)
            }
            output.append(ch)
            backslashCount = (ch == backslash) ? backslashCount + 1 : 0
            i += 1
        }

        if needsTrailingBackslash {
            output.append(backslash)
        }
        offsetMap[length] = output.count
        return (String(utf16CodeUnits: output, count: output.count), trimStart, trimmedLen, offsetMap)
    }

    static func escapedCell(_ source: String) -> String {
        let flattened = source.replacingOccurrences(of: "\n", with: " ")
        let ns = flattened as NSString
        let length = ns.length
        var result: [unichar] = []
        result.reserveCapacity(length)
        var backslashCount = 0
        var codeFenceLength = 0
        var i = 0
        while i < length {
            let ch = ns.character(at: i)
            if ch == backtick, backslashCount.isMultiple(of: 2) {
                var runEnd = i + 1
                while runEnd < length, ns.character(at: runEnd) == backtick {
                    runEnd += 1
                }
                let runLength = runEnd - i
                if codeFenceLength == 0 { codeFenceLength = runLength }
                else if codeFenceLength == runLength { codeFenceLength = 0 }
                for k in i..<runEnd { result.append(ns.character(at: k)) }
                i = runEnd
                backslashCount = 0
                continue
            }
            if ch == pipeChar, backslashCount.isMultiple(of: 2), codeFenceLength == 0 {
                result.append(backslash)
            }
            result.append(ch)
            backslashCount = ch == backslash ? backslashCount + 1 : 0
            i += 1
        }
        return String(utf16CodeUnits: result, count: result.count).trimmingCharacters(in: .whitespaces)
    }

    static func serialize(rows: [[String]], alignments: [Alignment]) -> [String] {
        let widths = alignments.indices.map { column in
            max(3, rows.map { $0[column].count }.max() ?? 0)
        }
        func dataRow(_ cells: [String]) -> String {
            "| " + cells.enumerated().map { index, cell in
                cell + String(repeating: " ", count: max(0, widths[index] - cell.count))
            }.joined(separator: " | ") + " |"
        }
        let delimiter = "| " + alignments.enumerated().map { index, alignment in
            let width = widths[index]
            switch alignment {
            case .none: return String(repeating: "-", count: width)
            case .left: return ":" + String(repeating: "-", count: max(3, width - 1))
            case .right: return String(repeating: "-", count: max(3, width - 1)) + ":"
            case .center: return ":" + String(repeating: "-", count: max(3, width - 2)) + ":"
            }
        }.joined(separator: " | ") + " |"

        var result = [dataRow(rows[0]), delimiter]
        result.append(contentsOf: rows.dropFirst().map(dataRow))
        return result
    }
}
