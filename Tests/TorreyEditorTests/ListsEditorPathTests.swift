#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// The Lists editor path stays behaviourally identical while parsing once per
/// source revision, looking rows up by binary search, and reporting the caret
/// from its own line.
@MainActor final class ListsEditorPathTests: XCTestCase {

    // MARK: - MarkdownListDocument rows

    func testRowsMatchPerLineRegexParserOnFixture() {
        // Native and NSString-backed sources, as the controller sees both.
        let native = LargeMarkdownFixture.document(scale: 0.25)
        let bridged = (native as NSString).replacingCharacters(in: NSRange(location: 0, length: 0), with: "")
        for source in [native, bridged] {
            let rows = MarkdownListDocument(source).rows
            XCTAssertGreaterThan(rows.count, 1000)
            XCTAssertEqual(rows, LegacyListsReference.rows(source))
        }
    }

    func testRowsMatchPerLineRegexParserOnRandomDocuments() {
        var random = SeededRandom(seed: 0x11575)
        for iteration in 0..<1500 {
            let source = Self.randomDocument(using: &random)
            let rows = MarkdownListDocument(source).rows
            let expected = LegacyListsReference.rows(source)
            if rows != expected {
                let first = zip(rows, expected).first { $0 != $1 }.map { "\($0) vs \($1)" } ?? "\(rows.count) vs \(expected.count) rows"
                XCTFail("rows differ for document \(iteration) \(source.debugDescription): \(first)")
                return
            }
        }
    }

    func testRowsMatchPerLineRegexParserOnEdgeCases() {
        let cases = [
            "", "\n", " \t\n", "#", "##", "#######", "# Title #", "#  ##", "##\u{0C}", "  ### Spaced ###  ",
            "Title\n===", "Title\n---", "Title\n= =", "- \n- [ ]", "- [x]", "1) [X] done", "12. item\n   more",
            "* [ ]x", "+\ttab", "-\u{00A0}nbsp", "\u{00A0}- indented", "```\ncode\n```", "````\n```\n````", "~~~ swift\n~~~",
            "```\u{301}\ntext", "> quote\n> more\nlazy", "a | b\n--|--", "---", "- - -", "***", "_ _ _", "-\u{301}--",
            "---\ntitle: x\n---\nBody", "---\ntitle: x\n...\n- a", "---\nunclosed", "e\u{301}\n\n\u{1F44D}\u{1F3FD} - x",
            "line\r\nnext\r\n\r\n- a\rb", "a\u{2028}b\u{2029}c\u{85}d", "\u{0B}- vt", "- a\u{0B}", "#\u{0B}", "0. zero",
            "1.no space", "- [ ]\u{301} accent", "\t- tabbed\n\t  continued", "  \n\t\n- after blanks",
            // `String.range(of:options:)` matches whole Characters and does not
            // anchor `$` before a final VT or FF, unlike NSRegularExpression.
            "Title\n===\u{0B}", "Title\n--\u{0C}", "\u{301}\r===\u{0B}  ", "- \u{301}x", "- [x]\u{0B}", "- [x]\u{0C} y",
            // Precomposed look-alikes never match a marker's first code unit.
            "Title\n\u{2260}\u{2260}", "\u{2260}\u{2260}\u{2260}", "\u{2460}. circled", "\u{2212} minus", "\u{FF0D} wide",
        ]
        for source in cases {
            XCTAssertEqual(MarkdownListDocument(source).rows, LegacyListsReference.rows(source), source.debugDescription)
        }
        // Lone surrogates survive in NSString-backed text.
        var units = Array("- a ".utf16) + [0xD800] + Array("\n# h".utf16) + [0xDC00]
        let lone = NSString(characters: &units, length: units.count) as String
        XCTAssertEqual(MarkdownListDocument(lone).rows, LegacyListsReference.rows(lone))
    }

    // MARK: - Binary-search lookups

    func testRowLookupMatchesLinearScan() {
        var random = SeededRandom(seed: 0xB15EC7)
        for _ in 0..<200 {
            let source = Self.randomDocument(using: &random)
            let document = MarkdownListDocument(source)
            let length = (source as NSString).length
            for location in -1...(length + 1) {
                let linear = document.rows.isEmpty ? nil : (document.rows.lastIndex { $0.range.location <= location } ?? 0)
                XCTAssertEqual(document.row(atSourceLocation: location), linear)
            }
        }
    }

    func testLastIndexAtOrBeforeMatchesLinearScanWithDuplicates() {
        var random = SeededRandom(seed: 0xD0B1E)
        for _ in 0..<500 {
            var value = random.int(0...3)
            let locations = (0..<random.int(0...12)).map { _ in
                defer { value += random.int(0...2) }
                return value
            }
            for target in -1...(value + 1) {
                XCTAssertEqual(locations.lastIndex(atOrBefore: target) { $0 }, locations.lastIndex { $0 <= target })
            }
        }
    }

    func testDisplayRowsAreSortedForBinarySearch() throws {
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = LargeMarkdownFixture.document(scale: 0.02)
        controller.setMode(.lists)
        let rows = controller.listsEditor.listRows.map(\.range.location)
        XCTAssertGreaterThan(rows.count, 100)
        XCTAssertEqual(rows, rows.sorted())
        let length = (controller.listsEditor.string as NSString).length
        for location in stride(from: -1, through: length + 1, by: 7) {
            XCTAssertEqual(rows.lastIndex(atOrBefore: location) { $0 }, rows.lastIndex { $0 <= location })
        }
    }

    // MARK: - Memoised list document

    func testListDocumentIsReusedUntilTheSourceChanges() throws {
        let source = "# Title\n\n- one\n- two\n\nParagraph"
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = source
        controller.setMode(.lists)

        let first = controller.listDocument(for: controller.text)
        XCTAssertEqual(first.rows, MarkdownListDocument(source).rows)
        // An equal string with separate storage is answered from the cache.
        let copy = String(decoding: Array(controller.text.utf8), as: UTF8.self)
        XCTAssertFalse((copy as NSString) === (first.source as NSString))
        XCTAssertTrue((controller.listDocument(for: copy).source as NSString) === (first.source as NSString))

        // An edit through the inline row editor.
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        field.insertText("!", replacementRange: field.selectedRange())
        let edited = controller.text
        XCTAssertNotEqual(edited, source)
        Self.assertFresh(controller.listDocument(for: edited), for: edited)

        // Undo restores the earlier source through `applyListsSource`.
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        undo.undo()
        XCTAssertEqual(controller.text, source)
        Self.assertFresh(controller.listDocument(for: controller.text), for: source)
        undo.redo()
        XCTAssertEqual(controller.text, edited)
        Self.assertFresh(controller.listDocument(for: controller.text), for: edited)

        // The `text` setter swaps documents.
        let other = "- a\n- b\n- c"
        controller.text = other
        Self.assertFresh(controller.listDocument(for: controller.text), for: other)
        XCTAssertEqual(controller.listsEditor.listRows.count, 3)
    }

    func testListDocumentCacheDistinguishesCanonicallyEquivalentText() {
        let controller = MacEditorViewController()
        defer { controller.finishEditingSession() }
        let composed = "\u{E9}\n\n- a", decomposed = "e\u{301}\n\n- a"
        XCTAssertEqual(composed, decomposed) // String equality is canonical...
        _ = controller.listDocument(for: composed)
        let document = controller.listDocument(for: decomposed)
        // ...but row ranges are UTF-16 offsets, so the cache must not match.
        XCTAssertEqual(document.rows, MarkdownListDocument(decomposed).rows)
        XCTAssertEqual(document.rows.last?.range.location, 4)
    }

    private static func assertFresh(_ document: MarkdownListDocument, for source: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue((document.source as NSString).isEqual(to: source), file: file, line: line)
        XCTAssertEqual(document.rows, MarkdownListDocument(source).rows, file: file, line: line)
    }

    // MARK: - Caret position

    func testLineScanningCaretPositionMatchesCharacterWalk() {
        let fragments = ["a", "word ", "\n", "\r\n", "\r", "\u{E9}", "e\u{301}", "\u{1F44D}\u{1F3FD}", "\u{1F1FA}\u{1F1F8}",
                         "\u{1F468}\u{200D}\u{1F469}", "\u{0301}", "\t", "\u{2028}", "\n\n", "x\u{0308}\u{0308}"]
        var random = SeededRandom(seed: 0xCA7E7)
        for _ in 0..<400 {
            let text = (0..<random.int(0...30)).map { _ in fragments[random.int(0...(fragments.count - 1))] }.joined()
            let length = (text as NSString).length
            for _ in 0..<12 {
                let location = random.int(0...(length + 2))
                let selection = random.chance(50) ? 0 : random.int(0...(length + 2))
                XCTAssertEqual(CaretPositionCalculator.lineScanningPosition(in: text, location: location, length: selection),
                               CaretPositionCalculator.position(in: text, location: location, length: selection),
                               "\(text.debugDescription) @\(location)+\(selection)")
            }
        }
    }

    func testCaretPositionReportsSourceLineAndColumnInLists() throws {
        let source = "# Title\n\n- one\n- tw\u{E9}\n\nParagraph"
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        var reports: [CaretPosition] = []
        controller.onCaretPositionChange = { reports.append($0) }
        controller.text = source
        controller.setMode(.lists)
        reports.removeAll()
        controller.beginEditingListRow(2)
        XCTAssertEqual(reports.last, CaretPosition(line: 4, column: 6, selectedCount: nil))
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        reports.removeAll()
        field.insertText("!", replacementRange: field.selectedRange())
        // One report per keystroke batch, at the edited source position.
        XCTAssertEqual(reports, [CaretPosition(line: 4, column: 7, selectedCount: nil)])
    }

    // MARK: - New documents

    /// `focusNewDocument(caretAt:mode:)` in Lists leaves the caret's row
    /// editing with the insertion point at the caret, so typing completes it.
    func testNewDocumentInListsEditsTheCaretRow() async throws {
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = "# "
        controller.focusNewDocument(caretAt: 2, mode: .lists)
        let field = try await Self.inlineEditor(in: window)
        field.insertText("Hello", replacementRange: field.selectedRange())
        XCTAssertEqual(controller.text, "# Hello")
    }

    /// The host may apply the mode before the request, after it, or pass
    /// through its placeholder mode first: the row ends up editing each time,
    /// and a redundant `setMode(.lists)` leaves it so.
    func testNewDocumentListsEditingIsOrderIndependent() async throws {
        for order in ["modeFirst", "modeAfter", "placeholderThenMode"] {
            let (window, controller) = Self.editor()
            defer { window.close(); controller.finishEditingSession() }
            controller.text = "# "
            if order == "modeFirst" { controller.setMode(.lists) }
            controller.focusNewDocument(caretAt: 2, mode: .lists)
            if order == "modeAfter" { controller.setMode(.lists) }
            if order == "placeholderThenMode" {
                _ = try await Self.inlineEditor(in: window)
                controller.setMode(.text)
                controller.setMode(.lists)
            }
            _ = try await Self.inlineEditor(in: window)
            controller.setMode(.lists)
            let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView, order)
            field.insertText("Hello", replacementRange: field.selectedRange())
            XCTAssertEqual(controller.text, "# Hello", order)
        }
    }

    /// The host may ask before it hands over the new document's text, in the
    /// same update: the request applies to the text in place when it runs.
    func testNewDocumentListsEditingFollowsTextSetAfterTheRequest() async throws {
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.focusNewDocument(caretAt: 2, mode: .lists)
        controller.text = "# "
        let field = try await Self.inlineEditor(in: window)
        field.insertText("Hello", replacementRange: field.selectedRange())
        XCTAssertEqual(controller.text, "# Hello")
    }

    /// Once the user has edited, returning to Lists is ordinary again.
    func testNewDocumentListsEditingEndsWithTheFirstEdit() async throws {
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = "# "
        controller.focusNewDocument(caretAt: 2, mode: .lists)
        let field = try await Self.inlineEditor(in: window)
        field.insertText("Hi", replacementRange: field.selectedRange())
        controller.setMode(.text)
        controller.setMode(.lists)
        XCTAssertFalse(window.firstResponder is ListsInlineTextView)
        XCTAssertFalse(controller.listsEditor.listsEditing)
    }

    /// Other modes only place the caret, as `restoreViewState` does, and a
    /// later switch to Lists is ordinary.
    func testNewDocumentInTextModePlacesTheCaretOnly() async throws {
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = "# "
        controller.focusNewDocument(caretAt: 2, mode: .text)
        try await Self.waitUntil { window.firstResponder === controller.listsEditor }
        XCTAssertEqual(controller.listsEditor.selectedRange(), NSRange(location: 2, length: 0))
        controller.setMode(.lists)
        XCTAssertFalse(controller.listsEditor.listsEditing)
        XCTAssertFalse(window.firstResponder is ListsInlineTextView)
    }

    private static func inlineEditor(in window: NSWindow) async throws -> ListsInlineTextView {
        try await waitUntil { window.firstResponder is ListsInlineTextView }
        return try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out")
    }

    // MARK: - Compact rendering

    func testCompactMatchesPerCharacterImplementation() {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 16
        renderer.fontFamily = .vulfMonoCode
        var random = SeededRandom(seed: 0xC0A1)
        var sources = [LargeMarkdownFixture.document(scale: 0.02), "Tabs\there\n\n```\na\tb\nc\r\nd\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |"]
        sources += (0..<60).map { _ in Self.randomDocument(using: &random) }
        for flow in [true, false] {
            renderer.flowParagraphs = flow
            for source in sources {
                let document = MarkdownListDocument(source)
                let rendered = renderer.render(source)
                let compact = MacListsRenderer.compact(rendered, document: document, fontSize: 15, fontFamily: .vulfMonoCode)
                let expected = LegacyListsReference.compact(rendered, document: document, fontSize: 15, fontFamily: .vulfMonoCode)
                XCTAssertTrue(compact.attributedString.isEqual(to: expected.attributedString), source.debugDescription)
                let length = (source as NSString).length
                for location in stride(from: 0, through: length, by: max(1, length / 200)) {
                    XCTAssertEqual(compact.positionMap.renderedPosition(fromSource: location),
                                   expected.positionMap.renderedPosition(fromSource: location))
                }
            }
        }
    }

    // MARK: - Lists mode bridge

    func testListsBridgeKeepsCompactStorageWithoutLayingOutItsDocument() throws {
        let source = LargeMarkdownFixture.document(scale: 0.02)
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = source
        controller.setMode(.lists)
        let bridge = controller.listsEditor
        XCTAssertNil(bridge.enclosingScrollView?.documentView.flatMap { bridge.isDescendant(of: $0) ? $0 : nil })
        // Rows still read their display text from the bridge's storage.
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 16; renderer.fontFamily = .vulfMonoCode; renderer.lineSpacing = 4
        renderer.laysOutTableGrids = false  // as the editor's renderer in Lists mode
        let expected = MacListsRenderer.compact(renderer.render(source), document: MarkdownListDocument(source),
                                                fontSize: 16, fontFamily: .vulfMonoCode)
        XCTAssertEqual(bridge.string, expected.attributedString.string)
        // Leaving Lists restores the source and the scrolled text view.
        controller.setMode(.text)
        XCTAssertEqual(bridge.string, source)
        XCTAssertTrue(bridge.enclosingScrollView?.documentView === bridge)
    }

    // MARK: - Time bounds (debug)

    /// Generous bounds that a return to per-line regex compilation or
    /// Character walks from the document start would exceed.
    func testListsParsingAndCaretStayFastOnLargeDocuments() {
        let source = LargeMarkdownFixture.document(scale: 0.5)
        let parse = Self.seconds { _ = MarkdownListDocument(source) }
        XCTAssertLessThan(parse, 5, "MarkdownListDocument took \(parse) s for \(source.utf16.count) code units")
        let length = (source as NSString).length
        let caret = Self.seconds {
            for _ in 0..<10 { _ = CaretPositionCalculator.lineScanningPosition(in: source, location: length - 1, length: 0) }
        }
        XCTAssertLessThan(caret, 2, "10 caret reports took \(caret) s")
    }

    // MARK: - Helpers

    private static func editor() -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.listsEditor.listsTable.rowStyle = .standard
        return (window, controller)
    }

    private static func seconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// Lines assembled from fragments that exercise every row-kind rule.
    private static func randomDocument(using random: inout SeededRandom) -> String {
        let starts = ["", " ", "  ", "    ", "\t", "\u{00A0}", "\u{2003}", "#", "##", "###### ", "####### ", "# ", "- ", "* ", "+ ",
                      "1. ", "23) ", "4.", "- [ ] ", "- [x] ", "* [X]", "1. [ ]", "> ", ">", "```", "~~~", "````", "---", "***",
                      "___", "- - -", "===", "--", "=", "|", "...", "\u{301}", "e\u{301}", "\u{1F44D}\u{1F3FD}", "\u{0B}", "\u{0C}"]
        let middles = ["word", " ", "  ", "\t", "#", " ##", "|", "x", "[ ]", "[x]", "**b**", "`c`", "\u{E9}", "\u{1F1FA}\u{1F1F8}",
                       "-", "*", "_", "=", "`", "~", ">", "1.", "\u{301}", "\u{0B}", "\u{0C}", "\u{85}", " #"]
        let breaks = ["\n", "\n", "\n", "\n\n", "\n\n", "\r\n", "\r", "\u{2028}", "\u{2029}", "\u{85}"]
        var text = random.chance(10) ? "---\ntitle: t\n" + (random.chance(50) ? "---\n" : "...\n") : ""
        for line in 0..<random.int(0...25) {
            if line > 0 { text += breaks[random.int(0...(breaks.count - 1))] }
            text += starts[random.int(0...(starts.count - 1))]
            for _ in 0..<random.int(0...4) { text += middles[random.int(0...(middles.count - 1))] }
        }
        return text
    }
}

/// SplitMix64, so randomised cases are reproducible.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func chance(_ percent: Int) -> Bool { int(0...99) < percent }
}
#endif
