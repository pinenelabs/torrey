import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Render mode hides a code block's closing fence, so an empty last line owns
/// no displayed character. The panels must still cover it (and the empty line
/// a new block keeps addressable) at every step of typing a block.
final class CodeBlockPanelTests: XCTestCase {
    private struct Case {
        let source: String
        let range: NSRange
        let endsWithEmptyLine: Bool
    }

    func testPanelsMarkBlocksWhoseLastLineIsEmpty() {
        let cases = [
            // A new block keeps its one empty line as "\n": that newline is the line's own.
            Case(source: "```\n\n```", range: NSRange(location: 0, length: 1), endsWithEmptyLine: false),
            Case(source: "```\n\n```\nAfter", range: NSRange(location: 0, length: 1), endsWithEmptyLine: false),
            Case(source: "Before\n```swift\n\n```\nAfter", range: NSRange(location: 7, length: 1), endsWithEmptyLine: false),
            Case(source: "```\nx\n```", range: NSRange(location: 0, length: 1), endsWithEmptyLine: false),
            Case(source: "```\n\nx\n```", range: NSRange(location: 0, length: 2), endsWithEmptyLine: false),
            // Return after code: the new empty line follows the code's last newline.
            Case(source: "```\nx\n\n```", range: NSRange(location: 0, length: 2), endsWithEmptyLine: true),
            Case(source: "```\nx\n\n```\nAfter", range: NSRange(location: 0, length: 2), endsWithEmptyLine: true),
            Case(source: "Before\n```\nx\n\n```", range: NSRange(location: 7, length: 2), endsWithEmptyLine: true),
            Case(source: "~~~\nx\n\n~~~\nAfter", range: NSRange(location: 0, length: 2), endsWithEmptyLine: true),
            // Two empty lines strip to the same "\n" as a new block's one.
            Case(source: "```\n\n\n```", range: NSRange(location: 0, length: 1), endsWithEmptyLine: true),
            Case(source: "```\n\n\n```\nAfter", range: NSRange(location: 0, length: 1), endsWithEmptyLine: true),
        ]
        for testCase in cases {
            let result = MarkdownRenderer().render(testCase.source)
            XCTAssertEqual(result.codeBlockRanges, [testCase.range], testCase.source)
            XCTAssertEqual(result.codeBlockPanels, [CodeBlockPanel(range: testCase.range, endsWithEmptyLine: testCase.endsWithEmptyLine)],
                           testCase.source)
        }
    }

    func testClosingFenceInsertionOnlyAtTheLastVisibleCodeStop() throws {
        for (prefix, suffix) in [
            ("```swift\nlast 🌲", "\n```\nAfter"),
            ("Before\n~~~~\nx\n", "\n~~~~\nAfter"),
            ("```\nx", "\n```"),
            ("```\nx\n```\n\n**bold**\n\n```\n\n", "\n```\nAfter"),
            ("```\r\nline", "\r\n```\r\nAfter"),
        ] {
            let source = prefix + suffix
            let result = MarkdownRenderer().render(source)
            let display = result.attributedString.string as NSString
            let panels = result.codeBlockPanels
            let stop = NSMaxRange(try XCTUnwrap(panels.last, source).range)
            let map = result.positionMap
            XCTAssertEqual(map.codeBlockInsertionPosition(fromRendered: stop, in: display, panels: panels),
                           prefix.utf16.count, source)
            XCTAssertEqual(map.clipboardSourceRange(for: NSRange(location: stop, length: 0), in: display,
                                                    pasting: "more\n", codeBlockPanels: panels).location,
                           prefix.utf16.count, source)
            XCTAssertNil(map.codeBlockInsertionPosition(fromRendered: stop + 1, in: display, panels: panels), source)
        }
        for source in ["```\n\n```\nAfter", "```", "```\nx", "**bold**"] {
            let result = MarkdownRenderer().render(source)
            let display = result.attributedString.string as NSString
            let stop = result.codeBlockPanels.last.map { NSMaxRange($0.range) } ?? display.length
            XCTAssertNil(result.positionMap.codeBlockInsertionPosition(fromRendered: stop, in: display,
                                                                        panels: result.codeBlockPanels), source)
        }
    }

    func testRawEditingBlockEndsAtItsClosingFence() throws {
        for source in ["```\nx\n\n```", "```\n\n```\nAfter", "Before\n```\nx\n\n```\nAfter"] {
            let block = try XCTUnwrap(HighlightTokenizer().tokens(in: source).first { $0.kind == .codeBlock }).range
            let result = MarkdownRenderer().render(source, editingBlockRange: block)
            XCTAssertEqual(result.codeBlockPanels, [CodeBlockPanel(range: block)], source)
        }
    }

    /// An unclosed fence is a code block to the end of the document
    /// (CommonMark). Its text keeps every line after the opening fence, and a
    /// final newline, or no code at all, puts the empty last line in the panel.
    func testUnclosedFencesRunToTheEndOfTheDocument() {
        let cases: [(source: String, rendered: String, panels: [CodeBlockPanel])] = [
            // No code yet: the block is the empty last line, where typing goes.
            ("```", "", [CodeBlockPanel(range: NSRange(location: 0, length: 0), endsWithEmptyLine: true)]),
            ("```\n", "", [CodeBlockPanel(range: NSRange(location: 0, length: 0), endsWithEmptyLine: true)]),
            ("```swift", "", [CodeBlockPanel(range: NSRange(location: 0, length: 0), endsWithEmptyLine: true)]),
            ("Before\n```", "Before\n", [CodeBlockPanel(range: NSRange(location: 7, length: 0), endsWithEmptyLine: true)]),
            ("Before\n```\n", "Before\n", [CodeBlockPanel(range: NSRange(location: 7, length: 0), endsWithEmptyLine: true)]),
            ("```\nx", "x", [CodeBlockPanel(range: NSRange(location: 0, length: 1))]),
            ("```\nx\n", "x\n", [CodeBlockPanel(range: NSRange(location: 0, length: 2), endsWithEmptyLine: true)]),
            ("```\n\n", "\n", [CodeBlockPanel(range: NSRange(location: 0, length: 1), endsWithEmptyLine: true)]),
            ("Before\n```\n\nAfter", "Before\n\nAfter", [CodeBlockPanel(range: NSRange(location: 7, length: 6))]),
        ]
        for testCase in cases {
            let result = MarkdownRenderer().render(testCase.source)
            XCTAssertEqual(result.attributedString.string, testCase.rendered, testCase.source)
            XCTAssertEqual(result.codeBlockRanges, testCase.panels.map(\.range), testCase.source)
            XCTAssertEqual(result.codeBlockPanels, testCase.panels, testCase.source)
        }
    }

    /// The raw editing block of a fence just typed at the end of the
    /// document has a panel at once, over the empty line after a Return too.
    func testRawUnclosedFenceHasAPanel() throws {
        let cases: [(source: String, caret: Int, panel: CodeBlockPanel)] = [
            ("```", 3, CodeBlockPanel(range: NSRange(location: 0, length: 3))),
            ("Before\n```", 10, CodeBlockPanel(range: NSRange(location: 7, length: 3))),
            ("```\n", 4, CodeBlockPanel(range: NSRange(location: 0, length: 4), endsWithEmptyLine: true)),
            ("Before\n```swift\n", 16, CodeBlockPanel(range: NSRange(location: 7, length: 9), endsWithEmptyLine: true)),
            ("Before\n```\nx", 12, CodeBlockPanel(range: NSRange(location: 7, length: 5))),
            ("Before\n```\nx\n", 13, CodeBlockPanel(range: NSRange(location: 7, length: 6), endsWithEmptyLine: true)),
        ]
        for testCase in cases {
            let block = try XCTUnwrap(MarkdownBlock.editingBlock(in: testCase.source, at: testCase.caret), testCase.source)
            let result = MarkdownRenderer().render(testCase.source, editingBlockRange: block)
            XCTAssertEqual(result.attributedString.string, testCase.source, testCase.source)
            XCTAssertEqual(result.codeBlockPanels, [testCase.panel], testCase.source)
        }
    }

    func testEmptyLastLineTakesTheCodeStyleAndTheClosingMargin() throws {
        let renderer = MarkdownRenderer()
        let withEmptyLine = renderer.render("Before\n```\nx\n\n```\nAfter").attributedString
        let withText = renderer.render("Before\n```\nx\ny\n```\nAfter").attributedString
        XCTAssertEqual(withEmptyLine.string, "Before\nx\n\nAfter")
        let x = (withEmptyLine.string as NSString).range(of: "x").location
        let empty = x + 2
        let y = (withText.string as NSString).range(of: "y").location
        XCTAssertEqual(try style(withEmptyLine, at: x), try style(withText, at: x))
        XCTAssertEqual(try style(withEmptyLine, at: empty).paragraphSpacing, try style(withText, at: y).paragraphSpacing)
        XCTAssertEqual(try style(withEmptyLine, at: empty).paragraphSpacingBefore, try style(withText, at: y).paragraphSpacingBefore)
        XCTAssertEqual(withEmptyLine.attribute(.font, at: empty, effectiveRange: nil) as? PlatformFont,
                       withText.attribute(.font, at: y, effectiveRange: nil) as? PlatformFont)
        let after = (withEmptyLine.string as NSString).range(of: "After").location
        XCTAssertEqual(try style(withEmptyLine, at: after), try style(withText, at: (withText.string as NSString).range(of: "After").location))
    }

    func testEmptyLastLineAtTheEndKeepsLinePitch() throws {
        let renderer = MarkdownRenderer()
        let atEnd = renderer.render("Before\n```\nx\n\n```").attributedString
        let withText = renderer.render("Before\n```\nx\ny\n```").attributedString
        XCTAssertEqual(atEnd.string, "Before\nx\n")
        let x = (atEnd.string as NSString).range(of: "x").location
        // The extra line fragment follows `x` as `y` would; no margin between them.
        XCTAssertEqual(try style(atEnd, at: x).paragraphSpacing, try style(withText, at: x).paragraphSpacing)
        XCTAssertEqual(try style(atEnd, at: x).paragraphSpacingBefore, CodeBlockLayout.paragraphSpacing)
    }

    func testLineCharactersLeaveOutOnlyAClosingTerminator() {
        let text = "x\n\nAfter" as NSString
        XCTAssertEqual(CodeBlockPanel(range: NSRange(location: 0, length: 1)).lineCharacters(in: text), NSRange(location: 0, length: 1))
        XCTAssertNil(CodeBlockPanel(range: NSRange(location: 0, length: 1)).emptyLineLocation(in: text))
        let newBlock = CodeBlockPanel(range: NSRange(location: 2, length: 1))
        XCTAssertEqual(newBlock.lineCharacters(in: text), NSRange(location: 2, length: 0))
        XCTAssertEqual(newBlock.emptyLineLocation(in: text), 2)
        let emptyLast = CodeBlockPanel(range: NSRange(location: 0, length: 2), endsWithEmptyLine: true)
        XCTAssertEqual(emptyLast.lineCharacters(in: text), NSRange(location: 0, length: 2))
        XCTAssertEqual(emptyLast.emptyLineLocation(in: text), 2)
        XCTAssertEqual(CodeBlockPanel(range: NSRange(location: 0, length: 3)).lineCharacters(in: "x\r\n" as NSString),
                       NSRange(location: 0, length: 1))
    }

    private func style(_ text: NSAttributedString, at offset: Int) throws -> NSParagraphStyle {
        try XCTUnwrap(text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
    }
}
