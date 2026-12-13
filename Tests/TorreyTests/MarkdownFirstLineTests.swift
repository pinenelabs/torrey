import XCTest
import Torrey

final class MarkdownFirstLineTests: XCTestCase {
    func testStripsBlockAndInlineMarkdownButKeepsTheWords() {
        let examples = [
            ("# **A bold** and *italic* title #\nIgnored second line", "A bold and italic title"),
            ("###### __Bold__ _italic_ ~~old~~ `code`", "Bold italic old code"),
            ("- **A list item**", "A list item"),
            ("23) *An ordered item*", "An ordered item"),
            ("> - [x] **A completed task**", "A completed task"),
            ("> > 1. [X] *A nested task*", "A nested task"),
            ("- [ ] An unfinished task", "An unfinished task"),
            ("[A **link**](https://example.com \"Title\")", "A link"),
            ("![An *image*](photo.png)", "An image"),
            ("<span>Inline HTML</span>", "Inline HTML"),
            ("Tom &amp; Jerry", "Tom & Jerry"),
            ("\u{FEFF}## Title\r\nSecond", "Title")
        ]
        for (source, expected) in examples {
            XCTAssertEqual(MarkdownFirstLine.text(in: source), expected, source)
        }
    }

    func testLiteralPunctuationAndCodeAreNotTreatedAsFormatting() {
        XCTAssertEqual(MarkdownFirstLine.text(in: "\\# literal \\*stars\\*"), "# literal *stars*")
        XCTAssertEqual(MarkdownFirstLine.text(in: "Use `**literal**` syntax"), "Use **literal** syntax")
        XCTAssertEqual(MarkdownFirstLine.text(in: "Version 1.2 and C++"), "Version 1.2 and C++")
        XCTAssertEqual(MarkdownFirstLine.text(in: "- \\[x] Literal checkbox"), "[x] Literal checkbox")
    }

    func testDoesNotInventATitleFromAnotherLineOrSyntaxAlone() {
        for source in ["", "\n# Later", "   \r\nLater", "#", "---", "* * *", "- [x]", "```swift\nlet value = 1"] {
            XCTAssertEqual(MarkdownFirstLine.text(in: source), "", source)
        }
    }
}
