#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

/// Render installs only the part of the display an edit changed
/// (`AttributedStringDelta`). The legacy editor replaces the whole storage, so
/// every step here must leave both editors the same.
@MainActor final class RenderStorageDeltaTests: XCTestCase {
    private static let block = """
    # Heading one

    A paragraph of ordinary text with **bold**, *italic* and `code`.

    - [ ] An open task
    - [x] A finished task
    - A plain item
      1. A nested item

    > A quoted line
    > > A nested quote

    | Name | Value |
    | ---- | ----- |
    | One  | 1     |

    ```swift
    let value = 1
    ```

    Closing prose with a [link](https://example.com) and a résumé 🌱.


    """

    private static func document(blocks: Int) -> String { String(repeating: block, count: blocks) }

    /// The end of the "Closing prose" line of the block at `index`.
    private static func proseEnd(inBlock index: Int) -> Int {
        let length = (block as NSString).length
        return index * length + (block as NSString).range(of: "🌱.").upperBound
    }

    func testStructuralEditsInTheMiddleMatchFullReplacement() {
        for showsRawBlock in [true, false] {
            let source = Self.document(blocks: 12)
            let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showsRawBlock)
            defer { pair.close() }
            pair.perform(.caret(Self.proseEnd(inBlock: 5)))
            pair.assertSame("caret, raw block \(showsRawBlock)")
            let actions: [LegacyEditorPair.Action] = [
                .type("x"), .type(" **bold**"), .returnKey, .returnKey, .type("# H"), .returnKey,
                .type("- "), .type("item"), .returnKey, .type("[ ] task"), .checkbox, .returnKey, .returnKey,
                .type("> quote"), .returnKey, .returnKey, .type("```"), .returnKey, .type("code"), .backspace,
                .type("`"), .type("c"), .type("`"), .backspace, .backspace, .tab, .backtab, .indent, .bold,
                .compose("日本"), .undo, .undo, .undo, .redo, .redo, .undo, .type("| a | b |"), .returnKey,
                .mode(.highlight), .type("y"), .mode(.render), .type("z"), .undo, .redo,
            ]
            for (index, action) in actions.enumerated() {
                pair.perform(action)
                guard pair.assertSame("step \(index) \(action.description), raw block \(showsRawBlock)") else { return }
            }
        }
    }

    func testRandomEditsMatchFullReplacement() {
        for (seed, showsRawBlock) in [(UInt64(0xDE17A), true), (0xDE17B, false)] {
            var random = SeededRandom(seed: highlightOracleSeed(seed))
            let pair = LegacyEditorPair(Self.document(blocks: 6), mode: .render, showsRawBlock: showsRawBlock)
            defer { pair.close() }
            for step in 0..<160 {
                let action = LegacyEditorPair.randomAction(sourceLength: pair.current.text.utf16.count,
                                                           modes: [.render, .render, .highlight], using: &random)
                pair.perform(action)
                guard pair.assertSame("seed \(seed) step \(step) \(action.description)") else { return }
            }
        }
    }

    /// The point of the delta: text the edit does not change stays in the
    /// storage, with the layout TextKit made for it.
    func testAnEditLeavesTheRestOfTheStorageInPlace() throws {
        let source = Self.document(blocks: 12)
        let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
        defer { pair.close() }
        pair.perform(.caret(Self.proseEnd(inBlock: 5)))
        let storage = try XCTUnwrap(pair.current.listsEditor.textStorage)
        let observer = StorageEdits()
        NotificationCenter.default.addObserver(observer, selector: #selector(StorageEdits.edited(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: storage)
        defer { NotificationCenter.default.removeObserver(observer) }
        let length = storage.length
        pair.perform(.type("x"))
        pair.assertSame("typed")
        XCTAssertEqual(storage.length, length + 1)
        XCTAssertFalse(observer.characterEdits.isEmpty)
        for edit in observer.characterEdits {
            XCTAssertLessThan(edit.length, 200, "A keystroke must not replace the document: \(edit)")
        }

        observer.characterEdits = []
        pair.perform(.type(" **bold**"))
        pair.assertSame("syntax")
        XCTAssertLessThan(observer.characterEdits.map(\.length).max() ?? 0, 400)

    }

    func testTheViewportAndCaretStayWhereFullReplacementKeepsThem() throws {
        let source = Self.document(blocks: 40)
        let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
        defer { pair.close() }
        pair.perform(.caret(Self.proseEnd(inBlock: 20)))
        for controller in [pair.current, pair.legacy] {
            controller.listsEditor.scrollRangeToVisible(controller.listsEditor.selectedRange())
        }
        pair.settle()
        func origins() throws -> [CGFloat] {
            try [pair.current, pair.legacy].map { try XCTUnwrap($0.listsEditor.enclosingScrollView).contentView.bounds.origin.y }
        }
        let before = try origins()
        XCTAssertGreaterThan(before[0], 1000, "The caret's paragraph is far down the note")
        for action: LegacyEditorPair.Action in [.type("x"), .type(" **b**"), .returnKey, .returnKey, .type("# H"), .undo, .redo, .backspace] {
            pair.perform(action)
            pair.assertSame(action.description)
            let now = try origins()
            XCTAssertEqual(now[0], now[1], accuracy: 1, "viewport after \(action.description)")
            let view = pair.current.listsEditor
            var actual = NSRange()
            let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: &actual)
            let visible = try XCTUnwrap(view.window).convertToScreen(view.convert(view.visibleRect, to: nil)).insetBy(dx: -2, dy: -2)
            XCTAssertTrue(visible.contains(NSPoint(x: caret.midX, y: caret.midY)), "caret visible after \(action.description)")
        }
    }

    func testACompositionReplacesTheWholeDisplayAndCommitsTheSame() {
        let pair = LegacyEditorPair(Self.document(blocks: 6), mode: .render, showsRawBlock: false)
        defer { pair.close() }
        pair.perform(.caret(Self.proseEnd(inBlock: 2)))
        for action: LegacyEditorPair.Action in [.compose("日本"), .type("x"), .compose("é"), .undo, .undo, .redo, .returnKey, .compose("語")] {
            pair.perform(action)
            pair.assertSame(action.description)
        }
        // Marked text held open across an edit, then committed.
        for controller in [pair.current, pair.legacy] {
            let view = controller.listsEditor
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            view.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        pair.settle()
        pair.assertSame("held composition")
    }
}

private final class StorageEdits: NSObject {
    var characterEdits: [NSRange] = []

    @objc func edited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage else { return }
        if storage.editedMask.contains(.editedCharacters) { characterEdits.append(storage.editedRange) }
    }
}
#endif
