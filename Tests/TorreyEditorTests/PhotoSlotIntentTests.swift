#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

@available(macOS 27, *)
@MainActor final class PhotoSlotIntentTests: XCTestCase {
    private func withPhoto(size: CGSize, newline: String = "\n", body: Bool,
                           run: (MacEditorViewController, ParagraphReorderHostingView, ParagraphDragRow, CGPoint, String) throws -> Void) throws {
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        c.recognizesFrontmatter = false; c.showSyntaxForActiveBlock = false
        c.imagesEnabled = true
        c.imageDestinationAllowed = { _ in true }
        c.imageProvider = { _ in NSImage(size: size, flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        } }
        let source = ["Above", "![Photo](photo.jpg)", "Below", "End"].joined(separator: newline + newline)
        c.text = source; c.allowsParagraphReordering = true
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = c
        defer { c.finishEditingSession(); w.close() }
        w.setContentSize(NSSize(width: 700, height: 600))
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.setMode(.render)
        w.makeKeyAndOrderFront(nil); w.displayIfNeeded(); c.viewDidLayout()
        c.listsEditor.enclosingScrollView?.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.listsEditor.setFrameSize(NSSize(width: 700, height: 600))
        c.listsEditor.enclosingScrollView?.contentView.scroll(to: .zero)
        c.listsEditor.performWithoutScrolling {}; c.refreshParagraphReorderLayer()
        let host = try XCTUnwrap(c.listsEditor.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
        let row = try XCTUnwrap(host.presentation.rows.first { $0.photoRect != nil })
        let rect = try XCTUnwrap(row.photoRect)
        let pickup = body ? CGPoint(x: rect.midX, y: rect.midY) : CGPoint(x: row.grabberRect.midX, y: row.grabberRect.midY)
        XCTAssertTrue(c.listsEditor.visibleRect.contains(pickup), "Release must exercise an in-editor drop")
        host.floatingPhotoDrag.automaticallyTicks = false
        try run(c, host, row, pickup, source)
    }

    func testHeldPickupAndPostLiftNudgeNeverReorderOrCreateUndo() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for size in [CGSize(width: 600, height: 180), CGSize(width: 300, height: 700)] {
                for body in [true, false] {
                    for nudgeOnReleaseOnly in [false, true] {
                        try withPhoto(size: size, newline: newline, body: body) { c, host, row, pickup, source in
                            let model = host.presentation; let drag = host.floatingPhotoDrag
                            let originalIDs = model.rows.map(\.id)
                            var clock: TimeInterval = 0; drag.now = { clock }
                            c.listsEditor.undoManager?.removeAllActions()
                            var edits = 0; c.onTextChange = { _ in edits += 1 }
                            drag.press(id: row.id, at: pickup, body: body)
                            drag.drag(to: CGPoint(x: pickup.x + 5, y: pickup.y))
                            clock = 0.25; drag.advance(at: clock)
                            let nudge = CGPoint(x: pickup.x + 5, y: pickup.y + 1)
                            if !nudgeOnReleaseOnly { drag.drag(to: nudge) }
                            XCTAssertEqual(model.rows.map(\.id), originalIDs)
                            drag.release(at: nudge)
                            clock = 0.5; drag.advance(at: clock)
                            XCTAssertEqual(c.text, source)
                            XCTAssertEqual(edits, 0)
                            XCTAssertFalse(c.listsEditor.undoManager?.canUndo ?? false)
                            XCTAssertFalse(drag.active)
                        }
                    }
                }
            }
        }
    }

    func testGrabberPressImmediatelyShowsPhotoAndClickIsNoOp() throws {
        try withPhoto(size: CGSize(width: 600, height: 180), body: false) { c, host, row, pickup, source in
            let drag = host.floatingPhotoDrag
            var clock: TimeInterval = 0; drag.now = { clock }
            c.listsEditor.undoManager?.removeAllActions()
            var previews = 0; host.presentation.previewPhoto = { _ in previews += 1 }
            drag.press(id: row.id, at: pickup, body: false)
            XCTAssertTrue(drag.active)
            XCTAssertTrue(try XCTUnwrap(drag.floatingWindow).isVisible)
            let image = try XCTUnwrap((drag.floatingWindow?.contentView as? NSImageView)?.image)
            XCTAssertEqual(image.size, CGSize(width: 600, height: 180))
            // Reuse the attachment, without producing an unused photo bitmap.
            XCTAssertTrue(try XCTUnwrap(host.presentation.rows.first { $0.id == row.id }).image.representations.isEmpty)
            drag.release(at: pickup)
            clock = 0.3; drag.advance(at: clock)
            XCTAssertEqual(c.text, source)
            XCTAssertFalse(c.listsEditor.undoManager?.canUndo ?? false)
            XCTAssertEqual(previews, 0)
            XCTAssertFalse(drag.active)
        }
    }

    func testQuickFlickDuringLiftMovesAndIsUndoable() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for size in [CGSize(width: 600, height: 180), CGSize(width: 300, height: 700)] {
                for body in [true, false] {
                    try withPhoto(size: size, newline: newline, body: body) { c, host, row, pickup, source in
                        let model = host.presentation; let drag = host.floatingPhotoDrag
                        var clock: TimeInterval = 0; drag.now = { clock }
                        drag.press(id: row.id, at: pickup, body: body)
                        drag.drag(to: CGPoint(x: pickup.x + 5, y: pickup.y))
                        clock = 0.12
                        let destination = CGPoint(x: pickup.x, y: pickup.y + 160)
                        XCTAssertTrue(c.listsEditor.visibleRect.contains(destination))
                        drag.drag(to: destination)
                        XCTAssertEqual(model.rows.last?.id, row.id)
                        XCTAssertEqual(c.text, source)
                        drag.release(at: destination)
                        let expected = ["Above", "Below", "End", "![Photo](photo.jpg)"].joined(separator: newline + newline)
                        XCTAssertEqual(c.text, expected)
                        clock = 0.4; drag.advance(at: clock)
                        c.listsEditor.undoManager?.undo(); XCTAssertEqual(c.text, source)
                        c.listsEditor.undoManager?.redo(); XCTAssertEqual(c.text, expected)
                    }
                }
            }
        }
    }

    func testNeighbourMidpointRequiresDeadBandAndCanReturnToSource() throws {
        for body in [true, false] {
            try withPhoto(size: CGSize(width: 600, height: 180), body: body) { c, host, row, pickup, source in
                let model = host.presentation; let drag = host.floatingPhotoDrag
                let originalIDs = model.rows.map(\.id)
                var clock: TimeInterval = 0; drag.now = { clock }
                drag.press(id: row.id, at: pickup, body: body)
                drag.drag(to: CGPoint(x: pickup.x + 5, y: pickup.y))
                clock = 0.25; drag.advance(at: clock)
                let compactHeight = model.height(for: try XCTUnwrap(model.rows.first { $0.id == row.id }))
                let fraction = (pickup.y - row.frame.minY) / row.frame.height
                let below = model.rows[2]
                let midpointTravel = compactHeight * (1 - fraction) + below.frame.height / 2
                for delta: CGFloat in [-1, 1, -1, 1] {
                    drag.drag(to: CGPoint(x: pickup.x, y: pickup.y + midpointTravel + delta))
                    XCTAssertEqual(model.rows.map(\.id), originalIDs, "Jitter around the midpoint must keep the slot")
                }
                let crossed = CGPoint(x: pickup.x, y: pickup.y + midpointTravel + 10)
                drag.drag(to: crossed)
                XCTAssertEqual(model.rows[2].id, row.id)
                drag.drag(to: CGPoint(x: crossed.x, y: crossed.y - 2))
                XCTAssertEqual(model.rows[2].id, row.id, "Small reverse travel must not bounce back")
                drag.drag(to: CGPoint(x: pickup.x, y: pickup.y - compactHeight * fraction + 4))
                XCTAssertEqual(model.rows.map(\.id), originalIDs)
                drag.cancel(); clock = 0.5; drag.advance(at: clock)
                XCTAssertEqual(c.text, source)
            }
        }
    }
}
#endif
