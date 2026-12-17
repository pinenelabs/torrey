//
//  WrappedTableRenderTests.swift
//  TorreyTests
//
//  Render mode's wrapped tables: a table too wide for the available width
//  renders as one placeholder character whose line reserves the table's
//  wrapped-grid rectangle, with every source offset mapping sensibly.
//

import CoreText
import XCTest
@testable import Torrey

final class WrappedTableRenderTests: XCTestCase {

    private var renderer: MarkdownRenderer!

    static let week = """
    | Day | Morning | Midday | Afternoon | Evening | Night | Notes |
    |-----|---------|--------|-----------|---------|-------|-------|
    | Monday | Run | Emails | Writing | Dinner with friends | Read | Busy start |
    | Tuesday | Swim | Meetings | Code review | Cook | Film | — |
    | Wednesday | Rest | Lunch out | Planning | Walk | Early night | Halfway |
    """

    override func setUp() {
        super.setUp()
        renderer = MarkdownRenderer()
        renderer.availableTableWidth = 380
    }

    private func render(_ source: String, editingBlockRange: NSRange? = nil) -> MarkdownRenderer.RenderResult {
        renderer.render(source, editingBlockRange: editingBlockRange)
    }

    func testFullRenderComparisonKeepsStableResolverContract() throws {
        renderer.linkResolver = { _ in MarkdownResolvedLink(url: URL(string: "doc://topic")!) }
        let source = "A paragraph\n\nAnother paragraph\n\n[topic](topic)"
        let (state, result) = RenderPresentation.rendering(source, rawBlock: nil, blockImages: false,
                                                           renderer: renderer, stableLinkResolver: true)
        XCTAssertTrue(state.isAuthoritative)
        XCTAssertNil(state.difference(fromFullRenderBy: renderer, display: result.attributedString))
        XCTAssertFalse(RenderPresentation.rendering(source, rawBlock: nil, blockImages: false,
                                                     renderer: renderer).presentation.isAuthoritative)
    }

    func testSpliceMovesWrappedCellTargetsAndDeclinesExpansion() throws {
        let source = "A paragraph\n\n" + Self.week + "\n\nLast paragraph"
        renderer.recognizesFootnotes = true
        renderer.frontmatterPresentation = .collapsed
        let initial = render(source)
        XCTAssertTrue(try XCTUnwrap(initial.tableLayouts.first).isWrapped)
        var state = RenderPresentation(source: source, result: initial, rawBlock: nil, blockImages: false, renderer: renderer)
        let display = NSMutableAttributedString(attributedString: initial.attributedString)
        let insertion = NSRange(location: 1, length: 0)
        let changed = source.replacingUTF16Range(insertion, with: " longer")
        let splice = try state.edit(insertion, replacement: " longer", newSource: changed, rawBlock: nil, renderer: renderer)
        for edit in splice.storageEdits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
        XCTAssertNil(state.difference(fromFullRenderBy: renderer, display: display))
        renderer.expandedTableRanges = [(changed as NSString).range(of: "Monday")]
        XCTAssertThrowsError(try state.setRawBlock(nil, renderer: renderer))
        renderer.expandedTableRanges = []
        renderer.availableTableWidth = 900
        XCTAssertThrowsError(try state.setRawBlock(nil, renderer: renderer))
    }

    private func paragraphStyle(at location: Int, in result: MarkdownRenderer.RenderResult) -> NSParagraphStyle? {
        result.attributedString.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    /// The sum of every column's min-content width plus padding: the
    /// narrowest width whole words fit (state 2's lower bound).
    private func minimumContentWidth(_ wrapped: WrappedTableLayout, availableWidth: CGFloat) -> CGFloat {
        let cap = WrappedTableLayout.minimumContentCap(availableWidth: availableWidth, cellPadding: wrapped.cellPadding,
                                                       baseFontSize: renderer.baseFontSize)
        return (0..<wrapped.columnWidths.count).reduce(0) { total, column in
            let widest = wrapped.cells.filter { $0.column == column }.map { WrappedTableLayout.widestWord(in: $0.text) }.max() ?? 0
            return total + max(1, min(cap, widest)) + 2 * wrapped.cellPadding
        }
    }

    /// Asserts no line of any cell ends inside a white-space-delimited token,
    /// except in a cell with a token wider than its column.
    private func assertNoMidWordBreaks(_ wrapped: WrappedTableLayout, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        for cell in wrapped.cells {
            let text = cell.text.string as NSString
            let content = cell.frame.width - 2 * wrapped.cellPadding
            guard WrappedTableLayout.widestWord(in: cell.text) <= content + 0.01 else { continue }
            for laid in cell.lines.dropLast() {
                let end = NSMaxRange(laid.range)
                XCTAssertTrue(end > 0 && WrappedTableLayout.isBreakingSpace(text.character(at: end - 1)),
                              "\(message): \"\(text)\" breaks inside a word at \(end)", file: file, line: line)
            }
        }
    }

    // MARK: - Representation

    func testOverflowingTableRendersAsOnePlaceholderLine() throws {
        let source = "Intro\n\n" + Self.week + "\n\nAfter"
        let result = render(source)
        XCTAssertEqual(result.attributedString.string, "Intro\n\n\u{FFFC}\n\nAfter")
        let table = try XCTUnwrap(result.tableLayouts.first)
        XCTAssertFalse(table.isGrid)
        XCTAssertTrue(table.isWrapped)
        let wrapped = try XCTUnwrap(table.wrapped)
        XCTAssertEqual(table.fullRange, NSRange(location: 7, length: 1))
        XCTAssertEqual(table.headerRange, table.fullRange)
        XCTAssertTrue(table.rowRanges.isEmpty)
        XCTAssertEqual(table.sourceRange, (source as NSString).range(of: Self.week))
        XCTAssertEqual(wrapped.visibleWidth, 380, accuracy: 0.01, "the table is shown at the available width")
        XCTAssertGreaterThanOrEqual(wrapped.size.width, 380 - 0.01)
        XCTAssertEqual(table.tableWidth, wrapped.visibleWidth)
        XCTAssertEqual(wrapped.columnWidths.reduce(0, +), wrapped.size.width, accuracy: 0.01)
        XCTAssertEqual(wrapped.rowHeights.count, 4)
        XCTAssertEqual(wrapped.cells.count, 4 * 7)
        let style = try XCTUnwrap(paragraphStyle(at: 7, in: result))
        XCTAssertEqual(style.minimumLineHeight, wrapped.size.height)
        XCTAssertEqual(style.maximumLineHeight, wrapped.size.height)
        XCTAssertEqual(style.paragraphSpacingBefore, MarkdownRenderer.tableMarginRatio * renderer.baseFontSize)
        XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: 7, effectiveRange: nil) as? NSColor, .clear)
        XCTAssertNotEqual(paragraphStyle(at: 0, in: result)?.minimumLineHeight, wrapped.size.height,
                          "the paragraph before keeps its own style")
    }

    func testCellTextIsStyledAsRenderShowsIt() throws {
        let source = "| **Bold** | `code` | [link](https://e.com) | a \\| b | ~~gone~~ | x | y |\n|---|---|---|---|---|---|---|\n| one | two | three | four | five | six | a much longer cell that has to wrap |"
        renderer.availableTableWidth = 300
        let wrapped = try XCTUnwrap(render(source).tableLayouts.first?.wrapped)
        let header = wrapped.cells.filter { $0.row == 0 }
        XCTAssertEqual(header.map(\.text.string), ["Bold", "code", "link", "a | b", "gone", "x", "y"])
        XCTAssertNotNil(header[1].text.attribute(.backgroundColor, at: 0, effectiveRange: nil), "code keeps its background")
        XCTAssertNotNil(header[2].text.attribute(.underlineStyle, at: 0, effectiveRange: nil), "links keep their underline")
        XCTAssertNotNil(header[4].text.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))
        let font = header[5].text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let weight = (font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        XCTAssertGreaterThan(weight ?? 0, 0, "the header is semibold")
        XCTAssertNil(header[0].text.attribute(.paragraphStyle, at: 0, effectiveRange: nil))
        // Source ranges are the trimmed cell contents.
        let ns = source as NSString
        XCTAssertEqual(ns.substring(with: header[0].sourceRange), "**Bold**")
        XCTAssertEqual(ns.substring(with: wrapped.cells[wrapped.cells.count - 1].sourceRange), "a much longer cell that has to wrap")
    }

    func testRowHeightsGrowWithWrapping() throws {
        renderer.availableTableWidth = 300
        let scrollable = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        let minimum = minimumContentWidth(scrollable, availableWidth: 300)
        renderer.availableTableWidth = minimum + 200
        let wide = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        renderer.availableTableWidth = minimum + 5
        let narrow = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        XCTAssertFalse(wide.isScrollable)
        XCTAssertFalse(narrow.isScrollable)
        XCTAssertGreaterThan(narrow.size.height, wide.size.height)
        XCTAssertTrue(narrow.cells.contains { $0.lines.count > 1 }, "some cell wraps")
        for cell in narrow.cells {
            XCTAssertEqual(cell.frame.height, narrow.rowHeights[cell.row], accuracy: 0.001)
            for line in cell.lines {
                XCTAssertGreaterThanOrEqual(line.origin.y - line.ascent, cell.frame.minY + narrow.rowPadding - 0.5)
                XCTAssertLessThanOrEqual(line.origin.y + line.descent, cell.frame.maxY - narrow.rowPadding + 0.5,
                                         "text stays inside its cell")
                XCTAssertGreaterThanOrEqual(line.origin.x, cell.frame.minX + narrow.cellPadding - 0.01)
            }
        }
        // Row height = tallest cell + vertical padding.
        let row = 1
        let tallest = narrow.cells.filter { $0.row == row }.map { cell -> CGFloat in
            guard let first = cell.lines.first, let last = cell.lines.last else { return 0 }
            return (last.origin.y + last.descent) - (first.origin.y - first.ascent)
        }.max() ?? 0
        XCTAssertGreaterThanOrEqual(narrow.rowHeights[row], tallest + 2 * narrow.rowPadding - 1)
    }

    func testAlignmentAndHeaderTint() throws {
        let source = "| Left heading | Centre heading | Right heading |\n|:--|:-:|--:|\n| a | b | c |"
        renderer.availableTableWidth = 200
        let table = try XCTUnwrap(render(source).tableLayouts.first)
        let wrapped = try XCTUnwrap(table.wrapped)
        XCTAssertEqual(wrapped.columnAlignments, [.left, .center, .right])
        XCTAssertNotNil(wrapped.headerTint)
        let body = wrapped.cells.filter { $0.row == 1 }
        let left = try XCTUnwrap(body[0].lines.first).origin.x - body[0].frame.minX
        let centre = try XCTUnwrap(body[1].lines.first).origin.x - body[1].frame.minX
        let right = try XCTUnwrap(body[2].lines.first).origin.x - body[2].frame.minX
        XCTAssertEqual(left, wrapped.cellPadding, accuracy: 0.01)
        XCTAssertGreaterThan(centre, wrapped.cellPadding + 1)
        XCTAssertGreaterThan(right, centre - 1)
        renderer.style = PreviewMarkdownStyle()
        XCTAssertNil(render(source).tableLayouts.first?.wrapped?.headerTint)
    }

    // MARK: - Column distribution

    func testDistributionGivesMinimumsThenSharesByFlexibilityAndNeverShrinks() {
        // Everything fits on one line: share by max-content width.
        XCTAssertEqual(WrappedTableLayout.distribute(available: 200, minimums: [10, 10], maximums: [50, 50]), [100, 100])
        // Minimums fit: the rest goes in proportion to max − min.
        let shared = WrappedTableLayout.distribute(available: 100, minimums: [20, 10], maximums: [20, 210])
        XCTAssertEqual(shared[0], 20, accuracy: 0.001, "a column with no flexibility keeps its minimum")
        XCTAssertEqual(shared[1], 80, accuracy: 0.001)
        let proportional = WrappedTableLayout.distribute(available: 100, minimums: [10, 10], maximums: [70, 190])
        XCTAssertEqual(proportional[0], 10 + 80 * 60 / 240, accuracy: 0.001)
        XCTAssertEqual(proportional.reduce(0, +), 100, accuracy: 0.001)
        // Minimums overflow: every column keeps its minimum (the table scrolls).
        XCTAssertEqual(WrappedTableLayout.distribute(available: 100, minimums: [20, 60, 80], maximums: [20, 60, 90]), [20, 60, 80])
    }

    func testLongWordMinimumIsCapped() throws {
        let url = "https://example.com/a/very/long/path/that/would/otherwise/take/the/whole/table/width/for/itself"
        let source = "| Link | Notes | More |\n|---|---|---|\n| \(url) | short | words here |"
        renderer.availableTableWidth = 500
        let wrapped = try XCTUnwrap(render(source).tableLayouts.first?.wrapped)
        XCTAssertLessThan(wrapped.columnWidths[0], 500 * 0.75, "one long URL does not starve the rest")
        XCTAssertGreaterThan(wrapped.columnWidths[1], 2 * wrapped.cellPadding + 10)
        let urlCell = try XCTUnwrap(wrapped.cells.first { $0.row == 1 && $0.column == 0 })
        XCTAssertGreaterThan(urlCell.lines.count, 1, "the capped URL breaks inside the token")
        let text = urlCell.text.string as NSString
        for laid in urlCell.lines.dropLast() {
            XCTAssertEqual(text.character(at: NSMaxRange(laid.range) - 1), 0x2F, "breaks after a slash: \(text.substring(with: laid.range))")
        }
        XCTAssertEqual(wrapped.size.width, 500, accuracy: 0.01)
        assertNoMidWordBreaks(wrapped, "500")
    }

    func testWholeWordsThatDoNotFitScrollAtMinContentWidth() throws {
        for available: CGFloat in [260, 380] {
            renderer.availableTableWidth = available
            let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
            XCTAssertTrue(wrapped.isScrollable, "\(available)")
            XCTAssertEqual(wrapped.size.width, minimumContentWidth(wrapped, availableWidth: available), accuracy: 0.01)
            XCTAssertGreaterThan(wrapped.size.width, available)
            XCTAssertEqual(wrapped.visibleWidth, available)
            XCTAssertEqual(wrapped.maximumHorizontalOffset, wrapped.size.width - available, accuracy: 0.01)
            let wednesday = try XCTUnwrap(wrapped.cells.first { $0.text.string == "Wednesday" })
            XCTAssertEqual(wednesday.lines.count, 1, "no word breaks inside")
            assertNoMidWordBreaks(wrapped, "\(available)")
        }
    }

    func testStateSelectionAtTheThreeBoundaries() throws {
        let source = Self.week
        renderer.availableTableWidth = nil
        let gridWidth = try XCTUnwrap(render(source).tableLayouts.first?.tableWidth)
        renderer.availableTableWidth = 300
        let minimum = minimumContentWidth(try XCTUnwrap(render(source).tableLayouts.first?.wrapped), availableWidth: 300)
        XCTAssertLessThan(minimum, gridWidth)

        // 1. Every row fits on one line: a live grid.
        renderer.availableTableWidth = gridWidth + MarkdownRenderer.tableWidthSlack
        XCTAssertTrue(try XCTUnwrap(render(source).tableLayouts.first).isGrid)
        // 2. Whole words fit: wrapped, filling the width.
        for available in [gridWidth + MarkdownRenderer.tableWidthSlack - 0.5, minimum + 0.5] {
            renderer.availableTableWidth = available
            let wrapped = try XCTUnwrap(render(source).tableLayouts.first?.wrapped, "\(available)")
            XCTAssertFalse(wrapped.isScrollable, "\(available)")
            XCTAssertEqual(wrapped.size.width, available, accuracy: 0.01)
        }
        // 3. Whole words do not fit: scrollable at min-content width.
        renderer.availableTableWidth = minimum - 1
        let scrolling = try XCTUnwrap(render(source).tableLayouts.first?.wrapped)
        XCTAssertTrue(scrolling.isScrollable)
        XCTAssertEqual(scrolling.size.width, minimumContentWidth(scrolling, availableWidth: minimum - 1), accuracy: 0.01)
    }

    func testNoLineEndsInsideAWordAtAnyWidth() throws {
        let tables = [Self.week,
                      "| A heading with several words | Short | Another fairly long heading here |\n|---|---|---|\n| some body text that will wrap across lines | x | **bold words** and `code span` and [a link](https://e.com) |"]
        for source in tables {
            for available: CGFloat in [200, 300, 380, 460, 520, 560, 600, 640, 700, 800] {
                renderer.availableTableWidth = available
                guard let wrapped = render(source).tableLayouts.first?.wrapped else { continue }
                assertNoMidWordBreaks(wrapped, "width \(available)")
            }
        }
        // A smaller font, as in a 13pt window.
        renderer.baseFontSize = 13
        for available: CGFloat in [440, 480, 520] {
            renderer.availableTableWidth = available
            guard let wrapped = render(Self.week).tableLayouts.first?.wrapped else { continue }
            assertNoMidWordBreaks(wrapped, "13pt width \(available)")
        }
    }

    func testCJKTextBreaksBetweenCharactersAndLatinWordsStayWhole() throws {
        let source = "| 日本語の見出しはスペースなしで続きます | English heading | 混合 mixedLatinWord と日本語のテキスト |\n|---|---|---|\n| 東京都渋谷区神南一丁目二番三号のビル | words here | その他の説明文がここに入ります |"
        renderer.availableTableWidth = 420
        let wrapped = try XCTUnwrap(render(source).tableLayouts.first?.wrapped)
        XCTAssertFalse(wrapped.isScrollable, "CJK cells wrap between characters instead of forcing a scroll")
        XCTAssertEqual(wrapped.size.width, 420, accuracy: 0.01)
        let header = try XCTUnwrap(wrapped.cells.first { $0.row == 0 && $0.column == 0 })
        XCTAssertGreaterThan(header.lines.count, 1)
        // The mixed cell never breaks inside the Latin word.
        let mixed = try XCTUnwrap(wrapped.cells.first { $0.row == 0 && $0.column == 2 })
        let text = mixed.text.string as NSString
        let word = text.range(of: "mixedLatinWord")
        for laid in mixed.lines.dropLast() {
            let end = NSMaxRange(laid.range)
            XCTAssertFalse(end > word.location && end < NSMaxRange(word), "breaks inside mixedLatinWord")
        }
        // Units: CJK characters split, the Latin word and URLs do not.
        let units = WrappedTableLayout.unbreakableUnits(in: "混合 mixedLatinWord と日本 https://a.b/c" as NSString)
        let strings = units.map { ("混合 mixedLatinWord と日本 https://a.b/c" as NSString).substring(with: $0) }
        XCTAssertTrue(strings.contains("mixedLatinWord"), "\(strings)")
        XCTAssertTrue(strings.contains("https://a.b/c"), "\(strings)")
        XCTAssertFalse(strings.contains("混合"), "ideographs break between characters: \(strings)")
        // A Latin-only table never consults the tokenizer and keeps whitespace units.
        XCTAssertEqual(WrappedTableLayout.unbreakableUnits(in: "a-b c/d" as NSString).count, 2)
    }

    func testOverLongTokenBreakingIsNearLinear() throws {
        for repeats in [700, 2700, 11_000] {
            let token = String(repeating: "ab/", count: repeats)
            let source = "| Path | x |\n|---|---|\n| \(token) | y |"
            renderer.availableTableWidth = 400
            let start = ContinuousClock.now
            let wrapped = try XCTUnwrap(render(source).tableLayouts.first?.wrapped)
            let elapsed = ContinuousClock.now - start
            let cell = try XCTUnwrap(wrapped.cells.first { $0.row == 1 && $0.column == 0 })
            let text = cell.text.string as NSString
            for laid in cell.lines.dropLast() { XCTAssertEqual(text.character(at: NSMaxRange(laid.range) - 1), 0x2F) }
            XCTAssertEqual(cell.lines.reduce(0) { $0 + $1.range.length }, text.length, "every character is on a line")
            // Quadratic breaking took ~0.16 s at 8k characters and would take seconds at 33k.
            XCTAssertLessThan(elapsed, .milliseconds(repeats > 5000 ? 800 : 300), "\(repeats * 3) characters: \(elapsed)")
        }
    }

    func testWrappedCellsUseTheTighterPadding() throws {
        let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        XCTAssertEqual(wrapped.cellPadding, MarkdownRenderer.wrappedTableCellPaddingRatio * renderer.baseFontSize)
        XCTAssertLessThan(MarkdownRenderer.wrappedTableCellPaddingRatio, MarkdownRenderer.tableCellPaddingRatio)
    }

    func testDrawingAtAnOffsetClipsToTheVisibleWidth() throws {
        renderer.availableTableWidth = 300
        let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        XCTAssertTrue(wrapped.isScrollable)
        let width = Int(ceil(wrapped.size.width)) + 40, height = Int(ceil(wrapped.size.height))
        func opaqueColumns(offset: CGFloat) throws -> (inside: Int, outside: Int) {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
            wrapped.draw(in: context, at: .zero, hairlineWidth: 1, ruleColor: NSColor.black.cgColor,
                         horizontalOffset: offset, edgeFadeColor: NSColor.white.cgColor)
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var inside = 0, outside = 0
            for y in 0..<height { for x in 0..<width where data[y * context.bytesPerRow + x * 4 + 3] > 0 {
                if x <= 301 { inside += 1 } else { outside += 1 }
            } }
            return (inside, outside)
        }
        let scrolled = try opaqueColumns(offset: 10_000)  // clamped to the maximum
        XCTAssertGreaterThan(scrolled.inside, 100)
        XCTAssertEqual(scrolled.outside, 0, "nothing is drawn past the visible width")
    }

    // MARK: - Width changes

    func testRelayoutWhenWidthChangesAndFlipsAtTheBoundary() throws {
        let source = "| Alpha | Beta |\n|---|---|\n| 1 | 2 |"
        renderer.availableTableWidth = nil
        let gridWidth = try XCTUnwrap(render(source).tableLayouts.first?.tableWidth)

        renderer.availableTableWidth = gridWidth + MarkdownRenderer.tableWidthSlack
        let grid = try XCTUnwrap(render(source).tableLayouts.first)
        XCTAssertTrue(grid.isGrid)
        XCTAssertFalse(grid.isWrapped)

        let narrow = gridWidth + MarkdownRenderer.tableWidthSlack - 0.5
        renderer.availableTableWidth = narrow
        let wrapped = try XCTUnwrap(render(source).tableLayouts.first)
        XCTAssertTrue(wrapped.isWrapped)
        XCTAssertEqual(wrapped.requiredWidth, gridWidth, "a wrapped table still says what a grid needs")
        XCTAssertEqual(wrapped.wrapped?.availableWidth, narrow)
        XCTAssertFalse(wrapped.changesLayout(atAvailableWidth: narrow))
        XCTAssertTrue(wrapped.changesLayout(atAvailableWidth: narrow - 10), "any other width relays it out")
        XCTAssertTrue(wrapped.changesLayout(atAvailableWidth: gridWidth + MarkdownRenderer.tableWidthSlack), "flips to a grid")
        XCTAssertTrue(wrapped.changesLayout(atAvailableWidth: nil))
        XCTAssertTrue(grid.changesLayout(atAvailableWidth: narrow), "and back to wrapped")

        renderer.availableTableWidth = narrow - 10
        XCTAssertEqual(try XCTUnwrap(render(source).tableLayouts.first?.wrapped).size.width, narrow - 10, accuracy: 0.01)
    }

    func testNoWidthMeansNoPlaceholders() {
        renderer.availableTableWidth = nil
        let result = render(Self.week)
        XCTAssertTrue(result.tableLayouts[0].isGrid)
        XCTAssertFalse(result.attributedString.string.contains("\u{FFFC}"))
    }

    func testTablesThatFitAndNonEligibleTablesAreUnchanged() {
        let source = "| a |\n|---|\n| 1 |\n\n" + Self.week + "\n\n  | x | y |\n  |---|---|\n  | a much longer indented cell here | 2 |"
        let result = render(source)
        XCTAssertEqual(result.tableLayouts.map(\.isGrid), [true, false, false])
        XCTAssertEqual(result.tableLayouts.map(\.isWrapped), [false, true, false])
        XCTAssertTrue(result.attributedString.string.hasSuffix("a much longer indented cell here | 2"),
                      result.attributedString.string)
    }

    func testListsModeAndHighlightProduceNoPlaceholders() {
        renderer.laysOutTableGrids = false
        let result = render(Self.week)
        XCTAssertFalse(result.attributedString.string.contains("\u{FFFC}"))
        XCTAssertFalse(result.tableLayouts[0].isWrapped)
    }

    // MARK: - Mapping

    private func assertMapping(_ source: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let result = render(source)
        let ns = source as NSString
        let rendered = result.attributedString.string as NSString
        let map = result.positionMap
        for table in result.tableLayouts where table.isWrapped {
            let placeholder = table.fullRange.location
            XCTAssertEqual(rendered.character(at: placeholder), 0xFFFC, file: file, line: line)
            for offset in table.sourceRange.location..<NSMaxRange(table.sourceRange) {
                XCTAssertEqual(map.renderedPosition(fromSource: offset), placeholder, "source \(offset)", file: file, line: line)
            }
            XCTAssertEqual(map.renderedPosition(fromSource: NSMaxRange(table.sourceRange)), placeholder + 1, file: file, line: line)
            XCTAssertEqual(map.sourcePosition(fromRendered: placeholder), table.sourceRange.location, file: file, line: line)
            XCTAssertEqual(map.sourcePosition(fromRendered: placeholder, upstream: true), table.sourceRange.location, file: file, line: line)
            XCTAssertEqual(map.sourcePosition(fromRendered: placeholder + 1), NSMaxRange(table.sourceRange), file: file, line: line)
            XCTAssertEqual(map.sourceRange(fromRendered: table.fullRange), table.sourceRange, "selecting the placeholder is the table",
                           file: file, line: line)
            // Placeholder on its own line.
            XCTAssertTrue(placeholder == 0 || rendered.character(at: placeholder - 1) == 0x0A, file: file, line: line)
            XCTAssertTrue(placeholder + 1 == rendered.length || rendered.character(at: placeholder + 1) == 0x0A, file: file, line: line)
        }
        var previous = 0
        for offset in 0...ns.length {
            let position = map.renderedPosition(fromSource: offset)
            XCTAssertGreaterThanOrEqual(position, previous, file: file, line: line)
            XCTAssertLessThanOrEqual(position, rendered.length, file: file, line: line)
            previous = position
        }
        for offset in 0...rendered.length {
            XCTAssertEqual(map.renderedPosition(fromSource: map.sourcePosition(fromRendered: offset)), offset, "rendered \(offset)",
                           file: file, line: line)
        }
    }

    func testMappingAroundThePlaceholder() throws {
        try assertMapping("Before\n\n" + Self.week + "\n\nAfter")
        try assertMapping(Self.week)
        try assertMapping(Self.week + "\n")
        try assertMapping("Top\n\n" + Self.week)
        try assertMapping("Top\n\n" + Self.week + "\n")
        try assertMapping("A paragraph\n" + Self.week + "\n\nEnd")
        try assertMapping(Self.week + "\n\nMiddle *text*\n\n" + Self.week + "\n\n| a |\n|---|\n| 1 |")
        let two = render(Self.week + "\n\nMiddle\n\n" + Self.week)
        XCTAssertEqual(two.attributedString.string, "\u{FFFC}\n\nMiddle\n\n\u{FFFC}")
        XCTAssertEqual(two.tableLayouts.map(\.isWrapped), [true, true])
    }

    func testParagraphDirectlyBeforeKeepsItsLineBreak() {
        let result = render("A paragraph\n" + Self.week + "\n\nEnd")
        XCTAssertTrue(result.attributedString.string.hasPrefix("A paragraph\n\u{FFFC}"), result.attributedString.string)
    }

    // MARK: - Expansion

    func testExpandedTableRendersPipeTextAndEditsRoundTrip() throws {
        let source = "Intro\n\n" + Self.week + "\n\nAfter"
        let ns = source as NSString
        let tableRange = ns.range(of: Self.week)
        for expansion in [NSRange(location: tableRange.location, length: 0), NSRange(location: NSMaxRange(tableRange), length: 0),
                          NSRange(location: tableRange.location + 20, length: 5), tableRange] {
            renderer.expandedTableRanges = [expansion]
            let result = render(source)
            let table = try XCTUnwrap(result.tableLayouts.first)
            XCTAssertFalse(table.isWrapped, "\(expansion)")
            XCTAssertFalse(table.isGrid)
            XCTAssertTrue(result.attributedString.string.contains("Monday | Run | Emails"), result.attributedString.string)
        }
        // A caret in the paragraph before, and a block ending where the table starts, do not reach it.
        renderer.expandedTableRanges = [NSRange(location: 2, length: 0), NSRange(location: 0, length: tableRange.location)]
        XCTAssertTrue(try XCTUnwrap(render(source).tableLayouts.first).isWrapped)

        // Typing into an expanded cell edits that cell.
        renderer.expandedTableRanges = [tableRange]
        let result = render(source)
        let rendered = result.attributedString.string as NSString
        let swim = rendered.range(of: "Swim")
        let sourceLocation = result.positionMap.sourcePosition(fromRendered: NSMaxRange(swim))
        let edited = ns.replacingCharacters(in: NSRange(location: sourceLocation, length: 0), with: "ming")
        XCTAssertTrue(edited.contains("| Swimming |"))
        let deleted = result.positionMap.sourceRange(fromRendered: NSRange(location: swim.location, length: 1))
        XCTAssertEqual(ns.substring(with: deleted), "S")
    }

    func testRawEditingBlockIsUnaffected() throws {
        let source = "Intro\n\n" + Self.week + "\n\nAfter"
        let caret = (source as NSString).range(of: "| Day").location + 2
        let block = try XCTUnwrap(MarkdownBlock.editingBlock(in: source, at: caret))
        let result = render(source, editingBlockRange: block)
        XCTAssertTrue(result.attributedString.string.contains(Self.week))
        XCTAssertFalse(try XCTUnwrap(result.tableLayouts.first).isWrapped)
        XCTAssertNil(result.tableLayouts.first?.requiredWidth)
    }

    func testAccessibilityDescriptionListsRowsAndCells() throws {
        let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        let text = wrapped.accessibilityDescription
        XCTAssertTrue(text.hasPrefix("Table, 4 rows, 7 columns"), text)
        XCTAssertTrue(text.contains("Header: Day, Morning, Midday"), text)
        XCTAssertTrue(text.contains("Row 3: Wednesday, Rest, Lunch out"), text)
    }

    func testHitTestingFindsTheCell() throws {
        renderer.availableTableWidth = 900
        let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        let cell = wrapped.cells[9]
        XCTAssertEqual(wrapped.cell(at: CGPoint(x: cell.frame.midX, y: cell.frame.midY))?.text.string, cell.text.string)
        XCTAssertNil(wrapped.cell(at: CGPoint(x: -1, y: 1)))
    }

    func testDrawingProducesPixelsInBothAppearances() throws {
        let wrapped = try XCTUnwrap(render(Self.week).tableLayouts.first?.wrapped)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let width = Int(ceil(wrapped.size.width)), height = Int(ceil(wrapped.size.height))
            let space = CGColorSpaceCreateDeviceRGB()
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            // y-down, as a flipped view's context.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                wrapped.draw(in: context, at: .zero, hairlineWidth: 1, ruleColor: NSColor.separatorColor.cgColor)
            }
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var opaque = 0
            for index in stride(from: 3, to: context.bytesPerRow * height, by: 4) where data[index] > 200 { opaque += 1 }
            XCTAssertGreaterThan(opaque, 200, "\(name.rawValue) draws text")
        }
    }
}
