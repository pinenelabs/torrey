#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Opt-in timings for Text, Highlight and Render mode on large documents,
/// through the real `MacEditorViewController`. Skipped unless
/// `TORREY_EDITOR_PERF=1`. Doc sizes come from `TORREY_EDITOR_PERF_SCALES`
/// (fractions of the ~2 MB fixture, default `0.05,0.25`).
///
///     TORREY_EDITOR_PERF=1 TORREY_EDITOR_PERF_SCALES=0.05,0.25 \
///         swift test -c release -Xswiftc -enable-testing --filter EditorPerformanceTests/testModeTimings
///
/// `TORREY_EDITOR_PERF_KEYS` sets the keystrokes per mode (default 3).
/// `TORREY_EDITOR_PERF_RAW=0` hides the active block's syntax in Render
/// (`showSyntaxForActiveBlock = false`); the default `1` shows it, as the
/// controller does.
///
/// Every line of results starts with `EDITORPERF` for easy filtering.
@MainActor final class EditorPerformanceTests: XCTestCase {
    private nonisolated var environment: [String: String] { ProcessInfo.processInfo.environment }

    private var scales: [Double] {
        (environment["TORREY_EDITOR_PERF_SCALES"] ?? "0.05,0.25")
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    private var keyCount: Int { Int(environment["TORREY_EDITOR_PERF_KEYS"] ?? "") ?? 3 }
    private var showsRawBlock: Bool { environment["TORREY_EDITOR_PERF_RAW"] != "0" }

    override func setUpWithError() throws {
        if name.contains("testRenderTypingAtEOF") { return }
        try XCTSkipUnless(environment["TORREY_EDITOR_PERF"] == "1", "Set TORREY_EDITOR_PERF=1 to run editor performance timings.")
    }

    /// Copy a local performance fixture to EOF-benchmark-input.txt at the package
    /// root for this opt-in benchmark. Only timing and size leave the harness.
    func testRenderTypingAtEOF() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let input = root.appendingPathComponent("EOF-benchmark-input.txt")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: input.path), "Supply the EOF benchmark fixture")
        let source = try String(contentsOf: input, encoding: .utf8)
        for trial in 1...3 {
            let (window, controller) = Self.editor(showsRawBlock: false)
            defer { window.close(); controller.finishEditingSession() }
            controller.text = source
            controller.setMode(.render)
            window.orderFront(nil)
            let editor = controller.listsEditor
            XCTAssertTrue(window.makeFirstResponder(editor))
            controller.goToSourceLocation(source.utf16.count)
            settle(controller)
            var totals: [Double] = [], handlers: [Double] = []
            let before = controller.renderCount
            for key in 1...20 {
                let begin = ContinuousClock.now
                editor.insertText("x", replacementRange: editor.selectedRange())
                handlers.append(Self.seconds(.now - begin))
                settle(controller)
                window.displayIfNeeded()
                CATransaction.flush()
                totals.append(Self.seconds(.now - begin))
                XCTAssertEqual(controller.sourceInsertionLocation, source.utf16.count + key)
            }
            XCTAssertTrue(controller.text == source + String(repeating: "x", count: 20))
            report("EOF trial=\(trial) bytes=\(source.utf8.count) fullRenders=\(controller.renderCount - before) handler=\(percentiles(handlers)) total=\(percentiles(totals)) first=\(f(totals[0], digits: 4))")
        }
    }

    // MARK: - Mode timings

    /// Loading, typing, caret moves and mode switches in Text, Highlight and
    /// Render, through the controller. Keystrokes go through
    /// `NSTextView.insertText` exactly as typing does, at the end of a prose
    /// line near the middle of the document. Between timed steps the run loop
    /// and a display pass are settled (untimed) so no step pays for another's
    /// deferred work.
    func testModeTimings() throws {
        let keys = keyCount
        report("mode timings (seconds); raw=\(showsRawBlock) (showSyntaxForActiveBlock), keys=\(keys) per mode")
        report("keys = each insertText; display = layoutSubtreeIfNeeded + displayIfNeeded right after the keys; deferred = the run-loop")
        report("pass after that (deferred hops; a run-loop pass also runs the window's layout/display cycle, so display goes first)")
        report("*Layout = the display pass after a setMode; debApply/debWall = debounced Highlight main-actor apply / last key to applied")
        report("(none = no debounced pass scheduled); caretNear/Far/Back = Render goToSourceLocation to the next paragraph / 3/4 down /")
        report("back, as move/display; X2Y = setMode from X to Y (R/H/T), X2Y.layout = the display pass after it")
        report(columns(["scale", "chars", "loadText",
                        "textKeys", "textDisplay", "textDeferred",
                        "enterHighlight", "highlightLayout", "highlightKeys", "highlightDisplay", "highlightDeferred",
                        "debApply", "debWall",
                        "enterRender", "renderLayout", "renderKeys", "renderDisplay", "renderDeferred",
                        "caretNear", "caretFar", "caretBack",
                        "R2H", "R2H.layout", "H2T", "H2T.layout", "T2R", "T2R.layout", "R2T", "R2T.layout"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let length = source.utf16.count
            let (target, near, far) = try Self.caretTargets(in: source)
            let (window, controller) = Self.editor(showsRawBlock: showsRawBlock)
            defer { window.close(); controller.finishEditingSession() }
            let textView = controller.listsEditor

            /// The source after `count` keystrokes, all at the end of the target line.
            func expected(_ count: Int) -> String {
                (source as NSString).replacingCharacters(in: NSRange(location: target, length: 0),
                                                         with: String(repeating: "x", count: count))
            }
            func checkText(_ count: Int, _ phase: String) {
                let text = controller.text
                XCTAssertEqual(text.utf16.count, length + count, "\(phase): length after \(count) keystrokes")
                XCTAssertTrue(text == expected(count), "\(phase): keystrokes did not land at the end of the target line")
            }

            // Text
            let loadText = seconds { controller.text = source }
            XCTAssertTrue(window.makeFirstResponder(textView))
            controller.goToSourceLocation(target)
            settle(controller)
            XCTAssertEqual(textView.selectedRange(), NSRange(location: target, length: 0))
            let textKeys = typeKeys(keys, into: textView)
            let textDisplay = seconds { display(controller) }
            let textDeferred = seconds { RunLoop.main.run(until: Date()) }
            checkText(keys, "Text")

            // Highlight
            settle(controller)
            let enterHighlight = seconds { controller.setMode(.highlight) }
            let highlightLayout = seconds { display(controller) }
            settle(controller)
            controller.goToSourceLocation(target + keys)
            settle(controller)
            XCTAssertEqual(controller.sourceInsertionLocation, target + keys, "Highlight caret")
            let debouncedBefore = controller.debouncedHighlightCount
            let highlightKeys = typeKeys(keys, into: textView)
            let lastKey = ContinuousClock.now
            let highlightDisplay = seconds { display(controller) }
            let highlightDeferred = seconds { RunLoop.main.run(until: Date()) }
            // The debounced pass (0.2 s, then a main-queue apply). Plain typing
            // may not schedule one; then only wait out the debounce briefly.
            let timeout = controller.isDebouncedHighlightPending ? 10.0 : 0.5
            let deadline = Date().addingTimeInterval(timeout)
            while controller.debouncedHighlightCount == debouncedBefore, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            var debApply = "none", debWall = "none"
            if controller.debouncedHighlightCount > debouncedBefore {
                debWall = f(Self.seconds(ContinuousClock.now - lastKey), digits: 4)
                debApply = f(Self.seconds(controller.lastDebouncedHighlightDuration), digits: 4)
            } else if timeout > 1 {
                XCTFail("a scheduled debounced Highlight pass did not apply within \(timeout) s")
            }
            checkText(2 * keys, "Highlight")

            // Render
            settle(controller)
            let enterRender = seconds { controller.setMode(.render) }
            let renderLayout = seconds { display(controller) }
            settle(controller)
            controller.goToSourceLocation(target + 2 * keys)
            settle(controller)
            XCTAssertEqual(controller.sourceInsertionLocation, target + 2 * keys, "Render caret")
            let renderKeys = typeKeys(keys, into: textView)
            let renderDisplay = seconds { display(controller) }
            let renderDeferred = seconds { RunLoop.main.run(until: Date()) }
            checkText(3 * keys, "Render")

            // Render caret moves (a new editing block re-renders when its syntax shows).
            let shift = 3 * keys
            settle(controller)
            var caretMoves: [String] = []
            for (destination, name) in [(near, "near"), (far, "far"), (target, "back")] {
                let move = seconds { controller.goToSourceLocation(destination + shift) }
                let redraw = seconds { display(controller) }
                settle(controller)
                XCTAssertEqual(controller.sourceInsertionLocation, destination + shift, "Render caret \(name)")
                caretMoves.append(f(move, digits: 4) + "/" + f(redraw, digits: 4))
            }
            checkText(shift, "Render caret moves")

            // Mode switches
            var switches: [String] = []
            for mode in [EditorMode.highlight, .text, .render, .text] {
                let change = seconds { controller.setMode(mode) }
                let layout = seconds { display(controller) }
                settle(controller)
                switches += [f(change), f(layout)]
            }
            checkText(shift, "Mode switches")

            report(columns([String(scale), "\(length)", f(loadText),
                            keyCells(textKeys), f(textDisplay, digits: 4), f(textDeferred, digits: 4),
                            f(enterHighlight), f(highlightLayout), keyCells(highlightKeys), f(highlightDisplay, digits: 4),
                            f(highlightDeferred, digits: 4), debApply, debWall,
                            f(enterRender), f(renderLayout), keyCells(renderKeys), f(renderDisplay, digits: 4),
                            f(renderDeferred, digits: 4)] + caretMoves + switches))
        }
    }

    // MARK: - Undo and redo

    /// Text and Highlight: `TORREY_EDITOR_PERF_KEYS` (default 20) keystrokes,
    /// each its own undo group, then that many undos and that many redos,
    /// each timed (total and the slowest one).
    ///
    ///     TORREY_EDITOR_PERF=1 TORREY_EDITOR_PERF_SCALES=1.0 swift test -c release -Xswiftc -enable-testing \
    ///         --filter EditorPerformanceTests/testUndoRedoTimings
    func testUndoRedoTimings() throws {
        let keys = Int(environment["TORREY_EDITOR_PERF_KEYS"] ?? "") ?? 20
        report("undo/redo timings (seconds); keys=\(keys), each its own undo group; total and max of the undos and of the redos")
        report(columns(["scale", "chars", "mode", "undoTotal", "undoMax", "redoTotal", "redoMax"]))
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let (target, _, _) = try Self.caretTargets(in: source)
            for mode in [EditorMode.text, .highlight] {
                let (window, controller) = Self.editor(showsRawBlock: showsRawBlock)
                defer { window.close(); controller.finishEditingSession() }
                let textView = controller.listsEditor
                controller.text = source
                controller.setMode(mode)
                XCTAssertTrue(window.makeFirstResponder(textView))
                controller.goToSourceLocation(target)
                settle(controller)
                for _ in 0..<keys {
                    textView.insertText("x", replacementRange: textView.selectedRange())
                    // A run-loop pass ends the event's undo group.
                    settle(controller)
                }
                let typed = controller.text
                XCTAssertEqual(typed.utf16.count, source.utf16.count + keys)
                let undo = try XCTUnwrap(textView.undoManager)
                var undos: [Double] = [], redos: [Double] = []
                for _ in 0..<keys {
                    undos.append(seconds { undo.undo() })
                    settle(controller)
                }
                XCTAssertTrue(controller.text == source, "\(mode): undo restores the source")
                for _ in 0..<keys {
                    redos.append(seconds { undo.redo() })
                    settle(controller)
                }
                XCTAssertTrue(controller.text == typed, "\(mode): redo restores the typed source")
                report(columns([String(scale), "\(source.utf16.count)", "\(mode)",
                                f(undos.reduce(0, +), digits: 4), f(undos.max() ?? 0, digits: 4),
                                f(redos.reduce(0, +), digits: 4), f(redos.max() ?? 0, digits: 4)]))
            }
        }
    }

    // MARK: - Text and Highlight keystroke percentiles

    /// Text and Highlight keystrokes (window splices) by position in the
    /// document — near the top, the middle and the end — first with only the
    /// viewport laid out, then after the whole document was laid out (as a
    /// scroll-through leaves it: TextKit then shifts every cached
    /// element after an edit). Then keys the splice declines (a bracket, a
    /// fence typed into prose, Return on a code fence line), which large documents show
    /// provisionally, and the install of the full pass made off the main
    /// actor (`install` = main-actor time, `units` = code units replaced),
    /// with only the viewport laid out and after the whole document was.
    ///
    ///     TORREY_EDITOR_PERF=1 TORREY_EDITOR_PERF_SCALES=0.25,1.0 swift test -c release -Xswiftc -enable-testing \
    ///         --filter EditorPerformanceTests/testSpliceKeystrokes
    ///
    /// `TORREY_EDITOR_PERF_KEYS` sets the keys per position (default 20).
    /// Seconds; key = `insertText`, display = the layout and display pass after it.
    func testSpliceKeystrokes() async throws {
        let keys = Int(environment["TORREY_EDITOR_PERF_KEYS"] ?? "") ?? 20
        report("splice keystrokes (seconds): key = insertText p50/p95/max, display = layout+display after each key p50/p95,")
        report("splices = keys spliced; layout = viewport (only the viewport laid out) or full (whole document laid out first)")
        report(columns(["scale", "chars", "mode", "layout", "position", "key.p50", "key.p95", "key.max", "display.p50", "display.p95", "splices"]))
        var declineLines: [String] = []
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let length = source.utf16.count
            for mode in [EditorMode.highlight, .text] {
                let (window, controller) = Self.editor(showsRawBlock: showsRawBlock)
                defer { window.close(); controller.finishEditingSession() }
                let textView = controller.listsEditor
                // Purges are measured on their own below, not when changes stop.
                controller.elementCachePurgeDelay = nil
                controller.text = source
                controller.setMode(mode)
                XCTAssertTrue(window.makeFirstResponder(textView))
                settle(controller)
                for layout in ["viewport", "full"] {
                    if layout == "full", let manager = textView.textLayoutManager, let content = manager.textContentManager {
                        manager.ensureLayout(for: content.documentRange)
                        settle(controller)
                    }
                    for (name, fraction) in [("top", 0.05), ("middle", 0.5), ("end", 0.95)] {
                        // The end of a prose line there, in the text as typed so far.
                        let current = controller.text
                        let ends = Self.proseLineEnds(in: current)
                        let at = Int(Double(current.utf16.count) * fraction)
                        controller.goToSourceLocation(ends.first { $0 >= at } ?? ends[ends.count - 1])
                        settle(controller)
                        let spliced = controller.highlightSpliceCount
                        var keyTimes: [Double] = [], displayTimes: [Double] = []
                        for _ in 0..<keys {
                            keyTimes.append(seconds { textView.insertText("x", replacementRange: textView.selectedRange()) })
                            displayTimes.append(seconds { display(controller) })
                            runLoopOnce()
                        }
                        report(columns([String(scale), "\(length)", "\(mode)", layout, name] + percentiles(keyTimes)
                                       + Array(percentiles(displayTimes).prefix(2)) + ["\(controller.highlightSpliceCount - spliced)/\(keys)"]))
                    }
                    // Declined keys (and compositions) at the middle, each settled before the next.
                    declineLines += await declinedKeys(scale: scale, mode: mode, layout: layout, controller: controller)
                }
                // The element-cache purge after the full layout, then keys at the top again.
                if let manager = textView.textLayoutManager, let content = manager.textContentManager {
                    manager.ensureLayout(for: content.documentRange)
                    settle(controller)
                }
                let purge = controller.purgeTextElementCache().map(Self.seconds) ?? -1
                let purgeDisplay = seconds { display(controller) }
                settle(controller)
                let current = controller.text
                let ends = Self.proseLineEnds(in: current)
                controller.goToSourceLocation(ends.first { $0 >= current.utf16.count / 20 } ?? ends[0])
                settle(controller)
                var keyTimes: [Double] = []
                for _ in 0..<keys {
                    keyTimes.append(seconds { textView.insertText("x", replacementRange: textView.selectedRange()) })
                    display(controller)
                    runLoopOnce()
                }
                report(columns([String(scale), "\(length)", "\(mode)", "purged", "top"] + percentiles(keyTimes)
                               + ["purge \(f(purge, digits: 4))", "display \(f(purgeDisplay, digits: 4))", "-"]))
            }
        }
        report("declined keys (seconds): key = insertText, display = the pass after it, path = provisional or full (synchronous),")
        report("install = main-actor install of the off-main full pass, units = code units it replaced, installDisplay = the pass")
        report("after it, settled = wall time from the key's end to the install (debounce 0.3 s + the off-main pass)")
        report(columns(["scale", "mode", "layout", "key", "key", "display", "path", "install", "units", "installDisplay", "settled"]))
        for line in declineLines { report(line) }
    }

    /// Keys the splice declines, typed at the middle of `controller`'s text,
    /// and compositions; each settles (its full pass installs) before the next.
    private func declinedKeys(scale: Double, mode: EditorMode, layout: String, controller: MacEditorViewController) async -> [String] {
        let textView = controller.listsEditor
        let text = controller.text as NSString
        let middle = text.length / 2
        let prose = Self.proseLineEnds(in: controller.text).first { $0 >= middle } ?? middle
        var keys: [(String, Int, String)] = [("bracket", prose, "["), ("fence", prose, "```"), ("compose", prose, "日本"), ("compose[", prose, "[")]
        let fence = text.range(of: "```", options: [], range: NSRange(location: middle, length: text.length - middle))
        if fence.location != NSNotFound {
            // Return at the end of a fence line (code blocks are hazards).
            var lineEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: fence)
            keys.append(("code-return", lineEnd, "\n"))
        }
        var lines: [String] = []
        for (name, location, key) in keys {
            controller.goToSourceLocation(location)
            settle(controller)
            let provisional = controller.highlightProvisionalCount, installs = controller.highlightInstallCount
            let spliced = controller.highlightSpliceCount
            let keyTime = seconds {
                if name.hasPrefix("compose") {
                    textView.setMarkedText(key, selectedRange: NSRange(location: key.utf16.count, length: 0), replacementRange: textView.selectedRange())
                    textView.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
                } else {
                    textView.insertText(key, replacementRange: textView.selectedRange())
                }
            }
            let displayTime = seconds { display(controller) }
            let path = controller.highlightSpliceCount > spliced ? "splice"
                : controller.highlightProvisionalCount > provisional ? "provisional" : "full"
            let wall = ContinuousClock.now
            await controller.settleHighlightStyling()
            let settleWall = Self.seconds(ContinuousClock.now - wall)
            let installed = controller.highlightInstallCount > installs
            let installDisplay = seconds { display(controller) }
            lines.append(columns([String(scale), "\(mode)", layout, name, f(keyTime, digits: 4), f(displayTime, digits: 4), path,
                                  installed ? f(Self.seconds(controller.lastHighlightInstallDuration), digits: 4) : "none",
                                  installed ? "\(controller.lastHighlightInstallLength)" : "-",
                                  f(installDisplay, digits: 4), installed ? f(settleWall, digits: 3) : "-"]))
            settle(controller)
        }
        return lines
    }

    // MARK: - Render keystroke and caret-move percentiles

    /// Render keystrokes (window splices) and caret moves into another block
    /// (raw-block splices) by position in the document — near the top, the
    /// middle and the end — first with only the viewport laid out, then after
    /// the whole document was laid out (as a scroll-through leaves it), then after purging TextKit's element cache. Then keys the splice
    /// declines (a bracket, a fence typed into prose, a character the fonts
    /// lack, Return on a code fence line), which render in full.
    ///
    ///     TORREY_EDITOR_PERF=1 TORREY_EDITOR_PERF_SCALES=0.25,1.0 swift test -c release -Xswiftc -enable-testing \
    ///         --filter EditorPerformanceTests/testRenderSpliceKeystrokes
    ///
    /// `TORREY_EDITOR_PERF_KEYS` sets the keys and moves per position (default 20).
    /// Seconds; key = `insertText`, move = `goToSourceLocation` to the next (or
    /// previous) prose paragraph, display = the layout and display pass after it.
    func testRenderSpliceKeystrokes() throws {
        let keys = Int(environment["TORREY_EDITOR_PERF_KEYS"] ?? "") ?? 20
        report("render splices (seconds): key = insertText p50/p95/max, move = caret into the next or previous paragraph p50/p95/max,")
        report("display = layout+display after each p50/p95; layout = viewport, full (whole document laid out first), purged (full, then purged)")
        report(columns(["scale", "chars", "layout", "position", "key.p50", "key.p95", "key.max", "display.p50", "display.p95", "keys spliced",
                        "move.p50", "move.p95", "move.max", "mdisplay.p50", "mdisplay.p95", "moves spliced", "storage.p50"]))
        var declineLines: [String] = []
        for scale in scales {
            let source = LargeMarkdownFixture.document(scale: scale)
            let length = source.utf16.count
            let (window, controller) = Self.editor(showsRawBlock: showsRawBlock)
            defer { window.close(); controller.finishEditingSession() }
            let textView = controller.listsEditor
            // Purges are measured on their own below, not when changes stop.
            controller.elementCachePurgeDelay = nil
            controller.text = source
            controller.setMode(.render)
            XCTAssertTrue(window.makeFirstResponder(textView))
            settle(controller)
            let layouts = environment["TORREY_EDITOR_PERF_RENDER_LAYOUTS"].map { $0.split(separator: ",").map(String.init) } ?? ["viewport", "full", "purged"]
            for layout in layouts {
                if layout == "purged-viewport" {
                    let purge = controller.purgeTextElementCache().map(Self.seconds) ?? -1
                    report(columns([String(scale), "\(length)", "purge", "-", f(purge, digits: 4)]))
                    settle(controller)
                }
                if layout == "full" || layout == "purged", let manager = textView.textLayoutManager, let content = manager.textContentManager {
                    manager.ensureLayout(for: content.documentRange)
                    settle(controller)
                }
                if layout == "purged" {
                    let purge = controller.purgeTextElementCache().map(Self.seconds) ?? -1
                    report(columns([String(scale), "\(length)", "purge", "-", f(purge, digits: 4)]))
                    settle(controller)
                }
                for (name, fraction) in [("top", 0.05), ("middle", 0.5), ("end", 0.95)] {
                    let current = controller.text
                    let ends = Self.proseLineEnds(in: current)
                    let index = ends.firstIndex { $0 >= Int(Double(current.utf16.count) * fraction) } ?? (ends.count - 2)
                    let target = ends[min(index, ends.count - 2)]
                    controller.goToSourceLocation(target)
                    settle(controller)
                    let spliced = controller.renderSpliceCount
                    var keyTimes: [Double] = [], displayTimes: [Double] = [], storageTimes: [Double] = []
                    for _ in 0..<keys {
                        keyTimes.append(seconds { textView.insertText("x", replacementRange: textView.selectedRange()) })
                        storageTimes.append(Self.seconds(controller.lastRenderSpliceStorageDuration))
                        displayTimes.append(seconds { display(controller) })
                        runLoopOnce()
                    }
                    let keysSpliced = controller.renderSpliceCount - spliced
                    // Caret moves between this paragraph and the next one (each a raw-block change).
                    let moved = controller.renderRawBlockSpliceCount
                    var moveTimes: [Double] = [], moveDisplays: [Double] = []
                    for move in 0..<keys {
                        let text = controller.text
                        let lineEnds = Self.proseLineEnds(in: text)
                        let here = lineEnds.firstIndex { $0 >= controller.sourceInsertionLocation } ?? 0
                        let next = move % 2 == 0 ? min(here + 1, lineEnds.count - 1) : max(here - 1, 0)
                        moveTimes.append(seconds { controller.goToSourceLocation(lineEnds[next]) })
                        moveDisplays.append(seconds { display(controller) })
                        runLoopOnce()
                    }
                    report(columns([String(scale), "\(length)", layout, name] + percentiles(keyTimes)
                                   + Array(percentiles(displayTimes).prefix(2)) + ["\(keysSpliced)/\(keys)"]
                                   + percentiles(moveTimes) + Array(percentiles(moveDisplays).prefix(2))
                                   + ["\(controller.renderRawBlockSpliceCount - moved)/\(keys)", percentiles(storageTimes)[0]]))
                }
                if layout == "viewport" || layout == "full" { declineLines += renderDeclinedKeys(scale: scale, layout: layout, controller: controller) }
            }
            print("EDITORPERF render \(scale) declines \(controller.renderDeclines) moves \(controller.renderRawBlockDeclines)")
        }
        report("declined Render keys (seconds): key = insertText (a full render), display = the pass after it")
        report(columns(["scale", "layout", "key", "key", "display", "path"]))
        for line in declineLines { report(line) }
    }

    /// Keys a Render splice declines, typed at the middle of `controller`'s text.
    private func renderDeclinedKeys(scale: Double, layout: String, controller: MacEditorViewController) -> [String] {
        let textView = controller.listsEditor
        let text = controller.text as NSString
        let middle = text.length / 2
        let prose = Self.proseLineEnds(in: controller.text).first { $0 >= middle } ?? middle
        var keys: [(String, Int, String)] = [("bracket", prose, "["), ("fence", prose, "```"), ("fallback", prose, "日")]
        let fence = text.range(of: "```", options: [], range: NSRange(location: middle, length: text.length - middle))
        if fence.location != NSNotFound {
            var lineEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: fence)
            keys.append(("code-return", lineEnd, "\n"))
        }
        var lines: [String] = []
        for (name, location, key) in keys {
            controller.goToSourceLocation(location)
            settle(controller)
            let spliced = controller.renderSpliceCount
            let keyTime = seconds { textView.insertText(key, replacementRange: textView.selectedRange()) }
            let displayTime = seconds { display(controller) }
            lines.append(columns([String(scale), layout, name, f(keyTime, digits: 4), f(displayTime, digits: 4),
                                  controller.renderSpliceCount > spliced ? "splice" : "full"]))
            settle(controller)
        }
        return lines
    }

    /// Runs the deferred main-queue hops a step left (callable from async tests).
    private func runLoopOnce() { RunLoop.main.run(until: Date()) }

    /// p50, p95 and max of `times`, formatted.
    private func percentiles(_ times: [Double]) -> [String] {
        let sorted = times.sorted()
        guard !sorted.isEmpty else { return ["-", "-", "-"] }
        func at(_ fraction: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * fraction).rounded()))] }
        return [f(at(0.5), digits: 4), f(at(0.95), digits: 4), f(sorted[sorted.count - 1], digits: 4)]
    }

    // MARK: - Native and bridged sources

    /// The pipeline's stages on a native Swift source (what the editor
    /// publishes and renders since sources are built with
    /// `String.replacingUTF16Range`) and on a bridged one (what
    /// `NSTextView.string` and `NSString.replacingCharacters` give), ASCII and
    /// not, plus a keystroke's native edit and the comparisons SwiftUI makes.
    /// Seconds, best of 3.
    ///
    ///     TORREY_EDITOR_PERF=1 TORREY_EDITOR_PERF_SCALES=1.0 swift test -c release -Xswiftc -enable-testing \
    ///         --filter EditorPerformanceTests/testNativeSourcePipeline
    func testNativeSourcePipeline() throws {
        report("native vs bridged source (seconds, best of 3): tokens = HighlightTokenizer.tokens, render = MarkdownRenderer.render,")
        report("strip = SyntaxStripper.strip, block = MarkdownBlock.editingBlock mid-document, edit = replacingUTF16Range of one")
        report("character mid-document (native source), equal = == of two equal sources in distinct storage")
        report(columns(["scale", "text", "kind", "chars", "tokens", "render", "strip", "block", "edit", "equal"]))
        for scale in scales {
            let ascii = LargeMarkdownFixture.document(scale: scale)
            let unicode = ascii.replacingOccurrences(of: " and ", with: " — “and” 🌱 ").replacingOccurrences(of: "the ", with: "thé ")
            for (name, text) in [("ascii", ascii), ("unicode", unicode)] {
                let native = text.contiguousUTF8()
                let bridged = NSTextStorage(string: text).string
                XCTAssertTrue(native.isContiguousUTF8)
                XCTAssertNil(bridged.utf8.withContiguousStorageIfAvailable { _ in true }, "bridged source")
                let middle = (text as NSString).length / 2
                for (kind, source) in [("native", native), ("bridged", bridged)] {
                    let tokenizer = HighlightTokenizer(), renderer = MarkdownRenderer(), stripper = SyntaxStripper()
                    let tokens = tokenizer.tokens(in: source)
                    // An equal source in distinct storage, as SwiftUI compares the old and new text.
                    let other = kind == "native" ? String(decoding: Array(source.utf8), as: UTF8.self) : NSTextStorage(string: text).string
                    let times = [
                        best { _ = tokenizer.tokens(in: source) },
                        best { _ = renderer.render(source) },
                        best { _ = stripper.strip(markdown: source, tokens: tokens) },
                        best { _ = MarkdownBlock.editingBlock(in: source, at: middle) },
                        best { _ = source.replacingUTF16Range(NSRange(location: middle, length: 0), with: "x") },
                        best { XCTAssertTrue(source == other) },
                    ]
                    report(columns([String(scale), name, kind, "\((text as NSString).length)"] + times.map { f($0, digits: 4) }))
                }
            }
        }
    }

    private func best(_ body: () -> Void) -> Double {
        (0..<3).map { _ in seconds(body) }.min() ?? 0
    }

    // MARK: - Profiling loop

    /// A long-running loop for `sample`/`xctrace`. Set `TORREY_EDITOR_PERF_PROFILE`
    /// to `text-key`, `highlight-key`, `render-key` (one keystroke per
    /// iteration), `highlight-entry`, `render-entry` (entering the mode from
    /// Text; switching back is not timed), `render-caret` (moving the
    /// Render caret between two far-apart paragraphs), `highlight-decline`
    /// (a declined Highlight key, then the install of its full pass) or
    /// `highlight-compose` (a committed composition, then the install). It uses the first
    /// scale and `TORREY_EDITOR_PERF_ITERATIONS` iterations (default 5).
    /// Prints `EDITORPERF PROFILE-BEGIN` once set-up is done and writes the
    /// process id to `TORREY_EDITOR_PERF_MARKER` (when set) so a sampler can attach.
    func testProfileLoop() throws {
        guard let phase = environment["TORREY_EDITOR_PERF_PROFILE"] else { throw XCTSkip("Set TORREY_EDITOR_PERF_PROFILE") }
        let phases = ["text-key", "highlight-key", "render-key", "highlight-entry", "render-entry", "render-caret", "highlight-decline", "highlight-compose"]
        guard phases.contains(phase) else {
            XCTFail("TORREY_EDITOR_PERF_PROFILE must be one of \(phases.joined(separator: ", "))")
            return
        }
        let iterations = Int(environment["TORREY_EDITOR_PERF_ITERATIONS"] ?? "") ?? 5
        let source = LargeMarkdownFixture.document(scale: scales.first ?? 0.05)
        let (target, _, far) = try Self.caretTargets(in: source)
        let (window, controller) = Self.editor(showsRawBlock: showsRawBlock)
        defer { window.close(); controller.finishEditingSession() }
        let textView = controller.listsEditor

        controller.text = source
        window.makeFirstResponder(textView)
        switch phase {
        case "highlight-key": controller.setMode(.highlight)
        case "highlight-decline", "highlight-compose":
            controller.setMode(.highlight)
            controller.highlightStyleDebounce = .zero
        case "render-key", "render-caret": controller.setMode(.render)
        default: break
        }
        settle(controller)
        controller.goToSourceLocation(target)
        settle(controller)

        let pid = ProcessInfo.processInfo.processIdentifier
        report("PROFILE-BEGIN pid=\(pid) phase=\(phase) chars=\(source.utf16.count) raw=\(showsRawBlock)")
        // `swift test` forwards output only when the run ends, so a sampler
        // waits for this file instead.
        if let marker = environment["TORREY_EDITOR_PERF_MARKER"] {
            try "\(pid)".write(toFile: marker, atomically: true, encoding: .utf8)
        }
        for index in 0..<iterations {
            let time: Double
            switch phase {
            case "highlight-entry", "render-entry":
                if index > 0 { controller.setMode(.text); settle(controller) }
                time = seconds {
                    controller.setMode(phase == "render-entry" ? .render : .highlight)
                    display(controller)
                }
            case "render-caret":
                let destination = index.isMultiple(of: 2) ? far : target
                time = seconds { controller.goToSourceLocation(destination) }
            case "highlight-decline", "highlight-compose":
                // A bracket (declined, so provisional) or a composition, then its install.
                let installs = controller.highlightInstallCount
                time = seconds {
                    if phase == "highlight-compose" {
                        textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: textView.selectedRange())
                        textView.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
                    } else {
                        textView.insertText("[", replacementRange: textView.selectedRange())
                    }
                }
                let deadline = Date().addingTimeInterval(5)
                while controller.highlightInstallCount == installs, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
            default:
                time = seconds { textView.insertText("k", replacementRange: textView.selectedRange()) }
            }
            // The deferred hops and the redraw the step left, untimed.
            let after = seconds { settle(controller) }
            report("PROFILE-ITER \(index) \(f(time, digits: 4)) settle=\(f(after, digits: 4))")
        }
        report("PROFILE-END")
    }

    // MARK: - Helpers

    private static func editor(showsRawBlock: Bool) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        controller.showSyntaxForActiveBlock = showsRawBlock
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        return (window, controller)
    }

    /// Where keystrokes and caret moves go, as source locations: the end of a
    /// prose paragraph's last line near the middle of `source`, the end of the
    /// next such paragraph, and one about three quarters down.
    private static func caretTargets(in source: String) throws -> (target: Int, near: Int, far: Int) {
        let ends = proseLineEnds(in: source)
        let length = source.utf16.count
        let middleIndex = try XCTUnwrap(ends.firstIndex { $0 >= length / 2 } ?? ends.indices.last, "no prose paragraph in the fixture")
        XCTAssertGreaterThanOrEqual(ends.count, 3)
        let index = min(middleIndex, max(0, ends.count - 3))
        let near = try XCTUnwrap(ends.indices.contains(index + 1) ? ends[index + 1] : nil, "no prose paragraph after the target")
        let far = ends.first { $0 >= length * 3 / 4 && $0 > near } ?? ends[ends.count - 1]
        XCTAssertGreaterThan(far, near)
        return (ends[index], near, far)
    }

    /// End locations (UTF-16, before the newline) of the last line of each
    /// plain prose paragraph: a line outside fenced code that starts with an
    /// uppercase letter and ends with `.`, followed by a blank line or the
    /// end. Headings, list items, quotes and code all start otherwise.
    private static func proseLineEnds(in source: String) -> [Int] {
        let ns = source as NSString
        let length = ns.length
        var ends: [Int] = []
        var inFence = false
        var lineStart = 0
        while lineStart < length {
            let line = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            var contentEnd = NSMaxRange(line)
            if contentEnd > line.location, ns.character(at: contentEnd - 1) == 0x0A { contentEnd -= 1 }
            let content = ns.substring(with: NSRange(location: line.location, length: contentEnd - line.location))
            if content.hasPrefix("```") {
                inFence.toggle()
            } else if !inFence, let first = content.unicodeScalars.first,
                      CharacterSet.uppercaseLetters.contains(first), content.hasSuffix(".") {
                let next = NSMaxRange(line)
                if next >= length || ns.character(at: next) == 0x0A { ends.append(contentEnd) }
            }
            lineStart = NSMaxRange(line)
        }
        return ends
    }

    /// Types `count` characters one keystroke at a time, timing each.
    private func typeKeys(_ count: Int, into textView: NSTextView) -> [Double] {
        (0..<count).map { _ in seconds { textView.insertText("x", replacementRange: textView.selectedRange()) } }
    }

    /// One layout and display pass, as the window's next redraw would do.
    private func display(_ controller: MacEditorViewController) {
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.displayIfNeeded()
    }

    /// Runs the deferred main-queue hops a step left, then redraws.
    private func settle(_ controller: MacEditorViewController) {
        RunLoop.main.run(until: Date())
        display(controller)
        RunLoop.main.run(until: Date())
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try body()
        return Self.seconds(ContinuousClock.now - start)
    }

    private func keyCells(_ keys: [Double]) -> String { keys.map { f($0, digits: 4) }.joined(separator: "/") }
    private func f(_ value: Double, digits: Int = 3) -> String { String(format: "%.\(digits)f", value) }
    private func columns(_ values: [String]) -> String { values.joined(separator: "\t") }
    private func report(_ line: String) { FileHandle.standardError.write(Data(("EDITORPERF " + line + "\n").utf8)) }
}
#endif
