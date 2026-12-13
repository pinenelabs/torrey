#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// The pieces row splices are built from agree with what they replace.
@MainActor final class ListsSpliceHelperTests: XCTestCase {

    /// Rows parsed from any row's start equal the full parse's rows from there.
    func testPartialRowParsesMatchTheFullParse() {
        var random = SeededRandom(seed: 0x9A75E)
        var sources = ListsSpliceOracleTests.corpus + [LargeMarkdownFixture.document(scale: 0.01)]
        sources += (0..<300).map { _ in ListsSpliceOracleTests.randomDocument(using: &random) }
        for source in sources {
            let rows = MarkdownListDocument(source).rows
            for start in rows.indices {
                let count = random.int(1...3)
                let parsed = MarkdownListDocument.parseRows(in: source as NSString, from: rows[start].range.location, count: count)
                XCTAssertEqual(parsed, Array(rows[start..<min(rows.count, start + count)]), "\(SpliceModel.escaped(source)) from row \(start)")
            }
        }
    }

    /// Row moves build their text in UTF-16; it must equal the Swift-string build.
    func testRowMovesMatchTheirReference() {
        var random = SeededRandom(seed: 0x30E5)
        let sources = ListsSpliceOracleTests.corpus + ["a\r\n\r\nb\r\n- c\r\n- d", "x\n\u{301}\n\ny", "- a\n\n\n- b\n- c\n\nz\u{2028}w\n\nq"]
            + (0..<40).map { _ in ListsSpliceOracleTests.randomDocument(using: &random) }
        var compared = 0
        for (number, source) in sources.enumerated() {
            let document = MarkdownListDocument(source)
            let count = document.rows.count
            guard count > 0 else { continue }
            var moves: [(IndexSet, Int)] = []
            for row in 0..<count { for destination in 0...count { moves.append((IndexSet(integer: row), destination)) } }
            for _ in 0..<10 {
                let rows = IndexSet((0..<count).filter { _ in random.chance(40) })
                moves.append((rows, random.int(0...count)))
            }
            for (rows, destination) in moves {
                let actual = document.movingRows(at: rows, to: destination)
                let expected = LegacyListsReference.movingRows(document, at: rows, to: destination)
                XCTAssertEqual(actual?.text, expected?.text, "source \(number) rows \(Array(rows)) → \(destination)")
                XCTAssertEqual(actual?.selection, expected?.selection, "source \(number) rows \(Array(rows)) → \(destination)")
                XCTAssertEqual(actual?.selectedRows, expected?.selectedRows)
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 1000)
    }

    /// Row changes build edits and apply them to one copy of the text,
    /// re-parsing only the rows each reaches: text, selection and selected
    /// rows equal the reference, which parses and copies the whole text per row.
    func testRowChangesMatchTheirReference() {
        typealias ListType = MarkdownListDocument.ListType
        var random = SeededRandom(seed: 0xC4A9)
        let sources = ListsSpliceOracleTests.corpus
            + ["a\r\n\r\nb\r\n- c\r\n- d", "x\n\u{301}\n\ny", "- a\n\n\n- b\n- c\n\nz\u{2028}w\n\nq", "# H\npara\n- item\n> quote\nmore",
               "---\ntitle: x\n---\n- a\n- b", "---\n- a\n- b\n---", "**a**\n\n*b*\n\n****", "- [ ]\n- [x] a\n\n```\nx\n```",
               LargeMarkdownFixture.document(scale: 0.003)]
            + (0..<150).map { _ in ListsSpliceOracleTests.randomDocument(using: &random) }
        func same(_ actual: MarkdownListDocument.RowsChange?, _ expected: (text: String, selection: Int, selectedRows: IndexSet)?,
                  _ context: @autoclosure () -> String) -> Bool {
            guard let actual, let expected else {
                XCTAssertTrue(actual == nil && expected == nil, "\(context()): \(actual == nil ? "no change" : "a change") vs reference")
                return actual == nil && expected == nil
            }
            let equal = (actual.text as NSString).isEqual(to: expected.text) && actual.selection == expected.selection
                && actual.selectedRows == expected.selectedRows
            XCTAssertTrue(equal, "\(context()): \(SpliceModel.escaped(actual.text)) @\(actual.selection) \(Array(actual.selectedRows)) vs "
                          + "\(SpliceModel.escaped(expected.text)) @\(expected.selection) \(Array(expected.selectedRows))")
            return equal
        }
        var compared = 0, changed = 0
        for (number, source) in sources.enumerated() {
            let document = MarkdownListDocument(source)
            let count = document.rows.count
            guard count > 0 else { continue }
            // One row: the edits, applied, equal the whole-text forms.
            for row in 0..<count {
                for type in ListType.allCases {
                    let actual = document.settingListType(in: row, to: type), expected = LegacyListsReference.settingListType(document, in: row, to: type)
                    XCTAssertTrue(actual.map { ($0.text as NSString).isEqual(to: expected?.text ?? "") && $0.selection == expected?.selection } ?? (expected == nil),
                                  "source \(number) row \(row) \(type)")
                }
                for checked in [true, false] {
                    let actual = document.settingCheckbox(in: row, checked: checked), expected = LegacyListsReference.settingCheckbox(document, in: row, checked: checked)
                    XCTAssertTrue(actual.map { ($0.text as NSString).isEqual(to: expected?.text ?? "") && $0.selection == expected?.selection } ?? (expected == nil),
                                  "source \(number) row \(row) checkbox \(checked)")
                }
                let actual = document.resettingRow(at: row), expected = LegacyListsReference.resettingRow(document, at: row)
                XCTAssertTrue(actual.map { ($0.text as NSString).isEqual(to: expected?.text ?? "") && $0.selection == expected?.selection } ?? (expected == nil),
                              "source \(number) row \(row) reset")
            }
            // Several rows: every row, runs, and random selections.
            var selections = [IndexSet(integersIn: 0..<count), IndexSet(integer: count - 1)]
            for _ in 0..<6 {
                let start = random.int(0...(count - 1))
                selections.append(IndexSet(integersIn: start..<min(count, start + random.int(2...4))))
                selections.append(IndexSet((0..<count).filter { _ in random.chance(45) }))
            }
            for rows in selections where !rows.isEmpty {
                let type = ListType.allCases[random.int(0...(ListType.allCases.count - 1))]
                let checked = random.chance(50)
                let wrapper = ["**", "*", "~~"][random.int(0...2)]
                let remove = rows.allSatisfy { MarkdownListDocument.isWrapped((source as NSString).substring(with: document.rows[$0].contentRange), in: wrapper) }
                let cases: [(String, MarkdownListDocument.RowsChange?, (text: String, selection: Int, selectedRows: IndexSet)?)] = [
                    ("type \(type)", document.settingListType(in: rows, to: type),
                     LegacyListsReference.changingRows(document, rows) { LegacyListsReference.settingListType($0, in: $1, to: type) }),
                    ("checkbox \(checked)", document.changingRows(rows) { $0.checkboxEdit(in: $1, checked: checked) },
                     LegacyListsReference.changingRows(document, rows) { LegacyListsReference.settingCheckbox($0, in: $1, checked: checked) }),
                    ("reset", document.changingRows(rows) { $0.resetEdit(at: $1) },
                     LegacyListsReference.changingRows(document, rows) { LegacyListsReference.resettingRow($0, at: $1) }),
                    ("wrap \(wrapper) remove \(remove)", document.changingRows(rows) { $0.wrapperEdit(in: $1, wrapper: wrapper, removing: remove) },
                     LegacyListsReference.changingRows(document, rows) { LegacyListsReference.wrapping($0, at: $1, wrapper: wrapper, remove: remove) }),
                ]
                for (name, actual, expected) in cases {
                    guard same(actual, expected, "source \(number) \(SpliceModel.escaped(source).prefix(300)) rows \(Array(rows)) \(name)") else { return }
                    compared += 1
                    if actual != nil { changed += 1 }
                }
            }
        }
        XCTAssertGreaterThan(compared, 2000)
        XCTAssertGreaterThan(changed, compared / 2)
    }

    /// Re-parsing only the rows an edit reaches gives the full parse of the edited source.
    func testLocalReparsesMatchTheFullParse() {
        var random = SeededRandom(seed: 0x4E9A)
        let sources = ListsSpliceOracleTests.corpus + [LargeMarkdownFixture.document(scale: 0.005)]
            + (0..<200).map { _ in ListsSpliceOracleTests.randomDocument(using: &random) }
        let insertions = ["x", "\n", "\n\n", "- ", "# ", "```", "\n```\n", "---", "\n===\n", "> ", "    ", "|", "\r\n", "\u{2028}", "...", "+++"]
        var local = 0
        for source in sources {
            let ns = source as NSString
            let document = MarkdownListDocument(source)
            for _ in 0..<12 {
                let location = random.int(0...ns.length)
                let length = random.chance(30) ? random.int(0...min(8, ns.length - location)) : 0
                let range = NSRange(location: location, length: length)
                let replacement = random.chance(20) ? "" : insertions[random.int(0...(insertions.count - 1))]
                let edited = ns.replacingCharacters(in: range, with: replacement) as NSString
                guard let (old, new) = document.reparsedRows(replacing: range, length: (replacement as NSString).length, in: edited) else { continue }
                let delta = edited.length - ns.length
                let rows = Array(document.rows[..<old.lowerBound]) + new + document.rows[old.upperBound...].map { $0.shifted(by: delta) }
                XCTAssertEqual(rows, MarkdownListDocument(edited as String).rows,
                               "\(SpliceModel.escaped(source)) \(range) → \(replacement.debugDescription)")
                local += 1
            }
        }
        XCTAssertGreaterThan(local, 1000)
    }

    /// The re-parse that keeps rows a change only moved gives the full parse
    /// of the changed source, and the plain re-parse's rows: for row moves,
    /// multi-row changes, rows swapped or copied with their gaps kept (so any
    /// two kinds meet, one line break apart), random edits, and each undone.
    func testReusingReparsesMatchTheFullParse() {
        var random = SeededRandom(seed: 0x2E05E)
        let hazards = ["- a\n  b\n- c\n\nd", "para\n- item\n===\n\n---", "> q\n> r\n- s\nt | u", "```\ncode\n\n- a\n- b",
                       "a | b\nc | d\n\n- e\n> f", "Title\n---\n\n- x\n***\n# h\npara", "- a\n\n  indented para\n- b\n\t- c",
                       "x\r\ny\r\n\r\n- z\r\n- w\r\n", "a\u{2028}b\n\n- c\u{2029}- d\u{85}e", "   \t\n- a\n \u{3000}\n- b\n\n",
                       "~~~\nx\n~~~\n- a\n```\n- b\n```", "1. a\n   cont\n2) b\n\npara\nmore\n===", "- [ ]\n- [x] a\n  b\n- c"]
        let sources = hazards + ListsSpliceOracleTests.corpus + [LargeMarkdownFixture.document(scale: 0.004)]
            + (0..<220).map { _ in ListsSpliceOracleTests.randomDocument(using: &random) }
        var checked = 0, reusedRows = 0, parsedRows = 0
        func check(_ before: String, _ after: String, _ context: @autoclosure () -> String) {
            let old = before as NSString, new = after as NSString
            guard let change = MacEditorViewController.listsDifference(from: old, to: new) else { return }
            let document = MarkdownListDocument(before)
            let length = (change.replacement as NSString).length
            let plain = document.reparsedRows(replacing: change.range, length: length, in: new)
            let reusing = document.reparsedRowsReusing(replacing: change.range, length: length, in: new)
            XCTAssertEqual(plain == nil, reusing == nil, context())
            guard let plain, let reusing else { return }
            XCTAssertEqual(reusing.old, plain.old, context())
            XCTAssertEqual(reusing.new, plain.new, context())
            XCTAssertEqual(reusing.reused.count, reusing.new.count, context())
            let delta = new.length - old.length
            let rows = Array(document.rows[..<reusing.old.lowerBound]) + reusing.new + document.rows[reusing.old.upperBound...].map { $0.shifted(by: delta) }
            XCTAssertEqual(rows, MarkdownListDocument(after).rows, context())
            for (row, match) in zip(reusing.new, reusing.reused) {
                guard let match else { parsedRows += 1; continue }
                reusedRows += 1
                let original = document.rows[match]
                XCTAssertEqual(original.shifted(by: row.range.location - original.range.location), row, context())
                XCTAssertEqual(old.substring(with: original.range), new.substring(with: row.range), context())
            }
            checked += 1
        }
        for (number, source) in sources.enumerated() {
            let document = MarkdownListDocument(source)
            let ns = source as NSString
            let rows = document.rows
            guard !rows.isEmpty else { continue }
            var changed: [(String, String)] = []
            for _ in 0..<4 {
                let moving = random.chance(60) ? IndexSet(integer: random.int(0...(rows.count - 1)))
                    : IndexSet((0..<rows.count).filter { _ in random.chance(30) })
                if let moved = document.movingRows(at: moving, to: random.int(0...rows.count)) { changed.append(("move \(Array(moving))", moved.text)) }
                let selected = IndexSet((0..<rows.count).filter { _ in random.chance(40) })
                let type = MarkdownListDocument.ListType.allCases[random.int(0...(MarkdownListDocument.ListType.allCases.count - 1))]
                if let typed = document.settingListType(in: selected, to: type) { changed.append(("type \(Array(selected))", typed.text)) }
                // Swap two rows' text, or copy one over another, keeping every gap.
                let i = random.int(0...(rows.count - 1)), j = random.int(0...(rows.count - 1))
                if i != j {
                    let (a, b) = (min(i, j), max(i, j))
                    let text = NSMutableString(string: source)
                    let first = ns.substring(with: rows[a].range), second = ns.substring(with: rows[b].range)
                    text.replaceCharacters(in: rows[b].range, with: random.chance(70) ? first : "")
                    text.replaceCharacters(in: rows[a].range, with: second)
                    changed.append(("swap \(a) \(b)", text as String))
                }
                // A row's text inserted before another row.
                let copy = NSMutableString(string: source)
                copy.insert(ns.substring(with: rows[i].range) + (random.chance(50) ? "\n" : "\n\n"), at: rows[j].range.location)
                changed.append(("copy \(i) before \(j)", copy as String))
                let location = random.int(0...ns.length)
                changed.append(("edit", ns.replacingCharacters(in: NSRange(location: location, length: random.int(0...min(5, ns.length - location))),
                                                            with: ["x", "\n", "\n\n", "- ", "```", "===", "> "][random.int(0...6)])))
            }
            for (name, text) in changed {
                check(source, text, "source \(number) \(name): \(SpliceModel.escaped(source).prefix(300)) → \(SpliceModel.escaped(text).prefix(300))")
                check(text, source, "source \(number) \(name) undone: \(SpliceModel.escaped(text).prefix(300)) → \(SpliceModel.escaped(source).prefix(300))")
            }
        }
        XCTAssertGreaterThan(checked, 3000)
        XCTAssertGreaterThan(reusedRows, parsedRows, "rows the changes only moved are kept, not parsed")
    }

    func testReplacingARowShiftsTheRowsAfterIt() {
        var document = MarkdownListDocument("- [ ] One\n- Two\n\nThree")
        let edited = "- [ ] One!!\n- Two\n\nThree"
        let row = MarkdownListDocument.parseRows(in: edited as NSString, from: 0, count: 1)[0]
        document.replaceRow(at: 0, with: row, source: edited, shiftingLaterBy: 2)
        XCTAssertEqual(document.rows, MarkdownListDocument(edited).rows)
        XCTAssertEqual(document.source, edited)
    }

    func testLineIndexCaretPositionMatchesLineScanning() {
        let fragments = ["a", "word ", "\n", "\r\n", "\r", "\u{E9}", "e\u{301}", "\u{1F44D}\u{1F3FD}", "\u{1F1FA}\u{1F1F8}",
                         "\u{1F468}\u{200D}\u{1F469}", "\u{0301}", "\t", "\u{2028}", "\n\n", "x\u{0308}\u{0308}"]
        var random = SeededRandom(seed: 0x11DE7)
        for _ in 0..<400 {
            let text = (0..<random.int(0...30)).map { _ in fragments[random.int(0...(fragments.count - 1))] }.joined()
            let length = (text as NSString).length
            let starts = MacListsPresentation.lineStarts(in: text as NSString)
            for _ in 0..<12 {
                let location = random.int(0...(length + 2))
                let selection = random.chance(50) ? 0 : random.int(0...(length + 2))
                XCTAssertEqual(CaretPositionCalculator.position(in: text, location: location, length: selection, lineStarts: starts),
                               CaretPositionCalculator.lineScanningPosition(in: text, location: location, length: selection),
                               "\(text.debugDescription) @\(location)+\(selection)")
            }
        }
    }

    /// Source inequality for undo matches `String`'s canonical comparison.
    func testLineLocalInequalityMatchesStringComparison() {
        let pieces = ["a", "e", "\u{301}", "\u{E9}", "\u{1E9B}\u{323}", "\u{1E69}", "s\u{323}\u{307}", "\n", "\r", "\r\n",
                      "\u{2028}", "😀", "\u{1F1FA}", "\u{1F1F8}", "\u{200D}", " ", "\u{AC00}", "\u{1100}\u{1161}"]
        var random = SeededRandom(seed: 0xE0A1)
        for _ in 0..<4000 {
            let a = (0..<random.int(0...8)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            var b = a
            if random.chance(80) {
                let ns = a as NSString
                let start = random.int(0...ns.length), end = random.int(start...ns.length)
                b = ns.replacingCharacters(in: NSRange(location: start, length: end - start),
                                           with: (0..<random.int(0...2)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined())
            }
            XCTAssertEqual(MacEditorViewController.differ(a, b), a != b, "\(SpliceModel.escaped(a)) vs \(SpliceModel.escaped(b))")
        }
    }

    func testSourceDifferenceIsOneReplacementKeepingSurrogatePairs() {
        func check(_ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line) {
            guard let change = MacEditorViewController.listsDifference(from: old as NSString, to: new as NSString) else {
                XCTAssertEqual(old, new, file: file, line: line)
                return
            }
            XCTAssertEqual((old as NSString).replacingCharacters(in: change.range, with: change.replacement), new, file: file, line: line)
            let units = Array(old.utf16)
            if change.range.location > 0 { XCTAssertFalse(UTF16.isLeadSurrogate(units[change.range.location - 1]), file: file, line: line) }
            if NSMaxRange(change.range) < units.count { XCTAssertFalse(UTF16.isTrailSurrogate(units[NSMaxRange(change.range)]), file: file, line: line) }
        }
        check("abc", "abc")
        check("abc", "abxc")
        check("aaa", "aaaa")
        check("😀", "😃")
        check("x😀y", "x😃y")
        check("", "new")
        check("old", "")
        var random = SeededRandom(seed: 0xD1FF)
        let pieces = ["a", "b", "😀", "😃", "e\u{301}", "\n", " ", String(repeating: "z", count: 5000)]
        for _ in 0..<500 {
            let old = (0..<random.int(0...6)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            var new = old as NSString
            let length = new.length
            let start = random.int(0...length), end = random.int(start...length)
            new = new.replacingCharacters(in: NSRange(location: start, length: end - start),
                                          with: pieces[random.int(0...(pieces.count - 1))]) as NSString
            // Only whole Characters change in an editor; skip replacements inside a pair.
            if start < length, (old as NSString).rangeOfComposedCharacterSequence(at: start).location != start { continue }
            check(old, new as String)
        }
    }
}
#endif
