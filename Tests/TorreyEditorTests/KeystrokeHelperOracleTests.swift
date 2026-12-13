#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// The keystroke helpers that used to read whole sources give the results of
/// the versions they replaced: `MarkdownEditing.difference` (Characters
/// compared only on changed lines),
/// and the editor's Text/Highlight edits (the known edit, or a UTF-16 diff;
/// `differ` for undo; a cached `text`).
@MainActor final class KeystrokeHelperOracleTests: XCTestCase {

    // MARK: - MarkdownEditing.difference

    func testExactDifferencePreservesNormalizationAndCharacterBoundaries() throws {
        let cases = [
            ("e\u{301}", "é"),
            ("e\u{301}x", "éy"),
            ("xe\u{301}", "yé"),
            ("a\u{301}", "a\u{308}"),
            ("a👍🏽b", "a👍🏿b"),
            ("before\r\nafter", "before\nafter"),
            ("prefix\ne\u{301}x\nsuffix", "prefix\néy\nsuffix")
        ]
        for (before, after) in cases {
            let change = try XCTUnwrap(MarkdownEditing.difference(from: before, to: after, preservingCodeUnits: true))
            let result = (before as NSString).replacingCharacters(in: change.range, with: change.replacement)
            XCTAssertEqual(Array(result.utf16), Array(after.utf16))
            let range = try XCTUnwrap(Range(change.range, in: before))
            XCTAssertTrue(range.lowerBound == before.endIndex || before.indices.contains(range.lowerBound))
            XCTAssertTrue(range.upperBound == before.endIndex || before.indices.contains(range.upperBound))
        }
        XCTAssertNil(MarkdownEditing.difference(from: "é", to: "é", preservingCodeUnits: true))
        XCTAssertNil(MarkdownEditing.difference(from: "e\u{301}", to: "é"), "the default retains canonical comparison")
    }

    func testDifferenceMatchesTheWholeCharacterComparison() {
        var random = SeededRandom(seed: 0xD1FF)
        let pieces = ["a", "b", " ", "\n", "\r\n", "\r", "\u{2028}", "\u{85}", "e\u{301}", "\u{e9}", "\u{301}", "🌱", "👍🏽",
                      "🇫🇷", "🇩🇪", "👩‍👩‍👧", "\u{200d}", "日本", "**", "\t", "\u{fe0e}", "☐"]
        func randomText(_ count: Int) -> String {
            (0..<count).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
        }
        for step in 0..<3000 {
            let before = randomText(random.int(0...30))
            let ns = before as NSString
            var after: String
            switch random.int(0...4) {
            case 0: after = before
            case 1:
                // Canonically equal spellings of the same text.
                after = before.replacingOccurrences(of: "\u{e9}", with: "e\u{301}")
            case 2: after = before.decomposedStringWithCanonicalMapping
            default:
                // Replace code units anywhere, even inside a surrogate pair or a cluster.
                let start = random.int(0...ns.length)
                let length = random.int(0...(ns.length - start))
                after = ns.replacingCharacters(in: NSRange(location: start, length: length), with: randomText(random.int(0...3)))
            }
            let expected = Self.legacyDifference(from: before, to: after)
            let actual = MarkdownEditing.difference(from: before, to: after)
            guard actual == expected else {
                XCTFail("step \(step): \(before.debugDescription) → \(after.debugDescription): \(String(describing: actual)) vs \(String(describing: expected))")
                return
            }
        }
    }

    func testCodeUnitDifferenceTurnsOneStringIntoTheOther() {
        var random = SeededRandom(seed: 0xC0DE)
        let pieces = ["a", "\n", "🌱", "e\u{301}", "\u{e9}", "日", "\r\n", "x"]
        for _ in 0..<2000 {
            let before = (0..<random.int(0...40)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            let after = (0..<random.int(0...40)).map { _ in pieces[random.int(0...(pieces.count - 1))] }.joined()
            let change = MarkdownEditing.codeUnitDifference(from: before as NSString, to: after as NSString)
            if (before as NSString).isEqual(to: after) { XCTAssertNil(change); continue }
            let applied = (before as NSString).replacingCharacters(in: change!.range, with: change!.replacement)
            XCTAssertTrue((applied as NSString).isEqual(to: after), "\(before.debugDescription) → \(after.debugDescription)")
        }
        // Long strings cross the 4K chunks.
        let long = String(repeating: "abc🌱\n", count: 3000) as NSString
        let edited = long.replacingCharacters(in: NSRange(location: 9001, length: 2), with: "XY") as NSString
        XCTAssertEqual(MarkdownEditing.codeUnitDifference(from: long, to: edited)?.range, NSRange(location: 9001, length: 2))
        // A change ending inside a surrogate pair takes the whole pair.
        let split = long.replacingCharacters(in: NSRange(location: 9001, length: 3), with: "XY") as NSString
        XCTAssertEqual(MarkdownEditing.codeUnitDifference(from: long, to: split)?.range, NSRange(location: 9001, length: 4))
    }

    /// `MarkdownEditing.difference` as it was: Characters of the whole strings.
    static func legacyDifference(from before: String, to after: String) -> MarkdownEditing.Change? {
        guard before != after else { return nil }
        let old = Array(before), new = Array(after)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        return MarkdownEditing.Change(range: NSRange(location: String(old.prefix(prefix)).utf16.count,
            length: String(old[prefix..<(old.count - suffix)]).utf16.count),
            replacement: String(new[prefix..<(new.count - suffix)]))
    }

    // MARK: - Editor

    func testTextAndHighlightEditsMatchTheLegacyPaths() {
        let sources = EditorStorageSwapTests.corpus + [LargeMarkdownFixture.document(scale: 0.005)]
        var random = SeededRandom(seed: 0xE017)
        for (index, source) in sources.enumerated() {
            for mode in [EditorMode.text, .highlight] {
                let pair = LegacyEditorPair(source, mode: mode)
                defer { pair.close() }
                let steps = index == sources.count - 1 ? 50 : 25
                for step in 0..<steps {
                    let action = LegacyEditorPair.randomAction(sourceLength: (pair.current.text as NSString).length,
                                                               modes: [mode], using: &random)
                    pair.perform(action)
                    guard pair.assertSame("source \(index) \(mode) step \(step) \(action)") else { return }
                    guard assertTextIsCurrent(pair.current, "source \(index) \(mode) step \(step) \(action)") else { return }
                }
            }
        }
    }

    func testRandomEditingAcrossModesMatchesTheLegacyPaths() {
        var random = SeededRandom(seed: 0x7A5C)
        for showsRawBlock in [true, false] {
            let pair = LegacyEditorPair(LargeMarkdownFixture.document(scale: 0.005), mode: .highlight, showsRawBlock: showsRawBlock)
            defer { pair.close() }
            for step in 0..<70 {
                let action = LegacyEditorPair.randomAction(sourceLength: (pair.current.text as NSString).length,
                                                           modes: [.text, .highlight, .render], using: &random)
                pair.perform(action)
                guard pair.assertSame("raw \(showsRawBlock) step \(step) \(action)") else { return }
                guard assertTextIsCurrent(pair.current, "raw \(showsRawBlock) step \(step) \(action)") else { return }
            }
        }
    }

    /// The published text and later reads share one String, so SwiftUI's
    /// `controller.text != text` and undo's check compare in O(1).
    func testPublishedTextIsTheStringLaterReadsReturn() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let pair = LegacyEditorPair("# Title\n\nSome text.\n\n- item", mode: mode)
            defer { pair.close() }
            let controller = pair.current
            controller.goToSourceLocation(18)
            for action in [LegacyEditorPair.Action.type("x"), .returnKey, .backspace, .bold, .undo, .redo] {
                LegacyEditorPair.perform(action, on: controller)
                let published = try XCTUnwrap(pair.published[0], "\(mode) \(action)")
                XCTAssertTrue((published as NSString) === (controller.text as NSString), "\(mode) \(action): published text is read back")
                XCTAssertTrue((controller.text as NSString) === (controller.text as NSString), "\(mode) \(action): reads share one String")
                XCTAssertTrue((controller.text as NSString).isEqual(to: controller.listsEditor.string) || mode == .render)
            }
        }
    }

    /// Every way the storage's characters change reaches `text`.
    func testTextFollowsEveryStorageChange() throws {
        let pair = LegacyEditorPair("Alpha\n\n- one", mode: .text)
        defer { pair.close() }
        let controller = pair.current
        let view = controller.listsEditor
        let storage = try XCTUnwrap(view.textStorage)
        _ = controller.text
        storage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "a")
        XCTAssertEqual(controller.text, "alpha\n\n- one", "a direct storage edit")
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: ">")
        XCTAssertEqual(controller.text, ">alpha\n\n- one", "an edit not yet processed")
        storage.endEditing()
        XCTAssertEqual(controller.text, ">alpha\n\n- one")
        storage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 2))
        XCTAssertEqual(controller.text, ">alpha\n\n- one", "attributes alone")
        // NSTextView's own editing path, with marked text (composition).
        view.setSelectedRange(NSRange(location: 6, length: 0))
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, ">alphaに\n\n- one", "marked text")
        view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, ">alpha日\n\n- one", "committed composition")
        // Input rules and the text setter.
        view.setSelectedRange(NSRange(location: (controller.text as NSString).length, length: 0))
        view.insertNewline(nil)
        XCTAssertEqual(controller.text, ">alpha日\n\n- one\n- ")
        controller.text = "Replaced"
        XCTAssertEqual(controller.text, "Replaced")
        XCTAssertTrue((controller.text as NSString).isEqual(to: view.string))
    }

    @discardableResult
    private func assertTextIsCurrent(_ controller: MacEditorViewController, _ context: String,
                                     file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard controller.captureViewState()?.mode.usesRenderedText != true else { return true }
        guard (controller.text as NSString).isEqual(to: controller.listsEditor.string) else {
            XCTFail("\(context): cached text differs from the storage", file: file, line: line)
            return false
        }
        return true
    }
}
#endif
