#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

@MainActor
final class FrontmatterTagLayoutTests: XCTestCase {
    private func frames(in source: String, tags: [String], width: CGFloat) throws -> [CGRect] {
        let view = NSTextView(usingTextLayoutManager: true)
        let container = try XCTUnwrap(view.textContainer)
        container.widthTracksTextView = false
        container.lineFragmentPadding = 5
        container.size = CGSize(width: width, height: 1_000)
        view.textStorage?.setAttributedString(NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 16)]))
        let ranges = tags.map { (source as NSString).range(of: $0) }
        XCTAssertFalse(ranges.contains { $0.location == NSNotFound })
        return FrontmatterTagLayout.frames(for: ranges, in: try XCTUnwrap(view.textLayoutManager),
                                           visibleRange: nil, ensureLayout: true, fontSize: 16)
    }

    func testAdjacentLabelsHaveSeparateBackgroundsInVisualOrder() throws {
        for labels in [["a", "b"], ["אב", "גד"], ["אב", "ios"]] {
            let source = "[" + labels.joined(separator: ",") + "]"
            let rects = try frames(in: source, tags: labels, width: 250)
            XCTAssertEqual(rects.count, 2, source)
            if rects.count == 2 {
                XCTAssertEqual(rects[0].minY, rects[1].minY, accuracy: 0.1)
                XCTAssertLessThan(rects[0].maxX, rects[1].minX, source)
            }
        }
    }

    func testRenderedTagsHavePaddingOnBothSidesEvenWithoutASpaceAfterTheComma() throws {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 16
        renderer.fontFamily = .sf
        renderer.frontmatterPresentation = .expanded
        let rendered = renderer.render("---\ntags: [sample,markdown]\n---")
        let view = NSTextView(usingTextLayoutManager: true)
        let container = try XCTUnwrap(view.textContainer)
        container.widthTracksTextView = false
        container.size = CGSize(width: 400, height: 200)
        view.textStorage?.setAttributedString(rendered.attributedString)

        let layout = try XCTUnwrap(view.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        let ranges = rendered.frontmatterTagRanges
        let chips = FrontmatterTagLayout.frames(for: ranges, in: layout, visibleRange: nil,
                                                ensureLayout: true, fontSize: renderer.baseFontSize)
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(chips.count, 2)
        for (range, chip) in zip(ranges, chips) {
            let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: range.location))
            let end = try XCTUnwrap(content.location(start, offsetBy: range.length))
            let textRange = try XCTUnwrap(NSTextRange(location: start, end: end))
            var label = CGRect.null
            layout.enumerateTextSegments(in: textRange, type: .standard, options: [.rangeNotRequired]) { _, rect, _, _ in
                label = label.union(rect)
                return true
            }
            XCTAssertFalse(label.isNull)
            XCTAssertGreaterThanOrEqual(label.minX - chip.minX, 6.75)
            XCTAssertGreaterThanOrEqual(chip.maxX - label.maxX, 6.75)
            XCTAssertEqual(chip.minY, label.minY, accuracy: 0.1)
            XCTAssertEqual(chip.height, label.height, accuracy: 0.1)
        }
        let first = try XCTUnwrap(chips.first)
        let last = try XCTUnwrap(chips.last)
        XCTAssertGreaterThanOrEqual(last.minX - first.maxX, 2.75)
    }

    func testTrailingInputIsConfinedToBlankSpaceOfTheLastTagLine() throws {
        let source = "---\ntitle: Links\ntags: [sample, markdown]      # note\ndate: 2026-11-13\n---"
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        let result = renderer.render(source)
        let view = NSTextView(usingTextLayoutManager: true)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = CGSize(width: 600, height: 1000)
        view.textStorage?.setAttributedString(result.attributedString)
        let layout = try XCTUnwrap(view.textLayoutManager)
        let tags = result.frontmatterTagRanges
        let last = try XCTUnwrap(FrontmatterTagLayout.frames(for: tags, in: layout, visibleRange: nil,
                                                              ensureLayout: true, fontSize: 16).last)
        func input(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
            FrontmatterTagLayout.trailingInputFrame(at: CGPoint(x: x, y: y), tags: tags,
                in: layout, text: source as NSString, fontSize: 16)
        }
        XCTAssertNotNil(input(last.maxX + 5, last.midY))
        XCTAssertNil(input(last.midX, last.midY))
        XCTAssertNil(input(550, last.midY))
        XCTAssertNil(input(last.maxX + 5, last.maxY + 1))
        XCTAssertNil(input(last.maxX + 5, last.minY - 1))
    }

    func testWrappedTagFollowsIndividualLinesWithinColumn() throws {
        let tag = "field notes from the late autumn review"
        let rects = try frames(in: "[\"" + tag + "\"]", tags: [tag], width: 110)
        XCTAssertGreaterThan(rects.count, 1)
        for rect in rects {
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertGreaterThanOrEqual(rect.minX, 5)
            XCTAssertLessThanOrEqual(rect.maxX, 105)
        }
        for (above, below) in zip(rects, rects.dropFirst()) {
            XCTAssertGreaterThanOrEqual(below.minY, above.maxY - 0.1)
        }
    }
}
#endif
