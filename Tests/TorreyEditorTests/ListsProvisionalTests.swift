#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Large documents show a provisional Lists state while a full render runs
/// off the main actor. A provisional state is always consistent (rows, list
/// document, line index and row geometry exact; plain rows map every position
/// to itself; rendered rows show what rendering them alone shows), and once
/// the full render installs, the state equals a synchronous full render.
@MainActor final class ListsProvisionalTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_LISTS_ORACLE"] == "1" }

    // MARK: - Model: provisional states are consistent

    func testProvisionalStatesAreConsistent() {
        let rendering = SpliceModel.makeRendering()
        let sources = [LargeMarkdownFixture.document(scale: 0.01)] + ListsSpliceOracleTests.corpus
        for (number, source) in sources.enumerated() {
            let rows = MarkdownListDocument(source).rows.count
            for window in [0..<0, 0..<rows, (rows / 3)..<(rows / 3 + 7)] {
                for raw in [nil, rows > 0 ? rows / 2 : nil] {
                    var model = ProvisionalModel(source, rendering: rendering, window: window, raw: raw)
                    guard model.assertConsistent(self, "source \(number) window \(window) raw \(String(describing: raw))") else { return }
                    _ = model.renderPending(0..<rows)
                    guard model.assertConsistent(self, "source \(number) all rendered") else { return }
                }
            }
        }
    }

    /// Plain and raw rows map every display position to the source position
    /// under it, so a click or an edit lands where it would after a full render.
    func testEditsInPlainRowsLandAtTheirSourceLocation() {
        let source = LargeMarkdownFixture.document(scale: 0.005)
        let rendering = SpliceModel.makeRendering()
        var model = ProvisionalModel(source, rendering: rendering, window: 0..<0, raw: nil)
        let document = model.presentation.document
        var checked = 0
        for (index, row) in document.rows.enumerated() where model.presentation.plainRows.contains(index) {
            let display = model.presentation.rows[index].range
            for offset in [0, row.contentRange.length / 2, row.contentRange.length] {
                XCTAssertEqual(model.presentation.map.renderedPosition(fromSource: row.contentRange.location + offset),
                               display.location + offset, "row \(index) offset \(offset)")
                if offset < row.contentRange.length {
                    XCTAssertEqual(model.presentation.map.sourcePosition(fromRendered: display.location + offset),
                                   row.contentRange.location + offset, "row \(index) offset \(offset)")
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 100)
        // Typing into a plain raw row through the map edits the right place.
        let row = document.rows.indices.first { document.rows[$0].kind == .paragraph && document.rows[$0].contentRange.length > 10 }!
        _ = model.setRaw(row)
        let target = model.presentation.rows[row].range.location + 5
        let location = model.presentation.map.sourcePosition(fromRendered: target)
        XCTAssertEqual(location, document.rows[row].contentRange.location + 5)
        _ = model.edit(NSRange(location: location, length: 0), "Z")
        XCTAssertEqual((model.source as NSString).substring(with: NSRange(location: location, length: 1)), "Z")
        XCTAssertTrue(model.assertConsistent(self, "after typing"))
    }

    // MARK: - Model: mixed actions, then a full render

    /// Random actions — one-row splices where they apply, provisional
    /// splices for everything else (line breaks, syntax, moves, type changes,
    /// pastes), raw-row moves, rows scrolling into view — with full renders
    /// installed at random points. Provisional states stay consistent;
    /// installed ones equal a full render, and stay equal under splices.
    func testMixedActionSequencesStayConsistent() {
        let steps = exhaustive ? 6000 : 400
        var random = SeededRandom(seed: 0xA51C)
        let rendering = SpliceModel.makeRendering()
        var model = ProvisionalModel(LargeMarkdownFixture.document(scale: 0.004), rendering: rendering, window: 0..<10, raw: nil)
        var counts: [String: Int] = [:]
        for step in 0..<steps {
            if step % 80 == 79 {
                let sources = ListsSpliceOracleTests.corpus.filter { !$0.isEmpty } + [LargeMarkdownFixture.document(scale: 0.003, seed: UInt64(step))]
                let source = random.chance(40) ? ListsSpliceOracleTests.randomDocument(using: &random) : sources[random.int(0...(sources.count - 1))]
                model = ProvisionalModel(source, rendering: rendering, window: 0..<random.int(0...30), raw: nil)
            }
            let description = model.randomStep(using: &random)
            counts[String(description.prefix { $0 != " " }), default: 0] += 1
            guard model.assertConsistent(self, "step \(step): \(description)") else { return }
        }
        model.install()
        XCTAssertTrue(model.assertConsistent(self, "end"))
        XCTAssertGreaterThan(counts["provisional", default: 0], steps / 10, "\(counts)")
        XCTAssertGreaterThan(counts["fast", default: 0], steps / 10, "\(counts)")
        XCTAssertGreaterThan(counts["install", default: 0], steps / 40, "\(counts)")
    }

    // MARK: - Model: moves and multi-row changes keep the rows between

    /// A position map alone cannot detect swapped rows of equal display length.
    func testKeptRowsShowTheirOwnTextBeforeInstall() throws {
        let rendering = SpliceModel.makeRendering()
        let source = (10...99).map { "- **Item \($0)**" }.joined(separator: "\n")
        let document = MarkdownListDocument(source)
        let move = try XCTUnwrap(document.movingRows(at: IndexSet([12, 43, 71]), to: 0))
        var model = ProvisionalModel(source, rendering: rendering, window: 0..<0, raw: nil)
        model.install()
        for target in [move.text, source, move.text] {
            XCTAssertEqual(model.change(to: target), "provisional")
            let (full, display) = SpliceModel.full(target, raw: nil, rendering: rendering)
            let kept = model.presentation.fullRenderRows
            XCTAssertGreaterThan(kept.count, 80)
            for index in kept {
                let actual = model.display.attributedSubstring(from: model.presentation.rows[index].range)
                let expected = display.attributedSubstring(from: full.rows[index].range)
                XCTAssertEqual(actual.string, expected.string, "row \(index)")
            }
        }
    }

    /// Rows far apart: a row moved to the top or bottom, five rows moved
    /// together, and type, checkbox, reset and wrap changes to rows spread
    /// over the document, each done, undone and redone from a full render.
    /// Every state is consistent, and only the rows each change rewrote are
    /// shown anew: the storage edits are small, and the rows between keep
    /// what the full render showed, none of them made plain.
    func testFarMovesAndMultiRowChangesKeepTheRowsBetween() throws {
        let rendering = SpliceModel.makeRendering()
        let source = LargeMarkdownFixture.document(scale: 0.02)
        let document = MarkdownListDocument(source)
        let count = document.rows.count
        XCTAssertGreaterThan(count, 300)
        let ns = source as NSString
        let middle = try XCTUnwrap(document.rows.indices.dropFirst(count / 2).first { document.rows[$0].kind == .paragraph })
        func spread(_ number: Int, where include: (MarkdownListDocument.Row) -> Bool = { _ in true }) -> IndexSet {
            let candidates = document.rows.indices.filter { include(document.rows[$0]) }
            return IndexSet(stride(from: 0, to: candidates.count, by: max(1, candidates.count / number)).prefix(number).map { candidates[$0] })
        }
        let five = spread(5)
        let items = spread(12) { $0.kind == .listItem && $0.checkbox == nil && $0.contentRange.length > 0 }
        XCTAssertEqual(items.count, 12)
        let remove = items.allSatisfy { MarkdownListDocument.isWrapped(ns.substring(with: document.rows[$0].contentRange), in: "**") }
        let cases: [(name: String, rows: Int, text: String?)] = [
            ("middle row to the top", 1, document.movingRow(at: middle, to: 0)?.text),
            ("row 3 to the bottom", 1, document.movingRow(at: 3, to: count)?.text),
            ("five rows to the top", 5, document.movingRows(at: five, to: 0)?.text),
            ("five rows to the bottom", 5, document.movingRows(at: five, to: count)?.text),
            ("type", 12, document.settingListType(in: items, to: .toDo)?.text),
            ("complete", 12, document.changingRows(items) { $0.checkboxEdit(in: $1, checked: true) }?.text),
            ("reset", 12, document.changingRows(items) { $0.resetEdit(at: $1) }?.text),
            ("wrap", 12, document.changingRows(items) { $0.wrapperEdit(in: $1, wrapper: "**", removing: remove) }?.text),
        ]
        for (name, rows, text) in cases {
            let changed = try XCTUnwrap(text, name)
            var model = ProvisionalModel(source, rendering: rendering, window: 0..<0, raw: nil)
            model.install()
            for (step, target) in [("do", changed), ("undo", source), ("redo", changed)] {
                let context = "\(name) \(step)"
                XCTAssertEqual(model.change(to: target), "provisional", context)
                guard model.assertConsistent(self, context) else { return }
                let presentation = model.presentation
                // Each changed row is replaced once (its separators with it), nothing else.
                let replaced = model.lastEdits.reduce(0) { $0 + $1.range.length + $1.replacement.length }
                XCTAssertLessThanOrEqual(model.lastEdits.count, 2 * rows + 2, context)
                XCTAssertLessThan(replaced, model.display.length / 10, context)
                XCTAssertLessThanOrEqual(presentation.plainRows.count, rows, "\(context): rows between made plain")
                XCTAssertGreaterThanOrEqual(presentation.fullRenderRows.count, presentation.rows.count - 3 * rows - 8, context)
            }
            model.install()
            XCTAssertTrue(model.assertConsistent(self, "\(name) installed"))
        }
    }

    /// Random moves of one or several rows, multi-row changes, their undo and
    /// redo, keystrokes and raw-row moves, from provisional and installed
    /// states: every state stays consistent, and installed ones equal a full render.
    func testMovesAndMultiRowChangesStayConsistent() {
        let steps = exhaustive ? 3000 : 300
        var random = SeededRandom(seed: 0x30F3)
        let rendering = SpliceModel.makeRendering()
        var model = ProvisionalModel(LargeMarkdownFixture.document(scale: 0.004), rendering: rendering, window: 0..<10, raw: nil)
        var undo: [String] = [], redo: [String] = []
        var counts: [String: Int] = [:]
        for step in 0..<steps {
            if step % 60 == 59 {
                let sources = ListsSpliceOracleTests.corpus.filter { !$0.isEmpty } + [LargeMarkdownFixture.document(scale: 0.003, seed: UInt64(step))]
                let source = random.chance(40) ? ListsSpliceOracleTests.randomDocument(using: &random) : sources[random.int(0...(sources.count - 1))]
                model = ProvisionalModel(source, rendering: rendering, window: 0..<random.int(0...30), raw: nil)
                undo = []
                redo = []
            }
            let document = model.presentation.document
            let count = document.rows.count
            let before = model.source
            var description: String
            switch random.int(0...99) {
            case 0..<12 where count > 1:
                let rows = random.chance(50) ? IndexSet(integer: random.int(0...(count - 1)))
                    : IndexSet((0..<count).filter { _ in random.chance(25) })
                let destination = random.chance(50) ? (random.chance(50) ? 0 : count) : random.int(0...count)
                description = "move \(Array(rows).prefix(8)) → \(destination)"
                if let moved = document.movingRows(at: rows, to: destination) { description = model.change(to: moved.text) + " " + description }
            case 12..<30 where count > 0:
                let rows = IndexSet((0..<count).filter { _ in random.chance(random.chance(50) ? 15 : 60) })
                let type = MarkdownListDocument.ListType.allCases[random.int(0...(MarkdownListDocument.ListType.allCases.count - 1))]
                let checked = random.chance(50)
                let wrapper = ["**", "*", "~~"][random.int(0...2)]
                let remove = rows.allSatisfy {
                    MarkdownListDocument.isWrapped((model.source as NSString).substring(with: document.rows[$0].contentRange), in: wrapper)
                }
                let change: MarkdownListDocument.RowsChange?
                switch random.int(0...3) {
                case 0: change = document.settingListType(in: rows, to: type); description = "type \(type)"
                case 1: change = document.changingRows(rows) { $0.checkboxEdit(in: $1, checked: checked) }; description = "checkbox \(checked)"
                case 2: change = document.changingRows(rows) { $0.resetEdit(at: $1) }; description = "reset"
                default: change = document.changingRows(rows) { $0.wrapperEdit(in: $1, wrapper: wrapper, removing: remove) }; description = "wrap \(wrapper)"
                }
                description += " \(Array(rows).prefix(8))"
                if let change { description = model.change(to: change.text) + " " + description }
            case 30..<40 where !undo.isEmpty:
                let previous = undo.removeLast()
                redo.append(model.source)
                description = model.change(to: previous) + " undo"
                counts["undo", default: 0] += 1
                guard model.assertConsistent(self, "step \(step): \(description)") else { return }
                continue
            case 40..<46 where !redo.isEmpty:
                let next = redo.removeLast()
                undo.append(model.source)
                description = model.change(to: next) + " redo"
                counts["redo", default: 0] += 1
                guard model.assertConsistent(self, "step \(step): \(description)") else { return }
                continue
            default:
                description = model.randomStep(using: &random)
            }
            if !(model.source as NSString).isEqual(to: before) {
                undo.append(before)
                redo = []
            }
            counts[String(description.prefix { $0 != " " }), default: 0] += 1
            guard model.assertConsistent(self, "step \(step): \(description)") else { return }
        }
        model.install()
        XCTAssertTrue(model.assertConsistent(self, "end"))
        XCTAssertGreaterThan(counts["provisional", default: 0], steps / 5, "\(counts)")
        XCTAssertGreaterThan(counts["undo", default: 0], steps / 30, "\(counts)")
        XCTAssertGreaterThan(counts["install", default: 0], steps / 60, "\(counts)")
    }

    // MARK: - Controller

    func testProvisionalEntryInstallsAFullRender() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        XCTAssertTrue(controller.listsIsProvisional)
        XCTAssertEqual(controller.listsFullRenderCount, 0)
        XCTAssertNil(controller.listsProvisionalInconsistency())
        await controller.settleListsRendering()
        XCTAssertFalse(controller.listsIsProvisional)
        XCTAssertEqual(controller.listsInstallCount, 1)
        XCTAssertNil(controller.listsSpliceMismatch())
        let (referenceWindow, reference) = ListsSpliceControllerTests.editor(source)
        defer { referenceWindow.close(); reference.finishEditingSession() }
        XCTAssertTrue(Self.sameState(controller, reference, "after install", self))
    }

    /// Toggling another row's checkbox while editing moves the raw row there
    /// provisionally, with the caret at its visible start, and a full render
    /// installs without moving it.
    func testTogglingWhileEditingAnotherRowPutsTheCaretInThatRow() async throws {
        let source = "Intro text\n\n- [ ] **One**\n- [ ] Two `x`\n\nOutro"
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        for (toggled, editing) in [(2, 0), (1, 2), (2, 1)] {
            controller.beginEditingListRow(editing)
            controller.toggleListCheckbox(toggled)
            let context = "editing \(editing), toggled \(toggled)"
            XCTAssertTrue(controller.listsIsProvisional, context)
            try ListsSpliceControllerTests.assertCaretAtStart(of: toggled, in: controller, context)
            XCTAssertNil(controller.listsProvisionalInconsistency(), context)
        }
        await controller.settleListsRendering()
        XCTAssertFalse(controller.listsIsProvisional)
        try ListsSpliceControllerTests.assertCaretAtStart(of: 2, in: controller, "installed")
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    func testSmallDocumentsRenderInFullAsBefore() throws {
        let (window, controller) = ListsSpliceControllerTests.editor("First\n\nSecond line\n\n- item")
        defer { window.close(); controller.finishEditingSession() }
        XCTAssertGreaterThanOrEqual(controller.listsProvisionalThreshold, 100_000)
        XCTAssertFalse(controller.listsIsProvisional)
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        let renders = controller.listsFullRenderCount
        field.insertText("`", replacementRange: field.selectedRange())
        field.insertText("\n", replacementRange: field.selectedRange())
        controller.moveListRow(0, to: 3)
        XCTAssertEqual(controller.listsFullRenderCount, renders + 3)
        XCTAssertEqual(controller.listsProvisionalCount, 0)
        XCTAssertFalse(controller.listsIsProvisional)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    /// Two editors take the same random actions: one shows every document
    /// provisionally (full renders installed whenever the test lets the main
    /// actor wait), the other renders every change in full. Text, selection,
    /// rows, editing and undo always agree, the provisional editor is always
    /// consistent, and once its full render installs, it shows exactly what
    /// the other does.
    func testProvisionalEditorBehavesLikeFullRendersOnceInstalled() async throws {
        var random = SeededRandom(seed: 0x9A5C)
        let sources = [LargeMarkdownFixture.document(scale: 0.004)]
            + ListsSpliceOracleTests.corpus.filter { !$0.isEmpty }.prefix(exhaustive ? 100 : 10)
        var installs = 0, provisionalSteps = 0
        for (number, source) in sources.enumerated() {
            let (asyncWindow, provisional) = Self.editor(source)
            let (fullWindow, full) = ListsSpliceControllerTests.editor(source)
            defer { asyncWindow.close(); fullWindow.close(); provisional.finishEditingSession(); full.finishEditingSession() }
            full.listsSplicesEnabled = false
            var caret: [CaretPosition?] = [nil, nil]
            var saved = ["", ""]
            for (index, controller) in [provisional, full].enumerated() {
                controller.onCaretPositionChange = { caret[index] = $0 }
                controller.onTextChange = { saved[index] = $0 }
            }
            await provisional.settleListsRendering()
            caret = [nil, nil]
            var history: [String] = []
            for step in 0..<(number == 0 ? 70 : 30) * (exhaustive ? 6 : 1) {
                let action = Self.randomAction(rows: full.listsEditor.listRows.count, using: &random)
                let before = provisional.text
                history.append("\(action)\(provisional.listsIsProvisional ? " (provisional)" : "")")
                for (controller, window) in [(provisional, asyncWindow), (full, fullWindow)] { Self.perform(action, on: controller, in: window) }
                var context = "source \(number) step \(step) \(action)"
                if random.chance(25) {
                    await provisional.settleListsRendering()
                    installs += 1
                    context += " (installed)"
                }
                // Where a full render's own rows overlap (empty headings, say), its
                // selections can land in another row; only text and rows must agree there.
                let comparable = Self.rowsAreWellFormed(full)
                if provisional.listsIsProvisional {
                    provisionalSteps += 1
                    if let issue = provisional.listsProvisionalInconsistency() {
                        XCTFail("\(context): \(issue)\nbefore: \(SpliceModel.escaped(before))\nafter: \(SpliceModel.escaped(provisional.text))\ndisplay: \(SpliceModel.escaped(provisional.listsEditor.string))\nrows: \(provisional.listsEditor.listRows.map(\.range))\nhistory: \(history.suffix(12))")
                        return
                    }
                    guard Self.sameState(provisional, full, context, self, comparingDisplay: false, comparingSelection: comparable) else {
                        print("mismatch provisional text", SpliceModel.escaped(provisional.text))
                        print("mismatch provisional display", SpliceModel.escaped(provisional.listsEditor.string), provisional.listsEditor.selectedRange(), provisional.listsEditor.listRows.map(\.range))
                        print("mismatch full display", SpliceModel.escaped(full.listsEditor.string), full.listsEditor.selectedRange(), full.listsEditor.listRows.map(\.range))
                        return
                    }
                } else {
                    if let mismatch = provisional.listsSpliceMismatch() { XCTFail("\(context): \(mismatch)"); return }
                    guard Self.sameState(provisional, full, context, self, comparingSelection: comparable) else { return }
                }
                if comparable, !provisional.listsIsProvisional || provisional.listsEditor.listsEditing {
                    XCTAssertEqual(caret[0], caret[1], context)
                }
                XCTAssertEqual(saved[0], saved[1], context)
            }
            await provisional.settleListsRendering()
            XCTAssertFalse(provisional.listsIsProvisional, "source \(number)")
            XCTAssertNil(provisional.listsSpliceMismatch(), "source \(number)")
            XCTAssertTrue(Self.sameState(provisional, full, "source \(number) end", self, comparingSelection: Self.rowsAreWellFormed(full)))
        }
        XCTAssertGreaterThan(installs, 20)
        XCTAssertGreaterThan(provisionalSteps, 50)
    }

    /// The same two editors as above, taking mostly multi-row actions on rows
    /// far apart (moves, type, checkbox, reset, wrap, toggle) and their undo
    /// and redo, between keystrokes and selections.
    func testProvisionalEditorTakesMultiRowActionsLikeFullRenders() async throws {
        var random = SeededRandom(seed: 0x3A17)
        let sources = [LargeMarkdownFixture.document(scale: 0.006)]
            + ListsSpliceOracleTests.corpus.filter { !$0.isEmpty }.prefix(exhaustive ? 100 : 6)
        var installs = 0, provisionalSteps = 0
        for (number, source) in sources.enumerated() {
            let (asyncWindow, provisional) = Self.editor(source)
            let (fullWindow, full) = ListsSpliceControllerTests.editor(source)
            defer { asyncWindow.close(); fullWindow.close(); provisional.finishEditingSession(); full.finishEditingSession() }
            full.listsSplicesEnabled = false
            var saved = ["", ""]
            for (index, controller) in [provisional, full].enumerated() { controller.onTextChange = { saved[index] = $0 } }
            await provisional.settleListsRendering()
            var history: [String] = []
            for step in 0..<(number == 0 ? 60 : 25) * (exhaustive ? 6 : 1) {
                let action = Self.randomMultiRowAction(rows: full.listsEditor.listRows.count, using: &random)
                history.append("\(action)\(provisional.listsIsProvisional ? " (provisional)" : "")")
                for (controller, window) in [(provisional, asyncWindow), (full, fullWindow)] { Self.perform(action, on: controller, in: window) }
                var context = "source \(number) step \(step) \(action)"
                if random.chance(20) {
                    await provisional.settleListsRendering()
                    installs += 1
                    context += " (installed)"
                }
                let comparable = Self.rowsAreWellFormed(full)
                if provisional.listsIsProvisional {
                    provisionalSteps += 1
                    if let issue = provisional.listsProvisionalInconsistency() {
                        XCTFail("\(context): \(issue)\nhistory: \(history.suffix(12))")
                        return
                    }
                    guard Self.sameState(provisional, full, context, self, comparingDisplay: false, comparingSelection: comparable) else { return }
                } else {
                    if let mismatch = provisional.listsSpliceMismatch() { XCTFail("\(context): \(mismatch)"); return }
                    guard Self.sameState(provisional, full, context, self, comparingSelection: comparable) else { return }
                }
                XCTAssertEqual(saved[0], saved[1], context)
            }
            await provisional.settleListsRendering()
            XCTAssertFalse(provisional.listsIsProvisional, "source \(number)")
            XCTAssertNil(provisional.listsSpliceMismatch(), "source \(number)")
            XCTAssertTrue(Self.sameState(provisional, full, "source \(number) end", self, comparingSelection: Self.rowsAreWellFormed(full)))
        }
        XCTAssertGreaterThan(installs, 10)
        XCTAssertGreaterThan(provisionalSteps, 40)
    }

    /// Time far moves and a spread-out change separately from the deterministic reuse checks.
    func testFarChangesCostWhatTheyRewrite() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TORREY_LISTS_PERF"] == "1")
        let source = LargeMarkdownFixture.document(scale: 0.25)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        await controller.settleListsRendering()
        let document = MarkdownListDocument(source)
        let count = document.rows.count
        let middle = try XCTUnwrap(document.rows.indices.dropFirst(count / 2).first { document.rows[$0].kind == .paragraph })
        let items = document.rows.indices.filter { document.rows[$0].kind == .listItem && document.rows[$0].checkbox == nil }
        let spread = IndexSet(stride(from: 0, to: items.count, by: items.count / 50).prefix(50).map { items[$0] })
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        func seconds(_ body: () -> Void) -> Double {
            let start = ContinuousClock.now
            body()
            let elapsed = ContinuousClock.now - start
            return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        }
        var moves: [Double] = []
        moves.append(seconds { controller.moveListRow(middle, to: 0) })
        moves.append(seconds { undo.undo() })
        moves.append(seconds { undo.redo() })
        moves.append(seconds { undo.undo() })
        moves.append(seconds { controller.moveListRow(3, to: count) })
        moves.append(seconds { undo.undo() })
        XCTAssertTrue((controller.text as NSString).isEqual(to: source))
        controller.listsEditor.setListSelection(spread, primary: spread.first!)
        var changes: [Double] = []
        changes.append(seconds { controller.setListTypes(spread, to: .toDo) })
        changes.append(seconds { undo.undo() })
        changes.append(seconds { undo.redo() })
        XCTAssertEqual(MarkdownListDocument(controller.text).rows.filter { $0.listType == .toDo }.count,
                       document.rows.filter { $0.listType == .toDo }.count + 50)
        XCTAssertTrue(controller.listsIsProvisional)
        XCTAssertNil(controller.listsProvisionalInconsistency())
        let describe = { (times: [Double]) in times.map { String(format: "%.3f", $0) }.joined(separator: " ") }
        XCTAssertLessThan(moves.reduce(0, +), 1.5, "moves, undo, redo: \(describe(moves)) s")
        XCTAssertLessThan(changes.reduce(0, +), 1.0, "50-row change, undo, redo: \(describe(changes)) s")
    }

    // MARK: - Full renders in flight

    func testChangesDuringAFullRenderDropItsResult() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        try await Self.waitForFullRenderToStart(controller)
        // While it renders: a one-row splice and a change that cannot be one.
        let document = MarkdownListDocument(source)
        let row = document.rows.indices.first { document.rows[$0].kind == .paragraph && $0 > 20 }!
        controller.beginEditingListRow(row)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        field.insertText("k", replacementRange: field.selectedRange())
        field.insertText("\n", replacementRange: field.selectedRange())
        XCTAssertTrue(controller.listsIsProvisional)
        XCTAssertNil(controller.listsProvisionalInconsistency())
        let edited = controller.text
        await controller.settleListsRendering()
        XCTAssertGreaterThanOrEqual(controller.listsDroppedRenderCount, 1)
        XCTAssertEqual(controller.listsInstallCount, 1)
        XCTAssertEqual(controller.text, edited)
        XCTAssertFalse(controller.listsIsProvisional)
        XCTAssertNil(controller.listsSpliceMismatch())
        XCTAssertTrue(controller.listsEditor.listsEditing)
    }

    func testLeavingListsWhileRenderingInstallsNothing() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let (window, controller) = Self.editor(source)
        defer { window.close(); controller.finishEditingSession() }
        try await Self.waitForFullRenderToStart(controller)
        controller.setMode(.text)
        await controller.settleListsRendering()
        XCTAssertEqual(controller.listsInstallCount, 0)
        XCTAssertEqual(controller.listsEditor.string, source)
        controller.setMode(.lists)
        await controller.settleListsRendering()
        XCTAssertEqual(controller.listsInstallCount, 1)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    func testReplacingTheTextWhileRenderingShowsOnlyTheNewText() async throws {
        let (window, controller) = Self.editor(LargeMarkdownFixture.document(scale: 0.01))
        defer { window.close(); controller.finishEditingSession() }
        try await Self.waitForFullRenderToStart(controller)
        let other = LargeMarkdownFixture.document(scale: 0.01, seed: 7)
        controller.text = other
        XCTAssertTrue(controller.listsIsProvisional)
        await controller.settleListsRendering()
        XCTAssertEqual(controller.text, other)
        XCTAssertGreaterThanOrEqual(controller.listsDroppedRenderCount, 1)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    func testClosingTheWindowWhileRenderingIsSafe() async throws {
        let (window, controller) = Self.editor(LargeMarkdownFixture.document(scale: 0.01))
        try await Self.waitForFullRenderToStart(controller)
        window.close()
        controller.finishEditingSession()
        await controller.settleListsRendering()
        XCTAssertEqual(controller.listsInstallCount, 0)
    }

    /// A change restarts the wait before the full render.
    func testChangesRestartTheWaitBeforeAFullRender() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let (window, controller) = Self.editor(source, debounce: .milliseconds(150))
        defer { window.close(); controller.finishEditingSession() }
        await controller.settleListsRendering()
        XCTAssertEqual(controller.listsInstallCount, 1)
        var starts = 0
        controller.onListsFullRenderStart = { starts += 1 }
        let document = MarkdownListDocument(source)
        let row = document.rows.indices.first { document.rows[$0].kind == .paragraph && $0 > 20 }!
        controller.beginEditingListRow(row)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        for _ in 0..<4 {
            field.insertText("`", replacementRange: field.selectedRange())
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(starts, 0, "each change restarted the wait")
        XCTAssertTrue(controller.listsIsProvisional)
        await controller.settleListsRendering()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(controller.listsInstallCount, 2)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    /// The full render runs on another thread, where a color given an alpha
    /// (a table header's tint, a raw quote's dimmed `>`) resolves against that
    /// thread's appearance, not the main thread's. It renders in the main
    /// actor's instead, so the installed state equals a synchronous full
    /// render whichever appearance the editor draws in.
    ///
    /// The tint applies with header sizes on; the dimmed `>` of a raw quote
    /// would with them off (the quote's own color is currently written over it,
    /// so only the tint reaches the output). Each appearance in turn, so one
    /// differs from the other thread's whatever the system is set to.
    func testFullRenderOffTheMainActorUsesTheMainActorsAppearance() throws {
        let source = LargeMarkdownFixture.document(scale: 0.01)
            + "\n\n| Name | Value |\n| --- | --- |\n| first | 1 |\n| second | 2 |\n\n> A quoted line, shown raw while it is edited\n\nLast paragraph\n"
        let rows = MarkdownListDocument(source).rows
        let quoteRow = try XCTUnwrap(rows.indices.last { rows[$0].kind == .quote })
        let tableRow = try XCTUnwrap(rows.indices.last { rows[$0].kind == .table })
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            for headerSizes in [true, false] {
                let context = "\(name.rawValue), header sizes \(headerSizes)"
                var editors: [(NSWindow, MacEditorViewController)] = []
                var requestAppearance: NSAppearance.Name?
                // The appearance is the main thread's while the editors are made, the
                // request is built and the reference renders; a nested run loop (the
                // wait) keeps the render's main-actor steps inside the block.
                NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                    let (window, controller) = Self.editor(source)
                    let (referenceWindow, reference) = ListsSpliceControllerTests.editor(source)
                    editors = [(window, controller), (referenceWindow, reference)]
                    // Exercise the system heading color, whose table tint is fixed
                    // during rendering. Torrey's custom tint adapts at draw time.
                    controller.markdownTheme = .default
                    reference.markdownTheme = .default
                    controller.headerSizes = headerSizes
                    reference.headerSizes = headerSizes
                    controller.beginEditingListRow(quoteRow)
                    reference.beginEditingListRow(quoteRow)
                    XCTAssertTrue(controller.listsIsProvisional, context)
                    controller.onListsFullRenderStart = { requestAppearance = NSAppearance.currentDrawing().name }
                    let installed = expectation(description: "installed \(context)")
                    Task { await controller.settleListsRendering(); installed.fulfill() }
                    wait(for: [installed], timeout: 60)
                    // Compares with a render made here, so it too runs in the appearance.
                    XCTAssertNil(controller.listsSpliceMismatch(), context)
                }
                defer { for (window, controller) in editors { window.close(); controller.finishEditingSession() } }
                let (controller, reference) = (editors[0].1, editors[1].1)
                XCTAssertEqual(requestAppearance, name, context)
                XCTAssertFalse(controller.listsIsProvisional, context)
                XCTAssertEqual(controller.listsInstallCount, 1, context)
                XCTAssertTrue(controller.listsEditor.listsEditing, context)
                XCTAssertEqual(controller.listsEditor.listRows[quoteRow].range, reference.listsEditor.listRows[quoteRow].range, context)
                // The color under test is there: a fixed color with an alpha.
                if headerSizes {
                    let tint = controller.listsEditor.attributedString().attribute(
                        .backgroundColor, at: controller.listsEditor.listRows[tableRow].range.location, effectiveRange: nil) as? NSColor
                    XCTAssertEqual(tint?.type, .componentBased, context)
                    XCTAssertLessThan(tint?.alphaComponent ?? 1, 1, context)
                }
                XCTAssertTrue(Self.sameState(controller, reference, "installed, \(context)", self), context)
            }
        }
    }

    // MARK: - Helpers

    /// Whether the editor's rows follow each other, one separator apart, from the display's start.
    private static func rowsAreWellFormed(_ controller: MacEditorViewController) -> Bool {
        guard controller.listsIsAuthoritative else { return false }
        let rows = controller.listsEditor.listRows
        guard let first = rows.first, first.range.location == 0 else { return rows.isEmpty }
        return zip(rows, rows.dropFirst()).allSatisfy { $1.range.location == NSMaxRange($0.range) + 1 }
    }

    private static func waitForFullRenderToStart(_ controller: MacEditorViewController) async throws {
        var started = false
        controller.onListsFullRenderStart = { started = true }
        let deadline = ContinuousClock.now + .seconds(20)
        while !started {
            guard ContinuousClock.now < deadline else { throw XCTSkip("the full render never started") }
            await Task.yield()
        }
        controller.onListsFullRenderStart = nil
    }

    private enum Action: CustomStringConvertible {
        case begin(Int), insertAt(Int, Int), select(Int), finish, type(String), backspace, toggle(Int), undo, redo
        case move(Int, Int), setType(Int, MarkdownListDocument.ListType), reset(Int), complete(Int)
        case moveRows(IndexSet, Int), setTypes(IndexSet, MarkdownListDocument.ListType), completeRows(IndexSet), resetRows(IndexSet)
        case wrapRows(IndexSet), toggleRows(IndexSet)
        var description: String {
            switch self {
            case .moveRows(let rows, let destination): "move rows \(Array(rows).prefix(6)) → \(destination)"
            case .setTypes(let rows, let type): "type rows \(Array(rows).prefix(6)) \(type)"
            case .completeRows(let rows): "complete rows \(Array(rows).prefix(6))"
            case .resetRows(let rows): "reset rows \(Array(rows).prefix(6))"
            case .wrapRows(let rows): "wrap rows \(Array(rows).prefix(6))"
            case .toggleRows(let rows): "toggle rows \(Array(rows).prefix(6))"
            case .begin(let row): "begin \(row)"
            case .insertAt(let row, let offset): "insert at \(row)+\(offset)"
            case .select(let row): "select \(row)"
            case .finish: "finish"
            case .type(let text): "type \(text.debugDescription)"
            case .backspace: "backspace"
            case .toggle(let row): "toggle \(row)"
            case .undo: "undo"
            case .redo: "redo"
            case .move(let row, let destination): "move \(row) → \(destination)"
            case .setType(let row, let type): "type \(row) \(type)"
            case .reset(let row): "reset \(row)"
            case .complete(let row): "complete \(row)"
            }
        }
    }

    /// A multi-row action (rows spread over the document, a run, or one far
    /// row), undo or redo most of the time, otherwise a one-row action that
    /// does not edit text in a row (the other test types).
    private static func randomMultiRowAction(rows: Int, using random: inout SeededRandom) -> Action {
        guard rows > 1, random.chance(70) else {
            while true {
                let action = randomAction(rows: rows, using: &random)
                switch action {
                case .begin, .insertAt, .type, .backspace: continue
                default: return action
                }
            }
        }
        let selection: IndexSet
        switch random.int(0...2) {
        case 0: selection = IndexSet((0..<rows).filter { _ in random.chance(random.chance(50) ? 5 : 30) })
        case 1:
            let start = random.int(0...(rows - 1))
            selection = IndexSet(integersIn: start..<min(rows, start + random.int(2...6)))
        default: selection = IndexSet(integer: random.chance(50) ? random.int(0...min(3, rows - 1)) : random.int(max(0, rows - 4)...(rows - 1)))
        }
        guard !selection.isEmpty else { return .undo }
        let types = MarkdownListDocument.ListType.allCases
        switch random.int(0...99) {
        case 0..<22: return .moveRows(selection, random.chance(60) ? (random.chance(50) ? 0 : rows) : random.int(0...rows))
        case 22..<36: return .setTypes(selection, types[random.int(0...(types.count - 1))])
        case 36..<44: return .completeRows(selection)
        case 44..<52: return .resetRows(selection)
        case 52..<60: return .wrapRows(selection)
        case 60..<66: return .toggleRows(selection)
        case 66..<86: return .undo
        default: return .redo
        }
    }

    private static func randomAction(rows: Int, using random: inout SeededRandom) -> Action {
        let row = random.int(0...max(0, rows - 1))
        let keys = ["a", "Q", " ", ".", "-", "(", ")", "é", "🌱", "x y", "`", "[", "]", "|", "\n", "\t", "#", "<", "\\",
                    "line\n\n- [ ] pasted", "\n```\n"]
        switch random.int(0...99) {
        case 0..<10: return .begin(row)
        case 10..<16: return .insertAt(row, random.int(0...30))
        case 16..<22: return .select(row)
        case 22..<25: return .finish
        case 25..<55: return .type(keys[random.int(0...(keys.count - 1))])
        case 55..<61: return .backspace
        case 61..<66: return .toggle(row)
        case 66..<73: return .undo
        case 73..<77: return .redo
        case 77..<84: return .move(row, random.int(0...rows))
        case 84..<90:
            let types = MarkdownListDocument.ListType.allCases
            return .setType(row, types[random.int(0...(types.count - 1))])
        case 90..<95: return .reset(row)
        default: return .complete(row)
        }
    }

    private static func perform(_ action: Action, on controller: MacEditorViewController, in window: NSWindow) {
        let view = controller.listsEditor
        let field = window.firstResponder as? ListsInlineTextView
        switch action {
        case .begin(let row): controller.beginEditingListRow(row)
        case .insertAt(let row, let offset):
            guard view.listRows.indices.contains(row) else { return }
            // The same source position in both editors, whatever each shows.
            let document = MarkdownListDocument(controller.text)
            guard document.rows.indices.contains(row) else { return }
            let content = document.rows[row].contentRange
            controller.selectListRow(row, renderedInsertion: nil)
            controller.beginEditingListRow(row)
            guard let field = window.firstResponder as? ListsInlineTextView else { return }
            let offset = min(offset, content.length)
            let fieldOffset = (field.string as NSString).length == content.length ? offset : (field.string as NSString).length
            field.setSelectedRange(NSRange(location: fieldOffset, length: 0))
        case .select(let row): controller.selectListRow(row, renderedInsertion: nil)
        case .finish: view.onFinishListEditing?()
        case .type(let text):
            if let field { field.insertText(text, replacementRange: field.selectedRange()) }
        case .backspace: field?.deleteBackward(nil)
        case .toggle(let row): controller.toggleListCheckbox(row)
        case .undo: if view.undoManager?.canUndo == true { view.undoManager?.undo() }
        case .redo: if view.undoManager?.canRedo == true { view.undoManager?.redo() }
        case .move(let row, let destination): controller.moveListRow(row, to: destination)
        case .setType(let row, let type): controller.setListType(row, to: type)
        case .reset(let row): controller.resetListRow(row)
        case .complete(let row): controller.setListCheckbox(row, checked: true)
        case .moveRows(let rows, let destination):
            select(rows)
            controller.moveListRows(rows, to: destination)
        case .setTypes(let rows, let type):
            select(rows)
            controller.setListTypes(rows, to: type)
        case .completeRows(let rows):
            select(rows)
            if let first = rows.first { controller.setListCheckbox(first, checked: true) }
        case .resetRows(let rows):
            select(rows)
            if let first = rows.first { controller.resetListRow(first) }
        case .wrapRows(let rows):
            select(rows)
            controller.toggleMarkdownWrapper("**")
        case .toggleRows(let rows):
            select(rows)
            controller.toggleCheckboxOnCurrentLine()
        }
        func select(_ rows: IndexSet) {
            // Not while editing: these act on the selected rows, as from the row menu.
            if view.listsEditing { view.onFinishListEditing?() }
            let rows = rows.filteredIndexSet { view.listRows.indices.contains($0) }
            if let first = rows.first { view.setListSelection(rows, primary: first) }
        }
    }

    /// An editor that shows every document provisionally and renders in full without waiting.
    static func editor(_ source: String, debounce: Duration = .zero) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        controller.listsEditor.listsTable.rowStyle = .standard
        controller.listsProvisionalThreshold = 0
        controller.listsRenderDebounce = debounce
        controller.text = source
        controller.setMode(.lists)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }

    /// Whether two editors show the same Lists state: source, display, rows, selection, editing.
    static func sameState(_ a: MacEditorViewController, _ b: MacEditorViewController, _ context: String, _ test: XCTestCase,
                          comparingDisplay: Bool = true, comparingSelection: Bool = true,
                          file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let viewA = a.listsEditor, viewB = b.listsEditor
        var differences: [String] = []
        if a.text != b.text { differences.append("text") }
        if comparingDisplay {
            if viewA.string != viewB.string { differences.append("display text") }
            else if let difference = displayDifference(viewA.attributedString(), viewB.attributedString()) { differences.append(difference) }
            if comparingSelection, viewA.selectedRange() != viewB.selectedRange() { differences.append("selection \(viewA.selectedRange()) vs \(viewB.selectedRange())") }
            if viewA.listRows.count != viewB.listRows.count || !zip(viewA.listRows, viewB.listRows).allSatisfy({ $0.range == $1.range }) {
                differences.append("list row ranges")
            }
        }
        if viewA.listRows.count != viewB.listRows.count || !zip(viewA.listRows, viewB.listRows).allSatisfy({
            $0.label == $1.label && $0.isChecked == $1.isChecked && $0.marker == $1.marker && $0.headingLevel == $1.headingLevel
        }) { differences.append("list rows") }
        if comparingSelection, viewA.selectedListRow != viewB.selectedListRow || viewA.selectedListRows != viewB.selectedListRows {
            differences.append("selected rows")
        }
        if viewA.listsEditing != viewB.listsEditing || viewA.isEditable != viewB.isEditable { differences.append("editing") }
        let selectionA = a.captureViewState(), selectionB = b.captureViewState()
        if !comparingSelection {
        } else if comparingDisplay || viewA.listsEditing {
            if selectionA?.selectionLocation != selectionB?.selectionLocation || selectionA?.selectionLength != selectionB?.selectionLength {
                differences.append("source selection \(String(describing: selectionA?.selectionLocation)) vs \(String(describing: selectionB?.selectionLocation))")
            }
        } else if let first = selectionA?.selectionLocation, let second = selectionB?.selectionLocation {
            // A plain row shows its syntax, so its start maps to its content's
            // first code unit rather than its first shown character: the same row.
            let document = MarkdownListDocument(a.text)
            if document.row(atSourceLocation: first) != document.row(atSourceLocation: second) {
                differences.append("source selection row \(first) vs \(second)")
            }
        }
        if viewA.undoManager?.canUndo != viewB.undoManager?.canUndo || viewA.undoManager?.canRedo != viewB.undoManager?.canRedo {
            differences.append("undo availability")
        }
        guard differences.isEmpty else {
            XCTFail("\(context): \(differences.joined(separator: "; "))", file: file, line: line)
            return false
        }
        return true
    }

    /// The first attribute difference, comparing colors by their light and dark
    /// values and fonts by name and size (two editors make their own instances).
    static func displayDifference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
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
                return "display \(key.rawValue) at \(location)"
            }
            location = min(NSMaxRange(first), NSMaxRange(second))
        }
        return nil
    }
}

/// A presentation and its display text, changed the way a large document's
/// editor changes them: one-row splices where they apply, provisional splices
/// otherwise, and full renders installed over provisional states.
@MainActor struct ProvisionalModel {
    private(set) var presentation: MacListsPresentation
    private(set) var display: NSMutableAttributedString
    /// The storage edits the last `edit` or `change(to:)` applied (none after a rebuild).
    private(set) var lastEdits: [MacListsPresentation.StorageEdit] = []
    var source: String { presentation.source }
    private let rendering: MacListsPresentation.Rendering

    init(_ source: String, rendering: MacListsPresentation.Rendering, window: Range<Int>, raw: Int?) {
        self.rendering = rendering
        let document = MarkdownListDocument(source)
        (presentation, display) = MacListsPresentation.provisional(source: source, document: document, rawRow: raw,
                                                                   window: window, using: rendering)
    }

    /// Replaces the state with a full render of its source and raw row.
    mutating func install() {
        let raw = presentation.rawRow
        (presentation, display) = SpliceModel.full(source, raw: raw, rendering: rendering)
    }

    /// Rebuilds the state provisionally (what the editor does when a splice can't apply).
    private mutating func rebuild(_ source: String, raw: Int?) {
        let document = MarkdownListDocument(source)
        let raw = raw.flatMap { document.rows.indices.contains($0) ? $0 : nil }
        (presentation, display) = MacListsPresentation.provisional(source: source, document: document, rawRow: raw,
                                                                   window: 0..<0, using: rendering)
    }

    mutating func renderPending(_ rows: Range<Int>) -> Bool {
        let edits = presentation.renderPendingRows(in: rows, using: rendering)
        apply(edits)
        guard presentation.isAuthoritative else { rebuild(source, raw: presentation.rawRow); return false }
        return !edits.isEmpty
    }

    /// Shows `row` raw; returns whether a one-row splice did.
    mutating func setRaw(_ row: Int?) -> Bool {
        if let edits = presentation.setRawRow(row, using: rendering) { apply(edits); return true }
        if presentation.isAuthoritative, let edits = presentation.setRawRowProvisionally(row, using: rendering) {
            apply(edits)
        } else {
            rebuild(source, raw: row)
        }
        return false
    }

    /// Replaces `range` of the source with `replacement`, then shows `raw`
    /// raw: a one-row splice where it applies, otherwise provisionally.
    /// Returns "fast", "provisional" or "rebuild".
    @discardableResult
    mutating func edit(_ range: NSRange, _ replacement: String, raw: Int?? = .none) -> String {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        let previousRaw = presentation.rawRow
        lastEdits = []
        var kind = "fast"
        if let change = presentation.edit(range, replacement: replacement, newSource: newSource, using: rendering) {
            apply([change.storage])
        } else if presentation.isAuthoritative,
                  let edits = presentation.spliceProvisionally(range, replacement: replacement, newSource: newSource,
                                                               window: max(0, (presentation.document.row(atSourceLocation: range.location) ?? 0) - 3)..<((presentation.document.row(atSourceLocation: range.location) ?? 0) + 4),
                                                               display: display, using: rendering) {
            apply(edits)
            kind = "provisional"
        } else {
            rebuild(newSource, raw: nil)
            kind = "rebuild"
        }
        // The raw row follows the edit, as the editor's selection would.
        let wanted: Int? = raw ?? previousRaw.flatMap { _ in presentation.document.row(atSourceLocation: range.location + (replacement as NSString).length) }
        if wanted != presentation.rawRow { _ = setRaw(wanted) }
        return kind
    }

    /// Changes the source to `text` as one replacement, the way the editor
    /// applies a row move, a multi-row change, or the undo of one.
    @discardableResult
    mutating func change(to text: String) -> String {
        guard let difference = MacEditorViewController.listsDifference(from: source as NSString, to: text as NSString) else {
            lastEdits = []
            return "none"
        }
        let kind = edit(difference.range, difference.replacement)
        XCTAssertTrue((source as NSString).isEqual(to: text))
        return kind
    }

    private mutating func apply(_ edits: [MacListsPresentation.StorageEdit]) {
        for edit in edits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
        lastEdits += edits
    }

    /// One random action: raw-row moves, inert and structural edits, moves,
    /// type changes, pastes, toggles, rows scrolling into view, or an install.
    mutating func randomStep(using random: inout SeededRandom) -> String {
        let rows = presentation.document.rows
        guard !rows.isEmpty else { return "provisional " + edit(NSRange(location: 0, length: 0), "x\n\n- y") }
        let index = random.int(0...(rows.count - 1))
        let row = rows[index]
        let ns = source as NSString
        let document = presentation.document
        switch random.int(0...99) {
        case 0..<6:
            install()
            return "install"
        case 6..<12:
            let start = random.int(0...(rows.count - 1))
            return renderPending(start..<(start + random.int(1...25))) ? "scrolled \(start)" : "scrolled-none \(start)"
        case 12..<22:
            let target: Int? = random.chance(25) ? nil : index
            return setRaw(target) ? "fast raw \(String(describing: target))" : "provisional raw \(String(describing: target))"
        case 22..<28 where rows.count > 1:
            let destination = random.int(0...rows.count)
            guard let change = document.movingRow(at: index, to: destination),
                  let difference = MacEditorViewController.listsDifference(from: ns, to: change.text as NSString) else { return "move-none" }
            return edit(difference.range, difference.replacement) + " move \(index)→\(destination)"
        case 28..<33:
            let type = MarkdownListDocument.ListType.allCases[random.int(0...(MarkdownListDocument.ListType.allCases.count - 1))]
            guard let change = document.settingListType(in: index, to: type),
                  let difference = MacEditorViewController.listsDifference(from: ns, to: change.text as NSString) else { return "type-none" }
            return edit(difference.range, difference.replacement) + " type \(index) \(type)"
        case 33..<38 where row.checkbox != nil:
            return edit(row.checkbox!, row.isChecked ? " " : "x") + " toggle \(index)"
        default:
            let inert = ["a", "x", " ", ".", ",", "-", "*", "_", "é", "🌱", "ab cd"]
            let structural = ["\n", "\n\n", "\n- ", "`", "[", "]", "](", "|", ">", "<", "\\", "\t", "- ", "# ", "```", "![", "]:",
                              "\n---\n", "\n===", "  ", "    - nested `code`", "\nline one\nline two\n\n- [ ] task\n"]
            let text = random.chance(45) ? inert[random.int(0...(inert.count - 1))] : structural[random.int(0...(structural.count - 1))]
            var location = row.range.location + random.int(0...row.range.length)
            location = ns.rangeOfComposedCharacterSequence(at: min(location, max(0, ns.length - 1))).location
            location = min(max(location, row.range.location), NSMaxRange(row.range))
            var length = random.chance(35) ? random.int(0...min(6, ns.length - location)) : 0
            if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
            let replacement = length > 0 && random.chance(50) ? "" : text
            let range = NSRange(location: location, length: min(length, ns.length - location))
            return edit(range, replacement) + " edit row \(index) \(range) → \(replacement.debugDescription)"
        }
    }

    /// Checks the state: consistent while provisional, equal to a full render otherwise.
    @discardableResult
    func assertConsistent(_ test: XCTestCase, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if presentation.isProvisional {
            if let issue = MacListsPresentation.inconsistency(presentation, display, using: rendering) {
                XCTFail("\(context): \(issue)\nsource: \(SpliceModel.escaped(source).prefix(800))", file: file, line: line)
                return false
            }
            return true
        }
        let (expected, expectedDisplay) = SpliceModel.full(source, raw: presentation.rawRow, rendering: rendering)
        if let difference = MacListsPresentation.difference(presentation, display, from: expected, expectedDisplay) {
            XCTFail("\(context): \(difference)\nsource: \(SpliceModel.escaped(source).prefix(800))", file: file, line: line)
            return false
        }
        return true
    }
}
#endif
