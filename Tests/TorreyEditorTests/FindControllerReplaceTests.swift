//
//  FindControllerReplaceTests.swift
//  TorreyEditorTests
//
//  Cross-platform tests for Unicode-safe FindController, PositionMap hidden-syntax
//  detection, FindReplacePlanner (including GFM table cell escaping and commits),
//  and large-document search/replace performance.
//

import Torrey
@testable import TorreyEditor
import XCTest

final class FindControllerReplaceTests: XCTestCase {

    // MARK: - Unicode Canonical & Grapheme Safety

    func testCanonicalCaseInsensitiveUnicodeMatrix() {
        let cases: [(String, String, [(Int, Int)])] = [
            ("Straße STRASSE straße", "strasse", [(0, 6), (7, 7), (15, 6)]),
            ("café cafe\u{0301} CAFÉ", "café", [(0, 4), (5, 5), (11, 4)]),
            ("I i \u{0130} \u{0131}", "i", [(0, 1), (2, 1)]),
            ("Σ σ ς", "σ", [(0, 1), (2, 1), (4, 1)]),
            ("ﬃ ffi FFI", "ffi", [(0, 1), (2, 3), (6, 3)]),
            ("\u{212A} K k", "k", [(0, 1), (2, 1), (4, 1)]),
            ("e\u{0301} é", "e", []),
            ("e\u{0301}", "\u{0301}", []),
            ("👨‍👩‍👧‍👦 👨", "👨", [(12, 2)]),
            ("👨‍👩‍👧‍👦", "👨‍👩‍👧‍👦", [(0, 11)]),
            ("😀😀", "😀", [(0, 2), (2, 2)]),
            ("aaaa", "aa", [(0, 2), (2, 2)]),
            ("a.* aXX", "a.*", [(0, 3)]),
            ("\r\n\r\n", "\n", []),
            ("abc", "", []),
            ("ß", "s", []),
            ("ﬃ", "f", []),
            ("ﬃ", "ff", []),
        ]

        let finder = FindController()
        for (source, query, expected) in cases {
            finder.search(for: query, in: source)
            let actual = finder.matches.map { ($0.location, $0.length) }
            XCTAssertEqual(actual.count, expected.count, "Mismatch for \(source.debugDescription) / \(query.debugDescription): got \(actual)")
            for (lhs, rhs) in zip(actual, expected) {
                XCTAssertEqual(lhs.0, rhs.0, "Location mismatch for \(source.debugDescription) / \(query.debugDescription)")
                XCTAssertEqual(lhs.1, rhs.1, "Length mismatch for \(source.debugDescription) / \(query.debugDescription)")
            }
        }
    }

    func testCaseSensitiveRetainsCanonicalEquivalence() {
        let finder = FindController()
        finder.search(for: "café", in: "CAFÉ café cafe\u{0301}", options: FindOptions(caseSensitive: true))
        XCTAssertEqual(finder.matches, [NSRange(location: 5, length: 4), NSRange(location: 10, length: 5)])
    }

    func testWholeWordConstrainsOnlyWordLikeQueryEnds() {
        let cases: [(String, String, [NSRange])] = [
            ("cat scatter CAT caté", "cat", [NSRange(location: 0, length: 3), NSRange(location: 12, length: 3)]),
            ("café cafe\u{0301} cafés", "café", [NSRange(location: 0, length: 4), NSRange(location: 5, length: 5)]),
            ("foo. foobar. xfoo. foo.bar", "foo.", [NSRange(location: 0, length: 4), NSRange(location: 19, length: 4)]),
            (".foo x.foo .foobar", ".foo", [NSRange(location: 0, length: 4), NSRange(location: 6, length: 4)]),
            ("x😀y 😀", "😀", [NSRange(location: 1, length: 2), NSRange(location: 5, length: 2)]),
            ("foo😀 xfoo😀 foo😀bar", "foo😀", [NSRange(location: 0, length: 5), NSRange(location: 13, length: 5)]),
            ("😀foo 😀foobar", "😀foo", [NSRange(location: 0, length: 5)]),
            ("a👨‍👩‍👧‍👦b 👨", "👨", [NSRange(location: 14, length: 2)]),
        ]

        let finder = FindController()
        for (source, query, expected) in cases {
            finder.search(for: query, in: source, options: FindOptions(wholeWord: true))
            XCTAssertEqual(finder.matches, expected, "Whole-word mismatch for \(query.debugDescription) in \(source.debugDescription)")
        }
    }

    func testSearchRangeExcludesHiddenPrefixAndKeepsFullDocumentCoordinates() {
        let doc = "---\ntitle: alpha\n---\n\nalpha body alpha"
        let prefixLen = ("---\ntitle: alpha\n---\n\n" as NSString).length
        let bodyRange = NSRange(location: prefixLen, length: (doc as NSString).length - prefixLen)

        let finder = FindController()
        finder.search(for: "alpha", in: doc, searchRange: bodyRange)
        XCTAssertEqual(finder.matches.count, 2)
        XCTAssertEqual(finder.matches[0], NSRange(location: prefixLen, length: 5))
        XCTAssertEqual((doc as NSString).substring(with: finder.matches[1]), "alpha")
    }

    func testCaretAnchoredNavigationAndExclusionPreventsLooping() {
        let finder = FindController()
        finder.search(for: "a", in: "aa a")
        // Matches at 0, 1, 3. Replacing match 0 ("a" -> "aa") yields insertedRange (0, 2).
        let nextAfterInserted = finder.firstMatchIndex(atOrAfter: 2, excluding: NSRange(location: 0, length: 2))
        XCTAssertEqual(nextAfterInserted, 2)
        // If all remaining matches overlap insertedRange, returns nil.
        finder.search(for: "a", in: "aa")
        XCTAssertNil(finder.firstMatchIndex(atOrAfter: 2, excluding: NSRange(location: 0, length: 2)))

        finder.search(for: "x", in: "x 1 x 2 x")
        XCTAssertEqual(finder.previousMatchIndex(before: 5), 1)
        XCTAssertEqual(finder.previousMatchIndex(before: 0), 2)
        XCTAssertEqual(finder.matchIndex(forSelection: NSRange(location: 4, length: 1)), 1)
        XCTAssertNil(finder.matchIndex(forSelection: NSRange(location: 4, length: 0)))
    }

    // MARK: - PositionMap Hidden Syntax Detection

    func testPositionMapIntersectsHiddenSyntax() {
        // "Hello **world** [link](https://example.com)"
        let edits: [PositionMap.EditSpan] = [
            (sourceOffset: 6, sourceLength: 2, renderedLength: 0),   // opening **
            (sourceOffset: 13, sourceLength: 2, renderedLength: 0),  // closing **
            (sourceOffset: 16, sourceLength: 1, renderedLength: 0),  // [
            (sourceOffset: 21, sourceLength: 22, renderedLength: 0), // ](https://example.com)
        ]
        let map = PositionMap(edits: edits)

        XCTAssertFalse(map.intersectsHiddenSyntax(NSRange(location: 0, length: 5)))   // "Hello"
        XCTAssertFalse(map.intersectsHiddenSyntax(NSRange(location: 8, length: 5)))   // "world"
        XCTAssertFalse(map.intersectsHiddenSyntax(NSRange(location: 17, length: 4)))  // "link"
        XCTAssertTrue(map.intersectsHiddenSyntax(NSRange(location: 6, length: 9)))    // "**world**"
        XCTAssertTrue(map.intersectsHiddenSyntax(NSRange(location: 4, length: 5)))    // "o **w"
        XCTAssertTrue(map.intersectsHiddenSyntax(NSRange(location: 23, length: 7)))   // "https:/"
    }

    // MARK: - FindReplacePlanner (Literal & Table Safety)

    func testLiteralReplacementsNeverExpandRegexTokens() throws {
        let finder = FindController()
        let source = "a a"
        finder.search(for: "a", in: source)

        for replacement in ["$&", "$1", "", "😀", "\u{0301}", "\r\n"] {
            let plan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: replacement))
            XCTAssertEqual(plan.result, "\(replacement) \(replacement)")
            let step = try XCTUnwrap(SourceUndoStep(reverting: plan.edits.map { ($0.range, $0.replacement) }, in: source))
            XCTAssertEqual(step.restoring(plan.result), source)
            XCTAssertEqual(step.inverse.restoring(source), plan.result)
        }
    }

    func testTableReplaceEscapesPipesAlignsColumnsAndKeepsOutsideLiteral() throws {
        let table = "| A | B |\n| --- | ---: |\n| cat | cat |\n\ncat"
        let finder = FindController()
        finder.search(for: "cat", in: table)
        XCTAssertEqual(finder.matches.count, 3)

        // Single replace inside table
        let single = try XCTUnwrap(FindReplacePlanner.plan(in: table, matches: [finder.matches[0]], replacement: "X|Y"))
        let expectedSingle = "| A    | B   |\n| ---- | ---: |\n| X\\|Y | cat |\n\ncat"
        XCTAssertEqual(single.result, expectedSingle)
        let inserted = (single.result as NSString).substring(with: single.insertedRange)
        XCTAssertEqual(inserted, "X\\|Y")
        XCTAssertEqual(single.selectionAfter, NSRange(location: NSMaxRange(single.insertedRange), length: 0))

        // Replace All (inside table + outside table)
        let all = try XCTUnwrap(FindReplacePlanner.plan(in: table, matches: finder.matches, replacement: "X|Y"))
        let expectedAll = "| A    | B    |\n| ---- | ---: |\n| X\\|Y | X\\|Y |\n\nX|Y"
        XCTAssertEqual(all.result, expectedAll)
        let step = try XCTUnwrap(SourceUndoStep(reverting: all.edits.map { ($0.range, $0.replacement) }, in: table))
        XCTAssertEqual(step.restoring(all.result), table)
        XCTAssertEqual(step.inverse.restoring(table), all.result)
    }

    func testTableMultipleMatchesInSameCellCommitOnce() throws {
        let source = "| A | B |\n| --- | --- |\n| cat cat | x |"
        let finder = FindController()
        finder.search(for: "cat", in: source)
        let plan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: "X|Y"))
        XCTAssertEqual(plan.edits.count, 1)
        XCTAssertEqual(plan.result, "| A         | B   |\n| --------- | --- |\n| X\\|Y X\\|Y | x   |")
    }

    func testTablePreservesPipesInsideInlineCodeAndFlattensNewlines() throws {
        let source = "| A | B |\n| --- | --- |\n| `cat` | cat |"
        let finder = FindController()
        finder.search(for: "cat", in: source)
        let plan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: "X|Y"))
        XCTAssertEqual(plan.result, "| A     | B    |\n| ----- | ---- |\n| `X|Y` | X\\|Y |")

        let newlineSource = "| A | B |\n| --- | --- |\n| cat | x |\n\ncat"
        finder.search(for: "cat", in: newlineSource)
        let newlinePlan = try XCTUnwrap(FindReplacePlanner.plan(in: newlineSource, matches: finder.matches, replacement: "a\r\nb\nc"))
        XCTAssertEqual(newlinePlan.result, "| A     | B   |\n| ----- | --- |\n| a b c | x   |\n\na\r\nb\nc")
    }

    func testTableEscapesUnclosedBacktickAndOddTrailingBackslash() throws {
        let source = "| A | B |\n| --- | --- |\n| cat | dog |"
        let finder = FindController()

        finder.search(for: "cat", in: source)
        let tickPlan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: "`open"))
        XCTAssertEqual(tickPlan.result, "| A      | B   |\n| ------ | --- |\n| \\`open | dog |")

        finder.search(for: "dog", in: source)
        let slashPlan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: "end\\"))
        XCTAssertEqual(slashPlan.result, "| A   | B     |\n| --- | ----- |\n| cat | end\\\\ |")
    }

    func testTableMatchSpanningSyntaxFallsBackToRawEdit() throws {
        let source = "| A | B |\n| --- | --- |\n| cat | dog |"
        let finder = FindController()
        finder.search(for: "cat | dog", in: source)
        XCTAssertEqual(finder.matches.count, 1)
        let plan = try XCTUnwrap(FindReplacePlanner.plan(in: source, matches: finder.matches, replacement: "x"))
        XCTAssertEqual(plan.result, "| A | B |\n| --- | --- |\n| x |")
    }

    func testTablePreservesWikiLinkPipesWhenEnabled() throws {
        let source = "| A | B |\n| --- | --- |\n| [[Note|cat]] | x |"
        let finder = FindController()
        finder.search(for: "cat", in: source)
        let plan = try XCTUnwrap(FindReplacePlanner.plan(
            in: source,
            matches: finder.matches,
            replacement: "Label",
            recognizesWikiLinks: true
        ))
        XCTAssertEqual(plan.result, "| A              | B   |\n| -------------- | --- |\n| [[Note|Label]] | x   |")
    }

    func testLargeDocumentSearchAndReplacePerformance() throws {
        let chunk = "## Section heading\n\nSome ordinary body text with needle inside it and more prose words.\n\n"
        let doc = String(repeating: chunk, count: 6000) // ~540 KB, 6,000 matches
        let finder = FindController()

        let searchStart = CFAbsoluteTimeGetCurrent()
        finder.search(for: "needle", in: doc)
        let searchElapsed = CFAbsoluteTimeGetCurrent() - searchStart
        XCTAssertEqual(finder.matches.count, 6000)
        XCTAssertLessThan(searchElapsed, 0.5, "Search took \(searchElapsed)s")

        let replaceStart = CFAbsoluteTimeGetCurrent()
        let plan = try XCTUnwrap(FindReplacePlanner.plan(in: doc, matches: finder.matches, replacement: "thread"))
        let step = try XCTUnwrap(SourceUndoStep(reverting: plan.edits.map { ($0.range, $0.replacement) }, in: doc))
        let replaceElapsed = CFAbsoluteTimeGetCurrent() - replaceStart
        XCTAssertLessThan(replaceElapsed, 0.5, "Replace All + undo step took \(replaceElapsed)s")
        XCTAssertEqual(step.patches.count, 6000)
        XCTAssertEqual(step.restoring(plan.result), doc)
        XCTAssertEqual(step.inverse.restoring(doc), plan.result)
    }
}
