#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Render mode with the syntax hidden: Backspace at a heading's visible start
/// reveals its marker, showing the heading's block raw as "Show Syntax for
/// Active Block" does, without editing the source. Editing the revealed
/// marker is ordinary raw editing; the reveal ends when the caret leaves the
/// block.
@MainActor
final class HeadingMarkerRevealEditorTests: XCTestCase {
    private let prefix = "Intro\n\n", suffix = "\n\nNext"
    private var published = 0

    private func editor(_ source: String, mode: EditorMode = .render, showSyntax: Bool = false,
                        images: Bool = false) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        usePrivateFindPasteboard(for: controller)
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        if images {
            controller.imagesEnabled = true
            controller.imageDestinationAllowed = { _ in true }
            controller.imageProvider = { _ in NSImage(size: NSSize(width: 80, height: 60), flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill(); return true
            } }
        }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        published = 0
        controller.onTextChange = { [weak self] _ in self?.published += 1 }
        return (controller, window)
    }

    /// Once more after the caret's block shows its syntax, which moves the display.
    private func place(_ controller: MacEditorViewController, _ location: Int) {
        controller.goToSourceLocation(location)
        controller.goToSourceLocation(location)
    }

    /// The displayed line holding the caret.
    private func caretLine(_ view: NSTextView) -> String {
        let shown = view.string as NSString
        let line = shown.lineRange(for: NSRange(location: view.selectedRange().location, length: 0))
        return shown.substring(with: line).trimmingCharacters(in: .newlines)
    }

    private func type(_ text: String, _ view: NSTextView) { view.insertText(text, replacementRange: view.selectedRange()) }

    private func selected(_ view: NSTextView) -> String { (view.string as NSString).substring(with: view.selectedRange()) }

    func testBackspaceRevealsWithoutEditing() {
        for (source, lineStart, line) in [(prefix + "## Current projects" + suffix, 7, "## Current projects"),
                                          ("## Title\n\nNext", 0, "## Title"),
                                          ("Para\n## Title\nNext", 5, "## Title")] {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, lineStart)
            XCTAssertEqual(caretLine(view), String(line.drop(while: { $0 != " " }).dropFirst()), source.debugDescription)
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, source, source.debugDescription)
            XCTAssertEqual(published, 0, "not edited: \(source.debugDescription)")
            XCTAssertEqual(view.undoManager?.canUndo, false, source.debugDescription)
            XCTAssertEqual(caretLine(view), line, "the marker shows: \(source.debugDescription)")
            XCTAssertEqual(controller.sourceInsertionLocation, lineStart + 2, source.debugDescription)

            // The revealed block looks as Show Syntax for Active Block shows it.
            // (Captured first: the second editor takes the key window.)
            let revealed = NSAttributedString(attributedString: view.attributedString())
            let caret = view.selectedRange()
            let (shown, shownWindow) = editor(source, showSyntax: true)
            defer { shown.finishEditingSession(); shownWindow.close() }
            place(shown, lineStart + 2)
            XCTAssertNil(EditorStorageComparison.difference(revealed, shown.listsEditor.attributedString()), source.debugDescription)
            XCTAssertEqual(caret, shown.listsEditor.selectedRange(), source.debugDescription)
        }
    }

    func testRevealedMarkerEditsAndHidesWhenTheCaretLeaves() {
        let cases: [(String, [String], String)] = [
            ("## Current projects", ["#"], "### Current projects"),
            ("## Current projects", ["\u{8}"], "# Current projects"),
            ("# **Daily Review** and **Complete presentation**", ["#"], "## **Daily Review** and **Complete presentation**"),
        ]
        for (line, keys, expected) in cases {
            let source = prefix + line + suffix
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, prefix.utf16.count)
            view.deleteBackward(nil)
            for key in keys { if key == "\u{8}" { view.deleteBackward(nil) } else { type(key, view) } }
            XCTAssertEqual(controller.text, prefix + expected + suffix, line)
            XCTAssertTrue(caretLine(view).hasPrefix(expected.prefix(while: { $0 == "#" }) + " "), "still revealed: \(line)")
            // One undo for the edit; the reveal itself was none.
            view.undoManager?.undo()
            XCTAssertEqual(controller.text, source, line)
            XCTAssertEqual(view.undoManager?.canUndo, false, line)
            view.undoManager?.redo()
            place(controller, 0)
            XCTAssertFalse(view.string.contains("#"), "hidden again: \(line)")
            XCTAssertEqual(controller.text, prefix + expected + suffix, line)
        }
    }

    func testDeletingTheLastHashTakesTheSpace() {
        let source = prefix + "# Title" + suffix
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        place(controller, prefix.utf16.count)
        view.deleteBackward(nil)
        XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + 1)
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, prefix + "Title" + suffix)
        XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count)
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(view.undoManager?.canUndo, false)
    }

    func testRevealEndsOnModeSwitchAndOnAnEditElsewhere() {
        let source = prefix + "## Title" + suffix
        do {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, prefix.utf16.count)
            view.deleteBackward(nil)
            controller.setMode(.highlight)
            controller.setMode(.render)
            XCTAssertFalse(view.string.contains("#"))
        }
        do {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, source.utf16.count)
            type("!", view)
            place(controller, prefix.utf16.count)
            view.deleteBackward(nil)
            XCTAssertEqual(caretLine(view), "## Title")
            // Undo edits the last paragraph and moves the caret there.
            view.undoManager?.undo()
            XCTAssertEqual(controller.text, source)
            XCTAssertFalse(view.string.contains("#"))
        }
    }

    /// Lines the renderer does not show as headings, selections and shown
    /// syntax keep ordinary Backspace: the source changes.
    func testOrdinaryBackspaceElsewhere() {
        let cases: [(String, String, Bool)] = [
            ("Intro\n\n<!--\n## Keep\n-->\n\nNext", "## Keep", false),
            ("Intro\n\n```\n## Code\n```\n\nNext", "## Code", false),
            ("---\ntitle: x\n# Comment\n---\n\n# Body", "# Comment", false),
            (prefix + "## Current projects" + suffix, "## Current projects", true),
        ]
        for (source, line, showSyntax) in cases {
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            place(controller, (source as NSString).range(of: line).location)
            controller.listsEditor.deleteBackward(nil)
            if !line.hasSuffix("Code") { XCTAssertNotEqual(controller.text, source, source.debugDescription) }
            XCTAssertTrue(controller.text.contains(line), source.debugDescription)
        }
        let source = prefix + "## Current projects" + suffix
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        place(controller, prefix.utf16.count)
        view.setSelectedRange(NSRange(location: view.selectedRange().location, length: 2))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, prefix + "## rrent projects" + suffix)
    }

    /// The splice paths display what a full render of the result does.
    func testSpliceMatchesAFullRender() {
        for source in ["Intro\n\n## Current projects\n\nNext", "Para\n# **Bold** x\nNext"] {
            let start = (source as NSString).range(of: "#").location
            let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
            defer { pair.close() }
            for action in [LegacyEditorPair.Action.caret(start), .backspace, .type("#"), .backspace, .backspace, .backspace,
                           .undo, .caret(0), .caret(start), .backspace, .returnKey] {
                pair.perform(action)
                pair.assertSame("\(action) \(source.debugDescription)")
            }
        }
    }

    // MARK: - Other raw blocks, Find, and edits

    /// Whether a marker is hidden is decided per heading: Find showing another
    /// block raw does not stop a reveal, and a heading Find shows raw keeps
    /// ordinary Backspace.
    func testRevealDecidesPerHeading() {
        do {
            let source = "## Title\n\n[site](secret)"
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            controller.setShowFind(true)
            controller.performFind(query: "secret")
            XCTAssertTrue(view.string.contains("(secret)"), "Find shows the link raw")
            place(controller, 0)
            XCTAssertEqual(caretLine(view), "Title")
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, source)
            XCTAssertEqual(caretLine(view), "## Title", "the heading's marker shows")
        }
        do {
            let source = "Intro\n## Title"
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            controller.setShowFind(true)
            controller.performFind(query: "##")
            place(controller, 6)
            XCTAssertEqual(caretLine(view), "## Title", "Find shows the heading raw")
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, "Intro## Title", "ordinary Backspace joins the lines")
        }
    }

    /// The reveal belongs to its heading: a selection elsewhere, collapsed or
    /// not, hides it, and it never passes to the block the selection moves to.
    func testRevealEndsWhenTheSelectionLeavesItsHeading() {
        do {
            let source = "## Title\n\n[site](secret)"
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, 0)
            view.deleteBackward(nil)
            XCTAssertEqual(caretLine(view), "## Title")
            controller.setShowFind(true)
            controller.performFind(query: "site")
            XCTAssertEqual(selected(view), "site")
            XCTAssertFalse(view.string.contains("#"), "Find's selection hides the heading's marker")
            controller.performFind(query: "secret")
            XCTAssertTrue(view.string.contains("(secret)"))
            controller.setShowFind(false)
            XCTAssertFalse(view.string.contains("secret"), "closing Find hides the link's syntax")
            XCTAssertFalse(view.string.contains("#"))
        }
        do {
            let source = "## Title\n\n| a | b |\n| --- | --- |\n| 1 | 2 |"
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, 0)
            view.deleteBackward(nil)
            XCTAssertEqual(caretLine(view), "## Title")
            // As a click in a wrapped table places the caret.
            controller.placeRenderCaret(at: (source as NSString).range(of: "| 1").location + 2)
            XCTAssertNil(controller.rawEditingBlockRange, "the table does not show raw")
            XCTAssertFalse(view.string.contains("#"))
        }
    }

    /// An edit that removes the revealed heading's start or crosses its line
    /// ends the reveal; it does not pass to the next block.
    func testDeletingTheRevealedHeadingEndsTheReveal() {
        let source = "# One\nNext **two**"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        place(controller, 0)
        view.deleteBackward(nil)
        XCTAssertEqual(caretLine(view), "# One")
        view.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertEqual(selected(view), "# One\n")
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Next **two**")
        XCTAssertFalse(view.string.contains("*"), "the next paragraph keeps its syntax hidden")
    }

    /// Find's highlights follow the text a reveal moves, when it starts and ends.
    func testFindHighlightsFollowTheReveal() {
        let source = "## Title\n\nneedle"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.setShowFind(true)
        controller.performFind(query: "needle")
        XCTAssertEqual(view.findHighlightRanges.all, [NSRange(location: 7, length: 6)])
        place(controller, 0)
        view.deleteBackward(nil)
        XCTAssertEqual(caretLine(view), "## Title")
        XCTAssertEqual(view.findHighlightRanges.all, [NSRange(location: 10, length: 6)], "after the reveal")
        place(controller, source.utf16.count)
        XCTAssertFalse(view.string.contains("#"))
        XCTAssertEqual(view.findHighlightRanges.all, [NSRange(location: 7, length: 6)], "after the reveal ends")
    }

    /// With images shown, Backspace at a heading after a photo reveals the
    /// heading's marker before it acts on the photo.
    func testRevealComesBeforeAPhoto() {
        let source = "![photo](pic.jpg)\n## Title"
        let (controller, window) = editor(source, images: true)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        place(controller, (source as NSString).range(of: "## ").location)
        XCTAssertEqual(caretLine(view), "Title")
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(caretLine(view), "## Title")
        XCTAssertEqual(view.undoManager?.canUndo, false)
    }

    /// A selection that starts or ends in the revealed heading keeps it raw, so
    /// its ends stay on the source they were made on; one entirely outside it
    /// hides the marker.
    func testRevealLastsWhileTheSelectionTouchesItsHeading() {
        let source = "## Title\nTail"
        do {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, 0)
            view.deleteBackward(nil)
            view.moveToEndOfDocumentAndModifySelection(nil)
            XCTAssertEqual(selected(view), " Title\nTail")
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            XCTAssertTrue(view.copyMarkdown(to: board, cutting: true))
            XCTAssertEqual(board.string(forType: .string), " Title\nTail")
            XCTAssertEqual(controller.text, "##", "Cut removes only what was selected")
        }
        do {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, 0)
            view.deleteBackward(nil)
            view.selectAll(nil)
            type("X", view)
            XCTAssertEqual(controller.text, "X", "typing replaces everything selected")
        }
        do {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            place(controller, 0)
            view.deleteBackward(nil)
            view.setSelectedRange(NSRange(location: 3, length: 8))
            XCTAssertEqual(selected(view), "Title\nTa")
            XCTAssertTrue(view.string.hasPrefix("## Title"), "a range from the heading into the next block keeps it raw")
            XCTAssertEqual(controller.sourceRange(fromRendered: view.selectedRange()), NSRange(location: 3, length: 8))
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            XCTAssertFalse(view.string.contains("#"), "a caret in the next block hides the marker")
        }
    }

    /// Only one block shows raw at a time: a heading reveal replaces Find's,
    /// so Find Next shows the hidden match's block raw again and selects it.
    func testFindNextAfterARevealSelectsAMatchInHiddenSyntax() {
        let source = "## Title\n\n[site](secret)"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.setShowFind(true)
        controller.performFind(query: "secret")
        XCTAssertEqual(selected(view), "secret")
        place(controller, 0)
        view.deleteBackward(nil)
        XCTAssertEqual(caretLine(view), "## Title")
        XCTAssertFalse(view.string.contains("secret"), "the reveal shows only the heading raw")
        controller.findNext()
        XCTAssertEqual(selected(view), "secret")
        XCTAssertFalse(view.string.contains("#"), "Find's reveal ends the heading's")
    }
}
#endif
