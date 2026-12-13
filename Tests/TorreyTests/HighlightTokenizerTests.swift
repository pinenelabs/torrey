//
//  HighlightTokenizerTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

final class HighlightTokenizerTests: XCTestCase {

    var tokenizer: HighlightTokenizer!

    override func setUp() {
        super.setUp()
        tokenizer = HighlightTokenizer()
    }

    override func tearDown() {
        tokenizer = nil
        super.tearDown()
    }

    // MARK: - Headings

    func testH1Detection() {
        let tokens = tokenizer.tokens(in: "# Heading One")
        let headings = tokens.filter { $0.kind == .h1 }
        XCTAssertEqual(headings.count, 1, "Should detect exactly one H1 token")
    }

    func testH2Detection() {
        let tokens = tokenizer.tokens(in: "## Heading Two")
        let headings = tokens.filter { $0.kind == .h2 }
        XCTAssertEqual(headings.count, 1)
    }

    func testH6Detection() {
        let tokens = tokenizer.tokens(in: "###### Heading Six")
        let headings = tokens.filter { $0.kind == .h6 }
        XCTAssertEqual(headings.count, 1)
    }

    func testMultipleHeadings() {
        let text = "# H1\n## H2\n### H3"
        let tokens = tokenizer.tokens(in: text)
        let kinds: Set<TokenKind> = [.h1, .h2, .h3]
        let headingTokens = tokens.filter { kinds.contains($0.kind) }
        XCTAssertEqual(headingTokens.count, 3)
    }

    func testHeadingDelimitersCannotConsumeAdjacentLines() {
        for newline in ["\n", "\r\n"] {
            let lines = ["# ", "", "Body", "##\tTitle\t##\t", "", "###", "Next", "#\u{A0}Last"]
            let source = lines.joined(separator: newline)
            let headings = tokenizer.tokens(in: source).filter { $0.kind.isHeading }
            XCTAssertEqual(headings.map { (source as NSString).substring(with: $0.range) }, [lines[3], lines[7]])
            XCTAssertEqual(headings.first?.prefixLength, 3)
        }
    }

    func testNonHeadingHashNotDetected() {
        // A # not at line start should NOT be detected as heading
        let tokens = tokenizer.tokens(in: "Text with # hash")
        let headings = tokens.filter {
            [TokenKind.h1, .h2, .h3, .h4, .h5, .h6].contains($0.kind)
        }
        XCTAssertEqual(headings.count, 0)
    }

    // MARK: - Bold

    func testBoldAsterisks() {
        let tokens = tokenizer.tokens(in: "This is **bold** text")
        let bold = tokens.filter { $0.kind == .bold }
        XCTAssertEqual(bold.count, 1)
    }

    func testBoldUnderscores() {
        let tokens = tokenizer.tokens(in: "__bold__")
        let bold = tokens.filter { $0.kind == .bold }
        XCTAssertEqual(bold.count, 1)
    }

    // MARK: - Italic

    func testItalicAsterisks() {
        let tokens = tokenizer.tokens(in: "This is *italic* text")
        let italic = tokens.filter { $0.kind == .italic }
        XCTAssertEqual(italic.count, 1)
    }

    func testItalicUnderscores() {
        let tokens = tokenizer.tokens(in: "_italic_")
        let italic = tokens.filter { $0.kind == .italic }
        XCTAssertEqual(italic.count, 1)
    }

    // MARK: - Bold+Italic

    func testBoldItalicAsterisks() {
        let tokens = tokenizer.tokens(in: "This is ***bold italic*** text")
        let boldItalic = tokens.filter { $0.kind == .boldItalic }
        XCTAssertEqual(boldItalic.count, 1, "Should detect exactly one boldItalic token")
    }

    func testBoldItalicUnderscores() {
        let tokens = tokenizer.tokens(in: "___bold italic___")
        let boldItalic = tokens.filter { $0.kind == .boldItalic }
        XCTAssertEqual(boldItalic.count, 1)
    }

    func testBoldItalicRangeCoversDelimiters() {
        let text = "***both***"
        let tokens = tokenizer.tokens(in: text)
        let boldItalic = tokens.filter { $0.kind == .boldItalic }
        XCTAssertEqual(boldItalic.count, 1)
        XCTAssertEqual(boldItalic.first?.range, NSRange(location: 0, length: 10))
    }

    func testBoldItalicDoesNotProduceBoldOrItalic() {
        let tokens = tokenizer.tokens(in: "***only this***")
        let bold = tokens.filter { $0.kind == .bold }
        let italic = tokens.filter { $0.kind == .italic }
        XCTAssertEqual(bold.count, 0, "Bold should not match inside boldItalic")
        XCTAssertEqual(italic.count, 0, "Italic should not match inside boldItalic")
    }

    func testBoldItalicNotInsideCodeBlock() {
        let text = "```\n***not bold italic***\n```"
        let tokens = tokenizer.tokens(in: text)
        let boldItalic = tokens.filter { $0.kind == .boldItalic }
        XCTAssertEqual(boldItalic.count, 0)
    }

    func testBoldItalicCoexistsWithBoldAndItalic() {
        let text = "***both*** and **bold** and *italic*"
        let tokens = tokenizer.tokens(in: text)
        XCTAssertEqual(tokens.filter { $0.kind == .boldItalic }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .bold }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .italic }.count, 1)
    }

    // MARK: - Code

    func testInlineCode() {
        let tokens = tokenizer.tokens(in: "Use `code` here")
        let code = tokens.filter { $0.kind == .codeInline }
        XCTAssertEqual(code.count, 1)
    }

    func testFencedCodeBlock() {
        let text = "```swift\nlet x = 1\n```"
        let tokens = tokenizer.tokens(in: text)
        let code = tokens.filter { $0.kind == .codeBlock }
        XCTAssertEqual(code.count, 1)
    }

    // MARK: - codeBlockRanges Derivation
    //
    // Editors on both platforms derive the Highlight-mode code block
    // background decoration ranges from this shared `[Token].codeBlockRanges`
    // helper — these tests cover that shared derivation logic
    // directly rather than duplicating it per platform.

    func testCodeBlockRangesExtractsSingleFencedBlock() {
        let text = "```swift\nlet x = 1\n```"
        let tokens = tokenizer.tokens(in: text)
        let ranges = tokens.codeBlockRanges
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(ranges.first, tokens.first { $0.kind == .codeBlock }?.range)
    }

    func testCodeBlockRangesExtractsMultipleFencedBlocks() {
        let text = "```\nfirst\n```\n\nsome text\n\n```\nsecond\n```"
        let tokens = tokenizer.tokens(in: text)
        let ranges = tokens.codeBlockRanges
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(ranges, tokens.filter { $0.kind == .codeBlock }.map(\.range))
    }

    func testCodeBlockRangesEmptyWhenNoCodeBlocks() {
        let text = "# Heading\n\nJust a paragraph with `inline code`."
        let tokens = tokenizer.tokens(in: text)
        XCTAssertTrue(tokens.codeBlockRanges.isEmpty)
    }

    func testCodeBlockRangesIgnoresOtherTokenKinds() {
        // Fenced blocks are line-anchored (`^` in codeBlockRegex), so the
        // fence markers each need their own line.
        let text = "**bold**\n```\ncode\n```\n*italic*"
        let tokens = tokenizer.tokens(in: text)
        let ranges = tokens.codeBlockRanges
        XCTAssertEqual(ranges.count, 1, "Only the fenced block should contribute a range")
        let boldRange = tokens.first { $0.kind == .bold }?.range
        XCTAssertNotEqual(ranges.first, boldRange, "codeBlockRanges must not pick up a non-codeBlock token's range")
    }

    // MARK: - Lists

    func testUnorderedListDash() {
        let tokens = tokenizer.tokens(in: "- Item one\n- Item two")
        let list = tokens.filter { $0.kind == .list }
        XCTAssertEqual(list.count, 2)
    }

    func testUnorderedListAsterisk() {
        let tokens = tokenizer.tokens(in: "* Item")
        let list = tokens.filter { $0.kind == .list }
        XCTAssertEqual(list.count, 1)
    }

    func testOrderedList() {
        let tokens = tokenizer.tokens(in: "1. First\n2. Second\n3. Third")
        let list = tokens.filter { $0.kind == .list }
        XCTAssertEqual(list.count, 3)
    }

    // MARK: - Blockquote

    func testBlockquote() {
        let tokens = tokenizer.tokens(in: "> This is a quote")
        let quotes = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(quotes.count, 1)
    }

    // MARK: - Links

    func testLink() {
        let tokens = tokenizer.tokens(in: "[Apple](https://apple.com)")
        let links = tokens.filter { $0.kind == .link }
        XCTAssertEqual(links.count, 1)
    }

    func testMultipleLinks() {
        let text = "[A](http://a.com) and [B](http://b.com)"
        let tokens = tokenizer.tokens(in: text)
        let links = tokens.filter { $0.kind == .link }
        XCTAssertEqual(links.count, 2)
    }

    // MARK: - Edge cases

    func testEmptyDocument() {
        let tokens = tokenizer.tokens(in: "")
        XCTAssertTrue(tokens.isEmpty)
    }

    func testPlainTextHasNoTokens() {
        let tokens = tokenizer.tokens(in: "Just plain text with no Markdown syntax at all.")
        // No markdown tokens expected
        let mdTokens = tokens.filter {
            [TokenKind.h1, .h2, .h3, .bold, .italic, .list, .blockquote, .link].contains($0.kind)
        }
        XCTAssertTrue(mdTokens.isEmpty)
    }

    func testTokenRangesAreValid() {
        let text = "# Heading\n**bold** and *italic*"
        let tokens = tokenizer.tokens(in: text)
        let nsText = text as NSString
        for token in tokens {
            XCTAssertNotEqual(token.range.location, NSNotFound, "Token range location should not be NSNotFound")
            XCTAssertGreaterThanOrEqual(token.range.location, 0)
            XCTAssertGreaterThan(token.range.length, 0)
            XCTAssertLessThanOrEqual(
                token.range.location + token.range.length,
                nsText.length,
                "Token range must not exceed text length"
            )
        }
    }

    // MARK: - Strikethrough

    func testStrikethroughBasic() {
        let tokens = tokenizer.tokens(in: "~~deleted~~")
        let st = tokens.filter { $0.kind == .strikethrough }
        XCTAssertEqual(st.count, 1)
    }

    func testStrikethroughRequiresNonWhitespaceBoundary() {
        // Spaces inside delimiters should not form a valid strikethrough
        let tokens = tokenizer.tokens(in: "~~ not strikethrough ~~")
        let st = tokens.filter { $0.kind == .strikethrough }
        XCTAssertEqual(st.count, 0)
    }

    func testStrikethroughNotInsideTildeFence() {
        // ~~~ should not produce a strikethrough token
        let tokens = tokenizer.tokens(in: "~~~\ncode\n~~~")
        let st = tokens.filter { $0.kind == .strikethrough }
        XCTAssertEqual(st.count, 0)
    }

    func testStrikethroughInsideText() {
        let text = "Keep ~~this~~ deleted"
        let tokens = tokenizer.tokens(in: text)
        let st = tokens.filter { $0.kind == .strikethrough }
        XCTAssertEqual(st.count, 1)
        // Verify range covers "~~this~~"
        let nsText = text as NSString
        let matched = nsText.substring(with: st[0].range)
        XCTAssertEqual(matched, "~~this~~")
    }

    func testStrikethroughNotInsideCodeBlock() {
        let text = "```\n~~not strikethrough~~\n```"
        let tokens = tokenizer.tokens(in: text)
        let st = tokens.filter { $0.kind == .strikethrough }
        XCTAssertEqual(st.count, 0, "Strikethrough inside code block should be suppressed")
    }

    // MARK: - Auto-links

    func testAutoLinkHTTPS() {
        let tokens = tokenizer.tokens(in: "Visit https://example.com for info")
        let al = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(al.count, 1)
        let matched = ("Visit https://example.com for info" as NSString).substring(with: al[0].range)
        XCTAssertEqual(matched, "https://example.com")
    }

    func testAutoLinkHTTP() {
        let tokens = tokenizer.tokens(in: "See http://example.org")
        let al = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(al.count, 1)
    }

    func testAutoLinkNotInsideExplicitLink() {
        // URL inside [text](url) should not produce an auto-link token
        let tokens = tokenizer.tokens(in: "[Example](https://example.com)")
        let al = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(al.count, 0, "Bare URL inside explicit link syntax must not produce auto-link")
    }

    func testAutoLinkNotInsideCodeBlock() {
        let text = "```\nhttps://example.com\n```"
        let tokens = tokenizer.tokens(in: text)
        let al = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(al.count, 0, "Auto-link inside code block should be suppressed")
    }

    func testMultipleAutoLinks() {
        let text = "Go to https://a.com and https://b.com"
        let tokens = tokenizer.tokens(in: text)
        let al = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(al.count, 2)
    }

    // MARK: - Images

    func testImageBasic() {
        let tokens = tokenizer.tokens(in: "![alt text](https://example.com/img.png)")
        let imgs = tokens.filter { $0.kind == .image }
        XCTAssertEqual(imgs.count, 1)
    }

    func testImageEmptyAlt() {
        let tokens = tokenizer.tokens(in: "![](https://example.com/img.png)")
        let imgs = tokens.filter { $0.kind == .image }
        XCTAssertEqual(imgs.count, 1)
    }

    func testImageDoesNotProduceLinkToken() {
        // ![alt](url) should produce .image, NOT .link
        let tokens = tokenizer.tokens(in: "![alt](https://example.com/img.png)")
        let links = tokens.filter { $0.kind == .link }
        XCTAssertEqual(links.count, 0, "Image syntax must not produce a link token")
    }

    func testImageAndLinkCoexist() {
        let text = "![img](https://a.com/img.png) and [link](https://b.com)"
        let tokens = tokenizer.tokens(in: text)
        let imgs = tokens.filter { $0.kind == .image }
        let links = tokens.filter { $0.kind == .link }
        XCTAssertEqual(imgs.count, 1)
        XCTAssertEqual(links.count, 1)
    }

    func testImageNotInsideCodeBlock() {
        let text = "```\n![img](https://example.com)\n```"
        let tokens = tokenizer.tokens(in: text)
        let imgs = tokens.filter { $0.kind == .image }
        XCTAssertEqual(imgs.count, 0, "Image inside code block should be suppressed")
    }

    // MARK: - Nested Blockquotes

    func testSingleBlockquoteNestingLevel() {
        let tokens = tokenizer.tokens(in: "> Quote")
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq.count, 1)
        XCTAssertEqual(bq[0].nestingLevel, 1)
    }

    func testDoubleBlockquoteNestingLevel() {
        let tokens = tokenizer.tokens(in: ">> Deep quote")
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq.count, 1)
        XCTAssertEqual(bq[0].nestingLevel, 2)
    }

    func testSpacedDoubleBlockquote() {
        // "> > " with spaces is also nesting level 2
        let tokens = tokenizer.tokens(in: "> > Spaced deep quote")
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq.count, 1)
        XCTAssertEqual(bq[0].nestingLevel, 2)
    }

    func testTripleBlockquoteNestingLevel() {
        let tokens = tokenizer.tokens(in: ">>> Triple")
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq.count, 1)
        XCTAssertEqual(bq[0].nestingLevel, 3)
    }

    func testMixedBlockquoteNestingLevels() {
        let text = "> Level 1\n>> Level 2\n> Level 1 again"
        let tokens = tokenizer.tokens(in: text)
        let bq = tokens.filter { $0.kind == .blockquote }.sorted { $0.range.location < $1.range.location }
        XCTAssertEqual(bq.count, 3)
        XCTAssertEqual(bq[0].nestingLevel, 1)
        XCTAssertEqual(bq[1].nestingLevel, 2)
        XCTAssertEqual(bq[2].nestingLevel, 1)
    }

    func testBlockquotePrefixLengthSingleLevel() {
        // "> " prefix is 2 chars
        let tokens = tokenizer.tokens(in: "> Text")
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq.count, 1)
        XCTAssertGreaterThan(bq[0].prefixLength, 0)
    }

    func testBlockquoteNestingLevelDoesNotProduceLinkOrBold() {
        let text = ">> **bold inside nested quote**"
        let tokens = tokenizer.tokens(in: text)
        let bq = tokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(bq[0].nestingLevel, 2, "Should detect nesting level 2")
        let bold = tokens.filter { $0.kind == .bold }
        XCTAssertEqual(bold.count, 1, "Bold inside nested blockquote should still be tokenized")
    }

    // MARK: - GFM Tables

    private let basicTable = """
        | Header A | Header B |
        |----------|----------|
        | Cell 1   | Cell 2   |
        | Cell 3   | Cell 4   |
        """

    func testTableHeaderDetected() {
        let tokens = tokenizer.tokens(in: basicTable)
        let headers = tokens.filter { $0.kind == .tableHeader }
        XCTAssertEqual(headers.count, 1, "Should detect exactly one header row")
    }

    func testTableSeparatorDetected() {
        let tokens = tokenizer.tokens(in: basicTable)
        let seps = tokens.filter { $0.kind == .tableSeparator }
        XCTAssertEqual(seps.count, 1, "Should detect exactly one separator row")
    }

    func testTableRowsDetected() {
        let tokens = tokenizer.tokens(in: basicTable)
        let rows = tokens.filter { $0.kind == .tableRow }
        XCTAssertEqual(rows.count, 2, "Should detect two data rows")
    }

    func testTableWithAlignmentColons() {
        let text = """
            | Left | Center | Right |
            |:-----|:------:|------:|
            | a    | b      | c     |
            """
        let tokens = tokenizer.tokens(in: text)
        XCTAssertEqual(tokens.filter { $0.kind == .tableHeader }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .tableSeparator }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .tableRow }.count, 1)
    }

    func testTableNotDetectedWithoutSeparator() {
        // Pipe-containing lines without a separator row are not a table
        let text = "| A | B |\n| C | D |"
        let tokens = tokenizer.tokens(in: text)
        XCTAssertEqual(tokens.filter { $0.kind == .tableHeader }.count, 0)
        XCTAssertEqual(tokens.filter { $0.kind == .tableSeparator }.count, 0)
        XCTAssertEqual(tokens.filter { $0.kind == .tableRow }.count, 0)
    }

    func testTableNotDetectedInsideCodeBlock() {
        let text = "```\n| A | B |\n|---|---|\n| C | D |\n```"
        let tokens = tokenizer.tokens(in: text)
        XCTAssertEqual(tokens.filter { $0.kind == .tableHeader }.count, 0)
        XCTAssertEqual(tokens.filter { $0.kind == .tableSeparator }.count, 0)
    }

    func testTableRangesAreValid() {
        let tokens = tokenizer.tokens(in: basicTable)
        let tableTokens = tokens.filter {
            $0.kind == .tableHeader || $0.kind == .tableSeparator || $0.kind == .tableRow
        }
        let nsText = basicTable as NSString
        for token in tableTokens {
            XCTAssertNotEqual(token.range.location, NSNotFound)
            XCTAssertGreaterThan(token.range.length, 0)
            XCTAssertLessThanOrEqual(token.range.location + token.range.length, nsText.length)
        }
    }

    func testTableHeaderRangeCoversFullLine() {
        // The header token must contain "|" to confirm it covers the header row
        let tokens = tokenizer.tokens(in: basicTable)
        let header = tokens.filter { $0.kind == .tableHeader }.first
        XCTAssertNotNil(header)
        if let h = header {
            let matched = (basicTable as NSString).substring(with: h.range)
            XCTAssertTrue(matched.contains("|"), "Header range must cover a pipe-delimited line")
        }
    }

    func testInlineTokensInsideTableCells() {
        // Bold and inline code inside table cells should still be tokenized
        let text = "| **Bold** | `code` |\n|-----------|--------|\n| normal    | text   |"
        let tokens = tokenizer.tokens(in: text)
        XCTAssertEqual(tokens.filter { $0.kind == .tableHeader }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .bold }.count, 1,
                       "Bold inside table header cell should still be detected")
        XCTAssertEqual(tokens.filter { $0.kind == .codeInline }.count, 1,
                       "Inline code inside table header cell should still be detected")
    }

    // MARK: - GFM Compliance: Spaced Thematic Breaks

    func testSpacedThematicBreakDashes() {
        let tokens = tokenizer.tokens(in: "- - -")
        XCTAssertEqual(tokens.filter { $0.kind == .horizontalRule }.count, 1)
    }

    func testSpacedThematicBreakAsterisks() {
        let tokens = tokenizer.tokens(in: "* * *")
        XCTAssertEqual(tokens.filter { $0.kind == .horizontalRule }.count, 1)
    }

    func testSpacedThematicBreakUnderscores() {
        let tokens = tokenizer.tokens(in: "_ _ _")
        XCTAssertEqual(tokens.filter { $0.kind == .horizontalRule }.count, 1)
    }

    // MARK: - GFM Compliance: Closing # on Headings

    func testHeadingWithClosingHashes() {
        let tokens = tokenizer.tokens(in: "## Heading ##")
        let h2 = tokens.filter { $0.kind == .h2 }
        XCTAssertEqual(h2.count, 1, "Should detect H2 with closing hashes")
    }

    // MARK: - GFM Compliance: Multi-Backtick Code Spans

    func testDoubleBacktickCodeSpan() {
        let text = "Use ``code with `backtick` inside`` here"
        let tokens = tokenizer.tokens(in: text)
        let code = tokens.filter { $0.kind == .codeInline }
        XCTAssertEqual(code.count, 1, "Should detect one double-backtick code span")
    }

    func testSingleBacktickStillWorks() {
        let tokens = tokenizer.tokens(in: "Use `simple` code")
        let code = tokens.filter { $0.kind == .codeInline }
        XCTAssertEqual(code.count, 1)
    }

    // MARK: - GFM Compliance: ) Ordered List Delimiter

    func testOrderedListParenDelimiter() {
        let tokens = tokenizer.tokens(in: "1) First item")
        let lists = tokens.filter { $0.kind == .list }
        XCTAssertEqual(lists.count, 1, "Should detect 1) as an ordered list")
    }

    func testOrderedListDotAndParenBothWork() {
        let text = "1. Dot item\n2) Paren item"
        let tokens = tokenizer.tokens(in: text)
        let lists = tokens.filter { $0.kind == .list }
        XCTAssertEqual(lists.count, 2)
    }

    // MARK: - GFM Compliance: Angle-Bracket Autolinks

    func testAngleBracketURLAutolink() {
        let tokens = tokenizer.tokens(in: "Visit <https://example.com> now")
        let autoLinks = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(autoLinks.count, 1)
    }

    func testAngleBracketEmailAutolink() {
        let tokens = tokenizer.tokens(in: "Email <user@example.com> for info")
        let autoLinks = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(autoLinks.count, 1)
    }

    // MARK: - GFM Compliance: www. Bare URLs

    func testWwwBareUrlAutolink() {
        let tokens = tokenizer.tokens(in: "Visit www.example.com for info")
        let autoLinks = tokens.filter { $0.kind == .autoLink }
        XCTAssertEqual(autoLinks.count, 1, "Should detect www. URL as autolink")
    }

    // MARK: - Performance

    func testPerformanceOn50KBDocument() {
        // Generate ~50 KB of mixed Markdown
        var lines: [String] = []
        for i in 0..<500 {
            lines.append("## Section \(i)")
            lines.append("")
            lines.append("Paragraph with **bold** and *italic* text and a [link](https://example.com).")
            lines.append("")
            lines.append("- List item one")
            lines.append("- List item two")
            lines.append("")
            lines.append("> A blockquote with `inline code`.")
            lines.append("")
        }
        let text = lines.joined(separator: "\n")
        XCTAssertGreaterThan(text.count, 40_000, "Test document should be ~50 KB")

        measure {
            _ = tokenizer.tokens(in: text)
        }
    }

    // MARK: - Frontmatter

    func testYAMLFrontmatterDetected() {
        let doc = "---\ntitle: Test\ntags: [a, b]\n---\n\n# Body"
        let tokens = tokenizer.tokens(in: doc)
        let fm = tokens.filter { $0.kind == .frontmatter }
        XCTAssertEqual(fm.count, 1)
        // Token spans opening delimiter through closing delimiter
        let text = (doc as NSString).substring(with: fm[0].range)
        XCTAssertTrue(text.hasPrefix("---\n"))
        XCTAssertTrue(text.hasSuffix("---"))
    }

    func testTOMLFrontmatterDetected() {
        let tokens = tokenizer.tokens(in: "+++\ntitle = \"Test\"\n+++\n\nBody")
        XCTAssertEqual(tokens.filter { $0.kind == .frontmatter }.count, 1)
    }

    func testFrontmatterSuppressesInnerTokens() {
        // The delimiters must not tokenize as horizontal rules, YAML list
        // items must not become Markdown lists, and URLs must not autolink.
        let doc = "---\ntitle: Test\nitems:\n- one\n- two\nurl: https://example.com\n---\n\nBody"
        let tokens = tokenizer.tokens(in: doc)
        XCTAssertTrue(tokens.filter { $0.kind == .horizontalRule }.isEmpty,
                      "Delimiters must not match as horizontal rules")
        XCTAssertTrue(tokens.filter { $0.kind == .list }.isEmpty,
                      "YAML sequence items must not match as Markdown lists")
        XCTAssertTrue(tokens.filter { $0.kind == .autoLink }.isEmpty,
                      "URLs in metadata must not autolink")
    }

    func testUnclosedFrontmatterIgnored() {
        let tokens = tokenizer.tokens(in: "---\ntitle: Test\n\n# Body with no closing delimiter")
        XCTAssertTrue(tokens.filter { $0.kind == .frontmatter }.isEmpty,
                      "Unclosed frontmatter is regular content")
        XCTAssertFalse(tokens.filter { $0.kind == .horizontalRule }.isEmpty,
                       "Bare --- reverts to a thematic break")
    }

    func testDelimiterNotAtDocumentStartIsNotFrontmatter() {
        let tokens = tokenizer.tokens(in: "# Title\n\n---\nkey: value\n---")
        XCTAssertTrue(tokens.filter { $0.kind == .frontmatter }.isEmpty,
                      "Frontmatter must open on the first line of the document")
    }

    func testFrontmatterAfterBlankFirstLineNotDetected() {
        let tokens = tokenizer.tokens(in: "\n---\nkey: value\n---\nBody")
        XCTAssertTrue(tokens.filter { $0.kind == .frontmatter }.isEmpty)
    }

    func testMismatchedDelimitersNotDetected() {
        let tokens = tokenizer.tokens(in: "---\ntitle: Test\n+++\nBody")
        XCTAssertTrue(tokens.filter { $0.kind == .frontmatter }.isEmpty,
                      "Closing delimiter must match the opening one")
    }

    // MARK: - Task markers end on their line

    /// The ranges of the `kind` tokens in `text`.
    private func ranges(_ kind: TokenKind, in text: String) -> [NSRange] {
        tokenizer.tokens(in: text).filter { $0.kind == kind }.map(\.range)
    }

    private func range(of substring: String, in text: String) -> NSRange {
        (text as NSString).range(of: substring)
    }

    func testBareTaskMarkerStopsAtItsLineBreak() {
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ]\nnext"), [NSRange(location: 0, length: 5)])
        XCTAssertEqual(ranges(.taskChecked, in: "- [x]\n  next"), [NSRange(location: 0, length: 5)])
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ]  \nnext"), [NSRange(location: 0, length: 7)])
    }

    func testBareTaskMarkerDoesNotHideANestedTask() {
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ]\n  - [ ] b"),
                       [NSRange(location: 0, length: 5), NSRange(location: 6, length: 8)])
    }

    func testBareTaskMarkerAtEndOfTextIsATask() {
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ]"), [NSRange(location: 0, length: 5)])
        XCTAssertEqual(ranges(.taskChecked, in: "Intro\n\n- [x]"), [NSRange(location: 7, length: 5)])
        XCTAssertEqual(ranges(.list, in: "- [ ]"), [])
    }

    func testTaskMarkerFollowedByTextKeepsItsSpacing() {
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ] text"), [NSRange(location: 0, length: 6)])
        XCTAssertEqual(ranges(.taskUnchecked, in: "- [ ]\tx"), [NSRange(location: 0, length: 6)])
        XCTAssertEqual(ranges(.taskChecked, in: "* [X]  two"), [NSRange(location: 0, length: 7)])
        XCTAssertEqual(ranges(.list, in: "- [ ]x"), [NSRange(location: 0, length: 2)], "No space after the box: a plain item")
    }

    // MARK: - Rejected matches consume no text

    func testLinkStartingInIndentedCodeDoesNotHideTheNextLinesLink() {
        // `[x` opens a link match inside the code that runs to `[l](u)`'s close.
        let text = "    [x\n[l](u)"
        XCTAssertEqual(ranges(.link, in: text), [range(of: "[l](u)", in: text)])
    }

    func testLinkRunningIntoAFencedBlockDoesNotHideALinkAfterIt() {
        for text in ["```\n[x\n```\n[l](u)", "[x\n```\ny\n```\n[l](u)", "```\n[a](b) [x\n```\n[l](u)"] {
            XCTAssertEqual(ranges(.link, in: text), [range(of: "[l](u)", in: text)], text.debugDescription)
        }
    }

    func testLinkStartingInFrontmatterDoesNotHideALinkAfterIt() {
        let text = "---\nk: [x\n---\n[l](u)"
        XCTAssertEqual(ranges(.link, in: text), [range(of: "[l](u)", in: text)])
    }

    func testEmphasisStartingInALiteralDoesNotHideEmphasisAfterIt() {
        let cases: [(String, TokenKind, String)] = [
            ("`**` and **real**", .bold, "**real**"),
            ("`*` and *real*", .italic, "*real*"),
            ("`~~` and ~~real~~", .strikethrough, "~~real~~"),
            ("`***` and ***real***", .boldItalic, "***real***"),
            ("<span title=\"**\"> **real**", .bold, "**real**"),
        ]
        for (text, kind, expected) in cases {
            XCTAssertEqual(ranges(kind, in: text), [range(of: expected, in: text)], text.debugDescription)
        }
    }

    func testCodeSpanStartingInInlineHTMLDoesNotHideACodeSpanAfterIt() {
        let text = "<b title=\"`\"> and `code`"
        XCTAssertEqual(ranges(.codeInline, in: text), [range(of: "`code`", in: text)])
    }

    func testAutolinkStartingInACodeSpanDoesNotHideAnAutolinkAfterIt() {
        let angle = "`<http://a`<http://b.com>"
        XCTAssertEqual(ranges(.autoLink, in: angle), [range(of: "<http://b.com>", in: angle)])
        // A bare URL after a code span is an autolink whatever the span holds.
        XCTAssertEqual(ranges(.autoLink, in: "`a`http://b.com"), [NSRange(location: 3, length: 12)])
        XCTAssertEqual(ranges(.autoLink, in: "`http://a`http://b.com"), [NSRange(location: 10, length: 12)])
    }

    func testHeadingStartingInAnHTMLBlockDoesNotHideAHeadingAfterIt() {
        let text = "<div>\n#\n\n# Real"
        XCTAssertEqual(ranges(.h1, in: text), [range(of: "# Real", in: text)])
    }

    func testFenceInsideAnHTMLBlockDoesNotHideACodeBlockAfterIt() {
        let text = "<div>\n```\n</div>\n\n```\ncode\n```"
        XCTAssertEqual(ranges(.codeBlock, in: text), [range(of: "```\ncode\n```", in: text)])
    }

    func testRejectedMatchesStillCountAsLineCrossings() {
        var lineCrossings: [NSRange] = []
        _ = tokenizer.tokens(in: "    [x\n[l](u)", lineCrossings: &lineCrossings)
        XCTAssertEqual(lineCrossings, [NSRange(location: 4, length: 9)], "The rejected `[x\\n[l](u)` match")
    }

    // MARK: - Inline syntax closing inside a literal

    /// Code spans and HTML tags bind tighter than emphasis (CommonMark): a
    /// match running into one from before it is no emphasis, and the literal
    /// keeps its characters.
    func testEmphasisClosingInsideALiteralIsNotEmphasis() {
        let cases: [(String, TokenKind)] = [
            ("a*b `c*d` e", .italic), ("a _b `c_ d` e", .italic), ("a**b `c**d` e", .bold), ("a***b `c***d` e", .boldItalic),
            ("a~~b `c~~d` e", .strikethrough), ("*a <span title=\"*\">b</span>", .italic),
        ]
        for (text, kind) in cases {
            XCTAssertEqual(ranges(kind, in: text), [], text.debugDescription)
        }
        XCTAssertEqual(ranges(.codeInline, in: "a*b `c*d` e"), [NSRange(location: 4, length: 5)])
        // Emphasis around a whole literal still is emphasis.
        XCTAssertEqual(ranges(.italic, in: "*a `b` c*"), [NSRange(location: 0, length: 9)])
        XCTAssertEqual(ranges(.bold, in: "**a `*` c**"), [NSRange(location: 0, length: 11)])
        XCTAssertEqual(ranges(.italic, in: "*a <b>x</b>*"), [NSRange(location: 0, length: 12)])
    }

    /// Code spans and HTML tags bind tighter than link brackets too: `[not a
    /// `link](/foo`)` is a code span (CommonMark example 342), and a rejected
    /// link hides nothing inside it.
    func testLinkClosingInsideALiteralIsNotALink() {
        let example = "[not a `link](/foo`)"
        XCTAssertEqual(ranges(.link, in: example), [])
        XCTAssertEqual(ranges(.codeInline, in: example), [range(of: "`link](/foo`", in: example)])
        XCTAssertEqual(ranges(.link, in: "[a](u `x) y`"), [], "`u `x` is no destination; the span runs on")
        XCTAssertEqual(ranges(.link, in: "[a <b title=\"](u)\">"), [])
        let hiding = "[see https://e.com `x](u)` y"
        XCTAssertEqual(ranges(.autoLink, in: hiding), [range(of: "https://e.com", in: hiding)])
        // A link around a whole code span still is a link.
        XCTAssertEqual(ranges(.link, in: "[`code` link](u)"), [NSRange(location: 0, length: 16)])
    }

    func testAutolinkRunningIntoACodeSpanIsNotAnAutolink() {
        XCTAssertEqual(ranges(.autoLink, in: "see https://e.com/`a b` now"), [])
        XCTAssertEqual(ranges(.autoLink, in: "see www.e.com/`a b` now"), [])
    }

    /// A code span the pattern finds where the parse sees an escaped
    /// backtick, ending inside the parse's code span, gives way to it.
    func testCodeSpanEndingInsideTheParsesCodeSpanGivesWayToIt() {
        let text = "\\`a` b`"
        XCTAssertEqual(ranges(.codeInline, in: text), [range(of: "` b`", in: text)])
    }
}
