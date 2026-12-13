#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Typing a fenced block in Render mode paints its background from the third
/// backtick on, over the caret's line, without the panel jumping as the
/// block's empty lines fill in.
@MainActor
final class CodeBlockPanelEditorTests: XCTestCase {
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
        return (controller, window)
    }

    private func type(_ text: String, in controller: MacEditorViewController) {
        let view = controller.listsEditor
        view.insertText(text, replacementRange: view.selectedRange())
    }

    func testPanelCoversTheCaretLineAtEveryStepOfTypingABlock() async throws {
        for showSyntax in [false, true] {
            for prefix in ["", "Before\n"] {
                for suffix in ["", "\nAfter"] {
                    let (controller, window) = editor(prefix + "``" + suffix, showSyntax: showSyntax)
                    defer { controller.finishEditingSession(); window.close() }
                    controller.goToSourceLocation(prefix.utf16.count + 2)
                    var top: CGFloat?
                    var bottoms: [String: CGFloat] = [:]
                    let steps = [("`", "```\n\n```"), ("x", "```\nx\n```"), ("\n", "```\nx\n\n```"), ("y", "```\nx\ny\n```")]
                    for (typed, block) in steps {
                        type(typed, in: controller)
                        try await Task.sleep(for: .milliseconds(30))
                        let context = "showSyntax=\(showSyntax) source=\((prefix + block + suffix).debugDescription)"
                        XCTAssertEqual(controller.text, prefix + block + suffix, context)
                        let view = controller.listsEditor
                        XCTAssertEqual(view.codeBlockPanels.count, 1, context)
                        let panel = try XCTUnwrap(view.codeBlockPanels.first.flatMap { view.lineBounds(for: $0) }, context)
                        let caret = try XCTUnwrap(view.insertionRect(at: view.selectedRange().location), context)
                        XCTAssertTrue(panel.minY <= caret.midY && caret.midY <= panel.maxY, "\(context) panel=\(panel) caret=\(caret)")
                        if let top { XCTAssertEqual(panel.minY, top, accuracy: 0.5, context) }
                        top = panel.minY
                        bottoms[block] = panel.maxY
                    }
                    guard !showSyntax else { continue }
                    // Hidden fences: an empty line spans what its first character will.
                    let pairContext = "prefix=\(prefix.debugDescription) suffix=\(suffix.debugDescription) bottoms=\(bottoms)"
                    XCTAssertEqual(try XCTUnwrap(bottoms["```\n\n```"]), try XCTUnwrap(bottoms["```\nx\n```"]), accuracy: 0.5, pairContext)
                    XCTAssertEqual(try XCTUnwrap(bottoms["```\nx\n\n```"]), try XCTUnwrap(bottoms["```\nx\ny\n```"]), accuracy: 0.5, pairContext)
                }
            }
        }
    }

    /// A fence that never closes is a block to the end of the document: the
    /// caret after a `"```"` that ends it, or on the empty line after it, is
    /// on the panel at once, with the block's syntax shown or hidden and in
    /// Highlight mode.
    func testUnclosedFenceAtTheEndCoversTheCaretLine() async throws {
        for mode in [EditorMode.render, .highlight] {
            for showSyntax in [true, false] {
                for source in ["```", "Before\n```", "Before\n```\n", "Before\n```swift\nx\n", "Before\n```\nx"] {
                    let (controller, window) = editor(source, showSyntax: showSyntax)
                    defer { controller.finishEditingSession(); window.close() }
                    if mode == .highlight { controller.setMode(.highlight) }
                    controller.goToSourceLocation(source.utf16.count)
                    try await Task.sleep(for: .milliseconds(30))
                    let context = "\(mode) showSyntax=\(showSyntax) source=\(source.debugDescription)"
                    XCTAssertEqual(controller.text, source, context)
                    let view = controller.listsEditor
                    XCTAssertEqual(view.codeBlockPanels.count, 1, context)
                    let panel = try XCTUnwrap(view.codeBlockPanels.first.flatMap { view.lineBounds(for: $0) }, context)
                    let caret = try XCTUnwrap(view.insertionRect(at: view.selectedRange().location), context)
                    XCTAssertTrue(panel.minY <= caret.midY && caret.midY <= panel.maxY, "\(context) panel=\(panel) caret=\(caret)")
                }
            }
        }
    }

    func testPanelKeepsTheEmptyLastLineAfterLeavingTheBlock() throws {
        for suffix in ["", "\nAfter"] {
            let source = "Before\n```\ncode\n\n```" + suffix
            let (controller, window) = editor(source, showSyntax: false)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(0)
            let view = controller.listsEditor
            let codeBlock = try XCTUnwrap(view.codeBlockPanels.first)
            XCTAssertTrue(codeBlock.endsWithEmptyLine, suffix)
            let panel = try XCTUnwrap(view.lineBounds(for: codeBlock))
            let emptyLine = try XCTUnwrap(view.insertionRect(at: NSMaxRange(codeBlock.range)))
            XCTAssertTrue(panel.minY <= emptyLine.midY && emptyLine.midY <= panel.maxY, "\(suffix) panel=\(panel) line=\(emptyLine)")
        }
    }
}
#endif
