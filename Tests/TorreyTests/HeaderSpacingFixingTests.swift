//
//  HeaderSpacingFixingTests.swift
//  TorreyTests
//
//  Header spacing after a full Highlight style or a Text layout reads each
//  paragraph's style from the writes just made (`defersAttributeFixing`)
//  instead of from the text storage, which made the storage fix attributes
//  over the whole document while styling. The storage ends the same.
//

import XCTest
import AppKit
@testable import Torrey

final class HeaderSpacingFixingTests: XCTestCase {

    func testHighlightStyleMatchesReadingTheStorage() {
        for (index, source) in Self.corpus.enumerated() {
            for configuration in Self.configurations {
                let context = "source \(index) \(configuration)"
                let (reading, deferring) = styledPair(source, configuration) { styler, storage, tokens in
                    styler.apply(tokens, to: storage, largerHeadings: configuration.largerHeadings)
                }
                if let difference = Self.difference(reading, deferring) { XCTFail("\(context): \(difference)"); return }
            }
        }
    }

    func testHighlightStyleMatchesOnLargeDocuments() {
        // Above 64K units a text storage fixes attributes lazily.
        for scale in [0.004, 0.05] {
            let source = LargeMarkdownFixture.document(scale: scale)
            for configuration in [Self.configurations[0], Self.configurations.last!] {
                let (reading, deferring) = styledPair(source, configuration) { styler, storage, tokens in
                    styler.apply(tokens, to: storage, largerHeadings: configuration.largerHeadings)
                }
                XCTAssertNil(Self.difference(reading, deferring), "scale \(scale) \(configuration)")
            }
        }
    }

    func testTextLayoutMatchesReadingTheStorage() {
        let sources = Self.corpus + [LargeMarkdownFixture.document(scale: 0.05)]
        for (index, source) in sources.enumerated() {
            for configuration in Self.configurations where configuration.family == .vulfMonoCode || index < Self.corpus.count {
                let (reading, deferring) = styledPair(source, configuration) { styler, storage, tokens in
                    // As Text mode lays it out: one base style over everything, then the layout.
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineSpacing = 4
                    paragraph.paragraphSpacing = 2
                    storage.setAttributes([.font: monoFont(ofSize: 16, family: configuration.family),
                                           .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
                                          range: NSRange(location: 0, length: storage.length))
                    styler.applyLayout(tokens, to: storage, baseParagraphStyle: styler.defersAttributeFixing ? paragraph : nil)
                }
                if let difference = Self.difference(reading, deferring) { XCTFail("source \(index) \(configuration): \(difference)"); return }
            }
        }
    }

    func testDocumentsWithTextSelectorsReadTheStorage() {
        let styler = HighlightStyler()
        let storage = NSTextStorage(string: "# Title ☐\u{FE0E}\n\nText")
        XCTAssertTrue(styler.defersAttributeFixing)
        // Indirectly: the result equals reading the storage (the only path for U+FE0E).
        let (reading, deferring) = styledPair(storage.string, Self.configurations[1]) { styler, storage, tokens in
            styler.apply(tokens, to: storage)
        }
        XCTAssertNil(Self.difference(reading, deferring))
    }

    // MARK: - Helpers

    private struct Configuration: CustomStringConvertible {
        let headerSpacing: CGFloat
        let largerHeadings: Bool
        let family: FontFamily
        var description: String { "spacing \(headerSpacing) larger \(largerHeadings) \(family)" }
    }

    private static let configurations: [Configuration] = [0, 8].flatMap { spacing in
        [false, true].flatMap { larger in
            [FontFamily.vulfMonoCode, .sfMono, .sf].map { Configuration(headerSpacing: spacing, largerHeadings: larger, family: $0) }
        }
    }

    private static let corpus: [String] = [
        "# Title\n\nPara one.\n\n## Second\nText under it\n\n### Third ###\n\n- a\n- [ ] task\n- [x] done\n\n> quote\n> > nested\n\n```\ncode\n```",
        "Intro\n# Heading right after text\n#\n\n#nospace\n\n1. one\n2) two\n\n| a | b |\n|---|---|\n| 1 | 2 |",
        "Arrows → ★ ∑ ☐ ☑ ─ •\n\n# 日本語 見出し\n\nEmoji 🌱 👍🏽 👩‍👩‍👧 e\u{301}\n\n## Fallback ★\n\n- → item",
        "Line\r\nnext\r\n\r\n# CRLF heading\r\n\r\ntext\u{2028}more\u{2029}# after separator\n\n# end",
        "# Only a heading",
        "",
        "Plain text without any heading at all.\nSecond line.",
    ]

    /// The same source styled twice, reading the storage (as before) and
    /// reading the writes, from the same earlier state: styled once with other
    /// settings and partly read, as an editor's storage would be.
    private func styledPair(_ source: String, _ configuration: Configuration,
                            style: (HighlightStyler, NSTextStorage, [Token]) -> Void) -> (NSTextStorage, NSTextStorage) {
        let tokens = HighlightTokenizer().tokens(in: source)
        let styler = HighlightStyler()
        styler.fontFamily = configuration.family
        styler.headerSpacing = configuration.headerSpacing
        var results: [NSTextStorage] = []
        for defers in [false, true] {
            let storage = NSTextStorage(string: source)
            styler.defersAttributeFixing = false
            styler.headerSpacing = configuration.headerSpacing + 3
            styler.apply(tokens, to: storage, largerHeadings: !configuration.largerHeadings)
            if storage.length > 0 { _ = storage.attributes(at: storage.length / 2, effectiveRange: nil) }
            styler.headerSpacing = configuration.headerSpacing
            styler.defersAttributeFixing = defers
            style(styler, storage, tokens)
            results.append(storage)
        }
        return (results[0], results[1])
    }

    /// The first attribute run where `a` and `b` differ, or nil. Both are read
    /// the same way, front to back, so they fix the same ranges in the same order.
    private static func difference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        guard a.string == b.string else { return "strings differ" }
        var location = 0
        while location < a.length {
            var ra = NSRange(), rb = NSRange()
            let x = a.attributes(at: location, effectiveRange: &ra)
            let y = b.attributes(at: location, effectiveRange: &rb)
            guard Set(x.keys) == Set(y.keys) else { return "keys differ at \(location): \(x.keys) vs \(y.keys)" }
            for (key, value) in x {
                let other = y[key]!
                let same: Bool
                if let f = value as? NSFont, let g = other as? NSFont { same = f.isEqual(g) || (f.fontName == g.fontName && f.pointSize == g.pointSize) }
                else { same = (value as AnyObject).isEqual(other) }
                if !same { return "\(key.rawValue) differs at \(location): \(value) vs \(other)" }
            }
            location = min(NSMaxRange(ra), NSMaxRange(rb))
        }
        return nil
    }
}
