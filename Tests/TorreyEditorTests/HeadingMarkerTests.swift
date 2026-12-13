import Foundation
import XCTest
@testable import TorreyEditor

/// `MarkdownEditing.settingHeadingLevel` and `isTypedHeadingMarker`.
final class HeadingMarkerTests: XCTestCase {
    private func space(_ source: String, at location: Int, hidden: Bool, bodyStart: Int = 0) -> (String, Int)? {
        guard let change = MarkdownEditing.settingHeadingLevel(in: source, typingSpaceAt: location, syntaxHidden: hidden,
                                                                startingAt: bodyStart) else { return nil }
        return ((source as NSString).replacingCharacters(in: change.range, with: change.replacement),
                change.selectionAfter?.location ?? -1)
    }

    func testReplacesTheLevelAfterTheCaret() throws {
        for typed in 1...6 {
            for existing in 1...6 {
                let marker = String(repeating: "#", count: typed)
                let source = "Intro\n" + marker + String(repeating: "#", count: existing) + " Title *x*\nNext"
                for hidden in [false, true] {
                    let (result, caret) = try XCTUnwrap(space(source, at: 6 + typed, hidden: hidden))
                    XCTAssertEqual(result, "Intro\n" + marker + " Title *x*\nNext")
                    XCTAssertEqual(caret, 6 + typed + 1)
                }
            }
        }
        XCTAssertEqual(space("  ##### Title", at: 4, hidden: false)?.0, "  ## Title")
    }

    func testHiddenMarkersAndDelimitersBeforeTheCaret() throws {
        let cases: [(String, Int, String, Int)] = [
            ("# ###Title", 5, "### Title", 4),
            ("###### #Title", 8, "# Title", 2),
            ("# **###Daily Review** and **Complete presentation** ", 7, "### **Daily Review** and **Complete presentation** ", 4),
            ("**###Daily Review** and more", 5, "### **Daily Review** and more", 4),
            ("## _~~#x~~_", 7, "# _~~x~~_", 2),
            ("`##code` text", 3, "## `code` text", 3),
            ("[##link](url)", 3, "## [link](url)", 3),
            // A hash after the caret is the title's own text once a hidden marker or delimiter precedes.
            ("# ### Topic", 4, "## # Topic", 3),
            ("**#### x**", 5, "### **# x**", 4),
        ]
        for (source, location, expected, caret) in cases {
            let result = try XCTUnwrap(space(source, at: location, hidden: true), source)
            XCTAssertEqual(result.0, expected, source)
            XCTAssertEqual(result.1, caret, source)
            XCTAssertNil(space(source, at: location, hidden: false), "shown syntax: \(source)")
        }
    }

    func testOrdinarySpacesAndOtherLines() {
        let cases: [(String, Int)] = [
            ("###Title", 3), ("Some ###text", 8), ("- ###Title", 5), ("> ###Title", 5), ("1. #Title", 4),
            ("# #######Title", 9), ("#######Title", 7), ("###x# Title", 3), ("###", 3), ("    ### # x", 7),
            ("```\n#### x\n```", 7), ("# Title", 7),
            // Code inside a longer fence; the first line is inline code, not an opening fence.
            ("```sample```\n````\n## Topic\n````", 19),
        ]
        for (source, location) in cases {
            for hidden in [false, true] {
                XCTAssertNil(space(source, at: location, hidden: hidden), "\(source.debugDescription) \(location) \(hidden)")
            }
        }
        XCTAssertNil(space("---\n###\n---\n# x", at: 7, hidden: true, bodyStart: 12))
    }

    func testTypedMarkerPrefix() {
        for prefix in ["#", "###", "######", "   ##"] { XCTAssertTrue(MarkdownEditing.isTypedHeadingMarker(prefix), prefix) }
        for prefix in ["", "#######", "    #", "a#", "# #", "• #"] { XCTAssertFalse(MarkdownEditing.isTypedHeadingMarker(prefix), prefix) }
    }
}
