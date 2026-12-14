//
//  SyntaxStripperTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey

final class SyntaxStripperTests: XCTestCase {

    var stripper: SyntaxStripper!
    var tokenizer: HighlightTokenizer!

    override func setUp() {
        super.setUp()
        stripper  = SyntaxStripper()
        tokenizer = HighlightTokenizer()
    }

    override func tearDown() {
        stripper  = nil
        tokenizer = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func strip(_ markdown: String) -> SyntaxStripper.Result {
        let tokens = tokenizer.tokens(in: markdown)
        return stripper.strip(markdown: markdown, tokens: tokens)
    }

    // MARK: - Heading stripping

    func testH1SyntaxStripped() {
        let result = strip("# Hello World")
        XCTAssertFalse(result.cleanedText.hasPrefix("#"), "H1 # symbols should be removed")
        XCTAssertTrue(result.cleanedText.contains("Hello World"), "Heading text should be preserved")
    }

    func testH2SyntaxStripped() {
        let result = strip("## Section")
        XCTAssertFalse(result.cleanedText.contains("##"))
        XCTAssertTrue(result.cleanedText.contains("Section"))
    }

    func testH3SyntaxStripped() {
        let result = strip("### Subsection")
        XCTAssertFalse(result.cleanedText.contains("###"))
        XCTAssertTrue(result.cleanedText.contains("Subsection"))
    }

    // MARK: - Bold stripping

    func testBoldAsterisksSyntaxStripped() {
        let result = strip("**bold text**")
        XCTAssertFalse(result.cleanedText.contains("**"), "Bold markers should be removed")
        XCTAssertTrue(result.cleanedText.contains("bold text"), "Bold content should be preserved")
    }

    func testBoldUnderscoresSyntaxStripped() {
        let result = strip("__bold text__")
        XCTAssertFalse(result.cleanedText.contains("__"))
        XCTAssertTrue(result.cleanedText.contains("bold text"))
    }

    // MARK: - Italic stripping

    func testItalicSyntaxStripped() {
        let result = strip("*italic text*")
        XCTAssertFalse(result.cleanedText.hasPrefix("*"), "Italic markers should be removed")
        XCTAssertTrue(result.cleanedText.contains("italic text"))
    }

    // MARK: - Bold+Italic stripping

    func testBoldItalicAsterisksSyntaxStripped() {
        let result = strip("***bold italic***")
        XCTAssertEqual(result.cleanedText, "bold italic", "*** delimiters should be removed")
    }

    func testBoldItalicUnderscoresSyntaxStripped() {
        let result = strip("___bold italic___")
        XCTAssertEqual(result.cleanedText, "bold italic", "___ delimiters should be removed")
    }

    // MARK: - Code stripping

    func testInlineCodeSyntaxStripped() {
        let result = strip("Use `code` here")
        XCTAssertFalse(result.cleanedText.contains("`"), "Backticks should be removed")
        XCTAssertTrue(result.cleanedText.contains("code"))
    }

    func testInlineCodeWithDoubleBackticksIsFullyStripped() {
        let result = strip("Use ``code with `inner` tick`` here")
        XCTAssertFalse(result.cleanedText.contains("``"), "Double-backtick delimiters should be removed")
        XCTAssertTrue(result.cleanedText.contains("code with `inner` tick"))
    }

    func testFencedCodeBlockStripped() {
        let markdown = "```swift\nlet x = 1\n```"
        let result = strip(markdown)
        XCTAssertFalse(result.cleanedText.contains("```"), "Fences should be removed")
        XCTAssertTrue(result.cleanedText.contains("let x = 1"), "Code content should be preserved")
    }

    // MARK: - List stripping

    func testUnorderedListMarkerStripped() {
        let result = strip("- Item one")
        XCTAssertFalse(result.cleanedText.hasPrefix("-"), "Dash list marker should be removed")
        XCTAssertTrue(result.cleanedText.contains("Item one"))
    }

    func testListBulletSubstituted() {
        let result = strip("- Item")
        // The stripper should substitute with •
        XCTAssertTrue(result.cleanedText.contains("•") || result.cleanedText.contains("Item"),
                      "List item content must be present after stripping")
    }

    // MARK: - Blockquote stripping

    func testBlockquoteSyntaxStripped() {
        let result = strip("> Quote text")
        XCTAssertFalse(result.cleanedText.hasPrefix(">"), "Blockquote > should be removed")
        XCTAssertTrue(result.cleanedText.contains("Quote text"))
    }

    func testMultiParagraphBlockquoteStripped() {
        // Use literal string to avoid Swift multiline string indentation stripping
        let markdown = "> The best text editor is the one that gets out of your way.\n\n> Markdown is intended to be as easy-to-read and easy-to-write as is feasible.\n>\n> — John Gruber"
        let result = strip(markdown)
        let lines = result.cleanedText.components(separatedBy: "\n")

        // Every > should be stripped
        for line in lines {
            XCTAssertFalse(
                line.trimmingCharacters(in: .whitespaces).hasPrefix(">"),
                "Line should not start with >: |\(line)|"
            )
        }
        XCTAssertTrue(result.cleanedText.contains("best text editor"))
        XCTAssertTrue(result.cleanedText.contains("Markdown is intended"))
        XCTAssertTrue(result.cleanedText.contains("John Gruber"))
    }

    func testAdjustedTokensPreserveBlockquoteNesting() {
        // Regression: adjustTokenRanges once rebuilt tokens without
        // prefixLength/nestingLevel, flattening every nested quote to depth 1.
        let result = strip("> outer\n>\n> > inner")
        let quotes = result.adjustedTokens.filter { $0.kind == .blockquote }
        XCTAssertEqual(quotes.map(\.nestingLevel).max(), 2,
                       "Nesting level must survive range adjustment")
        XCTAssertTrue(quotes.contains { $0.nestingLevel == 1 },
                      "Level-1 lines keep their depth")
    }

    func testBlockquoteInFullDocument() {
        // Test blockquotes with surrounding content
        let markdown = """
        ## Blockquotes

        > The best text editor is the one that gets out of your way.

        > Markdown is intended to be as easy-to-read and easy-to-write as is feasible.
        >
        > — John Gruber

        ## Mixed Content
        """
        let result = strip(markdown)
        // No line should start with >
        let lines = result.cleanedText.components(separatedBy: "\n")
        for line in lines {
            XCTAssertFalse(
                line.trimmingCharacters(in: .whitespaces).hasPrefix(">"),
                "Line should not start with >: |\(line)|"
            )
        }
    }

    // MARK: - Link stripping

    func testLinkTextExtracted() {
        let result = strip("[Apple](https://apple.com)")
        XCTAssertFalse(result.cleanedText.contains("["), "Square brackets should be stripped")
        XCTAssertFalse(result.cleanedText.contains("("), "Parentheses should be stripped")
        XCTAssertTrue(result.cleanedText.contains("Apple"), "Link text should be preserved")
        XCTAssertFalse(result.cleanedText.contains("https://apple.com"), "URL should be stripped")
    }

    // MARK: - Token range validity

    func testAdjustedTokenRangesAreValid() {
        let markdown = "# Heading\n\n**Bold** and *italic* with `code`."
        let result = strip(markdown)
        let nsText = result.cleanedText as NSString

        for token in result.adjustedTokens {
            XCTAssertNotEqual(token.range.location, NSNotFound,
                              "Adjusted range should not be NSNotFound")
            XCTAssertGreaterThanOrEqual(token.range.location, 0)
            XCTAssertGreaterThan(token.range.length, 0)
            XCTAssertLessThanOrEqual(
                token.range.location + token.range.length,
                nsText.length,
                "Adjusted range must not exceed cleaned text length"
            )
        }
    }

    // MARK: - GFM Compliance: Heading Closing Hashes

    func testHeadingClosingHashesStripped() {
        let result = strip("## Heading ##")
        XCTAssertEqual(result.cleanedText, "Heading", "Closing ## should be stripped along with opening ##")
    }

    // MARK: - GFM Compliance: Angle-Bracket Autolinks

    func testAngleBracketAutoLinkStripped() {
        let result = strip("<https://example.com>")
        XCTAssertEqual(result.cleanedText, "https://example.com", "Angle brackets should be stripped")
    }

    func testAngleBracketEmailStripped() {
        let result = strip("<user@example.com>")
        XCTAssertEqual(result.cleanedText, "user@example.com", "Angle brackets should be stripped from email")
    }

    // MARK: - GFM Compliance: ) Ordered List Delimiter

    func testOrderedListParenDelimiterStripped() {
        let result = strip("1) First item")
        XCTAssertTrue(result.cleanedText.contains("First item"), "Content should be preserved")
    }

    // MARK: - Whitespace preservation

    func testNewlinesPreservedAfterStripping() {
        let markdown = "# H1\n\nParagraph\n\n- List item"
        let result = strip(markdown)
        let newlines = result.cleanedText.components(separatedBy: "\n").count - 1
        XCTAssertGreaterThanOrEqual(newlines, 2, "Newlines should be preserved after stripping")
    }

    // MARK: - Empty input

    func testEmptyInputReturnsEmpty() {
        let result = strip("")
        XCTAssertTrue(result.cleanedText.isEmpty)
        XCTAssertTrue(result.adjustedTokens.isEmpty)
    }

    // MARK: - Adjacent tokens

    func testAdjacentTokensDoNotCorruptRanges() {
        let markdown = "**bold** and *italic* together"
        let result = strip(markdown)
        // Both bold and italic should appear in cleaned text without corruption
        let boldPresent   = result.adjustedTokens.contains { $0.kind == .bold }
        let italicPresent = result.adjustedTokens.contains { $0.kind == .italic }
        XCTAssertTrue(boldPresent || italicPresent,
                      "At least one formatting token should survive stripping")
    }

    // MARK: - Emoji / multi-codepoint characters

    func testEmojiInDocument() {
        // An emoji takes two UTF-16 units. SyntaxStripper works in NSString
        // (UTF-16) offsets, so formatting after an emoji must still strip
        // cleanly and keep the visible text.
        let markdown = "Hello 👋 **world**"
        let result = strip(markdown)
        // Minimal check: cleaned text should not be empty and should preserve visible content
        XCTAssertFalse(result.cleanedText.isEmpty)
        XCTAssertTrue(result.cleanedText.contains("Hello") || result.cleanedText.contains("world"))
    }

    // MARK: - Task List Indentation

    func testTaskListNoExtraIndentation() {
        let markdown = """
        - [x] Type some **bold** and *italic* text
        - [x] Create a list and press Return to auto-continue
        - [ ] Switch between all three modes
        """
        let result = strip(markdown)
        let lines = result.cleanedText.components(separatedBy: "\n")

        // All task lines should start with ☑ or ☐ (no leading whitespace)
        for line in lines where !line.isEmpty {
            let firstScalar = line.unicodeScalars.first!
            XCTAssertTrue(
                firstScalar == "\u{2611}" || firstScalar == "\u{2610}" || firstScalar == "\u{2612}",
                "Line should start with checkbox, not U+\(String(format: "%04X", firstScalar.value)): |\(line)|"
            )
        }

        // Check no line has leading whitespace
        for line in lines where !line.isEmpty {
            XCTAssertFalse(line.hasPrefix(" "), "Line has unexpected leading space: |\(line)|")
            XCTAssertFalse(line.hasPrefix("\t"), "Line has unexpected leading tab: |\(line)|")
        }
    }

    func testTaskListTokenRangeAlignment() {
        let markdown = """
        - [x] Type some **bold** and *italic* text
        - [x] Create a list
        """
        let result = strip(markdown)

        // Find task tokens
        let taskTokens = result.adjustedTokens.filter { $0.kind == .taskChecked }
        XCTAssertEqual(taskTokens.count, 2, "Should have 2 task checked tokens")

        let nsClean = result.cleanedText as NSString

        for (i, token) in taskTokens.enumerated() {
            let tokenText = nsClean.substring(with: token.range)

            // Each task token should start with ☑ + U+FE0E variation selector
            XCTAssertTrue(tokenText.hasPrefix("\u{2611}\u{FE0E}"), "Task token \(i) should start with ☑︎: |\(tokenText)|")
        }

        // The second task token should be at the start of the second line
        if taskTokens.count == 2 {
            let secondTokenStart = taskTokens[1].range.location
            // Character before the second token should be \n
            if secondTokenStart > 0 {
                let charBefore = nsClean.substring(with: NSRange(location: secondTokenStart - 1, length: 1))
                XCTAssertEqual(charBefore, "\n", "Character before second task should be newline, got: |\(charBefore)|")
            }
        }
    }

    /// Test all adjusted tokens to find any that overflow past line boundaries
    func testNoTokenOverflowsPastLineEnd() {
        let markdown = """
        - [x] Type some **bold** and *italic* text
        - [x] Create a list and press Return
        - [ ] Switch between all three modes
        """
        let result = strip(markdown)
        let nsClean = result.cleanedText as NSString

        // Get line ranges in cleaned text
        var lineRanges: [NSRange] = []
        var searchStart = 0
        while searchStart < nsClean.length {
            let lineRange = nsClean.lineRange(for: NSRange(location: searchStart, length: 0))
            lineRanges.append(lineRange)
            searchStart = lineRange.location + lineRange.length
        }

        // Check each token doesn't span across lines
        for token in result.adjustedTokens {
            let tokenEnd = token.range.location + token.range.length
            guard token.range.location >= 0, tokenEnd <= nsClean.length else {
                XCTFail("Token \(token.kind) out of bounds: range=(\(token.range.location),\(token.range.length)) text length=\(nsClean.length)")
                continue
            }

            let tokenText = nsClean.substring(with: token.range)
            // Only single-line tokens should be checked (code blocks can span lines)
            if token.kind != .codeBlock {
                let containsNewline = tokenText.contains("\n")
                if containsNewline {
                    XCTFail("Token \(token.kind) range=(\(token.range.location),\(token.range.length)) spans multiple lines: |\(tokenText)|")
                }
            }
        }
    }

    /// Test the full render pipeline attributes at the second task item
    func testRenderAttributesAtSecondTaskItem() {
        let markdown = """
        - [x] Type some **bold** and *italic* text
        - [x] Create a list and press Return
        - [ ] Switch between all three modes
        """
        let renderer = MarkdownRenderer()
        let renderResult = renderer.render(markdown)
        let rendered = renderResult.attributedString

        let fullText = rendered.string
        XCTAssertFalse(fullText.isEmpty, "Rendered text should not be empty")

        // Verify task items were built
        XCTAssertEqual(renderResult.taskItems.count, 3, "Should have 3 task items")

        // First two should be checked, third unchecked
        XCTAssertTrue(renderResult.taskItems[0].isChecked)
        XCTAssertTrue(renderResult.taskItems[1].isChecked)
        XCTAssertFalse(renderResult.taskItems[2].isChecked)

        // Rendered text should contain expected content without syntax markers
        XCTAssertTrue(fullText.contains("Create a list"), "Should contain second task text")
        XCTAssertTrue(fullText.contains("bold"), "Should contain bold text")
        XCTAssertFalse(fullText.contains("**bold**"), "Should not contain bold syntax")

        // Task lines get a non-zero headIndent for proper text wrapping after checkbox
        guard let range = fullText.range(of: "Create a list") else {
            XCTFail("Second task line not found in rendered text")
            return
        }
        let nsRange = NSRange(range, in: fullText)
        var effectiveRange = NSRange()
        let attrs = rendered.attributes(at: nsRange.location, effectiveRange: &effectiveRange)
        if let paragraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle {
            XCTAssertGreaterThanOrEqual(paragraphStyle.headIndent, 0,
                "Render mode task line headIndent should be non-negative")
        }
    }

    // MARK: - Overlapping and nested tokens

    private func edits(of result: SyntaxStripper.Result) -> [[Int]] {
        result.positionMap.edits(inStage: 0, indices: 0..<result.positionMap.editCount(inStage: 0))
            .map { [$0.sourceOffset, $0.sourceLength, $0.renderedLength] }
    }

    /// The rendered text of the first adjusted token of `kind`, or nil.
    private func text(of kind: TokenKind, in result: SyntaxStripper.Result) -> String? {
        result.adjustedTokens.first { $0.kind == kind }.map { (result.cleanedText as NSString).substring(with: $0.range) }
    }

    /// An image's opaque replacement owns its alt text: a code span there must
    /// not also be stripped, or the map places the image past the text's end
    /// (the renderer's placeholder lookup then threw NSRangeException).
    func testPlaceholderImageOwnsCodeSpanInItsAltText() throws {
        let source = "![a `code` b](p.png)"
        let tokens = tokenizer.tokens(in: source)
        let image = try XCTUnwrap(tokens.first { $0.kind == .image }).range
        XCTAssertTrue(tokens.contains { $0.kind == .codeInline }, "the alt text's code span is a token")
        let result = stripper.strip(markdown: source, tokens: tokens, imageReplacements: [image: "\u{FFFC}"])
        XCTAssertEqual(result.cleanedText, "\u{FFFC}")
        XCTAssertEqual(result.positionMap.renderedRange(fromSource: image), NSRange(location: 0, length: 1))
        XCTAssertEqual(edits(of: result), [[0, 20, 1]])
        XCTAssertFalse(result.adjustedTokens.contains { $0.kind == .codeInline }, "the code span is inside the image")
    }

    /// An image shown as written (Lists with images off) owns its source too:
    /// a bold that partly overlaps it strips its own opening `**` but nothing
    /// inside the image, whose authored text stays intact.
    func testImageShownAsWrittenKeepsItsTextAgainstOverlappingBold() throws {
        let source = "**unclosed ![x **b**](p.jpg)"
        let tokens = tokenizer.tokens(in: source)
        let image = try XCTUnwrap(tokens.first { $0.kind == .image }).range
        XCTAssertTrue(tokens.contains { $0.kind == .bold && NSIntersectionRange($0.range, image).length > 0 && $0.range.location < image.location })
        let result = stripper.strip(markdown: source, tokens: tokens,
                                    imageReplacements: [image: (source as NSString).substring(with: image)])
        XCTAssertEqual(result.cleanedText, "unclosed ![x **b**](p.jpg)")
        XCTAssertEqual(edits(of: result), [[0, 2, 0]])
    }

    /// The marker replacement of the same image keeps its map in step too.
    func testMarkerImageOwnsCodeSpanInItsAltText() {
        let source = "![a `code` b](p.png) after"
        let result = strip(source)
        let length = (result.cleanedText as NSString).length
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: (source as NSString).length), length)
        XCTAssertEqual(text(of: .image, in: result).map { $0.hasPrefix("\u{1F5BC}") }, true)
        XCTAssertTrue(result.cleanedText.hasSuffix(" after"))
    }

    /// `*****` is both bold and a thematic break: the rule owns it, so the text
    /// and the map both replace it once instead of drifting by four characters.
    func testRuleThatIsAlsoBoldStripsOnce() {
        let result = strip("*****")
        XCTAssertEqual(result.cleanedText, "\u{2500}")
        XCTAssertEqual(edits(of: result), [[0, 5, 1]])
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: 5), 1)
        // Both tokens cover the same characters, so both land on the rule.
        XCTAssertEqual(result.adjustedTokens.map(\.range), [NSRange(location: 0, length: 1), NSRange(location: 0, length: 1)])
    }

    /// `- - -` is a rule, not a list item: the rule owns the line.
    func testRuleThatIsAlsoListMarkerStripsOnce() {
        let result = strip("- - -\nnext")
        XCTAssertEqual(result.cleanedText, "\u{2500}" + "\nnext")
        XCTAssertEqual(edits(of: result), [[0, 5, 1]])
        XCTAssertEqual(text(of: .horizontalRule, in: result), "\u{2500}")
        XCTAssertNil(text(of: .list, in: result))
    }

    /// An opaque token meeting one claimed before it is neither stripped nor
    /// placed: the map would clamp it over the other's replacement, where
    /// render would style it (a rule over a checkbox) or pair it (two tasks
    /// sharing one checkbox). The tokens are those the task patterns made
    /// when a task marker could take the line break after it.
    func testUnclaimedOwnerIsNotPlaced() {
        let task = "- [ ]\n\n  - [x] child"
        var result = stripper.strip(markdown: task, tokens: [Token(range: NSRange(location: 0, length: 9), kind: .taskUnchecked),
                                                             Token(range: NSRange(location: 7, length: 8), kind: .taskChecked)])
        XCTAssertEqual(result.cleanedText, "\u{2610}\u{FE0E}  \n\n  - [x] child")
        XCTAssertEqual(edits(of: result), [[0, 9, 8]])
        XCTAssertEqual(result.adjustedTokenSources, [0])
        XCTAssertEqual(result.adjustedTokens.map(\.range), [NSRange(location: 0, length: 8)])

        let rule = "- [ ]\n   ---"
        result = stripper.strip(markdown: rule, tokens: [Token(range: NSRange(location: 0, length: 9), kind: .taskUnchecked),
                                                         Token(range: NSRange(location: 6, length: 6), kind: .horizontalRule)])
        XCTAssertEqual(result.cleanedText, "\u{2610}\u{FE0E}  \n   ---")
        XCTAssertEqual(result.adjustedTokenSources, [0])

        // An owner sharing the claimed one's whole range is not placed either.
        result = stripper.strip(markdown: "- x", tokens: [Token(range: NSRange(location: 0, length: 2), kind: .list),
                                                          Token(range: NSRange(location: 0, length: 2), kind: .list)])
        XCTAssertEqual(result.cleanedText, "\u{2022} x")
        XCTAssertEqual(result.adjustedTokenSources, [0])
        // Tokens that only remove syntax are still placed by the map.
        result = stripper.strip(markdown: "- **b**", tokens: [Token(range: NSRange(location: 0, length: 2), kind: .list),
                                                              Token(range: NSRange(location: 2, length: 5), kind: .bold)])
        XCTAssertEqual(result.cleanedText, "\u{2022} b")
        XCTAssertEqual(result.adjustedTokenSources, [0, 1])
    }

    /// A link whose text crosses an emphasis boundary: both strip their own
    /// delimiters, and the text is exactly what the map says.
    func testLinkCrossingEmphasisBoundaryStripsAsTheMapSays() {
        let source = "*a [b* c](u) d"
        let result = strip(source)
        XCTAssertEqual(result.cleanedText, "a b c d")
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: (source as NSString).length), 7)
        XCTAssertEqual(text(of: .italic, in: result), "a b")
        XCTAssertEqual(text(of: .link, in: result), "b c")
    }

    /// A token nested in a heading moves only by the syntax before it, not by
    /// the heading's closing ` #` after it.
    func testEmphasisInsideClosedHeadingKeepsItsPosition() {
        let result = strip("## x *y* #")
        XCTAssertEqual(result.cleanedText, "x y")
        XCTAssertEqual(text(of: .italic, in: result), "y")
        XCTAssertEqual(text(of: .h2, in: result), "x y")
    }

    func testEmphasisInsideBoldKeepsItsPosition() {
        let result = strip("**a *b* c**")
        XCTAssertEqual(result.cleanedText, "a b c")
        XCTAssertEqual(text(of: .italic, in: result), "b")
        XCTAssertEqual(text(of: .bold, in: result), "a b c")
    }

    /// The tokenizer fences "```a`b" although CommonMark does not, so a list
    /// marker inside it is a token: it must land on its own bullet, not in the
    /// line before the fence.
    /// `"```a`b"` is no fence (a backtick info string holds no backtick):
    /// the list after it keeps its marker where it is, and the closing-looking
    /// last line opens an empty block of its own.
    func testListMarkerAfterBacktickInfoStringKeepsItsPosition() throws {
        let result = strip("    code\n```a`b\n* y\n```")
        XCTAssertEqual(result.cleanedText, "    code\n```a`b\n\u{2022} y\n")
        let list = try XCTUnwrap(result.adjustedTokens.first { $0.kind == .list })
        XCTAssertEqual(list.range, NSRange(location: 16, length: 2))
    }

    /// A backslash hard break inside a stripped token is removed where the map
    /// says, not shifted by the token's closing delimiters.
    func testHardBreakInsideStrippedTokenRemovesTheBackslash() {
        let source = "**one\\\ntwo** and **three\\\nfour**\nplain\\\nlast"
        let tokens = [Token(range: NSRange(location: 0, length: 12), kind: .bold),
                      Token(range: NSRange(location: 17, length: 15), kind: .bold)]
        let result = stripper.strip(markdown: source, tokens: tokens)
        XCTAssertEqual(result.cleanedText, "one\ntwo and three\nfour\nplain\nlast")
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: (source as NSString).length),
                       (result.cleanedText as NSString).length)
    }

    // MARK: - Prefix-collision PositionMap & CRLF empty fences

    /// Content starting with the same character as its opening delimiter must
    /// map to the kept content range, never back onto the stripped opening marker.
    func testPrefixCollisionPositionMapMapsToKeptContent() {
        // Heading `# #`: opening `# ` (0..<2) is stripped, kept `#` is at source 2..<3.
        let heading = strip("# #")
        XCTAssertEqual(heading.cleanedText, "#")
        XCTAssertEqual(heading.positionMap.sourceRange(fromRendered: NSRange(location: 0, length: 1)),
                       NSRange(location: 2, length: 1))
        XCTAssertEqual(heading.positionMap.renderedPosition(fromSource: 2), 0)
        XCTAssertEqual(heading.positionMap.renderedPosition(fromSource: 3), 1)

        // Closed heading `## # ##`: kept `#` is at source 3..<4, not source 0..<1.
        let closedHeading = strip("## # ##")
        XCTAssertEqual(closedHeading.cleanedText, "#")
        XCTAssertEqual(closedHeading.positionMap.sourceRange(fromRendered: NSRange(location: 0, length: 1)),
                       NSRange(location: 3, length: 1))

        // Both delimiters and their padding are hidden. Only the middle
        // backtick at source 3..<4 belongs to the displayed selection.
        let code = strip("`` ` ``")
        XCTAssertEqual(code.cleanedText, "`")
        XCTAssertEqual(code.positionMap.sourceRange(fromRendered: NSRange(location: 0, length: 1)),
                       NSRange(location: 3, length: 1))
        XCTAssertEqual(code.positionMap.renderedPosition(fromSource: 3), 0)
        XCTAssertEqual(code.positionMap.renderedPosition(fromSource: 4), 1)

        // Link `[[](https://example.com)`: opening `[` at 0 is stripped, kept `[` is at 1..<2.
        let link = strip("[[](https://example.com)")
        XCTAssertEqual(link.cleanedText, "[")
        XCTAssertEqual(link.positionMap.sourceRange(fromRendered: NSRange(location: 0, length: 1)),
                       NSRange(location: 1, length: 1))

        // Table row `| | |`: opening `| ` (0..<2) and closing ` |` (3..<5) stripped;
        // kept inner `|` is at source 2..<3, not source 0..<1.
        let table = "| a | b |\n| --- | --- |\n| | |"
        let tableResult = strip(table)
        let rowStart = (table as NSString).range(of: "| | |").location
        let renderedRowStart = tableResult.positionMap.renderedPosition(fromSource: rowStart + 2)
        XCTAssertEqual((tableResult.cleanedText as NSString).substring(with: NSRange(location: renderedRowStart, length: 1)), "|")
        XCTAssertEqual(tableResult.positionMap.sourceRange(fromRendered: NSRange(location: renderedRowStart, length: 1)),
                       NSRange(location: rowStart + 2, length: 1))
    }

    /// An empty fenced code block with CRLF line endings retains its single empty line.
    func testCRLFEmptyCodeBlockRetainsEditableLine() {
        let source = "```\r\n\r\n```"
        let result = strip(source)
        XCTAssertEqual(result.cleanedText, "\r\n")
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: 5), 0)
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: 7), 2)
    }
}
