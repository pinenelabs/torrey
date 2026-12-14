#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Undo history holds edits (`SourceUndoStep`), not whole sources. Undo and
/// redo must restore exactly what the legacy whole-source history restores.
final class SourceUndoStepTests: XCTestCase {
    func testFortyKeystrokesKeepOnlyChangedTextOnTwoMegabytes() throws {
        let original = String(repeating: "a", count: 2_000_000)
        var text = original
        var history: [SourceUndoStep] = []
        for index in 0..<40 {
            let next = text.replacingUTF16Range(NSRange(location: 1_000_000 + index, length: 0), with: "x")
            history.append(try XCTUnwrap(SourceUndoStep(reverting: text, to: next)))
            text = next
        }
        let payload = history.flatMap(\.patches).reduce(0) { $0 + $1.expected.utf8.count + $1.restored.utf8.count }
        XCTAssertEqual(payload, 40)
        for step in history.reversed() { text = try XCTUnwrap(step.restoring(text)) }
        XCTAssertTrue(MarkdownEditing.sameText(text, original))
    }

    func testTrimsToTheCodeUnitsThatDiffer() throws {
        let step = try XCTUnwrap(SourceUndoStep(reverting: (NSRange(location: 2, length: 3), "abd"), in: "--abc--"))
        // An insertion into repeated text lands where comparing whole sources puts it.
        XCTAssertEqual(SourceUndoStep(reverting: (NSRange(location: 1, length: 0), "x"), in: "axxb")?.location, 3)
        XCTAssertEqual(step.location, 4)
        XCTAssertEqual(step.expected, "d")
        XCTAssertEqual(step.restored, "c")
        XCTAssertEqual(step.length, 7)
        XCTAssertEqual(step.restoring("--abd--"), "--abc--")
        XCTAssertEqual(step.inverse.restoring("--abc--"), "--abd--")
    }

    func testKeepsSurrogatePairsWhole() throws {
        let step = try XCTUnwrap(SourceUndoStep(reverting: (NSRange(location: 1, length: 2), "😁"), in: "a😀b"))
        XCTAssertEqual(step.location, 1)
        XCTAssertEqual(step.expected, "😁")
        XCTAssertEqual(step.restored, "😀")
        XCTAssertEqual(step.restoring("a😁b"), "a😀b")
    }

    func testNormalizationChangesRoundTripExactCodeUnits() throws {
        let previous = "xe\u{301}y\nz", current = "x\u{E9}y\nz"
        let local = try XCTUnwrap(SourceUndoStep(reverting: (NSRange(location: 1, length: 2), "\u{E9}"), in: previous))
        let whole = try XCTUnwrap(SourceUndoStep(reverting: previous, to: current))
        XCTAssertEqual(local, whole)
        XCTAssertEqual(Array(try XCTUnwrap(local.restoring(current)).utf16), Array(previous.utf16))
        XCTAssertEqual(Array(try XCTUnwrap(local.inverse.restoring(previous)).utf16), Array(current.utf16))
        XCTAssertNil(SourceUndoStep(reverting: (NSRange(location: 1, length: 1), "b"), in: "abc"))
        // A combining mark typed after a letter changes that Character.
        XCTAssertNotNil(SourceUndoStep(reverting: (NSRange(location: 1, length: 0), "\u{301}"), in: "e\n"))
    }

    func testAppliesOnlyToTheSourceItWasMadeFor() throws {
        let step = try XCTUnwrap(SourceUndoStep(reverting: "Hello world", to: "Hello, world"))
        XCTAssertTrue(step.applies(to: "Hello, world"))
        XCTAssertNil(step.restoring("Hello; world"), "the text at the step's range differs")
        XCTAssertNil(step.restoring("Hello, world!"), "the length differs")
        XCTAssertNil(step.restoring("Hello,"))
    }

    func testMultiPatchStepRoundTripsCompactlyAndRejectsMismatches() throws {
        let filler = String(repeating: "x", count: 20_000)
        let previous = "foo " + filler + " foo " + filler + " foo"
        let ns = previous as NSString
        let m0 = ns.range(of: "foo")
        let m1 = ns.range(of: "foo", range: NSRange(location: NSMaxRange(m0), length: ns.length - NSMaxRange(m0)))
        let m2 = ns.range(of: "foo", range: NSRange(location: NSMaxRange(m1), length: ns.length - NSMaxRange(m1)))
        let edits = [m0, m1, m2].map { ($0, "foobar") }
        let current = "foobar " + filler + " foobar " + filler + " foobar"

        let step = try XCTUnwrap(SourceUndoStep(reverting: edits, in: previous))
        XCTAssertFalse(step.isSinglePatch)
        XCTAssertNil(step.edit)
        XCTAssertEqual(step.patches.count, 3)
        // Compact: retains only the changed spans ("bar" vs ""), never the 40K filler between them.
        let retainedBytes = step.patches.reduce(0) { $0 + $1.expected.utf8.count + $1.restored.utf8.count }
        XCTAssertLessThan(retainedBytes, 64)

        XCTAssertTrue(step.applies(to: current))
        XCTAssertEqual(step.restoring(current), previous)
        XCTAssertEqual(step.inverse.restoring(previous), current)
        XCTAssertEqual(step.inverse.inverse, step)

        // Modifying one patched span causes applies(to:) to reject cleanly.
        let corrupted = "foobaz " + filler + " foobar " + filler + " foobar"
        XCTAssertFalse(step.applies(to: corrupted))
        XCTAssertNil(step.restoring(corrupted))
    }

    /// Random edits over text with combining marks, emoji and line breaks:
    /// a step exists exactly when the code units differ, and it
    /// and its inverse restore each source code unit for code unit.
    func testAgreesWithCodeUnitsAndRoundTrips() {
        var random = UndoTestRandom(seed: 0x5EED)
        let alphabet = ["a", "b", "e", "\u{301}", "\u{E9}", "\n", " ", "😀", "😁", "\u{FE0E}", "#", "*"]
        func text(_ count: Int) -> String { (0..<count).map { _ in alphabet[random.next(alphabet.count)] }.joined() }
        for _ in 0..<4000 {
            let previous = text(random.next(12))
            let length = (previous as NSString).length
            let start = random.next(length + 1)
            var range = NSRange(location: start, length: random.next(length - start + 1))
            // NSString's edit, which may split a surrogate pair, as the editor's can.
            let replacement = text(random.next(4))
            let current = (previous as NSString).replacingCharacters(in: range, with: replacement)
            let step = SourceUndoStep(reverting: (range, replacement), in: previous)
            let whole = SourceUndoStep(reverting: previous, to: current)
            XCTAssertEqual(step != nil, !(previous as NSString).isEqual(to: current), "\(previous.debugDescription) → \(current.debugDescription)")
            XCTAssertEqual(whole != nil, step != nil, "\(previous.debugDescription) → \(current.debugDescription)")
            if let step, let whole {
                XCTAssertTrue(step.location == whole.location && (step.expected as NSString).isEqual(to: whole.expected)
                              && (step.restored as NSString).isEqual(to: whole.restored) && step.length == whole.length,
                              "the edit's step is the whole sources' one: \(previous.debugDescription) → \(current.debugDescription)")
            }
            for step in [step, whole].compactMap({ $0 }) {
                XCTAssertEqual(step.length, (current as NSString).length)
                XCTAssertTrue((step.restoring(current) as NSString?)?.isEqual(to: previous) ?? false,
                              "undo of \(previous.debugDescription) → \(current.debugDescription)")
                XCTAssertTrue((step.inverse.restoring(previous) as NSString?)?.isEqual(to: current) ?? false,
                              "redo of \(previous.debugDescription) → \(current.debugDescription)")
            }
            range.length = 0
        }
    }
}

struct UndoTestRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next(_ bound: Int) -> Int {
        guard bound > 1 else { return 0 }
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }
}

@MainActor final class SourceUndoControllerTests: XCTestCase {
    /// Normalization is visually unchanged but moves UTF-16 offsets. Its undo
    /// must restore those offsets before an earlier edit can be undone.
    func testNormalizationPreservesEarlierUndoAndRedo() throws {
        for mode in [EditorMode.text, .highlight, .render, .lists] {
            for composition in [false, true] {
                let original = "e\u{301}\n\nTail"
                let (window, controller) = Self.editor(original, mode: mode)
                defer { controller.finishEditingSession(); window.close() }
                let undo = try XCTUnwrap(controller.listsEditor.undoManager)
                let view: NSTextView
                if mode == .lists {
                    controller.beginEditingListRow(0)
                    view = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                    view.setSelectedRange(NSRange(location: 2, length: 0))
                } else {
                    controller.goToSourceLocation(2)
                    view = controller.listsEditor
                }
                view.insertText("x", replacementRange: view.selectedRange())
                RunLoop.main.run(until: Date())
                let typed = "e\u{301}x\n\nTail"
                if mode != .lists { controller.goToSourceLocation(0) }
                view.setSelectedRange(NSRange(location: 0, length: 2))
                if composition {
                    view.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                    view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
                } else {
                    view.insertText("é", replacementRange: view.selectedRange())
                }
                RunLoop.main.run(until: Date())
                let normalized = "éx\n\nTail"
                let context = "\(mode), composition=\(composition)"
                XCTAssertEqual(Array(controller.text.utf16), Array(normalized.utf16), context)
                for expected in [typed, original] {
                    XCTAssertTrue(undo.canUndo, context)
                    undo.undo()
                    RunLoop.main.run(until: Date())
                    XCTAssertEqual(Array(controller.text.utf16), Array(expected.utf16), context)
                }
                for expected in [typed, normalized] {
                    XCTAssertTrue(undo.canRedo, context)
                    undo.redo()
                    RunLoop.main.run(until: Date())
                    XCTAssertEqual(Array(controller.text.utf16), Array(expected.utf16), context)
                }
            }
        }
    }

    private static let source = """
        # Title

        Some prose here.

        - item one
        - [ ] task item

        Last line.

        """

    private enum Edit: CaseIterable {
        case typing, listReturn, backspace, paste, bold, checkbox, composition
    }

    private func location(of needle: String, end: Bool = false) -> Int {
        let range = (Self.source as NSString).range(of: needle)
        return end ? NSMaxRange(range) : range.location
    }

    /// Prepares `controller` for `edit` (the caret or selection it needs).
    private func prepare(_ edit: Edit, on controller: MacEditorViewController) {
        switch edit {
        case .typing, .backspace, .composition: controller.goToSourceLocation(location(of: "here.", end: true))
        case .listReturn: controller.goToSourceLocation(location(of: "item one", end: true))
        case .checkbox: controller.goToSourceLocation(location(of: "task item", end: true))
        case .paste, .bold:
            // Select "prose" where the view shows it (Render shows rendered text).
            controller.goToSourceLocation(location(of: "prose"))
            let view = controller.listsEditor
            let shown = (view.string as NSString).range(of: "prose")
            view.setSelectedRange(shown)
        }
    }

    private func perform(_ edit: Edit, on controller: MacEditorViewController) {
        let view = controller.listsEditor
        switch edit {
        case .typing: view.insertText("x", replacementRange: view.selectedRange())
        case .listReturn: view.insertNewline(nil)
        case .backspace: view.deleteBackward(nil)
        case .paste:
            let board = NSPasteboard(name: NSPasteboard.Name("torrey-undo-test-\(ProcessInfo.processInfo.processIdentifier)"))
            board.clearContents()
            board.setString("pasted words", forType: .string)
            XCTAssertTrue(view.readSelection(from: board, type: .string))
            board.releaseGlobally()
        case .bold: controller.toggleMarkdownWrapper("**")
        case .checkbox: controller.toggleCheckboxOnCurrentLine()
        case .composition:
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            view.insertText("に", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// Each edit, undone and redone in Text, Highlight and Render: the exact
    /// source back each time, the selection and undo state the legacy
    /// whole-source history gives, and redo restoring the edit's selection.
    func testRoundTripsRestoreSourceAndSelection() {
        for mode in [EditorMode.text, .highlight, .render] {
            for edit in Edit.allCases {
                let pair = LegacyEditorPair(Self.source, mode: mode)
                defer { pair.close() }
                let context = "\(mode) \(edit)"
                for controller in [pair.current, pair.legacy] { prepare(edit, on: controller) }
                pair.settle()
                let view = pair.current.listsEditor
                let before = pair.current.text, selectionBefore = view.selectedRange()
                for controller in [pair.current, pair.legacy] { perform(edit, on: controller) }
                pair.settle()
                let after = pair.current.text, selectionAfter = view.selectedRange()
                XCTAssertFalse((after as NSString).isEqual(to: before), "\(context): the edit changed nothing")
                pair.assertSame("\(context): after the edit")
                XCTAssertTrue(view.undoManager?.canUndo ?? false, context)

                pair.perform(.undo)
                XCTAssertTrue((pair.current.text as NSString).isEqual(to: before), "\(context): undo restores the source")
                if edit == .typing || edit == .composition || edit == .listReturn {
                    XCTAssertEqual(view.selectedRange(), selectionBefore, "\(context): undo restores the caret")
                }
                pair.assertSame("\(context): after undo")

                pair.perform(.redo)
                XCTAssertTrue((pair.current.text as NSString).isEqual(to: after), "\(context): redo restores the edit")
                XCTAssertEqual(view.selectedRange(), selectionAfter, "\(context): redo restores the edit's selection")
                pair.assertSame("\(context): after redo")

                // And once more, so a redo's own undo applies too.
                pair.perform(.undo)
                XCTAssertTrue((pair.current.text as NSString).isEqual(to: before), "\(context): second undo")
                pair.assertSame("\(context): after the second undo")
            }
        }
    }

    /// Undo across mode switches and through several steps keeps matching
    /// the legacy history, including action names.
    func testUndoAcrossModeSwitchesMatchesLegacy() {
        let pair = LegacyEditorPair(Self.source, mode: .text)
        defer { pair.close() }
        let steps: [LegacyEditorPair.Action] = [
            .caret(location(of: "here.", end: true)), .type("a"), .mode(.highlight), .type("b"), .returnKey,
            .mode(.render), .type("c"), .checkbox, .mode(.text), .bold, .undo, .undo, .mode(.highlight), .undo,
            .undo, .redo, .mode(.render), .redo, .redo, .undo, .mode(.text), .undo, .undo, .undo, .undo, .redo,
        ]
        for (index, step) in steps.enumerated() {
            pair.perform(step)
            pair.assertSame("step \(index) \(step)")
        }
    }

    /// `controller.text = <another document>` makes earlier history unusable.
    func testStepsDoNotApplyAfterANewDocument() {
        for mode in [EditorMode.text, .highlight, .render] {
            let (window, controller) = Self.editor(Self.source, mode: mode)
            defer { window.close(); controller.finishEditingSession() }
            let view = controller.listsEditor
            controller.goToSourceLocation(location(of: "here.", end: true))
            view.insertText("x", replacementRange: view.selectedRange())
            RunLoop.main.run(until: Date())
            let undo = view.undoManager
            let revision = controller.sourceRevision
            // Same length as the edited source, so only the revision tells them apart.
            let other = String(repeating: "z", count: controller.text.utf16.count)
            controller.text = other
            XCTAssertNotEqual(controller.sourceRevision, revision, "\(mode)")
            undo?.undo()
            undo?.undo()
            XCTAssertEqual(controller.text, other, "\(mode): an old step replaced the new document")
        }
    }

    /// An edit made outside undo history (a native text view edit that
    /// bypasses the controller's interception, as Replace All can) stops
    /// earlier steps from applying, as the legacy history does.
    func testStepsDoNotApplyAfterAnEditOutsideHistory() {
        for mode in [EditorMode.text, .highlight] {
            for sameLength in [true, false] {
                let pair = LegacyEditorPair(Self.source, mode: mode)
                defer { pair.close() }
                let context = "\(mode) sameLength=\(sameLength)"
                pair.perform(.caret(location(of: "here.", end: true)))
                pair.perform(.type("x"))
                for controller in [pair.current, pair.legacy] {
                    let view = controller.listsEditor
                    let storage = view.textStorage!
                    let target = (storage.string as NSString).range(of: "Title")
                    storage.replaceCharacters(in: target, with: sameLength ? "Tiile" : "Heading")
                    view.didChangeText()
                }
                pair.settle()
                let edited = pair.current.text
                pair.perform(.undo)
                XCTAssertTrue((pair.current.text as NSString).isEqual(to: edited), "\(context): an old step applied")
                pair.assertSame(context)
            }
        }
        // A storage edit no one is told about still fails the step's own check
        // when it changes the source's length.
        let (window, controller) = Self.editor(Self.source, mode: .highlight)
        defer { window.close(); controller.finishEditingSession() }
        let view = controller.listsEditor
        controller.goToSourceLocation(location(of: "here.", end: true))
        view.insertText("x", replacementRange: view.selectedRange())
        RunLoop.main.run(until: Date())
        view.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 1), with: "##")
        let edited = controller.text
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, edited)
    }

    /// 200 edits (typing, Return, Backspace, a composed character) at moving
    /// positions in a 100K document, then 200 undos and 200 redos, each
    /// restoring the exact source it should.
    func testTwoHundredUndosAndRedosOnALargeDocument() {
        let source = LargeMarkdownFixture.document(scale: 0.06)
        XCTAssertGreaterThan(source.utf16.count, 100_000)
        for mode in [EditorMode.text, .highlight, .render] {
            let (window, controller) = Self.editor(source, mode: mode)
            defer { window.close(); controller.finishEditingSession() }
            let view = controller.listsEditor
            var random = UndoTestRandom(seed: 200)
            var history: [String] = [controller.text]
            for index in 0..<200 {
                if index.isMultiple(of: 10) {
                    controller.goToSourceLocation(random.next(controller.text.utf16.count))
                }
                switch index % 4 {
                case 0, 1: view.insertText(index % 8 == 1 ? "é" : "x", replacementRange: view.selectedRange())
                case 2: view.insertNewline(nil)
                default: view.deleteBackward(nil)
                }
                // A run-loop pass ends the event's undo group.
                RunLoop.main.run(until: Date())
                if !(controller.text as NSString).isEqual(to: history[history.count - 1]) { history.append(controller.text) }
            }
            XCTAssertGreaterThan(history.count, 150, "\(mode): most edits changed the source")
            let undo = view.undoManager!
            for index in stride(from: history.count - 2, through: 0, by: -1) {
                undo.undo()
                RunLoop.main.run(until: Date())
                guard (controller.text as NSString).isEqual(to: history[index]) else {
                    return XCTFail("\(mode): undo to step \(index) gave a different source")
                }
            }
            XCTAssertFalse(undo.canUndo, "\(mode)")
            for index in 1..<history.count {
                undo.redo()
                RunLoop.main.run(until: Date())
                guard (controller.text as NSString).isEqual(to: history[index]) else {
                    return XCTFail("\(mode): redo to step \(index) gave a different source")
                }
            }
            XCTAssertFalse(undo.canRedo, "\(mode)")
        }
    }

    /// Lists history holds steps too; the editor rendering every change in
    /// full keeps whole-source history. Row edits, a checkbox toggle, a row
    /// move and a composition, then undo and redo, agree on everything.
    func testListsUndoMatchesWholeSourceHistory() {
        let source = "- one\n- [ ] two\n- three\n\nParagraph.\n"
        var editors: [(NSWindow, MacEditorViewController)] = []
        for full in [false, true] {
            let made = Self.editor(source, mode: .lists)
            if full { made.1.listsSplicesEnabled = false }
            editors.append(made)
        }
        defer { for (window, controller) in editors { window.close(); controller.finishEditingSession() } }
        enum Step { case begin(Int), type(String), backspace, compose(String), toggle(Int), move(Int, Int), undo, redo }
        let steps: [Step] = [.begin(0), .type("a"), .type("b"), .backspace, .compose("に"), .toggle(1), .move(2, 0),
                             .begin(3), .type("z"), .undo, .undo, .undo, .redo, .undo, .undo, .undo, .undo, .redo, .redo,
                             .redo, .redo, .redo, .undo]
        var sources: [String] = []
        for (index, step) in steps.enumerated() {
            for (window, controller) in editors {
                let view = controller.listsEditor
                let field = window.firstResponder as? ListsInlineTextView
                switch step {
                case .begin(let row): controller.beginEditingListRow(row)
                case .type(let text): field?.insertText(text, replacementRange: field?.selectedRange() ?? NSRange())
                case .backspace: field?.deleteBackward(nil)
                case .compose(let text):
                    field?.setMarkedText(text, selectedRange: NSRange(location: 1, length: 0), replacementRange: field?.selectedRange() ?? NSRange())
                    field?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                case .toggle(let row): controller.toggleListCheckbox(row)
                case .move(let row, let destination): controller.moveListRow(row, to: destination)
                case .undo: if view.undoManager?.canUndo == true { view.undoManager?.undo() }
                case .redo: if view.undoManager?.canRedo == true { view.undoManager?.redo() }
                }
                RunLoop.main.run(until: Date())
            }
            let (a, b) = (editors[0].1, editors[1].1)
            let context = "step \(index) \(step)"
            XCTAssertTrue((a.text as NSString).isEqual(to: b.text), "\(context): \(a.text.debugDescription) vs \(b.text.debugDescription)")
            XCTAssertEqual(a.listsEditor.selectedRange(), b.listsEditor.selectedRange(), context)
            XCTAssertEqual(a.listsEditor.selectedListRows, b.listsEditor.selectedListRows, context)
            XCTAssertEqual(a.listsEditor.listsEditing, b.listsEditor.listsEditing, context)
            XCTAssertEqual(a.listsEditor.undoManager?.canUndo, b.listsEditor.undoManager?.canUndo, context)
            XCTAssertEqual(a.listsEditor.undoManager?.canRedo, b.listsEditor.undoManager?.canRedo, context)
            XCTAssertEqual(a.listsEditor.undoManager?.undoActionName, b.listsEditor.undoManager?.undoActionName, context)
            sources.append(a.text)
        }
        XCTAssertGreaterThan(Set(sources).count, 5, "the steps changed the source")
    }

    private static func editor(_ source: String, mode: EditorMode) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.text = source
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }
}
#endif
