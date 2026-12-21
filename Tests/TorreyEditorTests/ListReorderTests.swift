import XCTest
import Foundation
import TorreySyntax
@testable import TorreyEditor

/// Every list item, at every depth, is its own reorderable row (as in Lists mode).
final class ListReorderDocumentTests: XCTestCase {
    private func rows(_ source: String, frontmatter: Bool = false) -> [String] {
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: frontmatter)
        return document.ranges.map { (source as NSString).substring(with: $0) }
    }

    func testEveryItemAtEveryDepthIsARowAndItsContinuationsStayWithIt() {
        XCTAssertEqual(rows("- a\n  - b\n    - c\n- d"), ["- a", "  - b", "    - c", "- d"])
        XCTAssertEqual(rows("1. a\n   1. b\n2. c"), ["1. a", "   1. b", "2. c"])
        XCTAssertEqual(rows("- [ ] a\n- [x] b"), ["- [ ] a", "- [x] b"])
        XCTAssertEqual(rows("- a\n  continued\n- b\n  ```\n  code\n  ```\n- c"),
                       ["- a\n  continued", "- b\n  ```\n  code\n  ```", "- c"])
        XCTAssertEqual(rows("- a\n\n  second paragraph\n- b"), ["- a\n\n  second paragraph", "- b"])
        // A container inside an item is not entered: the nested list stays in the quote's row.
        XCTAssertEqual(rows("- a\n  > q\n  > - inner\n- b"), ["- a\n  > q\n  > - inner", "- b"])
        XCTAssertEqual(rows("> - x\n> - y"), ["> - x\n> - y"])
        XCTAssertEqual(rows("- a\n\n- b\n\n- c"), ["- a", "- b", "- c"])
    }

    func testRowsMatchListsMode() throws {
        for source in ["- a\n  - b\n- c\n- d", "1. a\n2. b\n   - c\n3. d", "- [ ] a\n- [x] b\n  - c"] {
            let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
            let lists = MarkdownListDocument(source)
            XCTAssertEqual(document.ranges, lists.rows.map(\.range), source)
            let count = lists.rows.count
            for index in 0..<count {
                for destination in 0...count {
                    let mine = document.moving(index, before: destination == count ? nil : destination)?.text
                    XCTAssertEqual(mine, lists.movingRow(at: index, to: destination)?.text, "\(source): \(index) -> \(destination)")
                }
            }
        }
    }

    /// `source` with `from` moved before `to` (nil: the end), rows counted from 0; the source and
    /// expectation are written with LF and converted to each newline convention.
    private func assertMove(_ source: String, _ from: Int, _ to: Int?, _ expected: String,
                            newlines: [String] = ["\n"], file: StaticString = #filePath, line: UInt = #line) {
        for newline in newlines {
            func convert(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: newline) }
            let document = ParagraphReorderDocument(convert(source), recognizesFrontmatter: false)
            XCTAssertEqual(document.moving(from, before: to)?.text, convert(expected),
                           "\(source.debugDescription) \(from) -> \(String(describing: to))", file: file, line: line)
        }
    }

    func testListsMovesPreserveWhitespaceBetweenRowsThatStayTogether() throws {
        for newline in ["\n", "\r\n", "\r"] {
            let source = ["- a", "- b", "  ", "- c", "- d"].joined(separator: newline)
            let moved = try XCTUnwrap(MarkdownListDocument(source).movingRow(at: 0, to: 4))
            let expected = ["- b", "  ", "- c", "- d", "- a"].joined(separator: newline)
            XCTAssertEqual(moved.text, expected)
            XCTAssertEqual(moved.selection, (expected as NSString).range(of: "- a").location)
        }
    }

    func testUntouchedNeighboursKeepTheirSeparator() {
        let all = ["\n", "\r\n", "\r"]
        let source = "Intro\n\n- a\n- b\n- c\n\nOutro\n"
        assertMove(source, 1, nil, "Intro\n\n- b\n- c\n\nOutro\n\n- a\n", newlines: all)
        assertMove(source, 1, 4, "Intro\n\n- b\n- c\n- a\n\nOutro\n", newlines: all)
        assertMove(source, 3, 1, "Intro\n\n- c\n- a\n- b\n\nOutro\n", newlines: all)
        assertMove(source, 3, 0, "- c\n\nIntro\n\n- a\n- b\n\nOutro\n", newlines: all)
        assertMove(source, 4, 2, "Intro\n\n- a\n\nOutro\n\n- b\n- c\n", newlines: all)
        assertMove(source, 0, 4, "- a\n- b\n- c\n\nIntro\n\nOutro\n", newlines: all)
        assertMove(source, 0, nil, "- a\n- b\n- c\n\nOutro\n\nIntro\n", newlines: all)
        // Without a final newline.
        assertMove("Intro\n\n- a\n- b\n- c\n\nOutro", 1, nil, "Intro\n\n- b\n- c\n\nOutro\n\n- a", newlines: all)
        // A paragraph moved across a list does not open a gap inside it.
        assertMove("P\n\n- a\n- b\n- c\n\nQ", 0, 4, "- a\n- b\n- c\n\nP\n\nQ", newlines: all)
        assertMove("Line1\nLine2\n\nPara", 2, 0, "Para\n\nLine1\nLine2", newlines: all)
        assertMove("# Title\n\n- a\n- b", 0, nil, "- a\n- b\n\n# Title", newlines: all)
        assertMove("Intro\n\n- only\n\nOutro\n\n- m", 3, 2, "Intro\n\n- only\n- m\n\nOutro", newlines: all)
        assertMove("- a\n\n- b\n\n- c", 0, nil, "- b\n\n- c\n\n- a", newlines: all)
    }

    func testBackslashHardBreaksDoNotDisturbRows() {
        XCTAssertEqual(rows("- a\\\nb\n- c\\\n  d\n  - e\\\n  f\n- g"),
                       ["- a\\\nb", "- c\\\n  d", "  - e\\\n  f", "- g"])
        XCTAssertEqual(rows("Intro\n\n1. x\\\n   y\n2. z"), ["Intro", "1. x\\\n   y", "2. z"])
    }

    func testReorderWithinTightLooseAndNewlineVariants() throws {
        XCTAssertEqual(try XCTUnwrap(ParagraphReorderDocument("- a\n- b\n- c", recognizesFrontmatter: false).moving(2, before: 0)).text,
                       "- c\n- a\n- b")
        XCTAssertEqual(try XCTUnwrap(ParagraphReorderDocument("- a\n\n- b\n\n- c", recognizesFrontmatter: false).moving(0, before: nil)).text,
                       "- b\n\n- c\n\n- a")
        for newline in ["\n", "\r\n", "\r"] {
            for trailing in ["", newline] {
                let source = ["- a", "  - b", "- c"].joined(separator: newline) + trailing
                let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
                XCTAssertEqual(document.ranges.count, 3)
                let moved = try XCTUnwrap(document.moving(0, before: nil))
                XCTAssertEqual(moved.text, ["  - b", "- c", "- a"].joined(separator: newline) + trailing)
                XCTAssertEqual((moved.text as NSString).substring(with: moved.selection), "- a")
            }
        }
    }

    func testOrderedItemsKeepTheirAuthoredNumbers() throws {
        // Lists mode does not renumber after a move either: the numbers are left as authored.
        let document = ParagraphReorderDocument("1. a\n2. b\n3. c", recognizesFrontmatter: false)
        XCTAssertEqual(try XCTUnwrap(document.moving(2, before: 0)).text, "3. c\n1. a\n2. b")
    }

    func testTaskItemsMove() throws {
        let document = ParagraphReorderDocument("- [ ] a\n- [x] b", recognizesFrontmatter: false)
        XCTAssertEqual(try XCTUnwrap(document.moving(1, before: 0)).text, "- [x] b\n- [ ] a")
    }

    func testParagraphDraggedIntoAListGainsBlankLinesInsteadOfBecomingAContinuation() throws {
        for newline in ["\n", "\r\n", "\r"] {
            let lines = ["- a", "- b", "", "Para"]
            let source = lines.joined(separator: newline)
            let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
            XCTAssertEqual(document.ranges.count, 3)
            let moved = try XCTUnwrap(document.moving(2, before: 1))
            XCTAssertEqual(moved.text, ["- a", "", "Para", "", "- b"].joined(separator: newline))
            XCTAssertEqual((moved.text as NSString).substring(with: moved.selection), "Para")
        }
    }

    func testItemDraggedOutNextToAParagraphGainsABlankLine() throws {
        let document = ParagraphReorderDocument("- a\n- b\n\nPara", recognizesFrontmatter: false)
        let moved = try XCTUnwrap(document.moving(0, before: nil))
        XCTAssertEqual(moved.text, "- b\n\nPara\n\n- a")
        XCTAssertEqual((moved.text as NSString).substring(with: moved.selection), "- a")
    }

    func testRepairNeverWeakensValidation() {
        // The ordered item would stop being a list after single-return prose; a blank line repairs it.
        let ordered = ParagraphReorderDocument("Alpha\n\n2. Item\n\nBeta\nGamma", recognizesFrontmatter: false)
        XCTAssertEqual(ordered.moving(1, before: 3)?.text, "Alpha\n\nBeta\n\n2. Item\n\nGamma")
        // A four-space child at the top of the document is an indented code block: no blank line helps.
        let child = ParagraphReorderDocument("Intro\n\n- a\n    - b\n- c", recognizesFrontmatter: false)
        XCTAssertEqual(child.ranges.count, 4)
        XCTAssertNil(child.moving(2, before: 0))
        // Moved among its own list it stays a nested item.
        XCTAssertEqual(child.moving(2, before: nil)?.text, "Intro\n\n- a\n- c\n    - b")
    }

    func testSeparatorHoldingADefinitionIsNeitherLostNorDoubled() {
        let source = "[x]\n\n[x]: /old\n\nB\n\nC"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        XCTAssertEqual(document.ranges.count, 3)
        XCTAssertEqual(document.moving(0, before: 2)?.text, "B\n\n[x]: /old\n\n[x]\n\nC")
        XCTAssertEqual(document.moving(2, before: 1)?.text, "[x]\n\n[x]: /old\n\nC\n\nB")
    }

    func testDefinitionBetweenRowsStillReordersOtherRows() {
        let document = ParagraphReorderDocument("A\n\n[x]: /old\n\nB\n\nC", recognizesFrontmatter: false)
        XCTAssertEqual(document.ranges.count, 3)
        XCTAssertEqual(document.moving(2, before: 1)?.text, "A\n\n[x]: /old\n\nC\n\nB")
    }

    func testDefinitionAfterTheLastRowKeepsTheNeighbourModel() {
        let tail = "\n\n[x]: /d\n"
        let source = "Intro\n\n- a\n- b\n- c\n\nOutro" + tail
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        XCTAssertEqual(document.moving(1, before: nil)?.text, "Intro\n\n- b\n- c\n\nOutro\n\n- a" + tail)
        XCTAssertEqual(document.moving(0, before: nil)?.text, "- a\n- b\n- c\n\nOutro\n\nIntro" + tail)
    }

    func testBlocksAfterANestedListBelongToTheOuterItem() {
        let source = "- A\n  - Child\n\n  A's note\n- B"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        XCTAssertEqual(document.ranges.map { (source as NSString).substring(with: $0) },
                       ["- A", "  - Child", "  A's note", "- B"])
        XCTAssertEqual(document.moving(1, before: nil)?.text, "- A\n\n  A's note\n- B\n  - Child")
    }

    func testMoveCannotTurnIndentedCodeIntoAParagraph() {
        let source = "- A\n     - Child\n\n      tail\n\n100. B"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        // `tail` stays indented code inside `A`; the child lands under `100. B`.
        XCTAssertEqual(document.moving(1, before: nil)?.text, "- A\n\n      tail\n\n100. B\n     - Child")
        XCTAssertNotEqual(document.moving(1, before: nil)?.text, "- A\n\n100. B\n\n     - Child\n\n      tail")
    }

    func testEmphasisSpanAcrossALineBreakStaysOneRow() {
        XCTAssertEqual(rows("*start\nend*\nplain"), ["*start\nend*", "plain"])
        XCTAssertEqual(rows("**start\nend**\nplain"), ["**start\nend**", "plain"])
    }

    func testFrontmatterStaysPut() throws {
        let prefix = "---\ntitle: Test\n---\n\n"
        let document = ParagraphReorderDocument(prefix + "- a\n- b\n\nPara", recognizesFrontmatter: true)
        XCTAssertEqual(document.ranges.count, 3)
        XCTAssertEqual(try XCTUnwrap(document.moving(1, before: 0)).text, prefix + "- b\n- a\n\nPara")
    }

    func testPhotoBlocksAndEmbedsStillMoveAsBefore() throws {
        for (photo, embeds) in [("![P](p.jpg)", false), ("![[p.png]]", true)] {
            let source = "- a\n- b\n\n\(photo)\n\nTail"
            let document = ParagraphReorderDocument(source, recognizesFrontmatter: false, recognizesObsidianEmbeds: embeds)
            XCTAssertEqual(document.ranges.count, 4, photo)
            // Between two items, a photo needs blank lines to stay a photo.
            XCTAssertEqual(document.moving(2, before: 1)?.text, "- a\n\n\(photo)\n\n- b\n\nTail", photo)
            // Plain moves around prose are untouched.
            XCTAssertEqual(document.moving(2, before: nil)?.text, "- a\n- b\n\nTail\n\n\(photo)", photo)
        }
    }

    /// `preservesReorderedBlocks` for `result`, given the intended order of `source`'s public rows.
    private func preserves(_ result: String, from source: String, order: [Int]) -> Bool {
        let ranges = MarkdownImageParser.reorderableBlockRanges(in: source, recognizesFrontmatter: false)
        return MarkdownImageParser.preservesReorderedBlocks(result, from: source, recognizesFrontmatter: false,
                                                            reordering: (ranges, order))
    }

    func testIdenticalLinesSwappingKindsAreRefusedInOrder() {
        let source = "100. Wide\n- A\n     - One\n\n      tail\n\n101. Other\n     - Two\n\n      tail"
        let bad = "100. Wide\n     - One\n\n      tail\n\n101. Other\n- A\n     - Two\n\n      tail"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        let count = document.ranges.count
        var order = Array(0..<count); order.remove(at: 1); order.insert(1, at: 4)
        XCTAssertFalse(preserves(bad, from: source, order: order))
        XCTAssertNil(document.moving(1, before: 5))
    }

    func testParsedContentOfANestedBlockMustSurvive() {
        let source = "- A\n\n     100. Child\n\n        pass\n\n1. B"
        let bad = "- A\n\n     100. Child\n\n1. B\n\n        pass"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        let count = document.ranges.count
        var order = Array(0..<count); order.remove(at: 3); order.insert(3, at: 2)
        XCTAssertFalse(preserves(bad, from: source, order: order))
        XCTAssertNil(document.moving(3, before: 2))
    }

    func testOrderedCheckAcceptsMovesWithDuplicateRowTexts() throws {
        let source = "- x\n- x\n- y"
        XCTAssertTrue(preserves("- y\n- x\n- x", from: source, order: [2, 0, 1]))
        XCTAssertFalse(preserves("- x\n- y\n- x", from: source, order: [2, 0, 1]))
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        XCTAssertEqual(try XCTUnwrap(document.moving(2, before: 0)).text, "- y\n- x\n- x")
    }

    func testMultilineStrikethroughInAnItemReorders() throws {
        let document = ParagraphReorderDocument("- ~~a\n  b~~\n- c", recognizesFrontmatter: false)
        XCTAssertEqual(try XCTUnwrap(document.moving(1, before: 0)).text, "- c\n- ~~a\n  b~~")
    }

}

#if os(macOS)
import AppKit

@MainActor final class ListReorderEditorTests: XCTestCase {
    @available(macOS 27, *)
    private func overlay(_ source: String, mode: EditorMode, reordering: Bool = true,
                         size: NSSize = NSSize(width: 700, height: 1000)) -> (MacEditorViewController, NSWindow, ParagraphReorderHostingView?) {
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        c.recognizesFrontmatter = false; c.text = source; c.showSyntaxForActiveBlock = false
        c.allowsParagraphReordering = reordering
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = c
        w.setContentSize(size)
        c.view.frame = NSRect(origin: .zero, size: size)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.setMode(mode)
        let v = c.listsEditor
        v.enclosingScrollView?.frame = NSRect(origin: .zero, size: size)
        v.setFrameSize(size)
        v.textContainer?.containerSize = NSSize(width: v.bounds.width - 2 * v.textContainerInset.width, height: CGFloat.greatestFiniteMagnitude)
        v.performWithoutScrolling {}
        c.refreshParagraphReorderLayer()
        return (c, w, v.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
    }

    @available(macOS 27, *)
    func testEveryListItemGetsAnOverlayRowInAllThreeModes() throws {
        let wrapped = "- " + String(repeating: "wrapped words ", count: 30) + "\n- short"
        let cases: [(String, Int)] = [
            ("- a\n- b\n- c", 3), ("- a\n\n- b\n\n- c", 3), ("- a\n  - b\n    - c\n- d", 4), (wrapped, 2),
            ("- [ ] a\n- [x] b", 2), ("1. a\n2. b\n3. c", 3), ("1. a\n   1. b\n2. c", 3), ("- a\n-\n- c", 3),
            ("# Title\n\n- a\n- b\n\nAfter", 4),
        ]
        for mode in [EditorMode.text, .highlight, .render] {
            for (source, count) in cases {
                let (c, w, host) = overlay(source, mode: mode); defer { c.finishEditingSession(); w.close() }
                let host2 = try XCTUnwrap(host, "\(mode) \(source)")
                XCTAssertFalse(host2.isHidden, "\(mode) \(source)")
                XCTAssertEqual(host2.presentation.rows.count, count, "\(mode) \(source)")
                XCTAssertEqual(host2.presentation.rows.map(\.frame.minY), host2.presentation.rows.map(\.frame.minY).sorted(), "\(mode) \(source)")
            }
        }
        let (c, w, host) = overlay(wrapped, mode: .render); defer { c.finishEditingSession(); w.close() }
        let rows = try XCTUnwrap(host).presentation.rows
        XCTAssertGreaterThan(rows[0].frame.height, rows[1].frame.height * 2)
    }

    @available(macOS 27, *)
    func testDraggingAnItemMovesOnlyThatItemAsOneUndoStep() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let source = "- a\n  - b\n- c"
            let (c, w, host) = overlay(source, mode: mode); defer { c.finishEditingSession(); w.close() }
            let undo = try XCTUnwrap(c.listsEditor.undoManager); undo.groupsByEvent = false
            let move = try XCTUnwrap(try XCTUnwrap(host).presentation.move)
            XCTAssertTrue(move(2, 0), "\(mode)")
            XCTAssertEqual(c.text, "- c\n- a\n  - b", "\(mode)")
            undo.undo(); XCTAssertEqual(c.text, source, "\(mode)")
        }
    }

    @available(macOS 27, *)
    func testReorderingWorksWithImagesOff() throws {
        let source = "Alpha\n\n- a\n- b"
        let (c, w, host) = overlay(source, mode: .render); defer { c.finishEditingSession(); w.close() }
        XCTAssertFalse(c.imagesEnabled)
        let model = try XCTUnwrap(host).presentation
        XCTAssertEqual(model.rows.count, 3)
        XCTAssertTrue(try XCTUnwrap(model.move)(2, 1))
        XCTAssertEqual(c.text, "Alpha\n\n- b\n- a")
    }

    @available(macOS 27, *)
    func testReorderingOffLeavesNoHandlesNoInsetAndPhotosStillDragByTheirBody() throws {
        let source = "Above\n![alt](photo.jpg)\nMiddle\nLast\nTail"
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        c.listsEditor.photoGapAnimationsEnabled = false
        c.showStatusBar = false; c.showSyntaxForActiveBlock = false; c.recognizesFrontmatter = false
        c.imagesEnabled = true
        c.imageDestinationAllowed = { $0 == "photo.jpg" }
        c.imageProvider = { _ in NSImage(size: NSSize(width: 600, height: 300)) }
        c.text = source
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = c
        defer { c.finishEditingSession(); w.close() }
        c.setMode(.render)
        c.allowsPhotoReordering = true; c.allowsParagraphReordering = false; c.flowParagraphsInRender = false
        w.setContentSize(NSSize(width: 700, height: 600))
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
        let v = c.listsEditor
        let withoutHandles = v.textContainerInset.width
        c.allowsParagraphReordering = true
        XCTAssertEqual(v.textContainerInset.width, withoutHandles + 8 + ParagraphDragRow.horizontalMargin)
        c.allowsParagraphReordering = false
        XCTAssertEqual(v.textContainerInset.width, withoutHandles)
        c.refreshParagraphReorderLayer()
        XCTAssertTrue(v.subviews.compactMap { $0 as? ParagraphReorderHostingView }.allSatisfy(\.isHidden), "No handles")
        let scroll = try XCTUnwrap(v.enclosingScrollView)
        scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        v.setFrameSize(NSSize(width: 700, height: 1000))
        v.textContainer?.containerSize = NSSize(width: 668, height: CGFloat.greatestFiniteMagnitude)
        scroll.contentView.scroll(to: .zero)
        v.performWithoutScrolling {}
        let photo = (v.string as NSString).range(of: "\u{FFFC}")
        let center = try XCTUnwrap(v.boundingRect(for: photo))
        XCTAssertEqual(v.photoAtPoint?(NSPoint(x: center.midX, y: center.midY)), photo, "The body hit-tests as a photo without the overlay")
        v.onPhotoPointerDown?(photo)
        for word in ["Last", "Above", "Tail"] {
            let range = (v.string as NSString).range(of: word)
            let rect = try XCTUnwrap(v.insertionRect(at: range.location))
            v.onPhotoDrag?(NSPoint(x: 200, y: rect.minY), false)
            v.advancePhotoGapAnimation(fraction: 1)
            v.advancePhotoDropGapAnimation(fraction: 0.5)
            XCTAssertEqual(c.text, source)
        }
        v.advancePhotoDropGapAnimation(fraction: 1)
        let marker = try XCTUnwrap(v.photoDropIndicator)
        v.onPhotoDrag?(NSPoint(x: 200, y: marker.midY), true)
        v.advancePhotoGapAnimation(fraction: 1)
        XCTAssertEqual(c.text, "Above\nMiddle\nLast\n![alt](photo.jpg)\nTail")
    }
}
#endif
