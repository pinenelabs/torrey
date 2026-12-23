import Foundation
@testable import TorreyEditor
import XCTest

final class ActiveFormatsTests: XCTestCase {
    private func formats(_ source: String, selecting text: String? = nil, at location: Int = 0) -> ActiveFormats {
        let selection = text.map { (source as NSString).range(of: $0) } ?? NSRange(location: location, length: 0)
        return MarkdownEditing.activeFormats(in: source, selection: selection)
    }

    func testParagraphAtTheInsertionPoint() {
        let cases: [(String, ActiveFormats.Paragraph?)] = [
            ("Plain", nil), ("", nil), ("# One", .heading(level: 1)), ("## Two", .heading(level: 2)), ("### Three", .heading(level: 3)),
            ("- [ ] Task", .checklist), ("- [x] Done", .checklist), ("  * Item", .bulletedList), ("12. Item", .numberedList),
            ("> Quote", .quote), ("#Tag", nil), ("-Dash", nil),
        ]
        for (source, expected) in cases {
            XCTAssertEqual(formats(source, at: source.utf16.count).paragraph, expected, source)
        }
    }

    func testASelectionHasAParagraphFormatOnlyWhenEveryLineWithTextDoes() {
        XCTAssertEqual(formats("- One\n\n- Two", selecting: "One\n\n- Two").paragraph, .bulletedList)
        XCTAssertNil(formats("- One\nTwo", selecting: "One\nTwo").paragraph)
        XCTAssertEqual(formats("- One\nTwo", selecting: "One\n").paragraph, .bulletedList, "The line after the break is not selected.")
    }

    func testInlineFormatsOfASelection() {
        XCTAssertEqual(formats("a **bold** b", selecting: "bold").inlineMarkers, ["**"])
        XCTAssertEqual(formats("a *it* b", selecting: "it").inlineMarkers, ["*"])
        XCTAssertEqual(formats("a ~~no~~ b", selecting: "no").inlineMarkers, ["~~"])
        XCTAssertEqual(formats("a `x` b", selecting: "x").inlineMarkers, ["`"])
        XCTAssertEqual(formats("a plain b", selecting: "plain").inlineMarkers, [])
        XCTAssertEqual(formats("**One**\n**Two**", selecting: "**One**\n**Two**").inlineMarkers, ["**"])
        XCTAssertEqual(formats("**One**\nTwo", selecting: "**One**\nTwo").inlineMarkers, [], "Only one of the lines is bold.")
        XCTAssertEqual(formats("**bold**", at: 4).inlineMarkers, [], "A caret has no selected style to remove.")
    }

    func testCodeBlockWinsOverItsContent() {
        let source = "Intro\n```\n# not a title\n```\nEnd"
        XCTAssertEqual(formats(source, at: 12), ActiveFormats(paragraph: .codeBlock))
        XCTAssertNil(formats(source, at: 0).paragraph)
        XCTAssertNil(formats(source, selecting: "title\n```\nEnd").paragraph)
        XCTAssertNil(formats("```\nunfinished", at: 6).paragraph)
        XCTAssertNil(formats("---\nx: |\n  ```\n  a\n  ```\n---\nBody", at: 28).paragraph)
    }

    /// What is on is what choosing it again removes.
    func testTogglingACodeBlockTwiceRestoresTheSource() {
        for newline in ["\n", "\r\n", "\r"] {
            let source = ["Intro", "One", "Two", "", "Next"].joined(separator: newline)
            for text in ["One", "ne" + newline + "Tw"] {
                let selection = (source as NSString).range(of: text)
                let on = MarkdownEditing.togglingCodeBlock(in: source, selection: selection)
                let fenced = (source as NSString).replacingCharacters(in: on.range, with: on.replacement)
                XCTAssertEqual((fenced as NSString).substring(with: on.selectionAfter!), text)
                XCTAssertEqual(MarkdownEditing.activeFormats(in: fenced, selection: on.selectionAfter!).paragraph, .codeBlock)
                let off = MarkdownEditing.togglingCodeBlock(in: fenced, selection: on.selectionAfter!)
                XCTAssertEqual((fenced as NSString).replacingCharacters(in: off.range, with: off.replacement), source)
                XCTAssertEqual(off.selectionAfter, selection)
            }
        }
    }

    func testTogglingACodeBlockKeepsMixedLineBreaks() {
        for source in ["a\rb\nc", "a\r\nb\rc\n", "a\nb\r\nc", "a\nb\n"] {
            let on = MarkdownEditing.togglingCodeBlock(in: source, selection: (source as NSString).range(of: "b"))
            let fenced = (source as NSString).replacingCharacters(in: on.range, with: on.replacement)
            let off = MarkdownEditing.togglingCodeBlock(in: fenced, selection: on.selectionAfter!)
            XCTAssertEqual((fenced as NSString).replacingCharacters(in: off.range, with: off.replacement), source, fenced.debugDescription)
        }
    }

    func testTogglingACodeBlockKeepsASelectionOfItsLastBreak() {
        for source in ["abc\r\ndef\r", "abc\ndef\r\n", "a\n", "a\n\nb\r"] {
            let all = NSRange(location: 0, length: source.utf16.count)
            for next in ["", "after"] {
                let on = MarkdownEditing.togglingCodeBlock(in: source + next, selection: all)
                let fenced = ((source + next) as NSString).replacingCharacters(in: on.range, with: on.replacement)
                let off = MarkdownEditing.togglingCodeBlock(in: fenced, selection: on.selectionAfter!)
                XCTAssertEqual((fenced as NSString).replacingCharacters(in: off.range, with: off.replacement), source + next)
                XCTAssertEqual(off.selectionAfter, all, fenced.debugDescription)
            }
        }
    }

    func testRemovingAnEmptyCodeBlockFromItsFenceLine() {
        let source = "A\n```\n```\nB"
        let change = MarkdownEditing.togglingCodeBlock(in: source, selection: NSRange(location: 3, length: 0))
        XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement), "A\n\nB")
        XCTAssertEqual(change.selectionAfter, NSRange(location: 2, length: 0))
    }
}

#if os(macOS)
import AppKit

@MainActor
final class FormatMenuEditorTests: XCTestCase {
    func testEveryFormatTurnsOnAndOffFromTheMenuInEveryMode() {
        let paragraphs: [(ActiveFormats.Paragraph, (EditorActions) -> Void)] = [
            (.heading(level: 1), { $0.toggleHeading(1) }), (.heading(level: 2), { $0.toggleHeading(2) }),
            (.heading(level: 3), { $0.toggleHeading(3) }), (.checklist, { $0.toggleChecklist() }),
            (.bulletedList, { $0.toggleUnorderedList() }), (.numberedList, { $0.toggleOrderedList() }),
            (.quote, { $0.toggleBlockquoteLines() }), (.codeBlock, { $0.insertCodeBlock() }),
        ]
        let source = "Alpha\n\nBeta\n\nGamma"
        for mode in [EditorMode.render, .text, .highlight] {
            let controller = MacEditorViewController()
            controller.loadViewIfNeeded()
            controller.text = source
            controller.setMode(mode)
            defer { controller.finishEditingSession() }
            let actions = EditorActions(controller: controller)
            controller.goToSourceLocation(7)
            XCTAssertEqual(actions.activeFormats(), ActiveFormats(), "\(mode)")
            for (marker, toggle) in [("**", actions.toggleBold), ("*", actions.toggleItalic), ("~~", actions.toggleStrikethrough), ("`", actions.toggleInlineCode)] {
                toggle()
                XCTAssertTrue(actions.isTypingStyleActive(marker), "\(mode) \(marker)")
                XCTAssertEqual(controller.text == source, mode == .render)
                toggle()
                XCTAssertFalse(actions.isTypingStyleActive(marker), "\(mode) \(marker)")
                XCTAssertEqual(controller.text, source, "\(mode) \(marker)")
            }
            for (format, toggle) in paragraphs {
                toggle(actions)
                XCTAssertEqual(actions.activeFormats().paragraph, format, "\(mode)")
                toggle(actions)
                XCTAssertEqual(controller.text, source, "\(mode) \(format)")
            }
        }
    }

    /// Delimiters typed where a style was chosen and undone look the same, and stay.
    func testTypedDelimitersAreNotAStyleChosenAtTheCaret() throws {
        for mode in [EditorMode.text, .highlight] {
            let controller = MacEditorViewController()
            controller.loadViewIfNeeded()
            controller.text = "2  3"
            // The undo history is the window's.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            controller.setMode(mode)
            window.makeFirstResponder(controller.listsEditor)
            defer { controller.finishEditingSession(); window.close() }
            let actions = EditorActions(controller: controller), view = try XCTUnwrap(controller.textView)
            let undo = try XCTUnwrap(view.undoManager)
            controller.goToSourceLocation(2)
            actions.toggleItalic()
            XCTAssertEqual(controller.text, "2 ** 3")
            undo.undo()
            XCTAssertEqual(controller.text, "2  3")
            XCTAssertFalse(actions.isTypingStyleActive("*"))
            undo.redo()
            controller.goToSourceLocation(3)
            XCTAssertTrue(actions.isTypingStyleActive("*"), "Redo brings back the pair")
            undo.undo()
            view.insertText("**", replacementRange: NSRange(location: 2, length: 0))
            XCTAssertEqual(controller.text, "2 ** 3")
            controller.goToSourceLocation(3)
            XCTAssertFalse(actions.isTypingStyleActive("*"))
            actions.toggleItalic()
            XCTAssertEqual(controller.text, "2 **** 3")
            actions.toggleItalic()
            XCTAssertEqual(controller.text, "2 ** 3")
        }
    }

    /// A window that counts as the document's without being on screen.
    private final class DocumentWindow: NSWindow {
        override var canBecomeMain: Bool { true }
    }

    func testTypingWithTheMenuOpenClosesItOnceAndReachesTheDocument() throws {
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let document = DocumentWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let popover = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        for window in [document, popover, other] { window.isReleasedWhenClosed = false }
        defer { popover.parent?.removeChildWindow(popover); [popover, document, other].forEach { $0.close() } }
        let text = NSTextView(frame: frame)
        document.contentView = text
        document.addChildWindow(popover, ordered: .above)
        let menu = TypingResumer.MonitorView()
        popover.contentView = menu
        defer { menu.stop() }
        var closed = 0
        menu.dismiss = { closed += 1 }
        // With keyboard navigation, the popover's buttons hold the document window's focus.
        XCTAssertTrue(document.makeFirstResponder(nil))
        menu.focusEditor = { document.makeFirstResponder(text) }

        func press(_ characters: String, code: UInt16, in window: NSWindow) throws -> Bool {
            menu.resume(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        XCTAssertFalse(try press("\u{1B}", code: 53, in: popover), "Escape is the menu's")
        XCTAssertEqual(closed, 0)
        XCTAssertFalse(try press("x", code: 7, in: other), "Another window's")
        XCTAssertEqual(closed, 0)
        // A key can name either window, and fast typing still reaches the closing popover.
        XCTAssertTrue(try press("O", code: 31, in: document))
        XCTAssertTrue(try press("k", code: 40, in: popover))
        XCTAssertTrue(try press(" ", code: 49, in: popover))
        XCTAssertEqual(text.string, "Ok ")
        XCTAssertEqual(closed, 1)
    }

    func testKeysTheMenuKeeps() throws {
        func key(_ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code))
        }
        for navigation in [false, true] {
            XCTAssertTrue(FormatMenuKeys.belongsToMenu(try key(53), keyboardNavigation: navigation), "Escape")
            XCTAssertEqual(FormatMenuKeys.belongsToMenu(try key(48), keyboardNavigation: navigation), navigation, "Tab")
            XCTAssertFalse(FormatMenuKeys.belongsToMenu(try key(0), keyboardNavigation: navigation), "A letter")
            XCTAssertEqual(FormatMenuKeys.belongsToMenu(try key(49), keyboardNavigation: navigation), navigation, "Space")
        }
    }
}
#endif
