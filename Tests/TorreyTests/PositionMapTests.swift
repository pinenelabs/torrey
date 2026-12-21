//
//  PositionMapTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

final class PositionMapTests: XCTestCase {

    // MARK: - Empty / Identity

    func testEmptyRemovals() {
        let map = PositionMap(removals: [])
        XCTAssertEqual(map.renderedPosition(fromSource: 0), 0)
        XCTAssertEqual(map.renderedPosition(fromSource: 10), 10)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 0)
        XCTAssertEqual(map.sourcePosition(fromRendered: 10), 10)
    }

    func testSelectingAllIncludesAHiddenFinalLinePrefix() {
        let map = PositionMap(removals: [(0, 2), (8, 2)])
        let display: NSString = "Title\n"
        // The final source line consists only of a hidden quote prefix.
        XCTAssertEqual(map.clipboardSourceRange(for: NSRange(location: 0, length: display.length), in: display),
                       NSRange(location: 0, length: 10))
    }

    func testCompleteRowPastePrecedesHiddenPrefixForEveryLineEnding() {
        let map = PositionMap(removals: [(sourceOffset: 0, length: 2)])
        let caret = NSRange(location: 0, length: 0)
        for text in ["Before\n", "Before\r", "Before\r\n", "Before", "Before\r\nmore", ""] {
            let expected = NSRange(location: text.last?.isNewline == true ? 0 : 2, length: 0)
            XCTAssertEqual(map.clipboardSourceRange(for: caret, in: "Heading", pasting: text), expected)
            XCTAssertEqual(map.clipboardSourceRange(for: caret, in: "Heading", pasting: text,
                                                    codeBlockPanels: []), expected)
        }
    }

    func testClipboardSelectionOwnsOnlyCompleteRowBoundaries() {
        let source = "Intro\n## Heading **bold**\n> Next"
        let renderer = MarkdownRenderer()
        for rawBlock in [nil, (source as NSString).range(of: "Intro")] {
            let result = renderer.render(source, editingBlockRange: rawBlock)
            let display = result.attributedString.string as NSString
            for (shown, expected) in [("Heading bold", "## Heading **bold**"),
                                      ("Heading bold\n", "## Heading **bold**\n"),
                                      ("Head", "Head"), ("din", "din"), ("old", "old"),
                                      ("Next", "> Next")] {
                let range = display.range(of: shown)
                XCTAssertNotEqual(range.location, NSNotFound)
                let selection = result.positionMap.clipboardSourceRange(for: range, in: display)
                XCTAssertEqual((source as NSString).substring(with: selection), expected)
            }
        }
    }

    // MARK: - Heading: prefix removal only

    func testHeadingStrip() {
        // Source: "# Hello" (len 7) → Rendered: "Hello" (len 5)
        // Removal: "# " at source [0, 2)
        let map = PositionMap(removals: [(sourceOffset: 0, length: 2)])

        // Source 0 ("#") is inside removal → rendered 0 (clamped to removal boundary)
        XCTAssertEqual(map.renderedPosition(fromSource: 0), 0)
        // Source 2 ("H") → rendered 0
        XCTAssertEqual(map.renderedPosition(fromSource: 2), 0)
        // Source 5 ("l") → rendered 3
        XCTAssertEqual(map.renderedPosition(fromSource: 5), 3)

        // Rendered 0 → source 2 ("H")
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        // Rendered 3 → source 5 ("l")
        XCTAssertEqual(map.sourcePosition(fromRendered: 3), 5)
    }

    // MARK: - Bold: prefix + suffix removal

    func testBoldStrip() {
        // Source: "**bold**" (len 8) → Rendered: "bold" (len 4)
        // Removals: "**" at source [0, 2) and "**" at source [6, 8)
        let map = PositionMap(removals: [
            (sourceOffset: 0, length: 2),
            (sourceOffset: 6, length: 2)
        ])

        // Source 2 ("b") → rendered 0
        XCTAssertEqual(map.renderedPosition(fromSource: 2), 0)
        // Source 5 ("d") → rendered 3
        XCTAssertEqual(map.renderedPosition(fromSource: 5), 3)
        // Source 6 ("*") inside removal → rendered 4 (clamped)
        XCTAssertEqual(map.renderedPosition(fromSource: 6), 4)
        // Source 8 (past end) → rendered 4
        XCTAssertEqual(map.renderedPosition(fromSource: 8), 4)

        // Rendered 0 ("b") → source 2
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        // Rendered 3 ("d") → source 5
        XCTAssertEqual(map.sourcePosition(fromRendered: 3), 5)
    }

    // MARK: - Multiple tokens

    func testHeadingPlusBold() {
        // Source: "# **bold**" (len 10) → Rendered: "bold" (len 4)
        // Removals: "# " at [0,2), "**" at [2,4), "**" at [8,10)
        let map = PositionMap(removals: [
            (sourceOffset: 0, length: 2),
            (sourceOffset: 2, length: 2),
            (sourceOffset: 8, length: 2)
        ])

        // Source 4 ("b") → rendered 0
        XCTAssertEqual(map.renderedPosition(fromSource: 4), 0)
        // Source 7 ("d") → rendered 3
        XCTAssertEqual(map.renderedPosition(fromSource: 7), 3)
        // Source 10 (past end) → rendered 4
        XCTAssertEqual(map.renderedPosition(fromSource: 10), 4)

        // Rendered 0 ("b") → source 4
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 4)
        // Rendered 3 ("d") → source 7
        XCTAssertEqual(map.sourcePosition(fromRendered: 3), 7)
    }

    // MARK: - Unsorted removals

    func testUnsortedRemovals() {
        // Removals provided out of order should produce same results
        let map = PositionMap(removals: [
            (sourceOffset: 6, length: 2),
            (sourceOffset: 0, length: 2)
        ])

        // Same as bold test
        XCTAssertEqual(map.renderedPosition(fromSource: 2), 0)
        XCTAssertEqual(map.renderedPosition(fromSource: 5), 3)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        XCTAssertEqual(map.sourcePosition(fromRendered: 3), 5)
    }

    // MARK: - Range conversion

    func testSourceRangeFromRendered() {
        // Source: "# Hello" → Rendered: "Hello"
        // Removal: [0, 2)
        let map = PositionMap(removals: [(sourceOffset: 0, length: 2)])

        // Rendered "Hel" (0, 3) → source "Hel" (2, 3)
        let sourceRange = map.sourceRange(fromRendered: NSRange(location: 0, length: 3))
        XCTAssertEqual(sourceRange.location, 2)
        XCTAssertEqual(sourceRange.length, 3)
    }

    func testSourceRangeSpanningMultipleRemovals() {
        // Source: "**a** **b**" (len 11) → Rendered: "a b" (len 3)
        // Kept positions: 2("a"), 5(" "), 8("b")
        // Removals: [0,2), [3,5), [6,8), [9,11)
        let map = PositionMap(removals: [
            (sourceOffset: 0, length: 2),   // leading **
            (sourceOffset: 3, length: 2),   // trailing **
            (sourceOffset: 6, length: 2),   // leading **
            (sourceOffset: 9, length: 2)    // trailing **
        ])

        // Rendered "a b" full range (0, 3):
        // - start: rendered 0 → source 2 ("a") [downstream affinity]
        // - end: rendered 3 → source 9 (before trailing **) [upstream affinity]
        // This preserves surrounding syntax: "**" + replacement + "**"
        let sourceRange = map.sourceRange(fromRendered: NSRange(location: 0, length: 3))
        XCTAssertEqual(sourceRange.location, 2)
        XCTAssertEqual(sourceRange.location + sourceRange.length, 9)
    }

    // MARK: - Round-trip

    func testRoundTripSourceRenderedSource() {
        // Removal at source [5, 8): 3 chars removed
        let map = PositionMap(removals: [(sourceOffset: 5, length: 3)])

        // Position before removal
        let rendered0 = map.renderedPosition(fromSource: 0)
        XCTAssertEqual(map.sourcePosition(fromRendered: rendered0), 0)

        // Position after removal
        let rendered10 = map.renderedPosition(fromSource: 10)
        XCTAssertEqual(map.sourcePosition(fromRendered: rendered10), 10)
    }

    func testRoundTripBold() {
        let map = PositionMap(removals: [
            (sourceOffset: 0, length: 2),
            (sourceOffset: 6, length: 2)
        ])

        // "b" at source 2 → rendered 0 → source 2
        let r = map.renderedPosition(fromSource: 2)
        XCTAssertEqual(r, 0)
        XCTAssertEqual(map.sourcePosition(fromRendered: r), 2)

        // "d" at source 5 → rendered 3 → source 5
        let r2 = map.renderedPosition(fromSource: 5)
        XCTAssertEqual(r2, 3)
        XCTAssertEqual(map.sourcePosition(fromRendered: r2), 5)
    }

    // MARK: - Integration with SyntaxStripper

    func testEmptyListMarkerPreservesFollowingLineAndCaretRoundTrip() {
        for newline in ["\n", "\r\n", "\r"] {
            for marker in ["- ", "* ", "+ ", "1) ", "  - ", "-\t"] {
                let source = marker + newline + newline + "Following"
                let tokens = HighlightTokenizer().tokens(in: source)
                let list = tokens.filter { $0.kind == .list }
                XCTAssertEqual(list.count, 1)
                XCTAssertEqual(list.first?.range, NSRange(location: 0, length: marker.utf16.count))
                let result = SyntaxStripper().strip(markdown: source, tokens: tokens)
                let cursor = result.positionMap.renderedPosition(fromSource: marker.utf16.count)
                XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: cursor), marker.utf16.count)
                XCTAssertEqual((result.cleanedText as NSString).substring(from: cursor), newline + newline + "Following")
            }
            XCTAssertFalse(HighlightTokenizer().tokens(in: "-" + newline + "Following").contains { $0.kind == .list })
        }
    }

    func testStripperHeadingPositionMap() {
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()
        let source = "# Hello"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)

        XCTAssertEqual(result.cleanedText, "Hello")

        // Rendered 0 → source position after "# "
        let sourcePos = result.positionMap.sourcePosition(fromRendered: 0)
        XCTAssertEqual(sourcePos, 2)
    }

    func testStripperBoldPositionMap() {
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()
        let source = "**bold**"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)

        XCTAssertEqual(result.cleanedText, "bold")

        let map = result.positionMap
        // "b" at rendered 0 → source 2
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        // "d" at rendered 3 → source 5
        XCTAssertEqual(map.sourcePosition(fromRendered: 3), 5)
        // End of rendered (4) → source 8 (past closing **)
        XCTAssertEqual(map.sourcePosition(fromRendered: 4), 8)
    }

    func testInlineCodePaddingOnlyHidesSpacesBesideLiteralBackticks() {
        for (source, visible, first) in [("`` ` ``", "`", 3), ("`` `a ``", "`a", 3),
                                         ("`` a` ``", "a`", 3), ("` a `", " a ", 1),
                                         ("``  ``", "  ", 2), ("`` a`b ``", " a`b ", 2)] {
            let tokens = HighlightTokenizer().tokens(in: source)
            let result = SyntaxStripper().strip(markdown: source, tokens: tokens)
            XCTAssertEqual(result.cleanedText, visible, source)
            for i in 0..<visible.utf16.count {
                XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: i), first + i, source)
            }
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: visible.utf16.count),
                           source.utf16.count, source)
        }
    }

    func testStripperDoubleBacktickInlineCodePositionMap() {
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()
        let source = "``code``"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)

        XCTAssertEqual(result.cleanedText, "code")

        let map = result.positionMap
        // "c" at rendered 0 → source 2 (after opening ``)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), 2)
        // End of rendered (4) → source 8 (past closing ``)
        XCTAssertEqual(map.sourcePosition(fromRendered: 4), 8)
    }

    func testStripperEndPositionsMatch() {
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()
        let source = "**bold**"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)

        // End of source → end of rendered
        let endRendered = result.positionMap.renderedPosition(fromSource: (source as NSString).length)
        XCTAssertEqual(endRendered, (result.cleanedText as NSString).length)
    }

    // MARK: - renderedRange(fromSource:)

    func testRenderedRangeFromSource() {
        // Source: "# Hello" → Rendered: "Hello"
        // Removal: [0, 2)
        let map = PositionMap(removals: [(sourceOffset: 0, length: 2)])

        // Source "Hel" (2, 3) → rendered "Hel" (0, 3)
        let rendered = map.renderedRange(fromSource: NSRange(location: 2, length: 3))
        XCTAssertEqual(rendered.location, 0)
        XCTAssertEqual(rendered.length, 3)
    }

    func testRenderedRangeFromSourceBold() {
        // Source: "**bold**" (len 8) → Rendered: "bold" (len 4)
        // Removals: [0,2), [6,8)
        let map = PositionMap(removals: [
            (sourceOffset: 0, length: 2),
            (sourceOffset: 6, length: 2)
        ])

        // Source "bold" (2, 4) → rendered "bold" (0, 4)
        let rendered = map.renderedRange(fromSource: NSRange(location: 2, length: 4))
        XCTAssertEqual(rendered.location, 0)
        XCTAssertEqual(rendered.length, 4)
    }

    // MARK: - WYSIWYG Edit Simulation

    func testWYSIWYGEditCycle() {
        // Simulate the WYSIWYG edit loop: type a character in rendered text,
        // translate to source, apply edit, re-render, verify cursor position.
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()

        // Source: "# Hello" → Rendered: "Hello"
        let source = "# Hello"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)
        XCTAssertEqual(result.cleanedText, "Hello")

        let map = result.positionMap

        // User places cursor at rendered position 5 (end of "Hello")
        // and types "!" — rendered edit range is (5, 0) with replacement "!"
        let editRange = NSRange(location: 5, length: 0)
        let sourceRange = map.sourceRange(fromRendered: editRange)

        // Source position should be 7 (end of "# Hello")
        XCTAssertEqual(sourceRange.location, 7)
        XCTAssertEqual(sourceRange.length, 0)

        // Apply edit to source
        let nsSource = source as NSString
        let newSource = nsSource.replacingCharacters(in: sourceRange, with: "!")
        XCTAssertEqual(newSource, "# Hello!")

        // Re-render and verify
        let newTokens = tokenizer.tokens(in: newSource)
        let newResult = stripper.strip(markdown: newSource, tokens: newTokens)
        XCTAssertEqual(newResult.cleanedText, "Hello!")

        // New cursor position: source 8 → rendered should be 6
        let newSourceCursorPos = sourceRange.location + 1  // after "!"
        let newRenderedCursor = newResult.positionMap.renderedPosition(fromSource: newSourceCursorPos)
        XCTAssertEqual(newRenderedCursor, 6)
    }

    func testComposedDisplayMapPreservesSelectionAffinities() {
        let source = "# One\n\n**Two**"
        let stripped = SyntaxStripper().strip(markdown: source, tokens: HighlightTokenizer().tokens(in: source))
        let compact = stripped.positionMap.followed(by: PositionMap(edits: [(sourceOffset: 3, sourceLength: 2, renderedLength: 1)]))
        XCTAssertEqual(compact.renderedPosition(fromSource: 9), 4)
        XCTAssertEqual(compact.sourceRange(fromRendered: NSRange(location: 4, length: 3)), NSRange(location: 9, length: 3))
        XCTAssertEqual(compact.sourcePosition(fromRendered: 7), 14)
        XCTAssertEqual(compact.sourcePosition(fromRendered: 7, upstream: true), 12)
    }

    func testWYSIWYGDeleteInBold() {
        // Simulate deleting a character inside bold text
        let stripper = SyntaxStripper()
        let tokenizer = HighlightTokenizer()

        // Source: "**bold**" → Rendered: "bold"
        let source = "**bold**"
        let tokens = tokenizer.tokens(in: source)
        let result = stripper.strip(markdown: source, tokens: tokens)
        XCTAssertEqual(result.cleanedText, "bold")

        let map = result.positionMap

        // User deletes "l" at rendered position 2 — range (2, 1)
        let editRange = NSRange(location: 2, length: 1)
        let sourceRange = map.sourceRange(fromRendered: editRange)

        // Should map to source (4, 1) — the "l" at source position 4
        XCTAssertEqual(sourceRange.location, 4)
        XCTAssertEqual(sourceRange.length, 1)

        // Apply deletion
        let nsSource = source as NSString
        let newSource = nsSource.replacingCharacters(in: sourceRange, with: "")
        XCTAssertEqual(newSource, "**bod**")

        // Re-render and verify
        let newTokens = tokenizer.tokens(in: newSource)
        let newResult = stripper.strip(markdown: newSource, tokens: newTokens)
        XCTAssertEqual(newResult.cleanedText, "bod")

        // Cursor at source position 4 → rendered 2
        let newRenderedCursor = newResult.positionMap.renderedPosition(fromSource: sourceRange.location)
        XCTAssertEqual(newRenderedCursor, 2)
    }
}
