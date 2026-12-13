//
//  GridTableEditorTests.swift
//  TorreyEditorTests
//
//  The macOS editor's Render-mode typing into tables shown as aligned grids
//  (syntax for the active block hidden, so the table stays a grid under the
//  caret): `GridTableEditPolicy` is applied where a rendered edit becomes a
//  source edit, and Undo restores the exact source.
//

import AppKit
import XCTest
@testable import TorreyEditor

@MainActor
final class GridTableEditorTests: XCTestCase {
    private func editor(_ source: String, showSyntax: Bool = false) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        // The first render may precede the view's real width; one at that width lays tables out as grids.
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.text)
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func type(_ text: String, in controller: MacEditorViewController) {
        for character in text {
            let view = controller.listsEditor
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
    }

    private func offset(of needle: String, in source: String, after: Bool = true) -> Int {
        let range = (source as NSString).range(of: needle)
        return after ? NSMaxRange(range) : range.location
    }

    func testTypingASpaceAndMoreAtTheEndOfACellKeepsTheSpace() throws {
        for (source, expected) in [
            ("| banana | x |\n|---|---|\n| 1 | 2 |", "| banana split | x |\n|---|---|\n| 1 | 2 |"),
            ("| banana     | x |\n|------------|---|\n| 1 | 2 |", "| banana split | x |\n|------------|---|\n| 1 | 2 |")
        ] {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            XCTAssertTrue(controller.listsEditor.tableLayouts.first?.isGrid == true, controller.listsEditor.string)
            controller.goToSourceLocation(offset(of: "banana", in: source))
            type(" split", in: controller)
            XCTAssertEqual(controller.text.replacingOccurrences(of: "split     |", with: "split |"), expected)
            XCTAssertTrue(controller.listsEditor.string.hasPrefix("\tbanana split\tx"))
            // Backspace right after a still-hidden trailing space deletes the space.
            controller.goToSourceLocation(offset(of: "banana", in: source))
            type(" ", in: controller)
            let withSpace = controller.text
            controller.listsEditor.deleteBackward(nil)
            XCTAssertEqual(controller.text.utf16.count, withSpace.utf16.count - 1)
            XCTAssertTrue(controller.text.contains("banana split"), controller.text)
        }
    }

    func testReturnMovesToTheNextRowAndAddsARowOnTheLastWithUndo() throws {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(offset(of: "| 1 | 2", in: source))
        type("\n", in: controller)
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(controller.sourceInsertionLocation, offset(of: "| 3 | 4", in: source))
        type("\n", in: controller)
        let expanded = "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n| 3   | 4   |\n|     |     |"
        XCTAssertEqual(controller.text, expanded)
        let context = try XCTUnwrap(MarkdownTableSource.tableContext(in: controller.text, at: controller.sourceInsertionLocation))
        XCTAssertEqual(context.cursorRow, 3)
        XCTAssertEqual(context.cursorColumn, 1)
        type("5", in: controller)
        XCTAssertEqual(controller.text, "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n| 3   | 4   |\n|     | 5    |", "typing into the new empty cell")
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        undo.undo()
        XCTAssertEqual(controller.text, expanded)
        undo.undo()
        XCTAssertEqual(controller.text, source, "one undo step removes the added row")
    }

    func testBackspaceAtTheStartOfTheFirstBodyRowOnlyMovesTheCaret() {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(offset(of: "| 1", in: source) - 1)
        controller.listsEditor.deleteBackward(nil)
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(controller.sourceInsertionLocation, offset(of: "| a | b", in: source))
        controller.listsEditor.deleteForward(nil)
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(controller.sourceInsertionLocation, offset(of: "| 1", in: source) - 1)
    }

    func testTypingAtRowStartAndTypingAPipeStayInsideCells() throws {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(offset(of: "| 1", in: source, after: false))
        type("x", in: controller)
        XCTAssertEqual(controller.text, "| a | b |\n|---|---|\n| x1 | 2 |")
        controller.goToSourceLocation(controller.text.utf16.count)
        type("|", in: controller)
        XCTAssertEqual(controller.text, "| a | b |\n|---|---|\n| x1 | 2\\| |")
        let undo = try XCTUnwrap(controller.listsEditor.undoManager)
        undo.undo()
        undo.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testRawEditingBlockIsUnaffected() {
        // With the active block's syntax shown, the table under the caret is
        // raw Markdown: typing at a line start is typing at the line start.
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let (controller, window) = editor(source, showSyntax: true)
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(offset(of: "| 1", in: source, after: false))
        XCTAssertFalse(controller.listsEditor.tableLayouts.contains { $0.isGrid })
        type("x", in: controller)
        XCTAssertEqual(controller.text, "| a | b |\n|---|---|\nx| 1 | 2 |")
    }
}
