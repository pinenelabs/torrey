import Foundation
import Torrey
import XCTest
@testable import TorreyEditor

final class RenderFormattingTests: XCTestCase {
    func testSelectionIncludesFirstCharacterOfLastLineButNotAnUntouchedLine() {
        for ending in ["\n", "\r", "\r\n"] {
            let source = "A" + ending + "B" + ending + "C"
            for count in 0...1 {
                let selection = NSRange(location: 0, length: 1 + ending.utf16.count + count)
                let edit = MarkdownEditing.formattingParagraphs(.prefix("1. "), in: source, selection: selection)
                XCTAssertEqual(source.replacingUTF16Range(edit.range, with: edit.replacement),
                               "1. A" + ending + (count == 0 ? "" : "2. ") + "B" + ending + "C")
                XCTAssertEqual(edit.selectionAfter, NSRange(location: 3, length: selection.length + 3 * count))
            }
        }
    }

    func testMultilineInlineSelectionLeavesPrefixesAndWhitespaceAlone() throws {
        let source = "# First  \n- Second\n- [x] Third"
        let selected = NSRange(location: 2, length: source.utf16.count - 2)
        for marker in ["**", "*", "~~", "`"] {
            let edit = try XCTUnwrap(MarkdownEditing.formattingInlineSelection(marker, in: source, selection: selected))
            let formatted = source.replacingUTF16Range(edit.range, with: edit.replacement)
            XCTAssertEqual(formatted, "# \(marker)First\(marker)  \n- \(marker)Second\(marker)\n- [x] \(marker)Third\(marker)")
            let retained = try XCTUnwrap(edit.selectionAfter)
            let undo = try XCTUnwrap(MarkdownEditing.formattingInlineSelection(marker, in: formatted, selection: retained))
            XCTAssertEqual(formatted.replacingUTF16Range(undo.range, with: undo.replacement), source)
        }
    }

    func testMultibacktickSpanDoesNotSuppressLaterListContinuation() {
        for (first, expected) in [("``` `` ```", "\n- "), ("```swift", "\n"), ("~~~`lang", "\n")] {
            let source = first + "\n- item"
            let caret = NSRange(location: source.utf16.count, length: 0)
            let edit = InputRules.listReturnEdit(source: source, selection: caret, kind: .paragraph)
            XCTAssertEqual(edit?.replacement, expected, first)
        }
    }

    func testInlineCodeTogglePreservesTheSelectedLiteralContent() throws {
        for literal in ["`", "``", "a`b", "`emoji 🌲", "a``"] {
            let selection = NSRange(location: 0, length: literal.utf16.count)
            let change = try XCTUnwrap(MarkdownEditing.formattingInlineSelection("`", in: literal, selection: selection))
            let body = try XCTUnwrap(change.selectionAfter)
            XCTAssertEqual((change.replacement as NSString).substring(with: body), literal)
            let undo = try XCTUnwrap(MarkdownEditing.formattingInlineSelection("`", in: change.replacement, selection: body))
            XCTAssertEqual(undo.replacement, literal)
            XCTAssertEqual(undo.selectionAfter, selection)
        }
    }

    func testRemovingInlineCodeCannotOpenAnIndentedFence() {
        for width in 0...3 {
            let indent = String(repeating: " ", count: width)
            let source = indent + "```` ``` ````\n# Next\n- item"
            let selected = NSRange(location: width + 5, length: 3)
            XCTAssertNil(MarkdownEditing.formattingInlineSelection("`", in: source, selection: selected))
            let caret = NSRange(location: source.utf16.count, length: 0)
            XCTAssertEqual(InputRules.listReturnEdit(source: source, selection: caret, kind: .paragraph)?.replacement,
                           "\n- ")
        }
    }

    func testSelectedBoldAndItalicCanBeToggledIndependently() throws {
        var source = "Word"
        var selection = NSRange(location: 0, length: 4)
        for (marker, expected) in [("**", "**Word**"), ("*", "***Word***"), ("**", "*Word*"), ("*", "Word")] {
            let edit = try XCTUnwrap(MarkdownEditing.formattingInlineSelection(marker, in: source, selection: selection))
            source = source.replacingUTF16Range(edit.range, with: edit.replacement)
            selection = try XCTUnwrap(edit.selectionAfter)
            XCTAssertEqual(source, expected)
            XCTAssertEqual((source as NSString).substring(with: selection), "Word")
            XCTAssertEqual(MarkdownRenderer().render(source).attributedString.string, "Word")
        }
    }

    func testOutdentCanJoinSeparateCarriageReturnAndLineFeed() {
        let source = "A\r  \nB"
        let all = NSRange(location: 0, length: source.utf16.count)
        let edit = MarkdownEditing.formattingParagraphs(.outdent(width: 2), in: source, selection: all)
        XCTAssertEqual(edit.replacement, "A\r\nB")
        XCTAssertEqual(edit.selectionAfter, NSRange(location: 0, length: 4))
        let caret = NSRange(location: 3, length: 0)
        XCTAssertEqual(MarkdownEditing.selectionAfterLinePrefix(edit, in: source, selection: caret),
                       NSRange(location: 3, length: 0))

        let single = MarkdownEditing.formattingParagraphs(.outdent(width: 2), in: source, selection: caret)
        XCTAssertEqual(single.range, NSRange(location: 2, length: 3))
        XCTAssertEqual(single.selectionAfter, NSRange(location: 3, length: 0))

        let mixed = "A\r  \n  B\r\nC\r  \n  D"
        let selection = NSRange(location: 1, length: mixed.utf16.count - 2)
        let several = MarkdownEditing.formattingParagraphs(.outdent(width: 2), in: mixed, selection: selection)
        XCTAssertEqual(several.replacement, "A\r\nB\r\nC\r\nD")
        XCTAssertEqual(several.selectionAfter, NSRange(location: 1, length: 8))
    }

    func testIndentPreservesInlineAndParagraphPresentation() {
        for source in ["**One two**!", "# **One two**!", "> **One two**!"] {
            let edit = MarkdownEditing.formattingParagraphs(.indent(width: MarkdownEditing.renderIndentWidth),
                in: source, selection: NSRange(location: 3, length: 0))
            let shown = MarkdownRenderer().render(edit.replacement)
            XCTAssertEqual(shown.attributedString.string, "  One two!", source)
        }
    }

    func testMixedChecklistKeepsCompletedItemsAndEmptyFinalLineCanBeRemoved() {
        let source = "- [x] Done\nTodo"
        let change = MarkdownEditing.formattingParagraphs(.prefix("- [ ] "), in: source,
            selection: NSRange(location: 0, length: source.utf16.count))
        XCTAssertEqual(change.replacement, "- [x] Done\n- [ ] Todo")
        let headings = "# A\n# "
        let remove = MarkdownEditing.formattingParagraphs(.prefix("# "), in: headings,
            selection: NSRange(location: 2, length: 4))
        XCTAssertEqual(remove.replacement, "A\n")
        XCTAssertEqual(remove.selectionAfter, NSRange(location: 0, length: 2))
    }

    func testEmptyTitlesAreHiddenInRenderAndAddressable() {
        for marker in ["# ", "## ", "### "] {
            for suffix in ["", "\nNext"] {
                let rendered = MarkdownRenderer().render(marker + suffix)
                XCTAssertEqual(rendered.attributedString.string, suffix)
                XCTAssertEqual(rendered.positionMap.sourcePosition(fromRendered: 0), marker.utf16.count)
            }
        }
    }

    func testParagraphStyleConversionAndCaretFollowContent() {
        var source = "# New doc"
        var caret = NSRange(location: 5, length: 0)
        for prefix in ["## ", "- ", "1. ", "- [ ] ", "> ", "### ", "### "] {
            let change = MarkdownEditing.formattingParagraphs(.prefix(prefix), in: source, selection: caret)
            source = source.replacingUTF16Range(change.range, with: change.replacement)
            caret = change.selectionAfter!
            XCTAssertEqual((source as NSString).substring(from: caret.location), " doc")
            XCTAssertTrue(source == prefix + "New doc" || source == "New doc")
        }
        XCTAssertEqual(source, "New doc")
    }
}

#if os(macOS)
import AppKit

@MainActor
final class MacRenderFormattingTests: XCTestCase {
    private func editor(_ source: String) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    func testTypingLiteralBackticksDoesNotOpenAFence() {
        let (controller, window) = editor("\n# Next")
        defer { window.close() }
        let view = controller.listsEditor
        controller.goToSourceLocation(0)
        controller.toggleMarkdownWrapper("`")
        var typed = ""
        for character in "``a`" {
            typed.append(character)
            view.insertText(String(character), replacementRange: view.selectedRange())
            XCTAssertEqual(view.string, typed + "\nNext")
            XCTAssertEqual(view.selectedRange(), NSRange(location: typed.utf16.count, length: 0))
            if typed == "`" { XCTAssertEqual(controller.text, "`` ` ``\n# Next") }
        }
        XCTAssertEqual(controller.text, "``` ``a` ```\n# Next")
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "``a\nNext")
        XCTAssertEqual(controller.text, "``` ``a ```\n# Next")
    }

    func testToggleAfterTypingTwoBackticksKeepsBothSelected() {
        let (controller, window) = editor("\n# Next")
        defer { window.close() }
        let view = controller.listsEditor
        controller.goToSourceLocation(0)
        controller.toggleMarkdownWrapper("`")
        for _ in 0..<2 { view.insertText("`", replacementRange: view.selectedRange()) }
        let wrapped = "``` `` ```\n# Next"
        XCTAssertEqual(controller.text, wrapped)
        let selected = NSRange(location: 0, length: 2)
        view.setSelectedRange(selected)
        for expected in ["``\n# Next", wrapped] {
            controller.toggleMarkdownWrapper("`")
            XCTAssertEqual(controller.text, expected)
            XCTAssertEqual(view.string, "``\nNext")
            XCTAssertEqual(view.selectedRange(), selected)
        }
    }

    func testSourceNavigationPreservesBothSidesOfHiddenClosingFence() {
        let prefix = "Above\n\n```swift\nlet value = 1"
        let suffix = "\n```\nBelow"
        let (c, window) = editor(prefix + suffix)
        defer { window.close() }
        let end = prefix.utf16.count
        for location in [end, end + 4, end] {
            c.goToSourceLocation(location)
            XCTAssertEqual(c.sourceInsertionLocation, location)
        }
        c.listsEditor.insertNewline(nil)
        c.listsEditor.insertText("next", replacementRange: c.listsEditor.selectedRange())
        XCTAssertEqual(c.text, prefix + "\nnext" + suffix)
        XCTAssertEqual(c.sourceInsertionLocation, end + 5)
    }

    func testForwardDeleteKeepsTheHiddenClosingFenceAndItsRequiredLineBreak() throws {
        for (fence, newline) in [("```", "\n"), ("~~~~", "\r\n")] {
            let prefix = "Above" + newline + fence + "swift" + newline + "let tree = 🌲"
            let closing = newline + fence + newline
            let below = "# Below" + newline + "Body"
            for extra in ["", newline] {
                let source = prefix + closing + extra + below
                let (c, window) = editor(source)
                defer { window.close() }
                let end = prefix.utf16.count
                c.goToSourceLocation(end)
                c.listsEditor.deleteForward(nil)
                XCTAssertEqual(c.text, prefix + closing + below)
                XCTAssertEqual(c.sourceInsertionLocation, end)
                if !extra.isEmpty {
                    let undo = try XCTUnwrap(c.listsEditor.undoManager)
                    undo.undo()
                    XCTAssertEqual(c.text, source)
                    XCTAssertEqual(c.sourceInsertionLocation, end)
                    undo.redo()
                    XCTAssertEqual(c.text, prefix + closing + below)
                }
                c.listsEditor.deleteForward(nil)
                XCTAssertEqual(c.text, prefix + closing + below)
                c.listsEditor.insertText("!", replacementRange: c.listsEditor.selectedRange())
                XCTAssertEqual(c.text, prefix + "!" + closing + below)
            }
        }
    }

    func testMarkdownRowPasteKeepsHeadingAndLineEnding() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for ending in ["\n", "\r", "\r\n", ""] {
            let (c, window) = editor("# Heading")
            defer { window.close() }
            let insertion = "Before" + ending
            c.listsEditor.setSelectedRange(NSRange(location: 0, length: 0))
            board.clearContents()
            XCTAssertTrue(board.setData(Data(insertion.utf8), forType: .init("net.daringfireball.markdown")))
            XCTAssertTrue(c.listsEditor.pasteMarkdown(from: board))
            let expected = ending.isEmpty ? "# BeforeHeading" : insertion + "# Heading"
            XCTAssertEqual(Array(c.text.utf8), Array(expected.utf8))
        }
    }

    func testMarkdownPasteAtHiddenFenceUsesTheCodeCaret() throws {
        let prefix = "Above\n\n```swift\nlet value = 1"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for suffix in ["\n```\nBelow", "\n```"] {
            for insertion in ["more", "more\n", "more\r", "more\r\n", "more\nnext\n"] {
                let (c, window) = editor(prefix + suffix)
                defer { window.close() }
                c.goToSourceLocation(prefix.utf16.count)
                board.clearContents()
                XCTAssertTrue(board.setData(Data(insertion.utf8), forType: .init("net.daringfireball.markdown")))
                XCTAssertTrue(c.listsEditor.pasteMarkdown(from: board))
                XCTAssertEqual(c.text, prefix + insertion + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, (prefix + insertion).utf16.count)
                let undo = try XCTUnwrap(c.listsEditor.undoManager)
                undo.undo()
                XCTAssertEqual(c.text, prefix + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count)
                undo.redo()
                XCTAssertEqual(c.text, prefix + insertion + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, (prefix + insertion).utf16.count)
            }
        }
    }

    func testTypingAndMarkdownPasteAfterHiddenFenceKeepProseOutside() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let cases = [("\n", "let value = 1", "\nBelow"), ("\r\n", "x", "\r\nBelow"), ("\n", "x", ""),
                     ("\n", "x\n", "\n# Below"), ("\n", "", "\nBelow"), ("\r\n", "", "")]
        for (newline, code, suffix) in cases {
            let prefix = ["Above", "", "```swift", code, "```"].joined(separator: newline)
            for insertion in ["X", "more\n", "\nmore\n"] {
                let (c, window) = editor(prefix + suffix)
                defer { window.close() }
                c.goToSourceLocation(prefix.utf16.count)
                c.setMode(.text)
                c.setMode(.render)
                if insertion == "X" {
                    c.listsEditor.insertText(insertion, replacementRange: c.listsEditor.selectedRange())
                } else {
                    board.clearContents()
                    XCTAssertTrue(board.setData(Data(insertion.utf8), forType: .init("net.daringfireball.markdown")))
                    XCTAssertTrue(c.listsEditor.pasteMarkdown(from: board))
                }
                let expected = prefix + (insertion.hasPrefix("\n") ? "" : newline) + insertion
                XCTAssertEqual(c.text, expected + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, expected.utf16.count)
                let undo = try XCTUnwrap(c.listsEditor.undoManager)
                undo.undo()
                XCTAssertEqual(c.text, prefix + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count)
                undo.redo()
                XCTAssertEqual(c.text, expected + suffix)
            }
        }
    }

    func testPasteIntoEmptyCodeLineStaysInsideTheBlock() throws {
        let prefix = "Above\n\n~~~swift\n"
        let suffix = "\n~~~\n# Below"
        let (c, window) = editor(prefix + suffix)
        defer { window.close() }
        c.goToSourceLocation(prefix.utf16.count)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setData(Data("x\n".utf8), forType: .init("net.daringfireball.markdown")))
        XCTAssertTrue(c.listsEditor.pasteMarkdown(from: board))
        XCTAssertEqual(c.text, prefix + "x\n" + suffix)
        XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count + 2)
        let undo = try XCTUnwrap(c.listsEditor.undoManager)
        undo.undo()
        XCTAssertEqual(c.text, prefix + suffix)
        undo.redo()
        XCTAssertEqual(c.text, prefix + "x\n" + suffix)
    }

    func testComposedTextOnBothSidesOfHiddenClosingFence() throws {
        let code = "Above\n\n~~~swift\nx"
        let closing = "\n~~~"
        let below = "\n# Below"
        let source = code + closing + below
        for outside in [false, true] {
            let (c, window) = editor(source)
            defer { window.close() }
            let view = c.listsEditor
            let prefix = outside ? code + closing : code
            let expected = outside ? prefix + "\n日" + below : prefix + "日" + closing + below
            c.goToSourceLocation(prefix.utf16.count)
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(c.text, expected)
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(c.text, source)
            undo.redo()
            XCTAssertEqual(c.text, expected)
        }
    }

    func testDeletionFromHiddenFenceThroughGridHeaderRemovesTheDelimiterRow() throws {
        let code = "Above\n\n~~~swift\nx\n~~~"
        let source = code + "\n\n| A | B |\n|---|---|\n| x | y |"
        let (c, window) = editor(source)
        defer { window.close() }
        let view = c.listsEditor
        XCTAssertTrue(view.tableLayouts.first?.isGrid == true)
        let start = NSMaxRange(try XCTUnwrap(view.codeBlockPanels.first).range)
        let end = NSMaxRange((view.string as NSString).range(of: "B"))
        view.setSelectedRange(NSRange(location: start, length: end - start))
        view.deleteBackward(nil)
        XCTAssertEqual(c.text, code + "\n| x | y |")
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(c.text, source)
        undo.redo()
        XCTAssertEqual(c.text, code + "\n| x | y |")
    }

    func testInsertingBeforeTheClosingMarkerOfAnEmptyBlockKeepsItOnItsOwnLine() throws {
        let suffix = "~~~\n# Below"
        for prefix in ["Above\n\n~~~swift\n", "Above\n\n~~~swift\n\n"] {
            let (c, window) = editor(prefix + suffix)
            defer { window.close() }
            let view = c.listsEditor
            c.goToSourceLocation(prefix.utf16.count)
            c.setMode(.text)
            c.setMode(.render)
            XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count)
            view.insertText("X", replacementRange: view.selectedRange())
            XCTAssertEqual(c.text, prefix + "X\n" + suffix)
            XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count + 1)
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(c.text, prefix + suffix)
            XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count)
            undo.redo()
            XCTAssertEqual(c.text, prefix + "X\n" + suffix)
            XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count + 1)
        }
    }

    func testPastedIndentBeforeEmptyBlockCloserCannotTurnFollowingHeadingIntoCode() throws {
        let prefix = "Above\n\n~~~swift\n\n"
        let suffix = "~~~\n# Below"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for indent in ["\t", "    "] {
            let (c, window) = editor(prefix + suffix)
            defer { window.close() }
            c.setMode(.text)
            c.goToSourceLocation(prefix.utf16.count)
            c.setMode(.render)
            board.clearContents()
            XCTAssertTrue(board.setData(Data(indent.utf8), forType: .init("net.daringfireball.markdown")))
            XCTAssertTrue(c.listsEditor.pasteMarkdown(from: board))
            XCTAssertEqual(c.text, prefix + indent + "\n" + suffix)
            XCTAssertTrue(c.listsEditor.string.hasSuffix("\nBelow"))
            XCTAssertEqual(c.sourceInsertionLocation, prefix.utf16.count + indent.utf16.count)
            let undo = try XCTUnwrap(c.listsEditor.undoManager)
            undo.undo()
            XCTAssertEqual(c.text, prefix + suffix)
            undo.redo()
            XCTAssertEqual(c.text, prefix + indent + "\n" + suffix)
        }
    }

    func testReplacingSelectedBreakAfterPanelDoesNotSelectClosingMarker() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for code in ["x", "x\n", ""] {
            let prefix = "Above\n\n~~~swift\n" + code + "\n~~~"
            let source = prefix + "\n# Below"
            let (c, window) = editor(source)
            defer { window.close() }
            let view = c.listsEditor
            let start = NSMaxRange(try XCTUnwrap(view.codeBlockPanels.first).range)
            view.setSelectedRange(NSRange(location: start, length: 1))
            board.clearContents()
            XCTAssertTrue(board.setData(Data("P\n".utf8), forType: .init("net.daringfireball.markdown")))
            XCTAssertTrue(view.pasteMarkdown(from: board))
            XCTAssertEqual(c.text, prefix + "\nP\n# Below")
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(c.text, source)
            undo.redo()
            XCTAssertEqual(c.text, prefix + "\nP\n# Below")
        }
    }

    func testTypingAfterLinePasteAtAnEmptyBlockCloserStaysInside() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suffix = "\n~~~\n# Below"
        for prefix in ["Above\n\n~~~swift\n", "Above\n\n~~~swift\n\n"] {
            for input in ["X\n", "X\r\n", "X\n\n"] {
                let source = prefix + "~~~\n# Below"
                let (c, window) = editor(source)
                defer { window.close() }
                let view = c.listsEditor
                c.goToSourceLocation(prefix.utf16.count)
                board.clearContents()
                XCTAssertTrue(board.setData(Data(input.utf8), forType: .init("net.daringfireball.markdown")))
                XCTAssertTrue(view.pasteMarkdown(from: board))
                let inserted = prefix + input
                XCTAssertEqual(c.text, inserted + suffix)
                XCTAssertEqual(c.sourceInsertionLocation, inserted.utf16.count)
                view.insertText("Y", replacementRange: view.selectedRange())
                XCTAssertEqual(c.text, inserted + "Y" + suffix)
                XCTAssertTrue(view.string.hasSuffix("Y\nBelow"))
                let undo = try XCTUnwrap(view.undoManager)
                undo.undo()
                XCTAssertEqual(c.text, inserted + suffix)
                undo.undo()
                XCTAssertEqual(c.text, source)
                undo.redo()
                undo.redo()
                XCTAssertEqual(c.text, inserted + "Y" + suffix)
            }
        }
    }

    func testFirstInputInUnclosedCodeBlockUsesTheExistingLine() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for source in ["~~~swift\n", "Above\n\n~~~swift\n", "Above\r\n```swift\r\n"] {
            for paste in [false, true] {
                let (c, window) = editor(source)
                defer { window.close() }
                let view = c.listsEditor
                c.goToSourceLocation(source.utf16.count)
                if paste {
                    board.clearContents()
                    XCTAssertTrue(board.setData(Data("X\n".utf8), forType: .init("net.daringfireball.markdown")))
                    XCTAssertTrue(view.pasteMarkdown(from: board))
                } else {
                    view.insertText("X", replacementRange: view.selectedRange())
                }
                let expected = source + (paste ? "X\n" : "X")
                XCTAssertEqual(c.text, expected)
                XCTAssertEqual(c.sourceInsertionLocation, expected.utf16.count)
                let undo = try XCTUnwrap(view.undoManager)
                undo.undo()
                XCTAssertEqual(c.text, source)
                undo.redo()
                XCTAssertEqual(c.text, expected)
            }
        }
    }

    func testSelectingBackFromTheFollowingLineKeepsTheHiddenClosingMarker() throws {
        let prefix = "Above\n\n~~~swift\nx\n~~~"
        let source = prefix + "\nBelow"
        for showSyntax in [true, false] {
            let (c, window) = editor(source)
            defer { window.close() }
            c.showSyntaxForActiveBlock = showSyntax
            let view = c.listsEditor
            c.goToSourceLocation(prefix.utf16.count + 1)
            view.moveLeftAndModifySelection(nil)
            XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "\n")
            view.insertText("X", replacementRange: view.selectedRange())
            XCTAssertEqual(c.text, prefix + "\nXBelow")
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(c.text, source)
            undo.redo()
            XCTAssertEqual(c.text, prefix + "\nXBelow")
        }
    }

    func testModeRoundTripKeepsBothSidesOfHiddenFenceAndReportsOnlyFinalCaret() {
        let prefix = "Above\n\n```swift\nlet value = 1"
        let suffix = "\n```\nBelow"
        let end = prefix.utf16.count
        for mode in [EditorMode.text, .highlight] {
            let (c, window) = editor(prefix + suffix)
            defer { window.close() }
            var reports: [Int] = []
            c.onSourceSelectionChange = { reports.append($0.location) }
            for location in [end, end + 4, end] {
                reports.removeAll()
                c.goToSourceLocation(location)
                XCTAssertEqual(reports, [location])
                c.setMode(mode)
                XCTAssertEqual(c.sourceInsertionLocation, location)
                reports.removeAll()
                c.setMode(.render)
                XCTAssertEqual(c.sourceInsertionLocation, location)
                XCTAssertEqual(reports, [location])
            }
            c.listsEditor.insertText("X", replacementRange: c.listsEditor.selectedRange())
            XCTAssertEqual(c.text, prefix + "X" + suffix)
        }
    }

    func testEachInlineButtonArmsTypesAcrossSpacesAndTogglesOff() {
        for marker in ["**", "*", "~~", "`"] {
            let (c, window) = editor("# New doc\n\n")
            defer { window.close() }
            let view = c.listsEditor
            c.goToSourceLocation(c.text.utf16.count)
            c.toggleMarkdownWrapper(marker)
            XCTAssertFalse(view.undoManager?.canUndo == true)
            XCTAssertEqual(c.text, "# New doc\n\n")
            var typed = ""
            for letter in "One café 👩🏽‍💻" {
                typed.append(letter)
                view.insertText(String(letter), replacementRange: view.selectedRange())
                XCTAssertEqual(view.string, "New doc\n\n" + typed, marker)
                XCTAssertEqual(view.selectedRange(), NSRange(location: view.string.utf16.count, length: 0))
            }
            let formatted = "# New doc\n\n" + marker + typed + marker
            XCTAssertEqual(c.text, formatted)
            c.toggleMarkdownWrapper(marker)
            view.insertText("!", replacementRange: view.selectedRange())
            XCTAssertEqual(c.text, formatted + "!")
            view.undoManager?.undo()
            XCTAssertEqual(c.text, formatted)
            view.undoManager?.redo()
            XCTAssertEqual(c.text, formatted + "!")
        }
    }

    func testBackspaceThroughRunAndMovingCaret() {
        let (c, window) = editor("abc")
        defer { window.close() }
        let v = c.listsEditor
        c.goToSourceLocation(1)
        c.toggleMarkdownWrapper("**")
        v.insertText("xy", replacementRange: v.selectedRange())
        v.deleteBackward(nil)
        XCTAssertEqual(c.text, "a**x**bc")
        v.deleteBackward(nil)
        XCTAssertEqual(c.text, "abc")
        v.insertText("z", replacementRange: v.selectedRange())
        XCTAssertEqual(c.text, "a**z**bc")
        v.setSelectedRange(NSRange(location: 0, length: 0))
        v.insertText("!", replacementRange: v.selectedRange())
        XCTAssertEqual(c.text, "!a**z**bc")
    }

    func testPendingToggleCancellationAndReturn() {
        let (c, window) = editor("")
        defer { window.close() }
        let v = c.listsEditor
        let actions = EditorActions(controller: c)
        actions.toggleItalic()
        actions.toggleItalic()
        v.insertText("A ", replacementRange: v.selectedRange())
        actions.toggleItalic()
        actions.toggleBold()
        v.insertText("B", replacementRange: v.selectedRange())
        v.insertText("\n", replacementRange: v.selectedRange())
        v.insertText("C", replacementRange: v.selectedRange())
        XCTAssertEqual(c.text, "A ***B***\nC")
        XCTAssertEqual(v.string, "A B C") // The default Render setting flows a single line break.
    }

    func testAllParagraphActionsAtCaretKeepOriginalText() {
        let actions: [(String, (EditorActions) -> Void)] = [
            ("# ABC", { $0.toggleHeading(1) }), ("## ABC", { $0.toggleHeading(2) }),
            ("### ABC", { $0.toggleHeading(3) }), ("- [ ] ABC", { $0.toggleCheckbox() }),
            ("> ABC", { $0.toggleBlockquote() }), ("> ABC", { $0.toggleBlockquoteLines() }),
            ("- ABC", { $0.toggleUnorderedList() }), ("1. ABC", { $0.toggleOrderedList() }),
            ("  ABC", { $0.indent() }), ("```\nABC\n```\n", { $0.insertCodeBlock() })
        ]
        for (expected, action) in actions {
            let (c, window) = editor("ABC")
            defer { window.close() }
            c.goToSourceLocation(1)
            action(EditorActions(controller: c))
            XCTAssertEqual(c.text, expected)
            let view = c.listsEditor
            view.insertText("x", replacementRange: view.selectedRange())
            XCTAssertEqual(c.text, expected.replacingOccurrences(of: "ABC", with: "AxBC"))
            view.undoManager?.undo()
            view.undoManager?.undo()
            XCTAssertEqual(c.text, "ABC")
        }
    }
}
#endif
