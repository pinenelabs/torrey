import Foundation
import Torrey
@testable import TorreyEditor
import XCTest

/// A Format control shows a format as on exactly when choosing it again removes it, and
/// choosing one inline style never disturbs another.
@MainActor
final class ActiveFormatsPropertyTests: XCTestCase {
    private struct State: Equatable { var source: String; var selection: NSRange }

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

    // MARK: Styles chosen at the caret

    /// Chooses styles one after another at a caret, as Text and Highlight do.
    private func choose(_ markers: [String], _ state: State, _ pair: inout EmptyStylePair) -> State {
        markers.reduce(state) { state, marker in
            let action = pair.toggle(marker, in: state.source, at: state.selection.location)
            let result = State(source: state.source.replacingUTF16Range(action.replaceRange, with: action.replacement), selection: action.selectionAfter)
            XCTAssertEqual(result.selection.length, 0)
            return result
        }
    }

    private func active(_ state: State, _ pair: EmptyStylePair) -> Set<String> {
        Set(["**", "*", "~~", "`", "=="].filter { pair.contains($0, in: state.source, at: state.selection.location) })
    }

    /// At every caret, also in code and beside an author's own delimiters, a second choice undoes the first.
    func testAStyleChosenTwiceAtACaretRestoresTheText() {
        let sources = ["", "a ", "abc\nafter", "2 ** 3", "****~~~\nmore", "~~~~\nsecret\n~~~~\nafter", "    a ~~~~ b", "Run `2 ** 3` now",
                       "**bold** and ***both***", "---\nkey: a ** b\n---\nBody", "> ~~~~\r\n> 2 ** 3\r\n> ~~~~", "- \r- x"]
        for source in sources {
            for location in 0...source.utf16.count {
                for marker in ["**", "*", "~~", "`", "=="] {
                    let start = State(source: source, selection: NSRange(location: location, length: 0))
                    var pair = EmptyStylePair()
                    XCTAssertEqual(active(start, pair), [])
                    let on = choose([marker], start, &pair)
                    XCTAssertEqual(on.source, source.replacingUTF16Range(start.selection, with: marker + marker), "\(marker) at \(location)")
                    XCTAssertEqual(active(on, pair), [marker])
                    XCTAssertEqual(MarkdownEditing.activeFormats(in: on.source, selection: on.selection).inlineMarkers, [])
                    XCTAssertEqual(choose([marker], on, &pair), start, "\(marker) at \(location) in \(source.debugDescription)")
                }
            }
        }
    }

    func testStylesChosenAtACaretCombineAndComeOffInAnyOrder() {
        let start = State(source: "a \nb", selection: NSRange(location: 2, length: 0)), styles = ["**", "*", "~~"]
        for first in styles {
            for second in styles where second != first {
                var pair = EmptyStylePair()
                let all = choose(styles, start, &pair)
                XCTAssertEqual(all, State(source: "a ***~~~~***\nb", selection: NSRange(location: 7, length: 0)))
                XCTAssertEqual(active(all, pair), Set(styles))
                let one = choose([first, second], all, &pair)
                XCTAssertEqual(active(one, pair), Set(styles).subtracting([first, second]))
                XCTAssertEqual(choose(Array(active(one, pair)), one, &pair), start)
            }
        }
    }

    /// Typing ends a pair, and so does moving the caret.
    func testAnEditOrAMovementEndsAnEmptyPair() {
        var pair = EmptyStylePair()
        let on = choose(["**"], State(source: "a ", selection: NSRange(location: 2, length: 0)), &pair)
        let typed = State(source: "a **b**", selection: NSRange(location: 5, length: 0))
        let moved = State(source: on.source, selection: NSRange(location: 3, length: 0))
        XCTAssertEqual(active(typed, pair), [])
        XCTAssertEqual(active(moved, pair), [])
        XCTAssertEqual(active(on, pair), ["**"])
        XCTAssertEqual(choose(["**"], moved, &pair).source, "a ********")
        XCTAssertEqual(active(on, pair), [])
    }

    // MARK: Text that is not formatting

    /// A quote goes around code and comes off again. Headings and lists leave fenced code alone.
    func testParagraphFormatsKeepTheTextOfCode() {
        let blocks = ["~~~python\n# comment\n- x\n\n1. y\n~~~", "```\n> a\n```", "- Item\n  ```sh\n  # comment\n  ```", "~~~\n# unfinished",
                      "- ~~~\n  # x\n  > y\n  ~~~", "- foo\n\n      # x", "    # indented", "    echo hello\n    > file", "    # x\n\n    - y", "\t> a\n\t> b"]
        for newline in ["\n", "\r\n", "\r"] {
            for block in blocks {
                for before in ["", "Intro\n\n", "---\nkey: a\n---\n"].map({ $0.replacingOccurrences(of: "\n", with: newline) }) {
                    let lines = block.components(separatedBy: "\n")
                    let start = State(source: before + lines.joined(separator: newline),
                                      selection: NSRange(location: before.utf16.count, length: lines.joined(separator: newline).utf16.count))
                    let on = apply(.prefix("> "), start)
                    // The text of a list item is a paragraph, and a quote takes the place of its marker.
                    let first = lines[0].hasPrefix("- ~") ? lines[0] : lines[0].replacingOccurrences(of: "- ", with: "")
                    let kept = [first] + lines.dropFirst()
                    XCTAssertEqual(on.source, before + kept.map { "> " + $0 }.joined(separator: newline))
                    XCTAssertEqual(MarkdownEditing.activeFormats(in: on.source, selection: on.selection).paragraph, .quote, on.source.debugDescription)
                    XCTAssertEqual(apply(.prefix("> "), on).source, before + kept.joined(separator: newline))
                }
            }
        }
    }

    private func apply(_ format: MarkdownEditing.ParagraphFormat, _ state: State) -> State {
        let change = MarkdownEditing.formattingParagraphs(format, in: state.source, selection: state.selection)
        return State(source: state.source.replacingUTF16Range(change.range, with: change.replacement), selection: change.selectionAfter ?? state.selection)
    }

    /// Part of a fenced block takes no paragraph format, wherever the block is, and shows none.
    func testAFencedLineTakesNoParagraphFormat() {
        for block in ["~~~\n# x\n~~~", "> ~~~\n> # x\n> ~~~", "- ~~~\n  # x\n  ~~~", "> - ~~~\n>   # x\n>   ~~~", "- > ~~~\n  > # x\n  > ~~~", "~~~\n# x\n", "~~~\n> x\n~~~"] {
            for newline in ["\n", "\r\n", "\r"] {
                let source = block.replacingOccurrences(of: "\n", with: newline)
                for selection in [(source as NSString).range(of: "x"), NSRange(location: 0, length: 0)] {
                    let shown = MarkdownEditing.activeFormats(in: source, selection: selection).paragraph
                    XCTAssertTrue(shown == nil || shown == .codeBlock, "\(String(describing: shown)) in \(source.debugDescription)")
                    for prefix in ["# ", "- ", "1. ", "- [ ] ", "> "] {
                        XCTAssertEqual(apply(.prefix(prefix), State(source: source, selection: selection)).source, source, "\(prefix)in \(source.debugDescription)")
                    }
                }
                // The rest of a selection still takes the format, and gives it back.
                let mixed = "Intro" + newline + newline + source, all = NSRange(location: 0, length: mixed.utf16.count)
                for prefix in ["# ", "- ", "1. ", "- [ ] "] {
                    let on = apply(.prefix(prefix), State(source: mixed, selection: all))
                    XCTAssertEqual(on.source, prefix + mixed)
                    XCTAssertNotNil(MarkdownEditing.activeFormats(in: on.source, selection: on.selection).paragraph)
                    XCTAssertEqual(apply(.prefix(prefix), on).source, mixed)
                }
            }
        }
        // Quoted code beside a heading does not hide it, and blank lines beside code start no list.
        let heading = "> ~~~\n> x\n> ~~~\n\n# Title"
        XCTAssertEqual(MarkdownEditing.activeFormats(in: heading, selection: NSRange(location: 0, length: heading.utf16.count)).paragraph, .heading(level: 1))
        let spaced = "~~~\nx\n~~~\n\n~~~\ny\n~~~"
        XCTAssertEqual(apply(.prefix("- "), State(source: spaced, selection: NSRange(location: 0, length: spaced.utf16.count))).source, spaced)
        let unfinished = "~~~\nx\n"
        XCTAssertEqual(apply(.prefix("# "), State(source: unfinished, selection: NSRange(location: 6, length: 0))).source, unfinished)
    }

    /// An unfinished block ends with its list or quote. The line after it is ordinary text again.
    func testTheLineAfterAnUnfinishedNestedBlockTakesFormats() {
        for before in ["> ~~~\n> # x\n", "> ~~~\n>\n", "- ~~~\n  # x\n", "- Item\n  ~~~\n  # x\n\n", "- > ~~~\n  > # x\n"] {
            for after in ["", "\nEnd"] {
                let source = before + "Next" + after, word = (source as NSString).range(of: "Next")
                for prefix in ["# ", "- ", "1. ", "- [ ] ", "> "] where !(before.hasPrefix(">") && prefix == "> ") {
                    let on = apply(.prefix(prefix), State(source: source, selection: word))
                    XCTAssertEqual(on.source, before + prefix + "Next" + after)
                    XCTAssertEqual(apply(.prefix(prefix), on), State(source: source, selection: word))
                }
                XCTAssertNotNil(MarkdownEditing.formattingInlineSelection("**", in: source, selection: word), source.debugDescription)
            }
        }
    }

    /// The last line of an unfinished block is code, whatever comes after it.
    func testTheLastLineOfAnUnfinishedNestedBlockIsCode() {
        for block in ["> ~~~\n> # x", "- ~~~\n  # x", "1. Item\n   ~~~\n   # x", "- > ~~~\n  > # x", "> - ~~~\n>   # x"] {
            for after in ["", "\n", "\n\n", "\n\nNext", "\nNext", "\n\n# Next\n"] {
                for newline in ["\n", "\r\n", "\r"] {
                    let source = (block + after).replacingOccurrences(of: "\n", with: newline)
                    let start = State(source: source, selection: (source as NSString).range(of: "x"))
                    for prefix in ["# ", "- ", "1. ", "- [ ] ", "> "] {
                        XCTAssertEqual(apply(.prefix(prefix), start), start, "\(prefix) in \(source.debugDescription)")
                    }
                    XCTAssertNil(MarkdownEditing.formattingInlineSelection("**", in: source, selection: start.selection), source.debugDescription)
                    XCTAssertEqual(MarkdownEditing.activeFormats(in: source, selection: start.selection), ActiveFormats(), source.debugDescription)
                }
            }
        }
    }

    /// Indented code is literal too, but a list item that Indent moved four spaces in still is one.
    func testIndentedCodeKeepsItsTextAndTakesLists() {
        for line in ["    # x", "    > x", "    echo x", "\t# x", "Intro\n\n    # x"] {
            let caret = NSRange(location: line.utf16.count, length: 0), start = State(source: line, selection: caret)
            XCTAssertNil(MarkdownEditing.activeFormats(in: line, selection: caret).paragraph, line)
            XCTAssertEqual(apply(.prefix("# "), start).source, line)
            for prefix in ["> ", "- ", "1. ", "- [ ] "] {
                let on = apply(.prefix(prefix), start)
                XCTAssertNotEqual(on.source, line)
                XCTAssertNotNil(MarkdownEditing.activeFormats(in: on.source, selection: on.selection).paragraph, on.source)
                XCTAssertEqual(apply(.prefix(prefix), on), start, on.source)
            }
        }
        let task = State(source: "    - [ ] Pack", selection: NSRange(location: 14, length: 0))
        XCTAssertEqual(MarkdownEditing.activeFormats(in: task.source, selection: task.selection).paragraph, .checklist)
        XCTAssertEqual(apply(.prefix("- [ ] "), task).source, "    Pack")
        XCTAssertEqual(apply(.prefix("- "), task).source, "    - Pack")
        // In a quote, a list marker would take the place of the quote's.
        let quote = State(source: ">     # x", selection: NSRange(location: 9, length: 0))
        for prefix in ["# ", "- "] { XCTAssertEqual(apply(.prefix(prefix), quote).source, quote.source) }
        XCTAssertEqual(apply(.prefix("> "), quote).source, "    # x")
    }

    func testARuleInAQuoteOrListTakesNoStyle() {
        for source in ["> ---", "- ***", "> |---|---|", "> > ==="] {
            XCTAssertNil(MarkdownEditing.formattingInlineSelection("**", in: source, selection: NSRange(location: 0, length: source.utf16.count)), source)
        }
        XCTAssertNotNil(MarkdownEditing.formattingInlineSelection("**", in: "> a - b", selection: NSRange(location: 0, length: 7)))
    }

    func testInlineStylesNeverOpenAFence() {
        for (source, selected, marker) in [("**~~~**\nafter", "~~~", "**"), ("- **~~~**\nafter", "~~~", "**"), ("> *```*\n> after", "```", "*"),
                                           ("~abc\nafter", "~abc", "~~"), ("`~~~`\nafter", "~~~", "`")] {
            XCTAssertNil(MarkdownEditing.formattingInlineSelection(marker, in: source, selection: (source as NSString).range(of: selected)), source)
        }
    }

    func testInlineStylesLeaveNestedCodeAlone() {
        for source in ["- Item\n  ```\n  code\n  ```", "> ```\n> code\n> ```", "   ~~~\n   code\n   ~~~"] {
            XCTAssertNil(MarkdownEditing.formattingInlineSelection("**", in: source, selection: (source as NSString).range(of: "code")), source)
        }
    }

    func testAHostsOwnDelimiterWraps() throws {
        let start = State(source: "a word\nand more", selection: NSRange(location: 2, length: 8))
        let once = try toggle("==", start)
        XCTAssertEqual(once.source, "a ==word==\n==and== more")
        XCTAssertEqual(try toggle("==", once).source, start.source)
    }

    func testASelectionThatSplitsACharacterIsRefused() {
        for range in [NSRange(location: 1, length: 1), NSRange(location: 2, length: 2), NSRange(location: 0, length: 9), NSRange(location: NSNotFound, length: 1)] {
            XCTAssertNil(MarkdownEditing.formattingInlineSelection("**", in: "a😀b", selection: range))
            XCTAssertEqual(MarkdownEditing.activeFormats(in: "a😀b", selection: range), ActiveFormats())
        }
    }

    /// The time grows with the text, not with its square.
    func testStylingBesideManySpansStaysFast() {
        func time(_ count: Int) -> TimeInterval {
            let source = "start " + String(repeating: "**a** ", count: count)
            return (0..<3).map { _ in
                let start = Date()
                XCTAssertNotNil(MarkdownEditing.formattingInlineSelection("**", in: source, selection: NSRange(location: 0, length: 5)))
                return Date().timeIntervalSince(start)
            }.min()!
        }
        _ = time(50)
        let small = time(400), large = time(3_200)
        XCTAssertLessThan(large, small * 24, "Eight times the text took \(large / small) times as long (\(small) s, \(large) s)")
    }
}
