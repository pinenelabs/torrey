import Foundation
import XCTest
@testable import TorreyEditor

final class CodeFenceCompletionTests: XCTestCase {
    func testCompletesEmptyLinesWithIndentationAndPreservesSurroundingSource() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for indent in ["", " ", "   "] {
                for suffix in ["", newline + "After **bold**"] {
                    let prefix = "# Before 🧑🏽‍💻" + newline + newline
                    let before = prefix + indent + "``" + suffix
                    let position = (prefix + indent + "``").utf16.count
                    let change = try XCTUnwrap(MarkdownEditing.completingCodeFence(
                        in: before, selection: NSRange(location: position, length: 0), replacement: "`"))
                    XCTAssertEqual((before as NSString).replacingCharacters(in: change.range, with: change.replacement),
                                   prefix + indent + "```" + newline + indent + newline + indent + "```" + suffix)
                    XCTAssertEqual(change.selectionAfter, NSRange(location: position + 1 + newline.utf16.count + indent.utf16.count, length: 0))
                }
            }
        }
    }

    func testOnlyTypedThirdBacktickOnAnEmptyLineTriggers() {
        for source in ["", "`", "```", "text ``", "    ``", "\t``", "> ``", "- ``", "\\``"] {
            XCTAssertNil(MarkdownEditing.completingCodeFence(in: source,
                selection: NSRange(location: source.utf16.count, length: 0), replacement: "`"), source)
        }
        XCTAssertNil(MarkdownEditing.completingCodeFence(in: "`` text", selection: NSRange(location: 2, length: 0), replacement: "`"))
        XCTAssertNil(MarkdownEditing.completingCodeFence(in: "``x", selection: NSRange(location: 2, length: 1), replacement: "`"))
        XCTAssertNil(MarkdownEditing.completingCodeFence(in: "", selection: NSRange(location: 0, length: 0), replacement: "```"))
    }

    func testExistingFencesStayLiteralAndCompletionWorksAfterTheirClosingLine() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for fence in ["```", "~~~~", "````swift"] {
                let source = fence + newline + "``"
                XCTAssertNil(MarkdownEditing.completingCodeFence(in: source,
                    selection: NSRange(location: source.utf16.count, length: 0), replacement: "`"))
            }
            let source = "```swift" + newline + "code" + newline + "```" + newline + "``"
            XCTAssertNotNil(MarkdownEditing.completingCodeFence(in: source,
                selection: NSRange(location: source.utf16.count, length: 0), replacement: "`"))
        }
    }

    func testPreservesAnExistingCodeBlockBelowTheOpeningLine() throws {
        let source = "``\n\n```\nexisting code\n```\nAfter"
        let change = try XCTUnwrap(MarkdownEditing.completingCodeFence(in: source,
            selection: NSRange(location: 2, length: 0), replacement: "`"))
        XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement),
                       "```\n\n```\n\n```\nexisting code\n```\nAfter")
        XCTAssertEqual(change.selectionAfter, NSRange(location: 4, length: 0))
    }

    func testReturnExitsOnlyTheEmptyFinalLineAndPreservesTheCode() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for fence in ["```", "````", "~~~"] {
                for whitespace in ["", "   ", "\t"] {
                    for suffix in ["", newline + "After", newline + newline + "After"] {
                        let prefix = "# Before 🧑🏽‍💻" + newline + newline + "  " + fence + "swift" + newline + "code" + newline
                        let block = prefix + whitespace + newline + "  " + fence + " \t"
                        let source = block + suffix
                        for offset in [0, whitespace.utf16.count] {
                            let edit = try XCTUnwrap(MarkdownEditing.exitingCodeFence(in: source,
                                selection: NSRange(location: prefix.utf16.count + offset, length: 0)))
                            XCTAssertEqual((source as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                                           block + newline + suffix)
                            XCTAssertEqual(edit.selectionAfter, NSRange(location: block.utf16.count + newline.utf16.count, length: 0))
                        }
                    }
                }
            }
        }
    }

    func testReturnDoesNotExitNonemptyOrEarlierLinesAndUnclosedBlocks() {
        let cases: [(String, Int)] = [
            ("```\ncode\n```", 8), ("```\n\nmore\n```", 4), ("```\n\n\n```", 4),
            ("```\n\n~~~", 4), ("````\n\n```", 5), ("```\n\n```swift", 4),
            ("```\n\n    ```", 4), ("```\n\n\t```", 4), ("```\n\n", 4),
            ("\n```", 0), ("```\n\n```", 3), ("```\n\n```", 5)
        ]
        for (source, caret) in cases {
            XCTAssertNil(MarkdownEditing.exitingCodeFence(in: source,
                selection: NSRange(location: caret, length: 0)), source)
        }
        XCTAssertNil(MarkdownEditing.exitingCodeFence(in: "```\n \n```", selection: NSRange(location: 4, length: 1)))
    }
}

#if os(macOS)
import AppKit

@MainActor
final class CodeFenceCompletionEditorTests: XCTestCase {
    private func editor(_ source: String, mode: EditorMode = .render, showSyntax: Bool = true) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func type(_ text: String, in controller: MacEditorViewController) {
        let view = controller.listsEditor
        view.insertText(text, replacementRange: view.selectedRange())
    }

    func testThirdBacktickCreatesCodeAndTypingContinuesInsideItWithUndoRedo() async throws {
        for showSyntax in [true, false] {
            for prefix in ["", "# Heading 🐳\n\n"] {
                let (controller, window) = editor(prefix, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                controller.goToSourceLocation(prefix.utf16.count)
                type("`", in: controller)
                type("`", in: controller)
                XCTAssertEqual(controller.text, prefix + "``")
                var changes = 0
                controller.onTextChange = { _ in changes += 1 }
                type("`", in: controller)
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(controller.text, prefix + "```\n\n```", "showSyntax=\(showSyntax)")
                XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + 4)
                XCTAssertEqual(changes, 1)
                XCTAssertFalse(controller.listsEditor.codeBlockRanges.isEmpty)
                let undo = try XCTUnwrap(controller.listsEditor.undoManager)
                undo.undo()
                XCTAssertEqual(controller.text, prefix + "``")
                XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + 2)
                undo.redo()
                XCTAssertEqual(controller.text, prefix + "```\n\n```")
                XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + 4)
                type("let value = 1", in: controller)
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(controller.text, prefix + "```\nlet value = 1\n```")
                XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count + 17)
                type("\n", in: controller)
                type("- literal code", in: controller)
                type("\n", in: controller)
                XCTAssertEqual(controller.text, prefix + "```\nlet value = 1\n- literal code\n\n```")
            }
        }
    }

    func testOnlyRenderModeCompletesTheFence() {
        for mode in [EditorMode.text, .highlight] {
            let (controller, window) = editor("``", mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(2)
            type("`", in: controller)
            XCTAssertEqual(controller.text, "```")
            XCTAssertEqual(controller.sourceInsertionLocation, 3)
        }
    }

    func testClosingAnExistingCodeBlockDoesNotCreateAnotherBlock() {
        let (controller, window) = editor("```\ncode\n``")
        defer { controller.finishEditingSession(); window.close() }
        controller.goToSourceLocation(controller.text.utf16.count)
        type("`", in: controller)
        XCTAssertEqual(controller.text, "```\ncode\n```")
    }

    func testFollowingParagraphStaysOutsideCodeAndExplicitCaretMovementCanLeaveIt() {
        for showSyntax in [true, false] {
            for following in ["After", "```\nexisting code\n```\n\nAfter"] {
                let (controller, window) = editor("``\n\n" + following, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                controller.goToSourceLocation(2)
                type("`", in: controller)
                type("code", in: controller)
                XCTAssertEqual(controller.text, "```\ncode\n```\n\n" + following)
                controller.goToSourceLocation(controller.text.utf16.count)
                type("!", in: controller)
                XCTAssertEqual(controller.text, "```\ncode\n```\n\n" + following + "!")
            }
        }
    }

    func testReturnLeavesTheEmptyFinalLineWithUndoRedoAndContinuesOutsideCode() async throws {
        for showSyntax in [true, false] {
            for suffix in ["", "\nAfter", "\n\n```\nexisting code\n```"] {
                let prefix = "# Heading 🐳\n\n"
                let (controller, window) = editor(prefix + "``" + suffix, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                controller.goToSourceLocation(prefix.utf16.count + 2)
                type("`", in: controller)
                type("code", in: controller)
                type("\n", in: controller)
                let before = prefix + "```\ncode\n\n```" + suffix
                let beforeCaret = prefix.utf16.count + 9
                XCTAssertEqual(controller.text, before)
                XCTAssertEqual(controller.sourceInsertionLocation, beforeCaret)
                var changes = 0
                controller.onTextChange = { _ in changes += 1 }
                type("\n", in: controller)
                try await Task.sleep(for: .milliseconds(50))
                let after = prefix + "```\ncode\n\n```\n" + suffix
                let afterCaret = (prefix + "```\ncode\n\n```\n").utf16.count
                XCTAssertEqual(controller.text, after)
                XCTAssertEqual(controller.sourceInsertionLocation, afterCaret)
                XCTAssertEqual(changes, 1)
                XCTAssertFalse(controller.listsEditor.string.contains("```"))
                let undo = try XCTUnwrap(controller.listsEditor.undoManager)
                XCTAssertEqual(undo.undoActionName, "Exit Code Block")
                undo.undo()
                XCTAssertEqual(controller.text, before)
                XCTAssertEqual(controller.sourceInsertionLocation, beforeCaret)
                undo.redo()
                XCTAssertEqual(controller.text, after)
                XCTAssertEqual(controller.sourceInsertionLocation, afterCaret)
                type("Outside", in: controller)
                XCTAssertEqual(controller.text, prefix + "```\ncode\n\n```\nOutside" + suffix)
            }
        }
    }

    func testShiftReturnKeepsBlankLinesInsideCode() throws {
        for showSyntax in [true, false] {
            let (controller, window) = editor("``", showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(2)
            type("`", in: controller)
            let view = controller.listsEditor
            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
            XCTAssertEqual(controller.text, "```\n\n\n```")
            XCTAssertEqual(controller.sourceInsertionLocation, 5)
            type("more code", in: controller)
            XCTAssertEqual(controller.text, "```\n\nmore code\n```")
        }
    }

    func testReturnExitsANewEmptyCodeBlock() {
        for showSyntax in [true, false] {
            let (controller, window) = editor("``", showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(2)
            type("`", in: controller)
            type("\n", in: controller)
            XCTAssertEqual(controller.text, "```\n\n```\n")
            XCTAssertEqual(controller.sourceInsertionLocation, 9)
            type("Outside", in: controller)
            XCTAssertEqual(controller.text, "```\n\n```\nOutside")
        }
    }

    func testPlacedCaretCanLeaveAnExistingEmptyFinalCodeLine() {
        for showSyntax in [true, false] {
            let (controller, window) = editor("```\ncode\n\n```\nAfter", showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(9)
            type("\n", in: controller)
            XCTAssertEqual(controller.text, "```\ncode\n\n```\n\nAfter")
            XCTAssertEqual(controller.sourceInsertionLocation, 14)
            type("Outside", in: controller)
            XCTAssertEqual(controller.text, "```\ncode\n\n```\nOutside\nAfter")
        }
    }

    func testTextAndHighlightKeepReturnInsideAnEmptyFinalCodeLine() {
        for mode in [EditorMode.text, .highlight] {
            let (controller, window) = editor("```\ncode\n\n```", mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(9)
            type("\n", in: controller)
            XCTAssertEqual(controller.text, "```\ncode\n\n\n```")
            XCTAssertEqual(controller.sourceInsertionLocation, 10)
        }
    }
}
#endif
