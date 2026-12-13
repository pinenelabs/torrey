//
//  TableGridRenderTests.swift
//  TorreyTests
//
//  Render mode's aligned-grid tables: tab-separated cells positioned by
//  per-table tab stops, the delimiter row removed, and every rendered
//  offset mapping back to the right source offset.
//

import CoreText
import XCTest
@testable import Torrey
@testable import TorreySyntax

final class TableGridRenderTests: XCTestCase {

    private var renderer: MarkdownRenderer!

    override func setUp() {
        super.setUp()
        renderer = MarkdownRenderer()
    }

    private func render(_ source: String, editingBlockRange: NSRange? = nil) -> MarkdownRenderer.RenderResult {
        renderer.render(source, editingBlockRange: editingBlockRange)
    }

    private func paragraphStyle(at location: Int, in result: MarkdownRenderer.RenderResult) -> NSParagraphStyle? {
        result.attributedString.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    private func string(_ result: MarkdownRenderer.RenderResult, _ range: NSRange) -> String {
        (result.attributedString.string as NSString).substring(with: range)
    }

    // MARK: - Rendered text

    func testSimpleTableRendersTabLedCellsWithoutDelimiterLine() {
        let source = "Intro\n\n| Name | Qty |\n|------|----:|\n| Apple | 1.20 |\n| Fig | 3 |\n\nAfter"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "Intro\n\n\tName\tQty\n\tApple\t1.20\n\tFig\t3\n\nAfter")
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertTrue(table.isGrid)
        XCTAssertEqual(string(result, table.headerRange), "\tName\tQty")
        XCTAssertEqual(table.rowRanges.map { string(result, $0) }, ["\tApple\t1.20", "\tFig\t3"])
        XCTAssertEqual(string(result, table.fullRange), "\tName\tQty\n\tApple\t1.20\n\tFig\t3")
    }

    func testTableRowsStayOnTheirOwnLines() {
        let result = render("| A |\n| --- |\n| 1 |\n| 2 |")
        XCTAssertEqual(result.attributedString.string, "\tA\n\t1\n\t2")
    }

    func testDelimiterAsLastLineRemovesTheLineBreakBeforeIt() {
        let result = render("| A | B |\n|---|---|")
        XCTAssertEqual(result.attributedString.string, "\tA\tB")
        XCTAssertEqual(result.tableLayouts.first?.isGrid, true)
        XCTAssertEqual(result.tableLayouts.first?.rowRanges.count, 0)
    }

    func testInlineMarkupInsideCellsIsStrippedAndStyled() {
        let source = "| **Bold** | `code` | [link](https://e.com) |\n|---|---|---|\n| *em* | ~~gone~~ | x |"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "\tBold\tcode\tlink\n\tem\tgone\tx")
        let text = result.attributedString.string as NSString
        let link = text.range(of: "link")
        XCTAssertNotNil(result.attributedString.attribute(.link, at: link.location, effectiveRange: nil))
        let code = text.range(of: "code")
        XCTAssertNotNil(result.attributedString.attribute(.backgroundColor, at: code.location, effectiveRange: nil),
                        "code spans keep their background inside a grid header")
    }

    func testEscapedPipeAndPipeInCodeSpan() {
        let source = "| a \\| b | `c|d` |\n|---|---|\n| x | y |"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "\ta | b\tc|d\n\tx\ty")
        let text = result.attributedString.string as NSString
        let escaped = text.range(of: "|").location
        XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: escaped), (source as NSString).range(of: "\\|").location + 1,
                       "the shown pipe maps to the escaped pipe, past its removed backslash")
        // Neither pipe is a dimmed column separator.
        for pipe in [escaped, text.range(of: "c|d").location + 1] {
            let color = result.attributedString.attribute(.foregroundColor, at: pipe, effectiveRange: nil) as? NSColor
            XCTAssertNotEqual(color, NSColor.tertiaryLabelColor)
        }
    }

    func testRaggedRowsGetAStopForEveryTab() {
        let source = "| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 |"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "\ta\tb\tc\n\t1\n\t1\t2\t3\t4")
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertTrue(table.isGrid)
        XCTAssertEqual(table.columnAlignments.count, 4)
        XCTAssertEqual(table.columnRuleOffsets.count, 3)
        for line in [table.headerRange] + table.rowRanges {
            let tabs = string(result, line).filter { $0 == "\t" }.count
            XCTAssertGreaterThanOrEqual(paragraphStyle(at: line.location, in: result)?.tabStops.count ?? 0, tabs)
        }
    }

    func testEmptyCells() {
        let source = "| a |  | c |\n|---|---|---|\n|  | x |  |\n| | | |"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "\ta\t\tc\n\t\tx\t\n\t\t\t")
        XCTAssertEqual(result.tableLayouts.first?.isGrid, true)
    }

    // MARK: - Tab stops

    func testAlignmentColonsChooseTabAlignments() {
        let source = "| L | C | R | D |\n|:--|:-:|--:|---|\n| left | centre | right | default |"
        let result = render(source)
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertEqual(table.columnAlignments, [.left, .center, .right, .left])
        let stops = try! XCTUnwrap(paragraphStyle(at: table.headerRange.location, in: result)).tabStops
        XCTAssertEqual(stops.map(\.alignment), [.left, .center, .right, .left])
    }

    func testStopsIncreaseOnePerColumnAndEveryLineSharesThem() {
        let source = "| Name | Quantity | Note |\n|---|:-:|--:|\n| Apple | 1 | crisp |\n| Fig | 300 | x |"
        let result = render(source)
        let table = try! XCTUnwrap(result.tableLayouts.first)
        let header = try! XCTUnwrap(paragraphStyle(at: table.headerRange.location, in: result))
        XCTAssertEqual(header.tabStops.count, 3)
        XCTAssertEqual(header.defaultTabInterval, 0)
        let locations = header.tabStops.map(\.location)
        XCTAssertEqual(locations, locations.sorted())
        XCTAssertEqual(Set(locations).count, locations.count, "stops strictly increase")
        for row in table.rowRanges {
            let style = try! XCTUnwrap(paragraphStyle(at: row.location, in: result))
            XCTAssertEqual(style.tabStops, header.tabStops)
            XCTAssertEqual(style.defaultTabInterval, 0)
        }
        // Rules sit between the columns, the box spans them all.
        let pad = MarkdownRenderer.tableCellPaddingRatio * renderer.baseFontSize
        XCTAssertEqual(table.columnRuleOffsets.count, 2)
        XCTAssertEqual(header.tabStops[0].location, pad, "a left column's stop is its start")
        XCTAssertLessThan(header.tabStops[0].location, table.columnRuleOffsets[0])
        XCTAssertLessThan(table.columnRuleOffsets[1], table.tableWidth)
        XCTAssertEqual(table.requiredWidth, table.tableWidth)
        XCTAssertGreaterThan(table.rowVerticalPadding, 0)
    }

    func testBoldHeaderMeasuresWiderThanTheSameBodyText() {
        renderer.fontFamily = .sf  // proportional: bold advances differ from regular
        let result = render("| Weight |\n|---|\n| Weight |")
        let table = try! XCTUnwrap(result.tableLayouts.first)
        let pad = MarkdownRenderer.tableCellPaddingRatio * renderer.baseFontSize
        let column = table.tableWidth - 2 * pad
        func width(_ range: NSRange) -> CGFloat {
            let line = CTLineCreateWithAttributedString(result.attributedString.attributedSubstring(from: range) as CFAttributedString)
            return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        let headerCell = NSRange(location: table.headerRange.location + 1, length: table.headerRange.length - 1)
        let bodyCell = NSRange(location: table.rowRanges[0].location + 1, length: table.rowRanges[0].length - 1)
        XCTAssertEqual(column, width(headerCell), accuracy: 0.001)
        XCTAssertGreaterThan(width(headerCell), width(bodyCell))
    }

    func testTwoTablesGetIndependentStops() {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |\n\nText\n\n| A much wider cell | b |\n|---|---|\n| 1 | 2 |"
        let result = render(source)
        XCTAssertEqual(result.tableLayouts.count, 2)
        let first = try! XCTUnwrap(paragraphStyle(at: result.tableLayouts[0].headerRange.location, in: result))
        let second = try! XCTUnwrap(paragraphStyle(at: result.tableLayouts[1].headerRange.location, in: result))
        XCTAssertEqual(first.tabStops[0].location, second.tabStops[0].location)
        XCTAssertLessThan(first.tabStops[1].location, second.tabStops[1].location)
        XCTAssertLessThan(result.tableLayouts[0].tableWidth, result.tableLayouts[1].tableWidth)
        // The paragraph between them keeps no tab stops.
        let text = (result.attributedString.string as NSString).range(of: "Text")
        XCTAssertEqual(paragraphStyle(at: text.location, in: result)?.tabStops.count ?? 0, NSParagraphStyle.default.tabStops.count)
    }

    func testGridHeaderHasNoTextBackgroundAndATint() {
        let result = render("| A | B |\n|---|---|\n| 1 | 2 |")
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertNil(result.attributedString.attribute(.backgroundColor, at: table.headerRange.location + 1, effectiveRange: nil))
        XCTAssertNotNil(table.headerTint)
        let font = result.attributedString.attribute(.font, at: table.headerRange.location + 1, effectiveRange: nil) as? NSFont
        let weight = (font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        XCTAssertGreaterThan(weight ?? 0, 0, "the header stays semibold")
    }

    func testPreviewThemeHasNoHeaderBand() {
        renderer.style = PreviewMarkdownStyle()
        XCTAssertNil(render("| A |\n|---|\n| 1 |").tableLayouts.first?.headerTint)
    }

    // MARK: - Fallback

    /// An overflowing table that the caret's range expands keeps the
    /// fallback display; without the expansion it is wrapped (see `WrappedTableRenderTests`).
    func testOverflowFallsBackAndFitsAtTheBoundary() {
        let source = "| Alpha | Beta |\n|---|---|\n| 1 | 2 |"
        let width = try! XCTUnwrap(render(source).tableLayouts.first?.tableWidth)
        XCTAssertGreaterThan(width, 0)

        renderer.availableTableWidth = width + MarkdownRenderer.tableWidthSlack
        let fits = render(source)
        XCTAssertEqual(fits.tableLayouts.first?.isGrid, true)
        XCTAssertEqual(fits.attributedString.string, "\tAlpha\tBeta\n\t1\t2")

        renderer.availableTableWidth = width + MarkdownRenderer.tableWidthSlack - 0.5
        XCTAssertTrue(render(source).tableLayouts.first?.isWrapped == true, "an overflowing table is wrapped")
        renderer.expandedTableRanges = [NSRange(location: 2, length: 0)]
        let overflows = render(source)
        let table = try! XCTUnwrap(overflows.tableLayouts.first)
        XCTAssertFalse(table.isGrid)
        XCTAssertEqual(overflows.attributedString.string, "Alpha | Beta\n1 | 2", "fallback keeps inner pipes, drops the delimiter line")
        XCTAssertEqual(table.requiredWidth, width, "a fallback table still says what a grid needs")
        XCTAssertFalse(table.isWrapped)
        XCTAssertTrue(table.changesLayout(atAvailableWidth: width + MarkdownRenderer.tableWidthSlack))
        XCTAssertFalse(table.changesLayout(atAvailableWidth: width))
        XCTAssertTrue(table.columnRuleOffsets.isEmpty)
        XCTAssertEqual(table.tableWidth, 0)
        XCTAssertEqual(paragraphStyle(at: table.headerRange.location, in: overflows)?.tabStops.count ?? 0,
                       NSParagraphStyle.default.tabStops.count)
        XCTAssertNotNil(overflows.attributedString.attribute(.backgroundColor, at: table.headerRange.location, effectiveRange: nil),
                        "the fallback header keeps its text tint")

        XCTAssertTrue(fits.tableLayouts[0].changesLayout(atAvailableWidth: width))
        XCTAssertFalse(fits.tableLayouts[0].changesLayout(atAvailableWidth: width + 50))
        XCTAssertFalse(fits.tableLayouts[0].changesLayout(atAvailableWidth: nil))
    }

    func testOnlyTheOverflowingTableFallsBack() {
        let source = "| a |\n|---|\n| 1 |\n\n| A very long header cell that will not fit | b |\n|---|---|\n| 1 | 2 |"
        renderer.availableTableWidth = 120
        let wrapped = render(source)
        XCTAssertEqual(wrapped.tableLayouts.map(\.isGrid), [true, false])
        XCTAssertEqual(wrapped.tableLayouts.map(\.isWrapped), [false, true])
        XCTAssertEqual(wrapped.attributedString.string, "\ta\n\t1\n\n\u{FFFC}")
        // Expanded (the caret in it), the overflowing table falls back to pipe text.
        renderer.expandedTableRanges = [NSRange(location: (source as NSString).length, length: 0)]
        let result = render(source)
        XCTAssertEqual(result.tableLayouts.map(\.isGrid), [true, false])
        XCTAssertTrue(result.attributedString.string.hasPrefix("\ta\n\t1\n\n"))
        XCTAssertTrue(result.attributedString.string.hasSuffix("A very long header cell that will not fit | b\n1 | 2"))
    }

    func testMissingLeadingPipeFallsBack() {
        let source = "A | B\n|---|---|\n1 | 2"
        let result = render(source)
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertFalse(table.isGrid)
        XCTAssertNil(table.requiredWidth, "no width makes it a grid")
        XCTAssertEqual(result.attributedString.string, "A | B\n1 | 2")
    }

    func testTableAsEditingBlockStaysRawSource() {
        let source = "Before\n\n| a | b |\n|:-|-:|\n| \\| | `x|y` |\n\nAfter"
        let caret = (source as NSString).range(of: "| a").location + 3
        let block = try! XCTUnwrap(MarkdownBlock.editingBlock(in: source, at: caret))
        let result = render(source, editingBlockRange: block)
        XCTAssertTrue(result.attributedString.string.contains("| a | b |\n|:-|-:|\n| \\| | `x|y` |"))
        let table = try! XCTUnwrap(result.tableLayouts.first)
        XCTAssertFalse(table.isGrid)
        XCTAssertNil(table.requiredWidth)
        XCTAssertEqual(paragraphStyle(at: table.headerRange.location, in: result)?.tabStops.count ?? 0,
                       NSParagraphStyle.default.tabStops.count)
        let start = (source as NSString).range(of: "| a").location
        for offset in 0...block.length {
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: result.positionMap.renderedPosition(fromSource: start + offset)),
                           start + offset)
        }
    }

    // MARK: - Position mapping

    func testEveryOffsetMapsBack() {
        // Unindented: an indented table keeps the fallback display.
        let source = "Top\n\n| **Name** | Qty | e\\|x |\n|:---|---:|:-:|\n| Apple   |  1.20 | `a|b` |\n|  | 3 |\n\nEnd"
        let result = render(source)
        let rendered = result.attributedString.string as NSString
        let ns = source as NSString
        let map = result.positionMap
        XCTAssertEqual(result.tableLayouts.first?.isGrid, true)

        // Rendered → source → rendered is the identity.
        for offset in 0...rendered.length {
            let back = map.sourcePosition(fromRendered: offset)
            XCTAssertTrue((0...ns.length).contains(back))
            XCTAssertEqual(map.renderedPosition(fromSource: back), offset, "rendered offset \(offset)")
            // Each shown character is the source character it maps to, but a
            // tab (a pipe and its padding) or a row's line break (which carries
            // the trailing pipe before it) maps to the end of the cell before it.
            if offset < rendered.length, ![0x09, 0x0A].contains(rendered.character(at: offset)) {
                XCTAssertEqual(rendered.character(at: offset), ns.character(at: back), "rendered offset \(offset)")
            }
        }

        // Source → rendered is monotonic and in bounds.
        var previous = 0
        for offset in 0...ns.length {
            let position = map.renderedPosition(fromSource: offset)
            XCTAssertGreaterThanOrEqual(position, previous)
            XCTAssertLessThanOrEqual(position, rendered.length)
            previous = position
        }

        // Every offset of the delimiter line clamps to the first row's start.
        let delimiter = ns.range(of: "|:---|---:|:-:|")
        let firstRow = map.renderedPosition(fromSource: ns.range(of: "| Apple").location)
        XCTAssertEqual(rendered.character(at: firstRow), 0x09)
        XCTAssertEqual(rendered.character(at: firstRow - 1), 0x0A)
        for offset in delimiter.location...NSMaxRange(delimiter) {
            XCTAssertEqual(map.renderedPosition(fromSource: offset), firstRow, "delimiter offset \(offset)")
        }
    }

    /// Plain typing and deleting inside a grid cell, mapped as the editor maps
    /// a Render edit when the table is not the raw editing block.
    func testRenderEditsInsideGridCellsRoundTrip() {
        let source = "| Fruit | Qty |\n|---|---|\n| Apple |  |\n"
        func edited(insert text: String, atRendered location: Int) -> String {
            let result = render(source)
            let sourceLocation = result.positionMap.sourcePosition(fromRendered: location)
            return (source as NSString).replacingCharacters(in: NSRange(location: sourceLocation, length: 0), with: text)
        }
        let result = render(source)
        let rendered = result.attributedString.string as NSString
        XCTAssertEqual(rendered as String, "\tFruit\tQty\n\tApple\t\n")
        let apple = rendered.range(of: "Apple")

        XCTAssertEqual(edited(insert: "Z", atRendered: apple.location), "| Fruit | Qty |\n|---|---|\n| ZApple |  |\n")
        XCTAssertEqual(edited(insert: "Z", atRendered: NSMaxRange(apple)), "| Fruit | Qty |\n|---|---|\n| AppleZ |  |\n")
        XCTAssertEqual(edited(insert: "Z", atRendered: apple.location + 2), "| Fruit | Qty |\n|---|---|\n| ApZple |  |\n")
        // The empty cell: its tab ends the line.
        XCTAssertEqual(edited(insert: "9", atRendered: NSMaxRange(apple) + 1), "| Fruit | Qty |\n|---|---|\n| Apple |  9|\n")
        // The header's first cell, at its start.
        XCTAssertEqual(edited(insert: "Z", atRendered: 1), "| ZFruit | Qty |\n|---|---|\n| Apple |  |\n")

        // Deleting one character of a cell deletes exactly that source character.
        let deleted = result.positionMap.sourceRange(fromRendered: NSRange(location: apple.location + 1, length: 1))
        XCTAssertEqual((source as NSString).substring(with: deleted), "p")
        let afterDelete = (source as NSString).replacingCharacters(in: deleted, with: "")
        XCTAssertEqual(render(afterDelete).attributedString.string, "\tFruit\tQty\n\tAple\t\n")

        // The edited source renders as the edited grid.
        XCTAssertEqual(render(edited(insert: "Z", atRendered: NSMaxRange(apple))).attributedString.string,
                       "\tFruit\tQty\n\tAppleZ\t\n")
    }

    // MARK: - Unchanged paths

    // MARK: - Escaped pipes in code, indentation

    func testEscapedPipeInsideCodeSpanRendersAsCodeShowingThePipe() {
        for source in ["| `a \\| b` | c |\n|---|---|\n| x | y |",
                       "| p | `a \\| b` and `c` |\n|---|---|\n| x | y |"] {
            let result = render(source)
            let text = result.attributedString.string as NSString
            XCTAssertFalse(text.contains("`"), "no literal backticks: \(text)")
            let code = text.range(of: "a | b")
            XCTAssertNotEqual(code.location, NSNotFound, "\(text)")
            XCTAssertNotNil(result.attributedString.attribute(.backgroundColor, at: code.location + 2, effectiveRange: nil),
                            "the pipe is part of the code span")
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: code.location + 2),
                           (source as NSString).range(of: "\\|").location + 1)
        }
        XCTAssertTrue(render("| p | `a \\| b` and `c` |\n|---|---|").attributedString.string.hasSuffix("a | b and c"))
    }

    func testIndentedTablesUseTheFallbackDisplayAndKeepTheirIndent() {
        for source in ["- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |", "  | a | b |\n  |---|---|\n  | 1 | 2 |"] {
            let result = render(source)
            let table = try! XCTUnwrap(result.tableLayouts.first, source)
            XCTAssertFalse(table.isGrid, source)
            XCTAssertFalse(string(result, table.headerRange).contains("\t"), source)
        }
        XCTAssertTrue(render("| a | b |\n|---|---|\n| 1 | 2 |").tableLayouts[0].isGrid, "an unindented table is still a grid")
    }

    func testTableLayoutReportsItsSourceRange() {
        let source = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter"
        XCTAssertEqual(render(source).tableLayouts.first?.sourceRange, (source as NSString).range(of: "| a | b |\n|---|---|\n| 1 | 2 |"))
        let headerOnly = "| a | b |\n|---|---|"
        XCTAssertEqual(render(headerOnly).tableLayouts.first?.sourceRange, NSRange(location: 0, length: headerOnly.utf16.count))
    }

    func testPublicStripperKeepsItsOriginalTableDisplay() {
        let source = "| a | b |\n|---|---|\n| c | d |"
        let tokens = HighlightTokenizer().tokens(in: source)
        XCTAssertEqual(SyntaxStripper().strip(markdown: source, tokens: tokens).cleanedText, "a | b\n\nc | d")
    }

    func testHighlightStylingIsUnchanged() {
        let source = "| a | b |\n|---|---|\n| c | d |"
        let storage = NSMutableAttributedString(string: source)
        HighlightStyler().apply(HighlightTokenizer().tokens(in: source), to: storage)
        let color = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(color, NSColor.tertiaryLabelColor, "Highlight mode still dims pipes")
    }
}
