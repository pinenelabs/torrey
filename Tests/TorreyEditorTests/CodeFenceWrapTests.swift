import Foundation
import XCTest
@testable import TorreyEditor

/// `MarkdownEditing.wrappingLineInCodeFence`: a typed third backtick before
/// a line's text gives what Format → Code Block gives for that text.
final class CodeFenceWrapTests: XCTestCase {
    private func wrap(_ source: String, at caret: Int, startingAt bodyStart: Int = 0) -> (String, Int)? {
        guard let change = MarkdownEditing.wrappingLineInCodeFence(
            in: source, selection: NSRange(location: caret, length: 0), replacement: "`", startingAt: bodyStart) else { return nil }
        return ((source as NSString).replacingCharacters(in: change.range, with: change.replacement),
                change.selectionAfter?.location ?? -1)
    }

    func testWrapsTheRestOfTheLineLikeTheCodeBlockAction() throws {
        let cases: [(String, String, Int)] = [
            ("``Hello world", "```\nHello world\n```\n", 4),
            ("Intro\n``Hello world\n\nNext", "Intro\n```\nHello world\n```\n\nNext", 10),
            ("Intro\n\n``Hello\nNext", "Intro\n\n```\nHello\n```\nNext", 11),
            ("``say ```hi``` now\n", "````\nsay ```hi``` now\n````\n", 5),
            ("Intro\r\n``Hello\r\nNext", "Intro\r\n```\r\nHello\r\n```\r\nNext", 12),
            ("``Hello\n\n```swift\nlet x\n```\n", "```\nHello\n```\n\n```swift\nlet x\n```\n", 4),
        ]
        for (source, expected, caret) in cases {
            let ticks = NSMaxRange((source as NSString).range(of: "``"))
            let (result, selection) = try XCTUnwrap(wrap(source, at: ticks), source.debugDescription)
            XCTAssertEqual(result, expected, source.debugDescription)
            XCTAssertEqual(selection, caret, source.debugDescription)
            // The same source as Code Block applied to the line without the two backticks.
            let unwrapped = (source as NSString).replacingCharacters(in: NSRange(location: ticks - 2, length: 2), with: "")
            let block = MarkdownEditing.fencedBlock(in: unwrapped, selection: NSRange(location: ticks - 2, length: 0))
            XCTAssertEqual((unwrapped as NSString).replacingCharacters(in: block.range, with: block.replacement), expected)
        }
    }

    func testOtherBackticksStayLiteral() {
        let cases: [(String, Int)] = [
            ("``", 2), ("``   ", 2), ("x``Hello", 3), ("`Hello", 1), ("```Hello", 3), ("> ``Hello", 4),
            ("```\n``Hello\n```", 6), ("``Hello", 1), ("``Hello", 7),
            // Indented lines stay put: they may continue a list item.
            ("  ``Hello", 4), ("- Item\n    ``example", 13), ("- Item\n\t``example", 10),
            // Code inside a longer fence; the first line is inline code, not an opening fence.
            ("```sample```\n````\n``example\n````", 20),
        ]
        for (source, caret) in cases {
            XCTAssertNil(wrap(source, at: caret), "\(source.debugDescription) \(caret)")
        }
        XCTAssertNil(MarkdownEditing.wrappingLineInCodeFence(in: "``Hello", selection: NSRange(location: 2, length: 1), replacement: "`"))
        XCTAssertNil(MarkdownEditing.wrappingLineInCodeFence(in: "``Hello", selection: NSRange(location: 2, length: 0), replacement: "x"))
        XCTAssertNil(wrap("---\n``a\n---\n", at: 6, startingAt: 12))
        XCTAssertNotNil(wrap("---\na: b\n---\n``a", at: 15, startingAt: 13))
    }
}
