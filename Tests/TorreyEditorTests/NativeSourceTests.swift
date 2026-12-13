#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// In Text, Highlight and Render the source the editor publishes (and returns
/// from `text`) is a native Swift String, built edit by edit, so a host's
/// comparisons of the whole document never walk an NSString.
@MainActor final class NativeSourceTests: XCTestCase {

    func testReplacingUTF16RangeMatchesNSString() {
        var random = SeededRandom(seed: 0x9A71)
        let pieces = ["a", "\n", "🌱", "e\u{301}", "\u{e9}", "日本", "\r\n", "👩‍👩‍👧", "🇫🇷", " ", "**", "\u{2028}"]
        for step in 0..<3000 {
            let text = (0..<random.int(0...20)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            let bridged = random.chance(50) ? NSMutableString(string: text) as String : text
            let length = (text as NSString).length
            let start = random.int(0...length)
            let range = NSRange(location: start, length: random.int(0...(length - start)))
            let replacement = (0..<random.int(0...2)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            let expected = (text as NSString).replacingCharacters(in: range, with: replacement)
            let actual = bridged.replacingUTF16Range(range, with: replacement)
            XCTAssertTrue((actual as NSString).isEqual(to: expected), "step \(step): \(text.debugDescription) \(range) \(replacement.debugDescription)")
            let units = text.utf16
            let splitsPair = [range.location, NSMaxRange(range)].contains { offset in
                offset > 0 && offset < length && UTF16.isTrailSurrogate(units[units.index(units.startIndex, offsetBy: offset)])
            }
            if !splitsPair { XCTAssertTrue(actual.isContiguousUTF8, "step \(step): native result") }
        }
    }

    func testPublishedSourceIsNativeAfterTypingUndoAndRedo() throws {
        let sources = [
            "# Notes\n\nA paragraph with **bold** text.\n\n- [ ] Task\n- Item\n\nLast line.",
            "# Notes — “large” 🌱\n\nCafé e\u{301} 日本語 text.\n\n- [ ] Tâche\n- Élément\n\nDernière 👍🏽.",
        ]
        for source in sources {
            for mode in [EditorMode.text, .highlight, .render] {
                let controller = MacEditorViewController()
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled, .resizable],
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = controller
                defer { window.close(); controller.finishEditingSession() }
                var published: String?
                controller.onTextChange = { published = $0 }
                controller.onCaretPositionChange = { _ in }
                // As a document loaded through a text view would arrive: bridged.
                controller.text = NSMutableString(string: source) as String
                controller.setMode(mode)
                window.makeFirstResponder(controller.listsEditor)
                XCTAssertTrue(controller.text.isContiguousUTF8, "\(mode): text after entering the mode")
                let view = controller.listsEditor
                let paragraph = (source as NSString).range(of: " text.").location + 5
                controller.goToSourceLocation(paragraph)
                var expected = source
                var history: [String] = [source]
                let undo = try XCTUnwrap(view.undoManager)
                // One undo group per key, as the event loop makes them.
                undo.groupsByEvent = false
                defer { undo.groupsByEvent = true }
                for key in ["x", "é", "🌱", "\n", "y"] {
                    undo.beginUndoGrouping()
                    view.insertText(key, replacementRange: view.selectedRange())
                    undo.endUndoGrouping()
                    expected = (expected as NSString).replacingCharacters(in: NSRange(location: controller.sourceInsertionLocation - (key as NSString).length, length: 0), with: key)
                    history.append(expected)
                    try assertPublished(published, equals: expected, by: controller, "\(mode) typing \(key.debugDescription)")
                }
                undo.beginUndoGrouping()
                view.deleteBackward(nil)
                undo.endUndoGrouping()
                expected = history[history.count - 2]
                try assertPublished(published, equals: expected, by: controller, "\(mode) backspace")
                undo.undo()
                try assertPublished(published, equals: history.last!, by: controller, "\(mode) undo")
                undo.undo()
                try assertPublished(published, equals: history[history.count - 2], by: controller, "\(mode) second undo")
                undo.redo()
                try assertPublished(published, equals: history.last!, by: controller, "\(mode) redo")
                view.setSelectedRange(NSRange(location: 0, length: 3))
                undo.beginUndoGrouping()
                controller.toggleMarkdownWrapper("**")
                undo.endUndoGrouping()
                XCTAssertTrue(try XCTUnwrap(published).isContiguousUTF8, "\(mode) formatting")
                XCTAssertTrue((controller.text as NSString).isEqual(to: try XCTUnwrap(published)))
                for other in [EditorMode.text, .highlight, .render] where other != mode {
                    controller.setMode(other)
                    XCTAssertTrue(controller.text.isContiguousUTF8, "\(mode) → \(other)")
                }
            }
        }
    }

    private func assertPublished(_ published: String?, equals expected: String, by controller: MacEditorViewController,
                                 _ context: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let published = try XCTUnwrap(published, "\(context): nothing published", file: file, line: line)
        XCTAssertTrue((published as NSString).isEqual(to: expected), "\(context): \(published.debugDescription) vs \(expected.debugDescription)",
                      file: file, line: line)
        XCTAssertTrue(published.utf8.withContiguousStorageIfAvailable { _ in true } == true, "\(context): published text is native",
                      file: file, line: line)
        // The same String as later reads: equal Strings sharing storage compare in O(1).
        let read = controller.text
        XCTAssertTrue(read.utf8.withContiguousStorageIfAvailable { $0.baseAddress } == published.utf8.withContiguousStorageIfAvailable { $0.baseAddress },
                      "\(context): text returns the published String", file: file, line: line)
    }
}
#endif
