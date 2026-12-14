//
//  HighlightStylerEquivalenceTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// `HighlightStyler.apply` records every token's writes and makes them front
/// to back. It must leave exactly the attribute runs (ranges and values) that
/// writing each token in token order left (`LegacyHighlightStyler`), and a
/// text storage must report the same edit. Checked in Highlight mode (a text
/// storage, whole or around a visible range) and Render mode (stripped text in
/// a plain attributed string, with or without a raw editing block), over the
/// corpus, random documents, arbitrary overlapping tokens, and the fixture.
/// The debounced path (`preserveGeometry`) still writes each token straight
/// into the storage, as before, so it has no oracle here.
///
/// `TORREY_STYLER_ORACLE_SCALES` (comma-separated fractions of the 2 MB
/// fixture) widens the fixture comparison; the default stays quick in debug.
final class HighlightStylerEquivalenceTests: XCTestCase {

    struct Configuration {
        var varyFontSizes = false
        var largerHeadings: Bool?
        var visibleRange: NSRange?
        var skipGeometryAttributes = false
        var plainGeometryRange: NSRange?
    }

    // MARK: - Oracle comparisons

    func testCorpusMatchesLegacy() {
        for source in SyntaxStripperEquivalenceTests.corpus + Self.stylerCorpus {
            let tokens = HighlightTokenizer().tokens(in: source)
            for larger: Bool? in [nil, true] {
                assertMatchesLegacy(tokens, on: NSAttributedString(string: source), inTextStorage: true,
                                    Configuration(largerHeadings: larger), source.debugDescription)
            }
            let stripped = SyntaxStripper().strip(markdown: source, tokens: tokens)
            for vary in [true, false] {
                assertMatchesLegacy(stripped.adjustedTokens, on: NSAttributedString(string: stripped.cleanedText), inTextStorage: false,
                                    Configuration(varyFontSizes: vary), source.debugDescription)
            }
            // Every line as the raw editing block, as Render-mode editing does.
            let ns = source as NSString
            var location = 0
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                let (text, adjusted, plain) = Self.render(source, tokens: tokens, editingBlock: line)
                for vary in [true, false] {
                    assertMatchesLegacy(adjusted, on: NSAttributedString(string: text), inTextStorage: false,
                                        Configuration(varyFontSizes: vary, plainGeometryRange: plain), "\(source.debugDescription) editing \(line)")
                }
                location = NSMaxRange(line)
            }
        }
    }

    func testRandomDocumentsMatchLegacy() {
        var random = RandomStylerInput(seed: 0x57E1_0001)
        for round in 0..<200 {
            let source = random.document()
            let tokens = HighlightTokenizer().tokens(in: source)
            let styler = random.styler()
            let configuration = random.configuration(in: source)
            assertMatchesLegacy(tokens, on: random.attributed(source), inTextStorage: random.rng.chance(50), styler: styler,
                                configuration, "round \(round) \(source.debugDescription)")
            let line = random.lineRange(in: source)
            let (text, adjusted, plain) = Self.render(source, tokens: tokens, editingBlock: random.rng.chance(50) ? line : nil)
            assertMatchesLegacy(adjusted, on: NSAttributedString(string: text), inTextStorage: false, styler: styler,
                                Configuration(varyFontSizes: random.rng.chance(70), plainGeometryRange: plain), "round \(round) render")
        }
    }

    /// Arbitrary token lists: nested, overlapping, sharing a start, covering
    /// everything, later tokens starting earlier, quote prefixes on `>`, on
    /// text that already carries attributes, in any configuration.
    func testOverlappingSyntheticTokensMatchLegacy() {
        var random = RandomStylerInput(seed: 0x57E1_0002)
        for round in 0..<400 {
            let source = random.document()
            let tokens = random.tokens(in: source)
            assertMatchesLegacy(tokens, on: random.attributed(source), inTextStorage: random.rng.chance(50), styler: random.styler(),
                                random.configuration(in: source), "round \(round) \(source.debugDescription)")
        }
    }

    /// Past 10K UTF-16 units a visible range limits the reset to a window.
    /// Tokens straddling it still write their whole range, adding to the
    /// attributes already outside the window.
    func testVisibleWindowWithStraddlingTokensMatchesLegacy() {
        var random = RandomStylerInput(seed: 0x57E1_0003)
        for round in 0..<40 {
            var source = ""
            while (source as NSString).length < 24_000 { source += random.document() + "\n" }
            let length = (source as NSString).length
            let visible = NSRange(location: random.rng.int(0...(length - 1)), length: random.rng.int(0...3_000))
            let window = (start: max(0, visible.location - 5000), end: min(length, NSMaxRange(visible) + 5000))
            var tokens = HighlightTokenizer().tokens(in: source)
            for edge in [window.start, window.end] {
                for _ in 0..<random.rng.int(1...6) {
                    let start = max(0, edge - random.rng.int(1...400))
                    let range = NSRange(location: start, length: min(length - start, random.rng.int(1...800)))
                    tokens.insert(random.token(over: range), at: random.rng.int(0...tokens.count))
                }
            }
            var configuration = random.configuration(in: source)
            configuration.visibleRange = visible
            assertMatchesLegacy(tokens, on: random.attributed(source), inTextStorage: random.rng.chance(50), styler: random.styler(),
                                configuration, "round \(round) visible \(visible)")
        }
    }

    /// Past 64K UTF-16 units a text storage fixes attributes lazily, and
    /// font fallback (emoji, CJK, U+FE0E selectors) depends on that schedule;
    /// both stylers must leave the same text pending the same fixes.
    func testLazilyFixingTextStorageMatchesLegacy() {
        var random = RandomStylerInput(seed: 0x57E1_0005)
        let pieces = ["☐\u{FE0E} box", "m\u{FE0E}", "❤️", "👍🏽", "日本語", "e\u{301}", "\u{2500}\u{FE0E}", "•", "\u{2028}", "€"]
        var source = ""
        while (source as NSString).length < 80_000 {
            source += random.document() + " " + random.rng.pick(pieces) + "\n- [x] done " + random.rng.pick(pieces) + "\n"
        }
        let tokens = HighlightTokenizer().tokens(in: source)
        assertMatchesLegacy(tokens, on: NSAttributedString(string: source), inTextStorage: true, Configuration(), "full")
        let length = (source as NSString).length
        assertMatchesLegacy(tokens, on: random.attributed(source), inTextStorage: true,
                            Configuration(visibleRange: NSRange(location: length / 2, length: 2_000)), "visible")
    }

    func testLargeFixtureMatchesLegacy() {
        let scales = (ProcessInfo.processInfo.environment["TORREY_STYLER_ORACLE_SCALES"] ?? "0.02,0.1")
            .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let ns = source as NSString
            let tokens = HighlightTokenizer().tokens(in: source)

            // Highlight mode: mode entry, then a restyle of a visible range.
            let storage = NSMutableAttributedString(string: source)
            assertMatchesLegacy(tokens, on: storage, inTextStorage: true, Configuration(), "highlight \(scale)")
            HighlightStyler().apply(tokens, to: storage)
            let visible = NSRange(location: ns.length / 2, length: min(ns.length / 2, 4_000))
            assertMatchesLegacy(tokens, on: storage, inTextStorage: true, Configuration(largerHeadings: true, visibleRange: visible),
                                "highlight visible \(scale)")

            // Render mode, whole and with a raw editing block in the middle.
            let stripped = SyntaxStripper().strip(markdown: source, tokens: tokens)
            assertMatchesLegacy(stripped.adjustedTokens, on: NSAttributedString(string: stripped.cleanedText), inTextStorage: false,
                                Configuration(varyFontSizes: true), "render \(scale)")
            let middle = ns.lineRange(for: NSRange(location: ns.length / 2, length: 0))
            let (text, adjusted, plain) = Self.render(source, tokens: tokens, editingBlock: middle)
            assertMatchesLegacy(adjusted, on: NSAttributedString(string: text), inTextStorage: false,
                                Configuration(varyFontSizes: true, plainGeometryRange: plain), "render editing \(scale)")
        }
    }

    // MARK: - Focused regressions

    /// Overlapping tokens resolve by token order, key by key, not by
    /// location: a later token that starts earlier still wins its keys.
    func testLaterTokenWinsOverlapEvenWhenItStartsEarlier() {
        let styler = HighlightStyler()
        // This overlap needs a theme where bold writes an explicit foreground color.
        styler.style = DefaultMarkdownStyle()
        let string = NSMutableAttributedString(string: "abcdefghijklmnop")
        let bold = Token(range: NSRange(location: 5, length: 10), kind: .bold)
        let link = Token(range: NSRange(location: 0, length: 10), kind: .link)
        styler.apply([bold, link], to: string)
        let boldFont = string.attribute(.font, at: 12, effectiveRange: nil) as? PlatformFont
        let baseFont = string.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont
        XCTAssertNotEqual(boldFont, baseFont)

        // Overlap: the link's color and underline over the bold font.
        XCTAssertEqual(string.attribute(.font, at: 7, effectiveRange: nil) as? PlatformFont, boldFont)
        XCTAssertEqual(string.attribute(.foregroundColor, at: 7, effectiveRange: nil) as? PlatformColor, styler.style.linkColor)
        XCTAssertNotNil(string.attribute(.underlineStyle, at: 7, effectiveRange: nil))
        XCTAssertEqual(string.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? PlatformColor, PlatformColor.label)
        XCTAssertNil(string.attribute(.underlineStyle, at: 12, effectiveRange: nil))

        // The other order: bold's label color wins the overlap instead.
        styler.apply([link, bold], to: string)
        XCTAssertEqual(string.attribute(.foregroundColor, at: 7, effectiveRange: nil) as? PlatformColor, PlatformColor.label)
        XCTAssertEqual(string.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? PlatformColor, styler.style.linkColor)
        XCTAssertNotNil(string.attribute(.underlineStyle, at: 7, effectiveRange: nil))
    }

    /// The working range is reset (attributes replaced); a token reaching
    /// past it only adds its own keys to what is already there.
    func testTokenPastTheWorkingRangeAddsToExistingAttributes() {
        let source = String(repeating: "word ", count: 6_000)
        let string = NSMutableAttributedString(string: source, attributes: [.kern: 2])
        let visible = NSRange(location: 12_000, length: 100)
        let windowStart = visible.location - 5000
        let straddler = Token(range: NSRange(location: windowStart - 10, length: 20), kind: .strikethrough)
        HighlightStyler().apply([straddler], to: string, visibleRange: visible)

        let outside = string.attributes(at: windowStart - 5, effectiveRange: nil)
        XCTAssertEqual(outside[.kern] as? Int, 2)
        XCTAssertNotNil(outside[.strikethroughStyle])
        XCTAssertNil(outside[.font])
        let inside = string.attributes(at: windowStart + 5, effectiveRange: nil)
        XCTAssertNil(inside[.kern])
        XCTAssertNotNil(inside[.strikethroughStyle])
        XCTAssertNotNil(inside[.font])
        XCTAssertNil(string.attributes(at: windowStart - 20, effectiveRange: nil)[.strikethroughStyle])
        assertMatchesLegacy([straddler], on: NSAttributedString(string: source, attributes: [.kern: 2]), inTextStorage: true,
                            Configuration(visibleRange: visible))
    }

    // MARK: - Helpers

    private func assertMatchesLegacy(_ tokens: [Token], on original: NSAttributedString, inTextStorage: Bool,
                                     styler: HighlightStyler = HighlightStyler(), _ configuration: Configuration,
                                     _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
        let expected: NSMutableAttributedString = inTextStorage ? NSTextStorage(attributedString: original) : NSMutableAttributedString(attributedString: original)
        let actual: NSMutableAttributedString = inTextStorage ? NSTextStorage(attributedString: original) : NSMutableAttributedString(attributedString: original)
        let expectedEdits = EditRecorder(), actualEdits = EditRecorder()
        (expected as? NSTextStorage)?.delegate = expectedEdits
        (actual as? NSTextStorage)?.delegate = actualEdits

        LegacyHighlightStyler.apply(tokens, to: expected, with: styler, varyFontSizes: configuration.varyFontSizes,
                                    largerHeadings: configuration.largerHeadings, visibleRange: configuration.visibleRange,
                                    skipGeometryAttributes: configuration.skipGeometryAttributes,
                                    plainGeometryRange: configuration.plainGeometryRange)
        styler.apply(tokens, to: actual, varyFontSizes: configuration.varyFontSizes, largerHeadings: configuration.largerHeadings,
                     visibleRange: configuration.visibleRange, skipGeometryAttributes: configuration.skipGeometryAttributes,
                     plainGeometryRange: configuration.plainGeometryRange)

        if let difference = Self.difference(expected, actual) {
            XCTFail("\(difference) — \(message())", file: file, line: line)
        }
        XCTAssertEqual(actualEdits.edits, expectedEdits.edits, message(), file: file, line: line)
    }

    /// The first raw attribute run (as `attributes(at:effectiveRange:)`
    /// reports it) whose range or attributes differ, or nil. Values compare
    /// with `isEqual`, except that a text storage's font fallback makes fresh
    /// font objects each time it fixes, so fonts unequal as objects compare by face.
    static func difference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        guard a.string == b.string else { return "strings differ" }
        var location = 0
        while location < a.length {
            var ra = NSRange(), rb = NSRange()
            let x = a.attributes(at: location, effectiveRange: &ra)
            let y = b.attributes(at: location, effectiveRange: &rb)
            guard ra == rb else { return "runs differ at \(location): \(ra) vs \(rb)" }
            guard Set(x.keys) == Set(y.keys) else { return "keys differ in \(ra): \(x.keys) vs \(y.keys)" }
            for (key, value) in x {
                let other = y[key]!
                let same = (value as AnyObject).isEqual(other)
                    || (value as? PlatformFont).map { f in (other as? PlatformFont).map { $0.fontName == f.fontName && $0.pointSize == f.pointSize } ?? false } ?? false
                if !same { return "\(key.rawValue) differs in \(ra): \(value) vs \(other)" }
            }
            location = NSMaxRange(ra)
        }
        return nil
    }

    /// Render-mode input: stripped text and tokens, and the rendered range of
    /// the raw editing block, as `MarkdownRenderer.render` computes them.
    private static func render(_ source: String, tokens: [Token], editingBlock: NSRange?) -> (String, [Token], NSRange?) {
        let result = SyntaxStripper().strip(markdown: source, tokens: tokens, editingBlockRange: editingBlock)
        let plain = editingBlock.map { block in
            let start = result.positionMap.renderedPosition(fromSource: block.location)
            let end = result.positionMap.renderedPosition(fromSource: NSMaxRange(block))
            return NSRange(location: start, length: max(0, end - start))
        }
        return (result.cleanedText, result.adjustedTokens, plain)
    }

    /// Inputs the stripper corpus leaves thin: table pipes, checked-task text,
    /// literal quote prefixes, and constructs nested across kinds.
    static let stylerCorpus: [String] = [
        "> > nested **bold** quote with `code`\n> back to one\n>no space",
        "- [x] done ~~struck~~ [link](u) `c`\n- [ ] open *em*\n  - [x] nested done\n- [x]",
        "| h | `c` | **b** |\n|---|:-:|---:|\n| a | [l](u) | b |\n| | | |",
        "# Heading with [link](u) and `code`\n\n## *Italic heading*\n\nBody\n### Three\n#### Four\n##### Five\n###### Six",
        "1. one **two `three` two** one\n2) [a **b** c](u) <https://x.y> www.z.org\n\n---\n\n***\n",
        "---\ntitle: x\nlist:\n  - a\n---\n# After **front** matter",
        "```\n> not a quote\n| not | table |\n- [x] not a task\n```\nafter",
        "> - [x] quoted task with **bold**\n> | a | b |\n> |---|---|",
    ]
}

// MARK: - Text storage edits

#if canImport(UIKit)
private typealias EditActions = NSTextStorage.EditActions
#else
private typealias EditActions = NSTextStorageEditActions
#endif

private final class EditRecorder: NSObject, NSTextStorageDelegate {
    var edits: [String] = []

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: EditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        edits.append("\(editedMask.rawValue) \(editedRange) \(delta)")
    }
}

// MARK: - Random input

/// SplitMix64: tiny, fast, and stable across platforms and Swift versions.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
    mutating func chance(_ percent: Int) -> Bool { int(0...99) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }
}

/// Deterministic documents, token lists, existing attributes, styler
/// settings, and `apply` configurations.
private struct RandomStylerInput {
    var rng: SplitMix64

    init(seed: UInt64) { rng = SplitMix64(state: seed) }

    private static let words = ["alpha", "Beta", "café", "日本語", "👋🏽", "e\u{301}", "x", "a|b", "|", ">", "q>"]
    private static let kinds: [TokenKind] = [.h1, .h2, .h3, .h4, .h5, .h6, .bold, .italic, .boldItalic, .strikethrough,
                                             .codeInline, .codeBlock, .list, .blockquote, .link, .autoLink, .image,
                                             .taskUnchecked, .taskChecked, .horizontalRule, .tableHeader,
                                             .tableSeparator, .tableRow, .frontmatter]

    private mutating func inline() -> String {
        let word = rng.pick(Self.words)
        switch rng.int(0...15) {
        case 0: return "**\(word)**"
        case 1: return "*\(word)*"
        case 2: return "***\(word)***"
        case 3: return "~~\(word)~~"
        case 4: return "`\(word)`"
        case 5: return "[\(word)](https://e.com/\(rng.int(0...9)))"
        case 6: return "![\(word)](p.jpg)"
        case 7: return "<https://e.com/\(word)>"
        case 8: return "www.e.com"
        case 9: return "**a *\(word)* c**"
        case 10: return "[a **\(word)** `c`](u)"
        default: return word
        }
    }

    private mutating func line() -> String {
        let text = (0..<rng.int(1...6)).map { _ in inline() }.joined(separator: " ")
        switch rng.int(0...19) {
        case 0: return String(repeating: "#", count: rng.int(1...6)) + " " + text
        case 1: return String(repeating: " ", count: rng.int(0...4)) + rng.pick(["- ", "* ", "+ ", "1. ", "2) "]) + text
        case 2: return rng.pick(["- [ ] ", "- [x] ", "* [X] ", "  - [ ] ", "- [x]"]) + text
        case 3: return rng.pick(["> ", ">> ", "> > ", ">", "> - [x] "]) + text
        case 4: return "| a | \(rng.pick(Self.words)) |\n|---|:-:|\n| \(text) | c |"
        case 5: return rng.pick(["```\n\(text)\n```", "~~~\n> \(text)\n~~~", "```\n\(text)"])
        case 6: return rng.pick(["---", "***", "- - -"])
        case 7, 8: return ""
        case 9: return text + "\u{2028}" + text
        default: return text
        }
    }

    mutating func document() -> String {
        var lines: [String] = []
        if rng.chance(8) { lines.append("---\ntitle: \(rng.pick(Self.words))\n---") }
        for _ in 0..<rng.int(1...25) { lines.append(line()) }
        return lines.joined(separator: "\n") + (rng.chance(50) ? "\n" : "")
    }

    mutating func lineRange(in source: String) -> NSRange {
        let ns = source as NSString
        return ns.lineRange(for: NSRange(location: rng.int(0...ns.length), length: 0))
    }

    /// A token of any kind (or `kind`) over `range`; quote prefixes stay inside it.
    mutating func token(over range: NSRange, kind: TokenKind? = nil) -> Token {
        Token(range: range, kind: kind ?? rng.pick(Self.kinds), prefixLength: rng.int(0...min(4, range.length)), nestingLevel: rng.int(1...3))
    }

    /// Arbitrary valid token ranges of every kind, overlapping heavily.
    mutating func tokens(in source: String) -> [Token] {
        let ns = source as NSString
        let length = ns.length
        guard length > 0 else { return [] }
        let quoteStarts = (0..<length).filter { ns.character(at: $0) == 0x3E }
        var tokens: [Token] = []
        for _ in 0..<rng.int(0...60) {
            var location = rng.int(0...length)
            if rng.chance(25), !quoteStarts.isEmpty { location = rng.pick(quoteStarts) }
            let span = rng.chance(15) ? length - location : min(length - location, rng.int(0...40))
            let atQuote = location < length && ns.character(at: location) == 0x3E && rng.chance(40)
            tokens.append(token(over: NSRange(location: location, length: span), kind: atQuote ? .blockquote : nil))
            if rng.chance(25), span > 2 {
                // A token nested in (or sharing the start of) the previous one.
                tokens.append(token(over: NSRange(location: location + rng.int(0...1), length: rng.int(1...(span - 1)))))
            }
            if rng.chance(15), location > 0 {
                // A later token starting earlier than the previous one.
                let start = rng.int(0...(location - 1))
                tokens.append(token(over: NSRange(location: start, length: min(length - start, rng.int(1...30)))))
            }
        }
        return tokens
    }

    /// `source` with a few runs of existing attributes, as a restyle finds.
    mutating func attributed(_ source: String) -> NSAttributedString {
        let string = NSMutableAttributedString(string: source)
        let length = string.length
        for _ in 0..<rng.int(0...6) where length > 0 {
            let start = rng.int(0...(length - 1))
            let range = NSRange(location: start, length: rng.int(1...(length - start)))
            switch rng.int(0...4) {
            case 0: string.addAttribute(.font, value: monoFont(ofSize: 13, weight: .bold), range: range)
            case 1: string.addAttribute(.foregroundColor, value: PlatformColor.systemRed, range: range)
            case 2:
                let style = NSMutableParagraphStyle()
                style.headIndent = CGFloat(rng.int(0...30))
                string.addAttribute(.paragraphStyle, value: style, range: range)
            case 3: string.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            default: string.addAttribute(.kern, value: 1.5, range: range)
            }
        }
        return string
    }

    /// A styler with random theme, typography, and spacing.
    mutating func styler() -> HighlightStyler {
        let styler = HighlightStyler()
        styler.style = rng.chance(50) ? DefaultMarkdownStyle() : GitHubMarkdownStyle()
        styler.fontFamily = rng.pick(FontFamily.allCases)
        styler.baseFontSize = CGFloat(rng.pick([7, 13, 16, 28]))
        styler.lineSpacing = CGFloat(rng.pick([0, 4, 9]))
        styler.headerSpacing = CGFloat(rng.pick([0, 0, 6]))
        return styler
    }

    mutating func configuration(in source: String) -> HighlightStylerEquivalenceTests.Configuration {
        let length = (source as NSString).length
        var configuration = HighlightStylerEquivalenceTests.Configuration()
        configuration.varyFontSizes = rng.chance(50)
        configuration.largerHeadings = rng.pick([nil, true, false])
        configuration.skipGeometryAttributes = rng.chance(20)
        if rng.chance(30) {
            let start = rng.int(0...length)
            configuration.plainGeometryRange = NSRange(location: start, length: rng.int(0...(length - start)))
        }
        if rng.chance(20) {
            let start = rng.int(0...length)
            configuration.visibleRange = NSRange(location: start, length: rng.int(0...(length - start)))
        }
        return configuration
    }
}
