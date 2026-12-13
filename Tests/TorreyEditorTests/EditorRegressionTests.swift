//
//  EditorRegressionTests.swift
//  TorreyEditorTests
//
//  Regression tests: compositions and image refreshes,
//  edits beside images shown as written, captions and paragraph reordering,
//  exact text identity by code units, and links read from one parse.
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class EditorRegressionTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private func editor(_ source: String, mode: EditorMode = .render,
                        allowed: ((MarkdownImageReference) -> Bool)? = { _ in true }) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.recognizesWikiLinks = true
        controller.recognizesObsidianEmbeds = true
        controller.imageReferenceAllowed = allowed
        controller.allowsLinkEditing = true
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(MarkdownEditing.sameText(a, b), "\(a.debugDescription) != \(b.debugDescription) \(message)", file: file, line: line)
    }

    /// `edited` is the result; undo must restore `source` exactly and redo `edited`.
    private func checkUndo(_ controller: MacEditorViewController, from source: String, to edited: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        same(controller.text, edited, "edit", file: file, line: line)
        controller.listsEditor.undoManager?.undo()
        same(controller.text, source, "undo", file: file, line: line)
        controller.listsEditor.undoManager?.redo()
        same(controller.text, edited, "redo", file: file, line: line)
    }

    private func markdown(_ text: String) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("torrey-test-\(UUID().uuidString)"))
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(text.utf8), forType: NSPasteboard.PasteboardType("net.daringfireball.markdown"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard
    }

    // MARK: - Image presentation

    func testPresentationMapsOntoImagesEnabled() {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.imagePresentation, .source)
        controller.imagePresentation = .inline
        XCTAssertTrue(controller.imagesEnabled)
        XCTAssertEqual(controller.imagePresentation, .inline)
        controller.imagePresentation = .compact
        XCTAssertTrue(controller.imagesEnabled)
        XCTAssertEqual(controller.imagePresentation, .compact)
        controller.imagePresentation = .source
        XCTAssertFalse(controller.imagesEnabled)
        XCTAssertEqual(controller.imagePresentation, .source)
        controller.imagesEnabled = true
        XCTAssertEqual(controller.imagePresentation, .inline)
    }

    func testMarkdownEditorViewPassesThePresentation() throws {
        var text = "Intro\n\n![](a.png)\n\nOutro"
        var captured: MacEditorViewController?
        let view = MarkdownEditorView(text: Binding(get: { text }, set: { text = $0 }), mode: .render,
                                      imagesEnabled: true, imagePresentation: .compact,
                                      imageReferenceAllowed: { _ in true }, ready: { captured = $0 })
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while captured == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let controller = try XCTUnwrap(captured)
        defer { controller.finishEditingSession(); window.close() }
        XCTAssertEqual(controller.imagePresentation, .compact)
        XCTAssertEqual(controller.listsEditor.string, "Intro\n\n\u{FFFC}\n\nOutro")
        XCTAssertTrue(controller.listsEditor.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil)
                      is MacEditorViewController.CompactImageAttachment)
        XCTAssertEqual(text, "Intro\n\n![](a.png)\n\nOutro")
    }

    // A presentation change settles a composition first, under the presentation it began with.
    func testPresentationChangeDuringCompositionSettlesItFirst() {
        let source = "A\n\n![[p.png]]\n\nB"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.imagePresentation = .compact
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "A\n\n\u{FFFC}\n\nB")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 1, length: 0))
        controller.imagePresentation = .source
        XCTAssertFalse(view.hasMarkedText())
        same(controller.text, "Ak\n\n![[p.png]]\n\nB")
        XCTAssertTrue(view.string.contains("![[p.png]]"))
    }

    // Typing at the end of emphasis goes after its closing delimiter.
    func testTypingAtTheEndOfEmphasisGoesAfterItsDelimiter() {
        let (controller, window) = editor("Some *em* text")
        defer { controller.finishEditingSession(); window.close() }
        let em = (controller.listsEditor.string as NSString).range(of: "em")
        controller.listsEditor.insertText("X", replacementRange: NSRange(location: NSMaxRange(em), length: 0))
        same(controller.text, "Some *em*X text")
    }

    // MARK: - Compositions, refreshes and identity

    // Flags off, an image shown as written is not an opaque token for the ambiguity guard.
    func testFlagOffNativeEditBesideAnImageShownAsWrittenGoesThrough() {
        let source = "![](p.png)**)**"
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.render)
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "![](p.png))")
        var rejected: String?
        controller.onEditRejected = { rejected = $0 }
        let last = view.string.utf16.count - 1
        view.textStorage?.replaceCharacters(in: NSRange(location: last, length: 1), with: "")
        controller.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        same(controller.text, "![](p.png)****")
        XCTAssertNil(rejected)
    }

    // Photo signatures compare by code units
    func testPhotoMoveBetweenCanonicallyEqualNamesIsAllowed() {
        let source = "![](cafe\u{301}.png)\n\n![](caf\u{E9}.png)"
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.imagesEnabled = true
        controller.allowsPhotoReordering = true
        controller.imageDestinationAllowed = { _ in true }
        controller.imageProvider = { _ in NSImage(size: NSSize(width: 60, height: 30)) }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.render)
        let first = (source as NSString).range(of: "![](cafe\u{301}.png)", options: .literal)
        XCTAssertTrue(controller.movePhoto(first, in: source, to: (source as NSString).length))
        same(controller.text, "\n![](caf\u{E9}.png)\n![](cafe\u{301}.png)")
    }

    // An image refresh asked for during a composition happens when it ends.
    func testImageRefreshDuringCompositionIsDeferredNotLost() {
        let source = "Text\n\n![[p.png]]"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.imagesEnabled = true
        var loads = 0
        controller.imageReferenceProvider = { _ in loads += 1; return NSImage(size: NSSize(width: 40, height: 20)) }
        controller.refreshImages()
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 2, length: 0))
        loads = 0
        controller.refreshImages()
        XCTAssertEqual(loads, 0, "no render while composing")
        view.insertText("", replacementRange: view.markedRange())
        same(controller.text, source)
        XCTAssertGreaterThan(loads, 0, "the deferred refresh ran")
    }

    // A deferred image refresh drains after a Lists composition and is
    // dropped by a full text replacement that rendered with current settings.
    func testDeferredImageRefreshDrainsInListsAndClearsOnTextReplacement() throws {
        let (controller, window) = editor("- one\n- two")
        defer { controller.finishEditingSession(); window.close() }
        controller.listsEditor.undoManager?.groupsByEvent = true
        controller.setMode(.lists)
        // Lists composes in the row being edited, as the Lists tests drive it.
        controller.beginEditingListRow(0)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        field.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
        controller.refreshImages()
        XCTAssertTrue(controller.pendingImageRefresh)
        field.insertText("k", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(controller.pendingImageRefresh, "drained when the Lists composition ends")
        let view = controller.listsEditor

        controller.setMode(.render)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        controller.refreshImages()
        XCTAssertTrue(controller.pendingImageRefresh)
        controller.text = "Replaced"
        XCTAssertFalse(controller.pendingImageRefresh, "the replacement rendered with current settings")
    }

    // A host replacement during a Text-mode composition ends it.
    func testHostReplacementDuringATextModeCompositionDropsIt() {
        let (controller, window) = editor("Old", mode: .text)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 3, length: 0))
        controller.text = "New"
        var published: [String] = []
        controller.onTextChange = { published.append($0) }
        view.unmarkText()
        same(controller.text, "New")
        XCTAssertTrue(published.allSatisfy { MarkdownEditing.sameText($0, "New") }, "\(published)")
        view.undoManager?.undo()
        XCTAssertFalse(controller.text.contains("Old"), controller.text)
    }

    func testCaptionMovesWithItsPhotoAndMovesThatSplitAPhotoBlockAreRefused() throws {
        // A caption is one reorder row with the photo line above it, and no photo drop
        // lands between them.
        let source = "Alpha\n\n![[a.png]]\n*Cap*\n\nBeta\n\nGamma"
        let ns = source as NSString
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false, recognizesObsidianEmbeds: true)
        XCTAssertEqual(document.ranges.map { ns.substring(with: $0) }, ["Alpha", "![[a.png]]\n*Cap*", "Beta", "Gamma"])
        XCTAssertFalse(MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false, recognizesObsidianEmbeds: true)
            .contains(ns.range(of: "*Cap*").location))
        XCTAssertEqual(try XCTUnwrap(document.moving(3, before: 0)).text, "Gamma\n\nAlpha\n\n![[a.png]]\n*Cap*\n\nBeta")
        XCTAssertEqual(try XCTUnwrap(document.moving(1, before: nil)).text, "Alpha\n\nBeta\n\nGamma\n\n![[a.png]]\n*Cap*")

        // Rows of a two-photo block are joined by one line break: a move that would put
        // prose between them is refused, keeping the block whole. Moving prose clear of the
        // block leaves the block's own single break alone.
        let stacked = "Alpha\n\n![[a.png]]\n![[b.png]]\n*Cap*\n\nBeta"
        let rows = ParagraphReorderDocument(stacked, recognizesFrontmatter: false, recognizesObsidianEmbeds: true)
        XCTAssertEqual(rows.ranges.count, 4)
        XCTAssertNil(rows.moving(0, before: 2))
        XCTAssertEqual(rows.moving(3, before: 0)?.text, "Beta\n\nAlpha\n\n![[a.png]]\n![[b.png]]\n*Cap*")
        // Embeds off: `![[a.png]]` is prose, and its lines are rows as before.
        XCTAssertEqual(ParagraphReorderDocument(source, recognizesFrontmatter: false).ranges.count, 5)
    }

    // Host and editor text compare by code units.
    func testHostTextIsAdoptedByCodeUnits() throws {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.text = "Caf\u{E9}"
        controller.text = "Cafe\u{301}"
        same(controller.text, "Cafe\u{301}")

        var text = "Caf\u{E9}"
        var captured: MacEditorViewController?
        let binding = Binding(get: { text }, set: { text = $0 })
        let hosting = NSHostingView(rootView: MarkdownEditorView(text: binding, mode: .render, ready: { captured = $0 }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while captured == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let hosted = try XCTUnwrap(captured)
        defer { hosted.finishEditingSession(); window.close() }
        text = "Cafe\u{301}"
        hosting.rootView = MarkdownEditorView(text: binding, mode: .render, ready: { _ in })
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        same(hosted.text, "Cafe\u{301}")
        XCTAssertTrue(MarkdownEditing.sameText("a", "a"))
        XCTAssertFalse(MarkdownEditing.sameText("\u{E9}", "e\u{301}"))
    }

    // The input system's replacement range decides, not the selection
    func testCompositionUsesTheInputSystemsReplacementRange() {
        let source = "![[a.png|X]]![[b.png|X]]Z"
        let (controller, window) = editor(source, allowed: nil)
        defer { controller.finishEditingSession(); window.close() }
        controller.imagesEnabled = true
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "🖼 X🖼 XZ")
        let first = NSRange(location: 0, length: ("🖼 X" as NSString).length)
        view.setSelectedRange(NSRange(location: first.length, length: first.length))
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: first)
        view.insertText("", replacementRange: view.markedRange())
        checkUndo(controller, from: source, to: "![[b.png|X]]Z")
    }

    // Flags off, a native edit that touches no image goes through as before
    func testFlagOffNativeEditBesideFormattingIsNotRefused() {
        let source = "**a**a"
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.render)
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "aa")
        var rejected: String?
        controller.onEditRejected = { rejected = $0 }
        view.textStorage?.replaceCharacters(in: NSRange(location: 1, length: 1), with: "")
        controller.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        same(controller.text, "**a**")
        XCTAssertNil(rejected)
    }

    // One parsed truth for a standard link's destination and span
    func testBalancedParenthesesLinkRendersOpensAndReportsTheWholeDestination() throws {
        let source = "A [x](https://e.test/a(b)c \"Title\") B"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "A x B")
        let index = (view.string as NSString).range(of: "x").location
        XCTAssertEqual(view.textStorage?.attribute(.link, at: index, effectiveRange: nil) as? URL, URL(string: "https://e.test/a(b)c"))
        var opened: MarkdownEditorLink?
        controller.onOpenLink = { link, _ in opened = link; return true }
        XCTAssertTrue(controller.textView(view, clickedOnLink: URL(string: "https://e.test/a(b)c")!, at: index))
        XCTAssertEqual(opened?.link.range, NSRange(location: 2, length: (source as NSString).length - 4))
        XCTAssertEqual(opened?.target, .standard(destination: "https://e.test/a(b)c"))
        XCTAssertEqual(controller.renderedLinks.first?.sourceRange, opened?.link.range)
    }

    // The title's own bytes survive a target change
    func testEditLinkKeepsATitleWithAnEscapedQuote() throws {
        let source = "[x](u \"a\\\"b\")"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.listsEditor.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        popover.targetField.stringValue = "v"
        popover.apply()
        checkUndo(controller, from: source, to: "[x](v \"a\\\"b\")")
    }

    // A new link is checked where it goes
    func testWrappingTextAfterABangIsRefusedRatherThanWritingAnImage() throws {
        let source = "!word here"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange((view.string as NSString).range(of: "word"))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        popover.targetField.stringValue = "u"
        popover.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(popover.applyButton.isEnabled)
        popover.apply()
        same(controller.text, source)
    }

    // Rebased parses answer links() too
    func testRebasedParsedSourceFindsLinks() {
        let text = "a [x](u) b"
        let rebased = MarkdownImageParser.ParsedSource(text, literalRanges: [], blockLiteralRanges: [], references: [])
        XCTAssertEqual(rebased.links(), MarkdownImageParser.links(in: text))
        XCTAssertEqual(rebased.links().count, 1)
    }

    // Exact identity at edit admission
    func testCanonicallyEqualEditsAreApplied() throws {
        let source = "caf\u{E9} [caf\u{E9}](u)"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: 3, length: 1))
        _ = view.pasteMarkdown(from: markdown("e\u{301}"))
        checkUndo(controller, from: source, to: "cafe\u{301} [caf\u{E9}](u)")
        controller.listsEditor.undoManager?.undo()

        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "caf", options: .backwards).location, length: 0))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        popover.textField.stringValue = "cafe\u{301}"
        popover.apply()
        checkUndo(controller, from: source, to: "caf\u{E9} [cafe\u{301}](u)")
    }

    // Lone surrogates
    func testSameTextComparesLoneSurrogatesExactly() {
        func bridged(_ units: [unichar]) -> String { NSString(characters: units, length: units.count) as String }
        XCTAssertFalse(MarkdownEditing.sameText(bridged([0x61, 0xD800]), bridged([0x61, 0xD801])))
        XCTAssertTrue(MarkdownEditing.sameText(bridged([0x61, 0xD800]), bridged([0x61, 0xD800])))
        XCTAssertFalse(MarkdownEditing.sameText(bridged([0xD800]), "\u{FFFD}"))
        XCTAssertTrue(MarkdownEditing.sameText("abc", bridged([0x61, 0x62, 0x63])))
    }

    // Hover follows a resolver refresh that only flips resolution
    func testHoverIsReadAgainWhenLinkResolutionRefreshes() throws {
        final class Flag: @unchecked Sendable { var value = false }
        let unresolved = Flag()
        let (controller, window) = editor("See [[Page]] now")
        defer { controller.finishEditingSession(); window.close() }
        controller.linkResolver = { _ in MarkdownResolvedLink(url: URL(string: "test://page")!, isUnresolved: unresolved.value) }
        controller.refreshLinks()
        let view = controller.listsEditor
        var reports: [MarkdownEditorLinkHover?] = []
        controller.onHoverLink = { reports.append($0) }
        let range = (view.string as NSString).range(of: "Page")
        let rect = try XCTUnwrap(view.boundingRect(for: NSRange(location: range.location + 1, length: 1)))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        controller.updateLinkHover(at: point)
        XCTAssertEqual(reports.last??.link.isUnresolved, false)
        unresolved.value = true
        controller.refreshLinks()
        controller.updateLinkHover(at: point)
        XCTAssertEqual(reports.last??.link.isUnresolved, true)
    }
}
#endif
