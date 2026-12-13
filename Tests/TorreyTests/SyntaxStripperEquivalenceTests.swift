//
//  SyntaxStripperEquivalenceTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

/// `SyntaxStripper` must give exactly what the original quadratic
/// implementation (`LegacySyntaxStripper`) gave: the same UTF-16 text, the
/// same adjusted tokens, and the same PositionMap edits, whether the source
/// is a native Swift `String` or an NSString-bridged one.
///
/// The legacy stripper is the oracle only where its own text and map agree
/// (`StripConsistency`) and it strips nothing inside an image but the image.
/// Where tokens strip the same characters or partly overlap, its text drifted
/// from its map; and an image now owns its whole range, even shown as
/// written. There the new result must agree with itself instead, as it must
/// for every input.
///
/// `TORREY_STRIP_ORACLE_SCALES` (comma-separated fractions of the 2 MB fixture)
/// widens the fixture comparison; the default stays quick in debug builds.
final class SyntaxStripperEquivalenceTests: XCTestCase {

    /// Inputs compared with the legacy stripper, and inputs outside its domain
    /// (see above) where only consistency was checked.
    private var compared = 0
    private var drifted = 0

    /// Fails unless more than `fraction` of the inputs since the last call
    /// were compared with the legacy stripper, so narrowing it to its domain
    /// never quietly empties the oracle.
    private func assertMostlyCompared(_ fraction: Double, file: StaticString = #filePath, line: UInt = #line) {
        let total = compared + drifted
        XCTAssertGreaterThan(Double(compared), fraction * Double(total),
                             "only \(compared) of \(total) inputs were compared with the legacy stripper", file: file, line: line)
        compared = 0
        drifted = 0
    }

    // MARK: - Oracle comparisons

    func testCorpusMatchesLegacy() {
        for source in Self.corpus {
            assertMatchesLegacy(source)
            // Every line as the raw editing block, as Render-mode editing does.
            let ns = source as NSString
            var location = 0
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                assertMatchesLegacy(source, editingBlockRange: line)
                location = NSMaxRange(line)
            }
        }
        assertMostlyCompared(0.95)
    }

    func testImageReplacementsMatchLegacy() {
        for source in Self.corpus where source.contains("![") {
            let tokens = HighlightTokenizer().tokens(in: source)
            let images = tokens.filter { $0.kind == .image }.map(\.range)
            for replacement in ["\u{FFFC}", "photo", ""] {
                let replacements = Dictionary(uniqueKeysWithValues: images.map { ($0, replacement) })
                assertMatchesLegacy(source, tokens: tokens, imageReplacements: replacements)
            }
            let preserved = Dictionary(uniqueKeysWithValues: images.map { ($0, (source as NSString).substring(with: $0)) })
            assertMatchesLegacy(source, tokens: tokens, imageReplacements: preserved)
        }
        assertMostlyCompared(0.95)
    }

    func testRandomDocumentsMatchLegacy() {
        var random = RandomMarkdown(seed: 0xD0C5_0001)
        for _ in 0..<150 {
            let source = random.document()
            let tokens = HighlightTokenizer().tokens(in: source)
            assertMatchesLegacy(source, tokens: tokens)
            assertMatchesLegacy(source, tokens: tokens, editingBlockRange: random.range(in: source))
            let images = tokens.filter { $0.kind == .image }.map(\.range)
            if !images.isEmpty {
                let replacements = Dictionary(uniqueKeysWithValues: images.map {
                    ($0, random.rng.chance(50) ? "\u{FFFC}" : (source as NSString).substring(with: $0))
                })
                assertMatchesLegacy(source, tokens: tokens, imageReplacements: replacements)
            }
        }
        assertMostlyCompared(0.5)
    }

    /// Arbitrary token lists — nested, overlapping, same-location, empty, and
    /// splitting surrogate pairs — exercise every edit ordering the tokenizer
    /// could ever produce, not just the ones it does today.
    func testSyntheticTokensMatchLegacy() {
        var random = RandomMarkdown(seed: 0x70CE_0002)
        for _ in 0..<300 {
            let source = random.document()
            let tokens = random.tokens(in: source)
            assertMatchesLegacy(source, tokens: tokens)
            assertMatchesLegacy(source, tokens: tokens, editingBlockRange: random.range(in: source))
        }
        assertMostlyCompared(0.6)
    }

    func testLargeFixtureMatchesLegacy() {
        let scales = (ProcessInfo.processInfo.environment["TORREY_STRIP_ORACLE_SCALES"] ?? "0.005,0.02")
            .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let tokens = HighlightTokenizer().tokens(in: source)
            assertMatchesLegacy(source, tokens: tokens)
            let middle = (source as NSString).lineRange(for: NSRange(location: (source as NSString).length / 2, length: 0))
            assertMatchesLegacy(source, tokens: tokens, editingBlockRange: middle)
        }
        assertMostlyCompared(0.95)
    }

    // MARK: - Focused regressions

    /// A backslash hard break inside a stripped multi-line token: the legacy
    /// stripper removed it at `location + (deltas before it)`, which also
    /// counted the token's closing delimiters, so its text dropped the wrong
    /// character while its map dropped the backslash. The marker is
    /// now removed where the map says.
    func testHardBreakInsideStrippedTokenIsRemovedWhereTheMapSays() {
        let source = "**one\\\ntwo** and **three\\\nfour**\nplain\\\nlast"
        let tokens = [Token(range: NSRange(location: 0, length: 12), kind: .bold),
                      Token(range: NSRange(location: 17, length: 15), kind: .bold)]
        let legacy = LegacySyntaxStripper().strip(markdown: source, tokens: tokens)
        XCTAssertNotNil(StripConsistency.violation(source: source, text: legacy.cleanedText, map: legacy.positionMap))
        assertMatchesLegacy(source, tokens: tokens)
        assertMatchesLegacy(source)
        XCTAssertEqual(SyntaxStripper().strip(markdown: source, tokens: tokens).cleanedText, "one\ntwo and three\nfour\nplain\nlast")
    }

    /// A stripped token spanning a hard-break marker removes it with the rest
    /// of its syntax: the overlapping removals merge, once in text and map.
    /// (The legacy stripper removed the token's change and the marker in
    /// sequence, deleting unrelated characters.)
    func testHardBreakInsideStrippedSyntaxMergesWithIt() {
        let source = "x\\\n[a](b)\\\nmore text"
        let tokens = [Token(range: NSRange(location: 3, length: 10), kind: .link)]
        assertMatchesLegacy(source, tokens: tokens)
        let result = SyntaxStripper().strip(markdown: source, tokens: tokens)
        XCTAssertEqual(result.cleanedText, "x\nare text")
        XCTAssertEqual(result.positionMap.edits(inStage: 0, indices: 0..<result.positionMap.editCount(inStage: 0)).map(\.sourceOffset),
                       [1, 3, 5])
    }

    /// Inner tokens are stripped first; the enclosing token then strips the
    /// already-edited text and its range absorbs the inner length change.
    func testNestedAndSameLocationTokensMatchLegacy() {
        for source in ["> quote with `code` and **bold** inside", "- [x] task with *em* and [link](u)",
                       "| a `b` | **c** |\n|---|---|\n| `d` | e |", "1. **first** `x`\n   - nested *item*"] {
            assertMatchesLegacy(source)
        }
        let source = "**bold** tail"
        let sameStart = [Token(range: NSRange(location: 0, length: 8), kind: .bold),
                         Token(range: NSRange(location: 0, length: 13), kind: .italic),
                         Token(range: NSRange(location: 0, length: 13), kind: .tableRow)]
        assertMatchesLegacy(source, tokens: sameStart)
    }

    /// An outer token that ends inside an earlier edit reads part of it; the
    /// remainder of that edit must stay in place.
    func testTokenEndingInsideEarlierEditMatchesLegacy() {
        let source = "abc **déf 👋🏽** ghi `jk` l"
        let tokens = [Token(range: NSRange(location: 4, length: 12), kind: .bold),
                      Token(range: NSRange(location: 0, length: 9), kind: .tableRow),
                      Token(range: NSRange(location: 2, length: 20), kind: .blockquote),
                      Token(range: NSRange(location: 21, length: 4), kind: .codeInline)]
        assertMatchesLegacy(source, tokens: tokens)
    }

    // MARK: - Performance

    /// The legacy stripper rebuilt a native `String` once per stripped token:
    /// about 28 s for this 0.5 MB fixture in debug (17 s in release). One pass
    /// takes under a second, so only a quadratic regression trips this bound.
    func testNativeStringQuarterScaleStripIsFast() {
        let source = LargeMarkdownFixture.document(scale: 0.25)  // native Swift String, ~500k UTF-16 units
        let tokens = HighlightTokenizer().tokens(in: source)
        let clock = ContinuousClock()
        var result: SyntaxStripper.Result?
        let elapsed = clock.measure { result = SyntaxStripper().strip(markdown: source, tokens: tokens) }
        XCTAssertLessThan(elapsed, .seconds(10), "Stripping 0.5 MB took \(elapsed)")
        XCTAssertLessThan((result?.cleanedText as NSString?)?.length ?? .max, (source as NSString).length)
    }

    // MARK: - Helpers

    private struct TokenSnapshot: Equatable {
        let range: NSRange
        let kind: TokenKind
        let prefixLength: Int
        let nestingLevel: Int

        init(_ token: Token) {
            range = token.range
            kind = token.kind
            prefixLength = token.prefixLength
            nestingLevel = token.nestingLevel
        }
    }

    private func assertMatchesLegacy(_ source: String, tokens: [Token]? = nil, editingBlockRange: NSRange? = nil,
                                     imageReplacements: [NSRange: String] = [:],
                                     file: StaticString = #filePath, line: UInt = #line) {
        let tokens = tokens ?? HighlightTokenizer().tokens(in: source)
        for (backing, input) in [("native", source), ("bridged", Self.bridged(source))] {
            let context = "\(backing) source \(source.debugDescription.prefix(300)), editing block \(String(describing: editingBlockRange))"
            let expected = LegacySyntaxStripper().strip(markdown: input, tokens: tokens, editingBlockRange: editingBlockRange,
                                                        imageReplacements: imageReplacements)
            let actual = SyntaxStripper().strip(markdown: input, tokens: tokens, editingBlockRange: editingBlockRange,
                                                imageReplacements: imageReplacements)
            if let problem = StripConsistency.violation(source: input, text: actual.cleanedText, map: actual.positionMap) {
                XCTFail("text and map disagree: \(problem): \(context)", file: file, line: line)
            }
            let placed = StripConsistency.aligned(actual.adjustedTokens, sources: actual.adjustedTokenSources, count: tokens.count)
            if let problem = StripConsistency.tokenViolation(tokens: tokens, placed: placed, map: actual.positionMap,
                                                            textLength: (actual.cleanedText as NSString).length) {
                XCTFail("tokens and map disagree: \(problem): \(context)", file: file, line: line)
            }
            // No oracle where the legacy text drifted from its map (overlapping tokens), or
            // where it stripped part of an image, which now owns its range.
            guard StripConsistency.violation(source: input, text: expected.cleanedText, map: expected.positionMap) == nil,
                  !Self.editsInsideImages(expected.positionMap, source: input, tokens: tokens,
                                          editingBlockRange: editingBlockRange, imageReplacements: imageReplacements) else {
                drifted += 1
                continue
            }
            compared += 1
            XCTAssertEqual(Array(actual.cleanedText.utf16), Array(expected.cleanedText.utf16),
                           "cleanedText differs: \(context)", file: file, line: line)
            XCTAssertEqual(actual.adjustedTokens.map(TokenSnapshot.init), expected.adjustedTokens.map(TokenSnapshot.init),
                           "adjustedTokens differ: \(context)", file: file, line: line)
            XCTAssertEqual(Self.snapshot(of: actual.positionMap), Self.snapshot(of: expected.positionMap),
                           "PositionMap differs: \(context)", file: file, line: line)
            let sourceLength = (input as NSString).length
            let renderedLength = (expected.cleanedText as NSString).length
            for position in Self.probes(upTo: sourceLength + 1) {
                XCTAssertEqual(actual.positionMap.renderedPosition(fromSource: position),
                               expected.positionMap.renderedPosition(fromSource: position),
                               "renderedPosition(\(position)) differs: \(context)", file: file, line: line)
            }
            for position in Self.probes(upTo: renderedLength + 1) {
                for upstream in [false, true] {
                    XCTAssertEqual(actual.positionMap.sourcePosition(fromRendered: position, upstream: upstream),
                                   expected.positionMap.sourcePosition(fromRendered: position, upstream: upstream),
                                   "sourcePosition(\(position), upstream: \(upstream)) differs: \(context)", file: file, line: line)
                }
            }
        }
    }

    /// Whether an edit of `map` falls inside a stripped image without being
    /// its whole replacement: a token partly overlapping an image (or nested
    /// in one shown as written) that the legacy stripper stripped inside it.
    private static func editsInsideImages(_ map: PositionMap, source: String, tokens: [Token], editingBlockRange: NSRange?,
                                          imageReplacements: [NSRange: String]) -> Bool {
        let references = Set(MarkdownImageParser.references(in: source).map(\.sourceRange))
        let images = tokens.filter { token in
            token.kind == .image && (imageReplacements[token.range] != nil || references.contains(token.range))
                && editingBlockRange.map { NSIntersectionRange($0, token.range).length == 0 } ?? true
        }.map(\.range)
        guard !images.isEmpty else { return false }
        let edits = map.edits(inStage: 0, indices: 0..<map.editCount(inStage: 0))
            .map { NSRange(location: $0.sourceOffset, length: $0.sourceLength) }
        return images.contains { image in
            edits.contains { $0 != image && NSIntersectionRange($0, image).length > 0 }
        }
    }

    /// The whole stored state (edit list in order), whatever its layout.
    private static func snapshot(of map: PositionMap) -> String {
        var text = ""
        dump(map, to: &text)
        return text
    }

    /// Every position for short texts; an even spread for long ones.
    private static func probes(upTo limit: Int) -> [Int] {
        let step = max(1, limit / 400)
        return Array(stride(from: 0, through: limit, by: step))
    }

    /// The same text, backed by an NSString (as `NSTextView.string` edits are).
    private static func bridged(_ source: String) -> String {
        NSString(string: source) as String
    }

    static let corpus: [String] = [
        "", "plain", "# Hello World", "## Section", "### Subsection", "## Heading ##", "###### six ######",
        "**bold text**", "__bold text__", "*italic text*", "_italic_", "***bold italic***", "___bold italic___",
        "Use `code` here", "Use ``code with `inner` tick`` here", "```swift\nlet x = 1\n```", "~~~\ncode\n~~~",
        "```\n```", "```\n\n```", "```swift\nunclosed", "- Item one", "* star", "+ plus", "1) First item",
        "2. Second", "  - nested\n    - deeper", "> Quote text", "> outer\n>\n> > inner", ">> deep\n> > spaced",
        "> The best text editor is the one that gets out of your way.\n\n> Markdown is intended to be as easy-to-read and easy-to-write as is feasible.\n>\n> — John Gruber",
        "[Apple](https://apple.com)", "[t](https://e.com \"Title\")", "<https://example.com>", "<user@example.com>",
        "Visit https://example.com/path or www.example.com", "~~deleted~~", "---", "***", "___", "- - -",
        "| a | b |\n|---|:-:|\n| c | d |", "| `x` | **y** |\n| --- | --- |\n| [z](u) | w |",
        "- [x] Type some **bold** and *italic* text\n- [x] Create a list and press Return to auto-continue\n- [ ] Switch between all three modes",
        "* [X] upper\n  - [ ] nested", "# H1\n\nParagraph\n\n- List item", "**bold** and *italic* together",
        "Hello 👋 **world**", "🇯🇵 *flag* e\u{301} `ẹ́` 👨‍👩‍👧 **family**", "日本語の**太字**と`コード`",
        "line one\\\nline two\\\nline three", "escaped \\\\\nnext", "two spaces  \nnext", "**bold\\\nwrapped**",
        "---\ntitle: Notes\n---\n# After", "+++\nkey = 1\n+++\nbody", "Title\n=====\n\nSub\n---",
        "    indented code\n    more", "\\*not italic\\* and \\`not code\\`", "<!-- comment --> *x*",
        "![Lake](p.jpg)", "Before ![x](p.jpg) after", "![](q.png \"t\")", "![x **b**](p.jpg)\nA caption",
        "> ![a\n> b](p.jpg) tail", "- ![x](p.jpg)", "| Photo |\n| --- |\n| ![x](p.jpg) |", "![[p.jpg]]",
        "[![x](p.jpg)](https://example.com)", "`![x](p.jpg)`", "```\n![x](p.jpg)\n```", "line\\\n![x](p.jpg)\\\nend",
        "**a *b* c** and *a **b** c*", "**unclosed and `unclosed", "[[wiki]] &amp; [ref]",
        "Mixed\n\n## Blockquotes\n\n> one\n\n> two `c`\n>\n> — three\n\n## Mixed Content\n- [ ] task\\\n  more\n\n```\nfence\\\n```\n",
    ]
}

// MARK: - Random Markdown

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
}

/// Deterministic Markdown snippets covering every construct the stripper
/// touches, with Unicode (emoji, flags, ZWJ sequences, combining marks, CJK).
private struct RandomMarkdown {
    var rng: SplitMix64

    init(seed: UInt64) { rng = SplitMix64(state: seed) }

    private static let words = ["alpha", "Beta", "café", "naïve", "日本語", "👋🏽", "🇯🇵", "e\u{301}", "👨‍👩‍👧",
                                "✔\u{FE0F}", "Ωmega", "—", "x", "ab_c", "a*b"]
    private static let kinds: [TokenKind] = [.h1, .h2, .h3, .h4, .h5, .h6, .bold, .italic, .boldItalic, .strikethrough,
                                             .codeInline, .codeBlock, .list, .blockquote, .link, .autoLink, .image,
                                             .taskUnchecked, .taskChecked, .horizontalRule, .tableHeader,
                                             .tableSeparator, .tableRow, .frontmatter]

    private mutating func word() -> String { Self.words[rng.int(0...(Self.words.count - 1))] }

    private mutating func inline() -> String {
        switch rng.int(0...31) {
        case 0: "**\(word())**"
        case 1: "__\(word()) \(word())__"
        case 2: "*\(word())*"
        case 3: "_\(word())_"
        case 4: "***\(word())***"
        case 5: "___\(word())___"
        case 6: "~~\(word())~~"
        case 7: "`\(word())`"
        case 8: "``a `\(word())` b``"
        case 9: "[\(word())](https://example.com/\(rng.int(0...9)))"
        case 10: "[\(word())](https://example.com \"Title \(word())\")"
        case 11: "![\(word())](p\(rng.int(0...3)).jpg)"
        case 12: "![](q.png \"t\")"
        case 13: "<https://example.com/\(word())>"
        case 14: "<me@example.com>"
        case 15: "https://example.com/x?y=1"
        case 16: "www.example.com"
        case 17: "\\*not\\*"
        case 18: "**a *\(word())* c**"
        case 19: "*a **\(word())** c*"
        case 20: "**unclosed"
        case 21: "`unclosed"
        case 22: "[[\(word())]]"
        case 23: "![x **b**](p.jpg)"
        case 24: "<!-- \(word()) -->"
        case 25: "&amp;"
        case 26: "**\(word())\\"
        default: word()
        }
    }

    private mutating func line() -> String {
        let text = (0..<rng.int(1...6)).map { _ in inline() }.joined(separator: " ")
        switch rng.int(0...27) {
        case 0: return String(repeating: "#", count: rng.int(1...6)) + " " + text + (rng.chance(30) ? " ##" : "")
        case 1: return String(repeating: " ", count: rng.int(0...4)) + "- " + text
        case 2: return (rng.chance(50) ? "* " : "+ ") + text
        case 3: return "\(rng.int(1...12))" + (rng.chance(50) ? ". " : ") ") + text
        case 4: return ["- [ ] ", "- [x] ", "* [X] ", "  - [ ] "][rng.int(0...3)] + text
        case 5: return ["> ", ">> ", "> > ", ">"][rng.int(0...3)] + text
        case 6: return "| a | \(word()) |\n|---|:-:|\n| \(text) | c |"
        case 7: return ["```swift\n\(text)\n```", "~~~\n\(text)\n~~~", "```\n```", "```\n\(text)"][rng.int(0...3)]
        case 8: return ["---", "***", "___", "- - -"][rng.int(0...3)]
        case 9, 10: return ""
        case 11, 12: return text + "\\"
        case 13: return text + "  "
        case 14: return "    " + text
        case 15: return text + "\n" + (rng.chance(50) ? "===" : "---")
        case 16: return "> ![a\n> b](p.jpg) tail"
        case 17: return "**multi\\\nline**"
        case 18: return "   "
        case 19: return "\t- " + text
        default: return text
        }
    }

    mutating func document() -> String {
        var lines: [String] = []
        if rng.chance(10) { lines.append(rng.chance(50) ? "---\ntitle: \(word())\n---" : "+++\nk = 1\n+++") }
        for _ in 0..<rng.int(1...25) { lines.append(line()) }
        return lines.joined(separator: "\n") + (rng.chance(50) ? "\n" : "")
    }

    /// A range anywhere in `source` (UTF-16), possibly empty.
    mutating func range(in source: String) -> NSRange {
        let length = (source as NSString).length
        let location = rng.int(0...length)
        return NSRange(location: location, length: rng.int(0...(length - location)))
    }

    /// Arbitrary valid token ranges of every kind.
    mutating func tokens(in source: String) -> [Token] {
        let length = (source as NSString).length
        var tokens: [Token] = []
        for _ in 0..<rng.int(0...30) {
            let location = rng.int(0...length)
            let span = rng.chance(15) ? length - location : min(length - location, rng.int(0...24))
            let range = NSRange(location: location, length: span)
            let kind = Self.kinds[rng.int(0...(Self.kinds.count - 1))]
            tokens.append(Token(range: range, kind: kind, prefixLength: rng.int(0...3), nestingLevel: rng.int(1...3)))
            if rng.chance(20), span > 2 {
                // A token nested in (or sharing the start of) the previous one.
                let inner = NSRange(location: location + rng.int(0...1), length: rng.int(1...(span - 1)))
                tokens.append(Token(range: inner, kind: Self.kinds[rng.int(0...(Self.kinds.count - 1))]))
            }
        }
        return tokens
    }
}
