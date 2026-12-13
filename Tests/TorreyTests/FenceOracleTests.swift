#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

extension HighlightSpliceOracleTests {
    func testFenceCorpusMatchesFullPass() {
        for (index, source) in FenceCorpus.all.enumerated() {
            for textMode in [false, true] {
                for spacing: CGFloat in [0, 8] {
                    for (range, replacement) in FenceCorpus.edits(in: source) {
                        var model = HighlightSpliceModel(source, settings: HighlightSettings(headerSpacing: spacing, textMode: textMode))
                        _ = model.edit(range, replacement)
                        guard model.assertMatchesFull(self, "fence \(index), text=\(textMode), spacing=\(spacing), \(range) -> \(replacement)") else { return }
                    }
                }
            }
        }
    }

    func testOpeningAndClosingFencesMatchFullPass() {
        for marker in ["```", "~~~"] {
            for textMode in [false, true] {
                var model = HighlightSpliceModel("Before\n\n\nBody\n\n" + FenceCorpus.neighbors,
                                                 settings: HighlightSettings(headerSpacing: 8, textMode: textMode))
                for character in marker { _ = model.edit(NSRange(location: 8, length: 0), String(character)); XCTAssertTrue(model.assertMatchesFull(self, "opening")) }
                _ = model.edit(NSRange(location: (model.source as NSString).length, length: 0), "\n" + marker)
                XCTAssertTrue(model.assertMatchesFull(self, "closing"))
                _ = model.edit(NSRange(location: (model.source as NSString).length - 3, length: 3), "")
                XCTAssertTrue(model.assertMatchesFull(self, "delete closing"))
                _ = model.edit(NSRange(location: 8, length: 3), "")
                XCTAssertTrue(model.assertMatchesFull(self, "delete opening"))
            }
        }
    }
}

extension HighlightProvisionalOracleTests {
    func testFenceCorpusInstallsMatchFullPass() {
        for (index, source) in FenceCorpus.all.enumerated() {
            for textMode in [false, true] {
                for spacing: CGFloat in [0, 8] {
                    for (range, replacement) in FenceCorpus.edits(in: source) {
                        var model = ProvisionalModel(source, settings: HighlightSettings(headerSpacing: spacing, textMode: textMode))
                        model.edit(range, replacement)
                        guard model.assertInstalledMatchesFull(self, "fence \(index), text=\(textMode), spacing=\(spacing), \(range) -> \(replacement)") else { return }
                    }
                }
            }
        }
    }

    func testOpeningAndClosingFencesInstallMatchFullPass() {
        for marker in ["```", "~~~"] {
            for textMode in [false, true] {
                var model = ProvisionalModel("Before\n\n\nBody\n\n" + FenceCorpus.neighbors,
                                             settings: HighlightSettings(headerSpacing: 8, textMode: textMode))
                for character in marker { model.edit(NSRange(location: 8, length: 0), String(character)); XCTAssertTrue(model.assertInstalledMatchesFull(self, "opening")) }
                model.edit(NSRange(location: (model.source as NSString).length, length: 0), "\n" + marker)
                XCTAssertTrue(model.assertInstalledMatchesFull(self, "closing"))
                model.edit(NSRange(location: (model.source as NSString).length - 3, length: 3), "")
                XCTAssertTrue(model.assertInstalledMatchesFull(self, "delete closing"))
                model.edit(NSRange(location: 8, length: 3), "")
                XCTAssertTrue(model.assertInstalledMatchesFull(self, "delete opening"))
            }
        }
    }
}
#endif
