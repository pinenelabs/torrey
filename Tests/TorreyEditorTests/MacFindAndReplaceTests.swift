//
//  MacFindAndReplaceTests.swift
//  TorreyEditorTests
//
//  End-to-end macOS Find & Replace verification across Text, Highlight, Render,
//  and Lists modes: UI bar lifecycle, navigation, options, literal & table-safe
//  replacement, atomic cross-mode Undo/Redo, Render hidden-syntax reveal,
//  collapsed frontmatter scope, IME & read-only guards, focus retention, and
//  zero-cost closed state.
//

#if os(macOS)
import AppKit
import Torrey
@testable import TorreyEditor
import XCTest

extension XCTestCase {
    /// Keep both the query and any pre-existing system Find text out of the test.
    @MainActor
    func usePrivateFindPasteboard(for controller: MacEditorViewController) {
        let name = NSPasteboard.Name("torrey-find-\(UUID().uuidString)")
        controller.findPasteboardName = name
        addTeardownBlock {
            await MainActor.run { NSPasteboard(name: name).releaseGlobally() }
        }
    }
}

@MainActor
final class MacFindAndReplaceTests: XCTestCase {

    private func makeEditor(
        _ source: String,
        mode: EditorMode = .text,
        showSyntax: Bool = false
    ) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        usePrivateFindPasteboard(for: controller)
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.text = source
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        controller.view.layoutSubtreeIfNeeded()
        window.makeFirstResponder(controller.activeEditorResponder)
        return (controller, window)
    }

    // MARK: - All 4 Modes Bar Lifecycle

    func testFindAndReplaceBarOpensAndClosesInAllFourModesIncludingLists() throws {
        let source = "# Heading\n\nAlpha beta alpha.\n\n- Alpha item\n- Beta item\n"
        for mode in [EditorMode.text, .highlight, .render, .lists] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }

            let scrollView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)

            controller.setShowFind(true, replace: false)
            XCTAssertTrue(scrollView.isFindBarVisible, "Find bar must open in \(mode)")
            XCTAssertTrue(scrollView.findBarView is MacFindBarView, "Must install MacFindBarView in \(mode)")
            XCTAssertTrue(controller.findState.isVisible)
            XCTAssertFalse(controller.findState.isReplaceVisible)

            controller.setShowFind(true, replace: true)
            XCTAssertTrue(controller.findState.isReplaceVisible, "Replace row must expand in \(mode)")
            XCTAssertEqual(scrollView.findBarView?.frame.height, MacFindBarView.findAndReplaceHeight)

            controller.setShowFind(false)
            XCTAssertFalse(scrollView.isFindBarVisible, "Find bar must close in \(mode)")
            XCTAssertFalse(controller.findState.isVisible)
            XCTAssertEqual(controller.text, source)
        }
    }

    // MARK: - Search, Options & Navigation

    func testNavigationWrapCaseSensitiveAndWholeWord() {
        let source = "Cat scatter CAT cat."
        let (controller, window) = makeEditor(source, mode: .text)
        defer { controller.finishEditingSession(); window.close() }

        controller.setShowFind(true)
        controller.performFind(query: "cat")
        XCTAssertEqual(controller.findState.matchCount, 4)
        XCTAssertEqual(controller.findState.currentMatchIndex, 0)

        controller.findNext()
        XCTAssertEqual(controller.findState.currentMatchIndex, 1)
        controller.findNext()
        controller.findNext()
        XCTAssertEqual(controller.findState.currentMatchIndex, 3)
        controller.findNext() // wrap to 0
        XCTAssertEqual(controller.findState.currentMatchIndex, 0)
        controller.findPrevious() // wrap to 3
        XCTAssertEqual(controller.findState.currentMatchIndex, 3)

        // Whole Word excludes "scatter"
        controller.performFind(query: "cat", options: FindOptions(caseSensitive: false, wholeWord: true))
        XCTAssertEqual(controller.findState.matchCount, 3)

        // Case Sensitive + Whole Word matches only lowercase "cat"
        controller.performFind(query: "cat", options: FindOptions(caseSensitive: true, wholeWord: true))
        XCTAssertEqual(controller.findState.matchCount, 1)
        XCTAssertEqual((source as NSString).substring(with: controller.listsEditor.selectedRange()), "cat")
    }

    // MARK: - Replace, Replace & Find, Non-Looping & No InputRules

    func testReplaceAndFindPreventsInfiniteLoopOnExpandingReplacement() {
        // Single match expanding "a" -> "aa": must NOT re-match the newly inserted "aa".
        let (single, singleWindow) = makeEditor("a", mode: .text)
        defer { single.finishEditingSession(); singleWindow.close() }
        single.setShowFind(true, replace: true)
        single.performFind(query: "a")
        XCTAssertTrue(single.replaceCurrentMatch(with: "aa", advance: true))
        XCTAssertEqual(single.text, "aa")
        XCTAssertNil(single.findState.currentMatchIndex)
        XCTAssertFalse(single.findState.canReplace)

        // Multiple matches: replacing first "a" -> "aa" must skip past inserted "aa" directly to trailing "a".
        let (controller, window) = makeEditor("a b a", mode: .text)
        defer { controller.finishEditingSession(); window.close() }

        controller.setShowFind(true, replace: true)
        controller.goToSourceLocation(0)
        controller.performFind(query: "a")
        XCTAssertEqual(controller.findState.matchCount, 2)
        XCTAssertEqual(controller.findState.currentMatchIndex, 0)

        XCTAssertTrue(controller.replaceCurrentMatch(with: "aa", advance: true))
        XCTAssertEqual(controller.text, "aa b a")
        XCTAssertEqual(controller.listsEditor.selectedRange(), NSRange(location: 5, length: 1))
    }

    func testReplaceIsStrictlyLiteralAndDoesNotFireInputRules() {
        let source = "Visit TOKEN now."
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }

            controller.setShowFind(true, replace: true)
            controller.performFind(query: "TOKEN")
            XCTAssertTrue(controller.replaceCurrentMatch(with: "https://example.com $&", advance: false), "mode=\(mode)")
            XCTAssertEqual(controller.text, "Visit https://example.com $& now.", "InputRules must not linkify or expand $& in \(mode)")
        }
    }

    // MARK: - Replace All + Atomic Cross-Mode Undo/Redo

    func testReplaceAllAndAtomicUndoRedoAcrossAllFourModes() throws {
        let source = "# Cat Title\n\nA cat and another cat.\n\n- cat task\n"
        let expected = "# Dog Title\n\nA Dog and another Dog.\n\n- Dog task\n"

        for mode in [EditorMode.text, .highlight, .render, .lists] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }

            controller.setShowFind(true, replace: true)
            controller.performFind(query: "cat")
            XCTAssertEqual(controller.findState.matchCount, 4, "mode=\(mode)")

            XCTAssertTrue(controller.replaceAllMatches(with: "Dog"), "mode=\(mode)")
            XCTAssertEqual(controller.text, expected, "mode=\(mode)")
            XCTAssertEqual(controller.findState.matchCount, 0, "mode=\(mode)")

            let undo = try XCTUnwrap(controller.listsEditor.undoManager)
            XCTAssertTrue(undo.canUndo, "mode=\(mode)")
            undo.undo()
            RunLoop.main.run(until: Date())
            XCTAssertEqual(controller.text, source, "Single undo must revert Replace All in \(mode)")

            XCTAssertTrue(undo.canRedo, "mode=\(mode)")
            undo.redo()
            RunLoop.main.run(until: Date())
            XCTAssertEqual(controller.text, expected, "Single redo must reapply Replace All in \(mode)")
        }
    }

    func testCrossModeUndoAfterReplaceAllInRender() throws {
        let source = "Hello **world** and world.\n"
        let (controller, window) = makeEditor(source, mode: .render)
        defer { controller.finishEditingSession(); window.close() }

        controller.setShowFind(true, replace: true)
        controller.performFind(query: "world")
        XCTAssertTrue(controller.replaceAllMatches(with: "earth"))
        XCTAssertEqual(controller.text, "Hello **earth** and earth.\n")

        controller.setMode(.text)
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        undo.undo()
        RunLoop.main.run(until: Date())
        XCTAssertEqual(controller.text, source)

        controller.setMode(.lists)
        undo.redo()
        RunLoop.main.run(until: Date())
        XCTAssertEqual(controller.text, "Hello **earth** and earth.\n")
    }

    // MARK: - Table Safety

    func testTableReplaceAllEscapesPipesAndUndoesAtomicallyInRenderAndHighlight() throws {
        let source = "| A | B |\n| --- | ---: |\n| cat | cat |\n\ncat"
        let expected = "| A    | B    |\n| ---- | ---: |\n| X\\|Y | X\\|Y |\n\nX|Y"

        for mode in [EditorMode.highlight, .render] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }

            controller.setShowFind(true, replace: true)
            controller.performFind(query: "cat")
            XCTAssertEqual(controller.findState.matchCount, 3, "mode=\(mode)")
            XCTAssertTrue(controller.replaceAllMatches(with: "X|Y"), "mode=\(mode)")
            XCTAssertEqual(controller.text, expected, "mode=\(mode)")

            let undo = try XCTUnwrap(controller.listsEditor.undoManager)
            undo.undo()
            RunLoop.main.run(until: Date())
            XCTAssertEqual(controller.text, source, "Undo must revert both table and prose edits in \(mode)")
        }
    }

    // MARK: - Render Hidden Syntax Reveal & Collapsed Frontmatter Scope

    func testRenderModeRevealsBlockWhenMatchOverlapsHiddenSyntax() {
        let source = "Intro prose.\n\nVisit [Docs](https://example.com/guide) today.\n\nEnding prose."
        let (controller, window) = makeEditor(source, mode: .render, showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }

        XCTAssertFalse(controller.listsEditor.string.contains("https://example.com/guide"))

        controller.setShowFind(true)
        controller.performFind(query: "example.com")
        XCTAssertEqual(controller.findState.matchCount, 1)
        // Searching hidden URL reveals that paragraph raw so the match is visible and selected.
        XCTAssertTrue(controller.listsEditor.string.contains("https://example.com/guide"))
        let selected = (controller.listsEditor.string as NSString).substring(with: controller.listsEditor.selectedRange())
        XCTAssertEqual(selected, "example.com")

        // Moving to a prose match restores formatted Render view for the link paragraph.
        controller.performFind(query: "Intro")
        XCTAssertFalse(controller.listsEditor.string.contains("https://example.com/guide"))
    }

    func testCollapsedFrontmatterIsExcludedInRenderUntilExpanded() {
        let source = "---\ntitle: alpha\n---\n\nBody alpha."
        let (controller, window) = makeEditor(source, mode: .render, showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }

        controller.setFrontmatterPresentation(.collapsed, animated: false)
        controller.setShowFind(true, replace: true)
        controller.performFind(query: "alpha")
        XCTAssertEqual(controller.findState.matchCount, 1, "Collapsed frontmatter must be excluded")

        XCTAssertTrue(controller.replaceAllMatches(with: "beta"))
        XCTAssertEqual(controller.text, "---\ntitle: alpha\n---\n\nBody beta.", "Collapsed frontmatter must never be silently mutated")

        // Expanding frontmatter immediately makes frontmatter searchable & replaceable.
        controller.setFrontmatterPresentation(.expanded, animated: false)
        XCTAssertEqual(controller.findState.matchCount, 1)
        XCTAssertTrue(controller.replaceAllMatches(with: "gamma"))
        XCTAssertEqual(controller.text, "---\ntitle: gamma\n---\n\nBody beta.")
    }

    // MARK: - Guards, Focus Retention, Zero Closed Cost & Lists Actions

    func testReadOnlyAndIMEGuardsBlockReplacement() {
        let (controller, window) = makeEditor("alpha alpha", mode: .text)
        defer { controller.finishEditingSession(); window.close() }

        controller.isEditable = false
        controller.setShowFind(true, replace: true)
        XCTAssertFalse(controller.findState.isReplaceVisible)
        controller.performFind(query: "alpha")
        XCTAssertEqual(controller.findState.matchCount, 2)
        XCTAssertFalse(controller.findState.canReplace)
        XCTAssertFalse(controller.findState.canReplaceAll)
        XCTAssertFalse(controller.replaceCurrentMatch(with: "beta"))
        XCTAssertFalse(controller.replaceAllMatches(with: "beta"))
        XCTAssertEqual(controller.text, "alpha alpha")

        // Re-enable editing and simulate active IME composition.
        controller.isEditable = true
        controller.listsEditor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertFalse(controller.replaceCurrentMatch(with: "beta"))
        XCTAssertFalse(controller.replaceAllMatches(with: "beta"))
        controller.listsEditor.unmarkText()
    }

    func testFocusRetainedInFindBarWhenLastReplaceDisablesButton() throws {
        let (controller, window) = makeEditor("one match here", mode: .text)
        defer { controller.finishEditingSession(); window.close() }

        controller.setShowFind(true, replace: true)
        controller.performFind(query: "match")
        let bar = try XCTUnwrap(controller.findBarView)
        window.makeFirstResponder(bar.replaceAllButton)
        XCTAssertTrue(bar.replaceAllButton.isEnabled)

        XCTAssertTrue(controller.replaceAllMatches(with: "replacement"))
        XCTAssertFalse(bar.replaceAllButton.isEnabled)
        // Focus must move to replaceField rather than dropping to the window.
        XCTAssertTrue(bar.containsFirstResponder, "First responder must remain inside Find bar when button disables")
    }

    func testClosedFindBarPerformsZeroScansDuringEdits() {
        let (controller, window) = makeEditor("hello world", mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }

        let before = controller.findSearchCount
        controller.listsEditor.insertText(" more", replacementRange: NSRange(location: 11, length: 0))
        controller.goToSourceLocation(0)
        controller.setMode(.render)
        controller.setMode(.lists)
        controller.setMode(.text)
        XCTAssertEqual(controller.findSearchCount, before, "Closed Find bar must perform zero scans")
    }

    func testListsTableBridgesPerformFindPanelActionAndKeepsFindFocus() throws {
        let source = "- First apple\n- Second banana\n- Third apple\n"
        let (controller, window) = makeEditor(source, mode: .lists)
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(0)

        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        controller.listsEditor.listsTable.performFindPanelAction(item)
        XCTAssertTrue(controller.findState.isVisible)
        XCTAssertTrue(controller.findState.isReplaceVisible)

        let bar = try XCTUnwrap(controller.findBarView)
        bar.focusFindField(selectAll: false)
        controller.performFind(query: "apple")
        XCTAssertEqual(controller.findState.matchCount, 2)
        XCTAssertEqual(controller.listsEditor.selectedListRow, 0)
        XCTAssertTrue(bar.containsFirstResponder, "Navigating Lists matches must keep focus in the Find bar")

        controller.findNext()
        XCTAssertEqual(controller.listsEditor.selectedListRow, 2)
        XCTAssertTrue(bar.containsFirstResponder)
    }
}
#endif
