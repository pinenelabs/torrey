#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
@testable import Torrey

@MainActor
final class FootnoteEditorTests: XCTestCase {
    func testNavigationKeepsSourceSelectionAndUndoAndBypassesHost() throws {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        let source = "First[^a] and again[^a].\n\n[^a]: Body."
        controller.text = source
        controller.setMode(.render)
        let view = controller.listsEditor
        let storage = try XCTUnwrap(view.textStorage)
        let reference = (storage.string as NSString).range(of: "1")
        let link = try XCTUnwrap(storage.attribute(.link, at: reference.location, effectiveRange: nil))
        let selection = view.selectedRange()
        let undo = view.undoManager?.canUndo
        controller.onOpenLink = { _, _ in XCTFail("Footnote escaped to host"); return true }
        XCTAssertTrue(controller.textView(view, clickedOnLink: link, at: reference.location))
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertEqual(view.undoManager?.canUndo, undo)
        XCTAssertTrue(controller.navigateFootnote(at: (source as NSString).range(of: "[^a]:").location))
        XCTAssertNil(controller.linkEditTarget(forSourceSelection: (source as NSString).range(of: "[^a]")))
    }

    func testTypingBesideNumberKeepsLabelIntact() {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.text = "First[^a1] text.\n\n[^a1]: Body."
        controller.setMode(.render)
        let view = controller.listsEditor
        let number = (view.string as NSString).range(of: "1")
        view.insertText("X", replacementRange: NSRange(location: NSMaxRange(number), length: 0))
        XCTAssertEqual(controller.text, "First[^a1]X text.\n\n[^a1]: Body.")
    }

    func testListsKeepsFootnotesLiteral() {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.text = "- First[^a]\n\n[^a]: Body."
        controller.setMode(.lists)
        XCTAssertEqual(controller.text, "- First[^a]\n\n[^a]: Body.")
        XCTAssertTrue(controller.listsEditor.string.contains("[^a]"))
        controller.setMode(.render)
        XCTAssertTrue(controller.listsEditor.string.contains("First1"))
    }
}

extension FootnoteEditorTests {
    func testFootnoteAttributesDoNotExpandStorageDelta() throws {
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        renderer.frontmatterPresentation = .collapsed
        let source = "---\ntitle: Test\n---\n\nOpening text.\n\n" + String(repeating: "Paragraph with reference[^a].\n\n", count: 200) + "[^a]: Body."
        let old = renderer.render(source).attributedString
        let new = renderer.render(source.replacingOccurrences(of: "Opening", with: "OpeningX")).attributedString
        let delta = try XCTUnwrap(AttributedStringDelta(from: old, to: new))
        XCTAssertLessThan(NSMaxRange(delta.range), 40)
        XCTAssertLessThan(delta.replacement.length, 40)
    }

    func testRevealAndAccessibilityLifecycle() {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        controller.text = "First[^a].\n\n[^a]: Body."
        controller.setMode(.render)
        XCTAssertTrue(controller.showSyntaxForActiveBlock)
        XCTAssertTrue(controller.navigateFootnote(at: 9, acceptsTrailingCaret: true))
        XCTAssertFalse(controller.listsEditor.accessibilityCustomActions()?.isEmpty ?? true)
        controller.setMode(.text)
        XCTAssertTrue(controller.listsEditor.accessibilityCustomActions()?.isEmpty ?? true)
    }

    func testDeleteNumberAndUndoPreservesWholeMarker() throws {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(NSSize(width: 600, height: 400))
        window.makeKeyAndOrderFront(nil)
        window.isReleasedWhenClosed = false
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        let source = "First[^a1] text.\n\n[^a1]: Body."
        controller.text = source
        controller.setMode(.render)
        let view = controller.listsEditor
        let number = (view.string as NSString).range(of: "1")
        view.setSelectedRange(NSRange(location: NSMaxRange(number), length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "First text.\n\n[^a1]: Body.")
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(controller.text, source)
    }
}

extension FootnoteEditorTests {
    func testFootnoteContextMenuHasNoLinkOperations() throws {
        let controller = MacEditorViewController()
        controller.recognizesFootnotes = true
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.text = "First[^a].\n\n[^a]: Body."
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 600, height: 400))
        window.makeKeyAndOrderFront(nil)
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.render)
        let view = controller.listsEditor
        view.layoutSubtreeIfNeeded()
        let number = (view.string as NSString).range(of: "1")
        let rect = try XCTUnwrap(view.boundingRect(for: number))
        let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(view.menu(for: event))
        XCTAssertEqual(menu.items.map(\.title), ["Cut", "Copy", "Paste", "Select All"])
    }
}
#endif
