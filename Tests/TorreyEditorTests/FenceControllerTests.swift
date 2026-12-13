#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

@MainActor private func checkFenceCorpus(provisional: Bool) async -> Bool {
    for (index, source) in FenceCorpus.all.enumerated() {
        for mode in [EditorMode.text, .highlight] {
            for spacing in [CGFloat(0), 8] {
                let pair = HighlightSpliceControllerTests.pair(source, mode: mode) {
                    $0.headerSpacing = spacing
                    $0.highlightProvisionalThreshold = provisional ? 1 : Int.max
                    $0.highlightStyleDebounce = .zero
                }
                defer { pair.close() }
                for (range, replacement) in FenceCorpus.edits(in: source) {
                    pair.current.text = source
                    pair.legacy.text = source
                    pair.perform(.select(range.location, range.length))
                    pair.perform(.type(replacement))
                    await pair.current.settleHighlightStyling()
                    pair.settle()
                    guard HighlightSpliceControllerTests.check(pair, "fence \(index), \(mode), spacing=\(spacing), \(range) -> \(replacement)") else { return false }
                }
            }
        }
    }
    return true
}

@MainActor private func checkFenceSequence(provisional: Bool) async -> Bool {
    for marker in ["```", "~~~"] {
        for mode in [EditorMode.text, .highlight] {
            let pair = HighlightSpliceControllerTests.pair("Before\n\n\nBody\n\n" + FenceCorpus.neighbors, mode: mode) {
                $0.headerSpacing = 8
                $0.highlightProvisionalThreshold = provisional ? 1 : Int.max
                $0.highlightStyleDebounce = .zero
            }
            defer { pair.close() }
            pair.perform(.caret(8))
            for character in marker {
                pair.perform(.type(String(character)))
                await pair.current.settleHighlightStyling()
                pair.settle()
                guard HighlightSpliceControllerTests.check(pair, "opening \(marker)") else { return false }
            }
            pair.perform(.caret((pair.current.text as NSString).length))
            pair.perform(.type("\n" + marker))
            await pair.current.settleHighlightStyling()
            pair.settle()
            guard HighlightSpliceControllerTests.check(pair, "closing \(marker)") else { return false }
            pair.perform(.select((pair.current.text as NSString).length - 3, 3))
            pair.perform(.type(""))
            await pair.current.settleHighlightStyling()
            pair.settle()
            guard HighlightSpliceControllerTests.check(pair, "delete closing \(marker)") else { return false }
            pair.perform(.select(8, 3))
            pair.perform(.type(""))
            await pair.current.settleHighlightStyling()
            pair.settle()
            guard HighlightSpliceControllerTests.check(pair, "delete opening \(marker)") else { return false }
        }
    }
    return true
}

extension HighlightSpliceControllerTests {
    func testFenceCorpusMatchesFullPass() async { let matches = await checkFenceCorpus(provisional: false); XCTAssertTrue(matches) }
    func testFenceTransitionsMatchFullPass() async { let matches = await checkFenceSequence(provisional: false); XCTAssertTrue(matches) }
}

extension HighlightProvisionalControllerTests {
    func testFenceCorpusInstallsMatchFullPass() async { let matches = await checkFenceCorpus(provisional: true); XCTAssertTrue(matches) }
    func testFenceTransitionsInstallMatchFullPass() async { let matches = await checkFenceSequence(provisional: true); XCTAssertTrue(matches) }

    func testUnclosedLargeFenceInstallsMatchFullPass() async {
        for newline in ["", "\n"] {
            for mode in [EditorMode.text, .highlight] {
                let source = LargeMarkdownFixture.document(scale: 0.052) + "\n\n```\nfirst\n\nlast" + newline
                let pair = HighlightSpliceControllerTests.pair(source, mode: mode) { $0.highlightStyleDebounce = .zero }
                defer { pair.close() }
                for offset in [0, 6, 11] {
                    pair.perform(.caret((pair.current.text as NSString).length - offset))
                    pair.perform(.type("x"))
                    XCTAssertTrue(pair.current.highlightIsProvisional)
                    await pair.current.settleHighlightStyling()
                    pair.settle()
                    guard HighlightSpliceControllerTests.check(pair, "unclosed large fence \(mode), newline=\(newline.count), offset=\(offset)") else { return }
                }
            }
        }
    }
}
#endif
