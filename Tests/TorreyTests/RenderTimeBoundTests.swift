//
//  RenderTimeBoundTests.swift
//  TorreyTests
//
//  Coarse time bounds that a return to quadratic tokenizing or rendering
//  would exceed several times over. They are generous for slow (debug, busy)
//  machines and measure only the stages they guard.
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class RenderTimeBoundTests: XCTestCase {

    private func seconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// ~1 MB of mixed Markdown. Filtering every token against every code
    /// block, task, and literal range took about 6 s here in a debug build;
    /// the indexed filters take about 0.6 s.
    func testTokenizingStaysLinear() {
        let source = LargeMarkdownFixture.document(scale: 0.5)
        let elapsed = seconds { _ = HighlightTokenizer().tokens(in: source) }
        XCTAssertLessThan(elapsed, 3, "tokenizing 1 MB took \(elapsed) s")
    }

    /// 3,000 to-dos (~83K UTF-16 units, past the 64K at which a text storage
    /// fixes attributes lazily). Built in an NSTextStorage, each checkbox edit
    /// re-fixed a 64K window: about 5.5 s beyond stripping, in any build; now
    /// about 0.25 s in a debug build. Stripping is timed apart and excluded.
    func testTaskHeavyRenderStaysLinear() {
        let source = (0..<3_000).map { "- [\($0 % 3 == 0 ? "x" : " ")] task number \($0) here" }.joined(separator: "\n")
        let tokens = HighlightTokenizer().tokens(in: source)
        let strip = seconds { _ = SyntaxStripper().strip(markdown: source, tokens: tokens) }
        var rendered: MarkdownRenderer.RenderResult?
        let render = seconds { rendered = MarkdownRenderer().render(source) }
        XCTAssertEqual(rendered?.taskItems.count, 3_000)
        XCTAssertLessThan(render - strip, 3, "rendering beyond stripping took \(render - strip) s")
    }

    /// Joining soft breaks used to test every line against every protected
    /// range (here 4,000 HTML blocks) and every quote line. That took about
    /// 4.4 s in a debug build; now about 0.3 s. Timed as flowing minus not.
    func testSoftBreakJoiningStaysLinear() {
        let source = (0..<4_000).map {
            "<div>block \($0)</div>\n\nprose \($0) a\nprose \($0) b\n\n" + ($0 % 4 == 0 ? "> quote \($0)\n> more\n\n" : "")
        }.joined()
        let renderer = MarkdownRenderer()
        renderer.flowParagraphs = false
        let plain = seconds { _ = renderer.render(source) }
        renderer.flowParagraphs = true
        let flowed = seconds { _ = renderer.render(source) }
        XCTAssertLessThan(flowed - plain, 2.5, "joining soft breaks took \(flowed - plain) s")
    }

    /// 40,000 to-do lines with over 400,000 attribute runs, each given a
    /// link, its checkbox attachment, indent, and dimmed text. Edited on the
    /// whole string, every edit shifts the attribute runs after it: about
    /// 7.5 s in a debug build; finished in pieces of paragraphs, about 0.8 s.
    /// (The checkbox stand-ins need no fallback font, so fixing stays cheap.)
    func testFinishingEditsStaysLinear() throws {
        let lines = 40_000
        let images = [MarkdownRenderer.CheckboxImages.makeImage(checked: false, pointSize: 14),
                      MarkdownRenderer.CheckboxImages.makeImage(checked: true, pointSize: 14)].compactMap { $0 }
        try XCTSkipIf(images.count < 2, "no SF Symbols")
        let body = PlatformFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        let bold = PlatformFont.monospacedSystemFont(ofSize: 16, weight: .bold)
        let line = "[]  task with a link and some more words\n" as NSString
        let styled = NSMutableAttributedString(string: String(repeating: line as String, count: lines), attributes: [.font: body])
        var edits: [MarkdownRenderer.OutputEdit] = []
        let layout = RenderedListLayout(leadingLength: 0, separatorRange: NSRange(location: 2, length: 2), markerIndent: 0, textIndent: 30)
        for index in 0..<lines {
            let start = index * line.length
            for word in stride(from: 4, to: line.length - 4, by: 8) {
                styled.addAttribute(.font, value: bold, range: NSRange(location: start + word, length: 3))
            }
            edits.append(.link(URL(string: "https://example.com/\(index)")!, NSRange(location: start + 18, length: 4)))
            edits.append(.checkbox(images[index % 2], NSRange(location: start, length: 2)))
            edits.append(.listLayout(layout, NSRange(location: start, length: line.length)))
            edits.append(.dim(NSRange(location: start + 4, length: line.length - 5)))
        }
        let elapsed = seconds {
            _ = MarkdownRenderer.finishing(styled, with: edits, bodyFont: body, checkboxImageSize: 14)
        }
        XCTAssertLessThan(elapsed, 4, "finishing 40,000 to-dos took \(elapsed) s")
    }
}
