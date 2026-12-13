#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Render mode: the space that completes a typed heading marker at a line's
/// visible start sets the line's heading level, replacing any marker it had
/// and hoisting the marker out of hidden syntax, with the syntax shown or hidden.
@MainActor
final class HeadingMarkerEditorTests: XCTestCase {
    private func editor(_ source: String, mode: EditorMode = .render, showSyntax: Bool) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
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
        return (controller, window)
    }

    /// Types a space with the caret at `caret` (source) and checks the result,
    /// the caret, and one undo and redo.
    private func check(_ line: String, caret: Int, showSyntax: Bool, mode: EditorMode = .render,
                       expected: String, expectedCaret: Int?, file: StaticString = #filePath, lineNumber: UInt = #line) {
        let prefix = "Intro\n\n", suffix = "\n\nNext"
        let source = prefix + line + suffix
        let context = "showSyntax=\(showSyntax) \(mode) \(line.debugDescription)"
        let (controller, window) = editor(source, mode: mode, showSyntax: showSyntax)
        defer { controller.finishEditingSession(); window.close() }
        let location = prefix.utf16.count + caret
        if mode.usesRenderedText {
            controller.goToSourceLocation(location)
            controller.goToSourceLocation(location)  // again once the caret's block shows its syntax
        } else {
            controller.listsEditor.setSelectedRange(NSRange(location: location, length: 0))
        }
        XCTAssertEqual(controller.sourceInsertionLocation, location, context, file: file, line: lineNumber)
        let view = controller.listsEditor
        view.insertText(" ", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, prefix + expected + suffix, context, file: file, line: lineNumber)
        if let expectedCaret {
            // Where the caret shows: before hidden delimiters it reads back after them.
            XCTAssertEqual(view.selectedRange(), NSRange(location: controller.renderedPosition(fromSource: prefix.utf16.count + expectedCaret),
                                                         length: 0), context, file: file, line: lineNumber)
        }
        view.undoManager?.undo(); XCTAssertEqual(controller.text, source, context, file: file, line: lineNumber)
        view.undoManager?.redo(); XCTAssertEqual(controller.text, prefix + expected + suffix, context, file: file, line: lineNumber)
    }

    private func hashes(_ count: Int) -> String { String(repeating: "#", count: count) }

    func testTypedLevelReplacesTheExistingLevelWithSyntaxShown() {
        for typed in [1, 3, 6] {
            for existing in [1, 2, 6] {
                check(hashes(typed) + hashes(existing) + " Title", caret: typed, showSyntax: true,
                      expected: hashes(typed) + " Title", expectedCaret: typed + 1)
            }
        }
        check("##" + "# **Daily Review** and **Complete presentation** ", caret: 2, showSyntax: true,
              expected: "## **Daily Review** and **Complete presentation** ", expectedCaret: 3)
    }

    func testTypedLevelReplacesTheExistingLevelWithSyntaxHidden() {
        for typed in [1, 3, 6] {
            for existing in [1, 2, 6] {
                check(hashes(existing) + " " + hashes(typed) + "Title", caret: existing + 1 + typed, showSyntax: false,
                      expected: hashes(typed) + " Title", expectedCaret: typed + 1)
            }
        }
    }

    func testBoldHeadingLineInBothPresentations() {
        let text = "**Daily Review** and **Complete presentation** "
        check("#### " + text, caret: 3, showSyntax: true, expected: "### " + text, expectedCaret: 4)
        check("# **###" + text.dropFirst(2), caret: 7, showSyntax: false, expected: "### " + text, expectedCaret: 4)
    }

    func testHiddenLeadingDelimitersMoveBehindTheMarker() {
        check("**###Daily Review** and more", caret: 5, showSyntax: false,
              expected: "### **Daily Review** and more", expectedCaret: 4)
        check("~~##struck~~ text", caret: 4, showSyntax: false, expected: "## ~~struck~~ text", expectedCaret: 3)
        check("# *###Note* here", caret: 6, showSyntax: false, expected: "### *Note* here", expectedCaret: 4)
    }

    func testOtherSpacesStayOrdinary() {
        for showSyntax in [true, false] {
            check("Some ###text", caret: 8, showSyntax: showSyntax, expected: "Some ### text", expectedCaret: 9)
            check("- ###Title", caret: 5, showSyntax: showSyntax, expected: "- ### Title", expectedCaret: nil)
            check("> ###Title", caret: 5, showSyntax: showSyntax, expected: "> ### Title", expectedCaret: nil)
        }
        check("# #######Title", caret: 9, showSyntax: false, expected: "# ####### Title", expectedCaret: 10)
        check("#######Title", caret: 7, showSyntax: true, expected: "####### Title", expectedCaret: 8)
        for mode in [EditorMode.text, .highlight] {
            check("###" + "# Title", caret: 3, showSyntax: true, mode: mode, expected: "### # Title", expectedCaret: 4)
        }
    }

    /// The splice paths display what a full render of the result does.
    func testSpliceMatchesAFullRender() {
        for (source, caret, showSyntax) in [("Intro\n\n###### Title\n\nNext", 10, true), ("Intro\n\n## ###Title\n\nNext", 13, false),
                                            ("Intro\n\n**###Bold** text\n\nNext", 12, false)] {
            let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showSyntax)
            defer { pair.close() }
            for action in [LegacyEditorPair.Action.caret(caret), .caret(caret), .type(" "), .undo, .redo] {
                pair.perform(action)
                pair.assertSame("showSyntax=\(showSyntax) \(action) \(source.debugDescription)")
            }
        }
    }
}
#endif
