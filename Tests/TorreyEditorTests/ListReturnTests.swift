import Foundation
import XCTest
import TorreyEditor

final class ListReturnTests: XCTestCase {
    private let prefixes = ["- ", "* ", "+ ", "9. ", "12) ", "- [ ] ", "- [x] ", "  - ", "\t- ", "  - [X] "]

    private func apply(_ source: String, _ selection: NSRange, _ kind: InputRules.ListReturnKind,
                       file: StaticString = #filePath, line: UInt = #line) throws -> (String, NSRange) {
        let edit = try XCTUnwrap(InputRules.listReturnEdit(source: source, selection: selection, kind: kind, moveItemAtMarker: true), file: file, line: line)
        return ((source as NSString).replacingCharacters(in: edit.replaceRange, with: edit.replacement), edit.selectionAfter)
    }

    func testReturnAtEveryMarkerColumnMovesNonemptyItemWithoutRenumbering() throws {
        for prefix in prefixes {
            for before in ["", "Before\n"] {
                let source = before + prefix + "😀 text\n7. Later"
                for column in 0...prefix.utf16.count {
                    let caret = before.utf16.count + column
                    let (result, selection) = try apply(source, NSRange(location: caret, length: 0), .paragraph)
                    XCTAssertEqual(result, before + "\n" + prefix + "😀 text\n7. Later")
                    XCTAssertEqual(selection, NSRange(location: caret + 1, length: 0))
                    let change = MarkdownEditing.returnChange(in: source, selection: NSRange(location: caret, length: 0), moveItemAtMarker: true)
                    XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement), result)
                    XCTAssertEqual(change.selectionAfter, selection)
                }
            }
        }
    }

    func testReturnInContentContinuesEveryListKind() throws {
        let next = ["- ", "* ", "+ ", "10. ", "13) ", "- [ ] ", "- [ ] ", "  - ", "\t- ", "  - [ ] "]
        for (prefix, continuation) in zip(prefixes, next) {
            let caret = prefix.utf16.count + 2
            let (result, selection) = try apply(prefix + "😀 text", NSRange(location: caret, length: 0), .paragraph)
            XCTAssertEqual(result, prefix + "😀\n" + continuation + " text")
            XCTAssertEqual(selection.location, caret + 1 + continuation.utf16.count)
        }
    }

    func testDefaultListsReturnPreservesRowSplitAtMarkerEnd() throws {
        for (marker, next) in [("- ", "- "), ("9. ", "10. "), ("12) ", "13) "),
                               ("- [x] ", "- [ ] "), ("  - ", "  - ")] {
            let before = "Before\n"
            let source = before + marker + "One\nAfter"
            let caret = before.utf16.count + marker.utf16.count
            let change = MarkdownEditing.returnChange(in: source, selection: NSRange(location: caret, length: 0))
            XCTAssertNil(change.selectionAfter)
            XCTAssertEqual(change, MarkdownEditing.returnChange(in: source, selection: NSRange(location: caret, length: 0),
                                                                 moveItemAtMarker: false))
            XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement),
                           before + marker + "\n" + next + "One\nAfter")
            let selection = change.selectionAfter ?? NSRange(location: change.range.location + change.replacement.utf16.count, length: 0)
            XCTAssertEqual(selection, NSRange(location: caret + 1 + next.utf16.count, length: 0))
            let helper = try XCTUnwrap(InputRules.listReturnEdit(source: source, selection: NSRange(location: caret, length: 0), kind: .paragraph))
            XCTAssertEqual(helper.replaceRange, change.range)
            XCTAssertEqual(helper.replacement, change.replacement)
            XCTAssertEqual(helper.selectionAfter, selection)

            let empty = MarkdownEditing.returnChange(in: marker, selection: NSRange(location: marker.utf16.count, length: 0))
            XCTAssertEqual((marker as NSString).replacingCharacters(in: empty.range, with: empty.replacement), "")
        }
        let selection = NSRange(location: 6, length: 0)
        let fenced = MarkdownEditing.returnChange(in: "```\n- One\n```", selection: selection)
        XCTAssertEqual(fenced, .init(range: selection, replacement: "\n"))
    }

    func testChangeSelectionIsOptionalForExistingCallers() {
        let change = MarkdownEditing.Change(range: NSRange(location: 0, length: 0), replacement: "Text")
        XCTAssertNil(change.selectionAfter)
        let selection = NSRange(location: 2, length: 0)
        let selected = MarkdownEditing.Change(range: change.range, replacement: change.replacement, selectionAfter: selection)
        XCTAssertEqual(selected.selectionAfter, selection)
        XCTAssertNotEqual(change, selected)
    }

    func testEmptyItemsExitAtEveryColumnAndDocumentPosition() throws {
        for prefix in prefixes + ["- [ ]"] {
            for (before, after) in [("", "\nAfter"), ("Before\n", "\nAfter"), ("Before\n", ""), ("", "")] {
                for column in 0...prefix.utf16.count {
                    let (result, selection) = try apply(before + prefix + after,
                        NSRange(location: before.utf16.count + column, length: 0), .paragraph)
                    XCTAssertEqual(result, before + after)
                    XCTAssertEqual(selection, NSRange(location: before.utf16.count, length: 0))
                }
            }
        }
    }

    func testSoftBreakAtEveryColumnAndEmptyItemKeepsMarkerAndIndent() throws {
        for prefix in prefixes {
            let indent = String(prefix.prefix(while: { $0 == " " || $0 == "\t" }))
            let continuation = indent + String(repeating: " ", count: prefix.utf16.count - indent.utf16.count)
            for body in ["", "Words"] {
                let source = prefix + body
                for column in 0...source.utf16.count {
                    let (result, selection) = try apply(source, NSRange(location: column, length: 0), .softBreak)
                    let insertion = "  \n" + continuation
                    XCTAssertEqual(result, (source as NSString).replacingCharacters(in: NSRange(location: column, length: 0), with: insertion))
                    XCTAssertEqual(selection.location, column + insertion.utf16.count)
                }
            }
        }
    }

    func testContinuationRepeatsIndentAndWhitespaceOnlyLineLeavesItem() throws {
        for prefix in prefixes {
            let indent = String(prefix.prefix(while: { $0 == " " || $0 == "\t" }))
            let hanging = indent + String(repeating: " ", count: prefix.utf16.count - indent.utf16.count)
            let first = try apply(prefix + "One", NSRange(location: prefix.utf16.count + 3, length: 0), .softBreak)
            let typed = first.0 + "Two"
            let second = try apply(typed, NSRange(location: typed.utf16.count, length: 0), .softBreak)
            XCTAssertEqual(second.0, prefix + "One  \n" + hanging + "Two  \n" + hanging)
            let exit = try apply(second.0, second.1, .softBreak)
            XCTAssertEqual(exit.0, prefix + "One  \n" + hanging + "Two  \n\n")
            let normal = MarkdownEditing.returnChange(in: typed, selection: NSRange(location: typed.utf16.count, length: 0))
            XCTAssertEqual(normal.replacement, "\n")
        }
        let source = "- One\n  \nAfter"
        let result = try apply(source, NSRange(location: 7, length: 0), .softBreak)
        XCTAssertEqual(result.0, "- One\n\n\nAfter")
    }

    func testContinuationUsesNearestListAndStopsAtBlankOrFence() throws {
        for source in ["Plain", "> Quote", "- One\n\n  Detached", "- One\n unindented", "```\n- One\n```\n  Outside", "~~~\n- One", "```\n- [ ] One", "```\n1. One"] {
            let result = try apply(source, NSRange(location: source.utf16.count, length: 0), .softBreak)
            XCTAssertEqual(result.0, source + "\n")
        }
        let source = "- One\n  - Child\n    Continuation"
        XCTAssertEqual(try apply(source, NSRange(location: source.utf16.count, length: 0), .softBreak).0, source + "  \n    ")
        for marker in ["- ", "1. ", "- [ ] "] {
            let source = "```\n" + marker + "Item\n```"
            for column in 0...marker.utf16.count {
                let selection = NSRange(location: 4 + column, length: 0)
                let change = MarkdownEditing.returnChange(in: source, selection: selection, moveItemAtMarker: true)
                XCTAssertEqual(change, .init(range: selection, replacement: "\n"))
            }
        }
    }

    func testSelectionIsDeletedBeforeRuleIncludingAcrossItems() throws {
        for kind in [InputRules.ListReturnKind.paragraph, .softBreak] {
            let source = "- One\n- Two"
            let selection = NSRange(location: 2, length: 6)
            let result = try apply(source, selection, kind)
            XCTAssertEqual(result.0, kind == .paragraph ? "\n- Two" : "-   \n  Two")
            XCTAssertEqual(result.1.location, kind == .paragraph ? 3 : 7)
        }
        XCTAssertEqual(try apply("- One", NSRange(location: 2, length: 3), .paragraph).0, "")
        XCTAssertEqual(try apply("- One", NSRange(location: 0, length: 2), .paragraph).0, "\nOne")
        XCTAssertEqual(try apply("- One\n  abc", NSRange(location: 8, length: 3), .softBreak).0, "- One\n\n")
        XCTAssertEqual(try apply("Plain", NSRange(location: 1, length: 3), .softBreak).0, "P\nn")
    }
}

#if os(macOS)
import AppKit

@MainActor final class ListReturnControllerTests: XCTestCase {
    private final class Counter: @unchecked Sendable { var value = 0 }

    private func editor(_ source: String, mode: EditorMode) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.recognizesFrontmatter = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(mode)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    // Start from a known visible word, then use the controller's public source
    // mapping to verify the selection. A rendered heading makes offsets differ.
    private func select(_ controller: MacEditorViewController, sourceOffset: Int, length: Int = 0) {
        controller.goToSourceLocation(sourceOffset)
        let view = controller.listsEditor
        let start = view.selectedRange().location
        view.setSelectedRange(NSRange(location: start, length: length))
        XCTAssertEqual(controller.sourceInsertionLocation, sourceOffset)
    }

    private func checkEdit(_ body: String, offset: Int, length: Int = 0, soft: Bool,
                           expected: String, caret: Int, mode: EditorMode,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let prefix = "# Heading\n\n"
        let source = prefix + body
        let (controller, window) = editor(source, mode: mode)
        defer { controller.finishEditingSession(); window.close() }
        // Selecting the known rendered word first exposes the raw editing block.
        let view = controller.listsEditor
        let word = (view.string as NSString).range(of: body.contains("One") ? "One" : "Heading")
        if word.location != NSNotFound { view.setSelectedRange(NSRange(location: word.location, length: 0)) }
        select(controller, sourceOffset: prefix.utf16.count + offset, length: length)
        let beforeSelection = view.selectedRange()
        let notifications = Counter()
        let observer = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: view, queue: nil) { _ in
            notifications.value += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        var changes = 0
        controller.onTextChange = { _ in changes += 1 }
        if soft {
            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))), file: file, line: line)
        } else {
            XCTAssertFalse(controller.textView(view, shouldChangeTextIn: view.selectedRange(), replacementString: "\n"), file: file, line: line)
        }
        XCTAssertEqual(controller.text, prefix + expected, file: file, line: line)
        XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + caret, file: file, line: line)
        XCTAssertEqual(view.selectedRange(), NSRange(location: view.string.utf16.count - (expected.utf16.count - caret), length: 0), file: file, line: line)
        XCTAssertEqual(changes, 1, file: file, line: line)
        XCTAssertEqual(notifications.value, 1, file: file, line: line)
        let afterSelection = view.selectedRange()
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(controller.text, source, file: file, line: line)
        XCTAssertEqual(view.selectedRange(), beforeSelection, file: file, line: line)
        undo.redo()
        XCTAssertEqual(controller.text, prefix + expected, file: file, line: line)
        XCTAssertEqual(view.selectedRange(), afterSelection, file: file, line: line)
    }

    func testReturnAcrossModesAndListKinds() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            for (marker, next) in [("- ", "- "), ("9. ", "10. "), ("- [x] ", "- [ ] "), ("  - ", "  - ")] {
                for column in [0, 1, marker.utf16.count] {
                    try checkEdit(marker + "One", offset: column, soft: false,
                                  expected: "\n" + marker + "One", caret: column + 1, mode: mode)
                }
                try checkEdit(marker + "One", offset: marker.utf16.count + 1, soft: false,
                              expected: marker + "O\n" + next + "ne", caret: marker.utf16.count + 2 + next.utf16.count, mode: mode)
                for column in [0, marker.utf16.count] {
                    try checkEdit(marker, offset: column, soft: false, expected: "", caret: 0, mode: mode)
                }
            }
            try checkEdit("- One\n  Two", offset: 11, soft: false, expected: "- One\n  Two\n", caret: 12, mode: mode)
            try checkEdit("- One\n- Two", offset: 2, length: 6, soft: false, expected: "\n- Two", caret: 3, mode: mode)
        }
    }

    func testSoftBreakAcrossModesAndContexts() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            for marker in ["- ", "3) ", "- [ ] ", "  - ", "\t- "] {
                let indent = String(marker.prefix(while: { $0 == " " || $0 == "\t" }))
                let hanging = indent + String(repeating: " ", count: marker.utf16.count - indent.utf16.count)
                let body = marker + "One"
                try checkEdit(body, offset: body.utf16.count, soft: true,
                              expected: body + "  \n" + hanging, caret: body.utf16.count + 3 + hanging.utf16.count, mode: mode)
                let continued = body + "  \n" + hanging + "Two"
                try checkEdit(continued, offset: continued.utf16.count, soft: true,
                              expected: continued + "  \n" + hanging, caret: continued.utf16.count + 3 + hanging.utf16.count, mode: mode)
            }
            for body in ["Plain", "> Quote", "```\n- One\n```"] {
                let offset = body.hasPrefix("```") ? 9 : body.utf16.count
                let expected = (body as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: "\n")
                try checkEdit(body, offset: offset, soft: true, expected: expected, caret: offset + 1, mode: mode)
            }
            try checkEdit("- One\n  ", offset: 8, soft: true, expected: "- One\n\n", caret: 7, mode: mode)
            try checkEdit("- One\n- Two", offset: 2, length: 6, soft: true, expected: "-   \n  Two", caret: 7, mode: mode)
        }
    }

    func testShiftReturnKeyBindingAndSecondBreakWithUndo() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = editor("- One", mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select(controller, sourceOffset: 5)
            let view = controller.listsEditor
            window.makeFirstResponder(view)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            // Establish the current event as AppKit's run loop does, then send
            // it through the text view's real responder/key-binding path.
            func pressShiftReturn() throws {
                NSApp.postEvent(event, atStart: true)
                let dispatched = try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: .distantPast,
                                                              inMode: .default, dequeue: true))
                XCTAssertEqual(NSApp.currentEvent, dispatched)
                view.keyDown(with: dispatched)
                // Do not leave a shifted current event behind for other AppKit
                // tests (hit testing also consults its modifier flags).
                let idle = try XCTUnwrap(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0))
                NSApp.postEvent(idle, atStart: true)
                _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
            }
            try pressShiftReturn()
            XCTAssertEqual(controller.text, "- One  \n  ")
            view.insertText("Two", replacementRange: view.selectedRange())
            let before = controller.text
            try pressShiftReturn()
            XCTAssertEqual(controller.text, "- One  \n  Two  \n  ")
            view.undoManager?.undo()
            XCTAssertEqual(controller.text, before)
            view.undoManager?.redo()
            XCTAssertEqual(controller.text, "- One  \n  Two  \n  ")
        }
    }

    func testReadOnlyAndCompositionIgnoreSoftBreak() {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = editor("- One", mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            select(controller, sourceOffset: 5)
            controller.isEditable = false
            XCTAssertFalse(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
            XCTAssertEqual(controller.text, "- One")
            controller.isEditable = true
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            XCTAssertTrue(view.hasMarkedText())
            let before = view.string
            XCTAssertFalse(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
            XCTAssertEqual(view.string, before)
            view.unmarkText()
        }
    }

    func testMarkedTextReturnMovesItemAndExitsEmptyItemInBatchPath() throws {
        // Render defers all marked-text mutations to its composition handler;
        // Text and Highlight are the two modes that reach the batch fallback.
        for mode in [EditorMode.text, .highlight] {
            for marker in ["- ", "9. ", "- [x] ", "  - "] {
                for empty in [false, true] {
                    for column in [0, 1, marker.utf16.count] {
                        let original = marker + (empty ? "" : "One")
                        let composed = marker + (empty ? "" : "に")
                        let (controller, window) = editor(original, mode: mode)
                        defer { controller.finishEditingSession(); window.close() }
                        let view = controller.listsEditor
                        view.setMarkedText(composed, selectedRange: NSRange(location: column, length: 0),
                                           replacementRange: NSRange(location: 0, length: original.utf16.count))
                        XCTAssertTrue(view.hasMarkedText())
                        XCTAssertEqual(view.string, composed)
                        XCTAssertEqual(view.selectedRange(), NSRange(location: column, length: 0))
                        XCTAssertFalse(controller.textView(view, shouldChangeTextIn: view.selectedRange(), replacementString: "\n"))
                        let expected = empty ? "" : "\n" + composed
                        let selection = NSRange(location: empty ? 0 : column + 1, length: 0)
                        XCTAssertEqual(controller.text, expected)
                        XCTAssertEqual(view.selectedRange(), selection)
                        XCTAssertFalse(view.hasMarkedText())
                        // A later IME commit must not reapply the edit or move its caret.
                        view.unmarkText()
                        XCTAssertEqual(controller.text, expected)
                        XCTAssertEqual(view.selectedRange(), selection)
                        let undo = try XCTUnwrap(view.undoManager)
                        undo.undo()
                        XCTAssertEqual(controller.text, composed)
                        XCTAssertEqual(view.selectedRange(), NSRange(location: column, length: 0))
                        undo.redo()
                        XCTAssertEqual(controller.text, expected)
                        XCTAssertEqual(view.selectedRange(), selection)
                    }
                }
            }
        }
    }

    func testRenderedHardBreakRemainsOnOwnLineAfterCaretLeavesItem() throws {
        let (controller, window) = editor("- OneTwo\n\nTail", mode: .render)
        defer { controller.finishEditingSession(); window.close() }
        select(controller, sourceOffset: 5)
        let view = controller.listsEditor
        XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
        XCTAssertEqual(controller.text, "- One  \n  Two\n\nTail")
        controller.goToSourceLocation(controller.text.utf16.count)
        let first = (view.string as NSString).range(of: "One")
        let second = (view.string as NSString).range(of: "Two")
        XCTAssertNotEqual(first.location, NSNotFound)
        XCTAssertNotEqual(second.location, NSNotFound)
        let between = (view.string as NSString).substring(with: NSRange(location: NSMaxRange(first), length: second.location - NSMaxRange(first)))
        XCTAssertTrue(between.contains("\n"))
        let firstRect = try XCTUnwrap(view.boundingRect(for: first))
        let secondRect = try XCTUnwrap(view.boundingRect(for: second))
        XCTAssertGreaterThan(secondRect.minY, firstRect.minY)
        XCTAssertEqual(secondRect.minX, firstRect.minX, accuracy: 2)
    }

    func testSoftBreakAtRenderedPhotoUsesTypedCharacterBoundaryRules() {
        let (controller, window) = editor("![Photo](photo.jpg)", mode: .render)
        defer { controller.finishEditingSession(); window.close() }
        controller.imagesEnabled = true
        controller.imageDestinationAllowed = { _ in true }
        controller.imageProvider = { _ in NSImage(size: NSSize(width: 30, height: 30)) }
        controller.showSyntaxForActiveBlock = false
        controller.refreshImages()
        let view = controller.listsEditor
        let photo = (view.string as NSString).range(of: "\u{fffc}")
        XCTAssertNotEqual(photo.location, NSNotFound)
        guard photo.location != NSNotFound else { return }
        view.setSelectedRange(NSRange(location: photo.location, length: 0))
        XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
        XCTAssertEqual(controller.text, "\n![Photo](photo.jpg)")
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, "![Photo](photo.jpg)")
    }
}
#endif
