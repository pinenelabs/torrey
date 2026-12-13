//
//  GridTableEditPolicyTests.swift
//  TorreyEditorTests
//
//  Render-mode edits of tables shown as aligned grids: each edit is mapped
//  from rendered text to source exactly as the editors map it, then given
//  to `GridTableEditPolicy`, and the resulting source must still be the
//  same table with the typed text inside a cell.
//

import Torrey
import XCTest
@testable import TorreyEditor

/// A pure stand-in for an editor: render, map a rendered edit, apply the policy.
private struct GridHarness {
    let source: String
    let result: MarkdownRenderer.RenderResult

    init(_ source: String) {
        self.source = source
        result = MarkdownRenderer().render(source)
    }

    var text: NSString { result.attributedString.string as NSString }
    var grids: [NSRange] { result.tableLayouts.filter(\.isGrid).map(\.sourceRange) }

    /// The rendered offset just after the first `needle` (or before it).
    func rendered(after needle: String, before: Bool = false) -> Int {
        let range = text.range(of: needle)
        precondition(range.location != NSNotFound, "\(needle) not rendered")
        return before ? range.location : NSMaxRange(range)
    }

    /// The policy's edit for replacing rendered `range` with `text` (nil: no grid involved).
    func policyEdit(_ range: NSRange, _ replacement: String, deletion: GridTableEditPolicy.Deletion? = nil) -> MarkdownEditing.Change? {
        let mapped = result.positionMap.sourceRange(fromRendered: range)
        return GridTableEditPolicy.edit(replacing: mapped, with: replacement, deletion: deletion, in: source, gridTables: grids)
    }

    /// The source and source caret after the edit, as an editor would apply it.
    func perform(_ range: NSRange, _ replacement: String, deletion: GridTableEditPolicy.Deletion? = nil) -> (source: String, caret: Int) {
        let mapped = result.positionMap.sourceRange(fromRendered: range)
        let change = policyEdit(range, replacement, deletion: deletion)
            ?? MarkdownEditing.Change(range: mapped, replacement: replacement)
        let updated = (source as NSString).replacingCharacters(in: change.range, with: change.replacement)
        return (updated, change.selectionAfter?.location ?? change.range.location + change.replacement.utf16.count)
    }

    func type(_ text: String, at rendered: Int) -> (source: String, caret: Int) {
        perform(NSRange(location: rendered, length: 0), text)
    }
    func backspace(at rendered: Int) -> (source: String, caret: Int) {
        perform(NSRange(location: rendered - 1, length: 1), "", deletion: .backward)
    }
    func deleteForward(at rendered: Int) -> (source: String, caret: Int) {
        perform(NSRange(location: rendered, length: 1), "", deletion: .forward)
    }
}

final class GridTableEditPolicyTests: XCTestCase {

    private let table = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\nAfter"

    private func offset(of needle: String, in source: String, after: Bool = true) -> Int {
        let range = (source as NSString).range(of: needle)
        return after ? NSMaxRange(range) : range.location
    }

    // MARK: - 1. Return

    func testReturnAtEndOfMiddleRowMovesToSameColumnOfNextRow() {
        let harness = GridHarness(table)
        let edit = harness.type("\n", at: harness.rendered(after: "2"))
        XCTAssertEqual(edit.source, table, "Return never splits a row")
        XCTAssertEqual(edit.caret, offset(of: "| 3 | 4", in: table), "end of the next row's cell in the same column")
    }

    func testReturnInFirstColumnStaysInFirstColumn() {
        let harness = GridHarness(table)
        let edit = harness.type("\n", at: harness.rendered(after: "1"))
        XCTAssertEqual(edit.source, table)
        XCTAssertEqual(edit.caret, offset(of: "| 3", in: table))
    }

    func testReturnAfterHeaderMovesIntoFirstBodyRow() {
        let harness = GridHarness(table)
        let edit = harness.type("\n", at: harness.rendered(after: "b"))
        XCTAssertEqual(edit.source, table, "the header and the hidden delimiter row stay intact")
        XCTAssertEqual(edit.caret, offset(of: "| 1 | 2", in: table))
    }

    func testReturnOnLastRowAppendsAnEmptyRowAndPutsTheCaretInIt() throws {
        let harness = GridHarness(table)
        let edit = harness.type("\n", at: harness.rendered(after: "4"))
        XCTAssertEqual(edit.source, "Intro\n\n| a   | b   |\n| --- | --- |\n| 1   | 2   |\n| 3   | 4   |\n|     |     |\n\nAfter")
        let context = try XCTUnwrap(MarkdownTableSource.tableContext(in: edit.source, at: edit.caret))
        XCTAssertEqual(context.dataRowCount, 3)
        XCTAssertEqual(context.cursorRow, 3)
        XCTAssertEqual(context.cursorColumn, 1)
    }

    func testReturnOnHeaderOnlyTableAtEndOfDocumentAppendsARow() throws {
        let source = "| a | b |\n|---|---|"
        let harness = GridHarness(source)
        let edit = harness.type("\n", at: harness.rendered(after: "a"))
        let context = try XCTUnwrap(MarkdownTableSource.tableContext(in: edit.source, at: edit.caret))
        XCTAssertEqual(context.dataRowCount, 1)
        XCTAssertEqual(context.cursorRow, 1)
        XCTAssertEqual(context.cursorColumn, 0)
    }

    func testReturnAtTheVeryStartOfTheTableOpensALineBeforeIt() {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let harness = GridHarness(source)
        let edit = harness.type("\n", at: 0)
        XCTAssertEqual(edit.source, "\n" + source)
        XCTAssertEqual(edit.caret, 1)
    }

    // MARK: - 2. Typing before a row's leading tab

    func testTypingAtStartOfRowLandsInFirstCell() {
        let harness = GridHarness(table)
        let rowStart = harness.rendered(after: "\t1", before: true)
        XCTAssertEqual(harness.type("x", at: rowStart).source, table.replacingOccurrences(of: "| 1 |", with: "| x1 |"))
        let headerStart = harness.rendered(after: "\ta", before: true)
        XCTAssertEqual(harness.type("x", at: headerStart).source, table.replacingOccurrences(of: "| a |", with: "| xa |"))
    }

    // MARK: - 3. Backspace / Delete across the hidden delimiter row

    func testBackspaceAtStartOfFirstBodyRowOnlyMovesTheCaret() {
        let harness = GridHarness(table)
        let cellStart = harness.rendered(after: "\t1", before: true) + 1
        let edit = harness.backspace(at: cellStart)
        XCTAssertEqual(edit.source, table)
        XCTAssertEqual(edit.caret, offset(of: "| a | b", in: table), "the end of the header's last cell")
        // From before the row's tab, Backspace would delete the header's line break.
        let rowStart = harness.backspace(at: cellStart - 1)
        XCTAssertEqual(rowStart.source, table)
        XCTAssertEqual(rowStart.caret, offset(of: "| a | b", in: table))
    }

    func testForwardDeleteAtEndOfHeaderOnlyMovesTheCaret() {
        let harness = GridHarness(table)
        let edit = harness.deleteForward(at: harness.rendered(after: "b"))
        XCTAssertEqual(edit.source, table)
        XCTAssertEqual(edit.caret, offset(of: "| 1", in: table) - 1, "the start of the first body row's first cell")
    }

    func testBackspaceAtCellStartMovesToEndOfPreviousCell() {
        let harness = GridHarness(table)
        let edit = harness.backspace(at: harness.rendered(after: "4", before: true))
        XCTAssertEqual(edit.source, table)
        XCTAssertEqual(edit.caret, offset(of: "| 3", in: table))
    }

    func testBackspaceInsideCellStillDeletes() {
        let source = "| ab | c |\n|---|---|"
        let harness = GridHarness(source)
        XCTAssertEqual(harness.backspace(at: harness.rendered(after: "ab")).source, "| a | c |\n|---|---|")
    }

    func testDeletingAShownEscapedPipeRemovesItsBackslash() {
        let source = "| a \\| b | c |\n|---|---|"
        let harness = GridHarness(source)
        XCTAssertEqual(harness.backspace(at: harness.rendered(after: "a |")).source, "| a  b | c |\n|---|---|")
        XCTAssertEqual(harness.deleteForward(at: harness.rendered(after: "a ")).source, "| a  b | c |\n|---|---|")
    }

    func testTableNextToParagraphsCannotBeJoinedToThem() {
        let source = "Para\n| a | b |\n|---|---|\n| 1 | 2 |\nNext"
        let harness = GridHarness(source)
        let beforeTable = harness.backspace(at: harness.rendered(after: "\ta", before: true))
        XCTAssertEqual(beforeTable.source, source)
        XCTAssertEqual(beforeTable.caret, offset(of: "Para", in: source))
        let afterTable = harness.deleteForward(at: harness.rendered(after: "2"))
        XCTAssertEqual(afterTable.source, source)
        XCTAssertEqual(afterTable.caret, offset(of: "Next", in: source, after: false))
        // Backspace at the start of the next paragraph only moves to the last cell.
        let next = harness.backspace(at: harness.rendered(after: "Next", before: true))
        XCTAssertEqual(next.source, source)
        XCTAssertEqual(next.caret, offset(of: "| 1 | 2", in: source))
    }

    // MARK: - 4. Typing at the end of the document

    func testTypingAfterLastCellAtEndOfDocumentLandsInTheCell() {
        let source = "| 1 | 2 |"
        let withHeader = "| a | b |\n|---|---|\n" + source
        let harness = GridHarness(withHeader)
        XCTAssertEqual(harness.type("Z", at: harness.text.length).source, "| a | b |\n|---|---|\n| 1 | 2Z |")
        let headerOnly = GridHarness("| a | b |\n|---|---|")
        XCTAssertEqual(headerOnly.type("Z", at: headerOnly.text.length).source, "| a | bZ |\n|---|---|")
    }

    // MARK: - 5. Trailing space (policy half: the editors remember the caret)

    func testSpaceAtEndOfCellGoesIntoTheCellPadding() {
        for (source, expected) in [("| banana | x |\n|---|---|", "| banana  | x |\n|---|---|"),
                                   ("| banana     | x |\n|------------|---|", "| banana      | x |\n|------------|---|")] {
            let harness = GridHarness(source)
            let edit = harness.type(" ", at: harness.rendered(after: "banana"))
            XCTAssertEqual(edit.source, expected)
            XCTAssertEqual(edit.caret, offset(of: "banana", in: source) + 1)
            // Typing at the remembered caret continues the cell's text.
            let next = GridTableEditPolicy.edit(replacing: NSRange(location: edit.caret, length: 0), with: "s", in: edit.source,
                                                gridTables: GridHarness(edit.source).grids)
            let after = (edit.source as NSString).replacingCharacters(in: next!.range, with: next!.replacement)
            XCTAssertTrue(after.hasPrefix("| banana s "), after)
            XCTAssertEqual(GridHarness(after).text.substring(to: 10), "\tbanana s\t")
        }
    }

    // MARK: - Pipes and pasted text

    func testTypedOrPastedPipesAreEscapedAndLineBreaksFlattened() {
        let harness = GridHarness(table)
        XCTAssertEqual(harness.type("|", at: harness.rendered(after: "1")).source,
                       table.replacingOccurrences(of: "| 1 |", with: "| 1\\| |"))
        XCTAssertEqual(harness.type("x|y\nz\r\nw", at: harness.rendered(after: "1")).source,
                       table.replacingOccurrences(of: "| 1 |", with: "| 1x\\|y z w |"))
        // An already escaped pipe is not escaped twice.
        XCTAssertEqual(harness.type("\\|", at: harness.rendered(after: "1")).source,
                       table.replacingOccurrences(of: "| 1 |", with: "| 1\\| |"))
    }

    func testTypingBeforeAShownEscapedPipeKeepsItEscaped() {
        let source = "| a \\| b | c |\n|---|---|"
        let harness = GridHarness(source)
        XCTAssertEqual(harness.type("x", at: harness.rendered(after: "a ")).source, "| a x\\| b | c |\n|---|---|")
    }

    // MARK: - Selections and the delimiter row

    func testSelectionAcrossHeaderAndFirstRowKeepsTheDelimiterRow() throws {
        let harness = GridHarness(table)
        let start = harness.rendered(after: "\ta")       // after "a"
        let end = harness.rendered(after: "\t1")          // after "1"
        let edit = harness.perform(NSRange(location: start, length: end - start), "Z")
        XCTAssertEqual(edit.source, "Intro\n\n| aZ |\n|---|---|\n | 2 |\n| 3 | 4 |\n\nAfter")
        XCTAssertNotNil(MarkdownTableSource.tableContext(in: edit.source, at: offset(of: "| aZ", in: edit.source, after: false)),
                        "still a table")
    }

    func testSelectionCoveringTheWholeHeaderRemovesTheDelimiterRowToo() {
        let harness = GridHarness(table)
        let start = harness.rendered(after: "\ta", before: true)
        let end = harness.rendered(after: "\t3", before: true)
        let edit = harness.perform(NSRange(location: start, length: end - start), "")
        XCTAssertEqual(edit.source, "Intro\n\n| 3 | 4 |\n\nAfter")
        XCTAssertNil(MarkdownTableSource.tableContext(in: edit.source, at: offset(of: "| 3", in: edit.source, after: false)),
                     "the table dissolved into text, with no orphan delimiter row")
    }

    func testSelectionOfTheWholeTableRemovesItAll() {
        let harness = GridHarness(table)
        let layout = harness.result.tableLayouts[0]
        let edit = harness.perform(layout.fullRange, "")
        XCTAssertEqual(edit.source, "Intro\n\n\n\nAfter")
        let rows = harness.perform(NSRange(location: layout.rowRanges[0].location,
                                           length: NSMaxRange(layout.rowRanges[1]) - layout.rowRanges[0].location), "")
        XCTAssertEqual(rows.source, "Intro\n\n| a | b |\n|---|---|\n\n\nAfter", "whole rows go with their trailing pipes")
    }

    func testSelectionWithinOneRowIsClampedIntoItsCells() {
        let harness = GridHarness(table)
        let start = harness.rendered(after: "\t1", before: true)    // before the row's tab
        let edit = harness.perform(NSRange(location: start, length: 2), "Q")  // "\t1"
        XCTAssertEqual(edit.source, table.replacingOccurrences(of: "| 1 |", with: "| Q |"))
    }

    // MARK: - No-ops

    func testPolicyIgnoresEditsAwayFromGridTables() {
        let harness = GridHarness(table)
        XCTAssertNil(harness.policyEdit(NSRange(location: 2, length: 0), "x"), "in the paragraph before")
        XCTAssertNil(harness.policyEdit(NSRange(location: harness.rendered(after: "After"), length: 0), "x"))
        XCTAssertNil(harness.policyEdit(NSRange(location: harness.rendered(after: "1"), length: 0), "\t"), "Tab is the caller's")
        // A table in the raw editing block, or a fallback table, is not a grid.
        let raw = MarkdownRenderer().render(table, editingBlockRange: (table as NSString).range(of: "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"))
        XCTAssertTrue(raw.tableLayouts.allSatisfy { !$0.isGrid })
        let narrow = MarkdownRenderer()
        narrow.availableTableWidth = 10
        XCTAssertTrue(narrow.render(table).tableLayouts.allSatisfy { !$0.isGrid })
        XCTAssertNil(GridTableEditPolicy.edit(replacing: NSRange(location: offset(of: "| 1", in: table), length: 0), with: "\n",
                                              in: table, gridTables: []))
    }

    // MARK: - Every edit at every caret

    private static let representativeTables = [
        "| Name   | Qty |\n|--------|----:|\n| Apple  | 1   |\n| Fig    | 30  |\n\nAfter",
        "|a|b|\n|---|---|\n|1|2|",
        "| a |   | c |\n|---|---|---|\n|   | 2 |   |\n",
        "| a \\| b | c |\n|---|---|\n| x | `y \\| z` |",
        "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |",
        "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n",
        "| a | b |\n|---|---|",
        "Para\n| a | b |\n|---|---|\n| 1 | 2 |\nNext"
    ]

    /// Each table line's text without its cell contents and spaces: the
    /// pipes (and escapes outside cells) that make the table's structure.
    private func skeleton(_ source: String) -> (prefix: String, lines: [String], suffix: String)? {
        guard let headerStart = source.range(of: "|").map({ source.utf16.distance(from: source.utf16.startIndex, to: $0.lowerBound) }) else { return nil }
        let lineStart = (source as NSString).lineRange(for: NSRange(location: headerStart, length: 0)).location
        guard let table = MarkdownTableSource.locateTable(in: source, at: lineStart) else { return nil }
        let ns = source as NSString
        let lines = zip(table.lines, table.lineRanges).enumerated().map { index, line -> String in
            guard index != 1 else { return line.0 }
            let text = NSMutableString(string: line.0)
            for span in MarkdownTableSource.cellSpans(in: line.0).reversed() { text.replaceCharacters(in: span.content, with: "") }
            return (text as String).replacingOccurrences(of: " ", with: "")
        }
        let first = table.lineRanges[0].location, last = NSMaxRange(table.lineRanges[table.lineRanges.count - 1])
        return (ns.substring(to: first), lines, ns.substring(from: last))
    }

    private func cellText(_ source: String) -> String {
        guard let table = MarkdownTableSource.locateTable(in: source, at: (source as NSString).range(of: "|").location) else { return "" }
        return zip(table.lines, table.lineRanges).enumerated().filter { $0.offset != 1 }.map { _, line in
            MarkdownTableSource.cellSpans(in: line.0).map { (line.0 as NSString).substring(with: $0.content) }.joined(separator: "¦")
        }.joined(separator: "¶")
    }

    func testEveryEditAtEveryRenderedCaretKeepsTheTable() throws {
        for source in Self.representativeTables {
            let harness = GridHarness(source)
            let layout = try XCTUnwrap(harness.result.tableLayouts.first)
            XCTAssertTrue(layout.isGrid, source)
            let original = try XCTUnwrap(skeleton(source))
            let originalContext = try XCTUnwrap(MarkdownTableSource.tableContext(in: source, at: original.prefix.utf16.count))
            // Every caret on the grid's lines, and Backspace from the line after it.
            let tableEnd = NSMaxRange(layout.fullRange)
            for caret in layout.fullRange.location...min(tableEnd + 1, harness.text.length) {
                let label = "\(source.debugDescription) at rendered \(caret)"
                var edits: [(name: String, result: (source: String, caret: Int))] = []
                if caret <= tableEnd {
                    edits += [("x", harness.type("x", at: caret)), ("space", harness.type(" ", at: caret)),
                              ("pipe", harness.type("|", at: caret)), ("return", harness.type("\n", at: caret))]
                    if caret < harness.text.length { edits.append(("delete", harness.deleteForward(at: caret))) }
                }
                if caret > layout.fullRange.location { edits.append(("backspace", harness.backspace(at: caret))) }
                for (name, result) in edits {
                    let message = "\(name) \(label) → \(result.source.debugDescription)"
                    guard let after = skeleton(result.source) else { XCTFail("no table: " + message); continue }
                    let context = try XCTUnwrap(MarkdownTableSource.tableContext(in: result.source, at: after.prefix.utf16.count), message)
                    XCTAssertEqual(context.columnCount, originalContext.columnCount, message)
                    XCTAssertTrue(result.caret >= 0 && result.caret <= result.source.utf16.count, message)
                    switch name {
                    case "return":
                        XCTAssertTrue([originalContext.dataRowCount, originalContext.dataRowCount + 1].contains(context.dataRowCount), message)
                        XCTAssertTrue([original.prefix, original.prefix + "\n"].contains(after.prefix), message)
                        XCTAssertEqual(after.suffix, original.suffix, message)
                    case "x", "pipe":
                        XCTAssertEqual(after.prefix, original.prefix, message)
                        XCTAssertEqual(after.suffix, original.suffix, message)
                        XCTAssertEqual(after.lines, original.lines, "nothing outside a cell: " + message)
                        let typed = name == "x" ? "x" : "\\|"
                        XCTAssertEqual(cellText(result.source).components(separatedBy: typed).count,
                                       cellText(source).components(separatedBy: typed).count + 1, "typed into a cell: " + message)
                    default:
                        XCTAssertEqual(context.dataRowCount, originalContext.dataRowCount, message)
                        XCTAssertEqual(after.prefix, original.prefix, message)
                        XCTAssertEqual(after.suffix, original.suffix, message)
                        XCTAssertEqual(after.lines, original.lines, "structure intact: " + message)
                    }
                }
            }
        }
    }
}
