#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import TorreyEditor

@MainActor final class CaretFollowTests: XCTestCase {
    private let modes: [EditorMode] = [.text, .highlight, .render]
    private let tallParagraph = String(repeating: "A tall paragraph wraps over many visible lines. ", count: 45)
    private let wrappedItem = "- " + String(repeating: "wrapped list content ", count: 25)

    private var document: String {
        "# Heading\n\n" + tallParagraph + "\n\n" + wrappedItem + "\n\n"
            + (0..<300).map { "Short line \($0)\n" }.joined() + "End"
    }

    private final class ScrollCountingClipView: NSClipView {
        private(set) var scrollRequests = 0
        override func scroll(to newOrigin: NSPoint) {
            scrollRequests += 1
            super.scroll(to: newOrigin)
        }
    }

    @MainActor
    private struct Harness {
        let mode: EditorMode
        let controller: MacEditorViewController
        let window: NSWindow
        let scroll: NSScrollView
        var text: MacListsTextView { controller.listsEditor }
        var origin: NSPoint { scroll.contentView.bounds.origin }

        func close() {
            controller.finishEditingSession()
            window.close()
        }

        func scrollToTop() {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        func type(_ string: String) {
            text.insertText(string, replacementRange: text.selectedRange())
        }
    }

    private func makeEditor(_ mode: EditorMode, source: String? = nil, toolbar: Bool = false) throws -> Harness {
        _ = NSApplication.shared
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = NSRect(x: 0, y: 0, width: 380, height: 210)
        controller.recognizesFrontmatter = false
        controller.flowParagraphsInRender = false
        controller.text = source ?? document
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: toolbar ? 800 : 380, height: toolbar ? 600 : 210),
                              styleMask: toolbar ? [.titled, .fullSizeContentView] : [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if toolbar {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unifiedCompact
            window.toolbar = NSToolbar(identifier: "CaretFollowTests")
        }
        window.contentViewController = controller
        controller.setMode(mode)
        controller.view.layoutSubtreeIfNeeded()
        if toolbar { controller.viewDidLayout(); controller.viewDidAppear() }
        window.makeFirstResponder(controller.listsEditor)
        let scroll = try XCTUnwrap(controller.listsEditor.enclosingScrollView)
        XCTAssertTrue(scroll.documentView === controller.listsEditor)
        XCTAssertEqual(controller.listsEditor.textContainerInset.height, 12)
        XCTAssertGreaterThan(scroll.contentSize.width, 300)
        controller.listsEditor.setFrameSize(NSSize(width: scroll.contentSize.width,
                                                  height: controller.listsEditor.frame.height))
        controller.listsEditor.undoManager?.groupsByEvent = false
        let harness = Harness(mode: mode, controller: controller, window: window, scroll: scroll)
        try settle(harness)
        return harness
    }

    /// A bounded layout condition, not an assumed delay for TextKit or suppression.
    private func settle(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) throws {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            harness.controller.view.layoutSubtreeIfNeeded()
            let view = harness.text
            view.textLayoutManager?.textViewportLayoutController.layoutViewport()
            view.displayIfNeeded()
            if let manager = view.textLayoutManager, let content = manager.textContentManager,
               let location = content.location(content.documentRange.location, offsetBy: view.selectedRange().location),
               let range = NSTextRange(location: location, end: location) {
                manager.ensureLayout(for: range)
                var layoutComplete = manager.textLayoutFragment(for: location)?.state == .layoutAvailable
                // At document end, lookup can return nil; the preceding fragment
                // owns the insertion segment (including an empty final line).
                if !layoutComplete {
                    manager.enumerateTextLayoutFragments(from: location, options: [.reverse, .ensuresLayout]) { fragment in
                        layoutComplete = fragment.state == .layoutAvailable
                        return false
                    }
                }
                if !view.suppressScrollToVisible, layoutComplete, caretRect(harness) != nil { return }
            }
        } while Date() < deadline
        let view = harness.text
        let manager = view.textLayoutManager
        let content = manager?.textContentManager
        let location = content.flatMap { $0.location($0.documentRange.location, offsetBy: view.selectedRange().location) }
        let state = location.flatMap { manager?.textLayoutFragment(for: $0)?.state.rawValue }
        XCTFail("Caret layout timeout: suppressed=\(view.suppressScrollToVisible), state=\(String(describing: state)), caret=\(String(describing: caretRect(harness))), frame=\(view.frame)", file: file, line: line)
        throw NSError(domain: "CaretFollowTests.Timeout", code: 1)
    }

    /// Query TextKit directly so the assertion does not depend on the scroll helper.
    private func caretRect(_ harness: Harness) -> CGRect? {
        let view = harness.text
        guard let manager = view.textLayoutManager, let content = manager.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: view.selectedRange().location),
              let range = NSTextRange(location: location, end: location) else { return nil }
        var rect: CGRect?
        manager.enumerateTextSegments(in: range, type: .selection, options: []) { _, frame, _, _ in
            if frame.height > 0 {
                rect = view.convert(frame.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y),
                                    to: harness.scroll.contentView)
            }
            return false
        }
        return rect
    }

    private func paddedVisibleRect(_ harness: Harness) -> CGRect {
        let bounds = harness.scroll.contentView.bounds
        let insets = harness.scroll.contentInsets
        return CGRect(x: bounds.minX + insets.left, y: bounds.minY + insets.top + 20,
                      width: bounds.width - insets.left - insets.right,
                      height: bounds.height - insets.top - insets.bottom - 40)
    }

    private func assertVisible(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) throws {
        let caret = try XCTUnwrap(caretRect(harness), file: file, line: line)
        var visible = paddedVisibleRect(harness)
        let bounds = harness.scroll.contentView.bounds
        let insets = harness.scroll.contentInsets
        let documentBounds = harness.text.convert(harness.text.bounds, to: harness.scroll.contentView)
        if bounds.minY <= -insets.top + 0.5 {
            let bottom = visible.maxY
            visible.origin.y = documentBounds.minY
            visible.size.height = bottom - visible.minY
        }
        let lastOrigin = max(-insets.top, documentBounds.maxY - bounds.height + insets.bottom)
        if bounds.minY >= lastOrigin - 0.5 {
            visible.size.height = documentBounds.maxY - visible.minY
        }
        XCTAssertGreaterThanOrEqual(caret.minY, visible.minY - 0.5, "\(harness.mode)", file: file, line: line)
        XCTAssertLessThanOrEqual(caret.maxY, visible.maxY + 0.5, "\(harness.mode) frame=\(harness.text.frame) clip=\(harness.scroll.contentView.bounds) insets=\(harness.scroll.contentInsets)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(caret.minX, visible.minX, file: file, line: line)
        XCTAssertLessThanOrEqual(caret.maxX, visible.maxX, file: file, line: line)
    }

    private func selectOffscreen(_ harness: Harness, sourceOffset: Int) throws {
        harness.controller.goToSourceLocation(sourceOffset)
        try settle(harness)
        harness.scrollToTop()
        let caret = try XCTUnwrap(caretRect(harness))
        XCTAssertGreaterThan(caret.minY, paddedVisibleRect(harness).maxY)
    }

    func testTypingFollowsEndMiddleTallParagraphAndWrappedListAcrossModes() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            for target in ["End", "Short line 150", "visible lines.", "list content"] {
                let source = harness.controller.text as NSString
                var range = source.range(of: target)
                // Exercise a line in the middle of each tall block, where
                // scrolling the whole paragraph's bottom cannot reveal the caret.
                let blockLength = target == "visible lines." ? tallParagraph.utf16.count
                    : target == "list content" ? wrappedItem.utf16.count : 0
                if blockLength > 0 {
                    let start = range.location + blockLength / 2
                    range = source.range(of: target, range: NSRange(location: start, length: source.length - start))
                }
                XCTAssertNotEqual(range.location, NSNotFound)
                try selectOffscreen(harness, sourceOffset: NSMaxRange(range))
                harness.type("x")
                try settle(harness)
                try assertVisible(harness)
            }
            harness.controller.goToSourceLocation(harness.controller.text.utf16.count)
            try settle(harness)
            harness.scrollToTop()
            harness.text.insertNewline(nil)
            try settle(harness)
            try assertVisible(harness)
            harness.type("z")
            try settle(harness)
            try assertVisible(harness)
        }
    }

    func testTextFollowIsSynchronousWithoutSuppression() throws {
        let harness = try makeEditor(.text)
        defer { harness.close() }
        try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
        XCTAssertFalse(harness.text.suppressScrollToVisible)
        harness.type("x")
        try assertVisible(harness)
    }

    func testVisibleCaretDoesNotMoveViewportIncludingTallParagraph() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            for target in ["visible lines.", "Short line 120"] {
                let source = harness.controller.text as NSString
                let start = target == "visible lines." ? tallParagraph.utf16.count / 2 : 0
                let range = source.range(of: target, range: NSRange(location: start, length: source.length - start))
                harness.controller.goToSourceLocation(range.location + 2)
                try settle(harness)
                // Position independently of the helper under test: an always-scroll
                // implementation must move this centered caret and fail the assertion.
                let caret = try XCTUnwrap(caretRect(harness))
                let visible = paddedVisibleRect(harness)
                harness.scroll.contentView.scroll(to: NSPoint(x: harness.origin.x,
                    y: harness.origin.y + caret.midY - visible.midY))
                harness.scroll.reflectScrolledClipView(harness.scroll.contentView)
                try settle(harness)
                try assertVisible(harness)
                XCTAssertEqual(try XCTUnwrap(caretRect(harness)).midY, paddedVisibleRect(harness).midY, accuracy: 1)
                let before = harness.origin
                harness.type("x")
                try settle(harness)
                try assertVisible(harness)
                XCTAssertEqual(harness.origin, before, "Visible caret moved the viewport in \(mode)")
            }
        }
    }

    func testReturningToFirstLineKeepsItBelowToolbar() throws {
        for mode in modes {
            let harness = try makeEditor(mode, source: String(repeating: "A line of text.\n", count: 100), toolbar: true)
            defer { harness.close() }
            harness.scroll.contentInsets.top = 40
            harness.scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
            harness.scroll.reflectScrolledClipView(harness.scroll.contentView)
            harness.text.endScrollSuppression()
            harness.text.scrollRangeToVisible(NSRange(location: 0, length: 0))
            XCTAssertEqual(harness.scroll.contentInsets.top, 40)
            XCTAssertEqual(harness.origin.y, -40, accuracy: 1, "\(mode), frame=\(harness.text.frame), container=\(harness.text.textContainerOrigin)")
        }
    }

    func testHostedEditorReturnsToFirstLineBelowToolbar() async throws {
        for sizeBeforeInstall in [false, true] {
            let ready = expectation(description: "Editor installed")
            ready.assertForOverFulfill = false
            var controller: MacEditorViewController?
            let editor = MarkdownEditorView(text: .constant(String(repeating: "A line of text.\n", count: 100)), mode: .text,
                                            focusRequest: 1, ready: { value in controller = value; ready.fulfill() })
                .navigationTitle("Viewport regression")
                .ignoresSafeArea(edges: .top)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unifiedCompact
            window.toolbar = NSToolbar(identifier: "HostedCaretFollowTests")
            let host = NSHostingController(rootView: editor)
            if sizeBeforeInstall { host.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600) }
            window.contentViewController = host
            defer { controller?.finishEditingSession(); window.close() }
            window.contentView?.layoutSubtreeIfNeeded()
            await fulfillment(of: [ready], timeout: 3)
            let installed = try XCTUnwrap(controller)
            window.contentView?.layoutSubtreeIfNeeded()
            installed.viewDidLayout()
            let text = installed.listsEditor
            let scroll = try XCTUnwrap(text.enclosingScrollView)
            if sizeBeforeInstall { XCTAssertGreaterThan(text.frame.width, 700) }
            scroll.contentInsets.top = 40
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
            text.endScrollSuppression()
            text.scrollRangeToVisible(NSRange(location: 0, length: 0))
            XCTAssertEqual(scroll.contentInsets.top, 40)
            XCTAssertEqual(scroll.contentView.bounds.minY, -40, accuracy: 1,
                           "sized=\(sizeBeforeInstall)")
        }
    }

    func testFirstAndLastLineTypingDoesNotScrollAtDocumentLimits() throws {
        for mode in modes {
            for topInset: CGFloat in [0, 40] {
                for firstLine in [true, false] {
                    let harness = try makeEditor(mode, source: String(repeating: "A line of text.\n", count: 100) + "End")
                    defer { harness.close() }
                    let countingClip = ScrollCountingClipView(frame: harness.scroll.contentView.frame)
                    harness.scroll.contentView = countingClip
                    harness.scroll.documentView = harness.text
                    harness.controller.goToSourceLocation(firstLine ? 0 : harness.controller.text.utf16.count)
                    try settle(harness)
                    harness.scroll.contentInsets.top = topInset
                    let clip = harness.scroll.contentView
                    let origin = NSPoint(x: 0, y: firstLine ? -topInset
                        : harness.text.frame.height - clip.bounds.height + harness.scroll.contentInsets.bottom)
                    clip.scroll(to: origin)
                    harness.scroll.reflectScrolledClipView(clip)
                    let before = harness.origin
                    harness.type("x")
                    try settle(harness)
                    XCTAssertEqual(harness.scroll.contentInsets.top, topInset)
                    XCTAssertEqual(harness.origin, before, "\(mode), top=\(topInset), first=\(firstLine)")
                    try assertVisible(harness)
                    // Even a redundant request at a constrained scroll limit is
                    // forbidden: the clamped padding already makes the caret visible.
                    let requests = countingClip.scrollRequests
                    harness.text.scrollRangeToVisible(harness.text.selectedRange())
                    XCTAssertEqual(countingClip.scrollRequests, requests)
                }
            }
        }
    }

    func testUndoBeforeDeferredFollowDoesNotScrollToUndoneEdit() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
            let original = harness.controller.text
            // Also exercise Text's deferred path when an edit arrives during restyling.
            harness.text.performWithoutScrolling {}
            harness.type("x")
            XCTAssertTrue(harness.text.suppressScrollToVisible)
            let undo = try XCTUnwrap(harness.text.undoManager)
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            let afterUndo = harness.origin
            try settle(harness)
            XCTAssertEqual(harness.controller.text, original)
            XCTAssertEqual(harness.origin, afterUndo)
            XCTAssertGreaterThan(try XCTUnwrap(caretRect(harness)).minY, paddedVisibleRect(harness).maxY)
        }
    }

    func testCommittedCompositionFollowsCaret() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
            harness.text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                       replacementRange: harness.text.selectedRange())
            XCTAssertTrue(harness.text.hasMarkedText())
            harness.scrollToTop()
            harness.text.performWithoutScrolling {}
            XCTAssertTrue(harness.text.suppressScrollToVisible)
            harness.text.unmarkText() // Calls the controller's commitTextComposition.
            try settle(harness)
            XCTAssertTrue(harness.controller.text.hasSuffix("に"))
            try assertVisible(harness)
        }
    }

    func testMarkedTextBatchReturnFollowsCaret() throws {
        for mode in [EditorMode.text, .highlight] {
            // List Return commits composition through source snapshots; quote
            // Return uses the native storage fallback and finishBatchEdit.
            for suffix in ["\n- Item", "\n> Quote"] {
                let harness = try makeEditor(mode, source: document + suffix)
                defer { harness.close() }
                try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
                harness.text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                           replacementRange: harness.text.selectedRange())
                harness.scrollToTop()
                XCTAssertFalse(harness.controller.textView(harness.text, shouldChangeTextIn: harness.text.selectedRange(),
                                                           replacementString: "\n"))
                try settle(harness)
                try assertVisible(harness)
                harness.text.unmarkText()
                try settle(harness)
                try assertVisible(harness)
            }
        }
    }

    func testNativeTextDidChangeFollowsCaretAcrossModes() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
            let end = harness.text.string.utf16.count
            harness.text.textStorage?.replaceCharacters(in: NSRange(location: end, length: 0), with: "x")
            harness.text.setSelectedRange(NSRange(location: end + 1, length: 0))
            harness.text.didChangeText()
            try settle(harness)
            XCTAssertTrue(harness.controller.text.hasSuffix("x"))
            try assertVisible(harness)
        }
    }

    func testReturnAtLastBulletKeepsVisibleTextPainted() throws {
        // Many short paragraphs make the document tall even below the
        // character threshold for viewport anchoring.
        let source = String(repeating: "short line text\n", count: 3_200)
            + String(repeating: "- d\n", count: 20) + "- d"
        let harness = try makeEditor(.render, source: "Start", toolbar: true)
        defer { harness.close() }
        let controller = harness.controller
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFootnotes = true
        controller.frontmatterPresentation = .collapsed
        controller.fontSize = 14
        controller.lineSpacing = 1
        controller.paragraphSpacing = 6
        controller.text = source
        harness.window.appearance = NSAppearance(named: .aqua)
        harness.window.setContentSize(NSSize(width: 585, height: 718))
        harness.window.makeKeyAndOrderFront(nil)
        harness.window.makeFirstResponder(harness.text)
        try settle(harness)
        harness.text.moveToEndOfDocument(nil)
        harness.text.scrollRangeToVisible(harness.text.selectedRange())
        try settle(harness)

        // The caret can recover while every line above it stays blank. Sample
        // the displayed layer away from the caret, toolbar and scroll bars.
        // Asking the view to draw a new snapshot can mask the missing frame.
        func assertPainted(file: StaticString = #filePath, line: UInt = #line) throws {
            controller.view.layoutSubtreeIfNeeded()
            harness.window.displayIfNeeded()
            CATransaction.flush()
            let clip = harness.scroll.contentView
            let layer = try XCTUnwrap(clip.layer, file: file, line: line)
            let width = 160, height = 200
            var pixels = [UInt8](repeating: 255, count: width * height * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.translateBy(x: -clip.bounds.minX, y: -clip.bounds.midY + CGFloat(height) / 2)
                layer.render(in: context)
            }
            XCTAssertTrue(pixels.contains { $0 < 150 }, "Blank editor above the caret", file: file, line: line)
            try assertVisible(harness, file: file, line: line)
        }

        try assertPainted()
        for _ in 0..<3 {
            harness.text.insertNewline(nil)
            try assertPainted()
            try settle(harness)
            try assertPainted()
            harness.type("d")
            try assertPainted()
            try settle(harness)
        }
        XCTAssertEqual(controller.text, source + String(repeating: "\n- d", count: 3))

        // Leave the list and type into a new code block. Its first character
        // can shorten the last line while AppKit's scroll correction is blocked.
        harness.text.insertNewline(nil)
        harness.text.insertNewline(nil)
        for _ in 0..<3 { harness.type("`") }
        harness.type("a")
        try assertPainted()
        XCTAssertTrue(controller.text.hasSuffix("\n```\na\n```"))
        XCTAssertLessThanOrEqual(harness.scroll.contentView.bounds.maxY - harness.scroll.contentInsets.bottom,
                                 harness.text.frame.height + 0.5)
    }

    func testRenderBurstKeepsCaretVisibleInsideAndBelowInsertedCodeBlock() throws {
        let source = LargeMarkdownFixture.document(targetLength: 32_000) + "\n\nLast paragraph\n\n"
        let harness = try makeEditor(.render, source: source, toolbar: true)
        defer { harness.close() }
        let controller = harness.controller
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFootnotes = true
        controller.frontmatterPresentation = .collapsed
        harness.window.setContentSize(NSSize(width: 680, height: 360))
        try settle(harness)
        controller.goToSourceLocation(source.utf16.count)
        try settle(harness)
        try assertVisible(harness)

        // Check every edit before the main queue can run a deferred scroll.
        // Both the closing fence and the newline left by Format > Code Block
        // put the caret short of the end of the displayed text.
        controller.insertCodeBlock()
        try assertVisible(harness)
        let code = String(repeating: "x = 1\n", count: 6)
        let prose = "First line\nSecond line\nKeep typing"
        for key in code + "\n" + prose {
            if key == "\n" {
                harness.text.insertNewline(nil)
            } else {
                harness.type(String(key))
            }
            controller.view.layoutSubtreeIfNeeded()
            try assertVisible(harness)
        }
        let expected = source + "```\n" + code + "\n```\n" + prose + "\n"
        XCTAssertEqual(controller.text, expected)
        XCTAssertEqual(controller.sourceInsertionLocation, expected.utf16.count - 1)
        try settle(harness)
        try assertVisible(harness)
    }

    func testRenderBurstKeepsLastLineVisibleBeforeDeferredScroll() throws {
        let source = LargeMarkdownFixture.document(targetLength: 98_000) + "\n\n### Ending\n"
        let harness = try makeEditor(.render, source: source, toolbar: true)
        defer { harness.close() }
        let controller = harness.controller
        let view = harness.text
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFootnotes = true
        controller.frontmatterPresentation = .collapsed
        try settle(harness)
        controller.goToSourceLocation(source.utf16.count)
        try settle(harness)
        try assertVisible(harness)

        // The first key on the empty line after a heading should already
        // splice. Later keys can wrap the prose before the main queue drains.
        let burst = String(repeating: "asdkfj", count: 24)
        let renders = controller.renderCount
        let splices = controller.renderSpliceCount
        for (index, key) in burst.enumerated() {
            harness.type(String(key))
            if index == 0 {
                XCTAssertTrue(view.suppressScrollToVisible)
                XCTAssertEqual(controller.renderSpliceCount, splices + 1)
            }
            if index % 12 == 11 {
                controller.view.layoutSubtreeIfNeeded()
                try assertVisible(harness)
            }
        }
        XCTAssertEqual(controller.renderCount, renders)
        XCTAssertEqual(controller.text, source + burst)
        XCTAssertEqual(view.selectedRange(), NSRange(location: try XCTUnwrap(view.textStorage).length, length: 0))
        try settle(harness)
        try assertVisible(harness)
    }

    func testMiddleEditsStayVisibleThroughCorrectionPasteHistoryAndModeChanges() throws {
        let half = LargeMarkdownFixture.document(targetLength: 51_000)
        let prefix = half + "\n\nAfter the code block "
        let suffix = " in the middle.\n\n" + half
        let harness = try makeEditor(.render, source: prefix + "teh" + suffix, toolbar: true)
        defer { harness.close() }
        let controller = harness.controller
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFootnotes = true
        controller.frontmatterPresentation = .collapsed
        controller.goToSourceLocation(prefix.utf16.count + 3)
        try settle(harness)
        let view = harness.text
        let history = try XCTUnwrap(view.undoManager)
        func check(_ middle: String, file: StaticString = #filePath, line: UInt = #line) throws {
            try settle(harness, file: file, line: line)
            XCTAssertTrue(controller.text.utf8.elementsEqual((prefix + middle + suffix).utf8), file: file, line: line)
            XCTAssertEqual(controller.sourceInsertionLocation, (prefix + middle).utf16.count, file: file, line: line)
            let caret = try XCTUnwrap(caretRect(harness), file: file, line: line)
            let bounds = harness.scroll.contentView.bounds
            let insets = harness.scroll.contentInsets
            XCTAssertGreaterThan(caret.height, 0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(caret.minY, bounds.minY + insets.top - 0.5, file: file, line: line)
            XCTAssertLessThanOrEqual(caret.maxY, bounds.maxY - insets.bottom + 0.5, file: file, line: line)
        }
        let correction = NSRange(location: view.selectedRange().location - 3, length: 3)
        view.insertText("the", replacementRange: correction)
        try check("the")

        let paste = String(repeating: " text with **emphasis** and café.\n\n", count: 650) + "Final line"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setData(Data(paste.utf8), forType: .init("net.daringfireball.markdown")))
        XCTAssertTrue(view.pasteMarkdown(from: board))
        try check("the" + paste)
        history.undo()
        try check("the")
        history.redo()
        try check("the" + paste)
        for mode in modes {
            controller.setMode(mode)
            try check("the" + paste)
        }
        let burst = String(repeating: "abc\n", count: 10) + "end"
        harness.type(burst)
        try check("the" + paste + burst)
        for _ in burst {
            view.deleteBackward(nil)
            XCTAssertTrue(view.hasVisibleInsertionPoint)
        }
        try check("the" + paste)
    }

    func testBurstFollowsFinalCaretAndViewportRemainsStable() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
            for _ in 0..<10 { harness.type("x") }
            try settle(harness)
            try assertVisible(harness)
            XCTAssertTrue(harness.controller.text.hasSuffix(String(repeating: "x", count: 10)))
            let origin = harness.origin
            // Observe beyond the Highlight debounce interval as well as queued follows.
            let deadline = Date().addingTimeInterval(0.35)
            while Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
                XCTAssertEqual(harness.origin, origin)
            }
        }
    }

    func testDeferredFollowDoesNotScrollAfterWindowRemoval() throws {
        for mode in modes {
            let harness = try makeEditor(mode)
            defer { harness.close() }
            try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
            harness.text.performWithoutScrolling {}
            harness.type("x")
            XCTAssertTrue(harness.text.suppressScrollToVisible)
            // Isolate the queued follow's window guard from the separate Undo
            // cleanup callback, which also invalidates the edit generation.
            harness.text.onLeaveWindow = nil
            harness.window.contentViewController = nil
            XCTAssertNil(harness.text.window)
            XCTAssertTrue(harness.text.enclosingScrollView === harness.scroll)
            let origin = harness.origin
            try settle(harness)
            XCTAssertEqual(harness.origin, origin)
        }
    }

    func testTextRestylingMatchesFreshPresentationAfterSyntaxChanges() throws {
        let cases: [(String, NSRange, String)] = [
            ("# Heading\n\nTail", NSRange(location: 0, length: 2), ""),
            ("- [x] Finished task\n\nTail", NSRange(location: 3, length: 1), " "),
            ("> Quoted text\n\nTail", NSRange(location: 0, length: 2), ""),
            ("- A wrapped list item\n\nTail", NSRange(location: 0, length: 2), "")
        ]
        for (source, selection, replacement) in cases {
            let edited = try makeEditor(.text, source: source)
            defer { edited.close() }
            edited.text.setSelectedRange(selection)
            edited.type(replacement)
            try settle(edited)
            let fresh = try makeEditor(.text, source: edited.controller.text)
            defer { fresh.close() }
            let actual = try XCTUnwrap(edited.text.textStorage)
            let expected = try XCTUnwrap(fresh.text.textStorage)
            XCTAssertTrue(actual.isEqual(to: expected))
        }
    }

    /// Opt-in timing: set TORREY_CARET_TIMING=1.
    /// Preparation and run-loop draining are outside the measured keystroke.
    func testTextTypingTiming() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TORREY_CARET_TIMING"] == "1",
                          "Set TORREY_CARET_TIMING=1 for Text-mode timing comparisons")
        for lines in [2_000, 20_000] {
            let source = (0..<lines).map { "Short timing line \($0)\n" }.joined() + "End"
            let harness = try makeEditor(.text, source: source)
            defer { harness.close() }
            harness.controller.goToSourceLocation(source.utf16.count)
            try settle(harness)
            for _ in 0..<2 {
                harness.type("x")
                try settle(harness)
            }
            var samples: [Double] = []
            for _ in 0..<7 {
                let start = ProcessInfo.processInfo.systemUptime
                harness.type("x")
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
                try settle(harness)
            }
            samples.sort()
            print("CARET_TIMING lines=\(lines) median_ms=\(samples[samples.count / 2]) min_ms=\(samples[0]) max_ms=\(samples[samples.count - 1])")
            XCTAssertTrue(harness.controller.text.hasSuffix(String(repeating: "x", count: 9)))
        }
    }

    func testQueuedFollowIsInvalidatedByModeDocumentOrWindowChange() throws {
        for mode in modes {
            for replacement in 0..<3 {
                let harness = try makeEditor(mode)
                defer { harness.close() }
                try selectOffscreen(harness, sourceOffset: harness.controller.text.utf16.count)
                harness.text.performWithoutScrolling {}
                harness.type("x")
                switch replacement {
                case 0:
                    harness.controller.setMode(mode == .text ? .highlight : .text)
                    harness.controller.setMode(mode) // Returning to the same mode must stay invalidated.
                case 1:
                    harness.controller.text = document + "Replacement"
                    harness.controller.goToSourceLocation(harness.controller.text.utf16.count)
                default:
                    harness.window.contentViewController = nil
                }
                harness.scrollToTop()
                let origin = harness.origin
                try settle(harness)
                XCTAssertEqual(harness.origin, origin)
            }
        }
    }
}
#endif
