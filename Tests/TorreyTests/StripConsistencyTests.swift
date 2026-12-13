//
//  StripConsistencyTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

/// The agreement every strip and render keeps between its text, its
/// PositionMap and its token ranges, over randomised documents full of nested
/// and overlapping syntax (fixed seeds) and the inputs that once broke it.
final class StripConsistencyTests: XCTestCase {

    /// Inputs where text, map and tokens once disagreed: tokens stripping the
    /// same characters, partly overlapping tokens, tokens nested in a parent
    /// with closing syntax, and code spans in an image's alt text.
    static let knownOverlaps = [
        "*****", "_____", "- - -", "* * *", "- ---", "*a [b* c](u)", "[a *b](u) c*", "**a [b** c](u) d",
        "## x *y* #", "# **a** `b` ##", "**a *b* c**", "*a **b** c*", "~~a **b~~ c**",
        "    code\n```a`b\n* y\n```", "1) z\n```a`b\n1) z\n- [ ] t\n* y\n```", "> | a | b |\n> |---|---|",
        "![a `code` b](p.png)", "Before ![a `code` b](p.png) after `x`", "> ![a `c`\n> b](p.jpg) tail",
        "| ![a `b`](p.png) | x |\n|---|---|\n| `y` | z |", "- ![x `y`](p.png)", "**![a `b`](p.png)**",
        "# ![a `b`](p.png) #", "![`x`](p.png)![`y`](q.png)", "**one\\\ntwo** and **three\\\nfour**\nplain\\\nlast",
        "[a\\\nb](u) c", "| `  x` |\n|---|", "# a `#`", "> *>* x",
    ]

    func testKnownOverlapsStripConsistently() {
        for source in Self.knownOverlaps {
            assertStripConsistent(source)
            assertRendersConsistent(source, imageRendering: { _ in .placeholder })
            assertRendersConsistent(source, imageRendering: { _ in .marker })
            assertRendersConsistent(source, blockImages: true, imageRendering: { _ in .placeholder })
        }
    }

    func testRandomNestedDocumentsStripConsistently() {
        var random = NestedMarkdown(seed: 0x5EED_0003)
        for _ in 0..<300 {
            let source = random.document()
            let renderings = random.renderings(for: source)
            assertStripConsistent(source, imageRendering: { renderings[$0.sourceRange] ?? .marker })
            assertRendersConsistent(source, editingBlockRange: random.editingBlock(in: source),
                                    blockImages: random.rng.chance(40), flowParagraphs: random.rng.chance(70),
                                    imageRendering: { renderings[$0.sourceRange] ?? .marker })
        }
    }

    // MARK: - Assertions

    /// Strips `source` as Render mode would and checks the result agrees with itself.
    private func assertStripConsistent(_ source: String, imageRendering: (MarkdownImageReference) -> MarkdownRenderer.ImageRendering = { _ in .marker },
                                       file: StaticString = #filePath, line: UInt = #line) {
        let tokens = HighlightTokenizer().tokens(in: source)
        var replacements: [NSRange: String] = [:]
        for reference in MarkdownImageParser.references(in: source) {
            switch imageRendering(reference) {
            case .marker: break
            case .source: replacements[reference.sourceRange] = (source as NSString).substring(with: reference.sourceRange)
            case .placeholder: replacements[reference.sourceRange] = "\u{FFFC}"
            }
        }
        let result = SyntaxStripper().strip(markdown: source, tokens: tokens, imageReplacements: replacements)
        let context = "strip of \(source.debugDescription)"
        if let problem = StripConsistency.violation(source: source, text: result.cleanedText, map: result.positionMap) {
            XCTFail("\(context): \(problem)", file: file, line: line)
        }
        let placed = StripConsistency.aligned(result.adjustedTokens, sources: result.adjustedTokenSources, count: tokens.count)
        if let problem = StripConsistency.tokenViolation(tokens: tokens, placed: placed, map: result.positionMap,
                                                        textLength: (result.cleanedText as NSString).length) {
            XCTFail("\(context): \(problem)", file: file, line: line)
        }
    }

    /// Renders `source` and checks text, map, tokens and image ranges agree.
    private func assertRendersConsistent(_ source: String, editingBlockRange: NSRange? = nil, blockImages: Bool = false,
                                         flowParagraphs: Bool = true,
                                         imageRendering: (MarkdownImageReference) -> MarkdownRenderer.ImageRendering,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let renderer = MarkdownRenderer()
        renderer.flowParagraphs = flowParagraphs
        let result = renderer.render(source, editingBlockRange: editingBlockRange, blockImages: blockImages,
                                     imageRendering: imageRendering)
        let text = result.attributedString.string
        let length = (text as NSString).length
        let context = "render of \(source.debugDescription) (editing \(String(describing: editingBlockRange)), blockImages \(blockImages))"
        if let problem = StripConsistency.violation(source: source, text: text, map: result.positionMap, joinedBreaks: true) {
            XCTFail("\(context): \(problem)", file: file, line: line)
        }
        if let problem = StripConsistency.tokenViolation(tokens: result.sourceTokens, placed: result.renderedTokens,
                                                        map: result.positionMap, textLength: length) {
            XCTFail("\(context): \(problem)", file: file, line: line)
        }
        for image in result.images where image.rendering == .placeholder {
            let range = image.range
            guard range.location != NSNotFound, range.location >= 0, range.length == 1, NSMaxRange(range) <= length else {
                XCTFail("\(context): placeholder image at \(image.reference.sourceRange) has range \(range)", file: file, line: line)
                continue
            }
            XCTAssertEqual((text as NSString).character(at: range.location), 0xFFFC, "\(context): placeholder character", file: file, line: line)
            if !blockImages {
                XCTAssertEqual(result.positionMap.renderedRange(fromSource: image.reference.sourceRange), range,
                               "\(context): placeholder range is not the map's image", file: file, line: line)
            }
        }
    }
}

// MARK: - Consistency

/// What a strip or render must satisfy for its text, map and tokens to
/// describe the same transformation of the source.
enum StripConsistency {
    /// The first way `text` and `map` disagree about `source`, or nil: the map
    /// must end where the text ends, its edits (stage 0) must not overlap, and
    /// every source character outside them must appear at its mapped position
    /// (a line break may show as the space a joined soft break became when
    /// `joinedBreaks` is set). Later stages may only insert.
    static func violation(source: String, text: String, map: PositionMap, joinedBreaks: Bool = false) -> String? {
        let source = source as NSString, text = text as NSString
        let end = map.renderedPosition(fromSource: source.length)
        guard end == text.length else { return "the map ends at \(end) but the text at \(text.length)" }
        for stage in 1..<max(1, map.stageCount) {
            let edits = map.edits(inStage: stage, indices: 0..<map.editCount(inStage: stage))
            if let edit = edits.first(where: { $0.sourceLength != 0 }) { return "stage \(stage) edit \(edit) is not an insertion" }
        }
        var kept: [Range<Int>] = []
        var next = 0
        for edit in map.edits(inStage: 0, indices: 0..<map.editCount(inStage: 0)) {
            guard edit.sourceOffset >= next else { return "edit \(edit) overlaps the edit before it (ending at \(next))" }
            guard edit.sourceLength >= 0, edit.renderedLength >= 0, edit.sourceOffset + edit.sourceLength <= source.length else {
                return "edit \(edit) lies outside the source"
            }
            kept.append(next..<edit.sourceOffset)
            next = edit.sourceOffset + edit.sourceLength
        }
        kept.append(next..<source.length)
        for run in kept {
            for position in run {
                let rendered = map.renderedPosition(fromSource: position)
                guard rendered >= 0, rendered < text.length else { return "source \(position) maps outside the text, to \(rendered)" }
                let original = source.character(at: position), shown = text.character(at: rendered)
                guard shown == original || (joinedBreaks && original == 0x0A && shown == 0x20) else {
                    return "source \(position) (\(original)) shows as \(shown) at \(rendered)"
                }
            }
        }
        return nil
    }

    /// The first token placed anywhere but the map's image of its source
    /// range, or present when that image is empty or outside the text, or
    /// missing when it is not, unless an opaque token placed before it (from
    /// an earlier start, or longer from the same one) claimed its start: an
    /// image, or a token the map replaces whole where it starts.
    static func tokenViolation(tokens: [Token], placed: [Token?], map: PositionMap, textLength: Int) -> String? {
        guard placed.count == tokens.count else { return "\(placed.count) placed tokens for \(tokens.count) tokens" }
        let replacements = map.edits(inStage: 0, indices: 0..<map.editCount(inStage: 0))
            .filter { $0.sourceLength > 0 && $0.renderedLength > 0 }
            .map { NSRange(location: $0.sourceOffset, length: $0.sourceLength) }
        func claimedByAnother(_ index: Int) -> Bool {
            let token = tokens[index]
            return tokens.indices.contains { other in
                let owner = tokens[other]
                guard other != index, placed[other] != nil, NSLocationInRange(token.range.location, owner.range),
                      (owner.range.location, -owner.range.length, other) < (token.range.location, -token.range.length, index) else { return false }
                return owner.kind == .image || replacements.contains {
                    NSLocationInRange(token.range.location, $0) && NSLocationInRange($0.location, owner.range)
                }
            }
        }
        for (index, (token, placed)) in zip(tokens, placed).enumerated() {
            let image = map.renderedRange(fromSource: token.range)
            let visible = image.location >= 0 && image.length > 0 && NSMaxRange(image) <= textLength
            switch (visible, placed) {
            case (true, let placed?) where placed.range == image && placed.kind == token.kind: continue
            case (false, nil): continue
            case (true, nil) where claimedByAnother(index): continue
            default: return "\(token.kind) at \(token.range) placed at \(String(describing: placed?.range)), the map's image is \(image)"
            }
        }
        return nil
    }

    /// `adjusted[i]` placed at index `sources[i]` of `count` slots.
    static func aligned(_ adjusted: [Token], sources: [Int]?, count: Int) -> [Token?] {
        guard let sources else { return [] }
        var tokens = [Token?](repeating: nil, count: count)
        for (token, source) in zip(adjusted, sources) { tokens[source] = token }
        return tokens
    }
}

// MARK: - Nested Markdown

/// Deterministic documents dense in nesting and overlap: images with code
/// spans in their alt text (inline, multiline, in quotes, tables, lists,
/// emphasis and headings), rules that are also emphasis or list markers,
/// links crossing emphasis, headings with closing hashes, and fences the
/// tokenizer sees but CommonMark does not.
private struct NestedMarkdown {
    var rng: SplitMix64

    init(seed: UInt64) { rng = SplitMix64(state: seed) }

    private static let words = ["alpha", "café", "日本語", "👋🏽", "e\u{301}", "x", "ab_c", "a*b", "#", ">"]

    private mutating func pick<T>(_ options: [T]) -> T { options[rng.int(0...(options.count - 1))] }
    private mutating func word() -> String { pick(Self.words) }

    private mutating func inline() -> String {
        let w = word()
        return pick([
            "![\(w)](p.png)", "![a `\(w)` b](p.png)", "![`\(w)`](q.png \"t\")", "![x **\(w)**](p.jpg)", "![a *b* `c`](p.png)",
            "**![a `\(w)`](p.png)**", "[![x `c`](p.jpg)](https://e.com)", "*a [b* c](u)", "[a *b](u) c*", "**a [b** c](u)",
            "**a *\(w)* c**", "*a **\(w)** c*", "~~a **b~~ c**", "`code *star*`", "**one\\", "`\(w)`", "*\(w)*", "**\(w)**",
            "[\(w)](u)", "<https://e.com>", "https://e.com/x", "***\(w)***", "``a `\(w)` b``", w, w, w,
        ])
    }

    private mutating func line() -> String {
        let text = (0..<rng.int(1...4)).map { _ in inline() }.joined(separator: " ")
        switch rng.int(0...25) {
        case 0: return "## \(text) #"
        case 1: return "# \(text) ##"
        case 2: return "- \(text)"
        case 3: return pick(["- - -", "* * *", "*****", "_____", "- ---", "***", "---"])
        case 4: return "- [ ] \(text)"
        case 5: return "> \(text)"
        case 6: return "> | a | \(text) |\n> |---|---|"
        case 7: return "> ![a `c`\n> b](p.jpg) \(text)"
        case 8: return "![a\nb `c`](p.png) \(text)"
        case 9: return "| \(text) | ![a `b`](p.png) |\n|---|---|\n| x | \(text) |"
        case 10: return "```a`b\n- \(text)\n- [ ] \(word())\n```"
        case 11: return "```\n\(text)\n```"
        case 12: return text + "\\"
        case 13: return "**multi\\\nline** \(text)"
        case 14: return "[link\\\nacross](u) \(text)"
        case 15: return "1) \(text)"
        case 16, 17: return ""
        default: return text
        }
    }

    mutating func document() -> String {
        (0..<rng.int(1...12)).map { _ in line() }.joined(separator: "\n") + (rng.chance(50) ? "\n" : "")
    }

    /// A presentation for each image in `source`, mostly placeholders.
    mutating func renderings(for source: String) -> [NSRange: MarkdownRenderer.ImageRendering] {
        var renderings: [NSRange: MarkdownRenderer.ImageRendering] = [:]
        for reference in MarkdownImageParser.references(in: source) {
            renderings[reference.sourceRange] = pick([.placeholder, .placeholder, .marker, .source])
        }
        return renderings
    }

    /// Nil, one source line, or any range, as Render-mode editing passes them.
    mutating func editingBlock(in source: String) -> NSRange? {
        let ns = source as NSString
        switch rng.int(0...3) {
        case 0, 1: return nil
        case 2: return ns.lineRange(for: NSRange(location: rng.int(0...ns.length), length: 0))
        default:
            let location = rng.int(0...ns.length)
            return NSRange(location: location, length: rng.int(0...(ns.length - location)))
        }
    }
}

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
