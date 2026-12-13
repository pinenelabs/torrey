#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

@MainActor final class RenderProseTailTests: XCTestCase {
    private let prefix = String(repeating: "A paragraph of ordinary text.\n\n", count: 560)

    func testEndEditsMatchFullRenderingThroughUndoAndMarkdownFallback() {
        let source = prefix + "# An ending\nFirst line\nLast line\n"
        let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
        defer { pair.close() }
        pair.perform(.caret(source.utf16.count))
        let renders = pair.current.renderCount
        for action: LegacyEditorPair.Action in [.type("x"), .type(" résumé"), .returnKey, .type("Next"),
                                                .backspace, .undo, .redo] {
            pair.perform(action)
            pair.assertSame(action.description)
        }
        XCTAssertEqual(pair.current.renderCount, renders)
        pair.perform(.type(" **bold**"))
        XCTAssertGreaterThan(pair.current.renderCount, renders)
        pair.assertSame("Markdown fallback")
        for action: LegacyEditorPair.Action in [.compose("日本"), .undo, .redo, .mode(.text), .mode(.render)] {
            pair.perform(action)
            pair.assertSame(action.description)
        }
    }

    func testForeignStorageEditForcesFreshRendering() {
        let source = prefix + "Final paragraph."
        let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
        defer { pair.close() }
        pair.perform(.caret(source.utf16.count))
        let before = pair.current.renderCount
        let storage = pair.current.listsEditor.textStorage
        storage?.addAttribute(.toolTip, value: "Temporary", range: NSRange(location: 1, length: 1))
        pair.perform(.type("x"))
        XCTAssertGreaterThan(pair.current.renderCount, before)
        XCTAssertNil(storage?.attribute(.toolTip, at: 1, effectiveRange: nil))
        pair.assertSame("Storage revision changed")
    }

    func testUnclosedFenceAndReferenceDefinitionUseFullDocumentContext() {
        for ending in ["```\n\nPlain content", "![one][dest]\n\n[dest]:\nexample"] {
            let source = prefix + ending
            let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: false)
            defer { pair.close() }
            pair.perform(.caret(source.utf16.count))
            let before = pair.current.renderCount
            pair.perform(.type("x"))
            XCTAssertGreaterThan(pair.current.renderCount, before)
            pair.assertSame("Context from earlier lines")
        }
    }
}
#endif
