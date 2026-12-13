#if os(macOS)
import AppKit
import XCTest
import Torrey
import TorreySyntax
@testable import TorreyEditor

@MainActor final class InlineImageEditorTests: XCTestCase {
    private func editor(_ source: String) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.imagesEnabled = true
        controller.imageDestinationAllowed = { $0 == "photo.jpg" }
        controller.imageProvider = { _ in NSImage(size: NSSize(width: 600, height: 300)) }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(.render)
        return (controller, window)
    }
    func testParagraphHoverTracksWrappedTextWithoutChangingDocument() throws {
        let source = "First paragraph " + String(repeating: "wrapped words ", count: 25) + "\n\nLast paragraph"
        for mode in [EditorMode.text, .highlight, .render] {
            let (c, w) = editor(source); defer { w.close() }
            c.setMode(mode)
            w.setContentSize(NSSize(width: 700, height: 600))
            c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
            let v = c.listsEditor
            let scroll = try XCTUnwrap(v.enclosingScrollView)
            scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            v.setFrameSize(NSSize(width: 700, height: 1000))
            v.textContainer?.containerSize = NSSize(width: 668, height: CGFloat.greatestFiniteMagnitude)
            scroll.contentView.scroll(to: .zero)
            v.performWithoutScrolling {}
            let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
            let selection = v.selectedRange()
            let first = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "First")))
            let point = NSPoint(x: first.midX, y: first.midY)
            XCTAssertNil(v.paragraphHoverRect(at: point)) // Opt-in only.
            v.showsParagraphHover = true
            let panel = try XCTUnwrap(v.paragraphHoverRect(at: point))
            XCTAssertGreaterThan(panel.height, first.height * 2)
            let last = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "Last paragraph")))
            let lastPanel = try XCTUnwrap(v.paragraphHoverRect(at: NSPoint(x: last.midX, y: last.midY)))
            XCTAssertLessThan(panel.maxY, lastPanel.minY)
            XCTAssertEqual(v.paragraphHoverRect(at: NSPoint(x: last.maxX + 30, y: last.midY)), lastPanel)
            XCTAssertNil(v.paragraphHoverRect(at: NSPoint(x: last.midX, y: last.maxY + 100)))
            XCTAssertNil(v.paragraphHoverRect(at: NSPoint(x: -10, y: first.midY)))
            XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
            XCTAssertEqual(c.text, source); XCTAssertEqual(v.selectedRange(), selection)
            v.showsParagraphHover = false
            XCTAssertNil(v.paragraphHoverRect(at: point))
        }
    }

    func testPhotoContextDeleteTargetsClickedImageWithExactUndoRedo() throws {
        for newline in ["\n", "\r\n"] {
            let source = ["Above", "![first](photo.jpg)", "Middle", "![second](photo.jpg)", "Below"].joined(separator: newline)
            let (c,w) = editor(source); defer { w.close() }
            c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 1000)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
            let v = c.listsEditor
            let second = (v.string as NSString).range(of: "\u{FFFC}", options: .backwards)
            let rect = try XCTUnwrap(v.boundingRect(for: second))
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown,
                location: v.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            v.setSelectedRange(NSRange(location: 0, length: 0))
            let menu = try XCTUnwrap(v.menu(for: event))
            let item = try XCTUnwrap(menu.items.last(where: { $0.title == "Delete" }))
            XCTAssertTrue(c.validateMenuItem(item))
            v.undoManager?.groupsByEvent = false
            var edits = 0; c.onTextChange = { _ in edits += 1 }
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let deleted = source.replacingOccurrences(of: "![second](photo.jpg)", with: "")
            XCTAssertEqual(c.text, deleted); XCTAssertEqual(edits, 1)
            v.undoManager?.undo(); XCTAssertEqual(c.text, source)
            v.undoManager?.redo(); XCTAssertEqual(c.text, deleted)
        }
    }

    func testPhotoContextDeleteRejectsReadOnlyStaleAndEndedSessions() throws {
        let source = "![alt](photo.jpg)"
        for reason in 0..<4 {
            let (c,w) = editor(source); defer { w.close() }
            let rect = try XCTUnwrap(c.listsEditor.boundingRect(for: NSRange(location: 0, length: 1)))
            let item = try XCTUnwrap(c.photoDeleteMenuItem(at: NSPoint(x: rect.midX, y: rect.midY)))
            switch reason {
            case 0: c.isEditable = false
            case 1: c.text = "New entry\n" + source
            case 2: c.finishEditingSession()
            default: c.setMode(.text)
            }
            let before = c.text
            XCTAssertFalse(c.validateMenuItem(item))
            _ = NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
            XCTAssertEqual(c.text, before)
        }
    }

    func testPhotoReorderingPreservesReferenceAndHasOneExactUndo() {
        for newline in ["\n", "\r\n"] {
            for middle in ["![alt](photo.jpg)", "Words ![alt](photo.jpg) beside", "- Words ![alt](photo.jpg) beside", "> Words ![alt](photo.jpg) beside"] {
                let source = ["# Title", "Above 😀", middle, "Below", "![other](photo.jpg)"].joined(separator: newline + newline)
                for destination in [0, source.utf16.count] {
                    let (c,w) = editor(source); defer { w.close() }
                    c.allowsPhotoReordering = true
                    c.listsEditor.undoManager?.groupsByEvent = false
                    var changes = 0; c.onTextChange = { _ in changes += 1 }
                    let reference = (source as NSString).range(of: "![alt](photo.jpg)")
                    XCTAssertTrue(c.movePhoto(reference, in: source, to: destination), source)
                    let moved = c.text
                    let photoEnd = NSMaxRange((moved as NSString).range(of: "![alt](photo.jpg)"))
                    XCTAssertEqual(c.listsEditor.selectedRange().length, 0)
                    XCTAssertEqual(c.sourceInsertionLocation, photoEnd)
                    XCTAssertTrue(destination == 0 ? moved.hasPrefix("![alt](photo.jpg)") : moved.hasSuffix("![alt](photo.jpg)"))
                    XCTAssertTrue(moved.contains("![other](photo.jpg)"))
                    if newline == "\r\n" { XCTAssertFalse(moved.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
                    XCTAssertEqual(changes, 1)
                    c.listsEditor.undoManager?.undo(); XCTAssertEqual(c.text, source)
                    c.listsEditor.undoManager?.redo(); XCTAssertEqual(c.text, moved)
                }
            }
        }
    }

    func testPhotoMoveRejectsStaleReadOnlyAndUnsafeSites() {
        let source = "![alt](photo.jpg)\n\nProse `code` and [link](somewhere)\n\n```\nliteral\n```\n\n- One\n- Two"
        let (c,w) = editor(source); defer { w.close() }
        let ref = (source as NSString).range(of: "![alt](photo.jpg)")
        c.allowsPhotoReordering = true
        for word in ["code", "link", "literal", "Two"] {
            let at = (source as NSString).range(of: word).location + 1
            XCTAssertFalse(c.movePhoto(ref, in: source, to: at))
        }
        XCTAssertFalse(c.movePhoto(ref, in: source, to: 0))
        XCTAssertFalse(c.movePhoto(ref, in: source + "stale", to: source.utf16.count))
        c.isEditable = false
        XCTAssertFalse(c.movePhoto(ref, in: source, to: source.utf16.count))
        c.isEditable = true; c.setMode(.text)
        XCTAssertFalse(c.movePhoto(ref, in: source, to: source.utf16.count))
        XCTAssertEqual(c.text, source)
    }

    func testSingleReturnPhotoTargetsAndMovesDoNotAddBlankLines() throws {
        for newline in ["\n", "\r\n", "\r"] {
            let source = ["First words", "Second words", "![alt](photo.jpg)", "Third words"].joined(separator: newline)
            let ns = source as NSString
            let locations = MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false)
            for word in ["First", "Second", "![alt]", "Third"] {
                XCTAssertTrue(locations.contains(ns.range(of: word).location), source)
            }
            XCTAssertFalse(locations.contains(ns.range(of: "words").location))
            let (c,w) = editor(source); defer { w.close() }
            c.allowsPhotoReordering = true; c.photoDropsAtBlockBoundaries = true
            c.listsEditor.undoManager?.groupsByEvent = false
            XCTAssertTrue(c.movePhoto(ns.range(of: "![alt](photo.jpg)"), in: source, to: ns.range(of: "Second").location))
            XCTAssertEqual(c.text, ["First words", "![alt](photo.jpg)", "Second words", "Third words"].joined(separator: newline))
            c.listsEditor.undoManager?.undo(); XCTAssertEqual(c.text, source)
        }
    }

    func testRenderBackspaceDeletesLastListCharacterBeforeOutdenting() {
        for newline in ["\n", "\r\n", "\r"] {
            for marker in ["- ", "1. "] {
                for character in ["A", "😀", "e\u{301}"] {
                    let prefix = "- Parent" + newline
                    let source = prefix + "  " + marker + character + newline + "- Following"
                    let (c,w) = editor(source); defer { w.close() }
                    c.tabWidth = 2
                    let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                    c.goToSourceLocation((prefix + "  " + marker + character).utf16.count)
                    v.deleteBackward(nil)
                    let empty = prefix + "  " + marker + newline + "- Following"
                    XCTAssertEqual(c.text, empty)
                    XCTAssertEqual(c.sourceInsertionLocation, (prefix + "  " + marker).utf16.count)
                    v.deleteBackward(nil)
                    let outdented = prefix + marker + newline + "- Following"
                    XCTAssertEqual(c.text, outdented)
                    XCTAssertEqual(c.sourceInsertionLocation, (prefix + marker).utf16.count)
                    v.undoManager?.undo(); XCTAssertEqual(c.text, empty)
                    v.undoManager?.undo(); XCTAssertEqual(c.text, source)
                    v.undoManager?.redo(); XCTAssertEqual(c.text, empty)
                    v.undoManager?.redo(); XCTAssertEqual(c.text, outdented)
                }
            }
        }
    }

    func testRenderDeletingSelectedOrForwardListTextDoesNotOutdent() {
        for selected in [false, true] {
            let source = "- Parent\n  - AB\n- Following"
            let (c,w) = editor(source); defer { w.close() }
            let v = c.listsEditor
            let a = (v.string as NSString).range(of: "AB").location
            v.setSelectedRange(NSRange(location: a, length: selected ? 1 : 0))
            if selected { v.deleteBackward(nil) } else { v.deleteForward(nil) }
            XCTAssertEqual(c.text, "- Parent\n  - B\n- Following")
        }
    }

    func testRenderBlockFormattingAppliesToSelectedLinesWithExactUndo() {
        for newline in ["\n", "\r\n", "\r"] {
            for kind in ["bullet", "number", "check", "heading", "quote", "quoteLines", "indent"] {
                let lines = ["# Before", "", "**Alpha**", "Beta 😀", "Gamma", "", "After"]
                let source = lines.joined(separator: newline)
                let (c,w) = editor(source); defer { w.close() }
                let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                let visible = v.string as NSString
                let start = visible.range(of: "Alpha").location + 1
                let end = NSMaxRange(visible.range(of: "Beta 😀"))
                v.setSelectedRange(NSRange(location: start, length: end - start))
                let selection = v.selectedRange()
                var changes = 0; c.onTextChange = { _ in changes += 1 }
                var expected = lines
                switch kind {
                case "bullet": c.toggleUnorderedList(); expected[2] = "- **Alpha**"; expected[3] = "- Beta 😀"
                case "number": c.toggleOrderedList(); expected[2] = "1. **Alpha**"; expected[3] = "2. Beta 😀"
                case "check": c.toggleCheckboxOnCurrentLine(); expected[2] = "- [ ] **Alpha**"; expected[3] = "- [ ] Beta 😀"
                case "heading": c.toggleHeading(level: 2); expected[2] = "## **Alpha**"; expected[3] = "## Beta 😀"
                case "quote": c.toggleBlockquote(); expected[2] = "> **Alpha**"; expected[3] = "> Beta 😀"
                case "quoteLines": c.toggleBlockquoteLines(); expected[2] = "> **Alpha**"; expected[3] = "> Beta 😀"
                default: c.indentLines(); expected[2] = String(repeating: " ", count: c.tabWidth) + "**Alpha**"; expected[3] = String(repeating: " ", count: c.tabWidth) + "Beta 😀"
                }
                XCTAssertEqual(c.text, expected.joined(separator: newline), kind)
                XCTAssertEqual(changes, 1, kind)
                XCTAssertGreaterThan(v.selectedRange().length, 0, kind)
                v.undoManager?.undo(); XCTAssertEqual(c.text, source); XCTAssertEqual(v.selectedRange(), selection)
                v.undoManager?.redo(); XCTAssertEqual(c.text, expected.joined(separator: newline))
            }
        }
    }

    func testRenderListFormattingPreservesInlinePhotoReferencesAndUndo() {
        let source = "Alpha\n![alt](photo.jpg)\nBeta\n\nAfter"
        let (c,w) = editor(source); defer { w.close() }
        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
        v.setSelectedRange(NSRange(location: 0, length: NSMaxRange((v.string as NSString).range(of: "Beta"))))
        c.toggleUnorderedList()
        let expected = "- Alpha\n- ![alt](photo.jpg)\n- Beta\n\nAfter"
        XCTAssertEqual(c.text, expected)
        XCTAssertTrue(v.string.contains("\u{fffc}"))
        v.undoManager?.undo(); XCTAssertEqual(c.text, source)
        v.undoManager?.redo(); XCTAssertEqual(c.text, expected)
    }

    func testRenderMultilineListConversionAndOutdentPreserveSelection() {
        let source = "- **Alpha**\n- Beta 😀\n\nAfter"
        let (c,w) = editor(source); defer { w.close() }
        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
        let visible = v.string as NSString
        let start = visible.range(of: "Alpha").location
        let end = NSMaxRange(visible.range(of: "Beta 😀"))
        v.setSelectedRange(NSRange(location: start, length: end - start))
        c.toggleOrderedList()
        XCTAssertEqual(c.text, "1. **Alpha**\n2. Beta 😀\n\nAfter")
        c.indentLines()
        let indentation = String(repeating: " ", count: c.tabWidth)
        XCTAssertEqual(c.text, indentation + "1. **Alpha**\n" + indentation + "2. Beta 😀\n\nAfter")
        c.outdentLines()
        XCTAssertEqual(c.text, "1. **Alpha**\n2. Beta 😀\n\nAfter")
        c.toggleOrderedList()
        XCTAssertEqual(c.text, "**Alpha**\nBeta 😀\n\nAfter")
    }

    func testRenderCodeBlockWrapsWholeSelectedLinesAndPreservesNewlines() {
        for newline in ["\n", "\r\n", "\r"] {
            let source = ["Before", "", "Alpha", "Beta", "", "After"].joined(separator: newline)
            let (c,w) = editor(source); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let visible = v.string as NSString
            let start = visible.range(of: "Alpha").location + 1
            let end = NSMaxRange(visible.range(of: "Beta")) - 1
            v.setSelectedRange(NSRange(location: start, length: end - start))
            c.insertCodeBlock()
            let expected = ["Before", "", "```", "Alpha", "Beta", "```", "", "After"].joined(separator: newline)
            XCTAssertEqual(c.text, expected)
            v.undoManager?.undo(); XCTAssertEqual(c.text, source)
            v.undoManager?.redo(); XCTAssertEqual(c.text, expected)
        }
        let (c,w) = editor(""); defer { w.close() }
        c.insertCodeBlock()
        XCTAssertEqual(c.text, "```\n\n```\n")
        XCTAssertEqual(c.sourceInsertionLocation, 4)
        c.listsEditor.insertText("Code", replacementRange: c.listsEditor.selectedRange())
        XCTAssertEqual(c.text, "```\nCode\n```\n")
    }

    func testReadOnlyRenderRejectsBlockFormatting() {
        let source = "Alpha\nBeta"
        let (c,w) = editor(source); defer { w.close() }
        c.listsEditor.setSelectedRange(NSRange(location: 0, length: c.listsEditor.string.utf16.count))
        c.isEditable = false
        var changes = 0; c.onTextChange = { _ in changes += 1 }
        c.toggleUnorderedList(); c.toggleOrderedList(); c.toggleHeading(level: 2)
        c.toggleCheckboxOnCurrentLine(); c.toggleBlockquote(); c.toggleBlockquoteLines()
        c.indentLines(); c.outdentLines(); c.insertCodeBlock()
        XCTAssertEqual(c.text, source); XCTAssertEqual(changes, 0)
    }

    func testRenderListSelectionEndingAtNextLineStartExcludesThatLine() {
        let source = "Alpha\nBeta\nGamma"
        let (c,w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        v.setSelectedRange(NSRange(location: 0, length: (v.string as NSString).range(of: "Gamma").location))
        c.toggleUnorderedList()
        XCTAssertEqual(c.text, "- Alpha\n- Beta\nGamma")
        c.toggleUnorderedList()
        XCTAssertEqual(c.text, source)
    }

    func testTypingListMarkerBeforeExistingContentKeepsCaretAfterMarker() {
        for newline in ["\n", "\r\n", "\r"] {
            for prefix in ["", "Above 😀" + newline + newline] {
                for suffix in ["", newline + "Following", newline + newline + "Following"] {
                    for marker in ["-", "*", "+", "1."] {
                        let source = prefix + suffix
                        let (c,w) = editor(source); defer { w.close() }
                        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                        c.goToSourceLocation(prefix.utf16.count)
                        for character in marker + " " { v.insertText(String(character), replacementRange: v.selectedRange()) }
                        let marked = prefix + marker + " " + suffix
                        XCTAssertEqual(c.text, marked)
                        XCTAssertEqual(c.sourceInsertionLocation, (prefix + marker + " ").utf16.count, marked)
                        v.insertText("Item", replacementRange: v.selectedRange())
                        XCTAssertEqual(c.text, prefix + marker + " Item" + suffix)
                        v.undoManager?.undo(); XCTAssertEqual(c.text, marked)
                        v.undoManager?.redo(); XCTAssertEqual(c.text, prefix + marker + " Item" + suffix)
                    }
                }
            }
        }
    }

    func testBackspaceBeforePhotoVisitsAdjacentBlankLineThenDeletesIt() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for prefix in ["", "Above 😀" + newline, "# Title" + newline, "![previous](photo.jpg)" + newline] {
                for count in [1, 2] {
                    let source = prefix + String(repeating: newline, count: count) + "![alt](photo.jpg)"
                    let (c,w) = editor(source); defer { w.close() }
                    let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                    let photo = (v.string as NSString).range(of: "\u{fffc}", options: .backwards)
                    var changes = 0; c.onTextChange = { _ in changes += 1 }
                    v.setSelectedRange(NSRange(location: photo.location, length: 0))
                    v.deleteBackward(nil)
                    let blank = prefix.utf16.count + (count - 1) * newline.utf16.count
                    XCTAssertEqual(c.sourceInsertionLocation, blank, source)
                    XCTAssertEqual(c.text, source)
                    XCTAssertEqual(changes, 0)
                    // At document start there is no preceding character to delete.
                    if blank > 0 {
                        v.deleteBackward(nil)
                        let expected = (source as NSString).replacingCharacters(in: NSRange(location: blank - newline.utf16.count, length: newline.utf16.count), with: "")
                        XCTAssertEqual(c.text, expected, source)
                        XCTAssertEqual(changes, 1)
                        v.undoManager?.undo(); XCTAssertEqual(c.text, source)
                        v.undoManager?.redo(); XCTAssertEqual(c.text, expected)
                    }
                }
            }
        }
    }

    func testBackspaceOnAuthoredBlankLineBelowPhotoRemovesOnlyThatLine() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for suffix in ["Below", ""] {
                let source = "![alt](photo.jpg)" + newline + newline + suffix
                let (c,w) = editor(source); defer { w.close() }
                let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                let photo = (v.string as NSString).range(of: "\u{fffc}")
                let blank = NSMaxRange(photo) + newline.utf16.count
                v.setSelectedRange(NSRange(location: blank, length: 0))
                v.deleteBackward(nil)
                XCTAssertEqual(c.text, "![alt](photo.jpg)" + newline + suffix)
                XCTAssertTrue(v.string.contains("\u{fffc}"))
                v.undoManager?.undo(); XCTAssertEqual(c.text, source)
                v.undoManager?.redo(); XCTAssertEqual(c.text, "![alt](photo.jpg)" + newline + suffix)
            }
        }
    }

    func testFixedHeightIndicatorKeepsAnimatedParagraphMovementAndReversals() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { throw XCTSkip("Reduce Motion disables interpolation") }
        for newline in ["\n", "\r\n", "\r"] {
            for mode in [EditorMode.text, .highlight, .render] {
                let source = ["First", "Middle", "Last", "Tail"].joined(separator: newline)
                let (c,w) = editor(source); defer { w.close() }
                c.flowParagraphsInRender = false; c.setMode(mode)
                c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
                c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
                let v = c.listsEditor; v.photoGapAnimationsEnabled = true
                v.performWithoutScrolling {} // Settle TextKit layout before recording baseline geometry.
                let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
                let middle = (v.string as NSString).range(of: "Middle").location
                let last = (v.string as NSString).range(of: "Last").location
                let tail = (v.string as NSString).range(of: "Tail").location
                func y(_ position: Int) throws -> CGFloat { try XCTUnwrap(v.insertionRect(at: position)).minY }
                func show(_ position: Int) throws {
                    let rect = try XCTUnwrap(v.insertionRect(at: position))
                    v.showPhotoDropGap(source: position, rendered: position, marker: rect, pointerY: rect.minY)
                    XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
                }
                let initialMiddle = try y(middle), initialTail = try y(tail)
                let selection = v.selectedRange(); var edits = 0
                c.onTextChange = { _ in edits += 1 }
                try show(middle); v.advancePhotoDropGapAnimation(fraction: 1)
                let openedMiddle = try y(middle), openedTail = try y(tail)
                XCTAssertEqual(openedMiddle, initialMiddle + 24, accuracy: 0.1)
                try show(last)
                XCTAssertEqual(try y(middle), openedMiddle, accuracy: 0.1, "Retarget must not snap the outgoing paragraph")
                XCTAssertEqual(try y(tail), openedTail, accuracy: 0.1)
                v.advancePhotoDropGapAnimation(fraction: 0.5)
                XCTAssertEqual(try y(middle), initialMiddle + 12, accuracy: 0.1)
                XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
                XCTAssertEqual(try y(tail), initialTail + 24, accuracy: 0.1, "Transfer one gap, don't grow the whole document")
                try show(middle)
                XCTAssertEqual(try y(middle), initialMiddle + 12, accuracy: 0.1, "Mid-animation reversal must be continuous")
                v.advancePhotoDropGapAnimation(fraction: 0.5)
                XCTAssertEqual(try y(middle), initialMiddle + 18, accuracy: 0.1)
                XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
                XCTAssertEqual(try y(tail), initialTail + 24, accuracy: 0.1)
                v.advancePhotoDropGapAnimation(fraction: 1)
                XCTAssertEqual(try y(middle), openedMiddle, accuracy: 0.1)
                XCTAssertEqual(c.text, source); XCTAssertEqual(v.selectedRange(), selection); XCTAssertEqual(edits, 0)
                v.clearPhotoDropGap(animated: true); v.advancePhotoDropGapAnimation(fraction: 1)
                XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
                XCTAssertEqual(try y(tail), initialTail, accuracy: 0.1)
            }
        }
    }

    func testMovingPlaceholderRestoresSharedParagraphAndTopInsetOnInterruption() throws {
        for animated in [false, true] {
            let (c,w) = editor("First\nLast"); defer { w.close() }
            let v = c.listsEditor; v.photoGapAnimationsEnabled = animated
            let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
            let inset = v.textContainerInset
            let last = (v.string as NSString).range(of: "Last").location
            // Before Last and EOF share one paragraph: closing/opening overlays must compose.
            for position in [0, last, v.string.utf16.count, last, 0] {
                let rect = try XCTUnwrap(v.insertionRect(at: position))
                v.showPhotoDropGap(source: position, rendered: position, marker: rect, pointerY: rect.minY)
                v.advancePhotoDropGapAnimation(fraction: 0.5)
            }
            c.finishEditingSession()
            v.advancePhotoDropGapAnimation(fraction: 1)
            XCTAssertNil(v.photoDropIndicator)
            XCTAssertEqual(v.textContainerInset, inset)
            XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
            XCTAssertEqual(c.text, "First\nLast")
        }
    }

    func testInternalPhotoMoveCommitsMovingPlaceholderWithExactUndoRedo() throws {
        let source = "Above\n![alt](photo.jpg)\nMiddle\nLast\nTail"
        let (c,w) = editor(source); defer { w.close() }
        c.allowsPhotoReordering = true; c.flowParagraphsInRender = false
        w.setContentSize(NSSize(width: 700, height: 600))
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
        let v = c.listsEditor; v.photoGapAnimationsEnabled = true
        v.undoManager?.groupsByEvent = false
        let scroll = try XCTUnwrap(v.enclosingScrollView)
        scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        v.setFrameSize(NSSize(width: 700, height: 1000))
        v.textContainer?.containerSize = NSSize(width: 668, height: CGFloat.greatestFiniteMagnitude)
        scroll.contentView.scroll(to: .zero)
        v.performWithoutScrolling {}
        let photo = (v.string as NSString).range(of: "\u{FFFC}")
        v.onPhotoPointerDown?(photo)
        for word in ["Last", "Above", "Tail"] {
            let range = (v.string as NSString).range(of: word)
            let rect = try XCTUnwrap(v.insertionRect(at: range.location))
            v.onPhotoDrag?(NSPoint(x: 200, y: rect.minY), false)
            v.advancePhotoGapAnimation(fraction: 1)
            v.advancePhotoDropGapAnimation(fraction: 0.5)
            XCTAssertEqual(c.text, source)
        }
        v.advancePhotoDropGapAnimation(fraction: 1)
        let marker = try XCTUnwrap(v.photoDropIndicator)
        let destination = try XCTUnwrap(v.photoDropGapSource)
        XCTAssertEqual(destination, (source as NSString).range(of: "Tail").location)
        v.onPhotoDrag?(NSPoint(x: 200, y: marker.midY), true)
        v.advancePhotoGapAnimation(fraction: 1)
        let moved = "Above\nMiddle\nLast\n![alt](photo.jpg)\nTail"
        XCTAssertEqual(c.text, moved)
        XCTAssertNil(v.photoDropIndicator)
        v.undoManager?.undo(); XCTAssertEqual(c.text, source)
        v.undoManager?.redo(); XCTAssertEqual(c.text, moved)
    }

    func testPhotoHoverGapOpens24PointsAndKeepsDropBoundaryStable() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { throw XCTSkip("Reduce Motion disables interpolation") }
        let source = "Above\nMiddle\nLast"
        for mode in [EditorMode.text, .highlight, .render] {
            let (c,w) = editor(source); defer { w.close() }
            c.flowParagraphsInRender = false
            c.setMode(mode); c.photoDropsAtBlockBoundaries = true
            c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
            let v = c.listsEditor; v.photoGapAnimationsEnabled = true
            let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
            let target = (v.string as NSString).range(of: "Middle")
            let before = try XCTUnwrap(v.insertionRect(at: target.location))
            let point = NSPoint(x: 200, y: before.minY)
            let selection = v.selectedRange()
            var edits = 0; c.onTextChange = { _ in edits += 1 }
            XCTAssertTrue(c.updateFileDrop(at: point, commit: false))
            v.advancePhotoDropGapAnimation(fraction: 0.5)
            XCTAssertEqual(v.photoDropGapHeight, 12, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
            let halfY = try XCTUnwrap(v.insertionRect(at: target.location)).minY
            XCTAssertGreaterThan(halfY, before.minY + 5)
            v.advancePhotoDropGapAnimation(fraction: 1)
            XCTAssertEqual(v.photoDropGapHeight, 24, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
            XCTAssertGreaterThan(try XCTUnwrap(v.insertionRect(at: target.location)).minY, halfY + 5)
            for y in [point.y, point.y + 12, point.y + 23] {
                XCTAssertTrue(c.updateFileDrop(at: NSPoint(x: 300, y: y), commit: false))
                XCTAssertEqual(v.photoDropGapSource, 6)
            }
            XCTAssertEqual(c.text, source); XCTAssertEqual(v.string, original.string)
            XCTAssertEqual(v.selectedRange(), selection); XCTAssertEqual(edits, 0)
            XCTAssertTrue(c.updateFileDrop(at: point, commit: true))
            XCTAssertEqual(c.sourceInsertionLocation, 6)
            XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
            c.endFileDrop(); XCTAssertNil(v.photoDropIndicator)
            // Cancellation closes through intermediate heights and restores attributes.
            XCTAssertTrue(c.updateFileDrop(at: point, commit: false))
            v.advancePhotoDropGapAnimation(fraction: 1)
            v.clearPhotoDropGap(animated: true)
            v.advancePhotoDropGapAnimation(fraction: 0.5)
            XCTAssertEqual(v.photoDropGapHeight, 12, accuracy: 0.01)
            v.advancePhotoDropGapAnimation(fraction: 1)
            XCTAssertNil(v.photoDropIndicator)
            XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
        }
    }

    func testPhotoDropGapAtDocumentEdgesRestoresLayoutAndSource() throws {
        for source in ["", "First\nLast", "First\nLast\n"] {
            for mode in [EditorMode.text, .highlight, .render] {
                let (c,w) = editor(source); defer { w.close() }
                c.flowParagraphsInRender = false; c.setMode(mode)
                c.photoDropsAtBlockBoundaries = true
                let v = c.listsEditor
                let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
                let inset = v.textContainerInset
                for end in [false, true] {
                    let position = end ? v.string.utf16.count : 0
                    let caret = try XCTUnwrap(v.insertionRect(at: position))
                    let y = end ? caret.maxY + 4 : caret.minY - 4
                    XCTAssertTrue(c.updateFileDrop(at: NSPoint(x: 100, y: y), commit: false))
                    XCTAssertEqual(v.photoDropGapSource, end ? source.utf16.count : 0)
                    XCTAssertEqual(try XCTUnwrap(v.photoDropIndicator).height, 24)
                    XCTAssertGreaterThanOrEqual(try XCTUnwrap(v.photoDropIndicator).minY, 0)
                    XCTAssertEqual(c.text, source)
                    if !end {
                        XCTAssertEqual(try XCTUnwrap(v.insertionRect(at: 0)).minY, caret.minY + 24, accuracy: 0.1)
                    }
                    c.endFileDrop()
                    XCTAssertEqual(v.textContainerInset, inset)
                    XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
                    XCTAssertNil(v.photoDropIndicator)
                }
            }
        }
    }

    func testNativeFileDropLifecycleDeliversThePreviewedBoundary() throws {
        let source = "First paragraph with many words.\n\nSecond paragraph."
        let (c,w) = editor(source); defer { w.close() }
        c.photoDropsAtBlockBoundaries = true
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
        let v = c.listsEditor
        let rect = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "paragraph")))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        let info = PhotoDragInfo(window: w, point: v.convert(point, to: nil))
        defer { info.draggingPasteboard.releaseGlobally() }
        var delivered: Int?
        c.onFileDrop = { board in
            XCTAssertTrue(board === info.draggingPasteboard)
            delivered = c.sourceInsertionLocation
            return true
        }
        XCTAssertEqual(v.draggingEntered(info), .copy)
        XCTAssertNotNil(v.photoDropIndicator)
        XCTAssertEqual(v.draggingUpdated(info), .copy)
        let target = try XCTUnwrap(c.photoDropTarget(at: point, locations: MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false)))
        XCTAssertTrue(v.prepareForDragOperation(info))
        XCTAssertTrue(v.performDragOperation(info))
        XCTAssertEqual(delivered, target.source)
        XCTAssertNil(v.photoDropIndicator); XCTAssertEqual(c.text, source)
        XCTAssertEqual(v.draggingEntered(info), .copy)
        v.draggingExited(info); XCTAssertNil(v.photoDropIndicator)
        c.isEditable = false
        XCTAssertEqual(v.draggingEntered(info), [])
        XCTAssertFalse(v.prepareForDragOperation(info)); XCTAssertFalse(v.performDragOperation(info))
    }

    func testImportedPhotoHoverAndDropUseTheSameWholeLineBoundary() throws {
        for newline in ["\n", "\r\n"] {
            let source = ["A long paragraph with **bold** words 😀 and more prose.", "Second paragraph.", "![alt](photo.jpg)", "Last paragraph."].joined(separator: newline)
            for mode in [EditorMode.text, .highlight, .render] {
                let (c, w) = editor(source); defer { w.close() }
                c.setMode(mode); c.photoDropsAtBlockBoundaries = true
                c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
                c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
                let v = c.listsEditor
                v.setSelectedRange(NSRange(location: 3, length: 2))
                let selection = v.selectedRange()
                let middle = (v.string as NSString).range(of: "paragraph")
                let rect = try XCTUnwrap(v.boundingRect(for: middle))
                let locations = MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false)
                for y in [rect.minY + 1, rect.maxY - 1] {
                    var chosen: Int?
                    for x in [CGFloat(20), CGFloat(350), CGFloat(650)] {
                        let point = NSPoint(x: x, y: y)
                        XCTAssertTrue(c.updateFileDrop(at: point, commit: false))
                        let marker = try XCTUnwrap(v.photoDropIndicator)
                        XCTAssertGreaterThan(marker.width, rect.width)
                        XCTAssertEqual(c.text, source); XCTAssertEqual(v.selectedRange(), selection)
                        let target = try XCTUnwrap(c.photoDropTarget(at: point, locations: locations))
                        XCTAssertEqual(marker, target.marker)
                        if let chosen { XCTAssertEqual(target.source, chosen) }
                        chosen = target.source
                        XCTAssertTrue(c.updateFileDrop(at: point, commit: true))
                        XCTAssertEqual(c.sourceInsertionLocation, target.source)
                        XCTAssertTrue(locations.contains(target.source))
                        if target.source > 0 && target.source < source.utf16.count {
                            XCTAssertEqual((source as NSString).substring(with: NSRange(location: target.source - 1, length: 1)), "\n")
                        }
                        c.endFileDrop()
                        XCTAssertNil(v.photoDropIndicator)
                        XCTAssertEqual(v.selectedRange(), selection); XCTAssertEqual(c.text, source)
                    }
                }
            }
        }
    }

    func testImportCaretIsImmediatelyAfterPhotoAcrossRefreshAndModes() throws {
        for suffix in ["", "\n", "\nBelow"] {
            for mode in [EditorMode.text, .highlight, .render] {
                let source = "Above\n![alt](photo.jpg)" + suffix
                let end = NSMaxRange((source as NSString).range(of: "![alt](photo.jpg)"))
                let (c,w) = editor(source); defer { w.close() }
                c.setMode(mode)
                c.placeCaretAfterPhoto(endingAt: end)
                func expected() -> Int {
                    mode == .render ? NSMaxRange((c.listsEditor.string as NSString).range(of: "\u{FFFC}")) : end
                }
                XCTAssertEqual(c.listsEditor.selectedRange(), NSRange(location: expected(), length: 0))
                c.refreshImages()
                XCTAssertEqual(c.listsEditor.selectedRange(), NSRange(location: expected(), length: 0))
                if mode == .render {
                    c.listsEditor.insertText("New", replacementRange: c.listsEditor.selectedRange())
                    XCTAssertTrue(c.text.contains("![alt](photo.jpg)\nNew"))
                }
            }
        }
    }

    func testDropBelowDocumentAlwaysTargetsEOF() throws {
        for source in ["", "Last words", "Last words\n", "Last words\n\n", "Last words\r\n", "![alt](photo.jpg)", "![alt](photo.jpg)\n"] {
            for mode in [EditorMode.text, .highlight, .render] {
                let (c,w) = editor(source); defer { w.close() }
                c.setMode(mode); c.photoDropsAtBlockBoundaries = true
                c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
                c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
                let v = c.listsEditor
                let viewport = try XCTUnwrap(v.enclosingScrollView).contentSize
                XCTAssertGreaterThanOrEqual(v.frame.height, viewport.height, source)
                let locations = MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false)
                let point = NSPoint(x: 300, y: max(v.bounds.maxY, 600) - 5)
                let target = try XCTUnwrap(c.photoDropTarget(at: point, locations: locations), source)
                XCTAssertEqual(target.source, source.utf16.count, "\(mode): \(source.debugDescription)")
                XCTAssertTrue(c.updateFileDrop(at: point, commit: true))
                XCTAssertEqual(c.sourceInsertionLocation, source.utf16.count)
            }
        }
    }

    func testPhotoImportDropEmptyReadOnlyAndChangedSource() throws {
        let (c,w) = editor(""); defer { w.close() }
        c.photoDropsAtBlockBoundaries = true
        XCTAssertTrue(c.updateFileDrop(at: .zero, commit: false))
        XCTAssertNotNil(c.listsEditor.photoDropIndicator)
        XCTAssertTrue(c.updateFileDrop(at: .zero, commit: true)); XCTAssertEqual(c.sourceInsertionLocation, 0)
        c.endFileDrop()
        c.text = "Changed text"
        c.isEditable = false
        XCTAssertFalse(c.updateFileDrop(at: .zero, commit: false)); XCTAssertNil(c.listsEditor.photoDropIndicator)
        c.isEditable = true
        XCTAssertTrue(c.updateFileDrop(at: .zero, commit: true)); XCTAssertEqual(c.sourceInsertionLocation, 0)
        c.endFileDrop(); XCTAssertEqual(c.text, "Changed text")
    }

    func testPhotoPreviewKeepsTheClickedImagePointUnderTheCursor() throws {
        for anchor in [NSPoint(x: 0.1, y: 0.15), NSPoint(x: 0.5, y: 0.5), NSPoint(x: 0.9, y: 0.85)] {
            let source = "Above\n![alt](photo.jpg)\nBelow"
            let (c,w) = editor(source); defer { w.close() }
            c.allowsPhotoReordering = true
            c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
            let v = c.listsEditor
            let range = (v.string as NSString).range(of: "\u{FFFC}")
            let rect = try XCTUnwrap(v.boundingRect(for: range))
            let origin = NSPoint(x: rect.minX + anchor.x * rect.width,
                                 y: rect.minY + (v.isFlipped ? anchor.y : 1 - anchor.y) * rect.height)
            let host = try XCTUnwrap(w.contentView?.superview)
            func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: v.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            v.mouseDown(with: try event(.leftMouseDown, origin))
            for delta in [NSPoint(x: 20, y: 20), NSPoint(x: -30, y: 45)] {
                let point = NSPoint(x: origin.x + delta.x, y: origin.y + delta.y)
                v.mouseDragged(with: try event(.leftMouseDragged, point))
                let frame = try XCTUnwrap(v.photoDragPreviewFrame)
                let cursor = v.convert(point, to: host)
                XCTAssertEqual(frame.minX + anchor.x * frame.width, cursor.x, accuracy: 0.01)
                XCTAssertEqual(frame.minY + (host.isFlipped ? anchor.y : 1 - anchor.y) * frame.height, cursor.y, accuracy: 0.01)
                XCTAssertLessThanOrEqual(frame.width, 144)
                XCTAssertLessThanOrEqual(frame.height, 112)
                XCTAssertEqual(c.text, source)
            }
            v.cancelOperation(nil)
            XCTAssertNil(v.photoDragPreviewFrame)
            XCTAssertEqual(c.text, source)
        }
    }

    func testPhotoLiftFollowsPointerWithoutEditingAndCleansUp() throws {
        let source = "Above\n![alt](photo.jpg)\nBelow"
        for ending in 0..<6 {
            let (c,w) = editor(source); defer { w.close() }
            c.allowsPhotoReordering = true
            c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
            let v = c.listsEditor
            let range = (v.string as NSString).range(of: "\u{FFFC}")
            let rect = try XCTUnwrap(v.boundingRect(for: range))
            let below = (v.string as NSString).range(of: "Below")
            let beforeY = try XCTUnwrap(v.boundingRect(for: below)).minY
            let originalVisible = v.string
            let origin = NSPoint(x: rect.midX, y: rect.midY)
            func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: v.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            var changes = 0; c.onTextChange = { _ in changes += 1 }
            v.mouseDown(with: try event(.leftMouseDown, origin))
            XCTAssertNil(v.liftedPhotoRange)
            v.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: origin.x + 20, y: origin.y + 20)))
            XCTAssertEqual(v.liftedPhotoRange, range)
            let collapsedY = try XCTUnwrap(v.boundingRect(for: below)).minY
            XCTAssertGreaterThan(beforeY - collapsedY, rect.height - 2)
            XCTAssertEqual(v.string, originalVisible, "Display collapse must preserve rendered/source index mapping")
            let first = try XCTUnwrap(v.photoDragPreviewFrame)
            XCTAssertLessThanOrEqual(first.width, 144); XCTAssertLessThanOrEqual(first.height, 112)
            XCTAssertEqual(first.width / first.height, 2, accuracy: 0.01)
            v.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: origin.x + 70, y: origin.y + 20)))
            XCTAssertEqual(try XCTUnwrap(v.photoDragPreviewFrame).minX - first.minX, 50, accuracy: 0.01)
            XCTAssertEqual(c.text, source); XCTAssertEqual(changes, 0)
            switch ending {
            case 0: v.cancelOperation(nil)
            case 1: v.mouseUp(with: try event(.leftMouseUp, NSPoint(x: -100, y: -100)))
            case 2: c.setMode(.text)
            case 3: c.isEditable = false
            case 4: c.finishEditingSession()
            default: c.text = "Changed document"
            }
            XCTAssertNil(v.photoDragPreviewFrame); XCTAssertNil(v.liftedPhotoRange); XCTAssertNil(v.photoDropIndicator)
            XCTAssertEqual(c.text, ending == 5 ? "Changed document" : source)
            XCTAssertEqual(changes, 0)
            if ending == 0 || ending == 1 || ending == 3 || ending == 4 {
                XCTAssertEqual(try XCTUnwrap(v.boundingRect(for: below)).minY, beforeY, accuracy: 0.5)
            }
        }
    }

    func testCollapsedPhotoKeepsAuthoredBlankLinesAndDropMapping() throws {
        for newline in ["\n", "\r\n"] {
            for gap in [newline, newline + newline] {
                let source = "Above" + newline + "![alt](photo.jpg)" + gap + "Last words"
                let (c,w) = editor(source); defer { w.close() }
                c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
                c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
                let v = c.listsEditor
                let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
                let photo = (v.string as NSString).range(of: "\u{FFFC}")
                let last = (v.string as NSString).range(of: "Last words")
                let before = try XCTUnwrap(v.boundingRect(for: last))
                v.showPhotoDragPreview(photo, at: .zero)
                let after = try XCTUnwrap(v.boundingRect(for: last))
                XCTAssertLessThan(after.minY, before.minY - 50)
                XCTAssertEqual(v.string, original.string)
                let locations = MarkdownImageParser.blockInsertionLocations(in: source, recognizesFrontmatter: false)
                let target = try XCTUnwrap(c.photoDropTarget(at: NSPoint(x: 40, y: after.minY), locations: locations))
                XCTAssertEqual(target.source, (source as NSString).range(of: "Last words").location)
                v.clearPhotoDragPresentation()
                XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
                XCTAssertEqual(c.text, source)
            }
        }
    }

    func testPhotoGapAnimationInterpolatesWithoutEditingOtherParagraphs() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { throw XCTSkip("System Reduce Motion disables animation") }
        let source = "# Heading with spaces\n\nAbove\n![alt](photo.jpg)\nBelow"
        let (c,w) = editor(source); defer { w.close() }
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
        let v = c.listsEditor
        v.photoGapAnimationsEnabled = true
        v.performWithoutScrolling {}
        let original = NSAttributedString(attributedString: try XCTUnwrap(v.textStorage))
        let photo = (v.string as NSString).range(of: "\u{FFFC}")
        let paragraph = (v.string as NSString).paragraphRange(for: photo)
        let prefix = NSRange(location: 0, length: paragraph.location)
        let below = (v.string as NSString).range(of: "Below")
        let startY = try XCTUnwrap(v.boundingRect(for: below)).minY
        var edits = 0; c.onTextChange = { _ in edits += 1 }
        v.showPhotoDragPreview(photo, at: .zero)
        let initialY = try XCTUnwrap(v.boundingRect(for: below)).minY
        XCTAssertEqual(initialY, startY, accuracy: 1, "Lifting the photo must preserve its full gap before the first animation tick")
        v.advancePhotoGapAnimation(fraction: 0.1)
        let earlyY = try XCTUnwrap(v.boundingRect(for: below)).minY
        XCTAssertLessThan(earlyY, initialY)
        XCTAssertGreaterThan(earlyY, startY - 20, "The first frames must ease closed without losing the image height")
        v.advancePhotoGapAnimation(fraction: 0.5)
        let halfwayY = try XCTUnwrap(v.boundingRect(for: below)).minY
        XCTAssertLessThan(halfwayY, earlyY - 20)
        XCTAssertTrue(try XCTUnwrap(v.textStorage).attributedSubstring(from: prefix).isEqual(to: original.attributedSubstring(from: prefix)))
        v.advancePhotoGapAnimation(fraction: 1)
        let collapsedY = try XCTUnwrap(v.boundingRect(for: below)).minY
        XCTAssertLessThan(collapsedY, halfwayY - 20)
        XCTAssertEqual(v.string, original.string); XCTAssertEqual(c.text, source); XCTAssertEqual(edits, 0)
        v.clearPhotoDragPresentation(animated: true)
        v.advancePhotoGapAnimation(fraction: 0.5)
        let openingY = try XCTUnwrap(v.boundingRect(for: below)).minY
        XCTAssertGreaterThan(openingY, collapsedY + 20); XCTAssertLessThan(openingY, startY - 20)
        v.advancePhotoGapAnimation(fraction: 1)
        XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
        v.animatePhotoInsertion(photo)
        XCTAssertLessThan(try XCTUnwrap(v.boundingRect(for: below)).minY, startY - 50)
        v.advancePhotoGapAnimation(fraction: 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(v.boundingRect(for: below)).minY, collapsedY + 20)
        v.advancePhotoGapAnimation(fraction: 1)
        XCTAssertTrue(try XCTUnwrap(v.textStorage).isEqual(to: original))
        XCTAssertEqual(c.text, source); XCTAssertEqual(edits, 0)
        v.showPhotoDragPreview(photo, at: .zero)
        v.advancePhotoGapAnimation(fraction: 0.5)
        c.text = "Different document"
        v.advancePhotoGapAnimation(fraction: 1)
        XCTAssertEqual(c.text, "Different document"); XCTAssertFalse(v.string.contains("\u{FFFC}"))
    }

    func testPhotoPointerClickDragAndEscapeAreDistinct() throws {
        let source = "Above\n\n![alt](photo.jpg)\n\nBelow"
        let (c,w) = editor(source); defer { w.close() }
        c.allowsPhotoReordering = true
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded()
        c.viewDidLayout()
        c.refreshImages()
        let v = c.listsEditor
        var previews = 0; c.onImagePreview = { _ in previews += 1 }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: v.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let image = (v.string as NSString).range(of: "\u{fffc}")
        let rect = try XCTUnwrap(v.boundingRect(for: image))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        v.mouseDown(with: event(.leftMouseDown, point)); v.mouseUp(with: event(.leftMouseUp, point))
        XCTAssertEqual(previews, 1); XCTAssertEqual(c.text, source)
        let tail = try XCTUnwrap(v.boundingRect(for: NSRange(location: v.string.utf16.count - 1, length: 1)))
        let target = NSPoint(x: rect.midX, y: tail.maxY + 2)
        // Exercise pointer routing independently of the headless window's clip-view layout.
        // Source reordering and exact undo are covered above; native drag layout is checked in-app.
        var dragCommits: [Bool] = []
        v.onPhotoDrag = { _, commit in
            dragCommits.append(commit)
            v.photoDropIndicator = commit ? nil : NSRect(x: 0, y: 0, width: 100, height: 3)
            if commit {
                // Destination lookup happens in collapsed geometry before restoration.
                XCTAssertNotNil(v.photoDragPreviewFrame)
                v.clearPhotoDragPresentation()
            } else { v.showPhotoDragPreview(image, at: target) }
        }
        v.mouseDown(with: event(.leftMouseDown, point)); v.mouseDragged(with: event(.leftMouseDragged, target))
        XCTAssertEqual(dragCommits, [false])
        XCTAssertNotNil(v.photoDropIndicator)
        v.cancelOperation(nil)
        XCTAssertNil(v.photoDropIndicator); XCTAssertEqual(c.text, source); XCTAssertEqual(previews, 1)
        v.mouseDown(with: event(.leftMouseDown, point)); v.mouseDragged(with: event(.leftMouseDragged, target))
        v.mouseUp(with: event(.leftMouseUp, target))
        XCTAssertEqual(dragCommits, [false, false, true])
        XCTAssertNil(v.photoDropIndicator); XCTAssertEqual(previews, 1)
        XCTAssertEqual(c.text, source)
    }

    func testPhotoPreviewDoesNotEditAndRejectsStaleGesture() {
        let source = "Above\n\n![alt](photo.jpg)\n\nBelow"
        let (c,w) = editor(source); defer { w.close() }
        let photo = (c.listsEditor.string as NSString).range(of: "\u{fffc}")
        var previews: [String] = []; var edits = 0
        c.onImagePreview = { previews.append($0) }; c.onTextChange = { _ in edits += 1 }
        c.beginPhotoInteraction(photo); c.previewPhoto(photo)
        XCTAssertEqual(previews, ["photo.jpg"]); XCTAssertEqual(edits, 0); XCTAssertEqual(c.text, source)
        c.beginPhotoInteraction(photo); c.text = "Different entry"
        c.previewPhoto(photo); XCTAssertEqual(previews.count, 1)
    }

    func testPhotoSpacingTracksLineSpacingWithoutEditingSource() {
        for source in ["Above\n\n![alt](photo.jpg)\n\nBelow", "Above ![alt](photo.jpg) Below", "- Above ![alt](photo.jpg) Below", "> Above ![alt](photo.jpg) Below", "![alt](photo.jpg)", "Above\r\n\r\n![alt](photo.jpg)\r\n\r\nBelow"] {
            let (c, w) = editor(source); defer { w.close() }
            var changes = 0; c.onTextChange = { _ in changes += 1 }
            for unavailable in [false, true] {
                c.imageProvider = { _ in unavailable ? nil : NSImage(size: NSSize(width: 600, height: 300)) }
                for spacing in [2.0, 5.0, 0.0, 2.0] {
                    c.lineSpacing = spacing
                    let view = c.listsEditor
                    let image = (view.string as NSString).range(of: "\u{fffc}")
                    let style = view.textStorage?.attribute(.paragraphStyle, at: image.location, effectiveRange: nil) as? NSParagraphStyle
                    XCTAssertEqual(style?.paragraphSpacingBefore, spacing * 4)
                    XCTAssertEqual(style?.paragraphSpacing, spacing * 4)
                    XCTAssertEqual(style?.lineSpacing, 0)
                    XCTAssertEqual(c.text, source)
                    view.setSelectedRange(image)
                    view.moveLeft(nil)
                    XCTAssertEqual(view.selectedRange().length, 0)
                }
            }
            XCTAssertEqual(changes, 0)
            c.setMode(.text); XCTAssertEqual(c.text, source)
            c.setMode(.render); XCTAssertEqual(c.text, source)
        }
    }

    func testPhotoCaretStopsAndSelectionNeverEditSource() {
        let fixtures = ["Earlier\n\nAbove ![alt](photo.jpg) Below", "Above\n\n![alt](photo.jpg)\n\nBelow", "Above ![alt](photo.jpg) Below", "- Above ![alt](photo.jpg) Below", "> Above ![alt](photo.jpg) Below", "1. Above ![alt](photo.jpg) Below", "😀 Above\r\n\r\n![alt](photo.jpg)\r\n\r\nBelow", "![alt](photo.jpg)\n\nBelow", "Above\n\n![alt](photo.jpg)", "# Title\n\n![alt](photo.jpg)\n\nBelow", "![alt](photo.jpg)"]
        for source in fixtures {
            let (c, w) = editor(source); defer { w.close() }
            let v = c.listsEditor, visible = c.listsEditor.string as NSString
            let photo = visible.range(of: "\u{fffc}")
            let b = photo.location, a = NSMaxRange(photo)
            var p = b, n = a
            while p > 0 && [10,13].contains(visible.character(at: p - 1)) { p -= 1 }
            while n < visible.length && [10,13].contains(visible.character(at: n)) { n += 1 }
            let ns = source as NSString
            let photoLine = ns.lineRange(for: ns.range(of: "![alt](photo.jpg)"))
            let previousLine = photoLine.location > 0 ? ns.lineRange(for: NSRange(location: photoLine.location - 1, length: 0)) : nil
            let backspaceAbove = photoLine.location == ns.range(of: "![alt](photo.jpg)").location && previousLine.map { ns.substring(with: $0).trimmingCharacters(in: .newlines).isEmpty } == true
                ? b - (source.contains("\r\n") ? 2 : 1) : p
            var changes = 0; c.onTextChange = { _ in changes += 1 }
            for (start, end, action) in [(n,a,v.deleteBackward), (b,backspaceAbove,v.deleteBackward), (p,b,v.deleteForward), (a,n,v.deleteForward), (b,a,v.moveRight), (a,b,v.moveLeft), (b,a,v.moveDown), (a,b,v.moveUp), (p,b,v.moveRight), (n,a,v.moveLeft), (p,b,v.moveDown), (n,a,v.moveUp)] where start != end {
                v.setSelectedRange(NSRange(location: start, length: 0)); action(nil)
                XCTAssertEqual(v.selectedRange(), NSRange(location: end, length: 0), source)
                XCTAssertEqual(c.text, source)
            }
            for (start, action) in [(b,v.moveRightAndModifySelection), (a,v.moveLeftAndModifySelection), (b,v.moveDownAndModifySelection), (a,v.moveUpAndModifySelection)] {
                v.setSelectedRange(NSRange(location: start, length: 0)); action(nil)
                XCTAssertEqual(v.selectedRange(), photo)
                XCTAssertEqual(c.text, source)
            }
            XCTAssertEqual(changes, 0)
        }
    }

    func testVerticalArrowsFromTextColumnsSkipPhotoSeparators() {
        let source = "Above words\n\n![alt](photo.jpg)\n\nBelow words"
        let (c,w) = editor(source); defer { w.close() }
        let v = c.listsEditor, text = c.listsEditor.string as NSString
        let photo = text.range(of: "\u{fffc}")
        v.setSelectedRange(NSRange(location: text.range(of: "Below").location + 3, length: 0))
        v.moveUp(nil); XCTAssertEqual(v.selectedRange().location, NSMaxRange(photo))
        v.setSelectedRange(NSRange(location: text.range(of: "Above").location + 3, length: 0))
        v.moveDown(nil); XCTAssertEqual(v.selectedRange().location, photo.location)
        XCTAssertEqual(c.text, source)
    }

    func testPhotoDeletionCleansOneBlankLineAndUndoIsExact() {
        for newline in ["\n", "\r\n"] {
            let source = "# Title" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
            for action in 0..<3 {
                let (c, w) = editor(source); defer { w.close() }
                let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                let photo = (v.string as NSString).range(of: "\u{fffc}")
                v.setSelectedRange(action == 2 ? photo : NSRange(location: action == 0 ? NSMaxRange(photo) : photo.location, length: 0))
                if action == 1 { v.deleteForward(nil) } else { v.deleteBackward(nil) }
                XCTAssertEqual(c.text, "# Title" + newline + newline + "Below")
                v.undoManager?.undo(); XCTAssertEqual(c.text, source)
                v.undoManager?.redo(); XCTAssertEqual(c.text, "# Title" + newline + newline + "Below")
            }
        }
    }

    func testTransposeCannotStoreAnAttachmentCharacter() {
        for source in ["Above\n\n![alt](photo.jpg)\n\nBelow", "Above ![alt](photo.jpg) Below"] {
            for after in [false,true] {
                let (c,w) = editor(source); defer { w.close() }
                let v = c.listsEditor, photo = (c.listsEditor.string as NSString).range(of: "\u{fffc}")
                v.setSelectedRange(NSRange(location: after ? NSMaxRange(photo) : photo.location, length: 0))
                v.transpose(nil)
                XCTAssertEqual(c.text, source)
                XCTAssertFalse(c.text.contains("\u{fffc}"))
            }
        }
    }

    func testReturnAtPhotoEdgesStartsTheRequestedLine() {
        for (after, newline) in [(false, "\n"), (true, "\n"), (false, "\r\n"), (true, "\r\n")] {
            let source = "Above" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
            let (c,w) = editor(source); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let photo = (v.string as NSString).range(of: "\u{fffc}")
            v.setSelectedRange(NSRange(location: after ? NSMaxRange(photo) : photo.location, length: 0))
            v.insertNewline(nil)
            v.insertText("New", replacementRange: v.selectedRange())
            if newline == "\r\n" { XCTAssertFalse(c.text.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
            let ref = (c.text as NSString).range(of: "![alt](photo.jpg)")
            let typed = (c.text as NSString).range(of: "New")
            XCTAssertTrue(after ? typed.location > NSMaxRange(ref) : NSMaxRange(typed) < ref.location, c.text)
            v.undoManager?.undo(); v.undoManager?.undo(); XCTAssertEqual(c.text, source)
        }
    }

    func testFontChoicesApplyLiveAcrossModesPreservingSourceSelectionAndUndo() throws {
        let suite = "font-choice-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: store)
        settings.fontSize = 18
        let source = "# Heading\n\nBody **bold** *italic* `code`\n\n![alt](photo.jpg)\nTail"
        let (c,w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        v.undoManager?.groupsByEvent = false
        c.applyEditorSettings(settings)
        c.goToSourceLocation(source.utf16.count)
        v.insertText("!", replacementRange: v.selectedRange())
        let caret = c.sourceInsertionLocation
        var changes = 0; c.onTextChange = { _ in changes += 1 }
        func font(_ word: String) throws -> NSFont {
            let at = (v.string as NSString).range(of: word).location
            return try XCTUnwrap(v.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont)
        }
        for mode in [EditorMode.text, .highlight, .render] {
            c.setMode(mode)
            for family in FontFamily.settingsChoices {
                settings.fontFamily = family; c.applyEditorSettings(settings)
                XCTAssertEqual(try font("Body"), family.font(ofSize: 18))
                if mode != .text {
                    XCTAssertEqual(try font("bold"), family.font(ofSize: 18, weight: .bold))
                    if !family.isMonospaced {
                        XCTAssertEqual(try font("code").familyName, FontFamily.sfMono.font(ofSize: 18).familyName)
                        XCTAssertEqual(try font("italic").familyName, family.font(ofSize: 18).familyName)
                    }
                }
                XCTAssertEqual(c.text, source + "!")
                XCTAssertEqual(c.sourceInsertionLocation, caret)
            }
        }
        XCTAssertEqual(changes, 0)
        v.undoManager?.undo(); XCTAssertEqual(c.text, source)
    }

    func testHeaderSpacingIsLivePresentationWithNoGapAtDocumentStart() throws {
        let suite = "header-spacing-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: store)
        settings.headerSpacing = 12
        for newline in ["\n", "\r\n"] {
            let headings = (1...6).map { String(repeating: "#", count: $0) + " Level\($0)" }
            let source = (["# Top", "Body"] + headings + ["![alt](photo.jpg)", "Tail"]).joined(separator: newline)
            let (c,w) = editor(source); defer { w.close() }
            c.applyEditorSettings(settings)
            let v = c.listsEditor
            func style(_ word: String) throws -> NSParagraphStyle {
                let range = (v.string as NSString).range(of: word)
                return try XCTUnwrap(v.textStorage?.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
            }
            var callbacks = 0; c.onTextChange = { _ in callbacks += 1 }
            for mode in [EditorMode.text, .highlight, .render] {
                c.setMode(mode)
                c.goToSourceLocation((source as NSString).range(of: "Tail").location)
                let caret = c.sourceInsertionLocation
                settings.headerSpacing = 12; c.applyEditorSettings(settings)
                XCTAssertEqual(try style("Top").paragraphSpacingBefore, 0)
                XCTAssertEqual(try style("Body").paragraphSpacingBefore, 0)
                for level in 1...6 {
                    XCTAssertEqual(try style("Level\(level)").paragraphSpacingBefore, 12)
                    XCTAssertEqual(try style("Level\(level)").lineSpacing, 2)
                }
                if mode == .render {
                    XCTAssertEqual(try style("\u{fffc}").paragraphSpacingBefore, 8)
                    XCTAssertEqual(try style("\u{fffc}").paragraphSpacing, 8)
                }
                settings.headerSpacing = 0; c.applyEditorSettings(settings)
                XCTAssertEqual(try style("Level1").paragraphSpacingBefore, 0)
                XCTAssertEqual(c.sourceInsertionLocation, caret)
                XCTAssertEqual(c.text, source)
                XCTAssertEqual(callbacks, 0)
            }
        }
    }

    func testHeaderSpacingReconcilesEditedHeadingsAndInheritedBodyStyles() async throws {
        for mode in [EditorMode.highlight, .text, .render] {
            let source = "Body\n# Heading\nTail"
            let (c,w) = editor(source); defer { w.close() }
            c.headerSpacing = 14; c.setMode(mode)
            let v = c.listsEditor
            v.undoManager?.groupsByEvent = false
            func spacing(_ word: String) throws -> CGFloat {
                let range = (v.string as NSString).range(of: word)
                return try XCTUnwrap(v.textStorage?.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle).paragraphSpacingBefore
            }
            XCTAssertEqual(try spacing("Heading"), 14)
            c.goToSourceLocation(7)
            c.toggleHeading(level: 1)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(c.text, "Body\nHeading\nTail")
            XCTAssertEqual(try spacing("Heading"), 0)
            v.undoManager?.undo()
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(c.text, source)
            XCTAssertEqual(try spacing("Heading"), 14)
            // Deleting the preceding paragraph makes the heading the first one.
            c.setMode(.highlight)
            v.setSelectedRange(NSRange(location: 0, length: 5))
            v.insertText("", replacementRange: v.selectedRange())
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(c.text, "# Heading\nTail")
            XCTAssertEqual(try spacing("Heading"), 0)
        }
    }

    func testHighlightHeadingPreferenceUpdatesLiveWithoutChangingOtherModesOrSource() async throws {
        let suite = "highlight-headings-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: store)
        let source = "# Heading\n\nBody\n\n> Quote\n\n- List"
        let (c, w) = editor(source); defer { w.close() }
        let v = c.listsEditor
        v.undoManager?.groupsByEvent = false
        c.applyEditorSettings(settings)
        func fontSize(_ word: String) throws -> CGFloat {
            let range = (v.string as NSString).range(of: word)
            return try XCTUnwrap(v.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont).pointSize
        }
        let renderSize = try fontSize("Heading")
        c.setMode(.highlight)
        let selection = NSRange(location: 2, length: 7)
        v.setSelectedRange(selection)
        let quoteIndex = (v.string as NSString).range(of: "> Quote").location
        let quoteStyle = try XCTUnwrap(v.textStorage?.attribute(.paragraphStyle, at: quoteIndex, effectiveRange: nil) as? NSParagraphStyle)
        var callbacks = 0; c.onTextChange = { _ in callbacks += 1 }
        XCTAssertEqual(try fontSize("Heading"), CGFloat(settings.fontSize))
        settings.highlightHeaderSizes = true; c.applyEditorSettings(settings)
        XCTAssertEqual(try fontSize("Heading"), renderSize)
        XCTAssertGreaterThan(renderSize, try fontSize("Body"))
        XCTAssertEqual(v.selectedRange(), selection)
        XCTAssertEqual(c.text, source); XCTAssertEqual(v.string, source)
        XCTAssertEqual(callbacks, 0)
        let enlargedQuoteStyle = try XCTUnwrap(v.textStorage?.attribute(.paragraphStyle, at: quoteIndex, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(enlargedQuoteStyle, quoteStyle)
        settings.headerSizes = false; c.applyEditorSettings(settings)
        XCTAssertEqual(try fontSize("Heading"), renderSize)
        c.setMode(.render)
        XCTAssertEqual(try fontSize("Heading"), CGFloat(settings.fontSize))
        c.setMode(.text)
        XCTAssertEqual(try fontSize("Heading"), CGFloat(settings.fontSize))
        c.setMode(.highlight)
        v.setSelectedRange(NSRange(location: 9, length: 0))
        v.insertText("!", replacementRange: v.selectedRange())
        // Exercise the separate debounced highlighting path after an edit.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(try fontSize("Heading"), renderSize)
        XCTAssertEqual(c.text, source.replacingOccurrences(of: "Heading", with: "Heading!"))
        settings.highlightHeaderSizes = false; c.applyEditorSettings(settings)
        XCTAssertEqual(try fontSize("Heading"), CGFloat(settings.fontSize))
        v.undoManager?.undo()
        XCTAssertEqual(c.text, source)
    }

    func testLivePreferencesPreserveDraftSelectionUndoAndPhotoBlocks() {
        let suite = "live-preferences-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: store)
        let source = "# Title\n\nProse `code`\ncontinues here\n\n![alt](photo.jpg)\n\nTail"
        let (c, w) = editor(source); defer { w.close() }
        let view = c.listsEditor
        view.undoManager?.groupsByEvent = false
        c.applyEditorSettings(settings)
        c.goToSourceLocation((source as NSString).range(of: "Tail").location + 2)
        let cursor = c.sourceInsertionLocation
        var callbacks: [String] = []; c.onTextChange = { callbacks.append($0) }
        for mode in [EditorMode.render, .highlight, .text, .render] {
            c.setMode(mode)
            for theme in EditorSettings.Theme.allCases {
                settings.theme = theme; settings.markdownTheme = .gitHub
                settings.fontSize = 24; settings.lineSpacing = 6
                settings.flowParagraphsInRender.toggle()
                c.applyEditorSettings(settings)
                XCTAssertEqual(c.text, source)
                XCTAssertEqual(c.sourceInsertionLocation, cursor)
                XCTAssertEqual(c.fontSize, 24)
                XCTAssertTrue(callbacks.isEmpty)
            }
        }
        settings.flowParagraphsInRender = true; c.applyEditorSettings(settings)
        XCTAssertTrue(view.string.contains("Prose code continues here"))
        XCTAssertTrue(view.string.contains("\n\n\u{fffc}\n\n"))
        view.insertText("X", replacementRange: view.selectedRange())
        XCTAssertEqual(c.text, source.replacingOccurrences(of: "Tail", with: "TaXil"))
        settings.fontSize = 10; c.applyEditorSettings(settings)
        view.undoManager?.undo(); XCTAssertEqual(c.text, source)
    }

    func testInlinePhotosAreDisplayOnlyBlocksAndDeleteExactReference() {
        for source in ["Before ![alt](photo.jpg) after", "- Before ![alt](photo.jpg) after", "> Before\n> ![alt](photo.jpg)\n> After", "> Before ![alt](photo.jpg) after", "👩🏽‍💻 **Before** ![alt](photo.jpg) *after*", "![a](photo.jpg)![b](photo.jpg)"] {
            let (c, w) = editor(source); defer { w.close() }
            for mode in [EditorMode.render, .highlight, .text, .render] {
                c.setMode(mode)
                XCTAssertEqual(c.text, source)
                if mode != .render { XCTAssertEqual(c.listsEditor.string, source) }
            }
            let view = c.listsEditor
            let visible = view.string as NSString
            let photo = visible.range(of: "\u{fffc}")
            XCTAssertNotEqual(photo.location, NSNotFound)
            if photo.location > 0 { XCTAssertEqual(visible.substring(with: NSRange(location: photo.location - 1, length: 1)), "\n") }
            if NSMaxRange(photo) < visible.length { XCTAssertEqual(visible.substring(with: NSRange(location: NSMaxRange(photo), length: 1)), "\n") }
            view.undoManager?.groupsByEvent = false
            let reference = view.sourceForSelection?(photo)
            XCTAssertNotNil(reference)
            view.setSelectedRange(NSRange(location: NSMaxRange(photo), length: 0))
            view.deleteBackward(nil)
            let expected = (source as NSString).replacingCharacters(in: (source as NSString).range(of: reference!), with: "")
            XCTAssertEqual(c.text, expected)
            view.undoManager?.undo(); XCTAssertEqual(c.text, source)
            let restored = (view.string as NSString).range(of: "\u{fffc}")
            view.setSelectedRange(NSRange(location: restored.location, length: 0))
            view.deleteForward(nil)
            XCTAssertEqual(c.text, expected)
        }
    }

    func testPhotoBoundaryTypingStartsOwnLineAndUndoKeepsPhoto() {
        for before in [true, false] {
            let source = "Above\n![alt](photo.jpg)\nBelow"
            let (c, w) = editor(source); defer { w.close() }
            let view = c.listsEditor
            view.undoManager?.groupsByEvent = false
            let photo = (view.string as NSString).range(of: "\u{fffc}")
            view.insertText("Words", replacementRange: NSRange(location: before ? photo.location : NSMaxRange(photo), length: 0))
            XCTAssertEqual(c.text, before ? "Above\nWords\n![alt](photo.jpg)\nBelow" : "Above\n![alt](photo.jpg)\nWords\nBelow")
            view.insertText("!", replacementRange: view.selectedRange())
            XCTAssertTrue(c.text.contains("Words!"))
            XCTAssertTrue(c.text.contains("![alt](photo.jpg)"))
            view.undoManager?.undo(); view.undoManager?.undo()
            XCTAssertEqual(c.text, source)
        }
    }

    func testPhotoBoundaryTypingAddsNoBlankLineInCRLFDocuments() {
        for before in [true, false] {
            let source = "Above\r\n\r\n![alt](photo.jpg)\r\n\r\nBelow"
            let (c, w) = editor(source); defer { w.close() }
            let view = c.listsEditor
            view.undoManager?.groupsByEvent = false
            let photo = (view.string as NSString).range(of: "\u{fffc}")
            view.insertText("Words", replacementRange: NSRange(location: before ? photo.location : NSMaxRange(photo), length: 0))
            XCTAssertTrue(MarkdownEditing.sameText(c.text, before ? "Above\r\n\r\nWords\r\n![alt](photo.jpg)\r\n\r\nBelow"
                                                                  : "Above\r\n\r\n![alt](photo.jpg)\r\nWords\r\n\r\nBelow"), c.text.debugDescription)
            view.undoManager?.undo()
            XCTAssertTrue(MarkdownEditing.sameText(c.text, source))
        }
    }

    func testTypingBesideInlinePhotoSeparatesProseWithoutRewritingIt() {
        for before in [true, false] {
            let source = "Before ![alt](photo.jpg) after"
            let (c, w) = editor(source); defer { w.close() }
            let photo = (c.listsEditor.string as NSString).range(of: "\u{fffc}")
            c.listsEditor.insertText("Words", replacementRange: NSRange(location: before ? photo.location : NSMaxRange(photo), length: 0))
            XCTAssertEqual(c.text, before ? "Before \nWords\n![alt](photo.jpg) after" : "Before ![alt](photo.jpg)\nWords\n after")
        }
    }

    func testSourceModesPermitTypingWithinPhotoSyntax() {
        for mode in [EditorMode.text, .highlight] {
            let source = "Above\n![alt](photo.jpg)\nBelow"
            let (c, w) = editor(source); defer { w.close() }
            c.setMode(mode)
            let offset = (source as NSString).range(of: "alt").location + 1
            c.listsEditor.insertText("X", replacementRange: NSRange(location: offset, length: 0))
            XCTAssertEqual(c.text, source.replacingOccurrences(of: "alt", with: "aXlt"))
        }
    }

    func testComposedTypingAtPhotoBoundaryRemainsAtomic() {
        let source = "Before\n![alt](photo.jpg)\nAfter"
        let (c, w) = editor(source); defer { w.close() }
        let view = c.listsEditor
        let photo = (view.string as NSString).range(of: "\u{fffc}")
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSMaxRange(photo), length: 0))
        view.insertText("日本", replacementRange: view.markedRange())
        XCTAssertEqual(c.text, "Before\n![alt](photo.jpg)\n日本\nAfter")
    }

    func testPhotosPreserveFullDocumentAcrossModesAndResize() {
        let source = "# Title\nBefore\n![alt](photo.jpg)\nAfter 👩🏽‍💻\n"
        let (c, w) = editor(source); defer { w.close() }
        for mode in [EditorMode.render, .text, .highlight, .render] {
            c.setMode(mode)
            XCTAssertEqual(c.text, source)
            if mode == .render {
                let range = (c.listsEditor.string as NSString).range(of: "\u{fffc}")
                XCTAssertNotEqual(range.location, NSNotFound)
                XCTAssertNotNil(c.listsEditor.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil))
                XCTAssertEqual(c.listsEditor.sourceForSelection?(range), "![alt](photo.jpg)")
            } else { XCTAssertEqual(c.listsEditor.string, source) }
        }
        w.setContentSize(NSSize(width: 300, height: 500)); c.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(c.text, source)
    }
    func testDeletePhotoUndoRedoUsesSource() {
        let source = "Before\n![alt](photo.jpg)\nAfter\n"
        let (c, w) = editor(source); defer { w.close() }
        let view = c.listsEditor
        let range = (view.string as NSString).range(of: "\u{fffc}")
        view.undoManager?.groupsByEvent = false
        view.undoManager?.beginUndoGrouping()
        view.insertText("", replacementRange: range)
        view.undoManager?.endUndoGrouping()
        XCTAssertEqual(c.text, "Before\n\nAfter\n")
        XCTAssertTrue(view.undoManager?.canUndo == true)
        view.undoManager?.undo(); XCTAssertEqual(c.text, source)
        view.undoManager?.redo(); XCTAssertEqual(c.text, "Before\n\nAfter\n")
    }
    func testAdjacentTypingDoesNotSerializeAttachmentOrLoseMarkdown() {
        let source = "# Title\nBefore\n![alt](photo.jpg)\nAfter\n"
        let (c, w) = editor(source); defer { w.close() }
        var callbacks: [String] = []; c.onTextChange = { callbacks.append($0) }
        let range = (c.listsEditor.string as NSString).range(of: "After")
        c.listsEditor.insertText("Edited ", replacementRange: NSRange(location: range.location, length: 0))
        XCTAssertEqual(c.text, source.replacingOccurrences(of: "After", with: "Edited After"))
        XCTAssertEqual(callbacks.last, c.text)
        XCTAssertFalse(c.text.contains("\u{fffc}"))
    }
    func testUndoAcrossModesKeepsSourceAndPhotos() {
        let source = "# Title\n![alt](photo.jpg)\nAfter\n"
        let (c, w) = editor(source); defer { w.close() }
        let view = c.listsEditor
        view.undoManager?.groupsByEvent = false
        c.setMode(.text)
        view.insertText("More ", replacementRange: (source as NSString).range(of: "After"))
        let edited = c.text
        c.setMode(.render)
        view.undoManager?.undo(); XCTAssertEqual(c.text, source)
        c.setMode(.highlight)
        view.undoManager?.redo(); XCTAssertEqual(c.text, edited)
        c.setMode(.render)
        XCTAssertTrue(view.string.contains("\u{fffc}"))
        c.text = "# Different document"
        XCTAssertFalse(view.undoManager?.canUndo == true)
        XCTAssertEqual(c.text, "# Different document")
    }

    func testComposedTextBesidePhotoCommitsOnlySourceAndCanUndo() {
        for mode in [EditorMode.text, .highlight, .render] {
            let source = "# Title\n![alt](photo.jpg)\nAfter\n"
            let (c, w) = editor(source); defer { w.close() }
            c.setMode(mode)
            let view = c.listsEditor
            view.undoManager?.groupsByEvent = false
            var callbacks: [String] = []; c.onTextChange = { callbacks.append($0) }
            let range = (view.string as NSString).range(of: "After")
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: range.location, length: 0))
            XCTAssertTrue(callbacks.isEmpty)
            view.insertText("日本", replacementRange: view.markedRange())
            XCTAssertEqual(c.text, source.replacingOccurrences(of: "After", with: "日本After"))
            XCTAssertEqual(callbacks.last, c.text)
            view.undoManager?.undo(); XCTAssertEqual(c.text, source)
        }
    }

    func testRenderedBulkEditsNeverSerializePresentationText() {
        let source = "Hello **bold** world\n![alt](photo.jpg)\nHello again\n"
        let (controller, window) = editor(source); defer { window.close() }
        var changes: [String] = []; controller.onTextChange = { changes.append($0) }
        var notices: [String] = []; controller.onEditRejected = { notices.append($0) }
        let view = controller.listsEditor
        let visible = view.string as NSString
        let first = visible.range(of: "Hello")
        let last = visible.range(of: "Hello", options: .backwards)
        XCTAssertFalse(view.shouldChangeText(inRanges: [NSValue(range: first), NSValue(range: last)], replacementStrings: ["Bye", "Bye"]))
        XCTAssertEqual(controller.text, source)
        XCTAssertTrue(changes.isEmpty)
        view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))
        view.uppercaseWord(nil)
        XCTAssertEqual(controller.text, source)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(notices.count, 2)
    }

    func testBulkReplacementWorksInSourceModesAndUndoRestoresMarkdown() {
        for mode in [EditorMode.text, .highlight] {
            let source = "Hello **bold** world\n![alt](photo.jpg)\nHello again\n"
            let (controller, window) = editor(source); defer { window.close() }
            controller.setMode(mode)
            let view = controller.listsEditor
            view.undoManager?.groupsByEvent = false
            let first = (source as NSString).range(of: "Hello")
            let last = (source as NSString).range(of: "Hello", options: .backwards)
            _ = view.shouldChangeText(inRanges: [NSValue(range: first), NSValue(range: last)], replacementStrings: ["Bye", "Bye"])
            XCTAssertEqual(controller.text, source.replacingOccurrences(of: "Hello", with: "Bye"))
            view.undoManager?.undo()
            XCTAssertEqual(controller.text, source)
            view.setSelectedRange((view.string as NSString).range(of: "Hello"))
            view.uppercaseWord(nil)
            XCTAssertEqual(controller.text, source.replacingOccurrences(of: "Hello **", with: "HELLO **"))
        }
    }

    func testDismantlingEditorRemovesOnlyItsUndoActions() {
        for mode in [EditorMode.text, .highlight, .render] {
            var (controller, window): (MacEditorViewController?, NSWindow) = editor("Entry A")
            defer { window.close() }
            controller!.setMode(mode)
            let undo = controller!.listsEditor.undoManager!
            undo.groupsByEvent = false
            controller!.listsEditor.insertText(" edited", replacementRange: NSRange(location: 7, length: 0))
            XCTAssertTrue(undo.canUndo)
            MarkdownEditorView.dismantleNSViewController(controller!, coordinator: .init())
            window.contentViewController = nil
            controller = nil
            XCTAssertFalse(undo.canUndo, "Entry A must not leave dangling Undo actions in \(mode)")
        }
    }

    func testMovingTheTextViewWithinTheWindowKeepsTheEditorsUndo() throws {
        let (c, w) = editor("Entry A"); defer { w.close() }
        let v = c.listsEditor
        let undo = try XCTUnwrap(v.undoManager)
        undo.groupsByEvent = false
        let scroll = try XCTUnwrap(v.enclosingScrollView)
        let holder = NSView(frame: v.frame)
        v.insertText(" edited", replacementRange: NSRange(location: 7, length: 0))
        // Into a header container and back, as a host's header does.
        c.movingTextView { holder.addSubview(v); scroll.documentView = holder }
        XCTAssertTrue(v.window === w); XCTAssertTrue(undo.canUndo)
        c.movingTextView { scroll.documentView = v }
        XCTAssertTrue(undo.canUndo)
        undo.undo(); XCTAssertEqual(c.text, "Entry A")
        // A move that ends out of the window still discards it.
        v.insertText("!", replacementRange: NSRange(location: 7, length: 0))
        c.movingTextView { v.removeFromSuperview() }
        XCTAssertFalse(undo.canUndo)
        scroll.documentView = v
        // Without it, leaving the window discards it, as before.
        v.insertText("?", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(undo.canUndo)
        holder.addSubview(v)
        XCTAssertFalse(undo.canUndo)
        scroll.documentView = v
        // A move to another window discards it: it belongs to the window it left.
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled],
                             backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        v.insertText("#", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(undo.canUndo)
        c.movingTextView { other.contentView?.addSubview(v) }
        XCTAssertTrue(v.window === other)
        XCTAssertFalse(undo.canUndo)
        c.movingTextView { scroll.documentView = v }
    }

    func testSwitchingModesOutOfAHostContainerKeepsUndo() throws {
        let (c, w) = editor("Entry A"); defer { w.close() }
        let v = c.listsEditor
        let undo = try XCTUnwrap(v.undoManager)
        undo.groupsByEvent = false
        let scroll = try XCTUnwrap(v.enclosingScrollView)
        // A host's header container holds the text view, as a paging carousel might.
        let holder = NSView(frame: v.frame)
        c.movingTextView { holder.addSubview(v); scroll.documentView = holder }
        v.insertText(" edited", replacementRange: NSRange(location: 7, length: 0))
        XCTAssertEqual(c.text, "Entry A edited")
        c.setMode(.text)
        XCTAssertTrue(scroll.documentView === v, "the mode change put the text view back")
        XCTAssertTrue(undo.canUndo)
        undo.undo(); XCTAssertEqual(c.text, "Entry A")
        c.setMode(.lists); c.setMode(.render)
        v.insertText("!", replacementRange: NSRange(location: 0, length: 0))
        c.setMode(.lists)
        XCTAssertTrue(undo.canUndo, "Lists moves the text view within the window")
    }

    func testReloadAndDetachingPreserveHostUndoAndNewEntryHistory() {
        let (controller, window) = editor("Entry A"); defer { window.close() }
        let undo = controller.listsEditor.undoManager!
        undo.groupsByEvent = false
        let host = UndoHost()
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: host) { $0.didUndo = true }
        undo.setActionName("Add Photos")
        undo.endUndoGrouping()
        controller.listsEditor.insertText(" edited", replacementRange: NSRange(location: 7, length: 0))
        controller.text = "Entry A with added photos"
        XCTAssertTrue(undo.canUndo)
        XCTAssertEqual(undo.undoActionName, "Add Photos")
        controller.listsEditor.insertText(" again", replacementRange: NSRange(location: 0, length: 0))
        window.contentViewController = nil
        let next = MacEditorViewController(); next.loadViewIfNeeded(); next.text = "Entry B"
        window.contentViewController = next
        undo.undo()
        XCTAssertTrue(host.didUndo)
        XCTAssertEqual(next.text, "Entry B")
        next.listsEditor.insertText(" edited", replacementRange: NSRange(location: 7, length: 0))
        undo.undo()
        XCTAssertEqual(next.text, "Entry B")
        next.finishEditingSession()
    }

    func testReadOnlySurvivesModeSwitchAndReload() {
        let (controller, window) = editor("Original"); defer { window.close() }
        controller.isEditable = false
        for mode in [EditorMode.text, .highlight, .render] {
            controller.setMode(mode)
            controller.text = "Original \(mode)"
            XCTAssertFalse(controller.listsEditor.isEditable)
            controller.listsEditor.insertText("blocked", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertEqual(controller.text, "Original \(mode)")
        }
    }

    private class UndoHost { var didUndo = false }

    func testNativeFindRangesRefreshAfterModeChangeAndExternalReload() {
        let board = NSPasteboard(name: .find)
        let saved = board.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            board.clearContents()
            let items = saved.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            }
            board.writeObjects(items)
        }
        let source = "# Heading\n\nHello **bold**\n![alt](photo.jpg)\nHello again\n"
        let (controller, window) = editor(source); defer { window.close() }
        let view = controller.listsEditor
        func action(_ action: NSTextFinder.Action) {
            let item = NSMenuItem(); item.tag = action.rawValue
            view.performFindPanelAction(item)
        }
        view.setSelectedRange((view.string as NSString).range(of: "Hello"))
        action(.setSearchString)
        controller.setShowFind(true)
        action(.selectAll)
        XCTAssertEqual(view.selectedRanges.count, 2)
        var callbacks = 0; controller.onTextChange = { _ in callbacks += 1 }
        for mode in [EditorMode.text, .render, .highlight] {
            controller.setMode(mode)
            action(.selectAll)
            let visible = view.string as NSString
            XCTAssertEqual(view.selectedRanges.map(\.rangeValue), [visible.range(of: "Hello"), visible.range(of: "Hello", options: .backwards)])
        }
        controller.text = "Added prefix\n" + source
        action(.selectAll)
        let visible = view.string as NSString
        XCTAssertEqual(view.selectedRanges.map(\.rangeValue), [visible.range(of: "Hello"), visible.range(of: "Hello", options: .backwards)])
        XCTAssertEqual(callbacks, 0, "Find invalidation must not report presentation changes as edits")
    }

    func testFindBarOpensAndClosesInEveryEntryMode() {
        let source = "Before\n![alt](photo.jpg)\nAfter\n"
        let (controller, window) = editor(source)
        defer { window.close() }
        for mode in [EditorMode.text, .highlight, .render] {
            controller.setMode(mode)
            let scrollView = controller.listsEditor.enclosingScrollView
            XCTAssertNotNil(scrollView)
            controller.setShowFind(true)
            XCTAssertEqual(scrollView?.isFindBarVisible, true, "Find must open in \(mode)")
            XCTAssertNotNil(scrollView?.findBarView)
            controller.setShowFind(false)
            XCTAssertEqual(scrollView?.isFindBarVisible, false)
            XCTAssertEqual(controller.text, source)
        }
    }

    func testMissingAndUnauthorizedImagesDoNotChangeSource() {
        let source = "![a](photo.jpg)\n\n![b](https://example.com/a.jpg)\n"
        let (c, w) = editor(source); defer { w.close() }
        c.imageProvider = { _ in nil }; c.refreshImages()
        XCTAssertEqual(c.text, source)
        XCTAssertTrue(c.listsEditor.string.contains("![b](https://example.com/a.jpg)"))
    }
}
@MainActor private final class PhotoDragInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(window: NSWindow, point: NSPoint) {
        draggingDestinationWindow = window; draggingLocation = point
        super.init()
        draggingPasteboard.writeObjects([URL(fileURLWithPath: "/tmp/fictional-photo.png") as NSURL])
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
#endif
