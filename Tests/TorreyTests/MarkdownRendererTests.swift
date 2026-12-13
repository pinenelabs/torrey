//
//  MarkdownRendererTests.swift
//  TorreyTests
//
//  Regression tests for Render-mode decoration output — blockquote bars
//  (per-depth, source-merged) and editing-block behavior.
//

import XCTest
@testable import Torrey
@testable import TorreySyntax

final class MarkdownRendererTests: XCTestCase {

    var renderer: MarkdownRenderer!

    override func setUp() {
        super.setUp()
        renderer = MarkdownRenderer()
    }

    override func tearDown() {
        renderer = nil
        super.tearDown()
    }

    func testListSyntaxRevealUsesEachSourceLine() throws {
        let source = "- **Alpha**\n  7) _Nested_\n    first continuation\n    **second continuation**\n- [ ] **Task**\n+\t**Tabbed**\n"
        let sourceText = source as NSString
        let lines = ["- **Alpha**\n", "  7) _Nested_\n", "    **second continuation**\n", "- [ ] **Task**\n", "+\t**Tabbed**\n"]
        for line in lines {
            let expected = sourceText.range(of: line)
            let caret = NSMaxRange(expected) - 1
            let active = try XCTUnwrap(MarkdownBlock.editingBlock(in: source, at: caret, scope: .line))
            XCTAssertEqual(active, expected, line)

            let rendered = renderer.render(source, editingBlockRange: active)
            let display = rendered.attributedString.string
            XCTAssertTrue(display.contains(line), display)
            for other in lines where other != line {
                XCTAssertFalse(display.contains(other), other)
            }
            if line.contains("second continuation") {
                XCTAssertTrue(display.contains("\n" + line), "The line before the active continuation must not flow into it")
            }
            let displayCaret = rendered.positionMap.renderedPosition(fromSource: caret)
            XCTAssertEqual(rendered.positionMap.sourcePosition(fromRendered: displayCaret), caret, line)
            XCTAssertEqual(rendered.taskItems.count, line.contains("Task") ? 0 : 1, line)
        }
        XCTAssertNil(MarkdownBlock.editingBlock(in: source, at: sourceText.length, scope: .line))
    }

    func testProseSyntaxRevealUsesOnlyTheActiveLineWithOrWithoutFlow() throws {
        let source = "line 1\nline 2\n**line** 3"
        let sourceText = source as NSString
        for flow in [false, true] {
            renderer.flowParagraphs = flow
            for (index, line) in ["line 1\n", "line 2\n", "**line** 3"].enumerated() {
                let lineRange = sourceText.range(of: line)
                let caret = lineRange.location + 3
                let active = try XCTUnwrap(MarkdownBlock.editingBlock(in: source, at: caret, scope: .line))
                XCTAssertEqual(active, lineRange)
                let result = renderer.render(source, editingBlockRange: active)
                XCTAssertEqual(result.attributedString.string.contains("**"), index == 2)
                XCTAssertTrue(result.attributedString.string.contains(line))
                let displayCaret = result.positionMap.renderedPosition(fromSource: caret)
                XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: displayCaret), caret)
            }
        }
    }

    func testQuoteSyntaxRevealUsesOnlyTheActiveLine() throws {
        let source = "> **First**\n> _Second_\n> `Third`"
        let activeLine = "> _Second_\n"
        let expected = (source as NSString).range(of: activeLine)
        let active = try XCTUnwrap(MarkdownBlock.editingBlock(in: source, at: expected.location + 4, scope: .line))
        XCTAssertEqual(active, expected)
        let result = renderer.render(source, editingBlockRange: active)
        XCTAssertEqual(result.attributedString.string, "First\n> _Second_\nThird")
        XCTAssertEqual(result.blockquoteBars.count, 2)
    }

    func testTableEditingScopeRequiresADelimiter() {
        let first = "line 1 | text\n"
        let prose = first + "**line** 2 | text"
        XCTAssertEqual(MarkdownBlock.editingBlock(in: prose, at: 2, scope: .line),
                       NSRange(location: 0, length: first.utf16.count))
        let table = "| A | B |\n| --- | --- |\n| x | y |"
        XCTAssertEqual(MarkdownBlock.editingBlock(in: table, at: 2, scope: .line),
                       NSRange(location: 0, length: table.utf16.count))
    }

    // MARK: - Helpers

    /// Range of `substring` in the rendered (stripped) text.
    private func renderedRange(of substring: String, in result: MarkdownRenderer.RenderResult) -> NSRange {
        (result.attributedString.string as NSString).range(of: substring)
    }

    /// Verifies PositionMap round-trip integrity: locates `substring` in the
    /// rendered text, maps its range back to source via `sourceRange(fromRendered:)`,
    /// and checks the source text at that range is exactly `substring`. A
    /// mismatch means the map has drifted from the actual transformation
    /// (soft-break join, hard-break strip, blockquote join, etc.) — a bug
    /// that would corrupt Render-mode inline editing.
    private func assertPositionMapRoundTrips(
        source: String,
        substring: String,
        in result: MarkdownRenderer.RenderResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let renderedR = renderedRange(of: substring, in: result)
        guard renderedR.location != NSNotFound else {
            XCTFail("'\(substring)' not found in rendered text: \(result.attributedString.string)", file: file, line: line)
            return
        }
        let mapped = result.positionMap.sourceRange(fromRendered: renderedR)
        let nsSource = source as NSString
        guard mapped.location >= 0, mapped.location + mapped.length <= nsSource.length else {
            XCTFail("Mapped source range \(mapped) out of bounds for source of length \(nsSource.length)", file: file, line: line)
            return
        }
        XCTAssertEqual(nsSource.substring(with: mapped), substring,
                       "PositionMap round-trip mismatch for '\(substring)'", file: file, line: line)
    }

    // MARK: - Nested tokens

    /// The tokenizer fences "```a`b" although CommonMark does not, so the task
    /// inside is a token. Moved by the whole fence's change, it once landed on
    /// the line before ("1. z") and got no checkbox.
    /// A backtick fence's info string holds no backtick, so `"```a`b"` opens
    /// no block: the task after it is a task, and the last line opens an
    /// empty unclosed block, which shows nothing.
    func testTaskAfterBacktickInfoStringKeepsItsCheckbox() throws {
        let source = "1) z\n```a`b\n- [ ] t\n```"
        let result = renderer.render(source)
        XCTAssertEqual(HighlightTokenizer().tokens(in: source).codeBlockRanges, [(source as NSString).range(of: "```", options: .backwards)])
        let item = try XCTUnwrap(result.taskItems.first, "the task gets a checkbox")
        XCTAssertEqual(result.taskItems.count, 1)
        XCTAssertEqual(item.originalRange, (source as NSString).range(of: "- [ ] "))
        let rendered = result.attributedString.string as NSString
        XCTAssertEqual(rendered.character(at: item.checkboxRange.location), 0xFFFC, "the checkbox is the attachment")
        XCTAssertEqual(rendered.substring(from: NSMaxRange(item.checkboxRange)), "t\n")
    }

    // MARK: - Blockquote bars: basic

    func testSingleQuoteProducesOneLevelOneBar() {
        let result = renderer.render("> Solitary quote")
        XCTAssertEqual(result.blockquoteBars.count, 1)
        XCTAssertEqual(result.blockquoteBars.first?.nestingLevel, 1)
    }

    func testQuoteBarStripsMarkers() {
        let result = renderer.render("> Solitary quote")
        XCTAssertFalse(result.attributedString.string.contains(">"),
                       "Quote markers should be stripped outside the editing block")
    }

    // MARK: - Blockquote bars: connectivity

    func testBlankQuoteLineKeepsBarConnected() {
        // A bare `>` continuation line must not split the bar — this is
        // indistinguishable from two separate quotes in rendered coordinates,
        // which is why merging happens in source coordinates.
        let result = renderer.render("> First paragraph\n>\n> Second paragraph")
        let levelOneBars = result.blockquoteBars.filter { $0.nestingLevel == 1 }
        XCTAssertEqual(levelOneBars.count, 1, "Blank `>` line should not break the bar")

        let bar = levelOneBars[0]
        let first = renderedRange(of: "First paragraph", in: result)
        let second = renderedRange(of: "Second paragraph", in: result)
        XCTAssertNotEqual(first.location, NSNotFound)
        XCTAssertNotEqual(second.location, NSNotFound)
        XCTAssertLessThanOrEqual(bar.range.location, first.location)
        XCTAssertGreaterThanOrEqual(bar.range.location + bar.range.length,
                                    second.location + second.length)
    }

    func testSeparateQuotesProduceSeparateBars() {
        // A genuinely blank (non-quote) line separates two quotes.
        let result = renderer.render("> First quote\n\n> Second quote")
        let levelOneBars = result.blockquoteBars.filter { $0.nestingLevel == 1 }
        XCTAssertEqual(levelOneBars.count, 2, "Distinct quotes should get distinct bars")
    }

    // MARK: - Blockquote bars: nesting

    func testNestedQuoteProducesPerDepthBars() {
        let result = renderer.render("> Outer line\n>\n> > Inner line")
        let levelOne = result.blockquoteBars.filter { $0.nestingLevel == 1 }
        let levelTwo = result.blockquoteBars.filter { $0.nestingLevel == 2 }
        XCTAssertEqual(levelOne.count, 1)
        XCTAssertEqual(levelTwo.count, 1)

        // Outer bar spans the whole quote; inner bar covers only the nested line.
        let outer = levelOne[0].range
        let inner = levelTwo[0].range
        let outerText = renderedRange(of: "Outer line", in: result)
        let innerText = renderedRange(of: "Inner line", in: result)
        XCTAssertLessThanOrEqual(outer.location, outerText.location)
        XCTAssertGreaterThanOrEqual(outer.location + outer.length, innerText.location + innerText.length)
        XCTAssertGreaterThan(inner.location, outerText.location,
                             "Inner bar must not start at the outer-only line")
        XCTAssertLessThanOrEqual(inner.location, innerText.location)
    }

    func testSpacedAndCompactNestingBothDetected() {
        for source in ["> > spaced nested", ">> compact nested"] {
            let result = renderer.render(source)
            XCTAssertEqual(result.blockquoteBars.map(\.nestingLevel).max(), 2,
                           "Nesting should be depth 2 for: \(source)")
        }
    }

    // MARK: - Editing block behavior

    func testEditingBlockSuppressesBars() {
        let source = "> Quote under edit"
        let block = NSRange(location: 0, length: (source as NSString).length)
        let result = renderer.render(source, editingBlockRange: block)
        XCTAssertTrue(result.blockquoteBars.isEmpty,
                      "The raw editing block shows `>` markers instead of bars")
        XCTAssertTrue(result.attributedString.string.contains(">"),
                      "Editing block keeps raw quote markers")
    }

    func testEditingBlockQuoteHasNoBarIndent() {
        let source = "> > Nested under edit"
        let block = NSRange(location: 0, length: (source as NSString).length)
        let result = renderer.render(source, editingBlockRange: block)

        var indents: [CGFloat] = []
        result.attributedString.enumerateAttribute(
            .paragraphStyle,
            in: NSRange(location: 0, length: result.attributedString.length)
        ) { value, _, _ in
            if let style = value as? NSParagraphStyle { indents.append(style.headIndent) }
        }
        XCTAssertTrue(indents.allSatisfy { $0 == 0 },
                      "Raw editing block must keep `>` columns flush left, got \(indents)")
    }

    func testQuoteOutsideEditingBlockStillGetsBars() {
        let source = "Plain paragraph\n\n> Quote afterwards"
        let block = NSRange(location: 0, length: 15)  // "Plain paragraph"
        let result = renderer.render(source, editingBlockRange: block)
        XCTAssertEqual(result.blockquoteBars.count, 1,
                       "Quotes outside the editing block keep their bars")
    }

    func testActiveBlockCanStayRenderedWhileEditing() {
        let source = "Edit **bold** text"
        let block = NSRange(location: 0, length: (source as NSString).length)

        let revealed = renderer.render(source, editingBlockRange: block)
        let hidden = renderer.render(source)

        XCTAssertEqual(revealed.attributedString.string, source)
        XCTAssertEqual(hidden.attributedString.string, "Edit bold text")
        XCTAssertEqual(hidden.positionMap.sourcePosition(fromRendered: 7), 9,
                       "Edits inside hidden syntax must still map into the source content")
    }

    func testHiddenSyntaxWaitsForCompletedMarkdownSequence() {
        let incomplete = renderer.render("Type **bold*")
        let complete = renderer.render("Type **bold**")

        XCTAssertEqual(incomplete.attributedString.string, "Type **bold*",
                       "An unfinished Markdown sequence remains visible while typing")
        XCTAssertEqual(complete.attributedString.string, "Type bold",
                       "The syntax hides once the Markdown sequence is complete")
    }

    // MARK: - Soft Break Joining

    func testSoftBreaksJoinIntoFlowingParagraph() {
        let result = renderer.render("This prose is hard-wrapped\nat some narrow column\nfor editor comfort.")
        XCTAssertTrue(result.attributedString.string.contains(
            "This prose is hard-wrapped at some narrow column for editor comfort."
        ), "Single newlines inside a paragraph join into flowing text")
    }

    func testTwoPlainLinesJoinWithSingleSpace() {
        let result = renderer.render("First line\nsecond line")
        XCTAssertEqual(result.attributedString.string, "First line second line")
    }

    func testParagraphBreaksPreserved() {
        let result = renderer.render("Paragraph one.\n\nParagraph two.")
        XCTAssertTrue(result.attributedString.string.contains("Paragraph one.\n\nParagraph two."),
                      "Blank lines remain paragraph separators")
    }

    func testWhitespaceOnlyLineBreaksParagraph() {
        // Regression: a line containing only spaces (or a tab) is
        // blank per CommonMark and must break the paragraph like a truly
        // empty line, not be treated as prose content to join.
        let result = renderer.render("para A\n   \npara B")
        XCTAssertEqual(result.attributedString.string, "para A\n   \npara B",
                       "A whitespace-only line must not be joined into the surrounding paragraphs")
    }

    func testTabOnlyLineBreaksParagraph() {
        let result = renderer.render("para A\n\t\npara B")
        XCTAssertEqual(result.attributedString.string, "para A\n\t\npara B",
                       "A tab-only line must not be joined into the surrounding paragraphs")
    }

    func testTableRowLinesNotJoined() {
        let result = renderer.render("| A |\n| --- |\n| 1 |\n| 2 |")
        XCTAssertTrue(result.attributedString.string.contains("1\n\t2"),
                      "Table rows keep their line structure (each a grid row led by a tab)")
    }

    func testHardBreakWithTrailingSpacesPreserved() {
        let result = renderer.render("Line with hard break.  \nStays on its own line.")
        XCTAssertTrue(result.attributedString.string.contains("break.  \nStays"),
                      "Two trailing spaces are a CommonMark hard break")
    }

    func testHardBreakWithBackslashPreserved() {
        let result = renderer.render("Line with hard break.\\\nStays on its own line.")
        let rendered = result.attributedString.string
        XCTAssertTrue(rendered.contains("break.\nStays"),
                      "Trailing backslash is a CommonMark hard break — newline is kept, not joined into a space")
        XCTAssertFalse(rendered.contains("\\"),
                       "The backslash hard-break marker itself must not leak into rendered text")
    }

    func testEscapedBackslashAtLineEndIsNotStrippedAsHardBreak() {
        // An even trailing-backslash count means the final `\` is an escaped
        // backslash, not an unescaped hard-break marker — must be left alone.
        let result = renderer.render("Ends with escaped backslash.\\\\\nNext line continues.")
        XCTAssertTrue(result.attributedString.string.contains("\\\\"),
                      "An escaped backslash (even trailing count) must not be stripped")
    }

    func testListLinesNotJoined() {
        let result = renderer.render("- first item\n- second item")
        XCTAssertFalse(result.attributedString.string.contains("first item •"),
                       "List items keep their line structure")
        XCTAssertTrue(result.attributedString.string.contains("\n"))
    }

    func testCodeBlockNewlinesPreserved() {
        let result = renderer.render("```\nline one\nline two\n```")
        XCTAssertTrue(result.attributedString.string.contains("line one\nline two"),
                      "Code blocks keep every newline")
    }

    func testHeadingBoundaryNewlinePreserved() {
        let result = renderer.render("# Title\nBody right after heading.")
        XCTAssertTrue(result.attributedString.string.contains("Title\n"),
                      "The newline terminating a heading line is structural")
    }

    func testEditingBlockKeepsRawNewlines() {
        let source = "First line\nsecond line of same paragraph."
        let block = NSRange(location: 0, length: (source as NSString).length)
        let result = renderer.render(source, editingBlockRange: block)
        XCTAssertTrue(result.attributedString.string.contains("First line\nsecond"),
                      "The raw editing block shows source line structure")
    }

    func testQuoteLinesAtSameDepthJoin() {
        // Regression: two consecutive `>` lines at the same nesting depth
        // with no blank `>` line between them are one CommonMark paragraph.
        let result = renderer.render("> quote line one\n> quote line two")
        XCTAssertEqual(result.attributedString.string, "quote line one quote line two",
                       "Consecutive same-depth blockquote lines flow into one paragraph")
    }

    func testQuoteLinesSeparatedByBareQuoteLineNotJoined() {
        // A bare `>` line has no content after its marker — it's blank
        // *within the quote* and still breaks the paragraph.
        let result = renderer.render("> quote line one\n>\n> quote line two")
        XCTAssertTrue(result.attributedString.string.contains("quote line one\n\nquote line two"),
                      "A bare `>` continuation line must still break the quoted paragraph")
    }

    func testNestedQuoteDepthMismatchNotJoined() {
        let result = renderer.render(">> nested line\n> outer line")
        XCTAssertTrue(result.attributedString.string.contains("nested line\nouter line"),
                      "Adjacent lines at different blockquote nesting depths must not join")
    }

    func testDifferentBlockquotesSeparatedByPlainLineNotJoined() {
        let result = renderer.render("> first quote\n\nplain paragraph\n\n> second quote")
        let rendered = result.attributedString.string
        XCTAssertTrue(rendered.contains("first quote\n\nplain paragraph"))
        XCTAssertTrue(rendered.contains("plain paragraph\n\nsecond quote"))
    }

    // MARK: - PositionMap integrity after soft/hard break transformations

    func testPositionMapRoundTripsAfterSoftBreakJoin() {
        let source = "First line\nsecond line\nthird line"
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "First line", in: result)
        assertPositionMapRoundTrips(source: source, substring: "second", in: result)
        assertPositionMapRoundTrips(source: source, substring: "third line", in: result)
    }

    func testPositionMapRoundTripsAfterWhitespaceOnlyBlankLine() {
        let source = "para A\n   \npara B"
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "para A", in: result)
        assertPositionMapRoundTrips(source: source, substring: "para B", in: result)
    }

    func testPositionMapRoundTripsAfterBackslashHardBreakStrip() {
        let source = "Line with hard break.\\\nStays on its own line."
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "Line with hard break.", in: result)
        assertPositionMapRoundTrips(source: source, substring: "Stays on its own line.", in: result)
    }

    func testPositionMapRoundTripsAfterBlockquoteJoin() {
        let source = "> quote line one\n> quote line two"
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "quote line one", in: result)
        assertPositionMapRoundTrips(source: source, substring: "quote line two", in: result)
    }

    // MARK: - Paragraph Flow Setting (flowParagraphs)
    //
    // `flowParagraphs` defaults to `true` (CommonMark soft-break semantics).
    // With it off, `joinSoftBreaks` is skipped entirely — no substitution
    // happens, so every source line break
    // survives and all previously computed ranges stay valid by construction.

    func testFlowParagraphsDefaultsToOn() {
        XCTAssertTrue(MarkdownRenderer().flowParagraphs,
                      "The default preserves the existing CommonMark behavior")
    }

    func testFlowOnJoinsAdjacentLinesWithSingleSpace() {
        renderer.flowParagraphs = true
        let result = renderer.render("First line\nsecond line")
        XCTAssertEqual(result.attributedString.string, "First line second line")
    }

    func testFlowOnJoinsProseAroundInlineCodeButPreservesCodeBlocks() {
        renderer.flowParagraphs = true
        XCTAssertEqual(renderer.render("First `code`\nsecond line").attributedString.string, "First code second line")
        let block = renderer.render("```\nfirst\nsecond\n```").attributedString.string
        XCTAssertTrue(block.contains("first\nsecond"))
        renderer.flowParagraphs = false
        XCTAssertEqual(renderer.render("First `code`\nsecond line").attributedString.string, "First code\nsecond line")
    }

    func testFlowOffKeepsNewlineBetweenAdjacentLines() {
        renderer.flowParagraphs = false
        let result = renderer.render("First line\nsecond line")
        XCTAssertEqual(result.attributedString.string, "First line\nsecond line",
                       "With flow off, every source line break survives into Render mode")
    }

    func testFlowOffKeepsHardWrappedProseAsSeparateLines() {
        renderer.flowParagraphs = false
        let source = "This prose is hard-wrapped\nat some narrow column\nfor editor comfort."
        let result = renderer.render(source)
        XCTAssertEqual(result.attributedString.string, source)
    }

    func testFlowOffStillSeparatesParagraphs() {
        renderer.flowParagraphs = false
        let result = renderer.render("Paragraph one.\n\nParagraph two.")
        XCTAssertEqual(result.attributedString.string, "Paragraph one.\n\nParagraph two.")
    }

    func testFlowOffKeepsBlockquoteLinesSeparate() {
        renderer.flowParagraphs = false
        let result = renderer.render("> quote line one\n> quote line two")
        XCTAssertEqual(result.attributedString.string, "quote line one\nquote line two",
                       "Same-depth quote lines no longer join when flow is off")
    }

    // MARK: PositionMap integrity with flow off

    func testPositionMapRoundTripsWithFlowOff() {
        renderer.flowParagraphs = false
        let source = "First line\nsecond line\nthird line"
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "First line", in: result)
        assertPositionMapRoundTrips(source: source, substring: "second", in: result)
        assertPositionMapRoundTrips(source: source, substring: "third line", in: result)
    }

    func testPositionMapRoundTripsWithFlowOffAcrossStrippedSyntax() {
        renderer.flowParagraphs = false
        let source = "# Title\n\nSome **bold** text\nand `inline code` here.\n\n> quoted line one\n> quoted line two"
        let result = renderer.render(source)
        assertPositionMapRoundTrips(source: source, substring: "Title", in: result)
        assertPositionMapRoundTrips(source: source, substring: "bold", in: result)
        assertPositionMapRoundTrips(source: source, substring: "inline code", in: result)
        assertPositionMapRoundTrips(source: source, substring: "quoted line two", in: result)
    }

    func testPositionMapRoundTripsWithFlowOffInsideEditingBlock() {
        renderer.flowParagraphs = false
        let source = "First line\nsecond line of same paragraph."
        let block = NSRange(location: 0, length: (source as NSString).length)
        let result = renderer.render(source, editingBlockRange: block)
        XCTAssertEqual(result.attributedString.string, source,
                       "The raw editing block is unstripped and unflowed")
        assertPositionMapRoundTrips(source: source, substring: "First line", in: result)
        assertPositionMapRoundTrips(source: source, substring: "same paragraph.", in: result)
    }

    // MARK: Block constructs still render with flow off

    func testFlowOffStillRendersHeadings() {
        renderer.flowParagraphs = false
        let result = renderer.render("# Title\nBody right after heading.")
        XCTAssertEqual(result.attributedString.string, "Title\nBody right after heading.",
                       "Heading markers are still stripped with flow off")
    }

    func testFlowOffStillProducesCodeBlockRanges() {
        renderer.flowParagraphs = false
        let result = renderer.render("```swift\nlet x = 1\n```")
        XCTAssertEqual(result.codeBlockRanges.count, 1)

        let range = result.codeBlockRanges[0]
        let rendered = result.attributedString.string as NSString
        XCTAssertLessThanOrEqual(range.location + range.length, rendered.length)
        XCTAssertTrue(rendered.substring(with: range).contains("let x = 1"))
    }

    func testFlowOffStillProducesTableLayouts() {
        renderer.flowParagraphs = false
        let result = renderer.render("| A | B |\n| --- | --- |\n| 1 | 2 |")
        XCTAssertEqual(result.tableLayouts.count, 1)

        guard let table = result.tableLayouts.first else { return }
        XCTAssertEqual(table.rowRanges.count, 1)
        let rendered = result.attributedString.string as NSString
        XCTAssertLessThanOrEqual(table.fullRange.location + table.fullRange.length, rendered.length)
    }

    func testFlowOffStillProducesBlockquoteBars() {
        renderer.flowParagraphs = false
        let result = renderer.render("> outer\n>\n> > inner")
        XCTAssertEqual(result.blockquoteBars.filter { $0.nestingLevel == 1 }.count, 1)
        XCTAssertEqual(result.blockquoteBars.filter { $0.nestingLevel == 2 }.count, 1)

        let rendered = result.attributedString.string as NSString
        for bar in result.blockquoteBars {
            XCTAssertLessThanOrEqual(bar.range.location + bar.range.length, rendered.length)
        }
    }

    func testFlowOffStillProducesTaskItems() {
        renderer.flowParagraphs = false
        let result = renderer.render("- [ ] first task\n- [x] second task")
        XCTAssertEqual(result.taskItems.count, 2)
        XCTAssertEqual(result.taskItems.map(\.isChecked), [false, true])

        let rendered = result.attributedString.string as NSString
        for item in result.taskItems {
            XCTAssertLessThanOrEqual(item.checkboxRange.location + item.checkboxRange.length, rendered.length)
        }
    }

    // MARK: - Bare task markers

    func testBareTaskDoesNotJoinTheNextRow() {
        for source in ["- [ ]\n- next", "- [x]\n- next", "- [x]\n  next"] {
            let result = renderer.render(source)
            let lines = result.attributedString.string.components(separatedBy: "\n")
            XCTAssertEqual(lines.count, 2, source.debugDescription)
            XCTAssertTrue(lines.last?.hasSuffix("next") == true, source.debugDescription)
            XCTAssertEqual(result.taskItems.count, 1, source.debugDescription)
            assertPositionMapRoundTrips(source: source, substring: "next", in: result)
        }
    }

    func testBareCheckedTaskDoesNotDimTheNextRow() {
        for source in ["- [x]\n- next", "- [x]\n  next"] {
            let result = renderer.render(source)
            let next = renderedRange(of: "next", in: result)
            let color = result.attributedString.attribute(.foregroundColor, at: next.location, effectiveRange: nil) as? PlatformColor
            XCTAssertNotEqual(color, PlatformColor.secondaryLabel, source.debugDescription)
        }
        // Text after a checked marker on its own line is still dimmed.
        let result = renderer.render("- [x] done\n- next")
        let done = renderedRange(of: "done", in: result)
        XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: done.location, effectiveRange: nil) as? PlatformColor,
                       PlatformColor.secondaryLabel)
    }

    func testBareTaskAtEndOfTextRendersACheckbox() {
        for (source, isChecked) in [("- [ ]", false), ("- [x]", true), ("Intro\n\n- [x]", true)] {
            let result = renderer.render(source)
            XCTAssertEqual(result.taskItems.map(\.isChecked), [isChecked], source.debugDescription)
            let rendered = result.attributedString.string as NSString
            XCTAssertNotEqual(rendered.range(of: "\u{FFFC}").location, NSNotFound, source.debugDescription)
            XCTAssertEqual(rendered.range(of: "[").location, NSNotFound, source.debugDescription)
        }
        // A bare task wraps like one with text: the same head indent.
        func headIndent(_ source: String) -> CGFloat? {
            let result = renderer.render(source)
            let box = (result.attributedString.string as NSString).range(of: "\u{FFFC}").location
            return (result.attributedString.attribute(.paragraphStyle, at: box, effectiveRange: nil) as? NSParagraphStyle)?.headIndent
        }
        XCTAssertNotNil(headIndent("- [x] done"))
        XCTAssertEqual(headIndent("- [x]"), headIndent("- [x] done"))
        XCTAssertEqual(headIndent("- [ ]\n- next"), headIndent("- [ ] text\n- next"))
    }

    /// A task after a bare task and a blank line gets its own checkbox: the
    /// two markers once overlapped, sharing one checkbox with the child raw.
    func testTaskAfterBareTaskAndBlankLineHasItsOwnCheckbox() {
        let result = renderer.render("- [ ]\n\n  - [x] child")
        XCTAssertEqual(result.taskItems.map(\.isChecked), [false, true])
        XCTAssertEqual(result.taskItems.map(\.originalRange), [NSRange(location: 0, length: 5), NSRange(location: 7, length: 8)])
        XCTAssertEqual(Set(result.taskItems.map(\.checkboxRange)).count, 2, "each task has its own checkbox")
        XCTAssertEqual((result.attributedString.string as NSString).range(of: "[").location, NSNotFound, "no marker shows raw")
    }

    func testRenderedRuleUsesOneAnchorAndRevealsSourceForEditing() throws {
        let source = "before\n\n* * *\n\nafter"
        let marker = (source as NSString).range(of: "* * *")
        let display = renderer.render(source)
        let anchor = try XCTUnwrap(display.attributedString.renderedHorizontalRules(in: nil).first)
        XCTAssertEqual(anchor, NSRange(location: marker.location, length: 1))
        XCTAssertEqual(display.positionMap.renderedPosition(fromSource: NSMaxRange(marker)), NSMaxRange(anchor))
        let editing = renderer.render(source, editingBlockRange: marker)
        XCTAssertEqual(editing.attributedString.string, source)
        XCTAssertTrue(editing.attributedString.renderedHorizontalRules(in: nil).isEmpty)
    }

    /// A rule indented under a bare task keeps its styling off the checkbox:
    /// the task marker once took the rule's indentation, and the rule landed
    /// over the checkbox.
    func testRuleUnderBareTaskStaysOffTheCheckbox() throws {
        let source = "- [ ]\n   ---"
        let result = renderer.render(source)
        let checkbox = try XCTUnwrap(result.taskItems.first).checkboxRange
        let rule = try XCTUnwrap(zip(result.sourceTokens, result.renderedTokens).first { $0.0.kind == .horizontalRule }?.1)
        XCTAssertEqual(NSIntersectionRange(rule.range, checkbox).length, 0)
        XCTAssertEqual(result.attributedString.string.components(separatedBy: "\n").first?.contains("\u{2500}"), false)
    }

    /// A task that an earlier opaque replacement (here an image the parse
    /// reports across the marker, as rebased answers could) leaves unstripped
    /// is not placed, and the tasks after it keep their own source ranges and
    /// states: render pairs each placed task with its own token, not by index.
    func testTaskAfterUnplacedTaskKeepsItsOwnState() throws {
        let source = "x\n- [ ] y\n- [x] z"
        let image = MarkdownImageReference(sourceRange: NSRange(location: 0, length: 4), destination: "p.png", altText: "a",
                                           isStandalone: false, isTopLevelImageLine: false)
        let parsed = MarkdownImageParser.ParsedSource(source, literalRanges: [], blockLiteralRanges: [], references: [image])
        let result = renderer.render(source, parsed: parsed)
        let unchecked = try XCTUnwrap(result.sourceTokens.firstIndex { $0.kind == .taskUnchecked })
        XCTAssertNil(result.renderedTokens[unchecked], "the image claimed the marker's start")
        XCTAssertEqual(result.taskItems.map(\.originalRange), [NSRange(location: 10, length: 6)])
        XCTAssertEqual(result.taskItems.map(\.isChecked), [true])
        let rendered = result.attributedString.string as NSString
        XCTAssertEqual(result.taskItems.first.map { rendered.character(at: $0.checkboxRange.location) }, 0xFFFC)
        XCTAssertGreaterThan(result.taskItems.first?.checkboxRange.location ?? 0, rendered.range(of: "y").location)
    }

    // MARK: - Frontmatter

    func testFrontmatterRendersVerbatimNotAsRules() {
        let result = renderer.render("---\ntitle: Test\n---\n\n# Body")
        let rendered = result.attributedString.string
        XCTAssertTrue(rendered.contains("---"), "Delimiters are kept verbatim")
        XCTAssertFalse(rendered.contains("\u{2500}"),
                       "Delimiters must not be replaced with horizontal-rule glyphs")
        XCTAssertTrue(rendered.contains("title: Test"), "Metadata stays visible")
    }

    func testRenderedQuoteIndentScalesWithNestingLevel() {
        renderer.baseFontSize = 16
        let result = renderer.render("> outer\n>\n> > inner")

        let ns = result.attributedString.string as NSString
        let outerLoc = ns.range(of: "outer").location
        let innerLoc = ns.range(of: "inner").location
        XCTAssertNotEqual(outerLoc, NSNotFound)
        XCTAssertNotEqual(innerLoc, NSNotFound)

        let outerStyle = result.attributedString.attribute(.paragraphStyle, at: outerLoc, effectiveRange: nil) as? NSParagraphStyle
        let innerStyle = result.attributedString.attribute(.paragraphStyle, at: innerLoc, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(outerStyle?.headIndent, 16, "Level 1 indents one font-size unit")
        XCTAssertEqual(innerStyle?.headIndent, 32, "Level 2 indents two font-size units")
    }

    // MARK: - Code Block Ranges
    //
    // Host editors wire `RenderResult.codeBlockRanges` directly into their
    // text view's decoration pool (full-width background panel).
    // These tests cover the model-level output that wiring depends on.

    func testCodeBlockRangesPopulatedForFencedBlock() {
        let result = renderer.render("```swift\nlet x = 1\n```")
        XCTAssertEqual(result.codeBlockRanges.count, 1)

        let range = result.codeBlockRanges[0]
        let rendered = result.attributedString.string as NSString
        XCTAssertLessThanOrEqual(range.location + range.length, rendered.length)
        XCTAssertTrue(rendered.substring(with: range).contains("let x = 1"))
    }

    func testCodeBlockRangesEmptyWithNoFencedBlock() {
        let result = renderer.render("Just a plain paragraph with `inline code`.")
        XCTAssertTrue(result.codeBlockRanges.isEmpty)
    }

    func testCodeBlockRangesOneEntryPerFencedBlock() {
        let result = renderer.render("```\nfirst\n```\n\ntext between\n\n```\nsecond\n```")
        XCTAssertEqual(result.codeBlockRanges.count, 2)
    }

    // MARK: - Table Layouts
    //
    // Host editors wire `RenderResult.tableLayouts` directly into their text
    // view's decoration pool (grid + header tint).

    func testTableLayoutProducedForGFMTable() {
        let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        let result = renderer.render(markdown)
        XCTAssertEqual(result.tableLayouts.count, 1)

        guard let table = result.tableLayouts.first else { return }
        XCTAssertEqual(table.rowRanges.count, 1, "One data row below the header")

        let rendered = result.attributedString.string as NSString
        XCTAssertLessThanOrEqual(table.fullRange.location + table.fullRange.length, rendered.length)
        XCTAssertLessThanOrEqual(table.headerRange.location + table.headerRange.length,
                                  table.fullRange.location + table.fullRange.length,
                                  "Header range must fall within the table's full range")
    }

    func testTableLayoutsEmptyWithoutAnyTable() {
        let result = renderer.render("# Just a heading\n\nAnd a paragraph.")
        XCTAssertTrue(result.tableLayouts.isEmpty)
    }

    func testTableLayoutsOneEntryPerTable() {
        let markdown = "| A |\n| --- |\n| 1 |\n\ntext between\n\n| B |\n| --- |\n| 2 |"
        let result = renderer.render(markdown)
        XCTAssertEqual(result.tableLayouts.count, 2)
    }

    // MARK: - CRLF & Backslash Parity & Precomputed Char Width

    func testCRLFBlockquoteLinesMergeIntoSingleBar() {
        let merged = renderer.render("> First line\r\n> Second line")
        XCTAssertEqual(merged.blockquoteBars.filter { $0.nestingLevel == 1 }.count, 1,
                       "Consecutive CRLF blockquote lines should merge into one bar")

        let separated = renderer.render("> First quote\r\n\r\n> Second quote")
        XCTAssertEqual(separated.blockquoteBars.filter { $0.nestingLevel == 1 }.count, 2,
                       "A blank CRLF line must still separate distinct blockquote bars")
    }

    func testCRLFSoftBreaksJoinAndPreservePositionMap() {
        let source = "First line\r\nsecond line\r\nthird line"
        let result = renderer.render(source)
        let rendered = result.attributedString.string
        XCTAssertFalse(rendered.contains("\r"), "CRLF soft breaks must be joined without leaving CR")
        XCTAssertFalse(rendered.contains("\n"), "CRLF soft breaks must be joined without leaving LF")
        XCTAssertEqual((rendered as NSString).length, (source as NSString).length,
                       "CRLF soft-break replacement must preserve UTF-16 length for PositionMap")
        assertPositionMapRoundTrips(source: source, substring: "First line", in: result)
        assertPositionMapRoundTrips(source: source, substring: "second line", in: result)
        assertPositionMapRoundTrips(source: source, substring: "third line", in: result)
    }

    func testEscapedBackslashSoftBreakJoinsLines() {
        let source = "Ends with escaped backslash.\\\\\nNext line continues."
        let result = renderer.render(source)
        XCTAssertEqual(result.attributedString.string, "Ends with escaped backslash.\\\\ Next line continues.",
                       "Even trailing backslashes are not a hard break and should join like a normal soft break")
        assertPositionMapRoundTrips(source: source, substring: "Next line continues.", in: result)
    }

    func testCRLFEmptyCodeBlockProducesEmptyLinePanel() {
        // One empty line keeps its CRLF addressable; endsWithEmptyLine is false, matching LF "```\n\n```".
        let singleEmpty = renderer.render("```\r\n\r\n```")
        XCTAssertEqual(singleEmpty.codeBlockPanels, [CodeBlockPanel(range: NSRange(location: 0, length: 2), endsWithEmptyLine: false)])

        // Return after code or two empty lines mark endsWithEmptyLine = true, matching LF cases.
        let trailingEmpty = renderer.render("```\r\nx\r\n\r\n```")
        XCTAssertEqual(trailingEmpty.codeBlockPanels, [CodeBlockPanel(range: NSRange(location: 0, length: 3), endsWithEmptyLine: true)])

        let doubleEmpty = renderer.render("```\r\n\r\n\r\n```")
        XCTAssertEqual(doubleEmpty.codeBlockPanels, [CodeBlockPanel(range: NSRange(location: 0, length: 2), endsWithEmptyLine: true)])
    }

    func testPrecomputedMonoCharWidthMatchesMeasuredStyling() {
        let source = "# Title\n\n- item one\n  - nested item\n\n> quote line\n"
        let measuredRenderer = MarkdownRenderer()
        let width = HighlightStyler().measureMonoCharWidth()
        XCTAssertGreaterThan(width, 0)

        let precomputedRenderer = MarkdownRenderer()
        precomputedRenderer.setPrecomputedMonoCharWidth(width)
        let expected = measuredRenderer.render(source).attributedString
        let actual = precomputedRenderer.render(source).attributedString
        XCTAssertTrue(actual.isEqual(to: expected),
                      "Precomputed monospace character width must produce identical styled output")
    }
}
