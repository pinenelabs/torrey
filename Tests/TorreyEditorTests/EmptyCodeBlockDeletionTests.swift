#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Render mode: an empty fenced block goes in one Backspace or forward
/// Delete from any of its code lines, with its fences shown or hidden; a
/// deletion never leaves a block without a code line (invisible with its
/// fences hidden).
@MainActor
final class EmptyCodeBlockDeletionTests: XCTestCase {
    private func editor(_ source: String, showSyntax: Bool) -> (MacEditorViewController, NSWindow) {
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
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    /// Once more after the caret's block shows its syntax, which moves the display.
    private func place(_ controller: MacEditorViewController, _ location: Int) {
        controller.goToSourceLocation(location)
        controller.goToSourceLocation(location)
    }

    /// (source, the caret's source locations on code lines, the result).
    private let cases: [(String, [Int], String)] = [
        ("Above\n\n```\n\n```\n\nBelow", [11], "Above\n\nBelow"),
        ("Above\n```\n\n```\nBelow", [10], "Above\nBelow"),
        ("Above\n\n```swift\n  \n\n```\n\nBelow", [16, 18, 19], "Above\n\nBelow"),
        ("Above\n\n```\n\n```", [11], "Above\n"),
        ("```\n\n```\n\nBelow", [4], "Below"),
        ("Above\n\n~~~~\n\t\n~~~~\nBelow", [12, 13], "Above\n\nBelow"),
    ]

    func testBackspaceAndForwardDeleteRemoveAnEmptyBlock() {
        for showSyntax in [true, false] {
            for (source, carets, expected) in cases {
                let fence = source.contains("~~~~") ? "\n~~~~" : "\n```"
                let closing = (source as NSString).range(of: fence, options: .backwards).location + 1
                let extra = showSyntax ? [closing] : []
                for caret in carets + extra {
                    for forward in [false, true] {
                        let context = "showSyntax=\(showSyntax) forward=\(forward) caret=\(caret) \(source.debugDescription)"
                        let (controller, window) = editor(source, showSyntax: showSyntax)
                        defer { controller.finishEditingSession(); window.close() }
                        place(controller, caret)
                        let view = controller.listsEditor
                        if forward { view.deleteForward(nil) } else { view.deleteBackward(nil) }
                        XCTAssertEqual(controller.text, expected, context)
                        let start = (source as NSString).range(of: source.contains("~~~~") ? "~~~~" : "```").location
                        let landing = expected.hasSuffix("Below") ? min(start, (expected as NSString).range(of: "Below").location)
                            : expected.utf16.count
                        XCTAssertEqual(controller.sourceInsertionLocation, landing, context)
                        view.undoManager?.undo()
                        XCTAssertEqual(controller.text, source, context)
                        view.undoManager?.redo()
                        XCTAssertEqual(controller.text, expected, context)
                    }
                }
            }
        }
    }

    func testFenceCharactersStayOrdinaryEditsWithFencesShown() {
        let source = "Above\n\n```\n\n```\n\nBelow"
        for (caret, expected) in [(10, "Above\n\n``\n\n```\n\nBelow"), (15, "Above\n\n```\n\n``\n\nBelow")] {
            let (controller, window) = editor(source, showSyntax: true)
            defer { controller.finishEditingSession(); window.close() }
            place(controller, caret)
            controller.listsEditor.deleteBackward(nil)
            XCTAssertEqual(controller.text, expected)
        }
    }

    func testABlockWithCodeIsNotRemoved() {
        for showSyntax in [true, false] {
            let source = "Above\n\n```\nx\n```\n\nBelow"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            place(controller, 12)
            controller.listsEditor.deleteBackward(nil)
            XCTAssertEqual(controller.text, "Above\n\n```\n\n```\n\nBelow", "showSyntax=\(showSyntax)")
        }
    }

    func testDeletingAllCodeKeepsOneLineThenBackspaceRemovesTheBlock() {
        let source = "Above\n\n```swift\nlet x = 1\nlet y = 2\n```\n\nBelow"
        let code = (source as NSString).range(of: "let x = 1\nlet y = 2\n")
        for showSyntax in [true, false] {
            for selection in [code, NSRange(location: code.location, length: code.length - 1)] {
                let context = "showSyntax=\(showSyntax) selection=\(selection)"
                let (controller, window) = editor(source, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                let view = controller.listsEditor
                place(controller, code.location)
                let start = controller.renderedPosition(fromSource: selection.location)
                let end = controller.renderedPosition(fromSource: NSMaxRange(selection))
                view.setSelectedRange(NSRange(location: start, length: end - start))
                XCTAssertEqual(controller.sourceRange(fromRendered: view.selectedRange()).location, selection.location, context)
                view.deleteBackward(nil)
                let emptied = "Above\n\n```swift\n\n```\n\nBelow"
                XCTAssertEqual(controller.text, emptied, context)
                XCTAssertEqual(controller.sourceInsertionLocation, code.location, context)
                XCTAssertEqual(view.codeBlockPanels.count, 1, context)
                view.deleteBackward(nil)
                XCTAssertEqual(controller.text, "Above\n\nBelow", context)
                view.undoManager?.undo(); XCTAssertEqual(controller.text, emptied, context)
                view.undoManager?.undo(); XCTAssertEqual(controller.text, source, context)
                view.undoManager?.redo(); XCTAssertEqual(controller.text, emptied, context)
                view.undoManager?.redo(); XCTAssertEqual(controller.text, "Above\n\nBelow", context)
            }
        }
    }

    /// The splice paths display what a full render of the result does.
    func testSpliceMatchesAFullRender() {
        for showSyntax in [true, false] {
            for (source, carets, _) in cases {
                let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showSyntax)
                defer { pair.close() }
                for action in [LegacyEditorPair.Action.caret(carets[0]), .caret(carets[0]), .backspace, .undo, .redo] {
                    pair.perform(action)
                    pair.assertSame("showSyntax=\(showSyntax) \(action) \(source.debugDescription)")
                }
            }
        }
    }
}
#endif
