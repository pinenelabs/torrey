import XCTest
import Foundation
import TorreySyntax
@testable import TorreyEditor

final class ParagraphReorderDocumentTests: XCTestCase {
    func testAuthoredParagraphsAndPhotosMoveWithoutAddingBlankLines() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for trailing in ["", newline] {
                let lines = ["Alpha **bold**", "![Photo](photo.jpg)", "Beta 🐳", "Gamma"]
                let source = lines.joined(separator: newline) + trailing
                let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
                XCTAssertEqual(document.ranges.count, 4)
                let moved = try XCTUnwrap(document.moving(1, before: nil))
                XCTAssertEqual(moved.text, [lines[0], lines[2], lines[3], lines[1]].joined(separator: newline) + trailing)
                XCTAssertEqual((moved.text as NSString).substring(with: moved.selection), lines[1])
                XCTAssertNil(document.moving(1, before: 2))
                XCTAssertNil(document.moving(1, before: 1))
                XCTAssertNil(document.moving(-1, before: nil))
            }
        }
    }

    func testContainersAndMultilineInlineSyntaxStayWhole() throws {
        // Quotes, fences, tables, headings and multi-line links are one row each; every list item is its own.
        let blocks = ["# Heading", "- One\n  - Child\n- Two", "> A quote\n> second line", "```swift\nlet x = 1\nlet y = 2\n```", "| A | B |\n| --- | --- |\n| 1 | 2 |", "A [link\ncontinued](https://example.com)"]
        let source = blocks.joined(separator: "\n\n")
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        XCTAssertEqual(document.ranges.map { (source as NSString).substring(with: $0) },
                       ["# Heading", "- One", "  - Child", "- Two"] + Array(blocks.dropFirst(2)))
        // The code fence (row 5) moves to the end, keeping every gap in its slot.
        XCTAssertEqual(try XCTUnwrap(document.moving(5, before: nil)).text,
                       [blocks[0], blocks[1], blocks[2], blocks[4], blocks[5], blocks[3]].joined(separator: "\n\n"))
    }

    func testFrontmatterStaysAndUntouchedGapsKeepTheirSize() throws {
        let prefix = "---\ntitle: Test\n---\n\n"
        let source = prefix + "Alpha\n\n\nBeta\n\nGamma\n"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: true)
        XCTAssertEqual(document.ranges.count, 3)
        XCTAssertEqual(try XCTUnwrap(document.moving(2, before: 0)).text, prefix + "Gamma\n\n\nAlpha\n\n\nBeta\n")
    }

    func testRepairsNewNeighborsThatChangeMarkdownMeaning() {
        let source = "Alpha\n\n2. Item\n\nBeta\nGamma"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
        // Put between single-return prose as-is, the item would turn into a lazy continuation or
        // plain text. A blank line at the junction keeps both blocks what they were.
        XCTAssertEqual(document.moving(1, before: 3)?.text, "Alpha\n\nBeta\n\n2. Item\n\nGamma")
    }
}

#if os(macOS)
import AppKit
import UniformTypeIdentifiers
import CoreTransferable
@MainActor final class ParagraphReorderEditorTests: XCTestCase {
    func testFloatingPhotoKeepsWholeImageAndPickupAnchorDuringLift() {
        for size in [CGSize(width: 600, height: 180), CGSize(width: 300, height: 700)] {
            let photo = CGRect(origin: CGPoint(x: 24, y: 120), size: size)
            let scale = min(180 / size.width, 140 / size.height)
            let compact = CGSize(width: size.width * scale, height: size.height * scale)
            for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1)] {
                let pickup = CGPoint(x: photo.minX + size.width * anchor.x, y: photo.minY + size.height * anchor.y)
                let geometry = FloatingPhotoGeometry(original: photo, compact: compact, pickup: pickup, fromGrabber: false)
                XCTAssertEqual(geometry.frame(pointer: pickup, progress: 0), photo)
                for p: CGFloat in [0, 0.5, 1] {
                    let frame = geometry.frame(pointer: pickup, progress: p)
                    XCTAssertEqual(frame.width / frame.height, size.width / size.height, accuracy: 0.001)
                    XCTAssertEqual(frame.minX + frame.width * anchor.x, pickup.x, accuracy: 0.001)
                    XCTAssertEqual(frame.minY + frame.height * anchor.y, pickup.y, accuracy: 0.001)
                }
                XCTAssertEqual(geometry.frame(pointer: pickup, progress: 1).size.width, compact.width, accuracy: 0.001)
            }
            let pickup = CGPoint(x: 750, y: photo.midY)
            let geometry = FloatingPhotoGeometry(original: photo, compact: compact, pickup: pickup, fromGrabber: true)
            XCTAssertEqual(geometry.frame(pointer: pickup, progress: 0), photo)
            XCTAssertEqual(geometry.frame(pointer: pickup, progress: 1).maxX, pickup.x, accuracy: 0.001)
            XCTAssertEqual(geometry.frame(pointer: pickup, progress: 1).midY, pickup.y, accuracy: 0.001)
        }
        XCTAssertEqual(FloatingPhotoGeometry.eased(0, duration: 0.2), 0)
        XCTAssertEqual(FloatingPhotoGeometry.eased(0.1, duration: 0.2), 0.5, accuracy: 0.001)
        XCTAssertEqual(FloatingPhotoGeometry.eased(0.2, duration: 0.2), 1)
    }

    @available(macOS 27, *)
    func testPhotoPreviewUsesImageBoundsAndOnlyMovingRowCompacts() throws {
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        c.recognizesFrontmatter = false; c.showSyntaxForActiveBlock = false
        c.imagesEnabled = true
        c.imageDestinationAllowed = { _ in true }
        c.imageProvider = { _ in NSImage(size: NSSize(width: 600, height: 180), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        } }
        c.text = "Above\n\n![Photo](photo.jpg)\n\nBelow"
        c.allowsParagraphReordering = true
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = c
        defer { c.finishEditingSession(); w.close() }
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.setMode(.render)
        c.listsEditor.performWithoutScrolling {}
        c.refreshParagraphReorderLayer()
        let host = try XCTUnwrap(c.listsEditor.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
        XCTAssertEqual(host.presentation.begin?(), true)
        let row = try XCTUnwrap(host.presentation.rows.first { $0.photoImage != nil })
        let photo = try XCTUnwrap(row.photoRect)
        XCTAssertEqual(photo.width / photo.height, 600 / 180, accuracy: 0.001)
        XCTAssertGreaterThan(row.frame.height, photo.height)
        XCTAssertGreaterThanOrEqual(photo.minY, row.frame.minY)
        XCTAssertLessThanOrEqual(photo.maxY, row.frame.maxY)
        let size = try XCTUnwrap(row.compactPhotoSize)
        XCTAssertEqual(size.width, 180, accuracy: 0.001)
        XCTAssertEqual(size.height, 54, accuracy: 0.001)
        host.presentation.compactPhotoID = row.id
        host.presentation.photoLiftProgress = 1
        XCTAssertEqual(host.presentation.height(for: row), 54, accuracy: 0.001)
        let other = try XCTUnwrap(host.presentation.rows.first { $0.id != row.id })
        XCTAssertEqual(host.presentation.height(for: other), other.frame.height)
        host.presentation.compactPhotoID = nil
        XCTAssertEqual(host.presentation.height(for: row), row.frame.height)
        XCTAssertEqual(c.text, "Above\n\n![Photo](photo.jpg)\n\nBelow")
    }

    @available(macOS 27, *)
    func testFloatingPhotoLiftDropCancelAndStaleSource() throws {
        for body in [true, false] {
            let c = MacEditorViewController(); c.loadViewIfNeeded()
            c.recognizesFrontmatter = false; c.showSyntaxForActiveBlock = false
            c.imagesEnabled = true
            c.imageDestinationAllowed = { _ in true }
            c.imageProvider = { _ in NSImage(size: NSSize(width: 600, height: 180), flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill(); return true
            } }
            let source = "Above\n\n![Photo](photo.jpg)\n\nBelow"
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
            let model = host.presentation; let drag = host.floatingPhotoDrag
            drag.automaticallyTicks = false
            var clock: TimeInterval = 0; drag.now = { clock }
            var previews = 0; model.previewPhoto = { _ in previews += 1 }
            let row = try XCTUnwrap(model.rows.first { $0.photoRect != nil })
            let photo = try XCTUnwrap(row.photoRect)
            let pickup = body ? CGPoint(x: photo.midX, y: photo.midY) : CGPoint(x: row.grabberRect.midX, y: row.grabberRect.midY)
            if body {
                drag.press(id: row.id, at: pickup, body: body)
                drag.drag(to: CGPoint(x: pickup.x + 1, y: pickup.y))
                XCTAssertFalse(drag.active); XCTAssertFalse(model.dragging)
                drag.release(at: pickup); XCTAssertEqual(previews, 1)
            }
            drag.press(id: row.id, at: pickup, body: body)
            let pointer = CGPoint(x: pickup.x + 5, y: pickup.y)
            drag.drag(to: pointer)
            XCTAssertTrue(drag.active); XCTAssertNotNil(drag.floatingWindow)
            XCTAssertEqual(c.text, source)
            let compact = try XCTUnwrap(model.rows.first { $0.id == row.id }?.compactPhotoSize)
            if !drag.reduceMotion {
                XCTAssertEqual(model.height(for: row), row.frame.height, accuracy: 0.001)
                clock = 0.1; drag.advance(at: clock)
                XCTAssertEqual(model.photoLiftProgress, 0.5, accuracy: 0.001)
                XCTAssertEqual(model.height(for: model.rows.first { $0.id == row.id }!), (row.frame.height + compact.height) / 2, accuracy: 0.001)
            }
            clock = 0.2; drag.advance(at: clock)
            XCTAssertEqual(drag.floatingWindow!.frame.width, compact.width, accuracy: 0.001)
            XCTAssertEqual(drag.floatingWindow!.frame.height, compact.height, accuracy: 0.001)
            XCTAssertEqual((drag.floatingWindow!.contentView as? NSImageView)?.image?.size, CGSize(width: 600, height: 180))
            let destination = CGPoint(x: photo.midX, y: min(c.listsEditor.visibleRect.maxY - 10, row.frame.maxY + 100))
            drag.drag(to: destination)
            XCTAssertEqual(model.rows.last?.id, row.id)
            XCTAssertEqual(c.text, source, "Hovering changes presentation only")
            drag.release(at: destination)
            XCTAssertEqual(c.text, "Above\n\nBelow\n\n![Photo](photo.jpg)")
            clock = 0.4; drag.advance(at: clock)
            XCTAssertFalse(drag.active); XCTAssertNil(drag.floatingWindow)
            c.listsEditor.undoManager?.undo(); XCTAssertEqual(c.text, source)
            c.refreshParagraphReorderLayer()
            let restored = try XCTUnwrap(model.rows.first { $0.photoRect != nil })
            drag.press(id: restored.id, at: pickup, body: body); drag.drag(to: pointer)
            drag.drag(to: destination); drag.cancel()
            clock = 0.6; drag.advance(at: clock + 0.001)
            XCTAssertFalse(drag.active); XCTAssertEqual(c.text, source)
            c.refreshParagraphReorderLayer()
            let stationary = try XCTUnwrap(model.rows.first { $0.photoRect != nil })
            drag.press(id: stationary.id, at: pickup, body: body); drag.drag(to: pointer)
            clock = 0.9; drag.advance(at: clock)
            drag.release(at: pointer)
            clock = 1.2; drag.advance(at: clock)
            XCTAssertEqual(c.text, source, "Shrinking under a stationary pointer must not select a different slot")
            c.refreshParagraphReorderLayer()
            let fresh = try XCTUnwrap(model.rows.first { $0.photoRect != nil })
            drag.press(id: fresh.id, at: pickup, body: body); drag.drag(to: pointer)
            c.text = "Different entry"
            drag.advance(at: 1.5)
            XCTAssertFalse(drag.active); XCTAssertNil(drag.floatingWindow)
            XCTAssertEqual(c.text, "Different entry")
        }
    }

    @available(macOS 27, *)
    func testDragPayloadMatchesNativeDestinationWithoutHostTypeDeclarations() async throws {
        let item = ParagraphDragItem(id: UUID().uuidString + ":1")
        // SwiftUI's native reorder destination registers public.data/public.item.
        // A custom exported UTI without a host Info.plist declaration has neither
        // conformance: pickup succeeds, but AppKit never offers it to the target.
        let types = item.exportedContentTypes(.ownProcess)
        XCTAssertFalse(types.isEmpty)
        XCTAssertTrue(types.allSatisfy { $0.conforms(to: .data) && $0.conforms(to: .item) })
        XCTAssertTrue(item.exportedContentTypes(.all).isEmpty)
        let data = try await item.exported(as: .json)
        let decoded = try await ParagraphDragItem(importing: data, contentType: .json)
        XCTAssertEqual(decoded.id, item.id)
    }

    @available(macOS 27, *)
    func testNativeOverlayGeometryEditingPassthroughAndStaleSessionGuards() throws {
        let source = "# Heading\n\nAlpha " + String(repeating: "wrapped words ", count: 20) + "\n\nBeta"
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        c.recognizesFrontmatter = false; c.text = source; c.showSyntaxForActiveBlock = false
        c.allowsParagraphReordering = true
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = c
        defer { c.finishEditingSession(); w.close() }
        w.setContentSize(NSSize(width: 700, height: 600))
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.setMode(.render)
        let v = c.listsEditor
        v.enclosingScrollView?.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        v.setFrameSize(NSSize(width: 700, height: 1000))
        v.textContainer?.containerSize = NSSize(width: v.bounds.width - 2 * v.textContainerInset.width, height: CGFloat.greatestFiniteMagnitude)
        v.performWithoutScrolling {}
        c.refreshParagraphReorderLayer()
        let host = try XCTUnwrap(v.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
        XCTAssertFalse(host.isHidden); XCTAssertEqual(host.presentation.rows.count, 3)
        let row = host.presentation.rows[1]
        XCTAssertGreaterThan(row.frame.height, host.presentation.rows[2].frame.height * 2)
        XCTAssertTrue(row.image.representations.isEmpty) // No rasterization during typing.
        XCTAssertNil(host.hitTest(NSPoint(x: 100, y: row.frame.midY)))
        let content = try XCTUnwrap(row.contentRect)
        let handlePoint = NSPoint(x: row.grabberRect.midX, y: row.grabberRect.midY)
        XCTAssertEqual(row.grabberRect.midY, content.midY, accuracy: 0.001)
        XCTAssertLessThan(content.maxY, row.frame.maxY) // Exclude separator spacing.
        XCTAssertNotNil(host.hitTest(handlePoint))
        XCTAssertNil(host.hitTest(NSPoint(x: handlePoint.x, y: row.frame.minY + 1)))
        XCTAssertNil(v.paragraphHoverRect(at: handlePoint)) // Host opt-in still applies.
        v.showsParagraphHover = true
        let textPoint = NSPoint(x: content.minX + 2, y: content.minY + 2)
        XCTAssertEqual(try XCTUnwrap(v.paragraphHoverRect(at: handlePoint)),
                       try XCTUnwrap(v.paragraphHoverRect(at: textPoint)))
        host.isHidden = true
        XCTAssertNil(v.paragraphHoverRect(at: handlePoint))
        host.isHidden = false
        XCTAssertEqual(host.presentation.begin?(), true)
        XCTAssertFalse(host.presentation.rows[1].image.representations.isEmpty)
        let plain = try XCTUnwrap(host.presentation.rows[1].image.representations.first as? NSBitmapImageRep)
        let panel = try XCTUnwrap(row.hoverPanel)
        let preview = try XCTUnwrap(host.presentation.previewShapeRect(for: row))
        XCTAssertEqual(preview.offsetBy(dx: row.snapshotRect.minX, dy: row.snapshotRect.minY), panel)
        XCTAssertTrue(NSRect(origin: .zero, size: row.snapshotRect.size).contains(preview))
        XCTAssertEqual(host.presentation.height(for: row), row.frame.height) // Authored gap is unchanged.
        XCTAssertLessThan(preview.height, row.frame.height) // Separator whitespace is not lifted.
        host.presentation.snapshotsPrepared = false
        host.presentation.liftedID = row.id
        XCTAssertEqual(host.presentation.begin?(), true)
        let styled = try XCTUnwrap(host.presentation.rows[1].image.representations.first as? NSBitmapImageRep)
        let x = Int(preview.midX * CGFloat(styled.pixelsWide) / row.snapshotRect.width)
        let y = Int((preview.minY + 1) * CGFloat(styled.pixelsHigh) / row.snapshotRect.height)
        let before = try XCTUnwrap(plain.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        let after = try XCTUnwrap(styled.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(abs(after.redComponent - before.redComponent), 0.01)
        XCTAssertNil(v.reorderSnapshotHighlightRect)
        XCTAssertEqual(c.text, source)
        let move = try XCTUnwrap(host.presentation.move)
        c.setMode(.highlight)
        XCTAssertFalse(move(1, nil)); XCTAssertEqual(c.text, source)
        c.setMode(.render); c.text = "Different entry"
        XCTAssertFalse(move(1, nil)); XCTAssertEqual(c.text, "Different entry")
    }

    func testMoveIsOneUndoableEditInAllThreeModes() throws {
        let source = "# Heading\n\nAlpha **bold**\n\nBeta"
        for mode in [EditorMode.text, .highlight, .render] {
            let c = MacEditorViewController(); c.loadViewIfNeeded()
            c.recognizesFrontmatter = false; c.text = source; c.allowsParagraphReordering = true
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentViewController = c
            defer { c.finishEditingSession(); w.close() }
            c.setMode(mode); c.showSyntaxForActiveBlock = false
            let undo = try XCTUnwrap(c.listsEditor.undoManager); undo.groupsByEvent = false
            var edits = 0; c.onTextChange = { _ in edits += 1 }
            let document = ParagraphReorderDocument(source, recognizesFrontmatter: false)
            XCTAssertTrue(c.moveParagraph(2, before: 1, in: document))
            XCTAssertEqual(c.text, "# Heading\n\nBeta\n\nAlpha **bold**"); XCTAssertEqual(edits, 1)
            undo.undo(); XCTAssertEqual(c.text, source)
            undo.redo(); XCTAssertEqual(c.text, "# Heading\n\nBeta\n\nAlpha **bold**")
            XCTAssertFalse(c.moveParagraph(1, before: nil, in: document)) // stale source
            c.text = source; c.isEditable = false
            XCTAssertFalse(c.moveParagraph(1, before: nil, in: document))
            c.isEditable = true; c.finishEditingSession()
            XCTAssertFalse(c.moveParagraph(1, before: nil, in: document))
        }
    }
}
#endif
