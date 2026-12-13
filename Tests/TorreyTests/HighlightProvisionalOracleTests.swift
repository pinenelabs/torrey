//
//  HighlightProvisionalOracleTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// A provisional Highlight or Text state, once a full pass is installed over
/// it where `installRanges` says, leaves the storage exactly as a full pass
/// over the final source.
///
/// Every sequence starts from an exact storage (a full pass), applies edits
/// provisionally (each window restyled alone, as the editor does for large
/// documents), then installs a fresh full pass's styling, made on a plain
/// attributed string as the editor's off-main pass does, only in the install
/// ranges. The storage is then compared run by run with a full pass over a
/// new storage (both read the same way; Aqua pinned). Syntax that reaches
/// past windows (fences, HTML blocks, link definitions, frontmatter,
/// headings' closing runs, indented code) is typed often.
@MainActor final class HighlightProvisionalOracleTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE"] == "1" }

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    static let reaching = ["```", "~~~", "```\n", "\n```", "<div>", "\n<div>\n", "[x]: u", "]:", "---", "---\n", "    ", "\n    code",
                           "# ", "#", " #", "- [ ] ", "> ", "|", "| a |\n|---|", "`", "``", "[", "]", "](", "![", ")", "\n", "\n\n", "*", "**", "~~"]

    func testProvisionalEditsThenInstallMatchFullPass() {
        var random = WindowRandom(seed: 0x9A0_0001 ^ (UInt64(ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE_SEED"] ?? "") ?? 0))
        let documents = exhaustive ? 400 : 60
        var partial = 0, installed = 0, total = 0
        for document in 0..<documents {
            let settings = HighlightSettings(headerSpacing: document % 4 == 1 ? 8 : 0, largerHeadings: document % 5 == 2,
                                             textMode: document % 3 == 2)
            let source: String
            switch document % 3 {
            case 0: source = WindowSpliceCorpus.randomDocument(using: &random)
            case 1: source = WindowSpliceCorpus.proseDocument(using: &random)
            default: source = LargeMarkdownFixture.document(targetLength: 3_000, seed: UInt64(document))
            }
            var model = ProvisionalModel(source, settings: settings)
            for _ in 0..<random.int(1...6) { model.randomEdit(using: &random) }
            let context = "document \(document) \(settings): \(model.log.joined(separator: "; "))"
            guard model.assertInstalledMatchesFull(self, context) else { return }
            total += model.lastSourceLength
            installed += model.lastInstalledLength
            if model.lastInstalledLength < model.lastSourceLength / 2 { partial += 1 }
        }
        print("provisional installs: \(partial) of \(documents) partial; \(installed) of \(total) code units installed")
        XCTAssertGreaterThan(partial, documents / 3, "installs replace only what can differ")
    }

    /// Long sequences on the fixture, installing at random points, with the
    /// next provisional edits starting from the installed (exact) state.
    func testLongSequencesOnTheFixture() {
        var random = WindowRandom(seed: 0x9A0_0002)
        for textMode in [false, true] {
            var model = ProvisionalModel(LargeMarkdownFixture.document(scale: exhaustive ? 0.05 : 0.006), settings: HighlightSettings(textMode: textMode))
            var partial = 0
            let rounds = exhaustive ? 60 : 16
            for round in 0..<rounds {
                // Every other round, mostly inert text: the install stays near the edits.
                for _ in 0..<random.int(1...8) { model.randomEdit(using: &random, reachingPercent: round % 2 == 0 ? 60 : 5) }
                guard model.assertInstalledMatchesFull(self, "\(textMode ? "Text" : "Highlight") round \(round): \(model.log.suffix(8).joined(separator: "; "))") else { return }
                if ProcessInfo.processInfo.environment["TORREY_INSTALL_AUDIT"] == "1" {
                    print("Provisional install: text=\(textMode) round=\(round) installed=\(model.lastInstalledLength) total=\(model.lastSourceLength)")
                }
                if model.lastInstalledLength < model.lastSourceLength / 2 { partial += 1 }
                if !exhaustive, textMode, round == 4 {
                    XCTAssertTrue(model.state.tokens.contains { $0.kind == .codeBlock && $0.range == NSRange(location: 4805, length: 8540) })
                    XCTAssertEqual(model.lastInstalledLength, 8661)
                    XCTAssertEqual(model.lastSourceLength, 13345)
                }
            }
            let minimumPartial = !exhaustive && textMode ? 4 : rounds / 3
            XCTAssertGreaterThanOrEqual(partial, minimumPartial, "installs replace only what can differ; an unclosed fence requires installation through EOF")
        }
    }

    /// A state that began from an unknown storage installs everywhere.
    func testUnknownStateInstallsEverything() {
        let source = "# T\n\nPara `x`\n\n- [ ] a"
        var state = HighlightProvisionalState(source: source, tokens: [], codeBlockRanges: [])
        XCTAssertNil(state.installRanges(fullTokens: HighlightTokenizer().tokens(in: source)))
        let styler = HighlightSettings().makeStyler()
        _ = state.edit(NSRange(location: 5, length: 0), replacement: "x", newSource: "# T\n\nxPara `x`\n\n- [ ] a",
                       styling: HighlightSettings().styling, styler: styler, tokenizer: HighlightTokenizer())
        XCTAssertNil(state.installRanges(fullTokens: []))
        XCTAssertNil(state.dirty)
    }

    /// Windows too long to restyle (no line breaks at all) restyle only the inserted text.
    func testOverlongParagraphs() {
        let long = String(repeating: "word **bold** ", count: 6_000)
        var model = ProvisionalModel(long, settings: HighlightSettings())
        model.edit(NSRange(location: 40_000, length: 0), "`")
        model.edit(NSRange(location: 3, length: 0), "x")
        XCTAssertTrue(model.assertInstalledMatchesFull(self, "overlong"))
    }
}

/// An exact storage, then provisional edits, then a full pass installed where `installRanges` says.
@MainActor struct ProvisionalModel {
    let storage = NSTextStorage()
    let settings: HighlightSettings
    private let styler: HighlightStyler
    private let tokenizer = HighlightTokenizer()
    private(set) var state: HighlightProvisionalState
    private(set) var log: [String] = []
    private(set) var lastInstalledLength = 0
    private(set) var lastSourceLength = 0
    var source: String { state.source }

    init(_ source: String, settings: HighlightSettings) {
        self.settings = settings
        styler = settings.makeStyler()
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: source)
        let presentation = HighlightSpliceModel.fullPass(source, on: storage, settings: settings, styler: styler, tokenizer: tokenizer)
        state = HighlightProvisionalState(exact: presentation)
    }

    mutating func edit(_ range: NSRange, _ replacement: String) {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        let splice = state.edit(range, replacement: replacement, newSource: newSource, styling: settings.styling, styler: styler, tokenizer: tokenizer)
        storage.replaceCharacters(in: splice.replacedRange, with: splice.replacement)
        log.append("\(range) → \(replacement.debugDescription)")
    }

    mutating func randomEdit(using random: inout WindowRandom, reachingPercent: Int = 60) {
        let ns = source as NSString
        var location = random.int(0...ns.length)
        if random.chance(40) {
            let line = MarkdownSegments.line(containing: location, in: ns)
            location = random.chance(50) ? line.start : line.contentsEnd
        }
        if location < ns.length { location = ns.rangeOfComposedCharacterSequence(at: location).location }
        var length = random.chance(30) ? random.int(0...min(12, ns.length - location)) : 0
        if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
        let text = random.chance(reachingPercent) ? random.element(HighlightProvisionalOracleTests.reaching) : random.element(WindowSpliceCorpus.inert)
        edit(NSRange(location: location, length: length), length > 0 && random.chance(40) ? "" : text)
    }

    /// Installs a full pass and compares with a fresh one; the state then
    /// begins again from the installed (exact) storage.
    @discardableResult
    mutating func assertInstalledMatchesFull(_ test: XCTestCase, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let (presentation, tokens) = HighlightPresentation.tokenizing(source, with: tokenizer)
        if ProcessInfo.processInfo.environment["TORREY_INSTALL_AUDIT"] == "1" {
            print("Provisional install detail: \(context) code=\(tokens.filter { $0.kind == .codeBlock }.map { $0.range })")
        }
        let styled: NSMutableAttributedString
        switch settings.styling {
        case .highlight(let larger):
            styled = NSMutableAttributedString(string: source)
            styler.apply(tokens, to: styled, largerHeadings: larger)
        case .text(let base):
            styled = NSMutableAttributedString(string: source, attributes: base)
            styler.applyLayout(tokens, to: styled)
            styled.fixAttributes(in: NSRange(location: 0, length: styled.length))
        }
        let whole = NSRange(location: 0, length: storage.length)
        let ranges = state.installRanges(fullTokens: tokens) ?? [whole]
        storage.beginEditing()
        for range in ranges.reversed() where range.length > 0 {
            storage.replaceCharacters(in: range, with: styled.attributedSubstring(from: range))
        }
        storage.endEditing()
        lastInstalledLength = ranges.reduce(0) { $0 + $1.length }
        lastSourceLength = whole.length
        // A fresh full pass on a new storage.
        let fresh = NSTextStorage(string: source)
        _ = HighlightSpliceModel.fullPass(source, on: fresh, settings: settings, styler: styler, tokenizer: tokenizer)
        var location = 0
        while location < storage.length {
            var range = NSRange(), other = NSRange()
            let a = storage.attributes(at: location, effectiveRange: &range)
            let b = fresh.attributes(at: location, effectiveRange: &other)
            if !(a as NSDictionary).isEqual(to: b) {
                let keys = Set(a.keys).union(b.keys).filter { !((a[$0] as? NSObject)?.isEqual(b[$0]) ?? (b[$0] == nil)) }
                let detail = keys.map { "\($0.rawValue): \(String(describing: a[$0])) vs \(String(describing: b[$0]))" }
                XCTFail("\(context): attributes at \(location) (installed \(ranges)): \(detail)\nsource: \(WindowSpliceCorpus.escaped(source).prefix(600))",
                        file: file, line: line)
                return false
            }
            location = min(NSMaxRange(range), NSMaxRange(other))
        }
        state = HighlightProvisionalState(exact: presentation)
        log = []
        return true
    }
}
#endif
