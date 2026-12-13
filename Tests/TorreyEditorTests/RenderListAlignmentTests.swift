#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

@MainActor
final class RenderListAlignmentTests: XCTestCase {
    private func editor(_ source: String, family: FontFamily = .sfMono, fontSize: CGFloat = 16,
                        headerSizes: Bool = true) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.fontFamily = family
        controller.fontSize = fontSize
        controller.headerSizes = headerSizes
        controller.showSyntaxForActiveBlock = false
        controller.showStatusBar = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 540, height: 800)
        controller.view.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func rect(_ word: String, in view: MacEditorTextView) throws -> CGRect {
        let range = (view.string as NSString).range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound, "Missing \(word) in \(view.string.debugDescription)")
        return try XCTUnwrap(view.boundingRect(for: range))
    }

    func testMarkersAndWrappedTextAlignAcrossListTypesAndFonts() throws {
        let body = String(repeating: "words that wrap across the editor ", count: 4)
        let source = "1. Number \(body)\n12) Longer\n- Bullet \(body)\n- [ ] Task \(body)\n- [x] Done\n"
        for family in [FontFamily.sfMono, .sf] {
            for fontSize: CGFloat in [14, 24] {
                for headerSizes in [true, false] {
                    let (controller, window) = editor(source, family: family, fontSize: fontSize, headerSizes: headerSizes)
                    defer { controller.finishEditingSession(); window.close() }
                    let view = controller.listsEditor
                    let column = try rect("Number", in: view).minX
                    for word in ["Longer", "Bullet", "Task", "Done"] {
                        XCTAssertEqual(try rect(word, in: view).minX, column, accuracy: 0.5, "\(family) \(fontSize) \(word)")
                    }
                    let markerColumn = try rect("1.", in: view).minX
                    XCTAssertEqual(try rect("•", in: view).minX, markerColumn, accuracy: 0.5)
                    XCTAssertEqual(try rect("\u{FFFC}", in: view).minX, markerColumn, accuracy: 0.5)

                    let layout = try XCTUnwrap(view.textLayoutManager)
                    let content = try XCTUnwrap(layout.textContentManager)
                    for word in ["Number", "Bullet", "Task"] {
                        let text = view.string as NSString
                        let start = text.range(of: word).location
                        let end = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0))) - 1
                        let lower = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: start))
                        let upper = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: end))
                        let range = try XCTUnwrap(NSTextRange(location: lower, end: upper))
                        var lines = 0
                        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                            XCTAssertEqual(frame.minX + view.textContainerOrigin.x, column, accuracy: 0.5)
                            lines += 1
                            return true
                        }
                        XCTAssertGreaterThan(lines, 1, "Fixture must wrap")
                    }
                    XCTAssertEqual(controller.text, source)
                }
            }
        }
    }

    func testPasteListOverEmptyItem() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for mode: EditorMode in [.render, .text, .highlight] {
            for (source, pasted, expected) in [
                ("- First\n- ", "- Item", "- First\n- Item"),
                ("- First\n  2) ", "- [x] Done\n- Next", "- First\n  - [x] Done\n  - Next"),
                ("- First\n- [ ] ", "3. Café 🌱", "- First\n3. Café 🌱"),
            ] {
                let (controller, window) = editor(source)
                defer { controller.finishEditingSession(); window.close() }
                controller.setMode(mode)
                controller.goToSourceLocation(source.utf16.count)
                let view = controller.listsEditor
                board.clearContents()
                board.setString(pasted, forType: .string)
                XCTAssertTrue(view.pasteMarkdown(from: board))
                XCTAssertEqual(controller.text, expected)
                XCTAssertEqual(controller.captureViewState()?.selectionLocation, expected.utf16.count)
                view.undoManager?.undo()
                XCTAssertEqual(controller.text, source)
            }
        }
    }

    func testPasteIntoEmptyInlineListsRow() throws {
        let (controller, window) = editor("- First\n- [ ] ")
        defer { controller.finishEditingSession(); window.close() }
        controller.setMode(.lists)
        controller.beginEditingListRow(1)
        let field = try XCTUnwrap(window.firstResponder as? ListsInlineTextView)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        XCTAssertEqual(field.pasteListItem?("1. Item"), true)
        XCTAssertEqual(controller.text, "- First\n1. Item")
    }

    func testListPasteLeavesOrdinaryInsertionsToTheEditor() {
        for (source, clipboard) in [("- Already written", "- Extra"), ("- ", "Plain text"),
                                    ("- ", "-word"), ("- ", "- - -"), ("```\n- ", "- Literal")] {
            XCTAssertNil(InputRules.listPasteEdit(clipboard, in: source, selection: NSRange(location: source.utf16.count, length: 0)))
        }
    }

    func testCopyCutAndPasteRowsAsOriginalMarkdown() throws {
        let rows = "## Heading\n+ Parent **bold**\n  * [x] Café 👩🏽‍💻\n7) Seven\n> Quoted\n"
        let rest = "### Next"
        let (controller, window) = editor(rows + rest)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let next = (view.string as NSString).range(of: "Next")
        XCTAssertNotEqual(next.location, NSNotFound)
        view.setSelectedRange(NSRange(location: 0, length: next.location))
        XCTAssertTrue(view.copyMarkdown(to: board, cutting: false))
        XCTAssertEqual(board.string(forType: .string), rows)
        XCTAssertEqual(controller.text, rows + rest)
        XCTAssertTrue(view.copyMarkdown(to: board, cutting: true))
        XCTAssertEqual(board.string(forType: .string), rows)
        XCTAssertEqual(controller.text, rest)
        XCTAssertTrue(view.pasteMarkdown(from: board))
        XCTAssertEqual(controller.text, rows + rest)
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(controller.text, rest)
        undo.undo()
        XCTAssertEqual(controller.text, rows + rest)
    }

    func testNestedColumnsAndEditingKeepMarkdownIntact() throws {
        let source = "- Parent\n  99. Number\n  - Bullet\n  - [ ] Task\n\t- Tabbed\n    - Spaced\n"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let column = try rect("Number", in: view).minX
        XCTAssertEqual(try rect("Bullet", in: view).minX, column, accuracy: 0.5)
        XCTAssertEqual(try rect("Task", in: view).minX, column, accuracy: 0.5)
        XCTAssertGreaterThan(column, try rect("Parent", in: view).minX)
        XCTAssertEqual(try rect("Tabbed", in: view).minX, try rect("Spaced", in: view).minX, accuracy: 0.5)

        let range = (view.string as NSString).range(of: "Task")
        view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
        view.insertText(" edited", replacementRange: view.selectedRange())
        let expected = source.replacingOccurrences(of: "Task", with: "Task edited")
        XCTAssertEqual(controller.text, expected)
        controller.setMode(.text)
        XCTAssertEqual(view.string, expected)
        controller.setMode(.render)
        XCTAssertEqual(controller.text, expected)
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testMovingAndTypingRevealOnlyTheActiveListLine() {
        let source = "- **First**\n  2) _Second_\n- [ ] **Task**"
        let (controller, window) = editor(source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.showSyntaxForActiveBlock = true
        controller.goToSourceLocation((source as NSString).range(of: "Second").location + 3)
        XCTAssertTrue(view.string.contains("  2) _Second_\n"))
        XCTAssertFalse(view.string.contains("**First**"))
        XCTAssertFalse(view.string.contains("[ ]"))

        let inTask = (view.string as NSString).range(of: "Task").location
        XCTAssertNotEqual(inTask, NSNotFound)
        guard inTask != NSNotFound else { return }
        view.setSelectedRange(NSRange(location: inTask + 2, length: 0))
        XCTAssertTrue(view.string.contains("- [ ] **Task**"))
        XCTAssertFalse(view.string.contains("_Second_"))
        view.insertText("!", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, "- **First**\n  2) _Second_\n- [ ] **Ta!sk**")
        XCTAssertTrue(view.string.contains("- [ ] **Ta!sk**"))
        view.undoManager?.undo()
        XCTAssertEqual(controller.text, source)
    }

    func testHardBreakContinuationsAlignWithTheirItemText() throws {
        let cases: [(source: String, item: String, continuation: String)] = [
            ("12. One  \n    Two\n\nTail", "One", "Two"),
            ("- [ ] One  \n  Two\n\nTail", "One", "Two"),
            ("- Parent\n  - Nested  \n    Deep\n\nTail", "Nested", "Deep"),
            ("- Parent  \n  Back\n  - Nested\n\nTail", "Parent", "Back"),
            ("1. One\n lazy single-space\n\nTail", "One", "lazy"),
            ("- One\n  second   \n  third\n\nTail", "One", "second")
        ]
        for (source, item, continuation) in cases {
            let (controller, window) = editor(source)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation(source.utf16.count)
            let view = controller.listsEditor
            let first = try rect(item, in: view), second = try rect(continuation, in: view)
            XCTAssertGreaterThan(second.minY, first.minY, source.debugDescription)
            XCTAssertEqual(second.minX, first.minX, accuracy: 0.5, source.debugDescription)
            XCTAssertEqual(controller.text, source)
            let result = MarkdownRenderer().render(source)
            let rendered = (result.attributedString.string as NSString).range(of: continuation)
            let mapped = result.positionMap.sourceRange(fromRendered: rendered)
            XCTAssertEqual((source as NSString).substring(with: mapped), continuation, source.debugDescription)
            XCTAssertEqual(result.attributedString.length, MarkdownRenderer().render(source).attributedString.length)
        }
    }
}
#endif
