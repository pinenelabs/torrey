//
//  HighlightStylerTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A raw quote's `>` prefix is dimmed (the theme's `blockquotePrefixDimAlpha`)
/// and the rest of the quote keeps the quote colour, wherever the markers
/// show: Highlight mode's full and debounced passes, and Render mode's raw
/// editing block (which Lists shows too), with or without heading sizes.
final class HighlightStylerTests: XCTestCase {

    private static let quotes = "> A quote\n> > Nested\n>> Compact\n>\n> **bold** `code` [link](https://example.com)\nLazy line"

    func testQuotePrefixIsDimmedInHighlightMode() {
        let styler = HighlightStyler()
        for larger in [false, true] {
            let storage = NSTextStorage(string: Self.quotes)
            styler.apply(HighlightTokenizer().tokens(in: Self.quotes), to: storage, largerHeadings: larger)
            assertQuoteColors(storage, styler.style, "largerHeadings \(larger)")
        }
    }

    /// The debounced pass dims the prefix too: around an edit, where it
    /// restyles every token, and far from it, where it skips quotes whose
    /// text is already styled but still dims a prefix that is not.
    func testQuotePrefixStaysDimmedOnTheDebouncedPath() {
        let styler = HighlightStyler()
        let far = String(repeating: "word ", count: 300) + "\n\n"
        let offset = (far as NSString).length
        let storage = NSTextStorage(string: far + Self.quotes)
        func quotes() -> NSAttributedString {
            storage.attributedSubstring(from: NSRange(location: offset, length: storage.length - offset))
        }
        func debounced(editLocation: Int) {
            styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage, preserveGeometry: true,
                         skipGeometryAttributes: true, editLocation: editLocation)
        }
        styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage)
        assertQuoteColors(quotes(), styler.style, "full pass")

        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "!")
        debounced(editLocation: storage.length)
        assertQuoteColors(quotes(), styler.style, "around an edit")

        storage.addAttribute(.foregroundColor, value: styler.style.blockquoteColor, range: NSRange(location: offset, length: 2))
        debounced(editLocation: 0)
        assertQuoteColors(quotes(), styler.style, "far from an edit")
    }

    /// Render mode's raw editing block keeps `>` markers, dimmed as in
    /// Highlight mode; rendered quotes outside it have no markers to dim.
    func testQuotePrefixIsDimmedInTheRawEditingBlock() {
        let source = "Intro\n\n" + Self.quotes + "\n\n> Rendered quote"
        let block = (source as NSString).range(of: Self.quotes)
        for headerSizes in [true, false] {
            let renderer = MarkdownRenderer()
            renderer.headerSizes = headerSizes
            let result = renderer.render(source, editingBlockRange: block)
            let rendered = result.attributedString
            let raw = (rendered.string as NSString).range(of: Self.quotes)
            XCTAssertNotEqual(raw.location, NSNotFound, "the raw block shows its source")
            assertQuoteColors(rendered.attributedSubstring(from: raw), renderer.style, "headerSizes \(headerSizes)")

            let quote = (rendered.string as NSString).range(of: "Rendered quote")
            XCTAssertEqual(rendered.attribute(.foregroundColor, at: quote.location, effectiveRange: nil) as? PlatformColor,
                           renderer.style.blockquoteColor, "headerSizes \(headerSizes): rendered quote")
        }
    }

    func testTorreyThemeColorsReachHighlightAndRender() throws {
        let source = """
        # **First**
        ## Second
        ### Third
        #### Fourth
        ##### Fifth
        ###### Sixth

        Ordinary `sampleCode` [hyperlink](https://example.com).

        - Bullet
          12) Number

        > Quoted

        ![Picture](example.png)

        ```
        fencedCode
        ```
        """
        let theme = TorreyMarkdownStyle()
        let styler = HighlightStyler()
        XCTAssertTrue(styler.style is TorreyMarkdownStyle)
        let highlighted = NSMutableAttributedString(string: source)
        styler.apply(HighlightTokenizer().tokens(in: source), to: highlighted)
        let renderer = MarkdownRenderer()
        XCTAssertTrue(renderer.style is TorreyMarkdownStyle)
        let rendered = renderer.render(source).attributedString

        for (text, bullet, number) in [(highlighted as NSAttributedString, "-", "12)"), (rendered, "•", "12.")] {
            let expected: [(String, UInt32)] = [
                ("Ordinary", 0x1A1A1A), ("First", 0x005F73), ("Second", 0x087C7F), ("Third", 0x347B63),
                ("Fourth", 0x3E3E3E), ("Fifth", 0x3E3E3E), ("Sixth", 0x3E3E3E),
                (bullet, 0x087C7F), (number, 0x005F73), ("Quoted", 0x3E3E3E),
                ("hyperlink", 0x087C7F), ("Picture", 0x866C21), ("sampleCode", 0x3E3E3E), ("fencedCode", 0x3E3E3E)
            ]
            for (substring, hex) in expected {
                let index = (text.string as NSString).range(of: substring).location
                XCTAssertNotEqual(index, NSNotFound, substring)
                guard index != NSNotFound else { continue }
                let color = try XCTUnwrap(text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? PlatformColor)
                XCTAssertEqual(try lightRGB(of: color), hex, substring)
            }
            let code = (text.string as NSString).range(of: "sampleCode")
            let background = try XCTUnwrap(text.attribute(.backgroundColor, at: code.location, effectiveRange: nil) as? PlatformColor)
            XCTAssertEqual(try lightRGB(of: background), 0xE4E3E9)
        }
        XCTAssertEqual(try lightRGB(of: theme.codeBlockBackgroundColor), 0xE4E3E9)
        XCTAssertEqual(try lightRGB(of: theme.blockquoteLineColor), 0xE4E3E9)
        XCTAssertEqual(theme.headingScales, GitHubMarkdownStyle().headingScales)
    }

    func testTorreyLightAccentsHaveReadableContrastOnWhite() throws {
        let style = TorreyMarkdownStyle()
        func linear(_ byte: UInt32) -> Double {
            let channel = Double(byte & 0xff) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        for (name, color) in [("H2", style.headingColor(for: 2)), ("H3", style.headingColor(for: 3)),
                              ("link", style.linkColor), ("image", style.imageColor),
                              ("list marker", style.listMarkerColor)] {
            let rgb = try lightRGB(of: color)
            let luminance = 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
            XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 4.5, name)
        }
    }

    private func lightRGB(of color: PlatformColor) throws -> UInt32 {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        #if canImport(UIKit)
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        XCTAssertTrue(resolved.getRed(&red, green: &green, blue: &blue, alpha: nil))
        #else
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        appearance.performAsCurrentDrawingAppearance {
            color.usingColorSpace(.sRGB)?.getRed(&red, green: &green, blue: &blue, alpha: nil)
        }
        #endif
        let bytes = [red, green, blue].map { UInt32(($0 * 255).rounded()) }
        return (bytes[0] << 16) | (bytes[1] << 8) | bytes[2]
    }

    // MARK: - Helpers

    /// `string` starts with `quotes`, styled: every `>` prefix dimmed, quote text in
    /// the quote colour, links in theirs, and the lazy line untouched.
    private func assertQuoteColors(_ string: NSAttributedString, _ style: any MarkdownStyle, _ context: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(string.string.hasPrefix(Self.quotes), context, file: file, line: line)
        let ns = string.string as NSString
        let dim = PlatformColor.label.withAlphaComponent(style.blockquotePrefixDimAlpha)
        func color(at location: Int) -> PlatformColor? {
            string.attribute(.foregroundColor, at: location, effectiveRange: nil) as? PlatformColor
        }
        func assertColor(_ expected: PlatformColor, of substring: String, length: Int? = nil, _ what: String) {
            let found = ns.range(of: substring)
            XCTAssertNotEqual(found.location, NSNotFound, "\(context): \(what)", file: file, line: line)
            guard found.location != NSNotFound else { return }
            for location in found.location..<(found.location + (length ?? found.length)) {
                XCTAssertEqual(color(at: location), expected, "\(context): \(what) at \(location)", file: file, line: line)
            }
        }
        assertColor(dim, of: "> A", length: 2, "prefix")
        assertColor(style.blockquoteColor, of: "A quote", "quote text")
        assertColor(dim, of: "> > Nested", length: 4, "nested prefix")
        assertColor(style.blockquoteColor, of: "Nested", "nested quote text")
        assertColor(dim, of: ">> Compact", length: 3, "compact nested prefix")
        assertColor(style.blockquoteColor, of: "Compact", "compact nested quote text")
        let bare = ns.range(of: "\n>\n").location + 1
        XCTAssertEqual(color(at: bare), dim, "\(context): bare quote line", file: file, line: line)
        assertColor(dim, of: "> **", length: 2, "prefix before emphasis")
        assertColor(style.linkColor, of: "[link](https://example.com)", "link inside a quote")
        assertColor(style.textColor, of: "Lazy line", "lazy continuation line")
    }
}
