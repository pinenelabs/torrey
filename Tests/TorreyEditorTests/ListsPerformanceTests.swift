#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Opt-in timings for Lists mode on large documents. Skipped unless
/// `TORREY_LISTS_PERF=1`. Doc sizes come from `TORREY_LISTS_PERF_SCALES`
/// (fractions of the ~2 MB / ~20k-row fixture, default `0.02,0.05,0.1`).
///
///     TORREY_LISTS_PERF=1 TORREY_LISTS_PERF_SCALES=0.05,0.1,0.25 \
///         swift test --filter ListsPerformanceTests
///
/// `TORREY_LISTS_PERF_THRESHOLD` overrides the length from which Lists shows
/// large documents provisionally (a large value times full renders).
///
/// Every line of results starts with `LISTSPERF` for easy filtering.
@MainActor final class ListsPerformanceTests: XCTestCase {
    nonisolated private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private var scales: [Double] {
        (environment["TORREY_LISTS_PERF_SCALES"] ?? "0.02,0.05,0.1")
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    override func setUpWithError() throws {
        let enabled = environment["TORREY_LISTS_PERF"] == "1"
        try XCTSkipUnless(enabled, "Set TORREY_LISTS_PERF=1 to run Lists performance timings.")
    }

    // MARK: - Pipeline stages

    /// Each pure stage of the Lists render pipeline, in isolation.
    ///
    /// The source is built like the controller's (an NSString edit of
    /// `textView.string`). `TORREY_LISTS_PERF_NATIVE=1` also times the stripper
    /// and renderer on a native Swift `String` (as a row move produces), which
    /// bridges far more slowly inside `SyntaxStripper`.
    func testStageTimings() throws {
        let native = environment["TORREY_LISTS_PERF_NATIVE"] == "1"
        report("stage timings (seconds); edits = PositionMap edit count; perCall = one lookup at the document end")
        report("taskLoop* replays render step 8 (per task: attributes(at:), replaceCharacters, attribute(at:), addAttribute)")
        report(columns(["scale", "chars", "lines", "rows", "tokens", "edits", "tasks", "listDoc", "tokenize", "strip", "render",
                        "renderNoFlow", "renderEditing", "compact", "listRows", "taskLoopTextStorage", "taskLoopMutableAS",
                        "rowAt/call(us)", "mapLookup/call(us)", "stripNative", "renderNative", "presentation", "splice/key(ms)"]))
        for scale in scales {
            let nativeSource = LargeMarkdownFixture.document(scale: scale)
            // Same representation as the controller's keystroke source: an edit
            // applied to `textView.string` through NSString. Its backing store
            // decides how expensive SyntaxStripper's per-token rebuild is.
            let textView = NSTextView(usingTextLayoutManager: true)
            textView.string = nativeSource
            let source = (textView.string as NSString).replacingCharacters(in: NSRange(location: 0, length: 0), with: "")
            let length = source.utf16.count
            let lines = source.reduce(into: 0) { if $1 == "\n" { $0 += 1 } }

            var document: MarkdownListDocument!
            let listDoc = seconds { document = MarkdownListDocument(source) }

            var tokens: [Token] = []
            let tokenize = seconds { tokens = HighlightTokenizer().tokens(in: source) }

            var stripped: SyntaxStripper.Result!
            let strip = seconds { stripped = SyntaxStripper().strip(markdown: source, tokens: tokens) }

            let renderer = Self.renderer()
            var rendered: MarkdownRenderer.RenderResult!
            let render = seconds { rendered = renderer.render(source) }

            renderer.flowParagraphs = false
            let renderNoFlow = seconds { _ = renderer.render(source) }
            renderer.flowParagraphs = true

            let editingRow = document.rows[document.rows.count / 2]
            let renderEditing = seconds { _ = renderer.render(source, editingBlockRange: editingRow.range) }

            var compacted: MarkdownRenderer.RenderResult!
            let compact = seconds {
                compacted = MacListsRenderer.compact(rendered, document: document, fontSize: 16, fontFamily: .vulfMonoCode)
            }

            var rows: [MacListsTextView.ListRow] = []
            let listRows = seconds { rows = Self.listRows(source: source, document: document, map: compacted.positionMap) }

            // What a full Lists render now adds, and what one keystroke's splice costs instead.
            var presentation: MacListsPresentation!
            let buildPresentation = seconds {
                presentation = MacListsPresentation(source: source, document: document, full: rendered, display: compacted,
                                                    rawBlock: nil, recognizesFrontmatter: true)
            }
            let spliceRow = Self.middleParagraphRow(in: document)
            let rendering = MacListsPresentation.Rendering(renderer: renderer, style: MacListsRenderer.RowStyle(fontSize: 16, fontFamily: .vulfMonoCode),
                                                           imageRendering: { _ in .marker })
            _ = presentation.setRawRow(spliceRow, using: rendering)
            var spliced = source
            let keys = 10
            let splice = seconds {
                for _ in 0..<keys {
                    let location = NSMaxRange(presentation.document.rows[spliceRow].contentRange)
                    spliced = (spliced as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "k")
                    XCTAssertNotNil(presentation.edit(NSRange(location: location, length: 0), replacement: "k", newSource: spliced, using: rendering))
                }
            } / Double(keys)
            XCTAssertEqual(rows.count, document.rows.count)

            let checkboxes = rendered.taskItems.map(\.checkboxRange.location)
            let plain = NSAttributedString(string: rendered.attributedString.string,
                                           attributes: [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)])
            let taskLoopTextStorage = seconds { Self.replayTaskLoop(on: NSTextStorage(attributedString: plain), checkboxes: checkboxes) }
            let taskLoopMutable = seconds { Self.replayTaskLoop(on: NSMutableAttributedString(attributedString: plain), checkboxes: checkboxes) }

            let calls = 50
            let rowAt = seconds { for _ in 0..<calls { _ = document.row(atSourceLocation: length - 1) } } / Double(calls)
            let lookup = seconds {
                for _ in 0..<calls { _ = compacted.positionMap.renderedPosition(fromSource: length - 1) }
            } / Double(calls)

            var stripNative = "-", renderNative = "-"
            if native {
                let nativeTokens = HighlightTokenizer().tokens(in: nativeSource)
                stripNative = f(seconds { _ = SyntaxStripper().strip(markdown: nativeSource, tokens: nativeTokens) })
                renderNative = f(seconds { _ = renderer.render(nativeSource) })
            }

            report(columns([String(scale), "\(length)", "\(lines)", "\(document.rows.count)", "\(tokens.count)",
                            "\(Self.editCount(stripped.positionMap))", "\(checkboxes.count)",
                            f(listDoc), f(tokenize), f(strip), f(render), f(renderNoFlow), f(renderEditing),
                            f(compact), f(listRows), f(taskLoopTextStorage), f(taskLoopMutable),
                            f(rowAt * 1e6, digits: 1), f(lookup * 1e6, digits: 1), stripNative, renderNative,
                            f(buildPresentation), f(splice * 1000, digits: 2)]))
        }
    }

    /// The attribute traffic of `MarkdownRenderer.render` step 8 (task
    /// checkboxes), without the renderer: on an `NSTextStorage` every read after
    /// an edit re-runs lazy attribute fixing.
    private static func replayTaskLoop(on text: NSMutableAttributedString, checkboxes: [Int]) {
        let ns = text.string as NSString
        for location in checkboxes where location + 2 <= text.length {
            let existing = text.attributes(at: location, effectiveRange: nil)
            let replacement = NSMutableAttributedString(attachment: NSTextAttachment())
            replacement.append(NSAttributedString(string: "\u{200B}"))
            replacement.addAttributes(existing, range: NSRange(location: 0, length: replacement.length))
            text.replaceCharacters(in: NSRange(location: location, length: 2), with: replacement)
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            let style = (text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.headIndent = 24
            text.addAttribute(.paragraphStyle, value: style, range: line)
        }
    }

    // MARK: - Controller paths

    /// Entering Lists mode, then editing one row, through the real controller.
    /// The keystroke goes through the inline row editor exactly as typing does:
    /// `ListsInlineTextView.insertText` → `shouldChangeTextIn` → `onReplace` →
    /// the controller's `textView(_:shouldChangeTextIn:replacementString:)`.
    func testControllerEntryAndKeystroke() async throws {
        let keyCount = Int(environment["TORREY_LISTS_PERF_KEYS"] ?? "") ?? 3
        let quick = environment["TORREY_LISTS_PERF_QUICK"] == "1"
        report("controller timings (seconds); keys = each keystroke; quick=\(quick) skips finishEdit/selectRow")
        report("spliced/full = Lists actions after entry that re-rendered one row / the whole document")
        report("beginEdit2 = a second edit on another row; compose = one IME commit; undo = one keystroke's undo")
        report("provisional = entry shows a provisional state; toFull = entry to the full render installed; install = its main-actor hitch")
        report("after fallbackKey (backtick): returnKey, bracketKey, tab, move1 (one row down), moveTop (middle row to the top),")
        report("visible = rendering plain rows scrolled into view, toFull2/install2 = the full render after those")
        report(columns(["scale", "chars", "rows", "loadText", "enterLists", "provisional", "layout", "refreshRows", "toFull", "install",
                        "beginEdit", "keys", "deferred", "finishEdit", "selectRow", "beginEdit2", "compose", "undo", "toggle",
                        "fallbackKey", "returnKey", "bracketKey", "tab", "move1", "moveTop", "visible", "toFull2", "install2",
                        "spliced", "full"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let (window, controller) = Self.editor()
            defer { window.close(); controller.finishEditingSession() }
            let view = controller.listsEditor

            let loadText = seconds { controller.text = source }
            let entryStart = ContinuousClock.now
            let enter = seconds { controller.setMode(.lists) }
            let provisional = controller.listsIsProvisional
            let layout = seconds { controller.view.layoutSubtreeIfNeeded() }
            let refresh = seconds { view.listsTable.refreshRows() }
            // The full render that replaces a provisional state, off the main actor.
            await controller.settleListsRendering()
            let toFull = Self.seconds(ContinuousClock.now - entryStart)
            let install = provisional ? f(Self.seconds(controller.lastListsInstallDuration), digits: 4) : "-"
            let rowCount = view.listRows.count

            let document = MarkdownListDocument(source)
            let target = Self.middleParagraphRow(in: document)
            let splices = controller.listsSpliceCount, renders = controller.listsFullRenderCount
            let beginEdit = seconds { controller.beginEditingListRow(target) }
            let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView, "inline editor did not take focus")

            var keys: [Double] = []
            for _ in 0..<keyCount {
                keys.append(seconds { field.insertText("x", replacementRange: field.selectedRange()) })
            }
            // Run the deferred caret-scroll hop the keystroke queued.
            let deferred = seconds { RunLoop.main.run(until: Date()) }
            XCTAssertEqual(controller.text.utf16.count, source.utf16.count + keyCount)
            XCTAssertTrue(controller.text.contains(String(repeating: "x", count: keyCount)))

            var finish = "-", select = "-", beginEdit2 = "-", compose = "-", undo = "-", toggle = "-", fallback = "-"
            var returnKey = "-", bracketKey = "-", tab = "-", move1 = "-", moveTop = "-", visible = "-", toFull2 = "-", install2 = "-"
            if !quick {
                finish = f(seconds { view.onFinishListEditing?() }, digits: 4)
                select = f(seconds { controller.selectListRow(target + 1, renderedInsertion: nil) }, digits: 4)
                let other = Self.middleParagraphRow(in: document, after: target + 2)
                beginEdit2 = f(seconds { controller.beginEditingListRow(other) }, digits: 4)
                let editor = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                compose = f(seconds {
                    editor.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: editor.selectedRange())
                    editor.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
                }, digits: 4)
                editor.insertText("u", replacementRange: editor.selectedRange())
                undo = f(seconds { view.undoManager?.undo() }, digits: 4)
                view.onFinishListEditing?()
                if let task = document.rows.indices.dropFirst(document.rows.count / 2).first(where: { document.rows[$0].checkbox != nil }) {
                    toggle = f(seconds { controller.toggleListCheckbox(task) }, digits: 4)
                }
                // A backtick could open a code span reaching other rows: no one-row
                // splice. A large document shows it provisionally; a small one renders in full.
                controller.beginEditingListRow(other)
                let declined = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                fallback = f(seconds { declined.insertText("`", replacementRange: declined.selectedRange()) }, digits: 4)
                let editor2 = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                returnKey = f(seconds { editor2.insertText("\n", replacementRange: editor2.selectedRange()) }, digits: 4)
                let editor3 = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                bracketKey = f(seconds { editor3.insertText("[", replacementRange: editor3.selectedRange()) }, digits: 4)
                let editor4 = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
                tab = f(seconds { editor4.insertText("\t", replacementRange: editor4.selectedRange()) }, digits: 4)
                view.onFinishListEditing?()
                move1 = f(seconds { controller.moveListRow(other, to: other + 2) }, digits: 4)
                moveTop = f(seconds { controller.moveListRow(other, to: 0) }, digits: 4)
                if controller.listsIsProvisional {
                    // Rows the move to the top left plain, scrolled into view.
                    view.listsTable.scrollRowToVisible(other / 2)
                    controller.view.layoutSubtreeIfNeeded()
                    // Let the scroll's render of the rows it shows run.
                    for _ in 0..<5 { await Task.yield() }
                    visible = f(Self.seconds(controller.lastListsVisibleRenderDuration), digits: 4)
                    let settleStart = ContinuousClock.now
                    await controller.settleListsRendering()
                    toFull2 = f(Self.seconds(ContinuousClock.now - settleStart))
                    install2 = f(Self.seconds(controller.lastListsInstallDuration), digits: 4)
                }
            }

            report(columns([String(scale), "\(source.utf16.count)", "\(rowCount)", f(loadText), f(enter), "\(provisional)", f(layout),
                            f(refresh), f(toFull), install, f(beginEdit, digits: 4), keys.map { f($0, digits: 4) }.joined(separator: "/"), f(deferred),
                            finish, select, beginEdit2, compose, undo, toggle, fallback, returnKey, bracketKey, tab, move1, moveTop,
                            visible, toFull2, install2,
                            "\(controller.listsSpliceCount - splices)", "\(controller.listsFullRenderCount - renders)"]))
        }
    }

    // MARK: - Large-document gaps

    /// Lists actions beyond a one-row keystroke, on a large document, through
    /// the controller: moves to either end, several rows at once, changes to
    /// 5 and 50 spread-out rows, and what typing leaves in the undo stack.
    ///
    /// Each action is timed from a settled state (the full render installed),
    /// so its number is the main-actor cost of the action itself. It is then
    /// checked (the text changed as the action says; undo restores the original
    /// text, redo the changed one), and undone and redone with the same
    /// timing, so the next action starts from the original text.
    ///
    /// `counts` columns are `spliced/full/whole`: Lists splices applied, full
    /// renders on the main actor, and provisional states built whole, during
    /// that step. `provisional` is whether the state straight after the step
    /// is provisional (waiting for an off-main full render).
    func testLargeDocumentGaps() async throws {
        let keyCount = max(1, Int(environment["TORREY_LISTS_PERF_KEYS"] ?? "") ?? 50)
        report("large-document gaps: milliseconds on the main actor from a settled state; counts = spliced/full/whole")
        report(columns(["scale", "chars", "rows", "action", "k", "do", "doProvisional", "doCounts", "undo", "undoProvisional",
                        "undoCounts", "redo", "redoProvisional", "redoCounts"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let (window, controller) = Self.editor()
            defer { window.close(); controller.finishEditingSession() }
            controller.text = source
            controller.setMode(.lists)
            controller.view.layoutSubtreeIfNeeded()
            await controller.settleListsRendering()
            let document = MarkdownListDocument(source)
            let rowCount = document.rows.count
            XCTAssertEqual(controller.listsEditor.listRows.count, rowCount)
            XCTAssertFalse(controller.listsIsProvisional)

            func measure(_ action: String, k: Int = 1, select: IndexSet? = nil, _ change: () -> Void,
                         verify: (MarkdownListDocument) -> Void) async {
                await measureGap(action, k: k, scale: scale, source: source, controller: controller, select: select,
                                 change: change) { verify(MarkdownListDocument($0)) }
            }
            func text(_ document: MarkdownListDocument, row: Int) -> String {
                (document.source as NSString).substring(with: document.rows[row].range)
            }

            // 1. One row to the top and to the bottom.
            let middle = Self.middleParagraphRow(in: document)
            await measure("moveTop", { controller.moveListRow(middle, to: 0) }, verify: { moved in
                XCTAssertEqual(moved.rows.count, rowCount)
                XCTAssertEqual(text(moved, row: 0), text(document, row: middle))
            })
            let near = min(10, rowCount - 2)
            await measure("moveBottom", { controller.moveListRow(near, to: rowCount) }, verify: { moved in
                XCTAssertEqual(moved.rows.count, rowCount)
                XCTAssertEqual(text(moved, row: rowCount - 1), text(document, row: near))
            })

            // 2. Five rows spread over the document to the top.
            let moving = Self.spreadRows(in: document, count: 5)
            XCTAssertEqual(moving.count, 5)
            await measure("moveRows", k: 5, select: moving, { controller.moveListRows(moving, to: 0) }, verify: { moved in
                XCTAssertEqual(moved.rows.count, rowCount)
                for (slot, row) in moving.enumerated() { XCTAssertEqual(text(moved, row: slot), text(document, row: row)) }
            })

            // 3. Changes to k spread-out rows: list items (each qualifies for every change below).
            let ns = source as NSString
            let toDoRows = document.rows.filter { $0.listType == .toDo }.count
            let completedRows = document.rows.filter { $0.listType == .completed }.count
            let listItems = document.rows.filter { $0.kind == .listItem }.count
            for k in [5, 50] {
                let rows = Self.spreadRows(in: document, count: k) { row in
                    guard row.kind == .listItem, row.checkbox == nil, row.contentRange.length > 0 else { return false }
                    let content = ns.substring(with: row.contentRange)
                    return !(content.hasPrefix("**") && content.hasSuffix("**"))
                }
                XCTAssertEqual(rows.count, k)
                let first = rows.first ?? 0
                await measure("setListTypes", k: k, select: rows, { controller.setListTypes(rows, to: .toDo) }, verify: { changed in
                    XCTAssertEqual(changed.rows.filter { $0.listType == .toDo }.count - toDoRows, k)
                })
                await measure("setListCheckbox", k: k, select: rows, { controller.setListCheckbox(first, checked: true) }, verify: { changed in
                    XCTAssertEqual(changed.rows.filter { $0.listType == .completed }.count - completedRows, k)
                })
                await measure("resetListRow", k: k, select: rows, { controller.resetListRow(first) }, verify: { changed in
                    XCTAssertEqual(listItems - changed.rows.filter { $0.kind == .listItem }.count, k)
                })
                await measure("wrap", k: k, select: rows, { controller.toggleMarkdownWrapper("**") }, verify: { changed in
                    XCTAssertEqual(changed.source.utf16.count - source.utf16.count, 4 * k)
                })
            }
        }

        report("undo memory: typing \(keyCount) keystrokes in one row; MB = process phys_footprint (TASK_VM_INFO)")
        report("firstKey = growth by the first keystroke, raw/key and settled/key = growth over all keystrokes, per keystroke,")
        report("before/after the final render settles and free memory is returned; undoAll = every undo until the stack is empty;")
        report("stackMB = what clearing the undo and redo stacks afterwards returns; calibrationMB = what a touched 64 MB buffer reads")
        report(columns(["scale", "chars", "keys", "baseMB", "firstKeyMB", "rawPerKeyMB", "settledPerKeyMB", "keyMeanMs", "keyMaxMs",
                        "undoCalls", "undoAllMs", "stackMB", "calibrationMB"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let (window, controller) = Self.editor()
            defer { window.close(); controller.finishEditingSession() }
            controller.text = source
            controller.setMode(.lists)
            controller.view.layoutSubtreeIfNeeded()
            await controller.settleListsRendering()
            let target = Self.middleParagraphRow(in: MarkdownListDocument(source))
            controller.beginEditingListRow(target)
            let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView, "inline editor did not take focus")
            let manager = try XCTUnwrap(controller.listsEditor.undoManager)
            manager.removeAllActions()
            await controller.settleListsRendering()
            _ = malloc_zone_pressure_relief(nil, 0)
            let base = Self.footprintMegabytes()

            var raw = [base], keys: [Double] = []
            for _ in 0..<keyCount {
                autoreleasepool {
                    keys.append(seconds { field.insertText("x", replacementRange: field.selectedRange()) })
                    raw.append(Self.footprintMegabytes())
                }
            }
            XCTAssertEqual(controller.text.utf16.count, source.utf16.count + keyCount)
            await controller.settleListsRendering()
            _ = malloc_zone_pressure_relief(nil, 0)
            let settled = Self.footprintMegabytes()

            var undoCalls = 0
            let undoAll = seconds {
                while manager.canUndo, undoCalls < keyCount + 5 {
                    manager.undo()
                    undoCalls += 1
                }
            }
            XCTAssertTrue(controller.text == source, "undoing every keystroke did not restore the original text")
            await controller.settleListsRendering()
            _ = malloc_zone_pressure_relief(nil, 0)
            let beforeClearing = Self.footprintMegabytes()
            manager.removeAllActions()
            _ = malloc_zone_pressure_relief(nil, 0)
            let stack = beforeClearing - Self.footprintMegabytes()
            // The instrument itself: a touched buffer must read as its size.
            let calibration = Self.touchedBufferMegabytes(64)
            report(columns([String(scale), "\(source.utf16.count)", "\(keyCount)", f(base, digits: 1), f(raw[1] - raw[0], digits: 2),
                            f((raw[keyCount] - base) / Double(keyCount), digits: 3), f((settled - base) / Double(keyCount), digits: 3),
                            f(keys.reduce(0, +) / Double(keyCount) * 1000, digits: 2), f((keys.max() ?? 0) * 1000, digits: 2),
                            "\(undoCalls)", f(undoAll * 1000, digits: 1), f(stack, digits: 1), f(calibration, digits: 1)]))
        }
    }

    /// One Lists action from a settled state: times `change`, checks its result
    /// with `verify`, then times its undo and redo, and undoes it again.
    private func measureGap(_ action: String, k: Int, scale: Double, source: String, controller: MacEditorViewController,
                            select: IndexSet?, change: () -> Void, verify: (String) -> Void) async {
        let view = controller.listsEditor
        if let select, let first = select.first { view.setListSelection(select, primary: first) }
        let did = await gapStep(controller, change)
        let changed = controller.text
        XCTAssertFalse(changed == source, "\(action) k=\(k): the action changed nothing")
        verify(changed)
        let undo = await gapStep(controller) { view.undoManager?.undo() }
        XCTAssertTrue(controller.text == source, "\(action) k=\(k): undo did not restore the original text")
        let redo = await gapStep(controller) { view.undoManager?.redo() }
        XCTAssertTrue(controller.text == changed, "\(action) k=\(k): redo did not reapply the change")
        _ = await gapStep(controller) { view.undoManager?.undo() }
        XCTAssertTrue(controller.text == source, "\(action) k=\(k): the second undo did not restore the original text")
        await controller.settleListsRendering()
        report(columns([String(scale), "\(source.utf16.count)", "\(view.listRows.count)", action, "\(k)",
                        f(did.seconds * 1000, digits: 2), "\(did.provisional)", did.counts,
                        f(undo.seconds * 1000, digits: 2), "\(undo.provisional)", undo.counts,
                        f(redo.seconds * 1000, digits: 2), "\(redo.provisional)", redo.counts]))
    }

    /// The main-actor cost of `body`, started once the last full render is
    /// installed, and what the Lists state is straight after.
    private func gapStep(_ controller: MacEditorViewController, _ body: () -> Void) async -> (seconds: Double, provisional: Bool, counts: String) {
        // Close the undo group of the step before and run what it queued, then let the render settle.
        Self.runLoopTurn()
        await controller.settleListsRendering()
        let splices = controller.listsSpliceCount, renders = controller.listsFullRenderCount, whole = controller.listsProvisionalCount
        let elapsed = seconds(body)
        return (elapsed, controller.listsIsProvisional,
                "\(controller.listsSpliceCount - splices)/\(controller.listsFullRenderCount - renders)/\(controller.listsProvisionalCount - whole)")
    }

    /// `count` rows spread evenly over the document, each the first row from
    /// the middle of its share of the document on that `qualifies`.
    private static func spreadRows(in document: MarkdownListDocument, count: Int,
                                   qualifies: (MarkdownListDocument.Row) -> Bool = { _ in true }) -> IndexSet {
        let total = document.rows.count
        var picked = IndexSet()
        for slot in 0..<count {
            let start = total * (2 * slot + 1) / (2 * count)
            if let row = (start..<total).first(where: { !picked.contains($0) && qualifies(document.rows[$0]) }) { picked.insert(row) }
        }
        return picked
    }

    /// How much more `footprintMegabytes()` reads while a buffer of `megabytes` MB, written to, is live.
    private static func touchedBufferMegabytes(_ megabytes: Int) -> Double {
        let before = footprintMegabytes()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: megabytes << 20, alignment: 16384)
        defer { buffer.deallocate() }
        for offset in stride(from: 0, to: buffer.count, by: 4096) { buffer[offset] = 1 }
        return footprintMegabytes() - before
    }

    /// One run-loop turn (`run(until:)` is unavailable directly in async code).
    private static func runLoopTurn() { RunLoop.main.run(until: Date()) }

    /// The process's `phys_footprint` in MB, read after a run-loop turn inside an autorelease pool.
    private static func footprintMegabytes() -> Double {
        autoreleasepool {
            RunLoop.main.run(until: Date())
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
        }
    }

    /// What one keystroke's splice costs, piece by piece: the model splice and
    /// what the editor does around it, each repeated on the same large document.
    func testKeystrokeBreakdown() async throws {
        let repeats = Int(environment["TORREY_LISTS_PERF_KEYS"] ?? "") ?? 20
        report("keystroke breakdown (milliseconds per keystroke, mean of \(repeats))")
        report(columns(["scale", "sourceCopy", "presentationEdit", "rowRender", "mapSplice", "stringEquality", "displayCopy",
                        "storageEdit", "didChangeText", "listRowsAssign", "setSelection", "caretReport", "controllerKey"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let document = MarkdownListDocument(source)
            let target = Self.middleParagraphRow(in: document)
            let model = SpliceModel(source, raw: target)
            let rendering = SpliceModel.makeRendering()
            var current = source
            var edits: [(NSRange, String)] = []
            let sourceCopy = milliseconds(repeats) {
                let location = NSMaxRange(model.presentation.document.rows[target].contentRange)
                current = (current as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "k")
                edits.append((NSRange(location: location, length: 0), current))
            }
            var presentation = model.presentation
            var sources: [String] = [source]
            for _ in edits.indices {
                let location = NSMaxRange(presentation.document.rows[target].contentRange)
                sources.append((sources.last! as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "k"))
            }
            var index = 0
            let presentationEdit = milliseconds(repeats) {
                let location = NSMaxRange(presentation.document.rows[target].contentRange)
                index += 1
                _ = presentation.edit(NSRange(location: location, length: 0), replacement: "k", newSource: sources[index], using: rendering)
            }
            XCTAssertTrue(presentation.isAuthoritative)
            let row = model.presentation.document.rows[target]
            let window = (source as NSString).substring(with: row.range)
            let rowRender = milliseconds(repeats) {
                _ = rendering.renderer.render(window, editingBlockRange: NSRange(location: 0, length: (window as NSString).length),
                                              parsed: MarkdownImageParser.ParsedSource(window, literalRanges: [], blockLiteralRanges: [], references: []))
            }
            var map = model.presentation.map
            let middle = map.editCount(inStage: 0) / 2
            let mapSplice = milliseconds(repeats) {
                map.splice(stage: 0, replacingEditsAt: middle..<middle, with: [], shiftingLaterBy: 1)
                map.splice(stage: 1, replacingEditsAt: (target + 1)..<(target + 1), with: [], shiftingLaterBy: 1)
            }
            let edited = sources[1]
            var unequal = 0
            let stringEquality = milliseconds(repeats) { if source != edited { unequal += 1 } }

            var deferredOnly = 0.0
            let (window2, controller) = Self.editor()
            defer { window2.close(); controller.finishEditingSession() }
            controller.text = source
            controller.setMode(.lists)
            controller.view.layoutSubtreeIfNeeded()
            // Time splices on the full render, not on a provisional state.
            await controller.settleListsRendering()
            controller.beginEditingListRow(target)
            let view = controller.listsEditor
            var display = ""
            let displayCopy = milliseconds(repeats) { display = view.string }
            XCTAssertFalse(display.isEmpty)
            let storage = try XCTUnwrap(view.textStorage)
            let rowRange = view.listRows[target].range
            let replacement = storage.attributedSubstring(from: rowRange)
            let storageEdit = milliseconds(repeats) {
                storage.beginEditing()
                storage.replaceCharacters(in: rowRange, with: replacement)
                storage.endEditing()
            }
            let didChange = milliseconds(repeats) { view.didChangeText() }
            let rows = view.listRows
            let listRowsAssign = milliseconds(repeats) { view.listRows = rows }
            let caret = NSRange(location: NSMaxRange(rowRange), length: 0)
            let setSelection = milliseconds(repeats) { view.setSelectedRange(caret) }
            let caretReport = milliseconds(repeats) { view.syncListInlineEditor() }
            let field = try XCTUnwrap(window2.firstResponder as? ListsInlineTextView)
            let controllerKey = milliseconds(repeats) { field.insertText("k", replacementRange: field.selectedRange()) }
            let deferredAfterKey = milliseconds(repeats) {
                field.insertText("k", replacementRange: field.selectedRange())
                let start = ContinuousClock.now
                RunLoop.main.run(until: Date())
                let elapsed = ContinuousClock.now - start
                deferredOnly += Double(elapsed.components.attoseconds) / 1e15
            } - controllerKey
            var redraw = 0.0
            _ = milliseconds(repeats) {
                view.listRows = view.listRows
                let start = ContinuousClock.now
                RunLoop.main.run(until: Date())
                let elapsed = ContinuousClock.now - start
                redraw += Double(elapsed.components.attoseconds) / 1e15
            }
            report("LISTSPERF-DETAIL run loop after only a listRows assignment \(f(redraw / Double(repeats))) ms")
            let scroll = milliseconds(repeats) { view.scrollRangeToVisible(view.selectedRange()) }
            let focus = milliseconds(repeats) { view.focusListInlineEditor() }
            let sync = milliseconds(repeats) { view.syncListInlineEditor() }
            report("LISTSPERF-DETAIL scale \(scale): deferred per key \(f(deferredOnly / Double(repeats))) ms (key+deferred minus key \(f(deferredAfterKey))), scrollRangeToVisible \(f(scroll)), focusInlineEditor \(f(focus)), syncInlineEditor \(f(sync))")
            report(columns([String(scale), f(sourceCopy), f(presentationEdit), f(rowRender), f(mapSplice), f(stringEquality),
                            f(displayCopy), f(storageEdit), f(didChange), f(listRowsAssign), f(setSelection), f(caretReport),
                            f(controllerKey)]))
        }
    }

    private func milliseconds(_ repeats: Int, _ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        for _ in 0..<repeats { try body() }
        let elapsed = ContinuousClock.now - start
        return (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18) * 1000 / Double(repeats)
    }

    /// One entry and one keystroke with `perfPhase` markers between them, for
    /// counting calls under lldb.
    func testCallCounts() throws {
        let source = LargeMarkdownFixture.document(scale: scales.first ?? 0.01)
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = source
        perfPhase("entry-begin")
        controller.setMode(.lists)
        controller.view.layoutSubtreeIfNeeded()
        perfPhase("entry-end")
        controller.beginEditingListRow(Self.middleParagraphRow(in: MarkdownListDocument(source)))
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        perfPhase("key-begin")
        field.insertText("x", replacementRange: field.selectedRange())
        perfPhase("key-end")
    }

    @inline(never) private func perfPhase(_ name: String) { report("PHASE \(name)") }

    // MARK: - Profiling loop

    /// A long-running loop for `sample`/`xctrace`. Set `TORREY_LISTS_PERF_PROFILE`
    /// to `entry`, `keystroke`, or `render` (the bare renderer on a native
    /// Swift `String`); it uses the first scale. Prints
    /// `LISTSPERF PROFILE-BEGIN` once set-up is done and writes the process id
    /// to `TORREY_LISTS_PERF_MARKER` (when set) so a sampler can attach.
    func testProfileLoop() throws {
        guard let phase = environment["TORREY_LISTS_PERF_PROFILE"] else { throw XCTSkip("Set TORREY_LISTS_PERF_PROFILE") }
        let iterations = Int(environment["TORREY_LISTS_PERF_ITERATIONS"] ?? "") ?? 5
        let source = LargeMarkdownFixture.document(scale: scales.first ?? 0.05)
        let (window, controller) = Self.editor()
        defer { window.close(); controller.finishEditingSession() }
        controller.text = source
        if phase == "keystroke" {
            controller.setMode(.lists)
            controller.view.layoutSubtreeIfNeeded()
            controller.beginEditingListRow(Self.middleParagraphRow(in: MarkdownListDocument(source)))
        }
        let field = window.firstResponder as? ListsInlineTextView
        let pid = ProcessInfo.processInfo.processIdentifier
        report("PROFILE-BEGIN pid=\(pid) phase=\(phase) chars=\(source.utf16.count)")
        // `swift test` forwards output only when the run ends, so a sampler
        // waits for this file instead.
        if let marker = environment["TORREY_LISTS_PERF_MARKER"] {
            try "\(pid)".write(toFile: marker, atomically: true, encoding: .utf8)
        }
        for index in 0..<iterations {
            let time = seconds {
                if phase == "render" {
                    _ = Self.renderer().render(source)
                } else if phase == "keystroke", let field {
                    field.insertText("k", replacementRange: field.selectedRange())
                } else {
                    // Leave Lists between iterations only, so one iteration
                    // profiles nothing but entry.
                    if index > 0 { controller.setMode(.text) }
                    controller.setMode(.lists)
                    controller.view.layoutSubtreeIfNeeded()
                }
            }
            report("PROFILE-ITER \(index) \(f(time))")
        }
        report("PROFILE-END")
    }

    // MARK: - Helpers

    private static func editor() -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        // Pin the standard look so host UserDefaults never change results.
        controller.listsEditor.listsTable.rowStyle = .standard
        // `TORREY_LISTS_PERF_THRESHOLD` times either side of the provisional threshold.
        if let threshold = ProcessInfo.processInfo.environment["TORREY_LISTS_PERF_THRESHOLD"].flatMap(Int.init) {
            controller.listsProvisionalThreshold = threshold
        }
        return (window, controller)
    }

    /// A renderer configured like `MacEditorViewController`'s defaults.
    private static func renderer() -> MarkdownRenderer {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 16
        renderer.fontFamily = .vulfMonoCode
        renderer.lineSpacing = 4
        renderer.headerSizes = true
        renderer.flowParagraphs = true
        renderer.laysOutTableGrids = false  // as the editor's renderer in Lists mode
        return renderer
    }

    /// Mirrors `MacEditorViewController.updateListsRows(source:map:)`.
    private static func listRows(source: String, document: MarkdownListDocument, map: PositionMap) -> [MacListsTextView.ListRow] {
        let ns = source as NSString
        return document.rows.map { row in
            let start = map.renderedPosition(fromSource: row.contentRange.location)
            let end = map.renderedPosition(fromSource: NSMaxRange(row.contentRange))
            let label = String(ns.substring(with: row.range).prefix(100)).replacingOccurrences(of: "\n", with: " ")
            return MacListsTextView.ListRow(range: NSRange(location: start, length: max(0, end - start)),
                                           label: label, isChecked: row.checkbox == nil ? nil : row.isChecked,
                                           marker: row.marker, headingLevel: row.headingLevel)
        }
    }

    private static func middleParagraphRow(in document: MarkdownListDocument, after start: Int? = nil) -> Int {
        let middle = start ?? document.rows.count / 2
        return document.rows.indices.dropFirst(middle).first { document.rows[$0].kind == .paragraph } ?? middle
    }

    /// The number of edits in a single-stage map, read reflectively.
    private static func editCount(_ map: PositionMap) -> Int {
        guard let edits = Mirror(reflecting: map).children.first(where: { $0.label == "edits" })?.value else { return -1 }
        return Mirror(reflecting: edits).children.count
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private func f(_ value: Double, digits: Int = 3) -> String { String(format: "%.\(digits)f", value) }
    private func columns(_ values: [String]) -> String { values.joined(separator: "\t") }
    private func report(_ line: String) { FileHandle.standardError.write(Data(("LISTSPERF " + line + "\n").utf8)) }
}
#endif
