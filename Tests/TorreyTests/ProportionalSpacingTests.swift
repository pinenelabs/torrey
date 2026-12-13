import AppKit
import XCTest
@testable import Torrey

@MainActor
final class ProportionalSpacingTests: XCTestCase {
    func testSettingsScaleWithoutRoundingOrCompounding() {
        for size: CGFloat in [7, 12, 13, 18, 24, 36, 12] {
            let spacing = MarkdownSpacing(fontSize: size, line: 2, paragraph: 2, header: 8)
            XCTAssertEqual(spacing.line, size / 6, accuracy: 0.0001)
            XCTAssertEqual(spacing.paragraph, size / 6, accuracy: 0.0001)
            XCTAssertEqual(spacing.header, size * 2 / 3, accuracy: 0.0001)
            XCTAssertEqual(MarkdownSpacing(fontSize: size, line: 0, paragraph: 0, header: 0).paragraph, 0)
        }
    }

    func testParagraphSpacingIsIndependentAndHeadingUsesBodySize() throws {
        let source = "Body paragraph that wraps across multiple lines.\n# Heading\nNext paragraph"
        for size: CGFloat in [7, 12, 18, 24] {
            let spacing = MarkdownSpacing(fontSize: size, line: 3, paragraph: 5, header: 8)
            for larger in [false, true] {
                let renderer = MarkdownRenderer()
                renderer.baseFontSize = size
                renderer.lineSpacing = spacing.line
                renderer.paragraphSpacing = spacing.paragraph
                renderer.headerSpacing = spacing.header
                renderer.headerSizes = larger
                let rendered = renderer.render(source).attributedString
                let heading = (rendered.string as NSString).range(of: "Heading").location
                let bodyStyle = try XCTUnwrap(rendered.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let headingStyle = try XCTUnwrap(rendered.attribute(.paragraphStyle, at: heading, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(bodyStyle.lineSpacing, spacing.line)
                XCTAssertEqual(bodyStyle.paragraphSpacing, spacing.paragraph)
                XCTAssertEqual(bodyStyle.paragraphSpacingBefore, 0)
                XCTAssertEqual(headingStyle.paragraphSpacingBefore, spacing.header)
                XCTAssertEqual(headingStyle.paragraphSpacing, spacing.paragraph)
            }
        }
    }

    func testOnlyExtraHeadingSpacingCollapsesAfterBlankSourceLines() throws {
        for newline in ["\n", "\r\n"] {
            let source = ["# First", "Body", "## Adjacent", " \t", "### AfterBlank", "", "", "###### AfterTwo"]
                .joined(separator: newline)
            let renderer = MarkdownRenderer()
            renderer.headerSpacing = 12
            renderer.paragraphSpacing = 5
            for collapse in [true, false] {
                renderer.collapseHeaderSpacingAfterBlankLine = collapse
                let output = renderer.render(source).attributedString
                for (word, expected): (String, CGFloat) in [
                    ("First", 0), ("Adjacent", 12), ("AfterBlank", collapse ? 0 : 12), ("AfterTwo", collapse ? 0 : 12)
                ] {
                    let offset = (output.string as NSString).range(of: word).location
                    let style = try XCTUnwrap(output.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
                    XCTAssertEqual(style.paragraphSpacingBefore, expected)
                    XCTAssertEqual(style.paragraphSpacing, 5)
                }
            }
        }
    }

    func testVisualizationSeparatesFirstBlockPaddingFromLineSpacing() throws {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 12
        renderer.lineSpacing = 2
        let view = NSTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 180, height: 800)
        view.textStorage?.setAttributedString(renderer.render("```\nexample\n```\nAfter").attributedString)
        let storage = try XCTUnwrap(view.textStorage)
        let layout = try XCTUnwrap(view.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        layout.ensureLayout(for: content.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        let regions = TextSpacingVisualization.regions(layout: layout, storage: storage,
            origin: view.textContainerOrigin, width: 160, visibleRect: view.bounds)
        let first = try XCTUnwrap(layout.textLayoutFragment(for: content.documentRange.location))
        let line = try XCTUnwrap(first.textLineFragments.first)
        let paragraph = try XCTUnwrap(storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let before = min(paragraph.paragraphSpacingBefore, line.typographicBounds.minY)
        let textTop = first.layoutFragmentFrame.minY + view.textContainerOrigin.y + line.typographicBounds.minY
        let leadingBlocks = regions.filter { $0.kind == .blockPadding && $0.rect.maxY <= textTop }
        XCTAssertEqual(leadingBlocks.reduce(CGFloat.zero) { $0 + $1.rect.height }, before, accuracy: 0.001)
        if before == 0 {
            XCTAssertFalse(regions.contains { $0.rect.minY < textTop },
                           "The first block's requested leading margin may be omitted by TextKit")
        }
        XCTAssertTrue(regions.contains { $0.kind == .blockPadding && $0.rect.minY >= textTop + line.typographicBounds.height },
                      "The code block still has padding below its text")
    }

    func testVisualizationUsesLaidOutGeometryWithoutChangingContent() throws {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 12
        renderer.lineSpacing = 2
        renderer.paragraphSpacing = 5
        renderer.headerSpacing = 8
        let source = "A paragraph long enough to wrap over several lines at a narrow width.\n# Heading\nLast paragraph"
        let attributed = renderer.render(source).attributedString
        let view = NSTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 180, height: 800)
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.textContainer?.widthTracksTextView = true
        view.textStorage?.setAttributedString(attributed)
        let layout = try XCTUnwrap(view.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        layout.ensureLayout(for: content.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        let before = NSAttributedString(attributedString: try XCTUnwrap(view.textStorage))
        let regions = TextSpacingVisualization.regions(layout: layout, storage: before,
            origin: view.textContainerOrigin, width: 160, visibleRect: view.bounds)
        XCTAssertFalse(regions.isEmpty)
        XCTAssertTrue(regions.contains { $0.kind == .header && abs($0.rect.height - 8) < 0.01 })
        XCTAssertTrue(regions.contains { $0.kind == .paragraph && abs($0.rect.height - 5) < 0.01 })
        XCTAssertTrue(regions.contains { $0.kind == .line && abs($0.rect.height - 2) < 0.01 })
        XCTAssertTrue(before.isEqual(to: try XCTUnwrap(view.textStorage)))
        var frames: [CGRect] = []
        layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            frames.append(frame)
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                let textRect = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                for region in regions {
                    let overlap = min(region.rect.maxY, textRect.maxY) - max(region.rect.minY, textRect.minY)
                    XCTAssertLessThanOrEqual(overlap, 0.001, "Spacing must not cover typographic text bounds")
                }
            }
            return true
        }
        let headerRegion = try XCTUnwrap(regions.first { $0.kind == .header })
        XCTAssertEqual(headerRegion.rect.minY, frames[1].minY, accuracy: 0.001)
        let lastFrame = try XCTUnwrap(frames.last)
        XCTAssertTrue(regions.allSatisfy { $0.rect.maxY <= lastFrame.maxY + 0.001 },
                      "Do not paint paragraph spacing that TextKit omitted at EOF")
    }
}
