//
//  LinkEditingEdgeCaseTests.swift
//  TorreyEditorTests
//
//  Edge cases of link editing: stale popovers and menu items, links whose real
//  span is longer than the tokenizer's, replacements that must reparse as what
//  was written, and per-link rendered spans for click and hover.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class LinkEditingEdgeCaseTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private func editor(_ source: String, editing: Bool = true) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.recognizesWikiLinks = true
        controller.allowsLinkEditing = editing
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(a.utf16.elementsEqual(b.utf16), "\(a.debugDescription) != \(b.debugDescription) \(message)", file: file, line: line)
    }

    private func caret(in controller: MacEditorViewController, at needle: String, offset: Int = 0) {
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: needle).location + offset, length: 0))
    }

    private func openEditor(_ controller: MacEditorViewController) throws -> LinkEditorViewController {
        XCTAssertTrue(controller.editLink())
        let popover = try XCTUnwrap(controller.linkEditor)
        popover.loadViewIfNeeded()
        return popover
    }

    // Stale popovers.
    func testNormalizationEditUnderAnOpenPopoverInvalidatesIt() throws {
        let source = "\u{E9} [x](https://a.test) Z"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        caret(in: controller, at: "x")
        let popover = try openEditor(controller)
        popover.targetField.stringValue = "https://b.test"
        // The precomposed é becomes e + combining acute through the Render input path.
        view.insertText("e\u{301}", replacementRange: NSRange(location: 0, length: 1))
        same(controller.text, "e\u{301} [x](https://a.test) Z")
        popover.apply()
        same(controller.text, "e\u{301} [x](https://a.test) Z", "a stale popover never writes")
        XCTAssertNil(controller.linkEditor)
    }

    // Stale popovers and menu items.
    func testStaleOrDisallowedMenuItemsDoNotValidate() throws {
        let source = "\u{E9} [docs](https://a.test)"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let range = (view.string as NSString).range(of: "docs")
        let rect = try XCTUnwrap(view.boundingRect(for: NSRange(location: range.location, length: 1)))
        let item = try XCTUnwrap(controller.editLinkMenuItem(at: NSPoint(x: rect.midX, y: rect.midY)))
        XCTAssertTrue(controller.validateMenuItem(item))
        view.insertText("e\u{301}", replacementRange: NSRange(location: 0, length: 1))
        XCTAssertFalse(controller.validateMenuItem(item), "normalization-only edit makes the item stale")

        let fresh = try XCTUnwrap(controller.editLinkMenuItem(at: NSPoint(x: rect.midX, y: rect.midY)))
        XCTAssertTrue(controller.validateMenuItem(fresh))
        controller.allowsLinkEditing = false
        XCTAssertFalse(controller.validateMenuItem(fresh))
        caret(in: controller, at: "docs")
        XCTAssertFalse(controller.editLink(), "editLink honors allowsLinkEditing")
    }

    // Links whose real span is longer than the tokenizer's.
    func testBalancedParenthesesAndTitlesUseTheParsersFullSpan() throws {
        for (source, target, text, expected) in [
            ("A [x](https://e.test/a(b)c \"Title\") B", "https://b.test", "x", "A [x](https://b.test \"Title\") B"),
            ("A [x](https://e.test/a(b)c \"Title\") B", "https://e.test/a(b)c", "y", "A [y](https://e.test/a(b)c \"Title\") B"),
            ("A [x](u \"a)b\") B", "u", "y", "A [y](u \"a)b\") B"),
            ("A [x](#sec) B", "#sec", "y", "A [y](#sec) B"),
        ] {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            caret(in: controller, at: "x")
            let popover = try openEditor(controller)
            popover.targetField.stringValue = target
            popover.textField.stringValue = text
            popover.apply()
            same(controller.text, expected, source)
            controller.listsEditor.undoManager?.undo()
            same(controller.text, source, "undo")
            controller.listsEditor.undoManager?.redo()
            same(controller.text, expected, "redo")
            controller.listsEditor.undoManager?.undo()

            caret(in: controller, at: "x")
            try openEditor(controller).remove()
            same(controller.text, "A x B", "remove: \(source)")
        }
    }

    // Link forms that are not offered.
    func testReferenceStyleAndAutolinksAreNotOffered() {
        for (source, needle) in [("A [x][id] B\n\n[id]: https://a.test", "x"), ("A <https://a.test> B", "a.test"), ("A https://a.test B", "a.test")] {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            caret(in: controller, at: needle, offset: 1)
            XCTAssertFalse(controller.editLink(), source)
        }
    }

    // Replacements must reparse as what was written.
    func testReplacementsThatWouldReparseAsSomethingElseAreRefused() throws {
        let source = "[[Page|Alias]] and [x](u) | x"
        let tokens = HighlightTokenizer(recognizesWikiLinks: true).tokens(in: source)
        let ns = source as NSString
        let wiki = try XCTUnwrap(MarkdownLinkEditing.link(containing: NSRange(location: 3, length: 0), in: source, tokens: tokens))
        XCTAssertNil(MarkdownLinkEditing.replacement(for: wiki, target: "#", text: "Alias"))
        XCTAssertNil(MarkdownLinkEditing.replacement(for: wiki, target: "Page\\", text: "Alias"))
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: wiki, target: "Page#Sec", text: "Alias"), "[[Page#Sec|Alias]]")
        let link = try XCTUnwrap(MarkdownLinkEditing.link(containing: NSRange(location: ns.range(of: "[x]").location + 1, length: 0),
                                                          in: source, tokens: tokens))
        // A trailing backslash would escape the closing parenthesis: it is encoded.
        XCTAssertEqual(MarkdownLinkEditing.replacement(for: link, target: "a\\", text: "x"), "[x](a%5C)")

        let (controller, window) = editor("Go [[Page|Alias]] now")
        defer { controller.finishEditingSession(); window.close() }
        caret(in: controller, at: "Alias", offset: 1)
        let popover = try openEditor(controller)
        popover.targetField.stringValue = "Page\\"
        popover.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(popover.applyButton.isEnabled)
        XCTAssertFalse(popover.messageLabel.isHidden, "the popover says why")
        XCTAssertFalse(popover.messageLabel.stringValue.isEmpty)
        popover.apply()
        same(controller.text, "Go [[Page|Alias]] now")
    }

    // Per-link rendered spans for click and hover.
    func testAdjacentLinksWithOneURLAreReportedSeparately() throws {
        let source = "[a](https://x.test)[b](https://x.test) end"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "ab end")
        var opened: [MarkdownEditorLink] = []
        controller.onOpenLink = { link, _ in opened.append(link); return true }
        let value = try XCTUnwrap(view.textStorage?.attribute(.link, at: 1, effectiveRange: nil))
        XCTAssertTrue(controller.textView(view, clickedOnLink: value, at: 1))
        XCTAssertEqual(opened.first?.renderedRange, NSRange(location: 1, length: 1))
        XCTAssertEqual(opened.first?.link.range, (source as NSString).range(of: "[b](https://x.test)"))
    }

    // Per-link rendered spans for click and hover.
    func testHoverFollowsASourceChangeUnderAStationaryPointer() throws {
        let first = "[a](https://one.test) [docs](https://two.test)"
        let (controller, window) = editor(first, editing: false)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        var reports: [MarkdownEditorLinkHover?] = []
        controller.onHoverLink = { reports.append($0) }
        let range = (view.string as NSString).range(of: "docs")
        let rect = try XCTUnwrap(view.boundingRect(for: NSRange(location: range.location + 1, length: 1)))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        controller.updateLinkHover(at: point)
        XCTAssertEqual(reports.last??.link.link.range, (first as NSString).range(of: "[docs](https://two.test)"))
        // Same rendered text, different source before the hovered link.
        let second = "[a](https://one.test/longer) [docs](https://two.test)"
        controller.text = second
        controller.updateLinkHover(at: point)
        XCTAssertEqual(reports.last??.link.link.range, (second as NSString).range(of: "[docs](https://two.test)"))
    }
}
#endif
