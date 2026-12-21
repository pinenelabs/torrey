import Foundation
import Torrey
import XCTest
@testable import TorreyEditor

final class DecorationViewportTests: XCTestCase {
    func testLastEmptyLineIsIncludedAtEitherEdge() {
        let panels = [
            CodeBlockPanel(range: NSRange(location: 0, length: 3)),
            CodeBlockPanel(range: NSRange(location: 5, length: 3), endsWithEmptyLine: true),
            CodeBlockPanel(range: NSRange(location: 12, length: 0), endsWithEmptyLine: true)
        ]
        XCTAssertEqual(DecorationViewport(nil).panels(panels).count, 3)
        XCTAssertTrue(DecorationViewport(NSRange(location: 3, length: 1)).panels(panels).isEmpty)
        XCTAssertEqual(DecorationViewport(NSRange(location: 8, length: 4)).panels(panels).indices, 1..<3)
        XCTAssertEqual(DecorationViewport(NSRange(location: 12, length: 0)).panels(panels).indices, 2..<3)
    }

    func testNestedBarsAndTableIndicesMatchLinearIntersection() throws {
        let section = "> Outer\n>> Nested\n> Outer\n\n| A | B |\n|---|---|\n| C | D |\n\n```\ncopy\n```\n\n"
        let result = MarkdownRenderer().render(String(repeating: section, count: 20))
        let bars = result.blockquoteBars
        let tables = result.tableLayouts
        let blocks = CodeBlockCopyText.blocks(from: result.attributedString.string, codeBlockRanges: result.codeBlockRanges)
        XCTAssertTrue(bars.contains { $0.nestingLevel > 1 })
        XCTAssertEqual(tables.count, 20)
        XCTAssertEqual(blocks.count, 20)
        for i in stride(from: 0, to: result.attributedString.length, by: 7) {
            let range = NSRange(location: i, length: 25)
            let visible = DecorationViewport(range)
            func intersects(_ other: NSRange) -> Bool { NSIntersectionRange(range, other).length > 0 }
            let expected = bars.filter { intersects($0.range) }
            XCTAssertEqual(visible.bars(bars).map(\.range), expected.map(\.range))
            XCTAssertEqual(visible.bars(bars).map(\.nestingLevel), expected.map(\.nestingLevel))
            XCTAssertEqual(Array(visible.tables(tables).indices), tables.indices.filter { intersects(tables[$0].fullRange) })
            XCTAssertEqual(Array(visible.copyBlocks(blocks).indices), blocks.indices.filter { intersects(blocks[$0].range) })
        }
    }
}
