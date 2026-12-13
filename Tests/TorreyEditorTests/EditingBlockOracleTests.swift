#if os(macOS)
import Foundation
import XCTest
import Torrey
@testable import TorreyEditor

/// `MarkdownBlock.editingBlock` scans only the cursor's block, and finds the
/// block the whole-source scan found, at every position.
@MainActor final class EditingBlockOracleTests: XCTestCase {

    func testRenderRevealsProseSyntaxOnlyOnTheCursorLine() {
        let source = "line 1\nline 2\n**line** 3"
        let pair = LegacyEditorPair(source, mode: .render)
        defer { pair.close() }
        let controller = pair.current
        let view = controller.listsEditor
        let thirdLine = (source as NSString).range(of: "**line** 3").location
        for flow in [false, true] {
            controller.flowParagraphsInRender = flow
            controller.goToSourceLocation(thirdLine + 4)
            XCTAssertTrue(view.string.contains("**line** 3"))
            controller.goToSourceLocation(2)
            XCTAssertTrue(view.string.contains("line 3"))
            XCTAssertFalse(view.string.contains("**"))
        }
        XCTAssertEqual(controller.text, source)
    }

    func testForeignSourceCannotPoisonRenderFenceCache() {
        let stored = "Title\n\n```\ncode\n\nmore\n```\n\nTail"
        let foreign = "Title\n\nplain\n\n~~~\nother\n~~~\n\nTail"
        let pair = LegacyEditorPair(stored, mode: .render)
        defer { pair.close() }
        let controller = pair.current
        let initial = controller.renderFenceIndexBuildCount
        for source in [foreign, stored, foreign, stored] {
            for position in 0..<(source as NSString).length {
                let anchor = MarkdownEditing.openingFenceLocation(in: source, at: position) ?? position
                XCTAssertEqual(controller.currentEditingBlock(in: source, at: position),
                               MarkdownBlock.editingBlock(in: source, at: anchor))
            }
        }
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial)
    }

    func testControllerReusesFencesUntilSourceChanges() {
        let pair = LegacyEditorPair("# Heading\n\nProse\n\n```\ncode\n\n", mode: .render)
        defer { pair.close() }
        let controller = pair.current
        let initial = controller.renderFenceIndexBuildCount
        pair.perform(.caret(3))
        pair.perform(.caret(12))
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial)
        pair.perform(.type("x"))
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial + 1)
        pair.perform(.undo)
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial + 2)
        pair.perform(.redo)
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial + 3)
        controller.text = "~~~\nreplacement\n\n"
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial + 4)
        pair.perform(.caret(5))
        XCTAssertEqual(controller.renderFenceIndexBuildCount, initial + 4)
    }

    func testEditingBlockMatchesTheWholeSourceScanAtEveryPosition() {
        var random = SeededRandom(seed: 0xB10C)
        var sources = Self.blockCorpus + ListsSpliceOracleTests.corpus
        for _ in 0..<160 { sources.append(ListsSpliceOracleTests.randomDocument(using: &random)) }
        sources.append(LargeMarkdownFixture.document(scale: 0.001))
        for (index, source) in sources.enumerated() {
            let length = (source as NSString).length
            let fences = FencedCodeBlock.blocks(in: source as NSString)
            for position in -1...(length + 1) {
                let expected = LegacyMarkdownBlock.editingBlock(in: source, at: position)
                let actual = MarkdownBlock.editingBlock(in: source, at: position, fencedBlocks: fences)
                guard actual == expected else {
                    XCTFail("source \(index) \(source.debugDescription.prefix(200)) at \(position): \(String(describing: actual)) vs \(String(describing: expected))")
                    return
                }
            }
        }
    }

    func testEditingBlockMatchesOnTheFixture() {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        let length = (source as NSString).length
        let fences = FencedCodeBlock.blocks(in: source as NSString)
        var random = SeededRandom(seed: 0xF1C5)
        for _ in 0..<400 {
            let position = random.int(0...length)
            XCTAssertEqual(MarkdownBlock.editingBlock(in: source, at: position, fencedBlocks: fences),
                           LegacyMarkdownBlock.editingBlock(in: source, at: position), "at \(position)")
        }
    }

    static let blockCorpus: [String] = [
        "", "```", "```\n", "```\n\n", "```\n# heading\n\n", "~~~\n\n~~~\n",
        "```\n\n```", "````\n```\n\n````\n", "```a`b\n\ntext\n",
        "```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter\n\n```\nopen to the end\n\nstill code",
        "~~~\ncode\n~~~\n```\nnext\n```\n  ```indented\n\t~~~ tab",
        "Para\n```\nfence after text\n```\nmore\n```",
        "Title\n=====\n\nSub\n---\n\nText\n***\n- - -\n_ _ _",
        "- a\n  - b\n    continued\n\tcontinued tab\n1) one\n10. ten\n- \n-x",
        "> q\n>> nested\n> \n>\n\n>after blank",
        "| a | b |\n|---|---|\n| 1 | 2 |\nx | y\n|only",
        "---\ntitle: t\n---\nBody\n\n+++\nkey\n+++",
        "Line\r\nnext\r\n\r\n- a\r\n- b\r\n",
        "a\u{2028}b\u{2029}c\n\u{85}d\n\n\u{2028}",
        "# h\n## h2 ##\n####### seven\n#nospace\n#\n# \n",
        "\n\n\n",
        " \t \n x \n",
        "e\u{301}\n```\u{301}\n``` \u{301}\n🌱 text\n\n- [ ] 日本",
        "x",
        "\n",
        "trailing\n",
    ]
}
#endif
