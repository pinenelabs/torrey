#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

@available(macOS 27, *)
@MainActor final class ParagraphMarginTests: XCTestCase {
    func testSymmetricMarginsKeepGrabberHitTargetsOutsideScrollbarAtNarrowAndWideWidths() throws {
        for width: CGFloat in [360, 700] {
            for mode in [EditorMode.text, .highlight, .render] {
                let c = MacEditorViewController(); c.loadViewIfNeeded()
                c.recognizesFrontmatter = false; c.showLineNumbers = false
                c.text = "First paragraph\n\n" + String(repeating: "Wrapped words ", count: 20) + "\n\nLast paragraph"
                c.allowsParagraphReordering = true
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false; w.contentViewController = c
                defer { c.finishEditingSession(); w.close() }
                c.view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
                c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.setMode(mode)
                let editor = c.listsEditor
                let scroll = try XCTUnwrap(editor.enclosingScrollView)
                scroll.scrollerStyle = .overlay
                scroll.frame = NSRect(x: 0, y: 0, width: width, height: 700)
                editor.setFrameSize(NSSize(width: width, height: 1200))
                editor.textContainer?.containerSize = NSSize(width: width - 2 * editor.textContainerInset.width, height: .greatestFiniteMagnitude)
                editor.performWithoutScrolling {}; c.refreshParagraphReorderLayer()
                let host = try XCTUnwrap(editor.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
                // NSTextView applies this width equally on both sides. Require
                // room for the expanded scrollbar, including the whole hit box.
                XCTAssertEqual(editor.textContainerInset.width, 44, accuracy: 0.001)
                let railWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
                XCTAssertFalse(host.presentation.rows.isEmpty)
                for row in host.presentation.rows {
                    XCTAssertLessThanOrEqual(row.grabberRect.maxX, width - railWidth)
                    XCTAssertGreaterThanOrEqual(row.grabberRect.minX, width - editor.textContainerInset.width)
                    XCTAssertNil(host.hitTest(CGPoint(x: width - railWidth / 2, y: row.grabberRect.midY)))
                }
            }
        }
    }
}
#endif
