#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

@MainActor
final class RenderCheckboxTests: XCTestCase {
    private func editor(_ source: String, showSyntax: Bool) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = showSyntax
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 700, height: 600))
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func checkboxRects(in view: MacEditorTextView) -> [NSRect] {
        guard let storage = view.textStorage else { return [] }
        var rects: [NSRect] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value is NSTextAttachment, let rect = view.boundingRect(for: NSRange(location: range.location, length: 1)) {
                rects.append(rect)
            }
        }
        return rects
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in view: MacEditorTextView, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }

    private func click(_ point: NSPoint, in view: MacEditorTextView, window: NSWindow) throws {
        view.mouseDown(with: try event(.leftMouseDown, at: point, in: view, window: window))
        view.mouseUp(with: try event(.leftMouseUp, at: point, in: view, window: window))
    }

    func testCursorUpdatesUsePointingHandOnlyOverRenderedCheckboxes() throws {
        defer { NSCursor.arrow.set() }
        for showSyntax in [true, false] {
            let source = "Intro\n\n- [ ] First task\n- [x] Second task\n\nAfter"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let selection = view.selectedRange()
            let boxes = checkboxRects(in: view)
            XCTAssertEqual(boxes.count, 2)
            view.updateTrackingAreas()
            for box in boxes {
                let point = NSPoint(x: box.midX, y: box.midY)
                XCTAssertTrue(view.trackingAreas.contains { $0.options.contains(.cursorUpdate) && $0.rect.contains(point) })
                let update = try XCTUnwrap(NSEvent.enterExitEvent(with: .cursorUpdate,
                    location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: 0, userData: nil))
                NSCursor.iBeam.set()
                view.cursorUpdate(with: update)
                XCTAssertEqual(NSCursor.current, .pointingHand)
            }
            let label = try XCTUnwrap(view.boundingRect(for: (view.string as NSString).range(of: "First task")))
            let leave = try XCTUnwrap(NSEvent.enterExitEvent(with: .cursorUpdate,
                location: view.convert(NSPoint(x: label.midX, y: label.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: 0, userData: nil))
            view.cursorUpdate(with: leave)
            XCTAssertEqual(NSCursor.current, .iBeam)
            XCTAssertEqual(controller.text, source)
            XCTAssertEqual(view.selectedRange(), selection)
        }
    }

    func testCheckboxHitChecksAndUnchecksWithoutMovingTheCaret() async throws {
        for showSyntax in [true, false] {
            let source = "Intro 🐳\n\n- [ ] First **task**\n- [X] Second task\n"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            try await Task.sleep(for: .milliseconds(30))
            let view = controller.listsEditor
            let selection = view.selectedRange()
            var changes = 0
            controller.onTextChange = { _ in changes += 1 }
            let rect = try XCTUnwrap(checkboxRects(in: view).first)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            XCTAssertTrue(view.visibleRect.contains(point))
            try click(point, in: view, window: window)
            XCTAssertEqual(controller.text, source.replacingOccurrences(of: "- [ ] First", with: "- [x] First"))
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(changes, 1)
            let secondRect = try XCTUnwrap(checkboxRects(in: view).first)
            try click(NSPoint(x: secondRect.midX, y: secondRect.midY), in: view, window: window)
            XCTAssertEqual(controller.text, source)
            XCTAssertEqual(changes, 2)
        }
    }

    func testCheckedMarkerAndSelectionRestoreExactlyWithUndoRedo() throws {
        for showSyntax in [true, false] {
            let source = "Intro 🐳\n\n- [ ] First\n  - [X] Nested **task**\n"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            view.setSelectedRange(NSRange(location: 0, length: 5))
            let selection = view.selectedRange()
            let boxes = checkboxRects(in: view)
            XCTAssertEqual(boxes.count, 2)
            let rect = try XCTUnwrap(boxes.last)
            XCTAssertTrue(controller.toggleRenderCheckbox(at: NSPoint(x: rect.midX, y: rect.midY)))
            let unchecked = source.replacingOccurrences(of: "[X]", with: "[ ]")
            XCTAssertEqual(controller.text, unchecked)
            XCTAssertEqual(view.selectedRange(), selection)
            let undo = try XCTUnwrap(view.undoManager)
            XCTAssertEqual(undo.undoActionName, "Toggle Checkbox")
            undo.undo()
            XCTAssertEqual(controller.text, source)
            XCTAssertEqual(view.selectedRange(), selection)
            undo.redo()
            XCTAssertEqual(controller.text, unchecked)
            XCTAssertEqual(view.selectedRange(), selection)
        }
    }

    func testTextIndentAndWrappedLinesDoNotToggleCheckboxes() throws {
        let source = "Intro\n\n- Parent\n  - [ ] Task " + String(repeating: "wrapped words ", count: 20) + "\n\nAfter"
        let (controller, window) = editor(source, showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let rect = try XCTUnwrap(checkboxRects(in: view).first)
        let label = try XCTUnwrap(view.boundingRect(for: (view.string as NSString).range(of: "Task")))
        for point in [NSPoint(x: label.midX, y: label.midY),
                      NSPoint(x: rect.minX - 10, y: rect.midY),
                      NSPoint(x: rect.maxX + 60, y: rect.midY),
                      NSPoint(x: rect.midX, y: rect.maxY + 20)] {
            XCTAssertFalse(controller.toggleRenderCheckbox(at: point))
            XCTAssertEqual(controller.text, source)
        }
        XCTAssertTrue(controller.toggleRenderCheckbox(at: NSPoint(x: rect.minX - 2, y: rect.midY)))
        XCTAssertEqual(controller.text, source.replacingOccurrences(of: "[ ]", with: "[x]"))
    }

    func testCheckboxHitRespectsReadOnlyAndMode() throws {
        let source = "Intro\n\n- [ ] Task\n"
        let (controller, window) = editor(source, showSyntax: true)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let rect = try XCTUnwrap(checkboxRects(in: view).first)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        XCTAssertNotNil(view.checkboxAtPoint?(point))
        controller.isEditable = false
        XCTAssertNil(view.checkboxAtPoint?(point))
        XCTAssertFalse(controller.toggleRenderCheckbox(at: point))
        XCTAssertEqual(controller.text, source)
        controller.isEditable = true
        controller.setMode(.highlight)
        XCTAssertFalse(controller.toggleRenderCheckbox(at: point))
        XCTAssertEqual(controller.text, source)
    }

    func testCheckboxDragSelectsTextAndCancelledPressDoesNotToggle() throws {
        for showSyntax in [true, false] {
            let source = "Intro\n\n- [ ] Task with words\n\nAfter"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let rect = try XCTUnwrap(checkboxRects(in: view).first)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            let words = try XCTUnwrap(view.boundingRect(for: (view.string as NSString).range(of: "words")))
            let end = NSPoint(x: words.maxX, y: words.midY)
            view.mouseDown(with: try event(.leftMouseDown, at: point, in: view, window: window))
            view.mouseDragged(with: try event(.leftMouseDragged, at: end, in: view, window: window))
            view.mouseUp(with: try event(.leftMouseUp, at: end, in: view, window: window))
            XCTAssertEqual(controller.text, source)
            XCTAssertGreaterThan(view.selectedRange().length, 0)

            view.mouseDown(with: try event(.leftMouseDown, at: point, in: view, window: window))
            view.cancelOperation(nil)
            view.mouseUp(with: try event(.leftMouseUp, at: point, in: view, window: window))
            XCTAssertEqual(controller.text, source)

            view.mouseDown(with: try event(.leftMouseDown, at: point, in: view, window: window))
            view.mouseUp(with: try event(.leftMouseUp, at: end, in: view, window: window))
            XCTAssertEqual(controller.text, source)
            try click(point, in: view, window: window)
            XCTAssertEqual(controller.text, source.replacingOccurrences(of: "[ ]", with: "[x]"))
        }
    }
}
#endif
