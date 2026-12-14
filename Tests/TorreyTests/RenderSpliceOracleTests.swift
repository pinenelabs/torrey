//
//  RenderSpliceOracleTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Window splices leave Render state and text exactly as a full render.
///
/// Every step changes a `RenderSpliceModel` the way the editor will: an edit
/// (the caret then sits after it and its block shows raw) through
/// `RenderPresentation.edit`, or a caret move through `setRawBlock`; on a
/// decline, a full render. After each step the display text is compared run
/// by run with a fresh full render of the new source and raw block
/// (attachment-aware, appearance pinned to Aqua), and so is the state: map
/// stages and (under 4000 characters) every map answer, task items, code
/// blocks, bars in order, tables, images, raw-block bookkeeping, facts and
/// hazards. Declines are counted by reason. `TORREY_RENDER_ORACLE=1` runs long
/// sequences and the 2 MB fixture (release).
@MainActor final class RenderSpliceOracleTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_RENDER_ORACLE"] == "1" }
    /// `TORREY_RENDER_ORACLE_SEED` varies every random sequence.
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["TORREY_RENDER_ORACLE_SEED"] ?? "") ?? 0 }

    override func invokeTest() {
        RenderSettings.registerVulfMonoIfAvailable()
        // Colors with an alpha resolve per appearance: pin it for both sides.
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // MARK: - Corpora

    func testCorpusEditsMatchFullRender() {
        for (index, source) in RenderSpliceCorpus.all.enumerated() {
            for settings in [RenderSettings(), RenderSettings(showsRawBlock: false)] where settings.showsRawBlock || index % 2 == 0 {
                guard Self.checkEveryLine(of: source, settings: settings, self, "corpus \(index) \(settings)") else { return }
            }
        }
    }

    /// From the same source each time: inserts and deletes at the start,
    /// middle and end of every line with the caret there, and caret moves
    /// from each line to the next.
    @discardableResult
    static func checkEveryLine(of source: String, settings: RenderSettings, _ test: XCTestCase, _ context: String) -> Bool {
        var model = RenderSpliceModel(source, settings: settings)
        let ns = source as NSString
        var location = 0
        repeat {
            let line = MarkdownSegments.line(containing: location, in: ns)
            let length = line.contentsEnd - line.start
            for offset in Set([0, length / 2, length]) {
                for (text, deleting) in [("x", false), (" ", false), ("", true)] where !deleting || offset < length {
                    let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset)
                        : NSRange(location: line.start + offset, length: 0)
                    model.reset(source, caret: range.location)
                    let fast = model.edit(range, text)
                    guard model.assertMatchesFull(test, "\(context) line @\(line.start) \(range) → \(text.debugDescription) (\(fast ? "spliced" : "full"))") else { return false }
                }
            }
            if line.end < ns.length {
                model.reset(source, caret: line.start)
                let moved = model.moveCaret(to: line.end)
                guard model.assertMatchesFull(test, "\(context) caret \(line.start) → \(line.end) (\(String(describing: moved)))") else { return false }
            }
            location = line.end
        } while location < ns.length
        return true
    }

    // MARK: - Random sequences

    func testRandomStepsMatchFullRender() {
        let steps = exhaustive ? 3_000 : 240
        var random = WindowRandom(seed: 0x5E4D_0001 ^ seed)
        var model = RenderSpliceModel(LargeMarkdownFixture.document(scale: 0.005))
        for step in 0..<steps {
            if step % 60 == 59 {
                let sources = RenderSpliceCorpus.all + [LargeMarkdownFixture.document(scale: 0.003, seed: UInt64(step))]
                model.reset(random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : random.element(sources),
                            caret: 0)
            }
            let description = model.randomStep(using: &random)
            guard model.assertMatchesFull(self, "step \(step): \(description)") else { return }
        }
        // Random inserts include emoji, whose windows render in full (`fontFallback`).
        XCTAssertGreaterThan(model.splices, steps / 6, "splices: \(model.splices) of \(steps); declines \(model.sortedDeclines)")
        print("Render random steps: \(model.splices) spliced of \(steps) (\(model.movesSpliced) caret moves); declines \(model.sortedDeclines)")
    }

    func testRandomDocumentsMatchFullRender() {
        var random = WindowRandom(seed: 0x5E4D_0002 ^ seed)
        let count = exhaustive ? 600 : 60
        for document in 0..<count {
            let settings = RenderSettings(showsRawBlock: document % 4 != 3, imagesEnabled: document % 3 == 1)
            let source = random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : WindowSpliceCorpus.proseDocument(using: &random)
            var model = RenderSpliceModel(source, settings: settings, caret: random.int(0...(source as NSString).length))
            for step in 0..<12 {
                let description = model.randomStep(using: &random)
                guard model.assertMatchesFull(self, "document \(document) \(settings) step \(step): \(description)") else { return }
            }
        }
    }

    /// Fonts, heading sizes, header spacing, paragraph flow, raw blocks and images.
    func testSettingsMatrixMatchesFullRender() {
        var random = WindowRandom(seed: 0x5E4D_0003 ^ seed)
        let source = LargeMarkdownFixture.document(targetLength: 2_000) + "\n\n" + RenderSpliceCorpus.render.joined(separator: "\n\n")
        var combinations = 0
        for family in [FontFamily.vulfMonoCode, .sfMono, .sf] {
            for headerSizes in [true, false] {
                for flow in [true, false] {
                    for raw in [true, false] {
                        for spacing: CGFloat in [0, 8] {
                            combinations += 1
                            // Every family with every flag, but not every product of them.
                            guard (combinations + Int(spacing)) % 3 != 0 || family == .vulfMonoCode else { continue }
                            let settings = RenderSettings(family: family, headerSpacing: spacing, headerSizes: headerSizes,
                                                          flowParagraphs: flow, showsRawBlock: raw, imagesEnabled: combinations % 2 == 0)
                            var model = RenderSpliceModel(source, settings: settings, caret: random.int(0...(source as NSString).length))
                            for step in 0..<10 {
                                let description = model.randomStep(using: &random)
                                guard model.assertMatchesFull(self, "\(settings) step \(step): \(description)") else { return }
                            }
                            // A heading first in its segment, typed into, with and without spacing.
                            model.reset("Para\n\n# Heading\n\nText", caret: 10)
                            model.edit(NSRange(location: 10, length: 0), "x")
                            guard model.assertMatchesFull(self, "\(settings) heading edit") else { return }
                            model.moveCaret(to: 0)
                            guard model.assertMatchesFull(self, "\(settings) heading caret move") else { return }
                        }
                    }
                }
            }
        }
    }

    /// Fallback fonts: emoji, CJK, combining marks next to syntax, characters
    /// the base fonts lack, right-to-left text, with windows of one script
    /// after windows of another.
    func testUnicodeWindowsMatchFullRender() {
        var random = WindowRandom(seed: 0x5E4D_0004 ^ seed)
        for source in RenderSpliceCorpus.unicode {
            for family in [FontFamily.vulfMonoCode, .sf] {
                let settings = RenderSettings(family: family)
                guard Self.checkEveryLine(of: source, settings: settings, self, "unicode \(family)") else { return }
                var model = RenderSpliceModel(source, settings: settings)
                for step in 0..<(exhaustive ? 200 : 40) {
                    let ns = model.source as NSString
                    let description: String
                    if random.chance(40) {
                        let target = random.int(0...ns.length)
                        description = "caret \(target) (\(String(describing: model.moveCaret(to: target))))"
                    } else {
                        var location = random.int(0...ns.length)
                        if location < ns.length { location = ns.rangeOfComposedCharacterSequence(at: location).location }
                        let text = random.element(RenderSpliceCorpus.unicodeInserts)
                        model.moveCaret(to: location)
                        description = "insert \(text.debugDescription) @\(location) (\(model.edit(NSRange(location: location, length: 0), text) ? "spliced" : "full"))"
                    }
                    guard model.assertMatchesFull(self, "unicode \(family) step \(step): \(description)") else { return }
                }
                print("Render unicode \(family): \(model.splices) spliced; declines \(model.sortedDeclines)")
            }
        }
    }

    // MARK: - Coverage

    /// Typing prose (letters, digits, spaces, punctuation, or deleting one
    /// character) outside code blocks must splice at least 90% of the time,
    /// with the caret's block raw.
    func testProseKeystrokesSplice() {
        var model = RenderSpliceModel(LargeMarkdownFixture.document(scale: 0.005))
        var random = WindowRandom(seed: 0x5E4D_0005 ^ seed)
        var attempts = 0, spliced = 0
        var declined: [RenderSpliceDecline: Int] = [:]
        for step in 0..<300 {
            let ns = model.source as NSString
            let line = MarkdownSegments.line(containing: random.int(0...(ns.length - 1)), in: ns)
            guard !MarkdownSegments.isBlank(line, in: ns), !model.isInCodeBlock(line.range) else { continue }
            let offset = random.int(0...(line.contentsEnd - line.start))
            // Typing deletes what it typed: prose characters, not syntax.
            let deleting = offset > 0 && random.chance(25)
                && RenderSpliceCorpus.prose.contains(ns.substring(with: NSRange(location: line.start + offset - 1, length: 1)))
            let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset - 1)
                : NSRange(location: line.start + offset, length: 0)
            model.moveCaret(to: deleting ? NSMaxRange(range) : range.location)
            attempts += 1
            let before = model.declines
            if model.edit(range, deleting ? "" : random.element(WindowSpliceCorpus.keys)) {
                spliced += 1
            } else {
                for (reason, count) in model.declines where count != before[reason] { declined[reason, default: 0] += 1 }
            }
            if step % 50 == 49 { guard model.assertMatchesFull(self, "keystroke \(step)") else { return } }
        }
        XCTAssertTrue(model.assertMatchesFull(self, "after keystrokes"))
        let rate = Double(spliced) / Double(attempts)
        print("Render prose keystrokes: \(spliced) of \(attempts) spliced (\(Int(rate * 100))%); declines \(declined)")
        XCTAssertGreaterThanOrEqual(rate, 0.9, "\(spliced) of \(attempts) spliced; declines \(declined)")
    }

    /// Caret moves that change the raw block must splice at least 85% of the time.
    func testCaretMovesSplice() {
        var model = RenderSpliceModel(LargeMarkdownFixture.document(scale: 0.005))
        var random = WindowRandom(seed: 0x5E4D_0006 ^ seed)
        var attempts = 0, spliced = 0
        var declined: [RenderSpliceDecline: Int] = [:]
        for step in 0..<300 {
            let ns = model.source as NSString
            // Mostly nearby (arrow keys, clicks in view), sometimes anywhere.
            let target = random.chance(70)
                ? min(ns.length, max(0, model.caret + random.int(-400...400)))
                : random.int(0...ns.length)
            let before = model.declines
            guard let moved = model.moveCaret(to: target) else { continue }
            attempts += 1
            if moved {
                spliced += 1
            } else {
                for (reason, count) in model.declines where count != before[reason] { declined[reason, default: 0] += 1 }
            }
            if step % 50 == 49 { guard model.assertMatchesFull(self, "caret move \(step)") else { return } }
        }
        XCTAssertTrue(model.assertMatchesFull(self, "after caret moves"))
        let rate = Double(spliced) / Double(attempts)
        print("Render caret moves: \(spliced) of \(attempts) spliced (\(Int(rate * 100))%); declines \(declined)")
        XCTAssertGreaterThanOrEqual(rate, 0.85, "\(spliced) of \(attempts) spliced; declines \(declined)")
    }

    func testNestedListLinkRetainsItsDestinationAcrossWindows() {
        let source = RenderSpliceCorpus.nestedLink
        let note = (source as NSString).range(of: "detail")
        var moving = RenderSpliceModel(source, caret: note.location)
        moving.moveCaret(to: (source as NSString).range(of: "End").location)
        XCTAssertTrue(moving.assertMatchesFull(self, "leaving nested item"))
        XCTAssertEqual(moving.presentation.links.first?.url.absoluteString, "https://example.org/path_(one)")

        var editing = RenderSpliceModel(source, settings: RenderSettings(showsRawBlock: false), caret: note.location)
        editing.edit(NSRange(location: NSMaxRange(note), length: 0), "s")
        XCTAssertTrue(editing.assertMatchesFull(self, "editing nested item"))
        XCTAssertEqual(editing.presentation.links.first?.url.absoluteString, "https://example.org/path_(one)")
    }

    func testClosingHeadingSequenceKeepsEmphasisInTheWindow() {
        for raw in [false, true] {
            var model = RenderSpliceModel("Para\n\n# **b** x\nmore\n\nNext", settings: RenderSettings(showsRawBlock: raw), caret: 0)
            XCTAssertTrue(model.edit(NSRange(location: 14, length: 1), "#", movingCaret: false))
            XCTAssertTrue(model.assertMatchesFull(self, "closing heading sequence"))
        }
    }

    func testListColumnTracksTheWidestMarkerAcrossParagraphs() {
        let source = "100. Wide\n\n- Short\n\n- [ ] Task"
        var model = RenderSpliceModel(source, settings: RenderSettings(showsRawBlock: false))
        XCTAssertTrue(model.edit(NSRange(location: 14, length: 0), "x"))
        XCTAssertTrue(model.assertMatchesFull(self, "bullet shares the numbered column"))
        XCTAssertFalse(model.edit(NSRange(location: 0, length: 2), ""))
        XCTAssertTrue(model.assertMatchesFull(self, "narrower marker updates other paragraphs"))
        XCTAssertFalse(model.edit(NSRange(location: 0, length: 0), "10"))
        XCTAssertTrue(model.assertMatchesFull(self, "wider marker updates other paragraphs"))
    }

    // MARK: - Declines and splices

    /// Render-only reasons decline, and the full-render fallback matches.
    func testEditsThatCouldReachOtherWindowsDecline() {
        typealias Case = (source: String, location: Int, length: Int, text: String, reasons: Set<RenderSpliceDecline>)
        let cases: [Case] = [
            ("Para\n\n\u{2610}\u{FE0E} x\n\nNext", 10, 0, "y", [.syntax(.variationSelector)]),
            // Fonts lacking U+0301 (Vulf Mono) decline these for fallback first.
            ("Para\n\n**e** x\n\nNext", 11, 0, "\u{301}", [.composedCharacter, .fontFallback]),
            ("Para\n\n**e**\u{301} x\n\nNext", 13, 0, "y", [.notAuthoritative, .fontFallback]),
            ("Para\n\n日本語 x\n\nNext", 11, 0, "y", [.fontFallback]),
            ("Para\n\nPlain x\n\nNext", 12, 0, "\u{1F331}", [.fontFallback]),
            ("Para\n\n- [ ] task\n\nLater \u{1F331}", 14, 0, "s", [.fontFallback]),
            ("```\ncode\n```\n\nPara", 5, 0, "x", [.syntax(.hazard)]),
            ("Para\n\n![a](b.png) x\n\nNext", 18, 0, "y", [.syntax(.hazard)]),
        ]
        for (number, test) in cases.enumerated() {
            // The caret stays in the first block, so the edit's window renders without a raw block.
            for raw in [false, true] {
                var model = RenderSpliceModel(test.source, settings: RenderSettings(showsRawBlock: raw), caret: 0)
                let declinesBefore = model.declines
                let range = NSRange(location: test.location, length: test.length)
                XCTAssertFalse(model.edit(range, test.text, movingCaret: false), "case \(number) (\(test.reasons)) raw \(raw) spliced")
                let reasons = model.declines.filter { $0.value != declinesBefore[$0.key] }.map(\.key)
                XCTAssertTrue(reasons.count == 1 && test.reasons.contains(reasons[0]),
                              "case \(number) raw \(raw): \(reasons) for \(WindowSpliceCorpus.escaped(test.source)) \(range) → \(test.text.debugDescription)")
                XCTAssertTrue(model.assertMatchesFull(self, "case \(number) (\(test.reasons)) fallback"))
            }
        }
        // A full render whose strips overlap (`*****` is a rule and bold) is not authoritative.
        var model = RenderSpliceModel("Para\n\n*****\n\nNext", settings: RenderSettings(showsRawBlock: false))
        if !model.presentation.isAuthoritative {
            XCTAssertFalse(model.edit(NSRange(location: 1, length: 0), "x"))
            XCTAssertEqual(model.declines[.notAuthoritative], 1)
        }
        XCTAssertTrue(model.assertMatchesFull(self, "overlap fallback"))
    }

    func testRevealingTheWidestListMarkersRecomputesOtherParagraphs() {
        let source = "1. one\n2. two\n\n- [x] done\n- [ ] todo"
        for raw in [true, false] {
            var model = RenderSpliceModel(source, settings: RenderSettings(showsRawBlock: raw), caret: 21)
            XCTAssertTrue(model.edit(NSRange(location: 21, length: 0), "!"))
            XCTAssertTrue(model.assertMatchesFull(self, "task edit"))
            if raw {
                XCTAssertEqual(model.moveCaret(to: 0), false)
                XCTAssertEqual(model.declines[.windowRender], 1)
                XCTAssertTrue(model.assertMatchesFull(self, "numbered list revealed"))
            }
        }
    }

    func testOrdinaryEditsAndMovesSplice() {
        let cases: [(String, Int, Int, String)] = [
            ("# Title\n\nPara one\nmore\n\n- item", 12, 0, "x"),
            ("# Title\n\nPara one\nmore\n\n- item", 2, 0, "x"),
            ("# Title\n\nPara one\nmore\n\n- item", 27, 0, " and more"),
            ("Para [a](b) end\n\nNext", 13, 0, "x"),
            ("Para `code` end\n\nNext", 7, 0, "x"),
            ("> quote **bold**\n> more\n\nNext", 10, 1, ""),
            ("> a\n>\n> > b\n\nNext", 10, 0, "c"),
            ("| a | b |\n|---|---|\n| 1 | 2 |\n\nText", 23, 0, "9"),
            // A wider marker outside both windows keeps the shared column fixed.
            ("1. one\n2. two\n\n- [x] done\n- [ ] todo\n\n100. Wider", 21, 0, "!"),
            ("Line\\\nnext\n\nTwo  \nbreak", 8, 0, "x"),
            ("Para\n\n- [ ] task one\n- [x] task two\n\nEnd", 14, 0, "s"),
        ]
        for (source, location, length, text) in cases {
            for raw in [true, false] {
                var model = RenderSpliceModel(source, settings: RenderSettings(showsRawBlock: raw), caret: location)
                XCTAssertTrue(model.edit(NSRange(location: location, length: length), text),
                              "declined \(model.declines) for \(WindowSpliceCorpus.escaped(source)) @\(location) raw \(raw)")
                XCTAssertTrue(model.assertMatchesFull(self, "\(WindowSpliceCorpus.escaped(source)) raw \(raw)"))
                if raw {
                    XCTAssertNotEqual(model.moveCaret(to: 0), false, "caret move declined \(model.declines) for \(WindowSpliceCorpus.escaped(source))")
                    XCTAssertTrue(model.assertMatchesFull(self, "\(WindowSpliceCorpus.escaped(source)) caret to 0"))
                }
            }
        }
    }

    /// An edit away from the caret's block re-renders both windows: the old
    /// raw block's without it, the edit's with the new one.
    func testEditAwayFromTheRawBlockSplicesBothWindows() {
        let source = "# One\n\nFirst **para**\nmore\n\n- [ ] task\n\n> quote\n\nLast para"
        var model = RenderSpliceModel(source, caret: 9)
        // The caret moves from the paragraph into the quote with the edit.
        XCTAssertTrue(model.edit(NSRange(location: 42, length: 0), "z"), "declines \(model.declines)")
        XCTAssertEqual(model.lastStorageEditCount, 2)
        XCTAssertTrue(model.assertMatchesFull(self, "edit after the raw block"))
        // And from the quote into the heading.
        XCTAssertTrue(model.edit(NSRange(location: 2, length: 0), "Z"), "declines \(model.declines)")
        XCTAssertEqual(model.lastStorageEditCount, 2)
        XCTAssertTrue(model.assertMatchesFull(self, "edit before the raw block"))
        // An edit that leaves the caret in its block: one window.
        XCTAssertTrue(model.edit(NSRange(location: 30, length: 0), "y", movingCaret: false), "declines \(model.declines)")
        XCTAssertEqual(model.lastStorageEditCount, 1)
        XCTAssertTrue(model.assertMatchesFull(self, "edit away from the raw block"))
    }

    // MARK: - Line structure

    func testClosedFenceBodiesAndDelimiterChanges() {
        let settings = RenderSettings(showsRawBlock: false, allowsLineStructureChanges: true)
        for body in ["", "one", "one\n\ntwo"] {
            let prefix = "Before\n\n```swift\n"
            let source = prefix + body + "\n```\n\nAfter **here**"
            var model = RenderSpliceModel(source, settings: settings)
            for key in ["x", "\n", "y"] {
                let range = NSRange(location: prefix.utf16.count, length: 0)
                XCTAssertTrue(model.edit(range, key), "body \(body.debugDescription) key \(key.debugDescription) \(model.sortedDeclines)")
                guard model.assertMatchesFull(self, "fence body \(body.debugDescription) key \(key.debugDescription)") else { return }
            }
            XCTAssertTrue(model.edit(NSRange(location: prefix.utf16.count, length: 1), "z"), model.sortedDeclines)
            guard model.assertMatchesFull(self, "same-length replacement") else { return }
            XCTAssertFalse(model.edit(NSRange(location: prefix.utf16.count, length: 0), "```\n"))
            guard model.assertMatchesFull(self, "premature close") else { return }
        }
        let start = "Before\n\n```swift\nlet x = 1\n\n```\n"
        var below = RenderSpliceModel(start + "First line\n\nLast", settings: settings)
        for key in ["x", "\n", "More"] {
            XCTAssertTrue(below.edit(NSRange(location: start.utf16.count + 5, length: 0), key), below.sortedDeclines)
            guard below.assertMatchesFull(self, "directly below a fence") else { return }
        }
        var open = RenderSpliceModel("```swift\nabc", settings: settings)
        XCTAssertFalse(open.edit(NSRange(location: 8, length: 0), "x"))
        _ = open.assertMatchesFull(self, "unclosed fence")
    }

    /// With line breaks and blank-line changes allowed, every step still matches a full render.
    func testLineStructureEditsMatchFullRender() {
        var random = WindowRandom(seed: 0x5E4D_0007 ^ seed)
        let count = exhaustive ? 300 : 30
        for document in 0..<count {
            let settings = RenderSettings(showsRawBlock: document % 3 != 2, allowsLineStructureChanges: true)
            let source = random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : WindowSpliceCorpus.proseDocument(using: &random)
            var model = RenderSpliceModel(source, settings: settings)
            for step in 0..<10 {
                let description = model.randomStep(using: &random, lineBreaks: true)
                guard model.assertMatchesFull(self, "document \(document) step \(step): \(description)") else { return }
            }
        }
    }

    // MARK: - 2 MB

    func testFullSizeFixtureMatchesFullRender() throws {
        try XCTSkipUnless(exhaustive, "Set TORREY_RENDER_ORACLE=1 (release) for the 2 MB oracle.")
        var model = RenderSpliceModel(LargeMarkdownFixture.document(scale: 1.0))
        var random = WindowRandom(seed: 0x5E4D_0008 ^ seed)
        for step in 0..<300 {
            // Inert edits and caret moves: a random fence or `[` at 2 MB makes
            // every later full render (each decline) take many seconds.
            let description = model.randomStep(using: &random, syntaxPercent: 0)
            if step % 30 == 29 { guard model.assertMatchesFull(self, "step \(step): \(description)") else { return } }
        }
        XCTAssertTrue(model.assertMatchesFull(self, "end"))
        print("2 MB Render: \(model.splices) spliced of 300 (\(model.movesSpliced) caret moves); declines \(model.sortedDeclines)")
    }
}

// MARK: - Corpus

enum RenderSpliceCorpus {
    /// Cases specific to Render.
    static let nestedLink = "- Reading\n\n    - [Page](https://example.org/path_(one)) detail\n\nEnd"

    static let render: [String] = [
        nestedLink,
        "Para\n\n# Heading first\n\nText\n\n## Another ##\nwith a line",
        "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\nText after\n\n| c |\n| --- |\n| 5 |",
        "> a\n>\n> > b\n>> c\n> \n\nText\n\n>\n> bare\n\n> > > deep\n> back",
        "Para `code\nspan` end\n\nNext `x` here\n\nTail",
        "Line\\\nnext\\\nlast\n\nTwo  \nbreak  \nend\n\nEnd\\",
        "#\n\nfoo\n\n- [ ]\n\n  x\n\n[a\n\nb](c) d\n\nTail",
        "---\ntitle: closed\n---\n\nBody\n\n---\n\nMore",
        "---\nopen\n\nBody **b**\n\nMore",
        "a\r\nb **c**\r\n\r\nd\r\n\r\ne",
        "a\u{2028}b\u{2028}\u{2028}c\n\nd **e**\u{2028}\n\nf",
        "*****\n\n***bold* text**\n\n- * * *\n\nAfter",
        "# [a](b) title\n\nText [c](d) and ## not\n\n## [e](f) ##\n\n# **b** #\n\nEnd",
        "- a\n\n      code *x*\n\nPara",
        "Text ![a](b.png) more\n\n![c](d.png)\n\nPara ![e](f.gif) after\n\nTail **x**",
        "1. one\n2. two\n   continued\n\n- [x] done *it*\n- [ ] todo `c`\n  - [ ] nested\n\nEnd",
        "Para with **bold\ncontinued** across\n\nNext *it\nalic* here",
        "Visit https://example.com and <id\u{40}example.org>\n\n[l](u \"title\") and [m](v)",
        "Para one\nPara two\nPara three\n\n> q one\n> q two\n\n- l one\n  cont",
        // A moved code style splits the first emoji, whose 15 pt fallback face
        // later emoji then reuse (until the raw block covers that line).
        "***\n===`c` #``d``text\n1. \u{2028}`c`e\u{301}e\u{301}``d````d``\n    - word\n\n# |  #~~s~~_u_\n+++)\r\n***\u{1f331}``d`` **b**\n\nhttps://x.y``d``_u_[\\\n`````d``|\\\n2)     |word\ne\u{301}_u_word)|\n<b>![i](p)text\u{2028}```\n~~\n```_u_\r\n* \u{1f331}\u{2028}***https://Qx.y   \n\n~~~(\u{1f331}] #",
    ]

    static let unicode: [String] = WindowSpliceCorpus.unicode + [
        "中文 段落 **粗体** 文本\n\n日本語の 段落 *斜体*\n\n한국어 **굵게** 텍스트\n\n中文 again",
        "→ ★ ∑ ⌘ arrows\n\n- [ ] ☐ task ★\n- [x] ✓ done\n\n★ line",
        "e\u{301} **é** ü\u{308}\n\nZ\u{335} glitch\n\nplain",
    ]

    /// Characters typing prose deletes (letters, digits, spaces, punctuation; no Markdown syntax).
    static let prose = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,;:'\"?&".map(String.init))

    static let unicodeInserts = ["日", "中文", "→", "★", "🌱", "👍🏽", "é", "e\u{301}", "a", " ", "ש", "∑"]

    static var all: [String] { WindowSpliceCorpus.all + render + unicode.suffix(3) }
}

// MARK: - Model

struct RenderSettings: CustomStringConvertible {
    var family: FontFamily = .vulfMonoCode
    var fontSize: CGFloat = 16
    var lineSpacing: CGFloat = 4
    var headerSpacing: CGFloat = 0
    var headerSizes = true
    var flowParagraphs = true
    var showsRawBlock = true
    var imagesEnabled = false
    var allowsLineStructureChanges = false

    var description: String {
        "Render \(family.rawValue) sizes \(headerSizes) flow \(flowParagraphs) raw \(showsRawBlock) images \(imagesEnabled) spacing \(headerSpacing)"
    }

    /// Optionally register a local font family to exercise missing glyphs.
    static func registerVulfMonoIfAvailable() {
        guard let directory = ProcessInfo.processInfo.environment["TORREY_VULF_FONTS_DIR"] else { return }
        for face in ["Regular", "Bold", "Italic", "BoldItalic", "Light", "LightItalic", "Black", "BlackItalic"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("VulfMonoCode-\(face).dataset/VulfMonoCode-\(face).otf")
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    func makeRenderer() -> MarkdownRenderer {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = fontSize
        renderer.fontFamily = family
        renderer.lineSpacing = lineSpacing
        renderer.headerSpacing = headerSpacing
        renderer.headerSizes = headerSizes
        renderer.flowParagraphs = flowParagraphs
        return renderer
    }

    /// `MacEditorViewController.reRender`'s closure: photos for allowed
    /// destinations when images are on, the authored source when off.
    var imageRendering: (MarkdownImageReference) -> MarkdownRenderer.ImageRendering {
        imagesEnabled ? { $0.destination.hasSuffix(".png") ? .placeholder : .marker } : { _ in .source }
    }
}

/// A Render display and its `RenderPresentation`, changed the way the editor changes them.
@MainActor struct RenderSpliceModel {
    private(set) var presentation: RenderPresentation
    private(set) var display: NSMutableAttributedString
    /// The caret, in source coordinates.
    private(set) var caret: Int
    let settings: RenderSettings
    let renderer: MarkdownRenderer
    private(set) var splices = 0
    private(set) var movesSpliced = 0
    private(set) var declines: [RenderSpliceDecline: Int] = [:]
    private(set) var lastStorageEditCount = 0
    var source: String { presentation.source }
    var sortedDeclines: String { declines.sorted { $0.value > $1.value }.map { "\($0.key.rawValue): \($0.value)" }.joined(separator: ", ") }

    init(_ source: String, settings: RenderSettings = RenderSettings(), caret: Int = 0) {
        self.settings = settings
        renderer = settings.makeRenderer()
        self.caret = min(caret, (source as NSString).length)
        (presentation, display) = Self.full(source, raw: Self.rawBlock(in: source, at: self.caret, settings: settings),
                                            settings: settings, renderer: renderer)
    }

    static func rawBlock(in source: String, at caret: Int, settings: RenderSettings) -> NSRange? {
        settings.showsRawBlock ? MarkdownBlock.editingBlock(in: source, at: caret) : nil
    }

    /// `MacEditorViewController.reRender`: a full render, its state, and its text.
    static func full(_ source: String, raw: NSRange?, settings: RenderSettings, renderer: MarkdownRenderer)
        -> (RenderPresentation, NSMutableAttributedString) {
        var (presentation, result) = RenderPresentation.rendering(source, rawBlock: raw, blockImages: settings.imagesEnabled,
                                                                  renderer: renderer, imageRendering: settings.imageRendering)
        presentation.allowsLineStructureChanges = settings.allowsLineStructureChanges
        return (presentation, NSMutableAttributedString(attributedString: result.attributedString))
    }

    mutating func reset(_ source: String, caret: Int) {
        self.caret = min(caret, (source as NSString).length)
        (presentation, display) = Self.full(source, raw: Self.rawBlock(in: source, at: self.caret, settings: settings),
                                            settings: settings, renderer: renderer)
    }

    /// Whether the source lines `sourceRange` show inside a code block or are its fences.
    func isInCodeBlock(_ sourceRange: NSRange) -> Bool {
        let text = (source as NSString).substring(with: sourceRange).trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("```") || text.hasPrefix("~~~") { return true }
        let rendered = presentation.map.renderedRange(fromSource: sourceRange)
        return presentation.codeBlockRanges.contains { NSIntersectionRange($0, rendered).length > 0 || NSLocationInRange(rendered.location, $0) }
    }

    private mutating func apply(_ splice: RenderPresentation.Splice) {
        for edit in splice.storageEdits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
        lastStorageEditCount = splice.storageEdits.count
    }

    /// Replaces `range` of the source; the caret then follows the replacement
    /// (`movingCaret`) or keeps its place. Returns whether the splice applied.
    @discardableResult
    mutating func edit(_ range: NSRange, _ replacement: String, movingCaret: Bool = true) -> Bool {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        let delta = (replacement as NSString).length - range.length
        let newCaret = movingCaret ? range.location + (replacement as NSString).length
            : (caret >= NSMaxRange(range) ? caret + delta : min(caret, range.location))
        let newRaw = Self.rawBlock(in: newSource, at: newCaret, settings: settings)
        caret = newCaret
        do {
            let splice = try presentation.edit(range, replacement: replacement, newSource: newSource, rawBlock: newRaw,
                                               renderer: renderer, imageRendering: settings.imageRendering)
            apply(splice)
            splices += 1
            return true
        } catch {
            declines[error, default: 0] += 1
            (presentation, display) = Self.full(newSource, raw: newRaw, settings: settings, renderer: renderer)
            return false
        }
    }

    /// Moves the caret; returns whether the raw-block splice applied, or nil
    /// when the raw block did not change.
    @discardableResult
    mutating func moveCaret(to location: Int) -> Bool? {
        caret = min(max(0, location), (source as NSString).length)
        let newRaw = Self.rawBlock(in: source, at: caret, settings: settings)
        guard newRaw != presentation.rawBlock else { return nil }
        do {
            apply(try presentation.setRawBlock(newRaw, renderer: renderer, imageRendering: settings.imageRendering))
            splices += 1
            movesSpliced += 1
            return true
        } catch {
            declines[error, default: 0] += 1
            (presentation, display) = Self.full(source, raw: newRaw, settings: settings, renderer: renderer)
            return false
        }
    }

    /// One random change: a caret move, or an edit (mostly inert text,
    /// sometimes syntax) inserted, deleted or replaced anywhere, at line
    /// edges and on blank lines too, usually with the caret there first.
    mutating func randomStep(using random: inout WindowRandom, lineBreaks: Bool = false, syntaxPercent: Int = 15) -> String {
        let ns = source as NSString
        guard ns.length > 0 else {
            edit(NSRange(location: 0, length: 0), "x")
            return "insert into empty"
        }
        if random.chance(25) {
            let target = random.chance(60) ? min(ns.length, max(0, caret + random.int(-200...200))) : random.int(0...ns.length)
            return "caret \(caret) → \(target) (\(String(describing: moveCaret(to: target))))"
        }
        var location: Int
        switch random.int(0...99) {
        case 0..<65:
            location = random.int(0...ns.length)
        case 65..<85:
            let line = MarkdownSegments.line(containing: random.int(0...ns.length), in: ns)
            location = random.chance(50) ? line.start : line.contentsEnd
        default:
            // A blank line (or a line next to one), where windows begin and end.
            location = random.int(0...ns.length)
            var line = MarkdownSegments.line(containing: location, in: ns)
            var scanned = 0
            while !MarkdownSegments.isBlank(line, in: ns), line.end < ns.length, scanned < 40 {
                line = MarkdownSegments.line(containing: line.end, in: ns)
                scanned += 1
            }
            location = random.chance(60) ? line.start : (random.chance(50) ? line.end : max(0, line.start - 1))
            location = min(location, ns.length)
        }
        if location < ns.length { location = ns.rangeOfComposedCharacterSequence(at: location).location }
        var syntax = WindowSpliceCorpus.syntax
        if !lineBreaks { syntax.removeAll { $0.contains("\n") } }
        let text = random.chance(100 - syntaxPercent) ? random.element(WindowSpliceCorpus.inert) : random.element(syntax)
        var length = random.chance(30) ? random.int(0...min(4, ns.length - location)) : 0
        if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
        let replacement = length > 0 && random.chance(50) ? "" : (lineBreaks && random.chance(10) ? random.element(["\n", "\n\n", "x\ny"]) : text)
        let range = NSRange(location: location, length: min(length, ns.length - location))
        let movesFirst = random.chance(75)
        if movesFirst { moveCaret(to: NSMaxRange(range)) }
        let spliced = edit(range, replacement, movingCaret: movesFirst || random.chance(50))
        return "\(range) → \(replacement.debugDescription)\(movesFirst ? "" : " away from the caret") (\(spliced ? "spliced" : "full"))"
    }

    /// Compares with a fresh full render of the current source and the
    /// caret's raw block; records a failure and returns false on the first difference.
    @discardableResult
    func assertMatchesFull(_ test: XCTestCase, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if let difference = difference() {
            XCTFail("\(context): \(difference)\nsource: \(WindowSpliceCorpus.escaped(source).prefix(800))\ncaret \(caret) raw \(String(describing: presentation.rawBlock))",
                    file: file, line: line)
            return false
        }
        return true
    }

    func difference() -> String? {
        let raw = Self.rawBlock(in: source, at: caret, settings: settings)
        if raw != presentation.rawBlock { return "raw block \(String(describing: presentation.rawBlock)) vs the caret's \(String(describing: raw))" }
        let (expected, expectedDisplay) = Self.full(source, raw: raw, settings: settings, renderer: renderer)
        if let difference = RenderPresentation.difference(display, expectedDisplay) { return "display: \(difference)" }
        return RenderPresentation.difference(presentation, from: expected)
    }
}
#endif
