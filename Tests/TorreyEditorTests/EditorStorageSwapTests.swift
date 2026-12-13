#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Render re-renders and the source restore when leaving Render replace the
/// whole storage by deleting, then inserting (linear in the runs), and leave
/// exactly the storage and editor state that `setAttributedString` and a
/// whole-range replacement left.
@MainActor final class EditorStorageSwapTests: XCTestCase {

    func testRenderEditsCaretMovesAndModeSwitchesMatchTheLegacySwaps() {
        let sources = Self.corpus + [LargeMarkdownFixture.document(scale: 0.004)]
        for (index, source) in sources.enumerated() {
            for showsRawBlock in [true, false] {
                let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showsRawBlock)
                defer { pair.close() }
                guard pair.assertSame("source \(index) raw \(showsRawBlock) entry") else { return }
                let length = (source as NSString).length
                let steps: [LegacyEditorPair.Action] = [
                    .caret(length / 2), .type("x"), .type("🌱"), .returnKey, .backspace, .tab, .caret(0), .type("# "),
                    .undo, .undo, .redo, .caret(length), .type("- [ ] t"), .returnKey, .checkbox,
                    .mode(.text), .mode(.render), .mode(.highlight), .mode(.render), .mode(.lists), .mode(.text),
                ]
                for (step, action) in steps.enumerated() {
                    pair.perform(action)
                    guard pair.assertSame("source \(index) raw \(showsRawBlock) step \(step) \(action)") else { return }
                }
            }
        }
    }

    func testRandomEditsMatchTheLegacySwaps() {
        var random = SeededRandom(seed: 0x51A9)
        let source = LargeMarkdownFixture.document(scale: 0.005)
        let pair = LegacyEditorPair(source, mode: .render)
        defer { pair.close() }
        for step in 0..<60 {
            let action = LegacyEditorPair.randomAction(sourceLength: (pair.current.text as NSString).length,
                                                       modes: [.text, .highlight, .render], using: &random)
            pair.perform(action)
            guard pair.assertSame("step \(step) \(action)") else { return }
        }
    }

    func testComparisonFindsTextAttributeAndAttachmentDifferences() {
        let base = NSMutableAttributedString(string: "ab\u{fffc}c", attributes: [.foregroundColor: NSColor.labelColor])
        let checkbox = NSTextAttachment()
        checkbox.image = NSImage(systemSymbolName: "square", accessibilityDescription: "Unchecked")
        checkbox.bounds = NSRect(x: 0, y: -2, width: 12, height: 12)
        base.addAttribute(.attachment, value: checkbox, range: NSRange(location: 2, length: 1))
        let copy = NSMutableAttributedString(attributedString: base)
        let twin = NSTextAttachment()
        twin.image = NSImage(systemSymbolName: "square", accessibilityDescription: "Unchecked")
        twin.bounds = checkbox.bounds
        copy.addAttribute(.attachment, value: twin, range: NSRange(location: 2, length: 1))
        XCTAssertNil(EditorStorageComparison.difference(base, copy), "a new, equal checkbox is the same")
        twin.bounds.origin.y = -3
        XCTAssertNotNil(EditorStorageComparison.difference(base, copy), "checkbox bounds")
        twin.bounds = checkbox.bounds
        copy.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 3, length: 1))
        XCTAssertNotNil(EditorStorageComparison.difference(base, copy), "color")
        XCTAssertNotNil(EditorStorageComparison.difference(base, NSAttributedString(string: "ab\u{fffc}d")), "text")
    }

    static let corpus: [String] = [
        "# Title\n\nA **bold** paragraph with `code` and [a link](https://example.com).\nIts second line.\n\n- [ ] Task\n- [x] Done\n- Item",
        "> quote\n> > nested\n\nPara\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet a = 1\n```\n\nEnd",
        "---\ntitle: x\n---\n\n## Heading ##\n\nText with ~~strike~~ and *it* and https://example.com\n\n1. one\n2) two",
        "Emoji 🌱 text\n\n- e\u{301} cafe\n\n> 👍🏽 quote\r\nnext\u{2028}line",
        "",
    ]
}
#endif
