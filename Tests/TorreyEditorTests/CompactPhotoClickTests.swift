#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Clicks on a `.compact` photo treat it as text: a click selects it, a double-click
/// previews it once, a triple-click selects its paragraph, a drag selects text from its
/// nearer edge. `.inline` photos keep their click-to-preview. The editor tracks a press on
/// a compact photo across `mouseDown`, `mouseDragged` and `mouseUp`, so the tests call those
/// directly and post nothing to the application's event queue.
@MainActor final class CompactPhotoClickTests: XCTestCase {
    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private var previews: [String] = []

    private func editor(_ source: String, presentation: ImagePresentation = .compact) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.imagePresentation = presentation
        controller.imageDestinationAllowed = { $0 == "photo.jpg" }
        controller.imageProvider = { _ in NSImage(size: NSSize(width: 600, height: 300)) }
        controller.onImageReferencePreview = { [weak self] in self?.previews.append($0.destination) }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(.render)
        controller.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        controller.view.layoutSubtreeIfNeeded(); controller.viewDidLayout(); controller.refreshImages()
        window.makeFirstResponder(nil)
        return (controller, window)
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView, clicks: Int = 1,
                       modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
                           context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// A press at `point` with `clicks`, through `path` (drags, with `each` after every one),
    /// released at the last point unless `release` is false.
    private func press(_ view: MacListsTextView, at point: NSPoint, clicks: Int = 1, through path: [NSPoint] = [],
                       release: Bool = true, each: (Int) -> Void = { _ in }) {
        view.mouseDown(with: event(.leftMouseDown, at: point, in: view, clicks: clicks))
        for (index, step) in path.enumerated() {
            view.mouseDragged(with: event(.leftMouseDragged, at: step, in: view, clicks: clicks))
            each(index)
        }
        if release { view.mouseUp(with: event(.leftMouseUp, at: path.last ?? point, in: view, clicks: clicks)) }
    }

    private func photo(_ view: MacListsTextView) throws -> (range: NSRange, rect: NSRect) {
        let range = (view.string as NSString).range(of: "\u{fffc}")
        XCTAssertNotEqual(range.location, NSNotFound)
        return (range, try XCTUnwrap(view.boundingRect(for: range)))
    }

    private let source = "Above words\n\n![Sunrise](photo.jpg)\n\nBelow words"

    func testAClickSelectsTheCompactPhotoAndDoesNotPreview() throws {
        for reordering in [false, true] {
            let (c, w) = editor(source); defer { w.close() }
            c.allowsPhotoReordering = reordering
            let v = c.listsEditor
            let (range, rect) = try photo(v)
            for x in [rect.minX + 2, rect.maxX - 2] {
                v.setSelectedRange(NSRange(location: 0, length: 0))
                press(v, at: NSPoint(x: x, y: rect.midY))
                XCTAssertEqual(v.selectedRange(), range, "reordering \(reordering), x \(x)")
                XCTAssertTrue(w.firstResponder === v)
            }
            XCTAssertTrue(previews.isEmpty)
            XCTAssertEqual(c.text, source)
        }
    }

    func testADoubleClickPreviewsOnceAndKeepsThePhotoSelected() throws {
        let (c, w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        let (range, rect) = try photo(v)
        let point = NSPoint(x: rect.minX + 4, y: rect.midY)
        press(v, at: point, clicks: 1)
        press(v, at: point, clicks: 2)
        XCTAssertEqual(previews, ["photo.jpg"])
        XCTAssertEqual(v.selectedRange(), range)
        XCTAssertEqual(c.text, source)
    }

    private let reference = "![Sunrise](photo.jpg)"

    /// With the paragraph being edited shown as Markdown, a click on the photo in the next
    /// paragraph selects it; selecting it shows its paragraph as Markdown, and the selection
    /// is then its whole reference, never a part of it. Delete removes exactly that.
    func testAClickThatRevealsThePhotosMarkdownSelectsTheWholeReference() throws {
        let (c, w) = editor(source); defer { w.close() }
        c.showSyntaxForActiveBlock = true
        let v = c.listsEditor
        w.makeFirstResponder(v)
        v.setSelectedRange(NSRange(location: 2, length: 0))
        let (_, rect) = try photo(v)
        press(v, at: NSPoint(x: rect.minX + 2, y: rect.midY))
        let referenceRange = (source as NSString).range(of: reference)
        XCTAssertEqual(c.sourceSelectedRange, referenceRange, "the whole reference: \(v.string.debugDescription)")
        XCTAssertTrue(previews.isEmpty)
        XCTAssertEqual(c.text, source)
        v.deleteBackward(nil)
        XCTAssertTrue(["Above words\n\n\n\nBelow words", "Above words\n\nBelow words"].contains(c.text),
                      "the reference removed exactly: \(c.text.debugDescription)")
    }

    /// The same, dragging: at every update the selection's ends are outside the reference.
    func testADragWhileThePhotoIsShownAsMarkdownNeverAnchorsInsideIt() throws {
        let (c, w) = editor(source); defer { w.close() }
        c.showSyntaxForActiveBlock = true
        let v = c.listsEditor
        w.makeFirstResponder(v)
        v.setSelectedRange(NSRange(location: 2, length: 0))
        let (_, rect) = try photo(v)
        let below = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "Below")))
        let referenceRange = (source as NSString).range(of: reference)
        var updates = 0
        press(v, at: NSPoint(x: rect.minX + 2, y: rect.midY),
              through: [NSPoint(x: below.minX + 2, y: below.midY), NSPoint(x: below.midX, y: below.midY),
                        NSPoint(x: below.maxX - 1, y: below.midY)]) { _ in
            updates += 1
            let selected = c.sourceSelectedRange
            for end in [selected.location, NSMaxRange(selected)] {
                XCTAssertFalse(end > referenceRange.location && end < NSMaxRange(referenceRange),
                               "update \(updates): \(selected) inside \(referenceRange)")
            }
            XCTAssertEqual(selected.location, referenceRange.location, "update \(updates): anchored at the photo's edge")
        }
        XCTAssertEqual(updates, 3)
        XCTAssertEqual(c.text, source)
    }

    func testATripleClickSelectsThePhotosParagraph() throws {
        let (c, w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        let (range, rect) = try photo(v)
        let point = NSPoint(x: rect.minX + 4, y: rect.midY)
        press(v, at: point, clicks: 1); press(v, at: point, clicks: 2); press(v, at: point, clicks: 3)
        let selection = v.selectedRange()
        // The paragraph is the photo and its line break: more than the photo the double-click left selected.
        XCTAssertEqual(selection, v.selectionRange(forProposedRange: range, granularity: .selectByParagraph))
        XCTAssertGreaterThan(selection.length, range.length)
        XCTAssertFalse((v.string as NSString).substring(with: selection).contains("Below"))
        XCTAssertEqual(previews, ["photo.jpg"], "the double-click before it previewed once")
    }

    func testAnEditDuringAPressEndsIt() throws {
        let (c, w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        let (_, rect) = try photo(v)
        press(v, at: NSPoint(x: rect.minX + 2, y: rect.midY), release: false)
        XCTAssertNotNil(v.compactPress)
        // The photo's place in the source moves: the press, which names it by that place, ends.
        v.setSelectedRange(NSRange(location: 0, length: 0))
        v.insertText("A long prefix before everything. ", replacementRange: v.selectedRange())
        XCTAssertNil(v.compactPress)
        XCTAssertFalse(v.isTrackingPointer)
        let before = v.selectedRange()
        v.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: rect.minX + 80, y: rect.midY + 60), in: v))
        v.mouseUp(with: event(.leftMouseUp, at: NSPoint(x: rect.minX + 80, y: rect.midY + 60), in: v))
        XCTAssertEqual(v.selectedRange(), before, "the ended press selects nothing")
    }

    func testOnlyThePhotoItselfStartsACompactPress() throws {
        let (c, w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        let (range, rect) = try photo(v)
        XCTAssertEqual(v.compactPhotoAtPoint?(NSPoint(x: rect.minX + 2, y: rect.midY))?.range, range)
        // Beside it on its line, AppKit's own click places the caret, as on any line.
        XCTAssertNil(v.compactPhotoAtPoint?(NSPoint(x: rect.maxX + 120, y: rect.midY)))
        _ = c
    }

    func testLeavingTheWindowOrEscapeEndsAPress() throws {
        // A right click ends it too (`rightMouseDown`), untested here: AppKit then opens the
        // context menu, which would wait in a modal loop.
        for cancel in ["window", "escape", "resign"] {
            let (c, w) = editor(source); defer { w.close() }
            let v = c.listsEditor
            let (_, rect) = try photo(v)
            let below = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "Below")))
            press(v, at: NSPoint(x: rect.minX + 2, y: rect.midY), through: [NSPoint(x: below.midX, y: below.midY)], release: false)
            XCTAssertNotNil(v.compactPress)
            XCTAssertTrue(v.isTrackingPointer)
            let selected = v.selectedRange()
            let scroll = try XCTUnwrap(v.enclosingScrollView)
            switch cancel {
            case "window": v.removeFromSuperview()
            case "escape": v.cancelOperation(nil)
            default: w.makeFirstResponder(nil)
            }
            XCTAssertNil(v.compactPress, cancel)
            XCTAssertNil(v.compactPressTimer, cancel)
            if cancel == "window" { scroll.documentView = v }
            // What follows is no longer the press: the selection stays.
            v.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: rect.minX + 2, y: rect.midY), in: v))
            v.mouseUp(with: event(.leftMouseUp, at: NSPoint(x: rect.minX + 2, y: rect.midY), in: v))
            XCTAssertEqual(v.selectedRange(), selected, cancel)
            XCTAssertTrue(previews.isEmpty)
            XCTAssertEqual(c.text, source)
        }
    }

    func testADragHeldBelowTheTextKeepsScrollingAndSelecting() throws {
        let long = "Above words\n\n![Sunrise](photo.jpg)\n\n" + (1...120).map { "Line \($0) of the long entry" }.joined(separator: "\n\n")
        let (c, w) = editor(long); defer { w.close() }
        let v = c.listsEditor
        let (range, rect) = try photo(v)
        let visible = v.visibleRect
        // A point below the visible text, held there.
        let outside = NSPoint(x: rect.minX + 40, y: visible.maxY + 40)
        press(v, at: NSPoint(x: rect.minX + 2, y: rect.midY), through: [outside], release: false)
        XCTAssertNotNil(v.compactPressTimer, "a drag held outside the text keeps a timer")
        let firstEnd = NSMaxRange(v.selectedRange()), firstTop = v.visibleRect.minY
        for _ in 0..<5 { v.compactPhotoAutoscrollTick() }
        XCTAssertGreaterThan(v.visibleRect.minY, firstTop, "it scrolled")
        XCTAssertGreaterThan(NSMaxRange(v.selectedRange()), firstEnd, "and the selection grew")
        XCTAssertEqual(v.selectedRange().location, range.location)
        v.mouseUp(with: event(.leftMouseUp, at: outside, in: v))
        XCTAssertNil(v.compactPressTimer, "the timer ends with the press")
        XCTAssertEqual(c.text, long)
    }

    func testADragFromThePhotoSelectsTextFromItsNearerEdge() throws {
        for (fromLeft, reordering) in [(true, false), (false, false), (true, true)] {
            let (c, w) = editor(source); defer { w.close() }
            c.allowsPhotoReordering = reordering
            let v = c.listsEditor
            let (range, rect) = try photo(v)
            let below = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "Below")))
            let start = NSPoint(x: fromLeft ? rect.minX + 2 : rect.maxX - 2, y: rect.midY)
            press(v, at: start, through: [NSPoint(x: below.midX, y: below.midY), NSPoint(x: below.maxX - 1, y: below.midY)])
            let selection = v.selectedRange()
            XCTAssertEqual(selection.location, fromLeft ? range.location : NSMaxRange(range), "from left \(fromLeft), reordering \(reordering)")
            XCTAssertGreaterThan(NSMaxRange(selection), NSMaxRange(range))
            XCTAssertNil(v.photoDragPreviewFrame)
            XCTAssertTrue(previews.isEmpty)
            XCTAssertEqual(c.text, source, "a drag never moves the photo")
        }
    }

    func testInlinePhotoClicksStillPreview() throws {
        let (c, w) = editor(source, presentation: .inline); defer { w.close() }
        let v = c.listsEditor
        let (_, rect) = try photo(v)
        XCTAssertGreaterThan(rect.height, 100, "drawn as a photo")
        v.setSelectedRange(NSRange(location: 0, length: 0))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        // The photo path does not enter AppKit's tracking loop: the release is delivered directly.
        v.mouseDown(with: event(.leftMouseDown, at: point, in: v))
        v.mouseUp(with: event(.leftMouseUp, at: point, in: v))
        XCTAssertEqual(previews, ["photo.jpg"])
        XCTAssertEqual(v.selectedRange(), NSRange(location: 0, length: 0), "the click does not select")
        XCTAssertEqual(c.text, source)
    }

    // MARK: - Lists and the source modes

    /// Lists has no attachments: a `.compact` editor shows each image as its marker text,
    /// as `.inline` does there, and the Text and Highlight modes show the Markdown as written.
    func testListsShowsTheImageMarkerAndSourceModesShowTheMarkdown() throws {
        let embed = "Above words\n\n![[dome.png|The paper dome]]\n*Caption*\n\n- One\n- Two"
        for presentation in [ImagePresentation.compact, .inline] {
            let (c, w) = editor(embed, presentation: presentation); defer { w.close() }
            c.recognizesObsidianEmbeds = true
            c.imageDestinationAllowed = { _ in true }
            c.refreshImages()
            XCTAssertTrue(c.listsEditor.string.contains("\u{fffc}"), "Render draws it")
            c.setMode(.lists)
            let shown = c.listsEditor.string
            XCTAssertTrue(shown.contains("\u{1F5BC} The paper dome"), "\(presentation): \(shown.debugDescription)")
            XCTAssertFalse(shown.contains("\u{fffc}"))
            XCTAssertFalse(shown.contains("![["))
            var attachments = 0
            c.listsEditor.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: c.listsEditor.textStorage?.length ?? 0)) { value, _, _ in
                if value != nil { attachments += 1 }
            }
            XCTAssertEqual(attachments, 0)
            XCTAssertEqual(c.imagePresentation, presentation)
            XCTAssertTrue(MarkdownEditing.sameText(c.text, embed))
            for mode in [EditorMode.text, .highlight] {
                c.setMode(mode)
                XCTAssertTrue(MarkdownEditing.sameText(c.listsEditor.string, embed), "\(mode)")
            }
            c.setMode(.render)
            XCTAssertTrue(c.listsEditor.string.contains("\u{fffc}"))
            XCTAssertTrue(MarkdownEditing.sameText(c.text, embed))
        }
    }
}
#endif
