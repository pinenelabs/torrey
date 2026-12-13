#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

/// Dragging a split-view divider beside the editor is a live resize of the
/// text view. At its end, AppKit's TextKit 2 NSTextView re-anchors its scroll
/// position without the scroll view's top content inset, which pushed a
/// document at its top (or a short note) up under a transparent toolbar.
/// These tests drive a real NSSplitView divider drag with posted mouse events
/// (no screen interaction: the window is never ordered on screen).
@MainActor final class SplitViewResizeScrollTests: XCTestCase {
    private let modes: [EditorMode] = [.text, .highlight, .render]
    private let shortNote = "Updates\n\nUpdate needed?."
    private var longDocument: String {
        "# Heading\n\n" + (0..<400).map { index in
            "Paragraph \(index) is long enough to wrap when the editor narrows, so its line count depends on width."
        }.joined(separator: "\n\n")
    }

    @MainActor
    private struct Harness {
        let controller: MacEditorViewController
        let window: NSWindow
        let split: NSSplitView
        let leading: NSView
        var text: MacListsTextView { controller.listsEditor }
        var scroll: NSScrollView { text.enclosingScrollView! }
        var clip: NSClipView { scroll.contentView }
        /// Top of the text area the user can see, below the toolbar inset.
        var visibleTop: CGFloat { clip.bounds.minY + scroll.contentInsets.top }

        func close() {
            controller.finishEditingSession()
            window.close()
        }
    }

    private func makeHarness(_ mode: EditorMode, source: String) throws -> Harness {
        _ = NSApplication.shared
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.recognizesFrontmatter = false
        controller.flowParagraphsInRender = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "SplitViewResizeScrollTests")
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        split.isVertical = true
        split.dividerStyle = .thin
        let leading = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        split.addArrangedSubview(leading)
        split.addArrangedSubview(controller.view)
        let host = NSViewController()
        host.view = split
        host.addChild(controller)
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1000, height: 600))
        controller.setMode(mode)
        split.setPosition(400, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        controller.viewDidAppear()
        let harness = Harness(controller: controller, window: window, split: split, leading: leading)
        XCTAssertTrue(harness.scroll.documentView === controller.listsEditor)
        XCTAssertGreaterThan(harness.scroll.contentInsets.top, 0, "The toolbar must inset the editor for this test")
        settle(harness)
        return harness
    }

    private func settle(_ harness: Harness) {
        for _ in 0..<10 {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            harness.split.layoutSubtreeIfNeeded()
            harness.text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }

    private func scroll(_ harness: Harness, toOriginY y: CGFloat) {
        harness.clip.scroll(to: NSPoint(x: 0, y: y))
        harness.scroll.reflectScrolledClipView(harness.clip)
        settle(harness)
    }

    /// Drags the divider with a real NSSplitView tracking loop, which wraps
    /// the frame changes in viewWillStartLiveResize / viewDidEndLiveResize.
    private func dragDivider(_ harness: Harness, by delta: CGFloat) {
        let split = harness.split
        let start = harness.leading.frame.maxX + split.dividerThickness / 2
        let y = split.bounds.midY
        func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: split.convert(NSPoint(x: x, y: y), to: nil),
                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: harness.window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let steps = 10
        for step in 1...steps {
            NSApp.postEvent(event(.leftMouseDragged, x: start + delta * CGFloat(step) / CGFloat(steps)), atStart: false)
        }
        NSApp.postEvent(event(.leftMouseUp, x: start + delta), atStart: false)
        let editorWidth = harness.controller.view.frame.width
        split.mouseDown(with: event(.leftMouseDown, x: start))
        XCTAssertEqual(harness.controller.view.frame.width, editorWidth - delta, accuracy: 2,
                       "The divider drag must resize the editor")
        settle(harness)
    }

    /// The line fragment at the visible top: its character index and how far
    /// the visible top sits below that line's top (negative above the first line).
    private func topLineAnchor(_ harness: Harness) -> (index: Int, offset: CGFloat)? {
        let text = harness.text
        guard let layout = text.textLayoutManager, let content = layout.textContentManager else { return nil }
        let y = text.convert(NSPoint(x: 0, y: harness.visibleTop), from: harness.clip).y - text.textContainerOrigin.y
        if y < 0 { return (0, y) }
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 1, y: y)) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let frame = fragment.layoutFragmentFrame
        let line = fragment.textLineFragments.first { frame.minY + $0.typographicBounds.maxY > y }
            ?? fragment.textLineFragments.last
        guard let line else { return nil }
        return (start + line.characterRange.location, y - (frame.minY + line.typographicBounds.minY))
    }

    /// The top of the line containing `index`, in text-container coordinates.
    private func lineTop(_ harness: Harness, index: Int) -> CGFloat? {
        guard let layout = harness.text.textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: index),
              let fragment = layout.textLayoutFragment(for: location) else { return nil }
        let relative = index - content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let line = fragment.textLineFragments.first { NSLocationInRange(relative, $0.characterRange) }
            ?? fragment.textLineFragments.first
        return line.map { fragment.layoutFragmentFrame.minY + $0.typographicBounds.minY }
    }

    private func assertOriginInRange(_ harness: Harness, _ context: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let insets = harness.scroll.contentInsets
        let minimum = -insets.top
        let maximum = max(minimum, harness.text.frame.height - harness.clip.bounds.height + insets.bottom)
        XCTAssertGreaterThanOrEqual(harness.clip.bounds.minY, minimum - 0.5, context, file: file, line: line)
        XCTAssertLessThanOrEqual(harness.clip.bounds.minY, maximum + 0.5, context, file: file, line: line)
    }

    private func assertDocumentTopVisible(_ harness: Harness, _ context: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let insets = harness.scroll.contentInsets
        XCTAssertEqual(harness.clip.bounds.minY, -insets.top, accuracy: 0.5,
                       "\(context): the document top must rest below the toolbar inset; clip=\(harness.clip.bounds) insets=\(insets)",
                       file: file, line: line)
        // The first line itself lies inside the visible text area.
        let firstLineTop = (lineTop(harness, index: 0) ?? .nan) + harness.text.textContainerOrigin.y
        XCTAssertGreaterThanOrEqual(harness.text.convert(NSPoint(x: 0, y: firstLineTop), to: harness.clip).y,
                                    harness.visibleTop - 0.5, context, file: file, line: line)
        assertOriginInRange(harness, context, file: file, line: line)
    }

    func testShortNoteStaysVisibleAfterDividerDragAcrossModes() throws {
        for mode in modes {
            let harness = try makeHarness(mode, source: shortNote)
            defer { harness.close() }
            assertDocumentTopVisible(harness, "\(mode) before")
            dragDivider(harness, by: 150)
            assertDocumentTopVisible(harness, "\(mode) after narrowing")
            dragDivider(harness, by: -250)
            assertDocumentTopVisible(harness, "\(mode) after widening")
        }
    }

    func testResizeEndingInsideOrAfterScrollPreservationKeepsToolbarInset() throws {
        for mode in modes {
            for endsInside in [true, false] {
                let source = String(repeating: longDocument + "\n\n", count: 3)
                let harness = try makeHarness(mode, source: source)
                defer { harness.close() }
                XCTAssertTrue(harness.text.anchorsViewport)
                scroll(harness, toOriginY: -harness.scroll.contentInsets.top)
                harness.text.viewWillStartLiveResize()
                harness.text.performWithoutScrolling {
                    harness.split.setPosition(550, ofDividerAt: 0)
                    harness.split.layoutSubtreeIfNeeded()
                    if endsInside { harness.text.viewDidEndLiveResize() }
                }
                if !endsInside { harness.text.viewDidEndLiveResize() }
                settle(harness)
                assertDocumentTopVisible(harness, "\(mode), ends inside preservation: \(endsInside)")
            }
        }
    }

    func testLongDocumentAtTopStaysAtTopAfterDividerDragAcrossModes() throws {
        for mode in modes {
            let harness = try makeHarness(mode, source: longDocument)
            defer { harness.close() }
            scroll(harness, toOriginY: -harness.scroll.contentInsets.top)
            dragDivider(harness, by: 150)
            assertDocumentTopVisible(harness, "\(mode) after narrowing")
            dragDivider(harness, by: -250)
            assertDocumentTopVisible(harness, "\(mode) after widening")
        }
    }

    func testLongDocumentKeepsFirstVisibleLineAnchoredAfterDividerDragAcrossModes() throws {
        for mode in modes {
            let harness = try makeHarness(mode, source: longDocument)
            defer { harness.close() }
            scroll(harness, toOriginY: 3000)
            for delta: CGFloat in [150, -250] {
                let anchor = try XCTUnwrap(topLineAnchor(harness), "\(mode)")
                XCTAssertGreaterThan(anchor.index, 0, "\(mode): the test must start mid-document")
                dragDivider(harness, by: delta)
                let top = try XCTUnwrap(lineTop(harness, index: anchor.index), "\(mode)")
                let visibleTop = harness.text.convert(NSPoint(x: 0, y: harness.visibleTop), from: harness.clip).y
                    - harness.text.textContainerOrigin.y
                XCTAssertEqual(visibleTop - top, anchor.offset, accuracy: 1,
                               "\(mode) delta=\(delta): the first visible line must stay at the top")
                assertOriginInRange(harness, "\(mode) delta=\(delta)")
            }
        }
    }

    /// A short note scrolled to its end shows only blank space at the visible
    /// top; it stays where it was rather than taking AppKit's inset-less anchor.
    func testShortNoteScrolledToItsEndKeepsPositionAfterDividerDrag() throws {
        for mode in modes {
            let harness = try makeHarness(mode, source: shortNote)
            defer { harness.close() }
            let maximum = harness.text.frame.height - harness.clip.bounds.height + harness.scroll.contentInsets.bottom
            XCTAssertGreaterThan(maximum, 0, "\(mode)")
            scroll(harness, toOriginY: maximum)
            XCTAssertEqual(harness.clip.bounds.minY, maximum, accuracy: 0.5, "\(mode)")
            dragDivider(harness, by: 150)
            XCTAssertEqual(harness.clip.bounds.minY, maximum, accuracy: 0.5, "\(mode) after narrowing")
            assertOriginInRange(harness, "\(mode) after narrowing")
        }
    }

    /// A width change outside live resize (e.g. a programmatic split position)
    /// already kept its place; it must keep doing so.
    func testShortNoteStaysVisibleAfterProgrammaticSplitResize() throws {
        for mode in modes {
            let harness = try makeHarness(mode, source: shortNote)
            defer { harness.close() }
            harness.split.setPosition(560, ofDividerAt: 0)
            settle(harness)
            assertDocumentTopVisible(harness, "\(mode) after programmatic resize")
        }
    }
}
#endif
