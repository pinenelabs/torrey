//
//  MarkdownSpliceFactsTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

/// The fact-check reparse against full parses, and facts built from a
/// Highlight tokenization against facts built from a `RenderResult`.
final class MarkdownSpliceFactsTests: XCTestCase {

    /// Render and Highlight build the same facts from the same source.
    func testRenderResultAndHighlightTokenizationGiveTheSameFacts() {
        var random = WindowRandom(seed: 0xFAC7_0001)
        var sources = WindowSpliceCorpus.all + [LargeMarkdownFixture.document(targetLength: 8_000)]
        for _ in 0..<40 { sources.append(WindowSpliceCorpus.randomDocument(using: &random)) }
        let renderer = MarkdownRenderer()
        for source in sources {
            let highlight = HighlightPresentation.tokenizing(source, with: HighlightTokenizer()).presentation.facts
            let result = renderer.render(source)
            guard let syntax = result.syntax else { return XCTFail("no syntax for \(WindowSpliceCorpus.escaped(source))") }
            let render = MarkdownSpliceFacts(source: source, tokens: result.sourceTokens, parsed: syntax,
                                             lineCrossings: result.lineCrossings, recognizesFrontmatter: renderer.recognizesFrontmatter)
            XCTAssertEqual(highlight, render, WindowSpliceCorpus.escaped(source))
        }
    }

    /// Whenever the reparse accepts an edit's window, its literals are the
    /// full parse's there, the full parse has no block literal or image
    /// there, and outside the window the full parse's facts are the stored
    /// ones moved by the edit. Declines are counted to watch for spurious ones.
    /// Sources with `]:` are left out: definitions are the rules' concern.
    func testCheckedLiteralsEqualAFullParse() {
        var random = WindowRandom(seed: 0xFAC7_0002)
        var accepted = 0, declined: [MarkdownSpliceDecline: Int] = [:], spurious = 0
        let replacements = WindowSpliceCorpus.inert + ["`", "<b>", "<div>", "    ", "\t", "\\", ">", "- ", "1. ", "***", "\n", "\n\n", "    x"]
        for round in 0..<500 {
            let source = round % 3 == 0 ? WindowSpliceCorpus.randomDocument(using: &random)
                : round % 3 == 1 ? WindowSpliceCorpus.proseDocument(using: &random) : random.element(WindowSpliceCorpus.all)
            let old = source as NSString
            let (presentation, _) = HighlightPresentation.tokenizing(source, with: HighlightTokenizer())
            let facts = presentation.facts
            let location = random.int(0...old.length)
            let length = random.chance(25) ? random.int(0...min(3, old.length - location)) : 0
            let range = NSRange(location: location, length: length)
            let replacement = random.element(replacements)
            let new = old.replacingCharacters(in: range, with: replacement) as NSString
            // Link reference definitions are global: the rules decline around them, not the reparse.
            guard !source.contains("]:"), !(new as String).contains("]:") else { continue }
            guard let (oldWindow, newWindow) = MarkdownSegments.windows(old: old, new: new, replacing: range, with: (replacement as NSString).length),
                  !facts.hazardIntersects(oldWindow) else { continue }
            let full = HighlightPresentation.tokenizing(new as String, with: HighlightTokenizer()).presentation.facts
            let delta = newWindow.length - oldWindow.length
            func outside(_ range: NSRange) -> Bool { NSMaxRange(range) <= newWindow.location || range.location >= NSMaxRange(newWindow) }
            func moved(_ range: NSRange) -> NSRange { range.location >= NSMaxRange(oldWindow) ? NSRange(location: range.location + delta, length: range.length) : range }
            func outsideOld(_ range: NSRange) -> Bool { NSMaxRange(range) <= oldWindow.location || range.location >= NSMaxRange(oldWindow) }
            let storedOutside = (facts.inlineLiterals.filter(outsideOld).map(moved), facts.blockLiterals.filter(outsideOld).map(moved),
                                 facts.references.map(\.sourceRange).filter(outsideOld).map(moved))
            let fullOutside = (full.inlineLiterals.filter(outside), full.blockLiterals.filter(outside), full.references.map(\.sourceRange).filter(outside))
            let context = "\(range) → \(replacement.debugDescription) in \(WindowSpliceCorpus.escaped(source))"
            do {
                let literals = try facts.checkedLiterals(oldWindow: oldWindow, newWindow: newWindow, in: new)
                accepted += 1
                XCTAssertEqual(literals, full.inlineLiterals.filter { !outside($0) }, context)
                XCTAssertTrue(full.blockLiterals.allSatisfy(outside), context)
                XCTAssertTrue(full.references.allSatisfy { outside($0.sourceRange) }, context)
                XCTAssertEqual(storedOutside.0, fullOutside.0, context)
                XCTAssertEqual(storedOutside.1, fullOutside.1, context)
                XCTAssertEqual(storedOutside.2, fullOutside.2, context)
            } catch {
                declined[error, default: 0] += 1
                // A decline is spurious when the full parse shows nothing it feared.
                if storedOutside.0 == fullOutside.0, storedOutside.1 == fullOutside.1, storedOutside.2 == fullOutside.2,
                   full.blockLiterals.allSatisfy(outside), full.references.allSatisfy({ outside($0.sourceRange) }),
                   !full.inlineLiterals.filter({ !outside($0) }).contains(where: { MarkdownSpliceFacts.containsLineBreak($0, in: new) }) {
                    spurious += 1
                }
            }
        }
        print("Fact check: \(accepted) accepted, declines \(declined), spurious \(spurious)")
        XCTAssertGreaterThan(accepted, 150)
    }
}
