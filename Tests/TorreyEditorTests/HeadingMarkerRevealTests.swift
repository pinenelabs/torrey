import Foundation
import XCTest
@testable import TorreyEditor

/// `MarkdownEditing.headingMarkerEnd` and `deletingLastHeadingHash`, used when
/// Backspace reveals a heading's hidden marker (`HeadingMarkerRevealEditorTests`).
final class HeadingMarkerRevealTests: XCTestCase {
    func testMarkerEnd() {
        let cases: [(String, Int, Int?)] = [
            ("# Title", 0, 1), ("###### Six", 0, 6), ("##\tTab", 0, 2), ("Para\n## Title", 5, 7),
            // Not a marker followed by white space at a line start (a stale heading map).
            ("####### Seven", 0, nil), ("##Title", 0, nil), ("##", 0, nil), ("Para\n## Title", 6, nil),
            ("é\n## Title", 3, nil), ("## Title", 9, nil),
            // The renderer's heading white space (`\\h`) includes a no-break space.
            ("##\u{00A0}Title", 0, 2), ("#\u{3000}Title", 0, 1), ("##\u{200B}Title", 0, nil),
        ]
        for (source, lineStart, end) in cases {
            XCTAssertEqual(MarkdownEditing.headingMarkerEnd(in: source, lineStart: lineStart), end, "\(source.debugDescription) \(lineStart)")
        }
    }

    func testDeletingTheLastHash() throws {
        let cases: [(String, Int, String?)] = [
            ("# Title", 1, "Title"), ("#  \tTitle", 1, "Title"), ("#\u{00A0}\u{00A0}Title", 1, "Title"), ("Para\n# Title\nNext", 6, "Para\nTitle\nNext"),
            ("## Title", 2, nil), ("## Title", 1, nil), ("#Title", 1, nil), ("a# Title", 2, nil),
        ]
        for (source, caret, expected) in cases {
            let change = MarkdownEditing.deletingLastHeadingHash(in: source, caret: caret)
            XCTAssertEqual(change.map { (source as NSString).replacingCharacters(in: $0.range, with: $0.replacement) }, expected,
                           "\(source.debugDescription) \(caret)")
            if let change { XCTAssertEqual(change.range.location, caret - 1) }
        }
    }

    func testChangeStaysInLine() {
        let old = "Intro\n## Title\nNext"
        let cases: [(String, Bool)] = [
            (old, true), ("Intro\n### Title\nNext", true), ("Intro\n# Title\nNext", true), ("Intro\n## Titles\nNext", true),
            // Its first character, its line break, another line, or a new line break.
            ("Intro\n# Title\nNext".replacingOccurrences(of: "\n# ", with: "\n#  "), true),
            ("Intro\nTitle\nNext", false), ("Intro## Title\nNext", false), ("Intro\n## TitleNext", false),
            ("Intro!\n## Title\nNext", false), ("Intro\n## Title\nNext!", false), ("Intro\n## Ti\ntle\nNext", false),
            ("Next", false),
        ]
        for (new, stays) in cases {
            XCTAssertEqual(MarkdownEditing.changeStaysInLine(from: old, to: new, lineStart: 6), stays, new.debugDescription)
        }
    }
}
