#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// The Lists editor applies one-row changes by splicing, and every splice
/// leaves the controller exactly as a full render would: hidden storage,
/// rows, raw block, position map, list document, caret report.
@MainActor final class ListsSpliceControllerTests: XCTestCase {

    func testTypingBackspaceAndAutocorrectSpliceTheEditingRow() throws {
        let source = "# Title\n\nA **bold** paragraph with `code` and [a link](https://example.com).\nIts second line.\n\n- [ ] Task\n- Item"
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        var reports: [CaretPosition] = []
        controller.onCaretPositionChange = { reports.append($0) }
        let renders = controller.listsFullRenderCount

        controller.beginEditingListRow(1)
        try assertSpliced(controller, "begin editing")
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        for key in ["!", " ", "x", "y", ".", "é", "🌱"] {
            reports.removeAll()
            field.insertText(key, replacementRange: field.selectedRange())
            try assertSpliced(controller, "typing \(key)")
            let caret = controller.text.utf16.count - ("\nIts second line.\n\n- [ ] Task\n- Item" as NSString).length
            XCTAssertEqual(reports, [CaretPositionCalculator.position(in: controller.text, location: caret)], "one report, at the caret")
        }
        XCTAssertTrue(controller.text.contains("https://example.com).! xy.é🌱\n"))
        field.deleteBackward(nil)
        try assertSpliced(controller, "backspace")
        XCTAssertTrue(controller.text.contains("https://example.com).! xy.é\n"))
        // Autocorrect replaces a word through the same path.
        let word = (field.string as NSString).range(of: "paragraph")
        _ = field.textView(field, shouldChangeTextIn: word, replacementString: "passage")
        try assertSpliced(controller, "replacement")
        XCTAssertTrue(controller.text.contains("A **bold** passage with"))
        XCTAssertEqual(controller.listsFullRenderCount, renders, "no keystroke rendered in full")
        // Typing in a task row keeps its marker and checkbox.
        controller.beginEditingListRow(3)
        try assertSpliced(controller, "switch row")
        let task = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        task.insertText("s", replacementRange: task.selectedRange())
        try assertSpliced(controller, "task typing")
        XCTAssertTrue(controller.text.hasSuffix("- [ ] Tasks\n- Item"))
        XCTAssertEqual(controller.listsFullRenderCount, renders)
    }

    func testCompositionCommitsInTheEditingRow() throws {
        let source = "# Heading\n\n12. [ ] Task\n\n**Last** line"
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        var saved = source
        controller.onTextChange = { saved = $0 }
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        let renders = controller.listsFullRenderCount, splices = controller.listsSpliceCount
        field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
        field.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        field.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "# Heading\n\n12. [ ] Task日本\n\n**Last** line")
        XCTAssertEqual(saved, controller.text)
        XCTAssertEqual(controller.listsFullRenderCount, renders)
        XCTAssertEqual(controller.listsSpliceCount, splices + 1)
        XCTAssertNil(controller.listsSpliceMismatch())

        // Composing in the hidden source view commits the same way.
        let view = controller.listsEditor
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        view.insertText("に", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "# Heading\n\n12. [ ] Task日本に\n\n**Last** line")
        XCTAssertNil(controller.listsSpliceMismatch())
        XCTAssertEqual(controller.listsFullRenderCount, renders)
    }

    func testUndoAndRedoSpliceAndWorkAcrossModes() throws {
        let source = "First paragraph.\n\n- [ ] One\n- [x] Two\n\nLast"
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        controller.beginEditingListRow(0)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        undo.beginUndoGrouping()
        field.insertText(" More", replacementRange: field.selectedRange())
        undo.endUndoGrouping()
        let edited = controller.text
        let renders = controller.listsFullRenderCount
        undo.undo()
        XCTAssertEqual(controller.text, source)
        try assertSpliced(controller, "undo")
        undo.redo()
        XCTAssertEqual(controller.text, edited)
        try assertSpliced(controller, "redo")
        XCTAssertEqual(controller.listsFullRenderCount, renders, "undo and redo of one row splice")

        controller.selectListRow(1, renderedInsertion: nil)
        undo.beginUndoGrouping()
        controller.toggleListCheckbox(1)
        undo.endUndoGrouping()
        XCTAssertEqual(controller.text, "First paragraph. More\n\n- [x] One\n- [x] Two\n\nLast")
        try assertSpliced(controller, "toggle")
        controller.setMode(.text)
        XCTAssertEqual(controller.listsEditor.string, controller.text)
        undo.undo()
        XCTAssertEqual(controller.text, edited)
        controller.setMode(.lists)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    func testTogglingWhileEditingAnotherRowMovesTheRawRow() throws {
        let source = "Intro text\n\n- [ ] One\n- [ ] Two\n\nOutro"
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        controller.beginEditingListRow(0)
        let renders = controller.listsFullRenderCount
        controller.toggleListCheckbox(2)
        XCTAssertEqual(controller.text, "Intro text\n\n- [ ] One\n- [x] Two\n\nOutro")
        try assertSpliced(controller, "toggle another row")
        controller.toggleListCheckbox(2)
        XCTAssertEqual(controller.text, source)
        try assertSpliced(controller, "toggle back")
        XCTAssertEqual(controller.listsFullRenderCount, renders)
    }

    /// Toggling another row's checkbox while editing makes that row the raw
    /// row with the caret at its visible start, where selecting the row puts
    /// it, not at the end of the row before, whether the change splices or
    /// renders in full.
    func testTogglingWhileEditingAnotherRowPutsTheCaretInThatRow() throws {
        let source = "Intro text\n\n- [ ] **One**\n- [ ] Two `x`\n\nOutro"
        for splices in [true, false] {
            let (window, controller) = Self.editor(source)
            defer { window.close(); controller.finishEditingSession() }
            controller.listsSplicesEnabled = splices
            var reports: [CaretPosition] = []
            controller.onCaretPositionChange = { reports.append($0) }
            for (toggled, editing) in [(2, 0), (1, 2), (2, 1)] {
                controller.beginEditingListRow(editing)
                reports.removeAll()
                controller.toggleListCheckbox(toggled)
                let context = "splices \(splices), editing \(editing), toggled \(toggled)"
                try Self.assertCaretAtStart(of: toggled, in: controller, context)
                let start = MarkdownListDocument(controller.text).rows[toggled].contentRange.location
                XCTAssertEqual(reports.last, CaretPositionCalculator.position(in: controller.text, location: start), context)
                if splices { try assertSpliced(controller, context) }
            }
        }
    }

    /// ⌘⇧X while editing a task row toggles it and keeps editing that row:
    /// the caret, which the toggle puts after the checkbox, shows at the
    /// row's visible start rather than at the end of the row before.
    func testKeyboardTogglingWhileEditingKeepsTheCaretInTheRow() throws {
        let source = "Intro text\n\n- [ ] **One**\n- [x] Two `x`\n\nOutro"
        for splices in [true, false] {
            let (window, controller) = Self.editor(source)
            defer { window.close(); controller.finishEditingSession() }
            controller.listsSplicesEnabled = splices
            for row in [2, 1, 2] {
                controller.beginEditingListRow(row)
                let before = controller.text
                controller.toggleCheckboxOnCurrentLine()
                let context = "splices \(splices), row \(row)"
                XCTAssertNotEqual(controller.text, before, context)
                try Self.assertCaretAtStart(of: row, in: controller, context)
                if splices { try assertSpliced(controller, context) }
            }
        }
    }

    /// The raw quote row shows its `>` markers dimmed, as Highlight mode does,
    /// and the quote text in the quote color.
    func testRawQuoteRowDimsItsMarkers() throws {
        let source = "Intro text\n\n> > A quote\n\nOutro"
        for splices in [true, false] {
            let (window, controller) = Self.editor(source)
            defer { window.close(); controller.finishEditingSession() }
            controller.listsSplicesEnabled = splices
            controller.beginEditingListRow(1)
            if splices { try assertSpliced(controller, "begin editing") }
            let view = controller.listsEditor, row = view.listRows[1].range
            XCTAssertEqual((view.string as NSString).substring(with: row), "> > A quote")
            let style = controller.markdownTheme.style
            let dim = NSColor.labelColor.withAlphaComponent(style.blockquotePrefixDimAlpha)
            for offset in 0..<4 {
                XCTAssertEqual(view.textStorage?.attribute(.foregroundColor, at: row.location + offset, effectiveRange: nil) as? NSColor, dim,
                               "splices \(splices): marker at \(offset)")
            }
            XCTAssertEqual(view.textStorage?.attribute(.foregroundColor, at: row.location + 4, effectiveRange: nil) as? NSColor,
                           style.blockquoteColor, "splices \(splices): quote text")
        }
    }

    func testBeginFinishSwitchAndSelectWithoutFullRenders() throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        let document = MarkdownListDocument(source)
        let prose = document.rows.indices.filter { document.rows[$0].kind == .paragraph || document.rows[$0].kind == .listItem }
        let renders = controller.listsFullRenderCount
        for (step, row) in prose.prefix(12).enumerated() {
            if step % 3 == 0 {
                controller.beginEditingListRow(row)
            } else if step % 3 == 1 {
                let range = controller.listsEditor.listRows[row].range
                controller.selectListRow(row, renderedInsertion: range.location + range.length / 2)
            } else {
                controller.listsEditor.onFinishListEditing?()
                controller.selectListRow(row, renderedInsertion: nil)
                controller.selectListRow(row + 1, renderedInsertion: nil)
            }
            XCTAssertNil(controller.listsSpliceMismatch(), "step \(step)")
            XCTAssertEqual(controller.text, source)
        }
        XCTAssertEqual(controller.listsFullRenderCount, renders, "raw-row moves and selections splice")
    }

    func testStructuralEditsRenderInFull() throws {
        let (window, controller) = Self.editor("First\n\nSecond line\n\n- item")
        defer { window.close(); controller.finishEditingSession() }
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        let renders = controller.listsFullRenderCount
        field.insertText("`", replacementRange: field.selectedRange())
        XCTAssertEqual(controller.listsFullRenderCount, renders + 1)
        XCTAssertNil(controller.listsSpliceMismatch())
        field.insertText("\n", replacementRange: field.selectedRange())
        XCTAssertEqual(controller.listsFullRenderCount, renders + 2)
        XCTAssertNil(controller.listsSpliceMismatch())
        XCTAssertTrue(controller.text.hasPrefix("First\n\nSecond line`\n"))
    }

    func testWrappedRowsRemeasureAfterASplice() throws {
        let (window, controller) = Self.editor("First\n\nSecond\n\nThird")
        defer { window.close(); controller.finishEditingSession() }
        let table = controller.listsEditor.listsTable
        table.rowStyle = MacListsRowStyle(bodyLineLimit: 3)
        controller.view.layoutSubtreeIfNeeded()
        table.layoutSubtreeIfNeeded()
        let oneLine = table.rect(ofRow: 1).height
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        let renders = controller.listsFullRenderCount
        field.insertText(" " + String(repeating: "wrapping words ", count: 12), replacementRange: field.selectedRange())
        table.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.listsFullRenderCount, renders)
        XCTAssertGreaterThan(table.rect(ofRow: 1).height, oneLine)
        XCTAssertEqual(table.rect(ofRow: 2).minY, table.rect(ofRow: 1).maxY + table.intercellSpacing.height, accuracy: 0.5)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    /// Generous: a full render per action (seconds at this size in debug)
    /// would exceed it many times over.
    func testEditingSessionOnALargeDocumentIsFast() throws {
        let source = LargeMarkdownFixture.document(scale: 0.25)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        let document = MarkdownListDocument(source)
        let row = document.rows.indices.dropFirst(document.rows.count / 2).first { document.rows[$0].kind == .paragraph }!
        let renders = controller.listsFullRenderCount
        let start = ContinuousClock.now
        controller.beginEditingListRow(row)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        for _ in 0..<20 { field.insertText("k", replacementRange: field.selectedRange()) }
        controller.listsEditor.onFinishListEditing?()
        for step in 1...20 { controller.selectListRow(row + step, renderedInsertion: nil) }
        let elapsed = ContinuousClock.now - start
        XCTAssertEqual(controller.listsFullRenderCount, renders, "every action spliced")
        XCTAssertLessThan(elapsed, .seconds(4), "beginEdit + 20 keys + finishEdit + 20 selections took \(elapsed)")
        XCTAssertEqual(controller.text.utf16.count, source.utf16.count + 20)
    }

    // MARK: - Splicing changes nothing observable

    /// Two editors, one splicing and one rendering every change in full, take
    /// the same random actions; after each, everything a user or a host can
    /// observe must agree.
    func testSplicingEditorBehavesLikeFullRenders() throws {
        var random = SeededRandom(seed: 0xAB7E57)
        let exhaustive = ProcessInfo.processInfo.environment["TORREY_LISTS_ORACLE"] == "1"
        let sources = [LargeMarkdownFixture.document(scale: 0.004)]
            + ListsSpliceOracleTests.corpus.filter { !$0.isEmpty }.prefix(exhaustive ? 100 : 12)
        for (number, source) in sources.enumerated() {
            let (spliceWindow, splicing) = Self.editor(source)
            let (fullWindow, full) = Self.editor(source)
            defer { spliceWindow.close(); fullWindow.close(); splicing.finishEditingSession(); full.finishEditingSession() }
            full.listsSplicesEnabled = false
            var reports: [[CaretPosition]] = [[], []]
            var saved: [String] = ["", ""]
            for (index, controller) in [splicing, full].enumerated() {
                controller.onCaretPositionChange = { reports[index].append($0) }
                controller.onTextChange = { saved[index] = $0 }
            }
            for step in 0..<(number == 0 ? 60 : 25) * (exhaustive ? 6 : 1) {
                let action = Self.randomAction(rows: splicing.listsEditor.listRows.count, using: &random)
                for (controller, window) in [(splicing, spliceWindow), (full, fullWindow)] { Self.perform(action, on: controller, in: window) }
                let context = "source \(number) step \(step) \(action)"
                if ProcessInfo.processInfo.environment["TORREY_LISTS_AB_LOG"] == "1" {
                    print("lists splice step", context, splicing.listsSpliceCount, splicing.listsFullRenderCount, SpliceModel.escaped(splicing.text),
                          splicing.listsEditor.selectedListRow, splicing.listsEditor.listsEditing)
                }
                guard Self.assertSameState(splicing, full, context) else { return }
                XCTAssertEqual(reports[0], reports[1], context)
                XCTAssertEqual(saved[0], saved[1], context)
                reports = [[], []]
            }
            XCTAssertNil(splicing.listsSpliceMismatch(), "source \(number)")
        }
    }

    private enum Action: CustomStringConvertible {
        case begin(Int), insertAt(Int, Int), select(Int), finish, type(String), backspace, toggle(Int), undo, redo, compose(String)
        var description: String {
            switch self {
            case .begin(let row): "begin \(row)"
            case .insertAt(let row, let offset): "insert at \(row)+\(offset)"
            case .select(let row): "select \(row)"
            case .finish: "finish"
            case .type(let text): "type \(text.debugDescription)"
            case .backspace: "backspace"
            case .toggle(let row): "toggle \(row)"
            case .undo: "undo"
            case .redo: "redo"
            case .compose(let text): "compose \(text)"
            }
        }
    }

    private static func randomAction(rows: Int, using random: inout SeededRandom) -> Action {
        let row = random.int(0...max(0, rows - 1))
        let keys = ["a", "Q", "7", " ", ".", "-", "*", "_", "(", ")", "é", "🌱", "x y", "`", "[", "\n", "#", "~"]
        switch random.int(0...99) {
        case 0..<10: return .begin(row)
        case 10..<18: return .insertAt(row, random.int(0...30))
        case 18..<26: return .select(row)
        case 26..<30: return .finish
        case 30..<62: return .type(keys[random.int(0...(keys.count - 1))])
        case 62..<70: return .backspace
        case 70..<78: return .toggle(row)
        case 78..<86: return .undo
        case 86..<90: return .redo
        default: return .compose(["日本", "に", "é"][random.int(0...2)])
        }
    }

    private static func perform(_ action: Action, on controller: MacEditorViewController, in window: NSWindow) {
        let view = controller.listsEditor
        let field = window.firstResponder as? ListsInlineTextView
        switch action {
        case .begin(let row): controller.beginEditingListRow(row)
        case .insertAt(let row, let offset):
            guard view.listRows.indices.contains(row) else { return }
            let range = view.listRows[row].range
            controller.selectListRow(row, renderedInsertion: range.location + min(offset, range.length))
        case .select(let row): controller.selectListRow(row, renderedInsertion: nil)
        case .finish: view.onFinishListEditing?()
        case .type(let text):
            if let field { field.insertText(text, replacementRange: field.selectedRange()) }
        case .backspace: field?.deleteBackward(nil)
        case .toggle(let row): controller.toggleListCheckbox(row)
        case .undo: if view.undoManager?.canUndo == true { view.undoManager?.undo() }
        case .redo: if view.undoManager?.canRedo == true { view.undoManager?.redo() }
        case .compose(let text):
            guard let field else { return }
            field.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0), replacementRange: field.selectedRange())
            field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    private static func assertSameState(_ a: MacEditorViewController, _ b: MacEditorViewController, _ context: String,
                                        file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let viewA = a.listsEditor, viewB = b.listsEditor
        var differences: [String] = []
        if a.text != b.text { differences.append("text \(a.text.debugDescription) vs \(b.text.debugDescription)") }
        if let difference = Self.displayDifference(viewA.attributedString(), viewB.attributedString()) { differences.append(difference) }
        if viewA.selectedRange() != viewB.selectedRange() { differences.append("selection \(viewA.selectedRange()) vs \(viewB.selectedRange())") }
        if viewA.selectedListRow != viewB.selectedListRow || viewA.selectedListRows != viewB.selectedListRows { differences.append("selected rows") }
        if viewA.listsEditing != viewB.listsEditing || viewA.isEditable != viewB.isEditable { differences.append("editing") }
        if viewA.listRows.count != viewB.listRows.count || !zip(viewA.listRows, viewB.listRows).allSatisfy({
            $0.range == $1.range && $0.label == $1.label && $0.isChecked == $1.isChecked && $0.marker == $1.marker && $0.headingLevel == $1.headingLevel
        }) { differences.append("list rows") }
        if a.captureViewState()?.selectionLocation != b.captureViewState()?.selectionLocation { differences.append("source selection") }
        if viewA.undoManager?.canUndo != viewB.undoManager?.canUndo || viewA.undoManager?.canRedo != viewB.undoManager?.canRedo {
            differences.append("undo availability")
        }
        guard differences.isEmpty else {
            XCTFail("\(context): \(differences.joined(separator: "; "))", file: file, line: line)
            return false
        }
        return true
    }

    /// The first difference between two displays, comparing colors by their
    /// light and dark values (each editor's theme makes its own dynamic colors)
    /// and fonts by name and size (two editors that both render in full can get
    /// different instances of a CJK fallback font).
    private static func displayDifference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        guard a.string == b.string else { return "display text" }
        func same(_ x: Any?, _ y: Any?) -> Bool {
            if let x = x as? NSColor, let y = y as? NSColor {
                return [NSAppearance.Name.aqua, .darkAqua].allSatisfy { name in
                    var equal = false
                    NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                        equal = x.usingColorSpace(.sRGB) == y.usingColorSpace(.sRGB)
                    }
                    return equal
                }
            }
            if let x = x as? NSFont, let y = y as? NSFont { return x.fontName == y.fontName && x.pointSize == y.pointSize }
            return (x as? NSObject)?.isEqual(y) ?? (y == nil)
        }
        var location = 0
        while location < a.length {
            var first = NSRange(), second = NSRange()
            let x = a.attributes(at: location, effectiveRange: &first), y = b.attributes(at: location, effectiveRange: &second)
            if let key = Set(x.keys).union(y.keys).first(where: { !same(x[$0], y[$0]) }) {
                return "display \(key.rawValue) at \(location): \(String(describing: x[key])) vs \(String(describing: y[key]))"
            }
            location = min(NSMaxRange(first), NSMaxRange(second))
        }
        return nil
    }

    // MARK: - Helpers

    private func assertSpliced(_ controller: MacEditorViewController, _ context: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        if let mismatch = controller.listsSpliceMismatch() { XCTFail("\(context): \(mismatch)", file: file, line: line) }
    }

    /// Row `index` is the raw row, editing, with the caret at its visible start.
    static func assertCaretAtStart(of index: Int, in controller: MacEditorViewController, _ context: String,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let view = controller.listsEditor
        let row = MarkdownListDocument(controller.text).rows[index]
        XCTAssertTrue(view.listsEditing, "\(context): editing", file: file, line: line)
        XCTAssertEqual(view.selectedListRow, index, "\(context): selected row", file: file, line: line)
        XCTAssertEqual(view.selectedRange(), NSRange(location: view.listRows[index].range.location, length: 0),
                       "\(context): display caret", file: file, line: line)
        XCTAssertEqual(controller.captureViewState()?.selectionLocation, row.contentRange.location,
                       "\(context): source caret", file: file, line: line)
        // The raw row shows the row's Markdown as it is in the source.
        let display = (view.string as NSString).substring(with: view.listRows[index].range)
        XCTAssertEqual(display, (controller.text as NSString).substring(with: row.contentRange),
                       "\(context): raw row", file: file, line: line)
        // The inline editor edits that row, from its start.
        let field = try XCTUnwrap(view.window?.firstResponder as? ListsInlineTextView, "\(context): inline editor", file: file, line: line)
        XCTAssertEqual(field.string, display, "\(context): inline editor text", file: file, line: line)
        XCTAssertEqual(field.selectedRange(), NSRange(location: 0, length: 0), "\(context): inline editor caret", file: file, line: line)
    }

    static func editor(_ source: String) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        controller.listsEditor.listsTable.rowStyle = .standard
        controller.text = source
        controller.setMode(.lists)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }
}
#endif
