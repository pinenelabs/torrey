//
//  StripSyntaxPatternTests.swift
//  TorreyTests
//
//  `SyntaxStripper.stripSyntax` applies patterns compiled once. Each must
//  strip exactly as its pattern string did through
//  `replacingOccurrences(of:with:options: .regularExpression)`, kept below.
//

import XCTest
@testable import Torrey

final class StripSyntaxPatternTests: XCTestCase {

    /// The kinds whose stripping uses a pattern. A code block strips by its
    /// fence structure (`FencedCodeBlock`) instead, so only its tokens compare,
    /// and only closed ones: the old patterns stripped a last line that looks
    /// like a fence even when it does not close the block.
    private static let kinds: [TokenKind] = [.h1, .h3, .h6, .bold, .boldItalic, .italic, .list, .blockquote, .link,
                                             .taskUnchecked, .taskChecked]

    /// `stripSyntax` for `kinds` as it was, compiling every pattern per call.
    private static func legacyStripSyntax(from text: String, tokenKind: TokenKind) -> String {
        var cleaned = text
        switch tokenKind {
        case .h1, .h2, .h3, .h4, .h5, .h6:
            // Heading delimiters accept horizontal whitespace on the same line.
            cleaned = cleaned.replacingOccurrences(of: "^#{1,6}\\h+", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "\\h+#+\\h*$", with: "", options: .regularExpression)
        case .bold:
            cleaned = cleaned.replacingOccurrences(of: "^(\\*\\*|__)", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "(\\*\\*|__)$", with: "", options: .regularExpression)
        case .boldItalic:
            cleaned = cleaned.replacingOccurrences(of: "^(\\*\\*\\*|___)", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "(\\*\\*\\*|___)$", with: "", options: .regularExpression)
        case .italic:
            cleaned = cleaned.replacingOccurrences(of: "^(\\*|_)", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "(\\*|_)$", with: "", options: .regularExpression)
        case .codeBlock:
            cleaned = cleaned.replacingOccurrences(of: "^(`{3,}|~{3,})[^\\n]*\\n?", with: "", options: .regularExpression)
            if cleaned.range(of: "^\\n(`{3,}|~{3,})[ \\t]*$", options: .regularExpression) != nil {
                cleaned = "\n"
            } else {
                cleaned = cleaned.replacingOccurrences(of: "\\n?(`{3,}|~{3,})[ \\t]*$", with: "", options: .regularExpression)
            }
        case .list:
            cleaned = cleaned.replacingOccurrences(of: "^([ \\t]*)[-*+][ \\t]+", with: "$1• ", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "^([ \\t]*)(\\d+)[.)][  \\t]+", with: "$1$2. ", options: .regularExpression)
        case .blockquote:
            cleaned = cleaned.replacingOccurrences(of: "^(?:>[ \\t]*)+", with: "", options: .regularExpression)
        case .link:
            if let match = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\([^\\)]+\\)").firstMatch(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length)),
               match.numberOfRanges >= 2 {
                cleaned = (cleaned as NSString).substring(with: match.range(at: 1))
            }
        // `\h*` (was `\s*`): the task-marker fix, so a marker never takes its line break.
        case .taskUnchecked:
            cleaned = cleaned.replacingOccurrences(of: "^([ \\t]*)[-*+] \\[ \\]\\h*", with: "$1\u{2610}\u{FE0E}  ", options: .regularExpression)
        case .taskChecked:
            cleaned = cleaned.replacingOccurrences(of: "^([ \\t]*)[-*+] \\[[xX]\\]\\h*", with: "$1\u{2611}\u{FE0E}  ", options: .regularExpression)
        default:
            XCTFail("\(tokenKind) strips without a pattern")
        }
        return cleaned
    }

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }
    }

    /// Every pattern-stripped token of the mixed fixture and a few edge cases.
    func testTokensStripAsBefore() {
        let source = LargeMarkdownFixture.document(scale: 0.05)
            + "\n# Closed ##\n###### six\n~~~\n\n~~~\n```\n```\n- [X]\tdone\n+ [ ]  open\n> > > deep\n>> tight\n[a](b \"t\")\n"
            + "* star\n10) ten\n2.  two\n___both___\n__strong__\n_em_\n"
        let stripper = SyntaxStripper()
        var checked = 0
        for token in HighlightTokenizer().tokens(in: source) where Self.kinds.contains(token.kind) || token.kind.isHeading || token.kind == .codeBlock {
            let text = (source as NSString).substring(with: token.range)
            if token.kind == .codeBlock, FencedCodeBlock(token: text as NSString)?.isClosed != true { continue }
            XCTAssertEqual(stripper.stripSyntax(from: text, tokenKind: token.kind), Self.legacyStripSyntax(from: text, tokenKind: token.kind),
                           "\(token.kind) \(text.debugDescription)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1_000)
    }

    /// Random text made of what the patterns look for, line breaks (before
    /// which `$` also matches) and non-ASCII digits and spaces included.
    func testRandomTextStripsAsBefore() {
        let pieces = ["#", "# ", "##", " #", "*", "**", "***", "_", "__", "___", "`", "```", "~~~", "-", "+", "1", "42", "\u{663}", ".", ")",
                      " ", "  ", "\t", "\n", "\r\n", "\u{2028}", "\u{85}", "\u{A0}", ">", "> ", "[", "]", "(", ")", "[x]", "[ ]", "[X]",
                      "text", "é", "日本", "❤️", "\u{FE0E}", "swift"]
        let stripper = SyntaxStripper()
        var rng = SplitMix64(state: 77)
        for _ in 0..<4_000 {
            let text = (0..<rng.int(0...12)).map { _ in rng.pick(pieces) }.joined()
            let kind = rng.pick(Self.kinds)
            XCTAssertEqual(stripper.stripSyntax(from: text, tokenKind: kind), Self.legacyStripSyntax(from: text, tokenKind: kind),
                           "\(kind) \(text.debugDescription)")
        }
    }

    func testHeadingPatternsStopAtTheLineBreak() {
        let stripper = SyntaxStripper()
        XCTAssertEqual(stripper.stripSyntax(from: "#\nNext", tokenKind: .h1), "#\nNext")
        XCTAssertEqual(stripper.stripSyntax(from: "# Title\n##", tokenKind: .h1), "Title\n##")
        XCTAssertEqual(stripper.stripSyntax(from: "#\u{A0}Title\t##", tokenKind: .h1), "Title")
    }

    /// A task marker's replacement keeps the line break after a bare marker
    /// (and the next line's indentation), so the next line stays its own line.
    func testTaskPatternsStopAtTheLineBreak() {
        let stripper = SyntaxStripper()
        XCTAssertEqual(stripper.stripSyntax(from: "- [ ]\n  next", tokenKind: .taskUnchecked), "\u{2610}\u{FE0E}  \n  next")
        XCTAssertEqual(stripper.stripSyntax(from: "- [x]\u{2028}next", tokenKind: .taskChecked), "\u{2611}\u{FE0E}  \u{2028}next")
        XCTAssertEqual(stripper.stripSyntax(from: "- [x] \u{A0}done", tokenKind: .taskChecked), "\u{2611}\u{FE0E}  done")
    }
}
