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
