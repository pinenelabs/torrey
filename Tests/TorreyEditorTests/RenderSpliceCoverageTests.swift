#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// How often Render changes splice rather than render in full,
/// on the fixture, each compared with a full-render editor as
/// `RenderSpliceControllerTests` does.
@MainActor final class RenderSpliceCoverageTests: XCTestCase {

    static func pair(_ source: String) -> LegacyEditorPair { RenderSpliceControllerTests.pair(source) }

    @discardableResult
    func check(_ pair: LegacyEditorPair, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        RenderSpliceControllerTests.check(pair, context, file: file, line: line)
    }

    /// Typing prose (letters, digits, spaces, punctuation, deleting one
    /// character) anywhere outside code blocks splices at least 90% of the time.
    func testProseKeystrokesSplice() {
        var random = SeededRandom(seed: 0x5E14)
        let pair = Self.pair(LargeMarkdownFixture.document(scale: 0.01))
        defer { pair.close() }
        let controller = pair.current
        var attempts = 0, spliced = 0
        for step in 0..<70 {
            guard let caret = RenderSpliceControllerTests.proseCaret(in: controller.text as NSString, using: &random) else { continue }
            pair.perform(.caret(caret))
            // Raw-block moves map the caret again: delete only prose (deleting
            // a link's `)` leaves the document non-authoritative until it is back).
            let text = controller.text as NSString, at = controller.sourceInsertionLocation
            let deleting = at > 0 && RenderSpliceControllerTests.isProse(text.character(at: at - 1)) && random.chance(25)
            let before = controller.renderSpliceCount
            pair.perform(deleting ? .backspace : .type(["a", "Z", "7", " ", ".", ",", "'", "?", "-", "é"][random.int(0...9)]))
            attempts += 1
            if controller.renderSpliceCount > before { spliced += 1 }
            if step % 10 == 9 { guard check(pair, "keystroke \(step)") else { return } }
        }
        XCTAssertTrue(check(pair, "after keystrokes"))
        let rate = Double(spliced) / Double(max(1, attempts))
        print("render prose keystrokes: \(spliced) of \(attempts) spliced (\(Int(rate * 100))%); declines \(controller.renderDeclines)")
        XCTAssertGreaterThanOrEqual(rate, 0.9, "\(spliced) of \(attempts) spliced; declines \(controller.renderDeclines)")
    }

    /// Caret moves into another block (by `goToSourceLocation`, by the
    /// selection set in the display, and by arrow keys) splice at least 85% of the time.
    func testCaretMovesSplice() {
        var random = SeededRandom(seed: 0x5E15)
        let pair = Self.pair(LargeMarkdownFixture.document(scale: 0.01))
        defer { pair.close() }
        let controller = pair.current
        var moves = 0
        for step in 0..<90 {
            let display = controller.listsEditor.string as NSString
            let action: LegacyEditorPair.Action
            switch step % 3 {
            case 0: action = .caret(random.int(0...(controller.text as NSString).length))
            case 1: action = .select(random.int(0...display.length), 0)
            default: action = .command(["moveDown:", "moveUp:", "moveToEndOfParagraph:", "moveForward:"][random.int(0...3)])
            }
            let before = controller.renderRawBlockSpliceCount + controller.renderRawBlockDeclines.values.reduce(0, +)
            pair.perform(action)
            if controller.renderRawBlockSpliceCount + controller.renderRawBlockDeclines.values.reduce(0, +) > before { moves += 1 }
            if step % 10 == 9 { guard check(pair, "move \(step) \(action)") else { return } }
        }
        XCTAssertTrue(check(pair, "after moves"))
        let spliced = controller.renderRawBlockSpliceCount
        let rate = Double(spliced) / Double(max(1, moves))
        print("render caret moves: \(spliced) of \(moves) block changes spliced (\(Int(rate * 100))%); declines \(controller.renderRawBlockDeclines)")
        XCTAssertGreaterThan(moves, 40)
        XCTAssertGreaterThanOrEqual(rate, 0.85, "\(spliced) of \(moves) spliced; declines \(controller.renderRawBlockDeclines)")
    }

    /// Return splitting a prose line, Backspace joining it back, multi-line
    /// pastes into prose, and Return continuing then ending a list or quote
    /// splice at least 80% of the time.
    func testLineStructureEditsSplice() {
        var random = SeededRandom(seed: 0x5E17)
        let pair = Self.pair(LargeMarkdownFixture.document(scale: 0.01))
        defer { pair.close() }
        let controller = pair.current
        var edits = 0, spliced = 0
        for step in 0..<24 {
            let text = controller.text as NSString
            var actions: [LegacyEditorPair.Action]
            if step % 3 == 2, let end = RenderSpliceControllerTests.containerLineEnd(in: text, using: &random) {
                actions = [.caret(end), .returnKey, .type("next"), .returnKey, .returnKey, .backspace]
            } else if let caret = RenderSpliceControllerTests.proseCaret(in: text, using: &random) {
                actions = [.caret(caret), .returnKey, .backspace, .type(["one\ntwo", "a\n\nb", "\n"][step % 3])]
            } else {
                continue
            }
            for action in actions {
                let before = controller.renderSpliceCount
                pair.perform(action)
                if case .caret = action { continue }
                edits += 1
                if controller.renderSpliceCount > before { spliced += 1 }
            }
            if step % 4 == 3 { guard check(pair, "line structure \(step)") else { return } }
        }
        XCTAssertTrue(check(pair, "after line-structure edits"))
        let rate = Double(spliced) / Double(max(1, edits))
        print("render line-structure edits: \(spliced) of \(edits) spliced (\(Int(rate * 100))%); declines \(controller.renderDeclines)")
        XCTAssertGreaterThanOrEqual(rate, 0.8, "\(spliced) of \(edits); declines \(controller.renderDeclines)")
    }

}
#endif
