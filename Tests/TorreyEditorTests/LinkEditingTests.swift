//
//  LinkEditingTests.swift
//  TorreyEditorTests
//
//  Finding links in source and writing their replacements
//  (`MarkdownLinkEditing`), and the editor's opt-in link interaction:
//  `onOpenLink`, ⌥-click caret placement, `onHoverLink`, and Edit Link
//  (⌘K, the context menu, Apply, Remove Link, Undo).
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class LinkEditingTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // MARK: - Plain functions

    private func link(in source: String, at needle: String, offset: Int = 0, wiki: Bool = true) -> MarkdownLinkSpan? {
        let tokens = HighlightTokenizer(recognizesWikiLinks: wiki).tokens(in: source)
        let location = (source as NSString).range(of: needle).location + offset
        return MarkdownLinkEditing.link(containing: NSRange(location: location, length: 0), in: source, tokens: tokens)
    }

    func testFindsEachLinkFormWithItsSourceRanges() throws {
        let source = "See [the docs](https://example.com/a \"Title\") and [[Alex Morgan|Alex]] or [[Notes]] at https://x.org now."
        let ns = source as NSString

        let standard = try XCTUnwrap(link(in: source, at: "docs"))
        XCTAssertEqual(standard.form, .standard)
        XCTAssertEqual(standard.range, ns.range(of: "[the docs](https://example.com/a \"Title\")"))
        XCTAssertEqual(standard.target, "https://example.com/a")
        XCTAssertEqual(standard.text, "the docs")
        XCTAssertEqual(ns.substring(with: standard.displayRange), "the docs")
        XCTAssertEqual(standard.linkTarget, .standard(destination: "https://example.com/a"))
        XCTAssertFalse(standard.isInTable)

        let aliased = try XCTUnwrap(link(in: source, at: "|Alex]]", offset: 2))
        XCTAssertEqual(aliased.form, .wiki)
        XCTAssertEqual(aliased.range, ns.range(of: "[[Alex Morgan|Alex]]"))
        XCTAssertEqual(aliased.target, "Alex Morgan")
        XCTAssertEqual(aliased.text, "Alex")
        XCTAssertEqual(aliased.linkTarget, .wiki(raw: "Alex Morgan|Alex", target: "Alex Morgan", fragment: nil, alias: "Alex"))

        let plain = try XCTUnwrap(link(in: source, at: "Notes"))
        XCTAssertEqual(plain.target, "Notes")
        XCTAssertNil(plain.text)

        let auto = try XCTUnwrap(link(in: source, at: "x.org"))
        XCTAssertEqual(auto.form, .autolink)
        XCTAssertEqual(auto.target, "https://x.org")

        // Edges count as inside; plain prose holds no link; wikilinks need the flag.
        XCTAssertEqual(link(in: source, at: "[the docs]")?.form, .standard)
        XCTAssertNil(link(in: source, at: "See"))
        XCTAssertNil(link(in: source, at: "Notes", wiki: false))
    }

    func testWikiLinkInTableKeepsEscapedSeparatorAndFragment() throws {
        let table = "| Who | Where |\n|---|---|\n| [[Sam\\|Sammy]] | [[a/b/Page.md#Sec]] |"
        let sam = try XCTUnwrap(link(in: table, at: "Sammy"))
        XCTAssertTrue(sam.isInTable)
        XCTAssertEqual(sam.target, "Sam")
        XCTAssertEqual(sam.text, "Sammy")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: sam, target: "Sam", text: "Sam S"), "[[Sam\\|Sam S]]")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: sam, target: "Sam", text: "a|b"), "[[Sam\\|a\\|b]]")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: sam, target: "Sam", text: ""), "[[Sam]]")
        XCTAssertEqual(MarkdownLinkEditing.removingLink(sam, in: table), "Sammy")

        let page = try XCTUnwrap(link(in: table, at: "Page.md"))
        XCTAssertEqual(page.target, "a/b/Page.md#Sec")
        XCTAssertNil(page.text)
        XCTAssertEqual(MarkdownLinkEditing.removingLink(page, in: table), "Page")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: page, target: "a/b/Page.md#Sec", text: "There"),
                       "[[a/b/Page.md#Sec\\|There]]")
    }

    func testWikiReplacementsForEveryForm() throws {
        let source = "[[Page]] and [[Alex Morgan|Alex]] and [[Esc\\|Aped]]"
        let page = try XCTUnwrap(link(in: source, at: "Page"))
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: page, target: "Other Page", text: ""), "[[Other Page]]")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: page, target: "Page", text: "Shown"), "[[Page|Shown]]")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: page, target: "  Page  ", text: "  "), "[[Page]]")
        let alex = try XCTUnwrap(link(in: source, at: "|Alex", offset: 1))
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: alex, target: "Alex Morgan", text: ""), "[[Alex Morgan]]")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: alex, target: "Alex Morgan", text: "A|B"), "[[Alex Morgan|A|B]]")
        // A prose link written with `\|` keeps writing it.
        let escaped = try XCTUnwrap(link(in: source, at: "Aped"))
        XCTAssertEqual(escaped.target, "Esc")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: escaped, target: "Esc", text: "New"), "[[Esc\\|New]]")
        // What a wikilink cannot hold.
        for (target, text) in [("", "x"), ("a|b", ""), ("a]b", ""), ("a[b", ""), ("a\nb", ""), ("ok", "a]]b"), ("ok", "a\nb")] {
            XCTAssertNil(MarkdownLinkEditing.replacement(for: page, target: target, text: text), "\(target) / \(text)")
        }
        XCTAssertEqual(MarkdownLinkEditing.removingLink(alex, in: source), "Alex")
        XCTAssertEqual(MarkdownLinkEditing.removingLink(page, in: source), "Page")
    }

    func testStandardReplacementsKeepWrittenDestinationAndEscape() throws {
        let source = "A [link](<my file.md> 'T') and | x"
        let written = try XCTUnwrap(link(in: source, at: "link"))
        XCTAssertEqual(written.target, "my file.md")
        // An unchanged target keeps its bytes and title; a new one is encoded and keeps the title.
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: written, target: "my file.md", text: "Doc"), "[Doc](<my file.md> 'T')")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: written, target: "notes (1).md", text: "Doc"), "[Doc](notes%20%281%29.md 'T')")
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: written, target: "https://x.y", text: ""), "[https://x.y](https://x.y 'T')")
        XCTAssertNil(MarkdownLinkEditing.replacement(for: written, target: "", text: "Doc"))
        XCTAssertNil(MarkdownLinkEditing.replacement(for: written, target: "u", text: "a]b"))
        XCTAssertNil(MarkdownLinkEditing.replacement(for: written, target: "u", text: "two\nlines"))
        XCTAssertEqual(MarkdownLinkEditing.removingLink(written, in: source), "link")

        let table = "| A |\n|---|\n| [**bold**](u) |"
        let cell = try XCTUnwrap(link(in: table, at: "bold"))
        XCTAssertTrue(cell.isInTable)
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: cell, target: "v|w", text: "a|b"), "[a\\|b](v\\|w)")
        XCTAssertEqual(MarkdownLinkEditing.removingLink(cell, in: table), "**bold**")

        XCTAssertEqual(MarkdownLinkEditing.newLink(text: "word", target: "https://a.b/c d", inTable: false), "[word](https://a.b/c%20d)")
        XCTAssertEqual(MarkdownLinkEditing.newLink(text: "a|b", target: "u", inTable: true), "[a\\|b](u)")
        XCTAssertNil(MarkdownLinkEditing.newLink(text: "w", target: " ", inTable: false))
        // Autolinks are found but have no text to edit.
        let auto = try XCTUnwrap(link(in: "go <https://a.b> now", at: "a.b"))
        XCTAssertEqual(auto.target, "https://a.b")
        XCTAssertNil(MarkdownLinkEditing.replacement(for: auto, target: "https://c.d", text: "x"))
    }

    // MARK: - Editor

    private func editor(_ source: String, mode: EditorMode = .render, editing: Bool = true,
                        resolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)? = nil) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.recognizesWikiLinks = true
        controller.linkResolver = resolver
        controller.allowsLinkEditing = editing
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private static let resolver: @Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink? = { target in
        switch target {
        case .standard(let destination): return URL(string: destination).map { MarkdownResolvedLink(url: $0) }
        case .wiki(_, let page, _, _):
            let known = page == "Alex Morgan"
            let path = page.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page
            return MarkdownResolvedLink(url: URL(string: "test://page/\(path)")!, isUnresolved: !known)
        }
    }

    private func point(of needle: String, in view: MacEditorTextView, offset: Int = 0) throws -> NSPoint {
        let range = (view.string as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, needle)
        let rect = try XCTUnwrap(view.boundingRect(for: NSRange(location: range.location + offset, length: 1)))
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    func testOnOpenLinkReceivesStandardResolvedAndUnresolvedWikiLinks() throws {
        let source = "🌿 Read [docs](https://example.com) about [[Alex Morgan|Alex]] and [[Missing Page]]."
        let (controller, window) = editor(source, resolver: Self.resolver)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "🌿 Read docs about Alex and Missing Page.")

        var opened: [(MarkdownEditorLink, NSEvent?)] = []
        controller.onOpenLink = { link, event in opened.append((link, event)); return true }
        let shown = view.string as NSString
        for needle in ["docs", "Alex", "Missing Page"] {
            let index = shown.range(of: needle).location + 1
            let value = try XCTUnwrap(view.textStorage?.attribute(.link, at: index, effectiveRange: nil))
            XCTAssertTrue(controller.textView(view, clickedOnLink: value, at: index), needle)
        }
        XCTAssertEqual(opened.count, 3)
        XCTAssertEqual(opened[0].0.url, URL(string: "https://example.com"))
        XCTAssertEqual(opened[0].0.target, .standard(destination: "https://example.com"))
        XCTAssertEqual(opened[0].0.renderedRange, shown.range(of: "docs"))
        XCTAssertFalse(opened[0].0.isUnresolved)
        XCTAssertEqual(opened[1].0.url, URL(string: "test://page/Alex%20Morgan"))
        XCTAssertEqual(opened[1].0.link.target, "Alex Morgan")
        XCTAssertEqual(opened[1].0.link.range, (source as NSString).range(of: "[[Alex Morgan|Alex]]"))
        XCTAssertFalse(opened[1].0.isUnresolved)
        XCTAssertEqual(opened[2].0.target, .wiki(raw: "Missing Page", target: "Missing Page", fragment: nil, alias: nil))
        XCTAssertTrue(opened[2].0.isUnresolved, "an unresolved wikilink still reaches the host")
        XCTAssertEqual(controller.text, source, "opening never edits")

        // Without the callback and outside the rendered modes the delegate is as before.
        controller.setMode(.text)
        XCTAssertFalse(controller.textView(view, clickedOnLink: URL(string: "https://example.com")!, at: 0))
    }

    func testHostLinkPolicyWhenRenderedTextHasNoSourceSpan() throws {
        // The tokenizer styles the escaped label but CommonMark has no inline link there.
        let (controller, window) = editor(#"\[label](https://example.test) and [other](https://example.org)"#)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        var opened: [URL] = []
        var reported: [URL] = []
        func click(_ label: String) throws {
            let index = (view.string as NSString).range(of: label).location
            guard index != NSNotFound else { return XCTFail("Missing label") }
            let value = try XCTUnwrap(view.textStorage?.attribute(.link, at: index, effectiveRange: nil))
            XCTAssertTrue(controller.handleLinkClick(value, at: index) { opened.append($0) })
        }
        let unmapped = try XCTUnwrap(URL(string: "https://example.test"))
        let mapped = try XCTUnwrap(URL(string: "https://example.org"))
        controller.onOpenLink = { payload, _ in reported.append(payload.url); return true }
        try click("label")
        XCTAssertTrue(reported.isEmpty)
        XCTAssertTrue(opened.isEmpty)
        try click("other")
        XCTAssertEqual(reported, [mapped])
        XCTAssertTrue(opened.isEmpty)

        controller.onOpenLink = { payload, _ in reported.append(payload.url); return false }
        try click("label")
        try click("other")
        XCTAssertEqual(reported, [mapped, mapped])
        XCTAssertEqual(opened, [mapped])

        controller.onOpenLink = nil
        try click("label")
        try click("other")
        XCTAssertEqual(opened, [mapped, unmapped, mapped])
    }

    func testOptionClickPlacesCaretWithoutFollowing() throws {
        let source = "Read [docs](https://example.com) and [[Alex Morgan|Alex]] now"
        let (controller, window) = editor(source, resolver: Self.resolver)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        var opened = 0
        controller.onOpenLink = { _, _ in opened += 1; return true }
        for needle in ["docs", "Alex"] {
            let target = try point(of: needle, in: view, offset: 2)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(target, to: nil),
                                                         modifierFlags: .option, timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            view.mouseDown(with: event)
            let selection = view.selectedRange()
            XCTAssertEqual(selection.length, 0)
            XCTAssertEqual(selection.location, view.characterIndexForInsertion(at: target), needle)
            let shown = (view.string as NSString).range(of: needle)
            XCTAssertTrue(NSLocationInRange(selection.location, NSRange(location: shown.location, length: shown.length + 1)), needle)
        }
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(controller.text, source)
        // Off the link, ⌥-click is AppKit's own (not intercepted).
        XCTAssertFalse(controller.placeCaretOnLink(at: try point(of: "Read", in: view)))
    }

    func testStableResolverReplacesOnlyTheHiddenLinkTarget() throws {
        let source = "Meet [[Alex Morgan|Alex]] here."
        let (controller, window) = editor(source, resolver: Self.resolver)
        defer { controller.finishEditingSession(); window.close() }
        controller.renderProviderRevision = .init(links: 1, images: 0, hasResolver: true)
        controller.refreshLinks()
        let view = controller.listsEditor
        let offset = (view.string as NSString).range(of: "Alex").location + 1
        func target() -> URL? { view.textStorage?.attribute(.link, at: offset, effectiveRange: nil) as? URL }
        let first = try XCTUnwrap(target())
        view.setSelectedRange(NSRange(location: offset, length: 0))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        popover.targetField.stringValue = "Other"
        popover.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        popover.apply()
        XCTAssertEqual(controller.text, "Meet [[Other|Alex]] here.")
        XCTAssertEqual(view.string, "Meet Alex here.")
        XCTAssertEqual(target()?.absoluteString, "test://page/Other")
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
        XCTAssertEqual(target(), first)
        view.undoManager?.redo()
        XCTAssertEqual(target()?.absoluteString, "test://page/Other")
    }

    func testEditLinkAppliesOneUndoableEditThroughTheHostBinding() throws {
        let source = "😀 Met [[Alex Morgan|Alex]] at [the cafe](https://cafe.example) today."
        let (controller, window) = editor(source, resolver: Self.resolver)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        var changes: [String] = []
        controller.onTextChange = { changes.append($0) }

        // ⌘K with the caret in the alias opens the popover on that wikilink.
        let alex = (view.string as NSString).range(of: "Alex")
        view.setSelectedRange(NSRange(location: alex.location + 2, length: 0))
        let commandK = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "k",
                                                      charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertTrue(view.performKeyEquivalent(with: commandK))
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        XCTAssertEqual(popover.targetField.stringValue, "Alex Morgan")
        XCTAssertEqual(popover.textField.stringValue, "Alex")
        XCTAssertEqual(popover.targetField.accessibilityLabel(), "Linked page")
        XCTAssertEqual(popover.textField.accessibilityLabel(), "Alias shown instead of the page name")

        popover.targetField.stringValue = "Alexandra Morgan"
        popover.textField.stringValue = "Alexandra"
        popover.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(popover.applyButton.isEnabled)
        popover.apply()
        let edited = source.replacingOccurrences(of: "[[Alex Morgan|Alex]]", with: "[[Alexandra Morgan|Alexandra]]")
        XCTAssertEqual(controller.text, edited)
        XCTAssertEqual(changes.last, edited, "the host's binding sees the edit")
        XCTAssertNil(controller.linkEditor)
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
        view.undoManager?.redo()
        XCTAssertEqual(controller.text, edited)
        view.undoManager?.undo()

        // Clearing the alias writes `[[Target]]`.
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "Alex").location, length: 0))
        XCTAssertTrue(controller.editLink())
        let clear = try XCTUnwrap(controller.linkEditor)
        clear.loadViewIfNeeded()
        clear.textField.stringValue = ""
        clear.apply()
        XCTAssertEqual(controller.text, source.replacingOccurrences(of: "[[Alex Morgan|Alex]]", with: "[[Alex Morgan]]"))
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)

        // Remove Link leaves the display text.
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "cafe").location, length: 2))
        XCTAssertTrue(controller.editLink())
        let remove = try XCTUnwrap(controller.linkEditor)
        remove.loadViewIfNeeded()
        XCTAssertEqual(remove.targetField.accessibilityLabel(), "Link address")
        remove.remove()
        XCTAssertEqual(controller.text, source.replacingOccurrences(of: "[the cafe](https://cafe.example)", with: "the cafe"))
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)

        // An invalid value cannot be applied.
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "cafe").location, length: 0))
        XCTAssertTrue(controller.editLink())
        let invalid = try XCTUnwrap(controller.linkEditor)
        invalid.loadViewIfNeeded()
        invalid.targetField.stringValue = ""
        invalid.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(invalid.applyButton.isEnabled)
        invalid.apply()
        XCTAssertEqual(controller.text, source)
        invalid.cancel()
        XCTAssertNil(controller.linkEditor)
    }

    func testEditLinkInGridTableWritesEscapedPipeForm() throws {
        let source = "| Who | Note |\n|---|---|\n| [[Sam\\|Sammy]] | hi |"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "Sammy").location + 1, length: 0))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        XCTAssertEqual(popover.targetField.stringValue, "Sam")
        popover.textField.stringValue = "Sam | S"
        popover.apply()
        XCTAssertEqual(controller.text, source.replacingOccurrences(of: "[[Sam\\|Sammy]]", with: "[[Sam\\|Sam \\| S]]"))
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testEditLinkWrapsPlainSelectionAndWorksFromSourceModes() throws {
        let source = "Plain words here and [x](y)."
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange((view.string as NSString).range(of: "words"))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        XCTAssertTrue(popover.removeButton.isHidden)
        XCTAssertEqual(popover.textField.stringValue, "words")
        popover.targetField.stringValue = "https://w.example"
        popover.apply()
        XCTAssertEqual(controller.text, "Plain [words](https://w.example) here and [x](y).")
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)

        // A selection crossing a link, or an empty caret in prose, opens nothing.
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "and").location, length: 5))
        XCTAssertFalse(controller.editLink())
        view.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertFalse(controller.editLink())

        // In Text mode ⌘K edits from the source range.
        controller.setMode(.text)
        view.setSelectedRange(NSRange(location: (source as NSString).range(of: "[x]").location + 1, length: 0))
        XCTAssertTrue(controller.editLink())
        let source2 = try XCTUnwrap(controller.linkEditor)
        source2.loadViewIfNeeded()
        source2.targetField.stringValue = "z"
        source2.apply()
        XCTAssertEqual(controller.text, "Plain words here and [x](z).")

        // Read-only: nothing opens.
        controller.isEditable = false
        XCTAssertFalse(controller.editLink())
    }

    func testLinkEditingIsInertWhenNotAllowed() throws {
        let source = "Read [docs](https://example.com)"
        let (controller, window) = editor(source, editing: false)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertNil(view.onOptionClick)
        XCTAssertNil(view.onEditLinkShortcut)
        XCTAssertNil(view.linkContextMenuItem)
        XCTAssertNil(view.onLinkHoverPoint)
        let commandK = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "k",
                                                      charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertFalse(view.performKeyEquivalent(with: commandK))
        XCTAssertNil(controller.linkEditor)
        let target = try point(of: "docs", in: view)
        let right = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(target, to: nil), modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        XCTAssertFalse(view.menu(for: right)?.items.contains { $0.title == "Edit Link…" } ?? false)

        controller.allowsLinkEditing = true
        let item = try XCTUnwrap(view.menu(for: right)?.items.first { $0.title == "Edit Link…" })
        XCTAssertTrue(controller.validateMenuItem(item))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertNotNil(controller.linkEditor)
        controller.isEditable = false
        XCTAssertFalse(controller.validateMenuItem(item))
    }

    func testHoverReportsLinkRectOnceAndNilOffLinkWithoutLeakingTrackingAreas() throws {
        let source = "Hover [docs](https://example.com) and [[Alex Morgan|Alex]] plain"
        let (controller, window) = editor(source, editing: false, resolver: Self.resolver)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let baseline = view.trackingAreas.count
        var reports: [MarkdownEditorLinkHover?] = []
        controller.onHoverLink = { reports.append($0) }
        XCTAssertNotNil(view.onLinkHoverPoint)
        XCTAssertEqual(view.trackingAreas.count, baseline + 1)
        for _ in 0..<3 { view.updateTrackingAreas() }
        XCTAssertEqual(view.trackingAreas.count, baseline + 1, "one hover area, replaced not added")

        controller.updateLinkHover(at: try point(of: "docs", in: view))
        controller.updateLinkHover(at: try point(of: "docs", in: view, offset: 2))
        XCTAssertEqual(reports.count, 1, "one report per link")
        guard reports.count == 1 else { return }
        let docs = try XCTUnwrap(reports[0])
        XCTAssertEqual(docs.link.url, URL(string: "https://example.com"))
        XCTAssertTrue(docs.view === view)
        XCTAssertEqual(docs.rect, view.boundingRect(for: (view.string as NSString).range(of: "docs")))

        controller.updateLinkHover(at: try point(of: "Alex", in: view))
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports[1]?.link.link.target, "Alex Morgan")
        controller.updateLinkHover(at: try point(of: "plain", in: view))
        XCTAssertEqual(reports.count, 3)
        XCTAssertNil(reports[2])
        controller.updateLinkHover(at: nil)
        XCTAssertEqual(reports.count, 3, "no repeated nil")

        // Leaving Render reports nothing under the pointer; unsetting removes the hook and its area.
        controller.updateLinkHover(at: try point(of: "docs", in: view))
        XCTAssertEqual(reports.count, 4)
        controller.setMode(.text)
        controller.updateLinkHover(at: try point(of: "docs", in: view))
        XCTAssertEqual(reports.count, 5)
        XCTAssertNil(reports[4])
        controller.onHoverLink = nil
        XCTAssertNil(view.onLinkHoverPoint)
        XCTAssertEqual(view.trackingAreas.count, baseline)
    }

    func testMarkdownEditorViewPassesLinkHooks() throws {
        var text = "Read [docs](https://example.com)"
        var opened: MarkdownEditorLink?
        var captured: MacEditorViewController?
        let view = MarkdownEditorView(text: Binding(get: { text }, set: { text = $0 }), mode: .render,
                                      recognizesWikiLinks: true, allowsLinkEditing: true,
                                      onOpenLink: { link, _ in opened = link; return true },
                                      onHoverLink: { _ in }, ready: { captured = $0 })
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
        XCTAssertTrue(controller.allowsLinkEditing)
        XCTAssertNotNil(controller.onHoverLink)
        let editor = controller.listsEditor
        let index = (editor.string as NSString).range(of: "docs").location
        let value = try XCTUnwrap(editor.textStorage?.attribute(.link, at: index, effectiveRange: nil))
        XCTAssertTrue(controller.textView(editor, clickedOnLink: value, at: index))
        XCTAssertEqual(opened?.link.target, "https://example.com")

        editor.setSelectedRange(NSRange(location: index, length: 0))
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        popover.textField.stringValue = "the docs"
        popover.apply()
        XCTAssertEqual(text, "Read [the docs](https://example.com)")
    }
}
#endif
