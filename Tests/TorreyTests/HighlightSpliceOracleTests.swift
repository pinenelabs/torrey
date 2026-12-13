//
//  HighlightSpliceOracleTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Window splices leave Highlight and Text storages exactly as a full pass.
///
/// Every step edits a `HighlightSpliceModel` the way the editor will: the
/// window splice when `HighlightPresentation.edit` accepts, else the storage
/// edit and a full pass. After each step the storage is compared run by run
/// with a separate storage taking full passes over the same edit sequence
/// (so history-dependent variation-selector font fallback matches), and so are
/// the tokens (sorted), the code-block ranges and the splice facts (which
/// checks the fact-check reparse against a full parse). Declines are counted
/// by reason. `TORREY_HIGHLIGHT_ORACLE=1` adds the 2 MB fixture.
@MainActor final class HighlightSpliceOracleTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE"] == "1" }
    /// `TORREY_HIGHLIGHT_ORACLE_SEED` varies every random sequence.
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE_SEED"] ?? "") ?? 0 }

    override func invokeTest() {
        // Colors with an alpha resolve per appearance: pin it for both sides.
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // MARK: - Corpora

    func testCorpusEditsMatchFullPass() {
        for (index, source) in WindowSpliceCorpus.all.enumerated() {
            for settings in [HighlightSettings(), HighlightSettings(textMode: true)] where !settings.textMode || index % 2 == 0 {
                guard Self.checkEveryLine(of: source, settings: settings, self, "corpus \(index)") else { return }
            }
        }
    }

    /// Inserts and deletes at the start, middle and end of every line, from
    /// the same source each time.
    @discardableResult
    static func checkEveryLine(of source: String, settings: HighlightSettings, _ test: XCTestCase, _ context: String) -> Bool {
        var model = HighlightSpliceModel(source, settings: settings)
        let ns = source as NSString
        var location = 0
        repeat {
            let line = MarkdownSegments.line(containing: location, in: ns)
            let length = line.contentsEnd - line.start
            for offset in Set([0, length / 2, length]) {
                for (text, deleting) in [("x", false), (" ", false), ("", true)] where !deleting || offset < length {
                    model.reset(source)
                    let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset)
                        : NSRange(location: line.start + offset, length: 0)
                    let fast = model.edit(range, text)
                    guard model.assertMatchesFull(test, "\(context) line @\(line.start) \(range) → \(text.debugDescription) (\(fast ? "spliced" : "full"))") else { return false }
                }
            }
            location = line.end
        } while location < ns.length
        return true
    }

    // MARK: - Random edit sequences

    func testRandomEditSequencesMatchFullPass() {
        let steps = exhaustive ? 3_000 : 240
        var random = WindowRandom(seed: 0x416_0001 ^ seed)
        var model = HighlightSpliceModel(LargeMarkdownFixture.document(scale: 0.005))
        for step in 0..<steps {
            if step % 60 == 59 {
                let sources = WindowSpliceCorpus.all + [LargeMarkdownFixture.document(scale: 0.003, seed: UInt64(step))]
                model.reset(random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : random.element(sources))
            }
            let description = model.randomStep(using: &random)
            guard model.assertMatchesFull(self, "step \(step): \(description)") else { return }
        }
        XCTAssertGreaterThan(model.splices, steps / 4, "splices: \(model.splices) of \(steps); declines \(model.declines)")
        print("Highlight random steps: \(model.splices) spliced of \(steps); declines \(model.sortedDeclines)")
    }

    func testRandomDocumentsMatchFullPass() {
        var random = WindowRandom(seed: 0x416_0002 ^ seed)
        let count = exhaustive ? 600 : 70
        for document in 0..<count {
            let settings = HighlightSettings(textMode: document % 3 == 2)
            let source = random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : WindowSpliceCorpus.proseDocument(using: &random)
            var model = HighlightSpliceModel(source, settings: settings)
            for step in 0..<12 {
                let description = model.randomStep(using: &random)
                guard model.assertMatchesFull(self, "document \(document) step \(step): \(description)") else { return }
            }
        }
    }

    /// Fonts, larger headings and header spacing, in Highlight and Text modes.
    func testSettingsMatrixMatchesFullPass() {
        var random = WindowRandom(seed: 0x416_0003 ^ seed)
        let source = LargeMarkdownFixture.document(targetLength: 2_500) + "\n\n" + WindowSpliceCorpus.design.joined(separator: "\n\n")
        for family in [FontFamily.vulfMonoCode, .sfMono, .sf] {
            for larger in [false, true] {
                for spacing: CGFloat in [0, 8] {
                    for textMode in [false, true] where !textMode || !larger {
                        let settings = HighlightSettings(family: family, headerSpacing: spacing, largerHeadings: larger, textMode: textMode)
                        var model = HighlightSpliceModel(source, settings: settings)
                        for step in 0..<14 {
                            let description = model.randomStep(using: &random)
                            guard model.assertMatchesFull(self, "\(settings) step \(step): \(description)") else { return }
                        }
                        // A heading first in its segment, typed into, with and without spacing.
                        model.reset("Para\n\n# Heading\n\nText")
                        model.edit(NSRange(location: 10, length: 0), "x")
                        guard model.assertMatchesFull(self, "\(settings) heading edit") else { return }
                    }
                }
            }
        }
    }

    // MARK: - Coverage

    /// Typing prose (letters, digits, spaces, punctuation, or deleting one
    /// character) anywhere outside code blocks must splice at least 90% of the time.
    func testProseKeystrokesSplice() {
        for textMode in [false, true] {
            var model = HighlightSpliceModel(LargeMarkdownFixture.document(scale: 0.01), settings: HighlightSettings(textMode: textMode))
            var random = WindowRandom(seed: 0x416_0004 ^ seed)
            var attempts = 0, spliced = 0
            var declined: [MarkdownSpliceDecline: Int] = [:]
            for step in 0..<400 {
                let ns = model.source as NSString
                let line = MarkdownSegments.line(containing: random.int(0...(ns.length - 1)), in: ns)
                guard !MarkdownSegments.isBlank(line, in: ns),
                      !model.presentation.codeBlockRanges.contains(where: { NSIntersectionRange($0, line.range).length > 0 }) else { continue }
                let offset = random.int(0...(line.contentsEnd - line.start))
                let deleting = offset > 0 && random.chance(25)
                let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset - 1)
                    : NSRange(location: line.start + offset, length: 0)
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
            print("\(textMode ? "Text" : "Highlight") prose keystrokes: \(spliced) of \(attempts) spliced (\(Int(rate * 100))%); declines \(declined)")
            XCTAssertGreaterThanOrEqual(rate, 0.9, "\(spliced) of \(attempts) spliced; declines \(declined)")
        }
    }

    // MARK: - Declines

    /// Each rule declines with its reason, and the full-pass fallback matches.
    func testEditsThatCouldReachOtherLinesDecline() {
        typealias Case = (source: String, location: Int, length: Int, text: String, reason: MarkdownSpliceDecline?)
        let cases: [Case] = [
            ("Para one\n\nPara two", 4, 0, "\n", .lineBreak),
            ("Para one\n\nPara two", 4, 0, "\u{2028}", .lineBreak),
            ("Para one\n\nPara two", 4, 0, "\u{1}", .controlCharacter),
            ("Para one\n\nPara two", 4, 0, "\u{FFFC}", .objectReplacement),
            ("Para\n\n\n\nNext", 5, 0, "x", .blankLineChange),
            ("Para\nx\n\nNext", 5, 1, "", .blankLineChange),
            ("```\ncode\n```\n\nPara", 5, 0, "x", .hazard),
            ("- a\n\n      code *x*", 2, 0, " ", .factsChanged),
            ("Para\n\nx ![a](b.png)\n\nNext", 7, 0, "y", .hazard),
            ("Para ~~x\n\nNext", 5, 0, "~", .fence),
            ("Para ``x\n\nNext", 5, 0, "`", .fence),
            ("Para one\n\nNext", 4, 0, "[", .bracket),
            ("Para [a] (b) end\n\nNext", 8, 1, "", .linkStructure),
            ("Para a [b] c\n\nNext", 7, 0, "!", .linkStructure),
            ("Para [a]x: c\n\nNext", 8, 1, "", .linkDefinition),
            ("[Open\n\nPara](x and y", 17, 0, ")", .parenthesis),
            ("Para [a](b) c\n\nNext", 10, 1, "", .parenthesis),
            ("Para ![y] text\n\n[x]: u", 0, 0, "x", .referenceDefinitions),
            ("[x]: u\nmore\n\nPara", 8, 0, "x", .referenceDefinitions),
            ("# T\n[x]: u\n\n![a][x]", 0, 1, "", .referenceDefinitions),
            ("Para\n#x\n\nNext", 6, 1, "", .emptyHeading),
            ("Para\n#T\n\n##\n\nNext", 6, 0, " ", .headingClosingSequence),
            ("# T\n\n#x\nmore\n\nNext", 6, 1, "", .headingClosingSequence),
            ("Para\n- [ ] x\n\nNext", 11, 1, "", nil),
            ("Para\n# T #x\n\nNext", 10, 1, "", nil),
            ("---\nunclosed\n\nPara\nmore", 19, 4, "---", .frontmatter),
            ("--x\n\nPara", 2, 1, "-", .frontmatter),
            ("a\u{2028}\u{2028}b\n\nc", 4, 0, "x", .paragraphBoundary),
            ("a\n\u{2028}# b\n\nc", 5, 0, "x", .paragraphBoundary),
            ("☐\u{FE0E} box\n\nNext", 4, 0, "x", .variationSelector),
            ("Para `a\nb c\n\nNext", 11, 0, "`", .multilineLiteral),
            ("Para `x` y\n\nNext", 6, 0, "\n", .lineBreak),
            ("Para\n\nx", 6, 0, "<div>", .blockLiteral),
            ("Para `a\nb` c\n\nNext", 0, 0, "x", .hazard),
            ("Text\n\n- [ ]\n\n  x", 15, 0, "y", nil),
            ("Para\n\n# a #\n", 12, 0, " ", nil),
        ]
        for (number, test) in cases.enumerated() {
            for textMode in [false, true] {
                var model = HighlightSpliceModel(test.source, settings: HighlightSettings(textMode: textMode))
                let declinesBefore = model.declines
                let range = NSRange(location: test.location, length: test.length)
                let spliced = model.edit(range, test.text)
                XCTAssertTrue(model.assertMatchesFull(self, "case \(number) full-pass equality"))
                XCTAssertEqual(spliced, test.reason == nil, "case \(number) splice decision")
                let reasons = model.declines.filter { $0.value != declinesBefore[$0.key] }.map(\.key)
                XCTAssertEqual(reasons, test.reason.map { [$0] } ?? [], "case \(number): \(WindowSpliceCorpus.escaped(test.source)) \(range) → \(test.text.debugDescription)")
            }
        }
    }

    func testOrdinaryEditsSplice() {
        let cases: [(String, Int, Int, String)] = [
            ("# Title\n\nPara one\nmore\n\n- item", 12, 0, "x"),
            ("# Title\n\nPara one\nmore\n\n- item", 2, 0, "x"),
            ("# Title\n\nPara one\nmore\n\n- item", 27, 0, " and more"),
            ("Para [a](b) end\n\nNext", 13, 0, "x"),
            ("Para `code` end\n\nNext", 7, 0, "x"),
            ("Para `code` end\n\nNext", 12, 0, "`"),
            ("> quote **bold**\n\nNext", 10, 1, ""),
            ("| a | b |\n|---|---|\n| 1 | 2 |\n\nText", 23, 0, "9"),
            ("Para\n\n\n\nNext", 5, 0, " "),
            ("1. one\n2. two\n\n- [x] done", 21, 0, "!"),
            ("Para <b>x</b>\n\nNext", 9, 0, "y"),
            ("Para one\n\nNext", 4, 0, "\t"),
            ("Para [x](y) and [z]\n\n[z]: u", 0, 0, "x"),
        ]
        for (source, location, length, text) in cases {
            var model = HighlightSpliceModel(source)
            XCTAssertTrue(model.edit(NSRange(location: location, length: length), text),
                          "declined \(model.declines) for \(WindowSpliceCorpus.escaped(source)) @\(location)")
            XCTAssertTrue(model.assertMatchesFull(self, "\(WindowSpliceCorpus.escaped(source))"))
        }
    }

    // MARK: - Line structure (line breaks and blank-line changes)

    /// With line breaks and blank-line changes allowed, every step still
    /// matches a full pass (`windows(old:new:)` pairs the merged or split
    /// segments).
    func testLineStructureEditsMatchFullPass() {
        var random = WindowRandom(seed: 0x416_0005 ^ seed)
        let count = exhaustive ? 300 : 40
        for document in 0..<count {
            let settings = HighlightSettings(textMode: document % 2 == 1, allowsLineStructureChanges: true)
            let source = random.chance(50) ? WindowSpliceCorpus.randomDocument(using: &random) : WindowSpliceCorpus.proseDocument(using: &random)
            var model = HighlightSpliceModel(source, settings: settings)
            for step in 0..<10 {
                let description = model.randomStep(using: &random, lineBreaks: true)
                guard model.assertMatchesFull(self, "document \(document) step \(step): \(description)") else { return }
            }
        }
        var model = HighlightSpliceModel(LargeMarkdownFixture.document(scale: 0.005), settings: HighlightSettings(allowsLineStructureChanges: true))
        for step in 0..<(exhaustive ? 1_000 : 80) {
            let description = model.randomStep(using: &random, lineBreaks: true)
            guard model.assertMatchesFull(self, "fixture step \(step): \(description)") else { return }
        }
        print("Line-structure steps: \(model.splices) spliced; declines \(model.sortedDeclines)")
    }

    // MARK: - 2 MB

    func testFullSizeFixtureMatchesFullPass() throws {
        try XCTSkipUnless(exhaustive, "Set TORREY_HIGHLIGHT_ORACLE=1 (release) for the 2 MB oracle.")
        for settings in [HighlightSettings(), HighlightSettings(textMode: true)] {
            var model = HighlightSpliceModel(LargeMarkdownFixture.document(scale: 1.0), settings: settings)
            var random = WindowRandom(seed: 0x416_0006 ^ seed)
            for step in 0..<300 {
                let description = model.randomStep(using: &random)
                if step % 30 == 29 { guard model.assertMatchesFull(self, "step \(step): \(description)") else { return } }
            }
            XCTAssertTrue(model.assertMatchesFull(self, "end"))
            print("2 MB \(settings.textMode ? "Text" : "Highlight"): \(model.splices) spliced of 300; declines \(model.sortedDeclines)")
        }
    }
}

// MARK: - Model

struct HighlightSettings: CustomStringConvertible {
    var family: FontFamily = .vulfMonoCode
    var fontSize: CGFloat = 16
    var lineSpacing: CGFloat = 4
    var headerSpacing: CGFloat = 0
    var largerHeadings = false
    var textMode = false
    var allowsLineStructureChanges = false
    var recognizesWikiLinks = false

    var description: String {
        "\(textMode ? "Text" : "Highlight") \(family.rawValue) larger \(largerHeadings) spacing \(headerSpacing) wiki \(recognizesWikiLinks)"
    }

    func makeStyler() -> HighlightStyler {
        let styler = HighlightStyler()
        styler.baseFontSize = fontSize
        styler.fontFamily = family
        styler.lineSpacing = lineSpacing
        styler.headerSpacing = headerSpacing
        return styler
    }

    /// `MacEditorViewController.applyTextMode`'s base attributes.
    var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = lineSpacing / 2
        return [.font: monoFont(ofSize: fontSize, family: family), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraphStyle]
    }

    var styling: HighlightPresentation.Styling {
        textMode ? .text(baseAttributes: baseAttributes) : .highlight(largerHeadings: largerHeadings)
    }
}

/// A text storage and its `HighlightPresentation`, changed the way the editor changes them.
@MainActor struct HighlightSpliceModel {
    private(set) var presentation: HighlightPresentation
    let storage = NSTextStorage()
    private let fullStorage = NSTextStorage()
    private var requiresFullPassHistory: Bool
    let settings: HighlightSettings
    private let styler: HighlightStyler
    private let tokenizer: HighlightTokenizer
    private(set) var splices = 0
    private(set) var declines: [MarkdownSpliceDecline: Int] = [:]
    var source: String { presentation.source }
    var sortedDeclines: String { declines.sorted { $0.value > $1.value }.map { "\($0.key.rawValue): \($0.value)" }.joined(separator: ", ") }

    init(_ source: String, settings: HighlightSettings = HighlightSettings()) {
        self.settings = settings
        requiresFullPassHistory = source.unicodeScalars.contains { $0.value == 0xFE0E }
        let styler = settings.makeStyler()
        self.styler = styler
        let tokenizer = HighlightTokenizer(recognizesWikiLinks: settings.recognizesWikiLinks)
        self.tokenizer = tokenizer
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: source)
        presentation = Self.fullPass(source, on: storage, settings: settings, styler: styler, tokenizer: tokenizer)
        fullStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: source)
        if requiresFullPassHistory {
            _ = Self.fullPass(source, on: fullStorage, settings: settings, styler: styler, tokenizer: tokenizer)
        }
    }

    /// The controller's full pass over `storage`, whose text is `source`:
    /// `performHighlighting(immediate: true, fullDocument: true)` or `applyTextMode`.
    static func fullPass(_ source: String, on storage: NSTextStorage, settings: HighlightSettings, styler: HighlightStyler,
                         tokenizer: HighlightTokenizer) -> HighlightPresentation {
        var (presentation, tokens) = HighlightPresentation.tokenizing(source, with: tokenizer)
        presentation.allowsLineStructureChanges = settings.allowsLineStructureChanges
        if settings.textMode {
            let desired = NSTextStorage(string: source, attributes: settings.baseAttributes)
            styler.applyLayout(tokens, to: desired, baseParagraphStyle: settings.baseAttributes[.paragraphStyle] as? NSParagraphStyle)
            var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
            desired.enumerateAttributes(in: NSRange(location: 0, length: desired.length)) { attributes, desiredRange, _ in
                storage.enumerateAttributes(in: desiredRange) { existing, range, _ in
                    if !NSDictionary(dictionary: existing).isEqual(NSDictionary(dictionary: attributes)) {
                        updates.append((range, attributes))
                    }
                }
            }
            storage.beginEditing()
            for (range, attributes) in updates { storage.setAttributes(attributes, range: range) }
            storage.endEditing()
        } else {
            styler.apply(tokens, to: storage, largerHeadings: settings.largerHeadings)
        }
        return presentation
    }

    mutating func reset(_ source: String) {
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: source)
        presentation = Self.fullPass(source, on: storage, settings: settings, styler: styler, tokenizer: tokenizer)
        fullStorage.replaceCharacters(in: NSRange(location: 0, length: fullStorage.length), with: source)
        requiresFullPassHistory = requiresFullPassHistory || source.unicodeScalars.contains { $0.value == 0xFE0E }
        if requiresFullPassHistory {
            _ = Self.fullPass(source, on: fullStorage, settings: settings, styler: styler, tokenizer: tokenizer)
        }
    }

    /// Replaces `range` of the source; returns whether the window splice applied.
    @discardableResult
    mutating func edit(_ range: NSRange, _ replacement: String) -> Bool {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        if !requiresFullPassHistory, replacement.unicodeScalars.contains(where: { $0.value == 0xFE0E }) {
            _ = Self.fullPass(source, on: fullStorage, settings: settings, styler: styler, tokenizer: tokenizer)
            requiresFullPassHistory = true
        }
        fullStorage.replaceCharacters(in: range, with: replacement)
        if requiresFullPassHistory {
            _ = Self.fullPass(newSource, on: fullStorage, settings: settings, styler: styler, tokenizer: tokenizer)
        }
        do {
            let splice = try presentation.edit(range, replacement: replacement, newSource: newSource, styling: settings.styling,
                                               styler: styler, tokenizer: tokenizer)
            storage.replaceCharacters(in: splice.replacedRange, with: splice.replacement)
            splices += 1
            return true
        } catch {
            declines[error, default: 0] += 1
            storage.replaceCharacters(in: range, with: replacement)
            presentation = Self.fullPass(newSource, on: storage, settings: settings, styler: styler, tokenizer: tokenizer)
            return false
        }
    }

    /// One random edit: mostly inert text, sometimes syntax, inserted,
    /// deleted or replaced anywhere, at line edges and on blank lines too.
    mutating func randomStep(using random: inout WindowRandom, lineBreaks: Bool = false) -> String {
        let ns = source as NSString
        guard ns.length > 0 else {
            edit(NSRange(location: 0, length: 0), "x")
            return "insert into empty"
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
        let text = random.chance(85) ? random.element(WindowSpliceCorpus.inert) : random.element(syntax)
        var length = random.chance(30) ? random.int(0...min(4, ns.length - location)) : 0
        if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
        let replacement = length > 0 && random.chance(50) ? "" : (lineBreaks && random.chance(10) ? random.element(["\n", "\n\n", "x\ny"]) : text)
        let range = NSRange(location: location, length: min(length, ns.length - location))
        let spliced = edit(range, replacement)
        return "\(range) → \(replacement.debugDescription) (\(spliced ? "spliced" : "full"))"
    }

    /// Compares with a fresh full pass over the current source; records a
    /// failure and returns false on the first difference.
    @discardableResult
    func assertMatchesFull(_ test: XCTestCase, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if let difference = difference() {
            XCTFail("\(context): \(difference)\nsource: \(WindowSpliceCorpus.escaped(source).prefix(800))", file: file, line: line)
            return false
        }
        return true
    }

    func difference() -> String? {
        let fresh: NSTextStorage
        let expected: HighlightPresentation
        if requiresFullPassHistory {
            fresh = fullStorage
            expected = HighlightPresentation.tokenizing(source, with: tokenizer).presentation
        } else {
            fresh = NSTextStorage(string: source)
            expected = Self.fullPass(source, on: fresh, settings: settings, styler: styler, tokenizer: tokenizer)
        }
        if storage.string != fresh.string { return "text \(storage.string.debugDescription.prefix(300))" }
        var location = 0
        while location < storage.length {
            var range = NSRange(), other = NSRange()
            let a = storage.attributes(at: location, effectiveRange: &range)
            let b = fresh.attributes(at: location, effectiveRange: &other)
            if !(a as NSDictionary).isEqual(to: b) {
                let keys = Set(a.keys).union(b.keys).filter { !((a[$0] as? NSObject)?.isEqual(b[$0]) ?? (b[$0] == nil)) }
                let detail = keys.map { "\($0.rawValue): \(String(describing: a[$0])) vs \(String(describing: b[$0]))" }
                return "attributes at \(location): \(detail)"
            }
            location = min(NSMaxRange(range), NSMaxRange(other))
        }
        let actualTokens = presentation.tokens.map(TokenKey.init), expectedTokens = expected.tokens.map(TokenKey.init)
        if actualTokens != expectedTokens {
            let first = zip(actualTokens, expectedTokens).first { $0 != $1 }
            return "tokens (\(actualTokens.count) vs \(expectedTokens.count)), first difference \(String(describing: first))"
        }
        if presentation.codeBlockRanges != expected.codeBlockRanges { return "code blocks \(presentation.codeBlockRanges) vs \(expected.codeBlockRanges)" }
        if presentation.tokens.codeBlockPanels(in: source) != expected.tokens.codeBlockPanels(in: source) { return "code panels" }
        if presentation.facts != expected.facts { return Self.factsDifference(presentation.facts, expected.facts) }
        if !presentation.isExact { return "not exact" }
        return nil
    }

    static func factsDifference(_ a: MarkdownSpliceFacts, _ b: MarkdownSpliceFacts) -> String {
        if a.inlineLiterals != b.inlineLiterals { return "inline literals \(a.inlineLiterals) vs \(b.inlineLiterals)" }
        if a.blockLiterals != b.blockLiterals { return "block literals \(a.blockLiterals) vs \(b.blockLiterals)" }
        if a.references != b.references { return "references \(a.references) vs \(b.references)" }
        if a.hazards != b.hazards { return "hazards \(a.hazards) vs \(b.hazards)" }
        if a.definitionMarkers != b.definitionMarkers { return "definition markers \(a.definitionMarkers) vs \(b.definitionMarkers)" }
        return "facts \(a) vs \(b)"
    }
}

/// A token's comparable fields.
struct TokenKey: Equatable {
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
#endif
