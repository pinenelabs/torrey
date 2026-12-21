#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Restyles of large documents and mapped edits in a scrolled document
/// keep the viewport by its first visible layout fragment.
@MainActor final class ViewportPreservationTests: XCTestCase {
    private static let source = LargeMarkdownFixture.document(scale: 0.06)

    func testScrollingLongDocumentKeepsOnlyNearbyCopyButtonsAndQuoteBars() throws {
        let source = (0..<1100).map { index in
            "> A quotation\n>> Nested quotation\n\n```swift\nlet index = \(index)\n```\n\n" +
                String(repeating: "A line of text to wrap. ", count: 4) + "\n\n"
        }.joined()
        let (window, controller) = Self.editor(mode: .render, source: source)
        defer { window.close(); controller.finishEditingSession() }
        let view = controller.listsEditor
        XCTAssertTrue(view.anchorsViewport)
        XCTAssertGreaterThan(view.codeCopyBlocks.count, 1000)
        for fraction in [0.0, 0.5, 1.0, 0.25] {
            controller.scrollToFraction(fraction)
            settle(controller)
            view.repositionCodeCopyButtons()
            view.repositionBlockquoteBars()
            let viewport = DecorationViewport(try XCTUnwrap(view.decorationWindow()))
            let blocks = viewport.copyBlocks(view.codeCopyBlocks)
            XCTAssertLessThan(blocks.count, 100)
            XCTAssertEqual(Set(view.codeCopyButtons.keys), Set(blocks.indices))
            for (index, button) in view.codeCopyButtons {
                XCTAssertEqual(button.copyText, view.codeCopyBlocks[index].text)
            }
            XCTAssertEqual(view.blockquoteBarViews.count, viewport.bars(view.blockquoteBars).count)
        }
    }

    func testUnclosedPanelMeasuresOnlyItsVisibleLinesIncludingEmptyEnd() throws {
        let source = "# Code\n\n```swift\n" + String(repeating: "code line with enough text to fill the document\n", count: 4000)
        let (window, controller) = Self.editor(mode: .render, source: source)
        defer { window.close(); controller.finishEditingSession() }
        controller.showSyntaxForActiveBlock = false
        let view = controller.listsEditor
        for fraction in [0.5, 1.0] {
            controller.scrollToFraction(fraction)
            settle(controller)
            if fraction == 1 {
                _ = view.insertionRect(at: view.textStorage!.length)
                view.endScrollSuppression()
                view.scrollRangeToVisible(NSRange(location: view.textStorage!.length, length: 0))
                settle(controller)
            }
            let panel = try XCTUnwrap(view.codeBlockPanels.last)
            XCTAssertTrue(panel.endsWithEmptyLine)
            let layout = try XCTUnwrap(view.textLayoutManager)
            let content = try XCTUnwrap(layout.textContentManager)
            let viewport = try XCTUnwrap(layout.textViewportLayoutController.viewportRange)
            let start = content.offset(from: content.documentRange.location, to: viewport.location)
            let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
            let bounds = try XCTUnwrap(view.lineBounds(for: panel, window: NSRange(location: start, length: end - start)))
            XCTAssertTrue(bounds.intersects(view.enclosingScrollView!.documentVisibleRect), "fraction \(fraction): bounds \(bounds), viewport \(view.enclosingScrollView!.documentVisibleRect), range \(start)..<\(end)")
            XCTAssertLessThan(laidOutShare(controller), 0.5)
            if fraction == 1 {
                let caret = try XCTUnwrap(view.insertionRect(at: view.textStorage!.length))
                XCTAssertGreaterThanOrEqual(bounds.maxY, caret.maxY - 1)
            }
        }
    }

    func testRenderKeysAndCaretMovesKeepTheTopFragmentStill() throws {
        for fraction in [0.5, 0.97] {
            let (window, controller) = Self.editor(mode: .render)
            defer { window.close(); controller.finishEditingSession() }
            controller.scrollToFraction(fraction)
            settle(controller)
            let view = controller.listsEditor
            // A caret move into a visible paragraph re-renders (its block shows raw).
            let target = try visibleProseLocation(in: controller)
            try assertTopStays(controller, "caret move at \(fraction)") {
                view.setSelectedRange(NSRange(location: target, length: 0))
            }
            for key in ["x", "y", " "] {
                try assertTopStays(controller, "key \(key.debugDescription) at \(fraction)") {
                    view.insertText(key, replacementRange: view.selectedRange())
                }
            }
            try assertTopStays(controller, "backspace at \(fraction)") { view.deleteBackward(nil) }
            XCTAssertLessThan(laidOutShare(controller), 0.5, "a Render keystroke laid out most of the document")
        }
    }

    func testHighlightRestylesKeepTheTopFragmentStill() throws {
        for fraction in [0.5, 0.97] {
            let (window, controller) = Self.editor(mode: .highlight)
            defer { window.close(); controller.finishEditingSession() }
            controller.scrollToFraction(fraction)
            settle(controller)
            let view = controller.listsEditor
            view.setSelectedRange(NSRange(location: try visibleProseLocation(in: controller), length: 0))
            settle(controller)
            for key in ["x", "*", "y"] {
                try assertTopStays(controller, "Highlight key \(key) at \(fraction)") {
                    view.insertText(key, replacementRange: view.selectedRange())
                }
            }
            try assertTopStays(controller, "settings restyle at \(fraction)") { controller.lineSpacing = 6 }
            XCTAssertLessThan(laidOutShare(controller), 0.5, "a Highlight restyle laid out most of the document")
        }
    }

    func testRenderEditsStillFollowTheCaret() throws {
        let (window, controller) = Self.editor(mode: .render)
        defer { window.close(); controller.finishEditingSession() }
        controller.scrollToFraction(0.5)
        settle(controller)
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: try visibleProseLocation(in: controller, nearBottom: true), length: 0))
        settle(controller)
        for _ in 0..<30 { view.insertNewline(nil) }
        settle(controller)
        let caret = try XCTUnwrap(view.insertionRect(at: view.selectedRange().location))
        let scrollView = try XCTUnwrap(view.enclosingScrollView)
        let visible = scrollView.documentVisibleRect
        XCTAssertTrue(visible.insetBy(dx: 0, dy: -2).contains(CGPoint(x: visible.midX, y: caret.midY)),
                      "caret \(caret) left the visible area \(visible)")
    }

    func testReturnAndTypingInMiddleBelowFullLayoutThreshold() throws {
        let section = "## A heading\n\n" + String(repeating: "Some **bold** text wraps across lines. ", count: 7)
            + "\n\n- [ ] An item\n\n```swift\nlet number = 42\n```\n\n"
        let half = String(repeating: section, count: 135)
        let source = half + "Start typing here and leave the rest of the line.\n\n" + half
        for mode in [EditorMode.highlight, .render, .text] {
            let (window, controller) = Self.editor(mode: mode, source: source)
            defer { window.close(); controller.finishEditingSession() }
            controller.showSyntaxForActiveBlock = false
            let view = controller.listsEditor
            XCTAssertLessThan(view.textStorage!.length, view.viewportAnchoringThreshold)
            let scroll = try XCTUnwrap(view.enclosingScrollView)
            window.makeKeyAndOrderFront(nil)
            controller.goToSourceLocation(half.utf16.count + 17)
            settle(controller)
            let start = view.selectedRange().location
            // A jump to a distant paragraph starts with an estimated Y.
            // Center the measured paragraph before the first keystroke.
            for _ in 0..<5 {
                let caret = try XCTUnwrap(view.insertionRect(at: start))
                if abs(caret.midY - scroll.contentView.bounds.midY) < 1 { break }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: caret.midY - scroll.contentView.bounds.height / 2))
                scroll.reflectScrolledClipView(scroll.contentView)
                settle(controller)
            }
            let reference = start - 10
            func screenY() throws -> CGFloat {
                try XCTUnwrap(view.insertionRect(at: reference)).minY - scroll.contentView.bounds.minY
            }
            let before = try screenY()
            XCTAssertEqual(before, scroll.contentView.bounds.height / 2, accuracy: 30, "\(mode) before input")
            for key in ["\n", "\n", "a", "b", "c"] {
                if key == "\n" { view.insertNewline(nil) }
                else { view.insertText(key, replacementRange: view.selectedRange()) }
                controller.view.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                XCTAssertEqual(try screenY(), before, accuracy: 1, "\(mode) during input")
                settle(controller)
                XCTAssertEqual(try screenY(), before, accuracy: 1, "\(mode) after layout")
                let line = try XCTUnwrap(view.insertionRect(at: view.selectedRange().location))
                XCTAssertGreaterThanOrEqual(line.minY, scroll.documentVisibleRect.minY, "\(mode)")
                XCTAssertLessThanOrEqual(line.maxY, scroll.documentVisibleRect.maxY, "\(mode)")
            }
        }
    }

    func testShortDocumentsStillLayOutEverything() throws {
        let (window, controller) = Self.editor(mode: .render, source: LargeMarkdownFixture.document(scale: 0.02))
        defer { window.close(); controller.finishEditingSession() }
        controller.scrollToFraction(0.5)
        settle(controller)
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: try visibleProseLocation(in: controller), length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertGreaterThan(laidOutShare(controller), 0.99, "below the threshold the whole document is laid out, as before")
    }

    /// Highlight checkbox clicks, file drops and paragraph hover find their
    /// character with `characterIndexForInsertion(at:)`, which answers the
    /// document end once text near the viewport was laid out during a layout
    /// or display pass; decorations near a partly laid-out viewport only read
    /// the layout TextKit has.
    func testHitTestingFindsTheVisibleText() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (window, controller) = Self.editor(mode: mode)
            defer { window.close(); controller.finishEditingSession() }
            for fraction in [0.5, 0.9] {
                controller.scrollToFraction(fraction)
                settle(controller)
                let view = controller.listsEditor
                try assertHitTestingFindsTheViewport(view, "\(mode) at \(fraction) after scrolling")
                view.insertText("x", replacementRange: view.selectedRange())
                settle(controller)
                try assertHitTestingFindsTheViewport(view, "\(mode) at \(fraction) after a key")
            }
        }
    }

    private func assertHitTestingFindsTheViewport(_ view: MacListsTextView, _ context: String,
                                                  file: StaticString = #filePath, line: UInt = #line) throws {
        let visible = try XCTUnwrap(view.enclosingScrollView).documentVisibleRect
        let layout = try XCTUnwrap(view.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        let viewport = try XCTUnwrap(layout.textViewportLayoutController.viewportRange)
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        for row in 1..<10 {
            let point = NSPoint(x: visible.midX, y: visible.minY + CGFloat(row) * visible.height / 10)
            let index = view.characterIndexForInsertion(at: point)
            XCTAssertTrue(index >= start && index <= end, "\(context): \(index) outside the viewport \(start)..<\(end)",
                          file: file, line: line)
        }
    }

    // MARK: - Helpers

    private struct TopFragment {
        let offset: Int
        let distance: CGFloat
    }

    /// Runs `body`, then checks that the fragment at the top of the visible
    /// area is the same text at the same height (±1 pt), after the deferred
    /// hops and a redraw.
    private func assertTopStays(_ controller: MacEditorViewController, _ context: String,
                                file: StaticString = #filePath, line: UInt = #line, _ body: () -> Void) throws {
        let before = try XCTUnwrap(topFragment(controller), "\(context): no visible fragment", file: file, line: line)
        body()
        settle(controller)
        let distance = try XCTUnwrap(distanceFromTop(controller, offset: before.offset), "\(context): anchor gone", file: file, line: line)
        XCTAssertEqual(distance, before.distance, accuracy: 1, "\(context): the top fragment moved", file: file, line: line)
    }

    private func topFragment(_ controller: MacEditorViewController) -> TopFragment? {
        let view = controller.listsEditor
        guard let scrollView = view.enclosingScrollView, let layout = view.textLayoutManager,
              let content = layout.textContentManager, let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        var found: TopFragment?
        layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: view.textContainerOrigin.y)
            guard frame.maxY > top else { return true }
            found = TopFragment(offset: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location),
                                distance: frame.minY - top)
            return false
        }
        return found
    }

    private func distanceFromTop(_ controller: MacEditorViewController, offset: Int) -> CGFloat? {
        let view = controller.listsEditor
        guard let scrollView = view.enclosingScrollView, let layout = view.textLayoutManager,
              let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: offset),
              let fragment = layout.textLayoutFragment(for: location) else { return nil }
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        return fragment.layoutFragmentFrame.minY + view.textContainerOrigin.y - top
    }

    /// The end of a plain prose line in the middle (or near the bottom) of the
    /// visible area, in display coordinates.
    private func visibleProseLocation(in controller: MacEditorViewController, nearBottom: Bool = false) throws -> Int {
        let view = controller.listsEditor
        let scrollView = try XCTUnwrap(view.enclosingScrollView)
        let visible = scrollView.documentVisibleRect
        let y = nearBottom ? visible.maxY - 40 : visible.midY
        let ns = view.string as NSString
        var index = view.characterIndexForInsertion(at: NSPoint(x: visible.midX, y: y))
        // The end of that line, before its terminator.
        let line = ns.lineRange(for: NSRange(location: min(index, ns.length), length: 0))
        index = NSMaxRange(line)
        while index > line.location, [10, 13].contains(ns.character(at: index - 1)) { index -= 1 }
        return index
    }

    /// Share of the document's layout fragments that are laid out.
    private func laidOutShare(_ controller: MacEditorViewController) -> Double {
        let view = controller.listsEditor
        guard let layout = view.textLayoutManager, let content = layout.textContentManager else { return 0 }
        var total = 0, laidOut = 0
        layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
            total += 1
            if fragment.state == .layoutAvailable { laidOut += 1 }
            return true
        }
        // Elements without a fragment were never laid out.
        var elements = 0
        content.enumerateTextElements(from: content.documentRange.location, options: []) { _ in elements += 1; return true }
        return Double(laidOut) / Double(max(1, max(total, elements)))
    }

    private func settle(_ controller: MacEditorViewController) {
        RunLoop.main.run(until: Date())
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.displayIfNeeded()
        RunLoop.main.run(until: Date())
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.displayIfNeeded()
    }

    private static func editor(mode: EditorMode, source: String = source) -> (NSWindow, MacEditorViewController) {
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        controller.onCaretPositionChange = { _ in }
        controller.text = source
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller)
    }
}
#endif
