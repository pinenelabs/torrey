#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Render mode: typing a third backtick in front of a line's text wraps that
/// text in a fenced block, as Format → Code Block does, instead of making it
/// the block's info string.
@MainActor
final class CodeFenceWrapEditorTests: XCTestCase {
    private func editor(_ source: String, mode: EditorMode, showSyntax: Bool) -> (MacEditorViewController, NSWindow) {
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

    /// Once more after the caret's block shows its syntax, which moves the display.
    private func place(_ controller: MacEditorViewController, _ location: Int) {
        controller.goToSourceLocation(location)
        controller.goToSourceLocation(location)
    }

    private let cases: [(source: String, expected: String)] = [
        ("Intro\n``Hello world\n\nNext", "Intro\n```\nHello world\n```\n\nNext"),
        ("``Hello world", "```\nHello world\n```\n"),
        ("# Title\n``Hello\n\n```swift\nlet x = 1\n```\nAfter", "# Title\n```\nHello\n```\n\n```swift\nlet x = 1\n```\nAfter"),
    ]

    func testThirdBacktickWrapsTheRestOfTheLine() {
        for showSyntax in [true, false] {
            for (source, expected) in cases {
                let context = "showSyntax=\(showSyntax) \(source.debugDescription)"
                let (controller, window) = editor(source, mode: .render, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                let caret = NSMaxRange((source as NSString).range(of: "``"))
                place(controller, caret)
                XCTAssertEqual(controller.sourceInsertionLocation, caret, context)
                let view = controller.listsEditor
                view.insertText("`", replacementRange: view.selectedRange())
                XCTAssertEqual(controller.text, expected, context)
                XCTAssertEqual(controller.sourceInsertionLocation,
                               NSMaxRange((expected as NSString).range(of: "```\n")), context)
                view.undoManager?.undo(); XCTAssertEqual(controller.text, source, context)
                view.undoManager?.redo(); XCTAssertEqual(controller.text, expected, context)
            }
        }
    }

    func testTextAndHighlightModesTypeTheBacktick() {
        for mode in [EditorMode.text, .highlight] {
            let source = "Intro\n``Hello world"
            let (controller, window) = editor(source, mode: mode, showSyntax: true)
            defer { controller.finishEditingSession(); window.close() }
            controller.listsEditor.setSelectedRange(NSRange(location: 8, length: 0))
            controller.listsEditor.insertText("`", replacementRange: controller.listsEditor.selectedRange())
            XCTAssertEqual(controller.text, "Intro\n```Hello world", "\(mode)")
        }
    }

    /// The splice paths display what a full render of the result does.
    func testSpliceMatchesAFullRender() {
        for showSyntax in [true, false] {
            for (source, _) in cases {
                let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showSyntax)
                defer { pair.close() }
                let caret = NSMaxRange((source as NSString).range(of: "``"))
                for action in [LegacyEditorPair.Action.caret(caret), .caret(caret), .type("`"), .undo, .redo] {
                    pair.perform(action)
                    pair.assertSame("showSyntax=\(showSyntax) \(action) \(source.debugDescription)")
                }
            }
        }
    }
}
#endif
