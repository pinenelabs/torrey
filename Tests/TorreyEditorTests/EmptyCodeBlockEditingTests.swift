import Foundation
import XCTest
@testable import TorreyEditor

/// `MarkdownEditing.deletingEmptyCodeBlock` and `keepingCodeBlockLine`.
final class EmptyCodeBlockEditingTests: XCTestCase {
    private func apply(_ change: MarkdownEditing.Change, to text: String) -> String {
        (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
    }

    func testRemovesTheBlockAndOneDoubledBlankLine() throws {
        let cases: [(String, Int, String, Int)] = [
            ("Above\n\n```\n\n```\n\nBelow", 11, "Above\n\nBelow", 7),
            ("Above\n```\n\n```\nBelow", 10, "Above\nBelow", 6),
            ("Above\n\n```\n\n```\nBelow", 11, "Above\n\nBelow", 7),
            ("Above\n```\n\n```\n\nBelow", 10, "Above\n\nBelow", 6),
            ("Above\n\n```\n\n```", 11, "Above\n", 6),
            ("Above\n\n```\n\n```\n", 11, "Above\n", 6),
            ("```\n\n```\n\nBelow", 4, "Below", 0),
            ("```\n\n```", 4, "", 0),
            ("Above\r\n\r\n```\r\n\r\n```\r\n\r\nBelow", 14, "Above\r\n\r\nBelow", 9),
            ("Above\n\n```swift\n \t\n\n```\n\nBelow", 16, "Above\n\nBelow", 7),
        ]
        for (source, caret, expected, landing) in cases {
            for fencesShown in [true, false] {
                let change = try XCTUnwrap(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: fencesShown),
                                           source.debugDescription)
                XCTAssertEqual(apply(change, to: source), expected, source.debugDescription)
                XCTAssertEqual(change.selectionAfter, NSRange(location: landing, length: 0), source.debugDescription)
            }
        }
    }

    func testEveryCodeLinePositionCountsAndTheClosingLineByPresentation() {
        let source = "Above\n\n~~~\n  \n\n~~~\n\nBelow"
        let closing = 15
        for caret in [11, 12, 13, 14] {
            XCTAssertNotNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: true), "\(caret)")
            XCTAssertNotNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: false), "\(caret)")
        }
        XCTAssertNotNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: closing, fencesShown: true))
        XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: closing, fencesShown: false))
        XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: closing + 3, fencesShown: true))
        XCTAssertNotNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: closing + 3, fencesShown: false))
        // A lone empty line keeps its terminator when hidden: the closing line's end is below the block.
        XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: "```\n\n```\nB", caret: 8, fencesShown: false))
        // The opening fence and the lines around the block are ordinary.
        for caret in [0, 5, 7, 10, 22, 23] {
            XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: true), "\(caret)")
            XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: false), "\(caret)")
        }
    }

    func testBlocksWithCodeUnclosedBlocksAndPlainBlankLinesAreUntouched() {
        let cases: [(String, Int)] = [
            ("```\nx\n```", 4), ("```\n\nx\n```", 4), ("```\nx\n\n```", 6), ("```\n\n", 4), ("```\n\n~~~", 4),
            ("Above\n\nBelow", 6), ("```\n\n```\n\nBelow", 9), ("    ```\n\n    ```", 8),
        ]
        for (source, caret) in cases {
            for fencesShown in [true, false] {
                XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: caret, fencesShown: fencesShown),
                             source.debugDescription)
            }
        }
    }

    /// Fence lines inside a longer fence are that block's code. The first
    /// line is inline code, not an opening fence (its info string has backticks).
    func testLiteralFenceLinesInsideALongerFenceAreCode() {
        let source = "```sample```\n````\n```\n\n```\n````"
        for fencesShown in [true, false] {
            XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: 22, fencesShown: fencesShown))
        }
        XCTAssertNil(MarkdownEditing.keepingCodeBlockLine(deleting: NSRange(location: 22, length: 1), in: source))
        let nested = "````\n```\n\n```\n````"
        for fencesShown in [true, false] {
            XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: nested, caret: 9, fencesShown: fencesShown))
        }
    }

    func testFrontmatterBodyStart() throws {
        let source = "---\na: b\n---\n```\n\n```\n\nBelow"
        let change = try XCTUnwrap(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: 17, fencesShown: true, startingAt: 13))
        XCTAssertEqual(apply(change, to: source), "---\na: b\n---\n\nBelow")
        XCTAssertNil(MarkdownEditing.deletingEmptyCodeBlock(in: source, caret: 5, fencesShown: true, startingAt: 13))
    }

    func testKeepingCodeBlockLineOnlyForADeletionOfAllCode() {
        let source = "Above\n\n```swift\nlet x\nlet y\n```\n\nBelow"
        let code = (source as NSString).range(of: "let x\nlet y\n")
        XCTAssertEqual(MarkdownEditing.keepingCodeBlockLine(deleting: code, in: source),
                       NSRange(location: code.location, length: code.length - 1))
        for range in [NSRange(location: code.location, length: code.length - 1),
                      NSRange(location: code.location + 1, length: code.length - 1),
                      NSRange(location: code.location, length: 6),
                      NSRange(location: code.location - 1, length: code.length + 1),
                      NSRange(location: code.location, length: code.length + 3)] {
            XCTAssertNil(MarkdownEditing.keepingCodeBlockLine(deleting: range, in: source), "\(range)")
        }
        let crlf = "```\r\nx\r\n```"
        XCTAssertEqual(MarkdownEditing.keepingCodeBlockLine(deleting: NSRange(location: 5, length: 3), in: crlf),
                       NSRange(location: 5, length: 1))
        XCTAssertEqual(MarkdownEditing.keepingCodeBlockLine(deleting: NSRange(location: 4, length: 1), in: "```\n\n```"),
                       NSRange(location: 4, length: 0))
        XCTAssertNil(MarkdownEditing.keepingCodeBlockLine(deleting: NSRange(location: 4, length: 2), in: "```\nx\n"))
    }
}
