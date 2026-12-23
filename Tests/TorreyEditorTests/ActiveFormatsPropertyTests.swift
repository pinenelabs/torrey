import Foundation
import Torrey
@testable import TorreyEditor
import XCTest

/// A Format control shows a format as on exactly when choosing it again removes it, and
/// choosing one inline style never disturbs another.
@MainActor
final class ActiveFormatsPropertyTests: XCTestCase {
    private struct State { var source: String; var selection: NSRange }

    private func shown(_ source: String) -> String { MarkdownRenderer().render(source).attributedString.string }

    private func toggle(_ marker: String, _ state: State) throws -> State {
        let change = try XCTUnwrap(MarkdownEditing.formattingInlineSelection(marker, in: state.source, selection: state.selection))
        return State(source: state.source.replacingUTF16Range(change.range, with: change.replacement),
                     selection: try XCTUnwrap(change.selectionAfter))
    }

    func testInlineStylesTurnOnAndOffIndependentlyForAnyWordsOfAPhrase() throws {
        let phrase = "one two three"
        for selected in ["one", "two", "three", "one two", "two three", phrase] {
            for base in ["", "**", "*", "***", "~~"] {
                let source = base + phrase + String(base.reversed())
                let start = State(source: source, selection: (source as NSString).range(of: selected))
                for marker in ["**", "*", "~~"] {
                    let context = "\(marker) on \(selected) in \(source)"
                    let before = MarkdownEditing.activeFormats(in: start.source, selection: start.selection).inlineMarkers
                    let once = try toggle(marker, start)
                    let after = MarkdownEditing.activeFormats(in: once.source, selection: once.selection).inlineMarkers
                    XCTAssertEqual(after, before.symmetricDifference([marker]), "\(context) → \(once.source)")
                    XCTAssertEqual((once.source as NSString).substring(with: once.selection), selected, "\(context) → \(once.source)")
                    XCTAssertEqual(shown(once.source), phrase, "\(context) → \(once.source)")
                    let twice = try toggle(marker, once)
                    let restored = MarkdownEditing.activeFormats(in: twice.source, selection: twice.selection).inlineMarkers
                    XCTAssertEqual(restored, before, "\(context) → \(twice.source)")
                    XCTAssertEqual(shown(twice.source), phrase, "\(context) → \(twice.source)")
                }
            }
        }
    }

    /// Every selection of whole words in text that already mixes styles, links and code.
    func testInlineStylesApplyToExactlyTheSelectedWordsOfMixedText() throws {
        let sources = [
            "**one** and **two**", "**bold** text", "a *b* c", "~~a~~ b ~~c~~", "**one *two* three** four",
            "***one*** two *three*", "**Note:** text", "**one-two** x", "**one, two** x", "_one two_ __three__",
            "see [the link](https://a.b/c_d) now", "**see [the link](u)** now", "run `a*b` now", "**run `x` now** ok",
            "- **One** two", "> *One* two", "1. ~~One~~ two", "## **One** two", "One **日本 語** 🌲", "2 * 3 *four* five",
            "**One**\nTwo", "**One**\n\nTwo *three*", "**One**\r\n- Two\r\n> *three* x", "**a** ~~*b*~~ __c__ _d_",
            "| *a* | b c |\n| --- | --- |\n| **d** e | f |",
        ]
        let words = try NSRegularExpression(pattern: #"[^\s*_~`|>#\[\]()-]+"#)
        for source in sources {
            let text = source as NSString, rendered = shown(source)
            let ranges = words.matches(in: source, range: NSRange(location: 0, length: text.length)).map(\.range)
                .filter { range in !["---", "u", "https:", "1."].contains { text.substring(with: range).hasPrefix($0) } }
            for first in ranges.indices {
                for last in first..<ranges.count {
                    let start = State(source: source, selection: NSUnionRange(ranges[first], ranges[last]))
                    for marker in ["**", "*", "~~"] {
                        let context = "\(marker) on \(text.substring(with: start.selection)) in \(source)"
                        let before = MarkdownEditing.activeFormats(in: start.source, selection: start.selection).inlineMarkers
                        let once = try toggle(marker, start)
                        let after = MarkdownEditing.activeFormats(in: once.source, selection: once.selection).inlineMarkers
                        XCTAssertEqual(after.contains(marker), !before.contains(marker), "\(context) → \(once.source)")
                        XCTAssertEqual(shown(once.source), rendered, "\(context) → \(once.source)")
                        let twice = try toggle(marker, once)
                        XCTAssertEqual(MarkdownEditing.activeFormats(in: twice.source, selection: twice.selection).inlineMarkers.contains(marker),
                                       before.contains(marker), "\(context) → \(twice.source)")
                        XCTAssertEqual(shown(twice.source), rendered, "\(context) → \(twice.source)")
                    }
                }
            }
        }
    }

    func testInlineStylesWriteCleanMarkdown() throws {
        let cases: [(source: String, selected: String, marker: String, expected: String)] = [
            ("**one** and **two**", "**one** and **two**", "**", "**one and two**"),
            ("**bold** text", "**bold** text", "**", "**bold text**"),
            ("a *b* c", "a *b* c", "*", "*a b c*"),
            ("**one** and **two**", "**one** and **two**", "*", "***one*** *and* ***two***"),
            ("**one two three**", "two", "**", "**one** two **three**"),
            ("**one two three**", "two", "*", "**one *two* three**"),
            ("**bold text**", "bold", "*", "***bold*** **text**"),
            ("***bold*** **text**", "bold", "*", "**bold text**"),
            ("**Note:** text", "Note", "*", "**_Note_:** text"),
            ("_one two_", "one", "**", "_**one** two_"),
            ("**One**\nTwo", "One**\nTwo", "**", "**One**\n**Two**"),
            ("see [the link](u) now", "see [the", "**", "**see [the link](u)** now"),
            ("run `make all` now", "make", "**", "run **`make all`** now"),
            ("> - [ ] One", "> - [ ] One", "**", "> - [ ] **One**"),
            ("| a | b |\n| --- | --- |\n| c | d |", "| a | b |\n| --- | --- |\n| c | d |", "**",
             "| **a** | **b** |\n| --- | --- |\n| **c** | **d** |"),
            ("Intro\n```\nlet x = 1\n```\n---\nEnd", "Intro\n```\nlet x = 1\n```\n---\nEnd", "**",
             "**Intro**\n```\nlet x = 1\n```\n---\n**End**"),
            ("---\ntitle: A\n---\nBody", "---\ntitle: A\n---\nBody", "~~", "---\ntitle: A\n---\n~~Body~~"),
            ("`One`\nTwo", "`One`\nTwo", "`", "`One`\n`Two`"),
        ]
        for (source, selected, marker, expected) in cases {
            let result = try toggle(marker, State(source: source, selection: (source as NSString).range(of: selected)))
            XCTAssertEqual(result.source, expected, "\(marker) on \(selected) in \(source)")
        }
        let code = "```\nlet x = 1\n```"
        XCTAssertNil(MarkdownEditing.formattingInlineSelection("**", in: code, selection: (code as NSString).range(of: "x")),
                     "Code is literal")
    }

    func testParagraphFormatsReplaceOneAnotherAndTurnOffAroundBlankLines() {
        let formats: [(String, ActiveFormats.Paragraph)] = [
            ("# ", .heading(level: 1)), ("## ", .heading(level: 2)), ("### ", .heading(level: 3)), ("- [ ] ", .checklist),
            ("- ", .bulletedList), ("1. ", .numberedList), ("> ", .quote),
        ]
        for source in ["One", "One\nTwo", "One\n\nTwo", "One\n\n\nTwo\n"] {
            for (first, firstFormat) in formats {
                for (second, secondFormat) in formats {
                    var state = State(source: source, selection: NSRange(location: 0, length: source.utf16.count))
                    func choose(_ prefix: String) {
                        let change = MarkdownEditing.formattingParagraphs(.prefix(prefix), in: state.source, selection: state.selection)
                        state.source = state.source.replacingUTF16Range(change.range, with: change.replacement)
                        state.selection = NSRange(location: 0, length: state.source.utf16.count)
                    }
                    func active() -> ActiveFormats.Paragraph? {
                        MarkdownEditing.activeFormats(in: state.source, selection: state.selection).paragraph
                    }
                    choose(first)
                    XCTAssertEqual(active(), firstFormat, state.source.debugDescription)
                    if first != second {
                        choose(second)
                        XCTAssertEqual(active(), secondFormat, state.source.debugDescription)
                    }
                    choose(second)
                    XCTAssertEqual(state.source, source, "\(first)then \(second)")
                }
            }
        }
    }

    func testBlankLinesGetNoMarkerExceptInAQuote() {
        func apply(_ prefix: String, _ source: String) -> String {
            MarkdownEditing.formattingParagraphs(.prefix(prefix), in: source, selection: NSRange(location: 0, length: source.utf16.count)).replacement
        }
        XCTAssertEqual(apply("- ", "- One\n\nTwo"), "- One\n\n- Two")
        XCTAssertEqual(apply("1. ", "One\n\nTwo"), "1. One\n\n2. Two")
        XCTAssertEqual(apply("> ", "One\n\nTwo"), "> One\n> \n> Two")
        XCTAssertEqual(apply("> ", "> One\n\n> Two"), "One\n\nTwo")
        XCTAssertEqual(apply("- ", ""), "- ", "A lone empty line still starts a list.")
    }

    func testChangingAQuoteToAnotherStyleLeavesNoEmptyMarkers() {
        let quote = "> One\n> \n> Two"
        for (prefix, expected) in [("- ", "- One\n\n- Two"), ("1. ", "1. One\n\n2. Two"), ("# ", "# One\n\n# Two")] {
            let change = MarkdownEditing.formattingParagraphs(.prefix(prefix), in: quote, selection: NSRange(location: 0, length: quote.utf16.count))
            XCTAssertEqual(change.replacement, expected)
        }
    }

    func testAnEmptyPairAtTheCaretTurnsOff() {
        for marker in ["**", "*", "~~", "`"] {
            let on = InputRules.toggleWrapper(marker, in: "a ", selection: NSRange(location: 2, length: 0))
            let source = "a " + on.replacement
            XCTAssertEqual(MarkdownEditing.activeFormats(in: source, selection: on.selectionAfter).inlineMarkers, [marker])
            let off = InputRules.toggleWrapper(marker, in: source, selection: on.selectionAfter)
            XCTAssertEqual((source as NSString).replacingCharacters(in: off.replaceRange, with: off.replacement), "a ")
            XCTAssertEqual(off.selectionAfter, NSRange(location: 2, length: 0))
        }
        let bold = "a ****", caret = NSRange(location: 4, length: 0)
        let both = InputRules.toggleWrapper("*", in: bold, selection: caret)
        let source = (bold as NSString).replacingCharacters(in: both.replaceRange, with: both.replacement)
        XCTAssertEqual(MarkdownEditing.activeFormats(in: source, selection: both.selectionAfter).inlineMarkers, ["**", "*"])
    }
}
