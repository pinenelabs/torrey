#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import XCTest
@testable import Torrey

/// Where TextKit 2 draws list markers and wrapped list text, on macOS and iOS.
final class ListMarkerColumnTests: XCTestCase {
    /// A styled string laid out in a column narrow enough to wrap `body`.
    private final class Page {
        let content = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        let text: NSString

        init(_ string: NSAttributedString, width: CGFloat = 320) {
            text = string.string as NSString
            let container = NSTextContainer(size: CGSize(width: width, height: 0))
            container.lineFragmentPadding = 0
            manager.textContainer = container
            content.addTextLayoutManager(manager)
            content.textStorage?.setAttributedString(string)
            manager.ensureLayout(for: manager.documentRange)
        }

        /// One frame per line `range` covers.
        func lines(of range: NSRange) -> [CGRect] {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end) else { return [] }
            var frames: [CGRect] = []
            manager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                frames.append(frame)
                return true
            }
            return frames
        }

        /// The frames of the text from `word` to the end of its paragraph.
        func lines(from word: String) -> [CGRect] {
            let start = text.range(of: word).location
            guard start != NSNotFound else { return [] }
            var contentsEnd = 0
            text.getParagraphStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            return lines(of: NSRange(location: start, length: contentsEnd - start))
        }

        /// The horizontal center of the first `marker` in the paragraph of `word`.
        func markerCenter(_ marker: String, before word: String) -> CGFloat? {
            let start = text.range(of: word).location
            guard start != NSNotFound else { return nil }
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            let range = text.range(of: marker, options: .literal, range: paragraph)
            return range.location == NSNotFound ? nil : lines(of: range).first?.midX
        }
    }

    private let families: [FontFamily] = [.sf, .avenirNext, .sfMono]
    private let body = String(repeating: "words that wrap ", count: 8)

    func testEveryMarkerIsCenteredInOneGutterAtEveryLevel() throws {
        let markers = [("- ", "•"), ("1. ", "1."), ("12) ", "12."), ("- [ ] ", "\u{FFFC}"), ("- [x] ", "\u{FFFC}")]
        for family in families {
            for size: CGFloat in [14, 17, 24] {
                let renderer = MarkdownRenderer()
                renderer.fontFamily = family
                renderer.baseFontSize = size
                let space = (" " as NSString).size(withAttributes: [.font: family.font(ofSize: size)]).width
                var source = ""
                for spaces in [0, 2, 4] {
                    for index in markers.indices {
                        source += String(repeating: " ", count: spaces) + markers[index].0 + "Item\(spaces)\(index) " + body + "\n"
                    }
                }
                let result = renderer.render(source)
                let page = Page(result.attributedString)
                let axis = try XCTUnwrap(page.markerCenter("•", before: "Item00"))
                let column = try XCTUnwrap(page.lines(from: "Item00").first).minX
                XCTAssertGreaterThan(column, axis)
                for spaces in [0, 2, 4] {
                    let indent = CGFloat(spaces) * space
                    for index in markers.indices {
                        let word = "Item\(spaces)\(index)", label = "\(family) \(size) \(word)"
                        XCTAssertEqual(try XCTUnwrap(page.markerCenter(markers[index].1, before: word)), axis + indent, accuracy: 0.5, label)
                        let lines = page.lines(from: word)
                        XCTAssertGreaterThan(lines.count, 1, "\(label) must wrap")
                        for line in lines { XCTAssertEqual(line.minX, column + indent, accuracy: 0.5, label) }
                        let shown = page.text.range(of: word)
                        XCTAssertEqual((source as NSString).substring(with: result.positionMap.sourceRange(fromRendered: shown)), word)
                    }
                }
            }
        }
    }

    func testContinuationsAndLineSeparatorsKeepTheTextColumn() throws {
        for family in families {
            let renderer = MarkdownRenderer()
            renderer.fontFamily = family
            renderer.baseFontSize = 17
            let source = "- [ ] First \(body)  \n  Second \(body)\n- Third\u{2028}Fourth \(body)\n"
            let page = Page(renderer.render(source).attributedString)
            let column = try XCTUnwrap(page.lines(from: "First").first).minX
            for word in ["First", "Second", "Third", "Fourth"] {
                let lines = page.lines(from: word)
                XCTAssertGreaterThan(lines.count, 1, word)
                for line in lines { XCTAssertEqual(line.minX, column, accuracy: 0.5, "\(family) \(word)") }
            }
        }
    }

    /// The caret's raw line keeps its Markdown, and the other items keep their places.
    func testShowingTheWidestMarkerRawLeavesOtherItemsInPlace() throws {
        let source = "1000. Widest \(body)\n- Bullet\n  - [ ] Nested\n"
        let raw = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let renderer = MarkdownRenderer()
        renderer.fontFamily = .sf
        let hidden = Page(renderer.render(source).attributedString)
        let shown = Page(renderer.render(source, editingBlockRange: raw).attributedString)
        for (marker, word) in [("•", "Bullet"), ("\u{FFFC}", "Nested")] {
            XCTAssertEqual(try XCTUnwrap(shown.markerCenter(marker, before: word)), try XCTUnwrap(hidden.markerCenter(marker, before: word)), accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(shown.lines(from: word).first).minX, try XCTUnwrap(hidden.lines(from: word).first).minX, accuracy: 0.01)
        }
    }

    /// Where Markdown shows as typed, wrapped lines start under the item's first character.
    func testWrappedSourceLinesStartUnderTheItemText() throws {
        let prefixes = ["- ", "* ", "1. ", "12) ", "- [ ] ", "- [x] ", "  - ", "\t- ", "    - [ ] "]
        for family in families {
            for prefix in prefixes {
                let source = prefix + "Item " + body
                let styler = HighlightStyler()
                styler.fontFamily = family
                styler.baseFontSize = 17
                let tokens = HighlightTokenizer().tokens(in: source)

                let highlighted = NSMutableAttributedString(string: source)
                styler.apply(tokens, to: highlighted)
                let plain = NSMutableAttributedString(string: source)
                styler.apply([], to: plain)
                styler.applyLayout(tokens, to: plain)
                let renderer = MarkdownRenderer()
                renderer.fontFamily = family
                renderer.baseFontSize = 17
                let raw = renderer.render(source, editingBlockRange: NSRange(location: 0, length: source.utf16.count)).attributedString

                for (mode, string) in [("Highlight", highlighted), ("Text", plain), ("raw Render", raw)] as [(String, NSAttributedString)] {
                    XCTAssertEqual(string.string, source)
                    let lines = Page(string).lines(from: "Item")
                    let first = try XCTUnwrap(lines.first).minX
                    XCTAssertGreaterThan(lines.count, 1)
                    for line in lines { XCTAssertEqual(line.minX, first, accuracy: 0.5, "\(family) \(mode) \(prefix.debugDescription)") }
                }
            }
        }
    }
}
