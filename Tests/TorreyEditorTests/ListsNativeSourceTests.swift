#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

/// Lists keeps its source a native Swift string from entry through every
/// change, so the sources it hands `onTextChange` compare with `==` by length
/// and bytes rather than Character by Character through the bridge (the text
/// storage's string, and every `NSString` edit of it, stays bridged).
@MainActor final class ListsNativeSourceTests: XCTestCase {

    func testResetSelectedRowsRespectsLinkAndEmbedSettings() {
        let (window, controller) = Self.editor("- [[Notes|Outline]]\n- Keep\n- ![[images/cover.png]]")
        defer { window.close(); controller.finishEditingSession() }
        controller.recognizesWikiLinks = true
        controller.recognizesObsidianEmbeds = true
        controller.setMode(.lists)
        controller.listsEditor.setListSelection(IndexSet([0, 2]), primary: 0)
        controller.resetListRow(0)
        XCTAssertEqual(controller.text, "Outline\n\n- Keep\n\ncover.png")
        XCTAssertTrue(controller.text.isContiguousUTF8)
    }

    func testEveryListsChangeHandsOnANativeSource() throws {
        let small = "Notes — “large” 🌱\n\n# Title\n\nA **bold** paragraph with `code`.\n\n- [ ] Task\n- [x] Done\n- Item\n\nLast line"
        // At least `listsProvisionalThreshold` code units: changes splice provisionally.
        let large = small + "\n\n" + LargeMarkdownFixture.document(targetLength: 110_000)
        for source in [small, large] {
            let (window, controller) = Self.editor(source)
            defer { window.close(); controller.finishEditingSession() }
            let view = controller.listsEditor
            let undo = try XCTUnwrap(view.undoManager)
            undo.groupsByEvent = false
            var handed: [String] = []
            controller.onTextChange = { handed.append($0) }
            let label = "\(source.utf16.count) units"
            // The text storage's string is bridged: without the conversion, Lists would keep it.
            XCTAssertFalse(view.string.isContiguousUTF8, "\(label): the storage string is native, so this test checks nothing")

            controller.setMode(.lists)
            controller.view.layoutSubtreeIfNeeded()
            XCTAssertTrue(controller.text.isContiguousUTF8, "\(label): entry")
            XCTAssertEqual(controller.text, source)

            func check(_ name: String, changes: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
                XCTAssertTrue(controller.text.isContiguousUTF8, "\(label): \(name) left a bridged source", file: file, line: line)
                guard changes else { return }
                guard let last = handed.last else { return XCTFail("\(label): \(name) handed on nothing", file: file, line: line) }
                XCTAssertTrue(last.isContiguousUTF8, "\(label): \(name) handed on a bridged source", file: file, line: line)
                XCTAssertTrue((last as NSString) === (controller.text as NSString), "\(label): \(name) handed on another string",
                              file: file, line: line)
                handed.removeAll()
            }
            func step(_ name: String, changes: Bool = true, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) rethrows {
                undo.beginUndoGrouping()
                try body()
                undo.endUndoGrouping()
                check(name, changes: changes, file: file, line: line)
            }
            func field() throws -> ListsInlineTextView { try XCTUnwrap(window.firstResponder as? ListsInlineTextView) }

            controller.beginEditingListRow(2)
            // Typed text arrives bridged from AppKit, as `NSString`s.
            for key in ["x", "é", "e\u{301}", "🌱", "日本"] {
                try step("typing \(key)") { let field = try field(); field.insertText(NSString(string: key), replacementRange: field.selectedRange()) }
            }
            try step("backspace") { try field().deleteBackward(nil) }
            try step("composition") {
                let field = try field()
                field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
                field.insertText("に", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            try step("composition in the hidden view") {
                view.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            view.onFinishListEditing?()
            step("toggle") { controller.toggleListCheckbox(4) }
            step("set checkbox") { controller.setListCheckbox(3, checked: true) }
            step("reset row") { controller.resetListRow(5) }
            step("set row type") { controller.setListType(2, to: .bulleted) }
            step("move row") { controller.moveListRow(1, to: 4) }
            for index in 0..<4 {
                XCTAssertTrue(undo.canUndo)
                undo.undo()
                check("undo \(index)")
            }
            undo.redo()
            check("redo")

            // Settling a provisional state, a new text, and entering from Render keep it native too.
            let settled = expectation(description: "settled")
            Task { await controller.settleListsRendering(); settled.fulfill() }
            wait(for: [settled], timeout: 30)
            check("full render", changes: false)
            controller.text = source + "\n\nMore"
            check("text setter", changes: false)
            controller.setMode(.render)
            controller.setMode(.lists)
            check("entry from Render", changes: false)
            XCTAssertEqual(controller.text, source + "\n\nMore")
        }
    }

    /// Lists does not check the hidden text view's display text (grammar
    /// results animate a proofreading shimmer over it), and leaving Lists
    /// restores the view's own grammar setting. The row field still checks
    /// its row, with the spelling setting it takes from the hidden view.
    func testListsDoesNotCheckItsHiddenDisplayText() throws {
        let (window, controller) = Self.editor("A paragraph with a speling error.\n\nAnother row.")
        defer { window.close(); controller.finishEditingSession() }
        let view = controller.listsEditor
        func checkedTypes() -> NSTextCheckingTypes {
            var types = NSTextCheckingTypes(NSTextCheckingResult.CheckingType.spelling.rawValue | NSTextCheckingResult.CheckingType.grammar.rawValue)
            _ = controller.textView(view, willCheckTextIn: NSRange(location: 0, length: 10), options: [:], types: &types)
            return types
        }
        for grammar in [true, false] {
            view.isGrammarCheckingEnabled = grammar
            XCTAssertNotEqual(checkedTypes(), 0, "Text mode checks its text")
            controller.setMode(.lists)
            XCTAssertFalse(view.isGrammarCheckingEnabled)
            XCTAssertEqual(checkedTypes(), 0, "Lists checks its rows in their own field, not the hidden display text")
            XCTAssertTrue(view.isContinuousSpellCheckingEnabled)
            controller.beginEditingListRow(0)
            XCTAssertTrue(try XCTUnwrap(window.firstResponder as? ListsInlineTextView).isContinuousSpellCheckingEnabled)
            controller.setMode(.render)
            XCTAssertEqual(view.isGrammarCheckingEnabled, grammar, "leaving Lists restores the setting")
            XCTAssertNotEqual(checkedTypes(), 0)
            controller.setMode(.text)
            XCTAssertEqual(view.isGrammarCheckingEnabled, grammar)
        }
        // A host may enable checking while Lists is showing.
        view.isGrammarCheckingEnabled = false
        controller.setMode(.lists)
        view.isGrammarCheckingEnabled = true
        controller.setMode(.text)
        XCTAssertTrue(view.isGrammarCheckingEnabled)
    }

    /// `String.replacingListsRange` gives the code units
    /// `NSString.replacingCharacters(in:with:)` gives, for native and bridged
    /// sources, ranges splitting surrogate pairs, and lone surrogates.
    func testNativeReplacementMatchesNSString() {
        func units(_ text: String) -> [unichar] {
            let ns = text as NSString
            var buffer = [unichar](repeating: 0, count: ns.length)
            ns.getCharacters(&buffer, range: NSRange(location: 0, length: ns.length))
            return buffer
        }
        func bridged(_ units: [unichar]) -> String {
            let view = NSTextView(usingTextLayoutManager: true)
            view.string = NSString(characters: units, length: units.count) as String
            return view.string
        }
        var state: UInt64 = 0x5EED
        func random(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(1, bound)))
        }
        let pieces = ["a", "\n", "é", "e\u{301}", "🌱", "日", " "]
        let lone = NSString(characters: [0xD83C], length: 1) as String
        var natives = 0
        for _ in 0..<3000 {
            var text = (0..<random(10)).map { _ in pieces[random(pieces.count)] }.joined()
            if random(2) == 0 { text = bridged(units(text)) } else { text.makeContiguousUTF8() }
            let length = (text as NSString).length
            let location = random(length + 1), count = random(length - location + 1)
            var replacement = (0..<random(3)).map { _ in pieces[random(pieces.count)] }.joined()
            switch random(6) {
            case 0: replacement = lone
            case 1: replacement = NSString(string: replacement) as String
            default: break
            }
            let range = NSRange(location: location, length: count)
            let expected = (text as NSString).replacingCharacters(in: range, with: replacement)
            let actual = text.replacingListsRange(range, with: replacement)
            XCTAssertEqual(units(actual), units(expected), "\(units(text)) \(range) \(units(replacement))")
            if text.isContiguousUTF8 && actual.isContiguousUTF8 { natives += 1 }
        }
        XCTAssertGreaterThan(natives, 1000, "the native path ran")

        // A bridged string becomes native, unless only an NSString can hold it.
        let plain = bridged(units("Notes — “large” 🌱 and more"))
        XCTAssertFalse(plain.isContiguousUTF8)
        XCTAssertTrue(plain.listsSource.isContiguousUTF8)
        XCTAssertEqual(units(plain.listsSource), units(plain))
        let split = NSString(characters: [0x61, 0xD83C, 0x62], length: 3) as String
        XCTAssertEqual(units(split.listsSource), [0x61, 0xD83C, 0x62])
    }

    func testNativeSourcesCompareFast() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TORREY_LISTS_PERF"] == "1")
        let view = NSTextView(usingTextLayoutManager: true)
        view.string = LargeMarkdownFixture.document(scale: 0.5)
        let previous = view.string.listsSource
        let middle = NSRange(location: (previous as NSString).length / 2, length: 0)
        let edited = previous.replacingListsRange(middle, with: "x")
        let toggled = previous.replacingListsRange(NSRange(location: middle.location, length: 1), with: "x")
        var fastest = Duration.seconds(1)
        for _ in 0..<3 {
            let start = ContinuousClock.now
            XCTAssertNotEqual(previous, edited)
            XCTAssertNotEqual(previous, toggled)
            fastest = min(fastest, ContinuousClock.now - start)
        }
        XCTAssertLessThan(fastest, .milliseconds(5))
    }

    /// A window-hosted editor showing `source` in Text mode.
    private static func editor(_ source: String) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        controller.listsEditor.listsTable.rowStyle = .standard
        controller.text = source
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }
}
#endif
