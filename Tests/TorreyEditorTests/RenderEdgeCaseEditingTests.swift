#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

@MainActor
final class RenderEdgeCaseEditingTests: XCTestCase {
    private func editor(_ source: String, mode: EditorMode = .render, showSyntax: Bool = false,
                        recognizesWikiLinks: Bool = true) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = showSyntax
        controller.recognizesWikiLinks = recognizesWikiLinks
        controller.tabWidth = 2
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    // MARK: - Blockquote Backspace

    func testBackspaceUnnestsAndRemovesBlockquotesWithoutLeakingMarker() throws {
        let source = "Intro\n>> Deep\nAfter"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let deepLoc = (view.string as NSString).range(of: "Deep").location
        view.setSelectedRange(NSRange(location: deepLoc, length: 0))

        // 1st Backspace: >> Deep -> > Deep
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Intro\n> Deep\nAfter")
        XCTAssertEqual(view.selectedRange().location, (view.string as NSString).range(of: "Deep").location)

        // 2nd Backspace: > Deep -> Deep (no leaked `Intro> Deep`)
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Intro\nDeep\nAfter")
        XCTAssertEqual(view.selectedRange().location, (view.string as NSString).range(of: "Deep").location)

        // 3rd Backspace: plain text merges with previous line
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "IntroDeep\nAfter")

        let undo = try XCTUnwrap(view.undoManager)
        undo.undo(); XCTAssertEqual(controller.text, "Intro\nDeep\nAfter")
        undo.undo(); XCTAssertEqual(controller.text, "Intro\n> Deep\nAfter")
        undo.undo(); XCTAssertEqual(controller.text, source)
    }

    func testBackspaceRemovesBlockquoteOnFirstLineAtDocumentStart() {
        let (controller, window) = editor("> Quote")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Quote")
    }

    // MARK: - Shift-Tab Outdent & Ordered List Renumbering

    func testShiftTabOutdentsListsAndTasksAcrossModesAndRenumbersOrderedLists() throws {
        for mode: EditorMode in [.render, .highlight, .text] {
            let source = "1. First\n  1. Second\n2. Third"
            let (controller, window) = editor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor

            let secondLoc = (view.string as NSString).range(of: "Second").location
            view.setSelectedRange(NSRange(location: secondLoc, length: 0))
            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
            XCTAssertEqual(controller.text, "1. First\n2. Second\n3. Third", "mode \(mode)")

            // At root level on a list item, Shift-Tab stays consumed without modifying text.
            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
            XCTAssertEqual(controller.text, "1. First\n2. Second\n3. Third", "mode \(mode)")

            // Undo reverts both outdent and renumbering in one step.
            view.undoManager?.undo()
            XCTAssertEqual(controller.text, source, "mode \(mode)")
        }

        // Tab indent + Backspace outdent renumber ordered lists in Render mode.
        let ordered = "1. First\n2. Second\n3. Third"
        let (controller, window) = editor(ordered)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let secondLoc = (view.string as NSString).range(of: "Second").location
        view.setSelectedRange(NSRange(location: secondLoc, length: 0))
        view.insertText("\t", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "1. First\n  1. Second\n2. Third")

        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "1. First\n2. Second\n3. Third")

        // Tab-indented checkbox outdents via Shift-Tab.
        controller.text = "\t- [ ] Task"
        let taskLoc = (view.string as NSString).range(of: "Task").location
        view.setSelectedRange(NSRange(location: taskLoc, length: 0))
        XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertEqual(controller.text, "- [ ] Task")
    }

    // MARK: - Fenced Code Block Boundaries

    func testBackspaceAndForwardDeleteDoNotCorruptHiddenCodeFences() {
        // Non-empty line directly above opening fence + non-empty line directly below closing fence.
        let source = "Intro\n```\nhello\n```\nAfter"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        // Backspace at start of `hello` must not fuse `Intro``` `.
        let helloLoc = (view.string as NSString).range(of: "hello").location
        view.setSelectedRange(NSRange(location: helloLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, source)

        // Backspace at start of `After` must not fuse ```` ```After ````.
        let afterLoc = (view.string as NSString).range(of: "After").location
        view.setSelectedRange(NSRange(location: afterLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, source)

        // Forward Delete at end of `Intro` must not fuse `Intro``` `.
        let introEnd = NSMaxRange((view.string as NSString).range(of: "Intro"))
        view.setSelectedRange(NSRange(location: introEnd, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, source)

        // Forward Delete at end of `hello` must not fuse `hello``` `.
        let helloEnd = NSMaxRange((view.string as NSString).range(of: "hello"))
        view.setSelectedRange(NSRange(location: helloEnd, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, source)

        // Deleting a blank line above a code block is still allowed, then stops at the fence.
        controller.text = "Intro\n\n```\nhello\n```"
        let h2 = (view.string as NSString).range(of: "hello").location
        view.setSelectedRange(NSRange(location: h2, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Intro\n```\nhello\n```")
        let h3 = (view.string as NSString).range(of: "hello").location
        view.setSelectedRange(NSRange(location: h3, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Intro\n```\nhello\n```")
    }

    // MARK: - Empty Inline Wrapper & Link Deletion

    func testDeletingLastCharacterOfInlineStyleOrLinkRemovesEmptyWrapper() {
        let cases: [(source: String, target: String, expected: String)] = [
            ("Hello **a** world", "a", "Hello  world"),
            ("Hello *a* world", "a", "Hello  world"),
            ("Hello ***a*** world", "a", "Hello  world"),
            ("Hello `a` world", "a", "Hello  world"),
            ("Hello ~~a~~ world", "a", "Hello  world"),
            ("See [a](https://example.com) here", "a", "See  here"),
            ("See [[Page|a]] here", "a", "See  here"),
        ]
        for (source, target, expected) in cases {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let range = (view.string as NSString).range(of: target)
            XCTAssertNotEqual(range.location, NSNotFound, source)
            view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, expected, source)
        }

        // Deleting one of two characters keeps the wrapper; replacing selected text preserves the wrapper.
        let (controller, window) = editor("Hello **ab** world")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let abRange = (view.string as NSString).range(of: "ab")
        view.setSelectedRange(NSRange(location: NSMaxRange(abRange), length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Hello **a** world")

        view.setSelectedRange((view.string as NSString).range(of: "a"))
        view.insertText("z", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "Hello **z** world")
    }

    // MARK: - Forward Delete Across Hidden Block Prefixes

    func testForwardDeleteBeforeBlockMarkerStripsPrefixOnNonEmptyLineAndKeepsMarkerOnBlankLine() {
        let cases: [(source: String, expected: String)] = [
            ("Intro\n  - [ ] Task", "IntroTask"),
            ("Intro\n- Bullet", "IntroBullet"),
            ("Intro\n# Heading", "IntroHeading"),
            ("Intro\n> Quote", "IntroQuote"),
            ("Hello **bold**\n- [ ] Task", "Hello **bold**Task"),
        ]
        for (source, expected) in cases {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let firstLineEnd = (view.string as NSString).range(of: "\n").location
            view.setSelectedRange(NSRange(location: firstLineEnd, length: 0))
            view.deleteForward(nil)
            XCTAssertEqual(controller.text, expected, source)
        }

        // Blank line before a list item: Forward Delete deletes only the blank line, preserving the item.
        let (controller, window) = editor("\n- [ ] Task")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "- [ ] Task")
    }

    // MARK: - List Continuation Lines

    func testListContinuationLinesSkipInvisibleLeadingSpacesAndDedentCleanly() {
        let source = "- One  \n  Two\nAfter"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let text = view.string as NSString

        let oneEnd = NSMaxRange(text.range(of: "One"))
        let twoLoc = text.range(of: "Two").location

        // Right Arrow from end of "One" jumps straight past the continuation's leading spaces to "Two".
        view.setSelectedRange(NSRange(location: oneEnd, length: 0))
        // Step over any trailing hard-break spaces if visible, then newline.
        let line1End = text.range(of: "\n").location
        view.setSelectedRange(NSRange(location: line1End, length: 0))
        view.moveRight(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: twoLoc, length: 0))

        // Left Arrow from "Two" jumps straight back to end of line 1 in one press.
        view.moveLeft(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: line1End, length: 0))

        // Beginning of line from inside "Two" lands at "Two".
        view.setSelectedRange(NSRange(location: twoLoc + 2, length: 0))
        view.moveToBeginningOfLine(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: twoLoc, length: 0))

        // Backspace at "Two" cleanly removes the continuation indentation.
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "- One  \nTwo\nAfter")
    }

    // MARK: - Horizontal Rules

    func testHorizontalRuleHasSingleCaretStopProtectsAgainstTypingAndDeletesCleanly() {
        let source = "Above\n---\nBelow"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let text = view.string as NSString

        let aboveEnd = NSMaxRange(text.range(of: "Above"))
        let hrLineStart = aboveEnd + 1
        let hrStop = hrLineStart + 1

        // Right Arrow from Above lands on the single HR stop; Left Arrow returns straight to Above.
        view.setSelectedRange(NSRange(location: aboveEnd, length: 0))
        view.moveRight(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: hrStop, length: 0))
        view.moveLeft(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: aboveEnd, length: 0))

        // Typing on the HR line inserts on its own line below instead of corrupting `---`.
        view.moveRight(nil)
        view.insertText("New", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "Above\n---\nNew\nBelow")

        // Undo, then Backspace removes the horizontal rule cleanly.
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
        view.setSelectedRange(NSRange(location: hrStop, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Above\nBelow")

        // Forward Delete from a non-empty line above an HR deletes the rule rather than fusing `Above---`.
        controller.text = source
        view.setSelectedRange(NSRange(location: NSMaxRange((view.string as NSString).range(of: "Above")), length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "Above\nBelow")
    }

    // MARK: - Editing Across Block Boundaries

    func testOrderedListPreservesCustomStartingNumberOnTabAndShiftTabAcrossModes() {
        for mode: EditorMode in [.render, .highlight, .text] {
            let source = "5. a\n6. b\n7. c"
            let (controller, window) = editor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor

            let bLoc = (view.string as NSString).range(of: "b").location
            view.setSelectedRange(NSRange(location: bLoc, length: 0))
            view.insertText("\t", replacementRange: view.selectedRange())
            XCTAssertEqual(controller.text, "5. a\n  1. b\n6. c", "Tab in \(mode)")

            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
            XCTAssertEqual(controller.text, source, "Shift-Tab in \(mode)")

            controller.text = "3. a\n4. b\n5. c"
            let bLoc2 = (view.string as NSString).range(of: "b").location
            view.setSelectedRange(NSRange(location: bLoc2, length: 0))
            view.insertText("\t", replacementRange: view.selectedRange())
            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
            XCTAssertEqual(controller.text, "3. a\n4. b\n5. c", "round-trip in \(mode)")
        }
    }

    func testBackspaceEditsIndentedCheckboxInVisibleSourceModes() {
        let cases: [(EditorMode, Bool)] = [(.text, false), (.highlight, false), (.render, true)]
        for (mode, showSyntax) in cases {
            let source = "  - [x] foo"
            let (controller, window) = editor(source, mode: mode, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor

            let xEnd = NSMaxRange((view.string as NSString).range(of: "x"))
            view.setSelectedRange(NSRange(location: xEnd, length: 0))
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, "  - [] foo", "mode \(mode) showSyntax \(showSyntax)")
        }
    }

    func testHorizontalRuleProtectedAgainstBackspaceBelowAndForwardDeleteAtCaretStop() {
        // Backspace at start of line directly below HR deletes the HR rather than fusing `---Below`.
        let (controller, window) = editor("---\nBelow")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let belowLoc = (view.string as NSString).range(of: "Below").location
        view.setSelectedRange(NSRange(location: belowLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Below")

        // Forward Delete at the HR's caret stop deletes the rule rather than fusing `---Below`.
        controller.text = "---\nBelow"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "Below")

        // Forward Delete at the HR's caret stop before `- item` deletes the rule and preserves `- item`.
        controller.text = "---\n- item"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "- item")
    }

    func testMultiLineBlockquoteBackspaceAndForwardDeleteDoNotLeakQuoteMarker() {
        // Backspace before B in `> A\n> B`
        let (controller, window) = editor("> A\n> B")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let bLoc = (view.string as NSString).range(of: "B").location
        view.setSelectedRange(NSRange(location: bLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "> AB")

        // Forward Delete after A in `> A\n> B`
        controller.text = "> A\n> B"
        let aEnd = NSMaxRange((view.string as NSString).range(of: "A"))
        view.setSelectedRange(NSRange(location: aEnd, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "> AB")
    }

    func testRTLListItemLeftArrowMovesThroughHebrewWordInsteadOfGettingStuck() {
        let (controller, window) = editor("Top\n- אבג")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let alefLoc = (view.string as NSString).range(of: "א").location
        XCTAssertNotEqual(alefLoc, NSNotFound)
        view.setSelectedRange(NSRange(location: alefLoc, length: 0))

        // On an RTL line, Left Arrow moves visually left (logically forward through אבג).
        view.moveLeft(nil)
        XCTAssertGreaterThan(view.selectedRange().location, alefLoc)

        // Returning to item start and pressing Right Arrow crosses logically backward to Top.
        view.setSelectedRange(NSRange(location: alefLoc, length: 0))
        view.moveRight(nil)
        let topEnd = NSMaxRange((view.string as NSString).range(of: "Top"))
        XCTAssertEqual(view.selectedRange(), NSRange(location: topEnd, length: 0))
    }

    func testForwardDeleteAfterPhotoDoesNotMergeNextBlock() {
        for source in ["![a](a.png)\n- item", "![a](a.png)\n# Heading"] {
            let (controller, window) = editor("")
            defer { controller.finishEditingSession(); window.close() }
            controller.imagesEnabled = true
            controller.imageDestinationAllowed = { _ in true }
            controller.imageProvider = { _ in NSImage(size: NSSize(width: 400, height: 200)) }
            controller.text = source
            let view = controller.listsEditor
            let attachment = (view.string as NSString).range(of: "\u{FFFC}")
            XCTAssertNotEqual(attachment.location, NSNotFound, source)
            view.setSelectedRange(NSRange(location: NSMaxRange(attachment), length: 0))
            view.deleteForward(nil)
            XCTAssertEqual(controller.text, source, source)
        }
    }

    func testHiddenCodeFenceProtectedWhenActiveBlockSyntaxShownAndOnOptionBackspace() {
        // showSyntaxForActiveBlock = true: Backspace at After must not fuse closing fence.
        let source = "```\nhello\n```\nAfter"
        let (controller, window) = editor(source, showSyntax: true)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let afterLoc = (view.string as NSString).range(of: "After").location
        view.setSelectedRange(NSRange(location: afterLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, source)

        // Option+Backspace (deleteWordBackward) after a hidden code block must not orphan opening fence.
        let (controller2, window2) = editor(source, showSyntax: false)
        defer { controller2.finishEditingSession(); window2.close() }
        let view2 = controller2.listsEditor
        let afterLoc2 = (view2.string as NSString).range(of: "After").location
        view2.setSelectedRange(NSRange(location: afterLoc2, length: 0))
        view2.deleteWordBackward(nil)
        XCTAssertEqual(controller2.text, source)
    }

    /// Deleting or typing over every displayed line leaves nothing Render hid, such as a last empty heading's
    /// marker or a closing code fence, and one Undo brings the note back.
    func testReplacingTheWholeNoteTakesItsHiddenSyntax() throws {
        for source in ["# Title\nBody", "Intro\n### ", "Intro\n> ", "Text\n\n```\ncode\n```", "One\n\nA [site](u)", "**A**\n\n**B**", "> \nBody"] {
            for key in ["", "X", "\n", "日"] {
                for showSyntax in [false, true] {
                    let (controller, window) = editor(source, showSyntax: showSyntax)
                    defer { controller.finishEditingSession(); window.close() }
                    let view = controller.listsEditor
                    view.selectAll(nil)
                    switch key {
                    case "": view.deleteBackward(nil)
                    case "\n": view.insertNewline(nil)
                    case "日":
                        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                        view.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
                    default: view.insertText(key, replacementRange: view.selectedRange())
                    }
                    let note = "\(source.debugDescription) replaced by \(key.debugDescription), syntax shown \(showSyntax)"
                    XCTAssertEqual(controller.text, key, note)
                    XCTAssertEqual(view.string, key, note)
                    try XCTUnwrap(view.undoManager).undo()
                    XCTAssertEqual(controller.text, source, note)
                }
            }
        }
    }

    /// Within one line the block keeps its marker: a title stays a heading when its words are replaced.
    func testReplacingAOneLineTitleKeepsItsHeading() {
        let (controller, window) = editor("# Title")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.selectAll(nil)
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "# ")
        view.insertText("New", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "# New")
    }

    func testSelectAllThenLeftArrowClampsOutOfHiddenListPrefixBeforeTyping() {
        let (controller, window) = editor("- [ ] item")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        view.selectAll(nil)
        view.moveLeft(nil)
        view.insertText("Z", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "- [ ] Zitem")
    }

    func testComposedIMEInputOnHorizontalRuleInsertsOnOwnLineWithoutBreakingRule() {
        let (controller, window) = editor("---")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "---\n日")
    }

    func testAdditionalEmptyInlineWrapperEdgeCasesAreRemovedCleanly() {
        let cases: [(source: String, target: String, expected: String)] = [
            ("[Q](https://example.org/c_(d))", "Q", ""),
            ("`` Q ``", "Q", ""),
        ]
        for (source, target, expected) in cases {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let range = (view.string as NSString).range(of: target)
            XCTAssertNotEqual(range.location, NSNotFound, source)
            view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, expected, source)
        }

        // Bold wrapper inside a grid table cell.
        let table = "| A | B |\n|---|---|\n| **d** | x |"
        let (controller, window) = editor(table)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let dRange = (view.string as NSString).range(of: "d")
        XCTAssertNotEqual(dRange.location, NSNotFound)
        view.setSelectedRange(NSRange(location: NSMaxRange(dRange), length: 0))
        view.deleteBackward(nil)
        XCTAssertFalse(controller.text.contains("****"), "table leaked empty bold: \(controller.text)")
    }

    func testCROnlyRenumberingMarkerRemovalWhitespaceLineAndContinuationForwardDelete() {
        // Removing a root ordered list marker renumbers the split tail starting at 1.
        let (controller, window) = editor("1. a\n2. b\n3. c")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let bLoc = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: bLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "1. a\nb\n1. c")

        // CR-only file: Shift-Tab with renumbering keeps caret on line 2 (`2. b`), not line 1.
        controller.text = "1. a\r  1. b\r2. c"
        let crBLoc = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: crBLoc, length: 0))
        XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertEqual(controller.text, "1. a\r2. b\r3. c")
        XCTAssertEqual(view.selectedRange().location, (view.string as NSString).range(of: "b").location)

        // Forward Delete on a whitespace-only line preserves the next list item's marker.
        controller.text = "  \n- item"
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "  - item")

        // Forward Delete before a list continuation strips continuation spaces cleanly.
        controller.text = "- A\n  cont"
        let line1End = (view.string as NSString).range(of: "\n").location
        view.setSelectedRange(NSRange(location: line1End, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "- Acont")
    }

    func testRenumberingPreservesZeroStartNestedRunsAndUnrelatedLists() {
        // 1. Zero-starting ordered list preserves 0 across Tab + Shift-Tab in Render and Text modes.
        for mode: EditorMode in [.render, .text] {
            let source = "0. a\n1. b\n2. c"
            let (controller, window) = editor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor

            let bLoc = (view.string as NSString).range(of: "b").location
            view.setSelectedRange(NSRange(location: bLoc, length: 0))
            view.insertText("\t", replacementRange: view.selectedRange())
            XCTAssertEqual(controller.text, "0. a\n  1. b\n1. c", "Tab in \(mode)")

            XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
            XCTAssertEqual(controller.text, source, "Shift-Tab in \(mode)")
        }

        // 2. Shift-Tab on a bullet leaves unrelated existing nested ordered runs (`5. x`, `6. y`) untouched.
        let nestedSource = "1. a\n  5. x\n  6. y\n2. b\n  - c"
        let (controller, window) = editor(nestedSource)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let cLoc = (view.string as NSString).range(of: "c").location
        view.setSelectedRange(NSRange(location: cLoc, length: 0))
        XCTAssertTrue(controller.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertEqual(controller.text, "1. a\n  5. x\n  6. y\n2. b\n- c")

        // 3. Removing a bullet or task marker never renumbers an ordered list below it.
        controller.text = "- note\n5. five\n6. six"
        let noteLoc = (view.string as NSString).range(of: "note").location
        view.setSelectedRange(NSRange(location: noteLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "note\n5. five\n6. six")

        // 4. Removing an ordered marker before a bullet leaves a separate ordered list after the bullet untouched.
        controller.text = "1. a\n2. b\n- x\n7. c"
        let bLoc = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: bLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "1. a\nb\n- x\n7. c")
    }

    func testWhitespaceOnlyLineAboveHiddenFenceDoesNotBreakFence() {
        for whitespace in ["  ", "\t"] {
            let source = "Intro\n\(whitespace)\n```\ncode\n```\nAfter"
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor

            // Forward Delete at end of whitespace-only line must not indent the opening fence.
            let wsLineEnd = NSMaxRange((view.string as NSString).range(of: "Intro\n\(whitespace)"))
            view.setSelectedRange(NSRange(location: wsLineEnd, length: 0))
            view.deleteForward(nil)
            XCTAssertEqual(controller.text, source, "Forward Delete with \(whitespace.debugDescription)")

            // Backspace at start of `code` must not pull the opening fence onto the whitespace line.
            let codeLoc = (view.string as NSString).range(of: "code").location
            view.setSelectedRange(NSRange(location: codeLoc, length: 0))
            view.deleteBackward(nil)
            XCTAssertEqual(controller.text, source, "Backspace with \(whitespace.debugDescription)")
        }
    }

    func testIndentedCodePreservesVisibleSpacesRTLRightEndOfLineAndOptionForwardDelete() {
        // Indented code / non-list indented lines preserve their visible indentation on join.
        let indented = "A\n\n    one\n    two"
        let (controller, window) = editor(indented)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let oneEnd = NSMaxRange((view.string as NSString).range(of: "one"))
        view.setSelectedRange(NSRange(location: oneEnd, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "A\n\n    one    two")

        controller.text = indented
        let lineTwoStart = NSMaxRange((view.string as NSString).range(of: "one\n"))
        view.setSelectedRange(NSRange(location: lineTwoStart, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "A\n\n    one    two")

        // ⌘→ (moveToRightEndOfLine) on an RTL list item clamps out of the hidden prefix.
        controller.text = "- אבג דהו"
        let rtlEnd = (view.string as NSString).length
        view.setSelectedRange(NSRange(location: rtlEnd, length: 0))
        view.moveToRightEndOfLine(nil)
        view.insertText("Z", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "- Zאבג דהו")

        // ⌥⌦ (deleteWordForward) at end of line never leaks the next line's hidden marker.
        controller.text = "- foo\n- [ ] baz x"
        let fooEnd = NSMaxRange((view.string as NSString).range(of: "foo"))
        view.setSelectedRange(NSRange(location: fooEnd, length: 0))
        view.deleteWordForward(nil)
        XCTAssertFalse(controller.text.contains("- [ ]"), "leaked task marker: \(controller.text)")
        XCTAssertTrue(controller.text.hasPrefix("- foo"), "corrupted item: \(controller.text)")

        controller.text = "A\n1. H x"
        let aEnd = NSMaxRange((view.string as NSString).range(of: "A"))
        view.setSelectedRange(NSRange(location: aEnd, length: 0))
        view.deleteWordForward(nil)
        XCTAssertFalse(controller.text.contains("A. "), "leaked ordered delimiter: \(controller.text)")
        XCTAssertFalse(controller.text.contains("1. "), "leaked ordered marker: \(controller.text)")
    }

    func testVisiblePrefixesInCommentsAndSourceFrontmatterAreNeverStripped() {
        // HTML comments keep their literal `#`, `>`, and `-` syntax visible and editable.
        let comment = "<!--\n## Keep\n> Quote\n- Bullet\n-->"
        let (controller, window) = editor(comment)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let hashLoc = (view.string as NSString).range(of: "## Keep").location
        view.setSelectedRange(NSRange(location: hashLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "<!--## Keep\n> Quote\n- Bullet\n-->")

        controller.text = comment
        let quoteLoc = (view.string as NSString).range(of: "> Quote").location
        view.setSelectedRange(NSRange(location: quoteLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "<!--\n## Keep> Quote\n- Bullet\n-->")

        controller.text = comment
        let bulletLoc = (view.string as NSString).range(of: "- Bullet").location
        view.setSelectedRange(NSRange(location: bulletLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "<!--\n## Keep\n> Quote- Bullet\n-->")

        controller.text = comment
        let keepEnd = NSMaxRange((view.string as NSString).range(of: "## Keep"))
        view.setSelectedRange(NSRange(location: keepEnd, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "<!--\n## Keep> Quote\n- Bullet\n-->")

        // Frontmatter shown as source keeps `# Comment` intact on Backspace and Forward Delete.
        controller.frontmatterPresentation = .source
        let fm = "---\ntitle: Hi\n# Comment\n---\nBody"
        controller.text = fm
        let commentLoc = (view.string as NSString).range(of: "# Comment").location
        view.setSelectedRange(NSRange(location: commentLoc, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "---\ntitle: Hi# Comment\n---\nBody")
    }

    func testRenumberingPreservesVerticalTabsLeadingZerosAndAvoidsOverflow() {
        // Vertical tab in item text must not be truncated during renumbering.
        let vtSource = "1. a\u{0B}more\n2. b\n3. c"
        let (controller, window) = editor(vtSource)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor

        let bLoc = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: bLoc, length: 0))
        view.insertText("\t", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "1. a\u{0B}more\n  1. b\n2. c")

        // Leading zeros on untouched items are preserved when the integer value does not change.
        controller.text = "01. a\n02. b\n03. c"
        let bLoc2 = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: bLoc2, length: 0))
        view.insertText("\t", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "01. a\n  1. b\n2. c")

        // Numbers above CommonMark's 9-digit limit (including Int.max) do not overflow/trap.
        controller.text = "9223372036854775807. a\n9223372036854775807. b"
        let bLoc3 = (view.string as NSString).range(of: "b").location
        view.setSelectedRange(NSRange(location: bLoc3, length: 0))
        view.insertText("\t", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "9223372036854775807. a\n  9223372036854775807. b")
    }

    func testRTLOptionRightClampsOutOfHiddenPrefixAndTabContinuationJoinsCleanly() {
        // ⌥→ (moveWordRight) on RTL list item never lands in hidden prefix.
        let (controller, window) = editor("- אבג דהו")
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.moveWordRight(nil)
        view.moveWordRight(nil)
        view.moveWordRight(nil)
        view.insertText("Z", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "- Zאבג דהו")

        // Continuation line after a tab-indented line (with hard break so `    c` is a rendered continuation)
        // strips its hidden continuation spaces on Forward Delete.
        controller.text = "- A\n\tb  \n    c"
        let line2End = (view.string as NSString).range(of: "\n", range: NSRange(location: 4, length: (view.string as NSString).length - 4)).location
        view.setSelectedRange(NSRange(location: line2End, length: 0))
        view.deleteForward(nil)
        XCTAssertEqual(controller.text, "- A\n\tb  c")
    }
}
#endif
