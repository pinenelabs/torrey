#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Single-row Lists splices leave exactly the state of a full render.
///
/// Every step applies a change to `MacListsPresentation` and its display text
/// the way the editor does, then compares the result with a full render of the
/// new source: display text and attributes, rows, list document, raw row,
/// hazards, code spans, line index, and both position-map stages (edit lists
/// and every answer). A declined splice falls back to the full render, as the
/// editor does. `TORREY_LISTS_ORACLE=1` adds the 2 MB fixture and long random
/// edit sequences.
@MainActor final class ListsSpliceOracleTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_LISTS_ORACLE"] == "1" }

    // MARK: - Row render equals its slice of the full render

    func testRawRowSplicesMatchFullRenderOnFixture() {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        var model = SpliceModel(source)
        let rowCount = model.presentation.document.rows.count
        XCTAssertGreaterThan(rowCount, 80)
        var spliced = 0
        for row in 0..<rowCount {
            // Rendered → raw (row `row`), then raw → rendered: both directions of every row.
            spliced += model.setRaw(row) ? 1 : 0
            guard model.assertMatchesFull(self, "raw \(row)") else { return }
            spliced += model.setRaw(nil) ? 1 : 0
            guard model.assertMatchesFull(self, "rendered \(row)") else { return }
        }
        // Code blocks are the only fixture rows that must render in full.
        XCTAssertGreaterThan(Double(spliced) / Double(2 * rowCount), 0.85, "\(spliced) of \(2 * rowCount) splices")
    }

    func testSwitchingTheRawRowMatchesFullRender() {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        var model = SpliceModel(source)
        var random = SeededRandom(seed: 0x5A11C3)
        let rowCount = model.presentation.document.rows.count
        for step in 0..<120 {
            _ = model.setRaw(random.chance(15) ? nil : random.int(0...(rowCount - 1)))
            guard model.assertMatchesFull(self, "step \(step)") else { return }
        }
    }

    func testEveryCorpusRowAndEditMatchesFullRender() {
        for (index, source) in Self.corpus.enumerated() {
            var model = SpliceModel(source)
            let rows = model.presentation.document.rows
            for row in rows.indices {
                for raw in [false, true] {
                    model.reset(source, raw: raw ? row : nil)
                    guard model.assertMatchesFull(self, "corpus \(index) row \(row) raw \(raw)") else { return }
                    _ = model.setRaw(raw ? nil : row)
                    guard model.assertMatchesFull(self, "corpus \(index) row \(row) toggled raw from \(raw)") else { return }
                    model.reset(source, raw: raw ? row : nil)
                    let content = rows[row].contentRange
                    for offset in Set([0, content.length / 2, content.length]) {
                        model.reset(source, raw: raw ? row : nil)
                        _ = model.edit(NSRange(location: content.location + offset, length: 0), "x")
                        guard model.assertMatchesFull(self, "corpus \(index) row \(row) insert @\(offset)") else { return }
                        if offset < content.length {
                            model.reset(source, raw: raw ? row : nil)
                            let unit = (source as NSString).rangeOfComposedCharacterSequence(at: content.location + offset)
                            _ = model.edit(unit, "")
                            guard model.assertMatchesFull(self, "corpus \(index) row \(row) delete @\(offset)") else { return }
                        }
                    }
                    if let checkbox = rows[row].checkbox {
                        model.reset(source, raw: raw ? row : nil)
                        _ = model.edit(checkbox, rows[row].isChecked ? " " : "x")
                        guard model.assertMatchesFull(self, "corpus \(index) row \(row) toggle") else { return }
                    }
                }
            }
        }
    }

    // MARK: - Random edit sequences

    func testRandomEditSequencesMatchFullRender() {
        let steps = exhaustive ? 10_000 : 300
        var random = SeededRandom(seed: 0xED175)
        var model = SpliceModel(LargeMarkdownFixture.document(scale: 0.005))
        for step in 0..<steps {
            if step % 100 == 99 {
                let sources = Self.corpus + [LargeMarkdownFixture.document(scale: 0.005, seed: UInt64(step))]
                model.reset(random.chance(50) ? Self.randomDocument(using: &random) : sources[random.int(0...(sources.count - 1))], raw: nil)
            }
            let description = model.randomStep(using: &random)
            guard model.assertMatchesFull(self, "step \(step): \(description)") else { return }
        }
        XCTAssertGreaterThan(model.fastPaths, steps / 4, "fast paths: \(model.fastPaths) of \(steps)")
    }

    func testRandomDocumentsMatchFullRender() {
        var random = SeededRandom(seed: 0xD0C5)
        let count = Int(ProcessInfo.processInfo.environment["TORREY_LISTS_ORACLE_DOCUMENTS"] ?? "") ?? (exhaustive ? 600 : 60)
        for document in 0..<count {
            var model = SpliceModel(Self.randomDocument(using: &random))
            for step in 0..<12 {
                let description = model.randomStep(using: &random)
                guard model.assertMatchesFull(self, "document \(document) step \(step): \(description)") else { return }
            }
        }
    }

    /// The opt-in 2 MB pass: every row raw and back, then random edits.
    func testFullSizeFixtureMatchesFullRender() throws {
        try XCTSkipUnless(exhaustive, "Set TORREY_LISTS_ORACLE=1 for the 2 MB oracle.")
        var model = SpliceModel(LargeMarkdownFixture.document(scale: 1.0))
        let rowCount = model.presentation.document.rows.count
        // A full render per comparison: check a sample of rows against it, and
        // every row's splice for consistency through the next comparison.
        var spliced = 0
        for row in stride(from: 0, to: rowCount, by: 1) {
            spliced += model.setRaw(row, resettingOnDecline: false) ? 1 : 0
            if row % 500 == 0 { guard model.assertMatchesFull(self, "raw \(row)") else { return } }
        }
        XCTAssertGreaterThan(spliced, rowCount * 8 / 10)
        _ = model.setRaw(nil)
        guard model.assertMatchesFull(self, "after all rows") else { return }
        var random = SeededRandom(seed: 0xF011)
        for step in 0..<200 {
            let description = model.randomStep(using: &random)
            if step % 20 == 19 { guard model.assertMatchesFull(self, "step \(step): \(description)") else { return } }
        }
        XCTAssertTrue(model.assertMatchesFull(self, "end"))
    }

    // MARK: - Coverage guard

    /// Ordinary typing must take the fast path: a letter, digit, space or
    /// punctuation mark inserted, or one character deleted, anywhere in the
    /// content of a prose, list, quote or heading row.
    func testInertKeystrokesTakeTheFastPath() {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        var random = SeededRandom(seed: 0x90F45)
        let keys = ["a", "Z", "7", " ", ".", ",", ";", ":", "'", "\"", "?", "!", "-", "&", "e", "s", "t"]
        var model = SpliceModel(source)
        var attempts = 0, fast = 0
        var declined: [String] = []
        for _ in 0..<400 {
            let rows = model.presentation.document.rows
            let index = random.int(0...(rows.count - 1))
            let row = rows[index]
            guard [.paragraph, .listItem, .quote, .heading].contains(row.kind) else { continue }
            _ = model.setRaw(index)
            let offset = random.int(0...row.contentRange.length)
            let deleting = offset > 0 && random.chance(25)
            let range = deleting ? (model.source as NSString).rangeOfComposedCharacterSequence(at: row.contentRange.location + offset - 1)
                : NSRange(location: row.contentRange.location + offset, length: 0)
            let key = deleting ? "" : keys[random.int(0...(keys.count - 1))]
            attempts += 1
            if model.edit(range, key) { fast += 1 } else {
                declined.append("\((model.source as NSString).substring(with: row.range).debugDescription) @\(offset) \(key.debugDescription)")
            }
        }
        XCTAssertTrue(model.assertMatchesFull(self, "after keystrokes"))
        XCTAssertGreaterThanOrEqual(Double(fast) / Double(attempts), 0.9,
                                    "\(fast) of \(attempts) fast; declined e.g. \(declined.prefix(8))")
    }

    /// Rows that must take the fast path, splice and match a full render: a
    /// rule that is also emphasis or a list item (`*****`, `- - -`) or a link
    /// crossing an emphasis boundary must not fail `overlaps` or
    /// `mapsRowBoundaries`, or a keystroke anywhere in the document would
    /// render it in full.
    func testRuleAndEmphasisRowsTakeTheFastPath() {
        let cases: [(source: String, row: Int, rule: String)] = [
            ("Para one\n\n*****\n\nPara two", 2, "after a ***** rule"),
            ("Para one\n\n- - -\n\nPara two", 2, "after a - - - rule"),
            ("Para one\n\n_____\n\nPara two", 2, "after a _____ rule"),
            ("*a [b* c](u) tail\n\nNext para", 1, "after a link crossing emphasis"),
            ("#\n\nText after\n\nPara text", 2, "after a bare heading marker"),
        ]
        for test in cases {
            var model = SpliceModel(test.source)
            model.reset(test.source, raw: test.row)
            let content = model.presentation.document.rows[test.row].contentRange
            XCTAssertTrue(model.edit(NSRange(location: content.location + 1, length: 0), "x"), "\(test.rule) took the slow path")
            XCTAssertTrue(model.assertMatchesFull(self, test.rule))
        }
    }

    /// Bare task rows (`- [ ]`, `- [x]`), mid-document and last, splice raw-row
    /// moves and toggles, and match a full render. Their markers must not take
    /// the line break after them, or `lineAllowsSplice` would decline them and
    /// both would render in full.
    func testBareTaskRowsTakeTheFastPath() {
        let source = "- [ ] a\n- [ ]\n- [x]\n\nPara\n\n- [x] b\n- [ ]"
        var model = SpliceModel(source)
        let rows = model.presentation.document.rows
        XCTAssertEqual(rows.count, 6)
        for row in [1, 2, 5] {
            XCTAssertNotNil(rows[row].checkbox, "row \(row)")
            XCTAssertTrue(model.setRaw(row), "raw bare task row \(row) took the slow path")
            XCTAssertTrue(model.assertMatchesFull(self, "raw bare task row \(row)"))
            for raw in [nil, row] {
                model.reset(source, raw: raw)
                XCTAssertTrue(model.edit(rows[row].checkbox!, rows[row].isChecked ? " " : "x"), "toggling bare task row \(row) took the slow path")
                XCTAssertTrue(model.assertMatchesFull(self, "toggled bare task row \(row) raw \(String(describing: raw))"))
            }
            model.reset(source, raw: nil)
        }
    }

    // MARK: - Declines

    /// Each eligibility rule declines (and the fallback matches a full render).
    func testEditsThatCouldAffectOtherRowsDecline() {
        let cases: [(source: String, row: Int, offset: Int, length: Int, text: String, rule: String)] = [
            ("Para one\n\nPara two", 0, 4, 0, "\n", "line break"),
            ("Para one\n\nPara two", 0, 4, 0, "\t", "tab"),
            ("Para one\n\nPara two", 0, 4, 0, "`", "backtick"),
            ("Para one\n\nPara two", 0, 4, 0, "[", "bracket"),
            ("Para one\n\nPara two", 0, 4, 0, "|", "pipe"),
            ("Para one\n\nPara two", 0, 4, 0, "<", "angle bracket"),
            ("Para one\n\nPara two", 0, 4, 0, "\\", "backslash"),
            ("> Quote\n\nPara", 0, 2, 0, ">", "quote marker"),
            ("Esc\\ape\n\nPara", 0, 4, 0, "x", "after a backslash"),
            ("Ends\\\na | b\n\nPara", 0, 2, 0, "x", "trailing hard break before another row's line"),
            ("Para\\\n- item\n\nTail", 1, 0, 0, "x", "previous line's hard break"),
            ("```\ncode\n```\n\nPara", 0, 4, 0, "x", "code row"),
            ("| a | b |\n|---|---|\n\nPara", 0, 2, 0, "x", "table row"),
            ("Para `code` x\n\nNext", 0, 6, 4, "", "emptied code span"),
            ("Para with ![img](a.png)\n\nNext", 0, 2, 0, "x", "image in row"),
            ("Para [a](b) end\n\nNext", 0, 8, 1, "", "breaks a link"),
            ("Para [a] (b) end\n\nNext", 0, 8, 1, "", "creates a link"),
            ("[Open\n\nPara](x and y", 1, 13, 0, ")", "closes a link opened in another row"),
            ("Para [a](b) c\n\nNext", 0, 10, 1, "", "removes the link's closing paren"),
            ("Para a [b] c\n\nNext", 0, 7, 0, "!", "creates an image"),
            ("Para [a]x: c\n\nNext", 0, 8, 1, "", "creates a definition"),
            ("# Title\n\nPara", 0, 2, 5, "", "empties a heading"),
            ("# Title\n\nPara", 0, 7, 0, " #", "adds a closing sequence"),
            ("- [ ] Task\n\nPara", 0, 6, 4, "", "empties a task"),
            ("Para\nmore\n\nNext", 0, 5, 4, "===", "becomes an underline"),
            ("Para\nmore\n\nNext", 0, 5, 4, "***", "becomes a rule"),
            ("Para\nmore\n\nNext", 0, 5, 4, "~~~", "becomes a fence"),
            ("---\nunclosed\n\nPara\nmore", 2, 5, 4, "...", "closes frontmatter"),
            ("+++\nunclosed\n\nPara\nmore", 1, 5, 4, "+++", "closes TOML frontmatter"),
            ("Para\n  more\n\nNext", 0, 5, 0, " ", "changes indentation"),
            ("Para\nmore\n\nNext", 0, 5, 4, "    ", "blanks a line"),
            ("- item\n- next", 0, 2, 0, " ", "widens a list marker"),
        ]
        for (number, test) in cases.enumerated() {
            var model = SpliceModel(test.source)
            model.reset(test.source, raw: test.row)
            let row = model.presentation.document.rows[test.row]
            let range = NSRange(location: row.range.location + test.offset, length: test.length)
            XCTAssertFalse(model.edit(range, test.text), "case \(number) (\(test.rule)) took the fast path")
            XCTAssertTrue(model.assertMatchesFull(self, "case \(number) (\(test.rule)) fallback"))
        }
    }

    func testRowsThatDependOnOtherRowsDeclineRawSplices() {
        let cases: [(String, Int, String)] = [
            ("#\nfoo", 0, "bare heading"),
            ("Para `a\nb` c\n\nNext", 0, "multi-line code span"),
            ("<div>\nhtml\n</div>\n\nPara", 0, "HTML block"),
            ("---\ntitle: x\n---\n\nBody", 0, "fine: after frontmatter; frontmatter itself is no row"),
            // A bare task marker must not take the line break after it.
            ("- [ ]\n  more", 0, "fine: bare task"),
        ]
        for (source, row, rule) in cases {
            var model = SpliceModel(source)
            let accepted = model.setRaw(row)
            if rule.hasPrefix("fine:") { XCTAssertTrue(accepted, rule) } else { XCTAssertFalse(accepted, rule) }
            XCTAssertTrue(model.assertMatchesFull(self, rule))
        }
    }

    // MARK: - Corpora

    /// The hazard corpus plus sources from the renderer, stripper, tokenizer
    /// and Lists document tests.
    static let corpus: [String] = [
        // Fences: indented, unclosed, longer closing, tilde.
        "Para\n\n  ```\ncode\n  ```\n\nAfter",
        "Para\n\n```\nunclosed\n\nMore text\n\n- item",
        "````\n```\n````\n\nText after",
        "~~~ swift\nlet a = 1\n~~~\n\n- item `x`",
        // A table header inside a list item; setext headings, including a third-line underline.
        "- a | b\n|---|---|\n| 1 | 2 |\n\nText",
        "Title\n===\n\nPara\nmore\n===\n\nEnd",
        "Sub\n---\n\nPara",
        // Heading and task edge cases.
        "#\n\nText after\n\n##\nfoo",
        "# Title #\n\nPara",
        "## x ##\n\n\nnext",
        "- [ ]\n- [x] done\n- [ ] \n\nPara",
        // Links across rows, images, definitions.
        "[a\n\nb](c) tail\n\nNext",
        "![alt][ref]\n\n[ref]: img.png\n\nText",
        "Para ![x](y.png) text\n\nNext",
        "See [a](b) and (paren) text.\n\nNext (open\n\nclose) here",
        "Link [a](b c\n\nd) e",
        // HTML blocks and inline HTML.
        "<div>\nhtml\n</div>\n\nText <b>bold</b> end\n\n<!--\ncomment\n\nstill\n-->\n\nAfter",
        // Nesting with spaces and tabs, code spans, indented code.
        "- item `code`\n    - nested `x`\n\t- tab `y`\n\n    indented code\n\nPara",
        "Use `a` and ``b ` c`` ok\n\n- `x()` and `y()`",
        // Hard breaks.
        "Line one\\\nline two\n\nPara\\\n\n- item\\\n- next",
        "Two spaces  \nbreak\n\nPara",
        // Frontmatter.
        "---\ntitle: x\n---\n\nBody text\n\n- a",
        "+++\nkey = 1\n+++\n\nBody",
        "---\nunclosed\n\nText\n\n- b",
        "---\ntitle: x\n...\n\nBody",
        // Line endings, separators, emoji, combining marks.
        "Line\r\nnext\r\n\r\n- a\r\n- b",
        "a\u{2028}b\n\nc\u{2029}d",
        "Emoji 🌱 text\n\n- e\u{301} cafe\n\n> 👍🏽 quote",
        "x\u{85}y\n\nz",
        // Empty document; last row without a trailing newline.
        "",
        "Para\n\n- last item",
        // Quotes, emphasis, autolinks, tasks.
        "> quote\n> more\nlazy\n\n> > nested\n\nPara",
        "A **bold** and *it* and ~~gone~~ and ***both***.\n\n_under_ __score__",
        "Visit https://example.com/a now or www.example.org.\n\n<https://x.com> and <a@x.test>",
        "1. one\n2) two\n   continued\n10. ten\n\n- [x] done\n- [X] Done\n* [ ] todo",
        "# H1\n## H2 ##\n###### H6\n####### seven\n\nText",
        "Para\n2. not a list\n\nNext",
        "- a\n\n      code in item\n\n- b",
        // Sources from the Lists tests.
        "First\n\n- [ ] **Task** 🌱\n\nLast",
        "# Heading\n\n- [ ] Task\n- Item\n\nA **bold** paragraph.",
        "# Heading\n\nA long **paragraph** that can wrap in a narrow window.\nIts second line stays in the same row.\n\n- Bullet\n23) Numbered\n- [ ] Task\n\n```swift\nlet a = 1\nlet b = 2\n```",
        "- [ ] Task\n\nA paragraph\nwith a second line.\n\nLast",
        "# Heading\n\n12. [ ] Task\n\nLast",
        // Inputs that once rendered wrongly:
        // rules that are also emphasis or list items, closed and empty
        // headings, a link crossing emphasis, list-item lines in a fence only
        // the tokenizer accepts, bare tasks, links after code opening a
        // bracket, and code spans in images' alt text.
        "Para one\n\n*****\n\nPara *two*\n\n- - -\n\n- item\n\n_____\n\n* * *\n\nLast",
        "## a *b* #\n\nPara *c* d\n\n# **a** `b` ##\n\n- x\n\n### y ###",
        "#\n\nText after\n\n# \n\n- item\n\n##\nfoo\n\nLast **b**",
        "## x ##\r\n\nPara\n\n## y ##\n\u{2028}Next *i*\n\n- last",
        "*a [b* c](u) tail and [l](m)\n\nNext *x [y* z](w)\n\n- [a *b](u) c*",
        "```a`b\n- x\n- [ ] y\n1) z\n```\n\nAfter\n\n- z",
        "    code\n```a`b\n* y\n```\n\nPara *x*",
        "- [ ] a\n- [ ]\n- [x]\n\nPara\n\n- [X] b\n* [ ]",
        "- [x]\n\nMid\n\n- [ ]\n  more\n\n- [ ]",
        "    let a = [\n\nPara [l](u) and *e*\n\n- item [m](n)",
        "Use `a[` here\nand [l](u).\n\nNext [m](v)",
        "Para ![a `code` b](p.png) text\n\nNext `c` [l](u)\n\n- ![x `y`](q.png)\n\n> ![a `c`\n> b](p.jpg) tail",
    ]

    /// Lines assembled from fragments that exercise row kinds and inline syntax.
    static func randomDocument(using random: inout SeededRandom) -> String {
        let starts = ["", "", " ", "  ", "    ", "\t", "# ", "## ", "#", "- ", "* ", "1. ", "2) ", "- [ ] ", "- [x] ",
                      "> ", ">> ", "```", "~~~", "---", "***", "===", "|", "+++", "  - ", "    - ",
                      "*****", "- - -", "* * *", "- [ ]", "- [x]", "```a`b", "    x [", "## a *b* #"]
        let middles = ["word", "word", "text", " ", "**b**", "*i*", "_u_", "~~s~~", "`c`", "``d``", "[l](u)", "![i](p)",
                       "https://x.y", "<b>", "\\", "(", ")", "]", "[", "#", " #", "|", "!", "e\u{301}", "🌱", "  ",
                       "*a [b* c](u)", "![a `c` b](p.png)", "`a[`"]
        let breaks = ["\n", "\n", "\n", "\n\n", "\n\n", "\r\n", "\u{2028}"]
        var text = random.chance(8) ? "---\ntitle: t\n---\n" : ""
        for line in 0..<random.int(0...18) {
            if line > 0 { text += breaks[random.int(0...(breaks.count - 1))] }
            text += starts[random.int(0...(starts.count - 1))]
            for _ in 0..<random.int(0...5) { text += middles[random.int(0...(middles.count - 1))] }
        }
        return text
    }
}

/// A presentation and its display text, changed the way the editor changes them.
@MainActor struct SpliceModel {
    private(set) var presentation: MacListsPresentation
    private(set) var display: NSMutableAttributedString
    private(set) var fastPaths = 0
    var source: String { presentation.source }
    private let rendering: MacListsPresentation.Rendering

    init(_ source: String, raw: Int? = nil) {
        rendering = Self.makeRendering()
        (presentation, display) = Self.full(source, raw: raw, rendering: rendering)
    }

    static func makeRendering() -> MacListsPresentation.Rendering {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 16
        renderer.fontFamily = .vulfMonoCode
        renderer.lineSpacing = 4
        renderer.headerSizes = true
        renderer.flowParagraphs = true
        renderer.laysOutTableGrids = false  // as the editor's renderer in Lists mode
        return .init(renderer: renderer, style: MacListsRenderer.RowStyle(fontSize: 16, fontFamily: .vulfMonoCode),
                     imageRendering: { _ in .marker })
    }

    static func full(_ source: String, raw: Int?, rendering: MacListsPresentation.Rendering)
        -> (MacListsPresentation, NSMutableAttributedString) {
        let document = MarkdownListDocument(source)
        let rawBlock = raw.flatMap { document.rows.indices.contains($0) ? document.rows[$0].range : nil }
        let (presentation, display) = MacListsPresentation.render(source: source, document: document, rawBlock: rawBlock, using: rendering)
        return (presentation, NSMutableAttributedString(attributedString: display.attributedString))
    }

    mutating func reset(_ source: String, raw: Int?) {
        (presentation, display) = Self.full(source, raw: raw, rendering: rendering)
    }

    /// Shows `row` raw; returns whether the splice applied (else a full render
    /// did). Without `resettingOnDecline`, a decline that left the state intact
    /// keeps the old raw row instead of rendering in full.
    mutating func setRaw(_ row: Int?, resettingOnDecline: Bool = true) -> Bool {
        if let edits = presentation.setRawRow(row, using: rendering) {
            apply(edits)
            if !edits.isEmpty { fastPaths += 1 }
            return true
        }
        if resettingOnDecline || !presentation.isAuthoritative { reset(source, raw: row) }
        return false
    }

    /// Replaces `range` of the source; returns whether the splice applied.
    mutating func edit(_ range: NSRange, _ replacement: String) -> Bool {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        let raw = presentation.rawRow
        if let change = presentation.edit(range, replacement: replacement, newSource: newSource, using: rendering) {
            apply([change.storage])
            fastPaths += 1
            return true
        }
        let rows = MarkdownListDocument(newSource).rows.count
        reset(newSource, raw: raw.map { min($0, rows - 1) }.flatMap { $0 >= 0 ? $0 : nil })
        return false
    }

    private mutating func apply(_ edits: [MacListsPresentation.StorageEdit]) {
        for edit in edits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
    }

    /// One random change: a raw-row move, an insertion, deletion or replacement in
    /// a row's content (mostly inert text, sometimes syntax), or a checkbox toggle.
    mutating func randomStep(using random: inout SeededRandom) -> String {
        let rows = presentation.document.rows
        guard !rows.isEmpty else {
            _ = edit(NSRange(location: 0, length: 0), "x")
            return "insert into empty"
        }
        let index = random.int(0...(rows.count - 1))
        let row = rows[index]
        let ns = source as NSString
        switch random.int(0...99) {
        case 0..<15:
            let target: Int? = random.chance(20) ? nil : index
            _ = setRaw(target)
            return "raw \(target.map(String.init) ?? "nil")"
        case 15..<22 where row.checkbox != nil:
            _ = edit(row.checkbox!, row.isChecked ? " " : (random.chance(50) ? "x" : "X"))
            return "toggle row \(index)"
        default:
            let inert = ["a", "x", "Q", "7", " ", ".", ",", ";", ":", "'", "\"", "?", "!", "-", "*", "_", "~", "#", "&",
                         "(", ")", "é", "🌱", "e\u{301}", "ab cd", "**", "__", "~~", "=", "+", "..."]
            let syntax = ["`", "[", "]", "](", "\n", "|", ">", "<", "\\", "\t", "\n\n", "- ", "# ", "```", "![", "]:"]
            let text = random.chance(85) ? inert[random.int(0...(inert.count - 1))] : syntax[random.int(0...(syntax.count - 1))]
            var location = row.contentRange.location + random.int(0...row.contentRange.length)
            location = ns.rangeOfComposedCharacterSequence(at: min(location, max(0, ns.length - 1))).location
            location = min(max(location, row.contentRange.location), NSMaxRange(row.contentRange))
            var length = random.chance(30) ? random.int(0...min(4, NSMaxRange(row.contentRange) - location)) : 0
            if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
            let replacement = length > 0 && random.chance(50) ? "" : text
            let range = NSRange(location: location, length: min(length, ns.length - location))
            let fast = edit(range, replacement)
            return "edit row \(index) \(range) → \(replacement.debugDescription) (\(fast ? "fast" : "full"))"
        }
    }

    /// Compares with a full render of the current source and raw row; records a
    /// failure and returns false on the first difference.
    @discardableResult
    func assertMatchesFull(_ test: XCTestCase, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let (expected, expectedDisplay) = Self.full(source, raw: presentation.rawRow, rendering: rendering)
        if let difference = MacListsPresentation.difference(presentation, display, from: expected, expectedDisplay) {
            XCTFail("\(context): \(difference)\nsource: \(Self.escaped(source).prefix(800))", file: file, line: line)
            return false
        }
        return true
    }

    /// `text` as a Swift literal with every scalar outside printable ASCII escaped.
    static func escaped(_ text: String) -> String {
        "\"" + text.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\n": return "\\n"
            case "\r": return "\\r"
            case "\t": return "\\t"
            case "\"": return "\\\""
            case "\\": return "\\\\"
            case " "..."~": return String(scalar)
            default: return "\\u{\(String(scalar.value, radix: 16))}"
            }
        }.joined() + "\""
    }

}
#endif
