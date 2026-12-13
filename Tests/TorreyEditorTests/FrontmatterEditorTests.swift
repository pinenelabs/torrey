import AppKit
import Torrey
import XCTest
@testable import TorreyEditor

@MainActor
final class FrontmatterEditorTests: XCTestCase {
    private func editor(_ source: String) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.frontmatterPresentation = .expanded
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    func testHiddenSyntaxEditsMiddleBubbleThenAppendsWithReturnAndTab() throws {
        for (source, expected) in [
            ("---\ntags: [a, b, c] # keep\n---\n# Body", ["a", "🧪, b", "c", "four"]),
            ("+++\ntags = ['a', 'b', 'c'] # keep\n+++\n# Body", ["a", "🧪, b", "c", "four"]),
            ("---\ntags:\n - a\n - b # keep\n - c\n---\n# Body", ["a", "🧪, b", "c", "four"])
        ] {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            controller.showSyntaxForActiveBlock = false
            let view = controller.listsEditor
            let middle = try XCTUnwrap(view.frontmatterTagRanges.dropFirst().first)
            controller.goToSourceLocation(middle.location)
            view.insertText("🧪, ", replacementRange: view.selectedRange())
            XCTAssertEqual(view.frontmatterTagRanges.count, 3)
            view.insertNewline(nil)
            XCTAssertEqual(view.selectedRange(), view.frontmatterTagRanges.last)
            view.insertText("four", replacementRange: view.selectedRange())
            XCTAssertEqual(MarkdownFrontmatter.tags(in: controller.text), expected)
            let editedMiddle = try XCTUnwrap(view.frontmatterTagRanges.dropFirst().first, controller.text)
            controller.goToSourceLocation(editedMiddle.location)
            view.doCommand(by: #selector(NSResponder.insertTab(_:)))
            let draft = try XCTUnwrap(view.frontmatterTagRanges.last, controller.text)
            XCTAssertEqual(draft.length, 0, controller.text)
            XCTAssertEqual(draft, view.selectedRange(), controller.text)
            XCTAssertEqual(MarkdownFrontmatter.tags(in: controller.text), expected)
            XCTAssertTrue(controller.text.contains("# keep"))
            XCTAssertTrue(controller.text.hasSuffix("# Body"))
        }
    }

    func testTagMenuTargetsClickedBubbleAndDeleteCanBeUndone() throws {
        let source = "---\ntags: [one, two, one]\n---\nBody"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        let view = controller.listsEditor
        let label = try XCTUnwrap(view.frontmatterTagRanges.last)
        let offset = label.location + 1
        let menu = controller.tagMenu(for: label, insertionOffset: offset)
        XCTAssertEqual(menu.items.map(\.title), ["Edit", "Select", "Delete"])
        menu.performActionForItem(at: 0)
        XCTAssertEqual(view.selectedRange(), NSRange(location: offset, length: 0))
        menu.performActionForItem(at: 1)
        XCTAssertEqual(view.selectedRange(), label)
        menu.performActionForItem(at: 2)
        XCTAssertEqual(controller.text, "---\ntags: [one, two]\n---\nBody")
        try XCTUnwrap(view.undoManager).undo()
        XCTAssertEqual(controller.text, source)
        let reloaded = "---\ntags: [one, two, six]\n---\nBody"
        controller.text = reloaded
        menu.performActionForItem(at: 2)
        XCTAssertEqual(controller.text, reloaded)
    }

    func testNewTagExpandsHeaderAndFocusesUndoableEmptyBubble() throws {
        let (controller, window) = editor("# Body")
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        controller.frontmatterPresentation = .collapsed
        XCTAssertTrue(try controller.beginFrontmatterTag())
        let view = controller.listsEditor
        let draft = try XCTUnwrap(view.frontmatterTagRanges.first)
        XCTAssertEqual(view.selectedRange(), draft)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertTrue(try controller.beginFrontmatterTag())
        XCTAssertEqual(view.frontmatterTagRanges.count, 1)
        view.insertText("café", replacementRange: view.selectedRange())
        XCTAssertEqual(MarkdownFrontmatter.tags(in: controller.text), ["café"])
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, "---\ntags: []\n---\n\n# Body")
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, "# Body")
    }

    func testTrailingBubbleIsTransientUntilFirstCommittedText() throws {
        let source = "---\ntitle: Links, Quotes and Callouts\ntags: [sample, markdown]\ndate: 2026-11-13\n---\nBody"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        let view = controller.listsEditor
        controller.view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        controller.view.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        let layout = try XCTUnwrap(view.textLayoutManager)
        let tags = view.frontmatterTagRanges
        let last = try XCTUnwrap(FrontmatterTagLayout.frames(for: tags, in: layout, visibleRange: nil,
                                                            ensureLayout: true, fontSize: view.decorationBaseFontSize).last, "tags \(tags) bounds \(view.bounds) container \(String(describing: layout.textContainer?.size))")
        let region = try XCTUnwrap(FrontmatterTagLayout.trailingInputFrame(
            at: CGPoint(x: last.maxX + 30, y: last.midY), tags: tags, in: layout,
            text: view.string as NSString, fontSize: view.decorationBaseFontSize))
        let frame = region.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let revision = controller.sourceRevision
        XCTAssertTrue(controller.showTrailingTagInput(in: frame))
        let empty = try XCTUnwrap(view.subviews.compactMap { $0 as? TrailingTagInput }.first)
        XCTAssertTrue(window.firstResponder === empty.currentEditor())
        window.makeFirstResponder(view)
        XCTAssertNil(empty.superview)
        XCTAssertEqual(controller.sourceRevision, revision)
        XCTAssertEqual(controller.text, source)
        XCTAssertTrue(controller.showTrailingTagInput(in: frame))
        let field = try XCTUnwrap(view.subviews.compactMap { $0 as? TrailingTagInput }.first)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("📝", replacementRange: editor.selectedRange())
        XCTAssertEqual(MarkdownFrontmatter.tags(in: controller.text), ["sample", "markdown", "📝"])
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertNil(field.superview)
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testDisclosureKeepsBodySelectionAndNeverWritesSource() {
        let header = "+++\ntitle = \"🧪\"\n+++\n"
        let source = header + "Body\n\nSecond"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        for showsSyntax in [true, false] {
            controller.showSyntaxForActiveBlock = showsSyntax
            controller.goToSourceLocation(header.utf16.count)
            let selection = (view.string as NSString).range(of: "Body")
            view.setSelectedRange(selection)
            let revision = controller.sourceRevision
            controller.frontmatterPresentation = .collapsed
            XCTAssertEqual(view.string, "Body\n\nSecond")
            XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 4))
            XCTAssertEqual(controller.sourceSelectedRange, NSRange(location: header.utf16.count, length: 4))
            controller.frontmatterPresentation = .expanded
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(controller.sourceRevision, revision)
            XCTAssertEqual(controller.text, source)
        }
    }

    func testCaretInTOMLDoesNotRevealFirstBodyParagraphSyntax() {
        let prefix = "+++\ntitle = \"A\"\n+++\n"
        let (controller, window) = editor(prefix + "**Body**")
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.text)
        let titleLocation = (prefix as NSString).range(of: "title").location
        controller.goToSourceLocation(titleLocation)
        controller.setMode(.render)
        XCTAssertEqual(controller.sourceInsertionLocation, titleLocation)
        XCTAssertEqual(controller.listsEditor.string, prefix + "Body")
        controller.frontmatterPresentation = .collapsed
        XCTAssertEqual(controller.listsEditor.string, "Body")
    }

    func testFenceInMetadataDoesNotExtendBodyEditingBlock() {
        let prefix = "---\nkey: value\n```\n---\n"
        let (controller, window) = editor(prefix + "**first**\n\n**second**")
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(prefix.utf16.count + 3)
        XCTAssertTrue(controller.listsEditor.string.hasSuffix("**first**\n\nsecond"))
    }

    func testEditingTagLineRestoresPunctuationAndUndoPreservesItsSource() throws {
        let source = "---\ntags: [sample, markdown]\n---\n# Body"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.goToSourceLocation(source.utf16.count)
        XCTAssertEqual(view.frontmatterTagRanges.count, 2)
        let label = (source as NSString).range(of: "sample")
        controller.goToSourceLocation(label.location)
        XCTAssertTrue(view.frontmatterTagRanges.isEmpty)
        view.setSelectedRange(label)
        view.insertText("café", replacementRange: label)
        XCTAssertEqual(controller.text, source.replacingOccurrences(of: "sample", with: "café"))
        try XCTUnwrap(view.undoManager).undo()
        XCTAssertEqual(controller.text, source)
        controller.goToSourceLocation(source.utf16.count)
        XCTAssertEqual(view.frontmatterTagRanges.count, 2)
    }

    func testThematicBreakSpansTheColumnAndStaysCenteredAfterResize() throws {
        let (controller, window) = editor("Before\n\n---\n\nAfter")
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        let view = controller.listsEditor
        var widths: [CGFloat] = []
        for width: CGFloat in [340, 660] {
            window.setContentSize(NSSize(width: width, height: 360))
            controller.view.layoutSubtreeIfNeeded()
            let storage = try XCTUnwrap(view.textStorage)
            let anchor = try XCTUnwrap(storage.renderedHorizontalRules(in: nil).first)
            let row = try XCTUnwrap(view.boundingRect(for: anchor))
            let rule = try XCTUnwrap(view.horizontalRuleRects(in: view.bounds).first)
            let container = try XCTUnwrap(view.textContainer)
            XCTAssertEqual(rule.minX, view.textContainerOrigin.x + container.lineFragmentPadding, accuracy: 0.01)
            XCTAssertEqual(rule.width, container.size.width - 2 * container.lineFragmentPadding, accuracy: 0.01)
            XCTAssertEqual(rule.midY, row.midY, accuracy: 0.5 / window.backingScaleFactor)
            widths.append(rule.width)
        }
        XCTAssertGreaterThan(widths[1], widths[0])
    }

    func testEditingClosingRuleAtEOFAndUndoPreserveSource() throws {
        let source = "---\ntitle: 🧪\n---"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.goToSourceLocation((source as NSString).range(of: "title").location)
        XCTAssertEqual(view.frontmatterRuleRanges.count, 2)
        controller.goToSourceLocation(source.utf16.count)
        XCTAssertEqual(view.frontmatterRuleRanges, [NSRange(location: 0, length: 3)])
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, source + "x")
        XCTAssertTrue(view.frontmatterRuleRanges.isEmpty)
        try XCTUnwrap(view.undoManager).undo()
        XCTAssertEqual(controller.text, source)
        controller.showSyntaxForActiveBlock = false
        XCTAssertEqual(view.frontmatterRuleRanges.count, 2)
    }

    func testCollapsedBodyCutPasteAndUndoLeaveHeaderIntact() throws {
        let prefix = "---\ntitle: 🪁\n---\n"
        let body = "# Heading\n\n**Body**"
        let (controller, window) = editor(prefix + body)
        defer { controller.finishEditingSession(); window.close() }
        controller.showSyntaxForActiveBlock = false
        controller.frontmatterPresentation = .collapsed
        let view = controller.listsEditor
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.selectAll(nil)
        XCTAssertTrue(view.copyMarkdown(to: pasteboard, cutting: true))
        XCTAssertEqual(pasteboard.string(forType: .string), body)
        XCTAssertEqual(controller.text, prefix)
        XCTAssertTrue(view.pasteMarkdown(from: pasteboard))
        XCTAssertEqual(controller.text, prefix + body)
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(controller.text, prefix)
        undo.undo()
        XCTAssertEqual(controller.text, prefix + body)
        controller.setMode(.highlight)
        XCTAssertEqual(view.string, prefix + body)
        controller.setMode(.render)
        XCTAssertFalse(view.string.contains("title:"))
    }

    func testFenceCompletionBeginsInTheVisibleBody() {
        let prefix = "+++\nnote = '''\n```\n'''\n+++\n"
        let (controller, window) = editor(prefix + "``")
        defer { controller.finishEditingSession(); window.close() }
        controller.frontmatterPresentation = .collapsed
        let view = controller.listsEditor
        controller.goToSourceLocation(controller.text.utf16.count)
        view.insertText("`", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, prefix + "```\n\n```")
    }

    func testTypingFirstBodyAfterHeaderAtEOFAndUndo() throws {
        for finalNewline in ["", "\n"] {
            let source = "---\ntags: [✍️]\n---" + finalNewline
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            controller.frontmatterPresentation = .collapsed
            let view = controller.listsEditor
            XCTAssertEqual(view.string, "")
            XCTAssertEqual(controller.sourceInsertionLocation, source.utf16.count)
            view.insertText("Body", replacementRange: view.selectedRange())
            XCTAssertEqual(view.string, "Body")
            XCTAssertEqual(controller.text, "---\ntags: [✍️]\n---\nBody")
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(controller.text, source)
        }
    }

    func testCompositionAtCollapsedEOFCommitsBeforeExpanding() throws {
        let source = "+++\ntitle = \"A\"\n+++"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.frontmatterPresentation = .collapsed
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "")
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "に")
        XCTAssertEqual(controller.text, source)
        controller.frontmatterPresentation = .expanded
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(controller.text, source + "\nに")
        XCTAssertTrue(view.string.hasSuffix("\nに"))
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testFrontmatterDisclosureSlidesInAndOutWithAlignedSlicesAndCleanCancellation() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let source = "---\ntitle: Slide Note\ntags: [doc, swift]\n---\n# Heading\n\nBody paragraph."
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        window.setContentSize(NSSize(width: 700, height: 500))
        controller.view.layoutSubtreeIfNeeded()
        let view = controller.listsEditor

        // Capture a reference bitmap of the live expanded frontmatter region for orientation verification.
        let scale = max(1, window.backingScaleFactor)
        func makeRep(size: NSSize) throws -> NSBitmapImageRep {
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int((size.width * scale).rounded())),
                pixelsHigh: max(1, Int((size.height * scale).rounded())),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = size
            return rep
        }
        let referenceRect = NSRect(x: 0, y: 0, width: view.bounds.width, height: 120)
        // Use the same snapshot helper on the live view first (which ensures TextKit 2 frame height).
        _ = try XCTUnwrap(view.snapshotSlice(in: referenceRect))
        let liveRep = try makeRep(size: referenceRect.size)
        view.cacheDisplay(in: referenceRect, to: liveRep)

        // Collapse: storage updates synchronously while slide overlay animates out.
        controller.frontmatterPresentation = .collapsed
        XCTAssertEqual(view.string, "Heading\n\nBody paragraph.")
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        let collapseOverlay = try XCTUnwrap(view.frontmatterTransitionOverlay)
        let collapseBody = try XCTUnwrap(collapseOverlay.bodyView)
        XCTAssertEqual(collapseOverlay.frontmatterView.frame.maxY, collapseBody.frame.minY, accuracy: 0.6)

        // Verify slice orientation matches live view (not vertically inverted).
        // Test on a full-alpha FrontmatterSliceView at its exact natural image bounds.
        let sliceProbe = collapseOverlay.frontmatterView.bounds
        let opaqueSlice = FrontmatterSliceView(frame: sliceProbe, image: collapseOverlay.frontmatterView.image)
        let sliceRep = try makeRep(size: sliceProbe.size)
        opaqueSlice.cacheDisplay(in: sliceProbe, to: sliceRep)
        for sampleY in [6, 20, 34, 50] where CGFloat(sampleY) < min(sliceProbe.height, referenceRect.height) - 2 {
            for sampleX in stride(from: 20, to: 180, by: 16) {
                let expected = try XCTUnwrap(liveRep.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.deviceRGB))
                let actual = try XCTUnwrap(sliceRep.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.deviceRGB))
                XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.02, "x=\(sampleX) y=\(sampleY)")
                XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.02, "x=\(sampleX) y=\(sampleY)")
                XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.02, "x=\(sampleX) y=\(sampleY)")
            }
        }

        // Mid-flight reversal back to expanded: stays animated without jumping.
        controller.frontmatterPresentation = .expanded
        XCTAssertTrue(view.string.hasPrefix("---\ntitle: Slide Note"))
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        let expandOverlay = try XCTUnwrap(view.frontmatterTransitionOverlay)
        let expandBody = try XCTUnwrap(expandOverlay.bodyView)
        XCTAssertEqual(expandOverlay.frontmatterView.frame.maxY, expandBody.frame.minY, accuracy: 0.6)

        // Explicit non-animated update cancels any overlay immediately.
        controller.setFrontmatterPresentation(.collapsed, animated: false)
        XCTAssertFalse(view.isAnimatingFrontmatterTransition)
        XCTAssertEqual(view.string, "Heading\n\nBody paragraph.")

        // Expand again and let animation complete naturally.
        controller.frontmatterPresentation = .expanded
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertFalse(view.isAnimatingFrontmatterTransition)

        // Frontmatter-only document (empty body) also animates cleanly.
        let headerOnly = "---\ntags: [doc]\n---"
        let (emptyBodyController, emptyBodyWindow) = editor(headerOnly)
        defer { emptyBodyController.finishEditingSession(); emptyBodyWindow.close() }
        emptyBodyWindow.setContentSize(NSSize(width: 700, height: 500))
        emptyBodyController.view.layoutSubtreeIfNeeded()
        emptyBodyController.frontmatterPresentation = .collapsed
        XCTAssertEqual(emptyBodyController.listsEditor.string, "")
        XCTAssertTrue(emptyBodyController.listsEditor.isAnimatingFrontmatterTransition)
        emptyBodyController.listsEditor.cancelFrontmatterTransition()
        XCTAssertFalse(emptyBodyController.listsEditor.isAnimatingFrontmatterTransition)
    }

    func testFrontmatterTransitionCancelsOnFinishEditingSession() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let source = "---\ntitle: Session Teardown\ntags: [doc]\n---\n# Heading\n\nBody paragraph."
        let (controller, window) = editor(source)
        defer { window.close() }
        window.setContentSize(NSSize(width: 700, height: 500))
        controller.view.layoutSubtreeIfNeeded()
        let view = controller.listsEditor

        controller.frontmatterPresentation = .collapsed
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        let overlay = try XCTUnwrap(view.frontmatterTransitionOverlay)
        XCTAssertNotNil(overlay.superview)

        controller.finishEditingSession()
        XCTAssertFalse(view.isAnimatingFrontmatterTransition)
        XCTAssertNil(overlay.superview)
    }

    func testFrontmatterTransitionCancelsOnClipViewBoundsDidChange() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let bodyLines = (1...60).map { "Paragraph \($0) with enough text to make the document scroll." }
        let source = "---\ntitle: Bounds Change\ntags: [doc, swift]\n---\n# Heading\n\n" + bodyLines.joined(separator: "\n\n")
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        window.setContentSize(NSSize(width: 700, height: 420))
        controller.view.layoutSubtreeIfNeeded()
        let view = controller.listsEditor
        let clipView = try XCTUnwrap(view.enclosingScrollView?.contentView)

        // Scrolling the clip view cancels an active collapse slide immediately.
        controller.frontmatterPresentation = .collapsed
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        let collapseOverlay = try XCTUnwrap(view.frontmatterTransitionOverlay)
        clipView.scroll(to: NSPoint(x: 0, y: 80))
        XCTAssertFalse(view.isAnimatingFrontmatterTransition)
        XCTAssertNil(collapseOverlay.superview)

        // Non-live bounds resize cancels an active expand slide immediately.
        clipView.scroll(to: .zero)
        controller.frontmatterPresentation = .expanded
        XCTAssertTrue(view.isAnimatingFrontmatterTransition)
        let expandOverlay = try XCTUnwrap(view.frontmatterTransitionOverlay)
        window.setContentSize(NSSize(width: 540, height: 360))
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isAnimatingFrontmatterTransition)
        XCTAssertNil(expandOverlay.superview)
    }

    func testFrontmatterSlideGeometryDeduplicatesExpandAndCollapseMath() throws {
        let collapsed = FrontmatterTransitionMetrics(frontmatterBottom: 16, bodyGlyphTop: 20, contentHeight: 360)
        let expanded = FrontmatterTransitionMetrics(frontmatterBottom: 108, bodyGlyphTop: 120.25, contentHeight: 460)
        let clipBounds = NSRect(x: 0, y: 10, width: 640, height: 400)
        let scale: CGFloat = 2

        let splitY = FrontmatterSlideGeometry.expandedSplitY(
            expanded: expanded,
            collapsedTopLimit: collapsed.bodyGlyphTop,
            contentBottom: 460,
            scale: scale
        )
        // Headroom clamps to 10 (min(10, 20, 12.25)), so 120.25 - 10 = 110.25 aligns to 110.5 at 2x.
        XCTAssertEqual(splitY, 110.5, accuracy: 0.001)

        let expandGeometry = try XCTUnwrap(FrontmatterSlideGeometry(
            expanding: true,
            collapsed: collapsed,
            expanded: expanded,
            expandedSplitY: splitY,
            clipBounds: clipBounds,
            topContentInset: 24,
            visibleTopInTextView: 34,
            textViewWidth: 640,
            postUpdateContentBottom: 460,
            hasBodyContent: true,
            scale: scale
        ))
        let collapseGeometry = try XCTUnwrap(FrontmatterSlideGeometry(
            expanding: false,
            collapsed: collapsed,
            expanded: expanded,
            expandedSplitY: splitY,
            clipBounds: clipBounds,
            topContentInset: 24,
            visibleTopInTextView: 34,
            textViewWidth: 640,
            postUpdateContentBottom: 360,
            hasBodyContent: true,
            scale: scale
        ))

        // Shared animation coordinates match between expand and collapse.
        XCTAssertEqual(expandGeometry.overlayFrame, collapseGeometry.overlayFrame)
        XCTAssertEqual(expandGeometry.expandedSplitY, collapseGeometry.expandedSplitY)
        XCTAssertEqual(expandGeometry.collapsedSplitY, collapseGeometry.collapsedSplitY)
        XCTAssertEqual(expandGeometry.collapsedFrontmatterY, collapseGeometry.collapsedFrontmatterY)
        XCTAssertEqual(expandGeometry.expandedFrontmatterY, collapseGeometry.expandedFrontmatterY)
        XCTAssertEqual(expandGeometry.collapsedBodyY, collapseGeometry.collapsedBodyY)
        XCTAssertEqual(expandGeometry.expandedBodyY, collapseGeometry.expandedBodyY)

        // Frontmatter bottom meets body top at both endpoints.
        XCTAssertEqual(expandGeometry.expandedFrontmatterY + expandGeometry.expandedSplitY, expandGeometry.expandedBodyY, accuracy: 0.001)
        XCTAssertEqual(expandGeometry.collapsedFrontmatterY + expandGeometry.expandedSplitY, expandGeometry.collapsedBodyY, accuracy: 0.5)

        // Body capture origin uses expandedSplitY on expand and collapsedSplitY on collapse.
        XCTAssertEqual(expandGeometry.bodyCaptureRect?.minY, expandGeometry.expandedSplitY)
        XCTAssertEqual(collapseGeometry.bodyCaptureRect?.minY, collapseGeometry.collapsedSplitY)

        // Empty body produces no body capture rect.
        let headerOnly = try XCTUnwrap(FrontmatterSlideGeometry(
            expanding: true,
            collapsed: collapsed,
            expanded: expanded,
            expandedSplitY: splitY,
            clipBounds: clipBounds,
            topContentInset: 24,
            visibleTopInTextView: 34,
            textViewWidth: 640,
            postUpdateContentBottom: 460,
            hasBodyContent: false,
            scale: scale
        ))
        XCTAssertNil(headerOnly.bodyCaptureRect)

        // Scrolled past frontmatter on expand skips animation.
        XCTAssertNil(FrontmatterSlideGeometry(
            expanding: true,
            collapsed: collapsed,
            expanded: expanded,
            expandedSplitY: splitY,
            clipBounds: clipBounds,
            topContentInset: 24,
            visibleTopInTextView: expanded.bodyGlyphTop,
            textViewWidth: 640,
            postUpdateContentBottom: 460,
            hasBodyContent: true,
            scale: scale
        ))

        // Negligible vertical shift skips animation.
        XCTAssertNil(FrontmatterSlideGeometry(
            expanding: false,
            collapsed: FrontmatterTransitionMetrics(frontmatterBottom: 16, bodyGlyphTop: 119, contentHeight: 360),
            expanded: expanded,
            expandedSplitY: splitY,
            clipBounds: clipBounds,
            topContentInset: 24,
            visibleTopInTextView: 0,
            textViewWidth: 640,
            postUpdateContentBottom: 360,
            hasBodyContent: true,
            scale: scale
        ))
    }
}
