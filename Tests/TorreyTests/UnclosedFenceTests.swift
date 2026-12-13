import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A fenced code block whose fence never closes runs to the end of the
/// document (CommonMark), in every mode and every consumer of its range.
final class UnclosedFenceTests: XCTestCase {
    private func codeBlocks(_ source: String) -> [NSRange] {
        HighlightTokenizer().tokens(in: source).codeBlockRanges
    }

    private func range(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }

    // MARK: - Tokenizer

    func testUnclosedFenceRunsToTheEndOfTheText() {
        let cases: [(String, [NSRange])] = [
            ("```", [range(0, 3)]),
            ("```\n", [range(0, 4)]),
            ("```swift", [range(0, 8)]),
            ("```\nx", [range(0, 5)]),
            ("```\nx\n", [range(0, 6)]),
            ("```\nx\n\n", [range(0, 7)]),
            ("```\nx\r\n", [range(0, 7)]),
            ("~~~\nx\n", [range(0, 6)]),
            ("Before\n```", [range(7, 3)]),
            ("Before\n```\n\nAfter", [range(7, 10)]),
            // The fence ends a list or quote, and runs on from there.
            ("- a\n```\nx", [range(4, 5)]),
            ("> q\n```\nx", [range(4, 5)]),
        ]
        for (source, expected) in cases {
            XCTAssertEqual(codeBlocks(source), expected, source.debugDescription)
        }
    }

    func testClosingFenceRules() {
        let cases: [(String, [NSRange])] = [
            // At least as long as the opening fence closes it, and text after resumes.
            ("```\nx\n````\ny", [range(0, 10)]),
            // Shorter, or the other character, is code.
            ("````\nx\n```\ny", [range(0, 12)]),
            ("~~~\nx\n```\ny", [range(0, 11)]),
            ("```\nx\n~~~\ny", [range(0, 11)]),
            // Up to three spaces of indentation; four make it code.
            ("```\nx\n   ```\ny", [range(0, 12)]),
            ("```\nx\n    ```\ny", [range(0, 15)]),
            // Trailing white space only; an info string cannot close.
            ("```\nx\n```  \ny", [range(0, 11)]),
            ("```\nx\n```js\ny", [range(0, 13)]),
            // A backtick fence's info string holds no backtick: line 1 opens
            // nothing, and the last line opens a block of its own.
            ("```a`b\nx\n```", [range(9, 3)]),
            ("~~~a`b\nx\n~~~", [range(0, 12)]),
            // A closed block, then an unclosed one.
            ("```\na\n```\n\n```\nb\n", [range(0, 9), range(11, 6)]),
        ]
        for (source, expected) in cases {
            XCTAssertEqual(codeBlocks(source), expected, source.debugDescription)
        }
    }

    func testNothingElseMatchesInsideAnUnclosedBlock() {
        let source = "# Title\n\n```\n# not a heading\n**not bold** [not](link) - not a list\n> not a quote\n---\n| a | b |\n|---|---|\n"
        let tokens = HighlightTokenizer().tokens(in: source)
        let fence = (source as NSString).range(of: "```").location
        XCTAssertEqual(tokens.filter { $0.kind == .codeBlock }.map(\.range), [range(fence, (source as NSString).length - fence)])
        XCTAssertEqual(tokens.filter { $0.kind != .codeBlock }.map(\.kind), [.h1])
    }

    func testClosingTheFenceRestoresTheTextAfterIt() {
        let open = "```\n# x\n# y"
        XCTAssertEqual(HighlightTokenizer().tokens(in: open).map(\.kind), [.codeBlock])
        let closed = "```\n# x\n```\n# y"
        let tokens = HighlightTokenizer().tokens(in: closed)
        XCTAssertEqual(tokens.codeBlockRanges, [range(0, 11)])
        XCTAssertEqual(tokens.filter { $0.kind.isHeading }.map(\.range), [range(12, 3)])
    }

    func testFencesInsideOtherLiteralsOpenNothing() {
        XCTAssertEqual(codeBlocks("<div>\n```\n</div>\n\ny"), [])
        XCTAssertEqual(codeBlocks("---\ntitle: x\n---\n```\ny"), [range(17, 5)])
        // Frontmatter wins over a fence inside it.
        XCTAssertEqual(codeBlocks("---\n```\n---\n\nbody"), [])
    }

    /// A subrange holds the same blocks as the whole text: the fence that
    /// opens one may lie before the range, the fence closing it after.
    func testSubrangesSeeFencesOutsideThem() {
        let sources = [
            "Intro\n\n```swift\nlet a = 1\n# not a heading\n",
            "Intro\n\n```\ncode\n# x\n```\n\n# Heading\n\n~~~\nmore\n",
            "```\na\n```\nb\n```\nc\n",
        ]
        for source in sources {
            let length = (source as NSString).length
            let all = HighlightTokenizer().tokens(in: source)
            for start in 0..<length {
                for end in (start + 1)...length {
                    let window = range(start, end - start)
                    let tokens = HighlightTokenizer().tokens(in: source, range: window)
                    let expected = all.codeBlockRanges.filter { NSIntersectionRange($0, window).length > 0 }
                    XCTAssertEqual(tokens.codeBlockRanges, expected, "\(source.debugDescription) \(window)")
                    for token in tokens where token.kind != .codeBlock {
                        XCTAssertFalse(all.codeBlockRanges.contains { NSIntersectionRange($0, token.range).length > 0 },
                                       "\(source.debugDescription) \(window) \(token)")
                    }
                }
            }
        }
    }

    func testBlocksAgreeWithTheScanner() {
        for source in ["```\na\n```\nb\n```\nc\n", "x\n````\n```\n````\n~~~", "```a`\n```\n"] {
            XCTAssertEqual(codeBlocks(source), FencedCodeBlock.blocks(in: source as NSString).map(\.range), source.debugDescription)
        }
    }

    // MARK: - Highlight

    func testHighlightStylesTheRestOfTheDocumentAsCode() throws {
        let source = "Before\n```\n# x\n**y**\n"
        let storage = NSTextStorage(string: source)
        let styler = HighlightStyler()
        let tokens = HighlightTokenizer().tokens(in: source)
        styler.apply(tokens, to: storage)
        let code = try XCTUnwrap(storage.attribute(.font, at: 7, effectiveRange: nil) as? PlatformFont)
        for offset in 7..<storage.length {
            XCTAssertEqual(storage.attribute(.font, at: offset, effectiveRange: nil) as? PlatformFont, code, "offset \(offset)")
        }
        XCTAssertEqual(tokens.codeBlockPanels(in: source), [CodeBlockPanel(range: range(7, 14), endsWithEmptyLine: true)])
        // The empty last line follows the code at line pitch: no closing margin.
        let last = try XCTUnwrap(storage.attribute(.paragraphStyle, at: storage.length - 1, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(last.paragraphSpacing, styler.paragraphSpacing)

        let closed = "Before\n```\nx\n```\nAfter"
        XCTAssertEqual(HighlightTokenizer().tokens(in: closed).codeBlockPanels(in: closed), [CodeBlockPanel(range: range(7, 9))])
        let unterminated = "```\nx"
        XCTAssertEqual(HighlightTokenizer().tokens(in: unterminated).codeBlockPanels(in: unterminated), [CodeBlockPanel(range: range(0, 5))])
    }

    // MARK: - Render

    func testRenderShowsTheCodeAfterTheFence() {
        let cases: [(source: String, rendered: String, code: [NSRange])] = [
            ("Intro\n\n```swift\nlet a = 1\n# not\n", "Intro\n\nlet a = 1\n# not\n", [range(7, 16)]),
            ("````\nx\n```", "x\n```", [range(0, 5)]),
            ("```\n**x**", "**x**", [range(0, 5)]),
        ]
        for testCase in cases {
            let result = MarkdownRenderer().render(testCase.source)
            XCTAssertEqual(result.attributedString.string, testCase.rendered, testCase.source.debugDescription)
            XCTAssertEqual(result.codeBlockRanges, testCase.code, testCase.source.debugDescription)
        }
    }

    // MARK: - Editing block

    func testEditingBlockIsTheWholeFence() {
        let source = "Intro\n```\nx\n\n# y\n"
        let length = (source as NSString).length
        XCTAssertEqual(MarkdownBlock.editingBlock(in: source, at: 2), range(0, 6))
        for caret in 6...length {
            XCTAssertEqual(MarkdownBlock.editingBlock(in: source, at: caret), range(6, length - 6), "caret \(caret)")
        }
        let closed = "Intro\n```\nx\n\n```\nAfter"
        for caret in 6...16 {
            XCTAssertEqual(MarkdownBlock.editingBlock(in: closed, at: caret), range(6, 11), "caret \(caret)")
        }
        XCTAssertEqual(MarkdownBlock.editingBlock(in: closed, at: 18), range(17, 5))
        // A paragraph next to a fence stays out of the block.
        XCTAssertEqual(MarkdownBlock.editingBlock(in: "text\n```\nx\n```", at: 1), range(0, 5))
    }

    // MARK: - Render-mode edits round-trip

    /// Typing at every rendered position of an unclosed block, with the
    /// block stripped or shown raw, edits the source at the mapped position:
    /// the new render is the old one with the character inserted.
    func testRenderEditsInsideAnUnclosedBlockRoundTrip() throws {
        let renderer = MarkdownRenderer()
        for source in ["Intro\n\n```swift\nlet a = 1\n", "Intro\n\n```\nx\n\ny", "```\n", "```\nx", "Intro\n```"] {
            let nsSource = source as NSString
            let block = try XCTUnwrap(codeBlocks(source).first, source.debugDescription)
            for raw in [false, true] {
                let editing: NSRange? = raw ? MarkdownBlock.editingBlock(in: source, at: NSMaxRange(block)) : nil
                let before = renderer.render(source, editingBlockRange: editing)
                let rendered = before.attributedString.string as NSString
                // Typing into the opening fence's line would change the fence.
                let content = try XCTUnwrap(FencedCodeBlock(openingAt: block.location, in: nsSource)).content
                let codeStart = before.positionMap.renderedPosition(fromSource: content.location)
                // A block with no code shows nothing to type into until edited raw.
                guard raw || content.length > 0 else { continue }
                for position in codeStart...rendered.length {
                    let sourcePosition = before.positionMap.sourcePosition(fromRendered: position)
                    let edited = nsSource.replacingCharacters(in: range(sourcePosition, 0), with: "z")
                    let newEditing = editing.map { range($0.location, $0.length + 1) }
                    let after = renderer.render(edited, editingBlockRange: newEditing)
                    XCTAssertEqual(after.attributedString.string, rendered.replacingCharacters(in: range(position, 0), with: "z"),
                                   "\(source.debugDescription) raw \(raw) at \(position)")
                    XCTAssertEqual(after.positionMap.sourcePosition(fromRendered: position + 1), sourcePosition + 1,
                                   "\(source.debugDescription) raw \(raw) caret after \(position)")
                }
            }
        }
    }

    // MARK: - Performance

    private func seconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// ~2 MB with a `~~~~` fence near the top that nothing closes (the
    /// fixture's own fences are backticks) tokenizes and renders no slower
    /// than the same text with that fence closed at once.
    func testUnclosedFenceNearTheTopStaysFast() {
        let body = LargeMarkdownFixture.document(scale: 1)
        let unclosed = "# Title\n\n~~~~\n" + body
        let closed = "# Title\n\n~~~~\n~~~~\n" + body
        XCTAssertEqual(codeBlocks(unclosed).count, 1)
        let tokenizeUnclosed = seconds { _ = HighlightTokenizer().tokens(in: unclosed) }
        let tokenizeClosed = seconds { _ = HighlightTokenizer().tokens(in: closed) }
        let renderUnclosed = seconds { _ = MarkdownRenderer().render(unclosed) }
        let renderClosed = seconds { _ = MarkdownRenderer().render(closed) }
        print("UNCLOSED-FENCE-PERF tokenize unclosed \(tokenizeUnclosed) s, closed \(tokenizeClosed) s; render unclosed \(renderUnclosed) s, closed \(renderClosed) s")
        XCTAssertLessThan(tokenizeUnclosed, tokenizeClosed * 1.5 + 0.5)
        XCTAssertLessThan(renderUnclosed, renderClosed * 1.5 + 0.5)
    }
}
