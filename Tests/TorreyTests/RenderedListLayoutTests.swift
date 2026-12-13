#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

final class RenderedListLayoutTests: XCTestCase {
    func testSharedColumnsPreserveSourcePositionsAndCheckboxMetadata() throws {
        let source = "1. Number 🐳\n12) Longer **number**\n- Bullet\n* Another\n- [ ] Task\n- [X] Completed\n"
        let result = MarkdownRenderer().render(source)
        let display = result.attributedString
        let text = display.string as NSString
        var styles: [NSParagraphStyle] = []
        for word in ["Number 🐳", "Longer", "number", "Bullet", "Another", "Task", "Completed"] {
            let range = text.range(of: word)
            XCTAssertNotEqual(range.location, NSNotFound)
            XCTAssertEqual((source as NSString).substring(with: result.positionMap.sourceRange(fromRendered: range)), word)
            styles.append(try XCTUnwrap(display.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle))
        }
        let indent = try XCTUnwrap(styles.first).headIndent
        for style in styles {
            XCTAssertEqual(style.firstLineHeadIndent, 0)
            XCTAssertEqual(style.headIndent, indent)
            XCTAssertEqual(style.tabStops.first?.location, indent)
        }
        XCTAssertEqual(result.taskItems.map(\.isChecked), [false, true])
        for item in result.taskItems {
            XCTAssertEqual(text.character(at: item.checkboxRange.location), 0xFFFC)
            XCTAssertTrue((source as NSString).substring(with: item.originalRange).contains("["))
        }
    }

    func testRawActiveListBlockKeepsItsLiteralPrefix() throws {
        let source = "1. Active\n\n- Bullet\n- [ ] Task"
        let active = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let result = MarkdownRenderer().render(source, editingBlockRange: active)
        XCTAssertTrue(result.attributedString.string.hasPrefix("1. Active\n"))
        XCTAssertTrue(result.attributedString.string.contains("•\tBullet"))
        XCTAssertEqual(result.taskItems.count, 1)
    }

    func testPlainTextWithoutAListDelimiterRemainsUnchanged() {
        let source = "3  Keep the interface focused."
        XCTAssertEqual(MarkdownRenderer().render(source).attributedString.string, source)
    }

    func testContinuationLinesShareTheirItemsTextColumnWithoutChangingLength() throws {
        let sources = ["- One  \n  Two\n\nTail", "12. One  \n    Two\n\nTail", "- [ ] One  \n  Two\n\nTail",
                       "- Parent\n  - Nested  \n    Deep\n\nTail"]
        for source in sources {
            let plain = MarkdownRenderer()
            let result = plain.render(source)
            let display = result.attributedString
            let text = display.string as NSString
            let item = (source.contains("Nested") ? "Nested" : "One")
            let continuation = (source.contains("Deep") ? "Deep" : "Two")
            let itemStyle = try XCTUnwrap(display.attribute(.paragraphStyle, at: text.range(of: item).location, effectiveRange: nil) as? NSParagraphStyle)
            let lineStyle = try XCTUnwrap(display.attribute(.paragraphStyle, at: text.range(of: continuation).location, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(lineStyle.headIndent, itemStyle.headIndent, source.debugDescription)
            XCTAssertEqual(lineStyle.firstLineHeadIndent, 0)
            let range = text.range(of: continuation)
            XCTAssertNotNil(display.attribute(.kern, at: text.lineRange(for: range).location, effectiveRange: nil), "leading space is kerned to the text column")
            XCTAssertEqual(text.character(at: range.location - 1), 0x20, "leading whitespace is left untouched")
            XCTAssertEqual((source as NSString).substring(with: result.positionMap.sourceRange(fromRendered: range)), continuation)
            let tail = text.range(of: "Tail")
            XCTAssertEqual((display.attribute(.paragraphStyle, at: tail.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent, 0)
        }
    }

    func testNestedContinuationUsesItsOwnItemsColumn() throws {
        let source = "- Parent\n  - Nested  \n    Deep\n"
        let display = MarkdownRenderer().render(source).attributedString
        let text = display.string as NSString
        func head(_ word: String) -> CGFloat {
            (display.attribute(.paragraphStyle, at: text.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? -1
        }
        XCTAssertEqual(head("Deep"), head("Nested"))
        XCTAssertGreaterThan(head("Deep"), head("Parent"))
    }

    func testOnlyContiguousIndentedLinesJoinTheItem() throws {
        let source = "- One\nlazy\n\n  After blank\n\n- Two  \n  held  \nplain  \n  stranded\n"
        let display = MarkdownRenderer().render(source).attributedString
        let text = display.string as NSString
        func style(_ word: String) -> NSParagraphStyle? {
            display.attribute(.paragraphStyle, at: text.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle
        }
        let column = try XCTUnwrap(style("Two")).headIndent
        XCTAssertEqual(style("held")?.headIndent, column)
        for word in ["lazy", "After blank", "plain", "stranded"] {
            XCTAssertEqual(style(word)?.headIndent, 0, word)
        }
    }
}
#endif
