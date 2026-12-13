#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

/// The deferred storage rewrites of a large Text or Highlight document (the
/// idle element-cache purge and the provisional state's full-pass install)
/// run from main-actor tasks, which also run inside `NSTextView`'s
/// mouse-tracking loop. They wait until the drag ends, since replacing the
/// displayed text during a range selection can collapse the drag (Render's
/// `textViewDidChangeSelection`). Without that wait both rewrites did run
/// inside the loop here, yet this drag's selection survived them (they put
/// back the same characters and the selection); the tests keep the drag
/// unrewritten and check the rewrite lands after the button is up.
///
/// A real drag: `mouseDown(with:)` enters AppKit's tracking loop, which reads
/// the drag and mouse-up events posted to the application queue; a task posts
/// the last drag and the mouse-up after the rewrite was due. The tests are
/// synchronous: inside an async test's main-queue job the tracking loop's
/// run loop would not drain the main queue, so no main-actor task could run
/// in it, unlike a drag in the app (`mouseDown` called from event dispatch).
///
/// Named to run last: the drags leave an `NSApp.currentEvent` behind (there
/// is none before, and it cannot be cleared), and a synthetic file drag
/// autoscrolls with it (`MacEditorTextView.updateFileDrag`), which moved
/// `InlineImageEditorTests`' drop target when this ran first.
@MainActor final class ZZDragSelectionRewriteTests: XCTestCase {
    private static let source = LargeMarkdownFixture.document(scale: 0.06)


    private func editor(configure: (MacEditorViewController) -> Void) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        configure(controller)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.text = Self.source
        controller.setMode(.highlight)
        window.makeFirstResponder(controller.listsEditor)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// Drags from `start` through `middle` to `end` (view points), the last
    /// drag and the mouse-up posted `hold` after the button went down.
    /// `during` runs just before those, still inside the tracking loop.
    private func drag(_ view: NSTextView, from start: NSPoint, through middle: NSPoint, to end: NSPoint,
                      hold: Duration, during: @escaping @MainActor () -> Void = {}) {
        NSApp.postEvent(event(.leftMouseDragged, at: middle, in: view), atStart: false)
        var released = false
        let finish = Task { @MainActor in
            try? await Task.sleep(for: hold)
            during()
            released = true
            NSApp.postEvent(self.event(.leftMouseDragged, at: end, in: view), atStart: false)
            NSApp.postEvent(self.event(.leftMouseUp, at: end, in: view), atStart: false)
        }
        // Should the task not run inside the tracking loop, end the drag anyway.
        failsafeRelease = (view, event(.leftMouseUp, at: end, in: view))
        perform(#selector(releaseFailsafe), with: nil, afterDelay: 10, inModes: [.eventTracking])
        view.mouseDown(with: event(.leftMouseDown, at: start, in: view))
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(releaseFailsafe), object: nil)
        finish.cancel()
        XCTAssertTrue(released, "the main-actor task ran inside the tracking loop")
    }

    private var failsafeRelease: (NSView, NSEvent)?
    @objc private func releaseFailsafe() {
        if let (_, up) = failsafeRelease { NSApp.postEvent(up, atStart: false) }
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes.
    private func wait(_ timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    /// Points in the viewport, a few lines apart, away from the gutter.
    private func points(_ view: NSTextView) -> (NSPoint, NSPoint, NSPoint) {
        let visible = view.visibleRect
        return (NSPoint(x: visible.minX + 120, y: visible.minY + 60),
                NSPoint(x: visible.minX + 200, y: visible.minY + 110),
                NSPoint(x: visible.minX + 260, y: visible.minY + 180))
    }

    /// The selection the same drag makes with nothing pending.
    private func referenceSelection(prepare: (MacEditorViewController) -> Void) -> NSRange {
        let (window, controller) = editor { $0.elementCachePurgeDelay = nil }
        defer { window.close(); controller.finishEditingSession() }
        prepare(controller)
        let view = controller.listsEditor
        let (start, middle, end) = points(view)
        drag(view, from: start, through: middle, to: end, hold: .milliseconds(50))
        return view.selectedRange()
    }

    private func typeAtTop(_ controller: MacEditorViewController, _ key: String) {
        controller.goToSourceLocation(0)
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.insertText(key, replacementRange: controller.listsEditor.selectedRange())
        RunLoop.main.run(until: Date())
        controller.view.layoutSubtreeIfNeeded()
    }

    func testPurgeWaitsForTheDragToEnd() {
        let reference = referenceSelection { typeAtTop($0, "x") }
        XCTAssertGreaterThan(reference.length, 0, "the drag selects text")
        let (window, controller) = editor {
            $0.elementCachePurgeTrigger = .zero
            $0.elementCachePurgeDelay = .milliseconds(100)
        }
        defer { window.close(); controller.finishEditingSession() }
        typeAtTop(controller, "x")
        let view = controller.listsEditor
        let purges = controller.elementCachePurgeCount
        var purgedDuringDrag = false
        var trackingDuringDrag = false
        let (start, middle, end) = points(view)
        drag(view, from: start, through: middle, to: end, hold: .milliseconds(600)) {
            purgedDuringDrag = controller.elementCachePurgeCount > purges
            trackingDuringDrag = view.isTrackingPointer
        }
        XCTAssertTrue(trackingDuringDrag, "the text view reports the drag")
        XCTAssertFalse(purgedDuringDrag, "no purge inside the tracking loop")
        XCTAssertEqual(view.selectedRange(), reference, "the drag selection survives")
        XCTAssertFalse(view.isTrackingPointer)
        // The purge, rescheduled, runs once the button is up.
        wait(5) { controller.elementCachePurgeCount > purges }
        XCTAssertEqual(controller.elementCachePurgeCount, purges + 1, "the purge runs after the drag")
        XCTAssertEqual(view.selectedRange(), reference, "the purge keeps the selection")
    }

    func testInstallWaitsForTheDragAndLandsAfterIt() {
        // "[" declines the splice: a 100K document shows it provisionally.
        let reference = referenceSelection { typeAtTop($0, "[") }
        XCTAssertGreaterThan(reference.length, 0, "the drag selects text")
        let (window, controller) = editor {
            $0.elementCachePurgeDelay = nil
            $0.highlightStyleDebounce = .milliseconds(50)
        }
        defer { window.close(); controller.finishEditingSession() }
        typeAtTop(controller, "[")
        XCTAssertTrue(controller.highlightIsProvisional, "a bracket declines")
        let view = controller.listsEditor
        let installs = controller.highlightInstallCount
        var installedDuringDrag = false
        let (start, middle, end) = points(view)
        // Long enough for the full pass off the main actor to finish.
        drag(view, from: start, through: middle, to: end, hold: .milliseconds(2500)) {
            installedDuringDrag = controller.highlightInstallCount > installs
        }
        XCTAssertFalse(installedDuringDrag, "no install inside the tracking loop")
        XCTAssertEqual(view.selectedRange(), reference, "the drag selection survives")
        wait(10) { !controller.highlightIsProvisional }
        XCTAssertFalse(controller.highlightIsProvisional, "the provisional state is installed once the button is up")
        XCTAssertEqual(controller.highlightInstallCount, installs + 1)
        XCTAssertEqual(view.selectedRange(), reference, "the install keeps the selection")
    }
}
#endif
