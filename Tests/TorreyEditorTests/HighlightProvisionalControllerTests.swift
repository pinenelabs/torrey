#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Large Text and Highlight documents show the changes the window splice
/// declines at once, provisionally (`HighlightProvisionalState`), and a full
/// pass made off the main actor installs over them once changes stop; the
/// settled controller equals the full path's (a second controller with
/// `highlightSplicesEnabled = false` takes every action).
@MainActor final class HighlightProvisionalControllerTests: XCTestCase {
    private static var taskDocument: String { HighlightSpliceControllerTests.taskDocument }

    private static func pair(_ source: String, mode: EditorMode, configure: @escaping (MacEditorViewController) -> Void = { _ in }) -> LegacyEditorPair {
        HighlightSpliceControllerTests.pair(source, mode: mode, configure: configure)
    }

    private static func randomAction(in controller: MacEditorViewController, modes: [EditorMode], syntaxPercent: Int = 25,
                                     using random: inout SeededRandom) -> LegacyEditorPair.Action {
        HighlightSpliceControllerTests.randomAction(in: controller, modes: modes, syntaxPercent: syntaxPercent, using: &random)
    }

    @discardableResult
    private func check(_ pair: LegacyEditorPair, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        HighlightSpliceControllerTests.check(pair, context, file: file, line: line)
    }

    /// With the provisional threshold lowered, every declined change shows
    /// provisionally and a full pass installs over it once changes stop; the
    /// settled controller equals the full path's.
    func testDeclinedChangesSettleToTheFullPath() async {
        var random = SeededRandom(seed: highlightOracleSeed(0x4A14))
        let sources = [Self.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.003)] + EditorStorageSwapTests.corpus.prefix(3) + FenceCorpus.all
        var provisional = 0, installs = 0, partial = 0
        for (index, source) in sources.enumerated() {
            for mode in [EditorMode.highlight, .text] {
                let pair = Self.pair(source, mode: mode) {
                    $0.highlightProvisionalThreshold = 200
                    $0.highlightStyleDebounce = .zero
                }
                defer { pair.close() }
                let controller = pair.current
                for step in 0..<(index == 0 ? 40 : 16) {
                    let action = Self.randomAction(in: controller, modes: [mode], syntaxPercent: 45, using: &random)
                    let length = (controller.text as NSString).length
                    pair.perform(action)
                    if controller.highlightIsProvisional {
                        provisional += 1
                        // Sometimes a second change before the pass settles.
                        if random.chance(30) {
                            pair.perform(Self.randomAction(in: controller, modes: [mode], syntaxPercent: 45, using: &random))
                        }
                        let before = controller.highlightInstallCount
                        await controller.settleHighlightStyling()
                        pair.settle()
                        if controller.highlightInstallCount > before {
                            installs += 1
                            if controller.lastHighlightInstallLength < length / 2 { partial += 1 }
                        }
                        XCTAssertFalse(controller.highlightIsProvisional, "source \(index) \(mode) step \(step): settled")
                    }
                    guard check(pair, "source \(index) \(mode) step \(step) \(action)") else { return }
                }
            }
        }
        print("provisional changes \(provisional), installs \(installs) (\(partial) partial)")
        XCTAssertGreaterThan(provisional, 20)
        XCTAssertGreaterThan(installs, 20)
        XCTAssertGreaterThan(partial, 10, "most installs replace only the paragraphs that can differ")
    }

    /// At the real threshold (≥ 100K code units): declined keys (a backtick
    /// or bracket, Return in fenced code) apply at once, provisionally, and
    /// the installed full pass equals the full path.
    func testLargeDocumentDeclinesInstallTheFullPass() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.052)
        XCTAssertGreaterThanOrEqual((source as NSString).length, 100_000)
        let fence = try XCTUnwrap((source as NSString).range(of: "```").location == NSNotFound ? nil : (source as NSString).range(of: "```"))
        for mode in [EditorMode.highlight, .text] {
            let pair = Self.pair(source, mode: mode) { $0.highlightStyleDebounce = .milliseconds(20) }
            defer { pair.close() }
            let controller = pair.current
            let middle = (source as NSString).length / 2
            for action in [LegacyEditorPair.Action.caret(middle), .type("x"), .type("`"), .type("["), .caret(NSMaxRange(fence) + 4),
                           .returnKey, .type("code"), .undo] {
                pair.perform(action)
                if controller.highlightIsProvisional {
                    let installs = controller.highlightInstallCount
                    await controller.settleHighlightStyling()
                    pair.settle()
                    XCTAssertEqual(controller.highlightInstallCount, installs + 1, "\(mode) \(action): installed")
                    XCTAssertLessThan(controller.lastHighlightInstallLength, 20_000, "\(mode) \(action): only the paragraphs that can differ")
                }
                guard check(pair, "\(mode) \(action)") else { return }
            }
            XCTAssertGreaterThan(controller.highlightProvisionalCount, 1, "\(mode): declined keys showed provisionally")
        }
    }

    /// A composition in a provisional large document waits: nothing installs
    /// under marked text, and the pass installs everywhere after it commits.
    /// The 2 MB fixture, opt-in (`TORREY_HIGHLIGHT_ORACLE=1`, release): random
    /// actions spliced or shown provisionally and settled, compared after each.
    func testFullSizeFixtureMatchesTheFullPath() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE"] == "1",
                          "Set TORREY_HIGHLIGHT_ORACLE=1 (release) for the 2 MB controller oracle.")
        var random = SeededRandom(seed: highlightOracleSeed(0x4A15))
        let source = LargeMarkdownFixture.document(scale: 1.0)
        for mode in [EditorMode.highlight, .text] {
            let pair = Self.pair(source, mode: mode) { $0.highlightStyleDebounce = .milliseconds(10) }
            defer { pair.close() }
            let controller = pair.current
            for step in 0..<40 {
                let action = Self.randomAction(in: controller, modes: [mode], syntaxPercent: 30, using: &random)
                pair.perform(action)
                if controller.highlightIsProvisional {
                    await controller.settleHighlightStyling()
                    pair.settle()
                }
                guard check(pair, "\(mode) step \(step) \(action)") else { return }
            }
            print("2 MB \(mode): \(controller.highlightSpliceCount) spliced, \(controller.highlightProvisionalCount) provisional, "
                  + "\(controller.highlightInstallCount) installed; declines \(controller.highlightDeclines)")
        }
    }

    /// Documents holding U+FE0E keep the synchronous full pass (their font
    /// fallback depends on the order the storage fixes attributes in).
    func testTextVariationSelectorKeepsTheFullPass() {
        for text in ["☐\u{FE0E}", "a☐\u{FE0E}b", "\u{FE0E}", String(repeating: "日本\u{FFFD}", count: 50) + "\u{FE0E}x"] {
            XCTAssertTrue(MacEditorViewController.containsTextVariationSelector(text), text.debugDescription)
            XCTAssertTrue(MacEditorViewController.containsTextVariationSelector(NSTextStorage(string: text).string), "bridged")
        }
        for text in ["", "ab", "☐\u{FE0F}", "\u{EF}\u{B8}", "日本語\u{FFFD}\u{FE0D}"] {
            XCTAssertFalse(MacEditorViewController.containsTextVariationSelector(text), text.debugDescription)
        }
        let pair = Self.pair("Para ☐\u{FE0E} box\n\n" + Self.taskDocument, mode: .highlight) { $0.highlightProvisionalThreshold = 10 }
        defer { pair.close() }
        pair.perform(.caret(4))
        pair.perform(.type("["))
        XCTAssertFalse(pair.current.highlightIsProvisional)
        XCTAssertEqual(pair.current.highlightProvisionalCount, 0)
        XCTAssertTrue(check(pair, "after a declined key"))
    }

    /// After slow splices of a large document, TextKit's element cache is
    /// purged once changes stop; nothing else changes, and splices go on.
    func testElementCachePurgeWhenChangesStop() async {
        let pair = Self.pair(Self.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.002), mode: .highlight) {
            $0.highlightProvisionalThreshold = 200
            $0.elementCachePurgeTrigger = .zero
            $0.elementCachePurgeDelay = .milliseconds(30)
        }
        defer { pair.close() }
        let controller = pair.current
        pair.perform(.caret((Self.taskDocument as NSString).range(of: "Plain").location))
        for key in ["a", "b", "c"] { pair.perform(.type(key)) }
        XCTAssertEqual(controller.elementCachePurgeCount, 0, "not while changes go on")
        // A fixed sleep can expire before the purge task gets its main-actor
        // turn under Thread Sanitizer or shared-machine load. Wait for the
        // observable completion, keeping the count and equivalence assertions.
        let waitStarted = ContinuousClock.now
        let deadline = waitStarted + .seconds(5)
        while controller.elementCachePurgeCount == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        print("idle purge observed after \(ContinuousClock.now - waitStarted)")
        pair.settle()
        XCTAssertEqual(controller.elementCachePurgeCount, 1, "once changes stop")
        XCTAssertTrue(controller.highlightPresentationIsExact, "the presentation still describes the storage")
        XCTAssertTrue(check(pair, "after the purge"))
        let splices = controller.highlightSpliceCount
        pair.perform(.type("d"))
        XCTAssertEqual(controller.highlightSpliceCount, splices + 1, "typing splices after the purge")
        XCTAssertTrue(check(pair, "typing after the purge"))
    }

    func testNoInstallUnderMarkedText() async {
        let source = Self.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.002)
        let pair = Self.pair(source, mode: .highlight) {
            $0.highlightProvisionalThreshold = 200
            $0.highlightStyleDebounce = .milliseconds(10)
        }
        defer { pair.close() }
        let controller = pair.current
        pair.perform(.caret((source as NSString).range(of: "Plain").location))
        pair.perform(.type("["))
        XCTAssertTrue(controller.highlightIsProvisional, "a bracket declines")
        let view = controller.listsEditor
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        let installs = controller.highlightInstallCount
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(controller.highlightInstallCount, installs, "nothing installs under marked text")
        view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        let legacyView = pair.legacy.listsEditor
        legacyView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: legacyView.selectedRange())
        legacyView.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        await controller.settleHighlightStyling()
        pair.settle()
        XCTAssertGreaterThan(controller.highlightInstallCount, installs)
        XCTAssertTrue(check(pair, "after the composition"))
    }

    /// An outside edit while a full pass is pending must recover without a
    /// subsequent keystroke. Bound the wait so a retry loop fails the test.
    func testOutsideStorageEditSettlesWithoutAnotherKeystroke() async throws {
        let source = LargeMarkdownFixture.document(scale: 0.052)
        XCTAssertGreaterThanOrEqual(source.utf16.count, 100_000)
        for mode in [EditorMode.text, .highlight] {
            for changesCharacters in [false, true] {
                let pair = Self.pair(source, mode: mode) {
                    $0.highlightStyleDebounce = .milliseconds(20)
                    $0.elementCachePurgeDelay = nil
                }
                defer { pair.close() }
                pair.perform(.caret(0))
                pair.perform(.type("["))
                let controller = pair.current
                XCTAssertTrue(controller.highlightIsProvisional)
                let installs = controller.highlightInstallCount
                let drops = controller.highlightDroppedStyleCount
                let view = controller.listsEditor
                if changesCharacters {
                    // No didChangeText or subsequent keystroke to reset the state.
                    view.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 1), with: "latest ")
                } else {
                    view.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 1))
                }
                let expectedSource = view.string
                let selection = view.selectedRanges
                pair.legacy.text = expectedSource
                let deadline = ContinuousClock.now + .seconds(5)
                while controller.highlightIsProvisional, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let context = "\(mode), changesCharacters=\(changesCharacters)"
                XCTAssertFalse(controller.highlightIsProvisional, "\(context): the retry must settle")
                XCTAssertEqual(controller.highlightInstallCount, installs + 1, context)
                XCTAssertEqual(controller.highlightDroppedStyleCount, drops + 1, "only the stale pass is dropped")
                guard !controller.highlightIsProvisional else { continue }
                XCTAssertTrue(controller.highlightPresentationIsExact, context)
                XCTAssertNil(controller.highlightPresentationMismatch(), context)
                XCTAssertTrue((controller.text as NSString).isEqual(to: expectedSource), context)
                XCTAssertEqual(view.selectedRanges, selection, context)
                XCTAssertNil(EditorStorageComparison.difference(view.attributedString(), pair.legacy.listsEditor.attributedString()), context)
            }
        }
    }

    func testPurgePreservesUndoSelectionViewportAndResize() {
        for mode in [EditorMode.text, .highlight] {
            let pair = Self.pair(Self.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.002), mode: mode)
            defer { pair.close() }
            pair.perform(.caret(10))
            pair.perform(.type("x"))
            let controller = pair.current
            let view = controller.listsEditor
            let selection = view.selectedRanges
            let viewport = view.enclosingScrollView!.contentView.bounds
            XCTAssertNotNil(controller.purgeTextElementCache())
            XCTAssertEqual(view.selectedRanges, selection)
            XCTAssertEqual(view.enclosingScrollView!.contentView.bounds, viewport)
            XCTAssertTrue(check(pair, "purge retains attributes"))
            pair.perform(.undo)
            XCTAssertTrue(check(pair, "purge adds no undo operation"))
            view.viewWillStartLiveResize()
            XCTAssertTrue(view.hasLiveResizeScrollAnchor)
            XCTAssertNil(controller.purgeTextElementCache())
            XCTAssertTrue(view.hasLiveResizeScrollAnchor)
            view.viewDidEndLiveResize()
            view.performWithoutScrolling {
                view.viewWillStartLiveResize()
                view.viewDidEndLiveResize()
                XCTAssertTrue(view.hasLiveResizeScrollAnchor)
                XCTAssertNil(controller.purgeTextElementCache())
                XCTAssertTrue(view.hasLiveResizeScrollAnchor)
            }
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            let markedRange = view.markedRange()
            let markedSource = controller.text
            XCTAssertNil(controller.purgeTextElementCache())
            XCTAssertEqual(view.markedRange(), markedRange)
            XCTAssertEqual(controller.text, markedSource)
            view.unmarkText()
        }
    }
}
#endif
