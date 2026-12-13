//
//  ParsedSourceTests.swift
//  TorreyTests
//
//  One `MarkdownImageParser.ParsedSource` now serves the tokenizer and the
//  renderer. It must answer exactly as the per-call static functions do.
//

import XCTest
@testable import Torrey

final class ParsedSourceTests: XCTestCase {

    private let sources = [
        "", "plain", "![a](p.png)", "`![x](p.jpg)` and ![y](q.png)", "```\n![x](p.jpg)\n```\n![z](z.png)",
        "---\nphoto: ![x](p.jpg)\n---\n![b](b.png)", "> ![q](q.png)\n> two\n\n- ![l](l.png)\n  - `code`",
        // A backslash hard break makes the parser map positions through a second parse.
        "line\\\n![after](a.png) `x`\n<span>html</span>", "[ref]: https://r.e \"T\"\n![r][ref] text", "<div>\n![h](h.png)\n</div>",
        LargeMarkdownFixture.document(targetLength: 20_000)
    ]

    func testAnswersMatchStaticParsers() {
        for source in sources {
            let parsed = MarkdownImageParser.ParsedSource(source)
            for pass in 0..<2 {  // the second pass is served from the cache
                for inline in [true, false] {
                    XCTAssertEqual(parsed.literalRanges(includeInline: inline),
                                   MarkdownImageParser.literalRanges(in: source, includeInline: inline),
                                   "pass \(pass) inline \(inline) \(source.prefix(40).debugDescription)")
                }
                for frontmatter in [true, false] {
                    XCTAssertEqual(parsed.references(recognizesFrontmatter: frontmatter),
                                   MarkdownImageParser.references(in: source, recognizesFrontmatter: frontmatter),
                                   "pass \(pass) frontmatter \(frontmatter) \(source.prefix(40).debugDescription)")
                }
            }
        }
    }

    func testTokenizerGivesTheSameTokensWithASharedParse() {
        let tokenizer = HighlightTokenizer()
        for source in sources {
            for frontmatter in [true, false] {
                let own = tokenizer.tokens(in: source, recognizesFrontmatter: frontmatter)
                let shared = tokenizer.tokens(in: source, recognizesFrontmatter: frontmatter,
                                              parsed: MarkdownImageParser.ParsedSource(source))
                XCTAssertEqual(own.map { "\($0.range)\($0.kind)\($0.prefixLength)\($0.nestingLevel)" },
                               shared.map { "\($0.range)\($0.kind)\($0.prefixLength)\($0.nestingLevel)" })
            }
        }
    }

    /// One walk answers both literal queries alike, whichever is asked first:
    /// every code and HTML literal in document order, and the blocks among them.
    func testLiteralAnswersDoNotDependOnQueryOrder() {
        let source = "`a` text\n\n```\ncode\n```\n\n<div>\nb\n</div>\n\n- `c` <span>d</span>\n\n> ```\n> q\n> ```\n"
        let inlineFirst = MarkdownImageParser.ParsedSource(source)
        let all = inlineFirst.literalRanges(includeInline: true)
        let blocks = inlineFirst.literalRanges(includeInline: false)
        let blockFirst = MarkdownImageParser.ParsedSource(source)
        XCTAssertEqual(blockFirst.literalRanges(includeInline: false), blocks)
        XCTAssertEqual(blockFirst.literalRanges(includeInline: true), all)

        let ns = source as NSString
        XCTAssertEqual(all.map { ns.substring(with: $0) }, ["`a`", "```\ncode\n```", "<div>\nb\n</div>", "`c`", "<span>", "</span>", "```\n> q\n> ```"])
        XCTAssertEqual(blocks.map { ns.substring(with: $0) }, ["```\ncode\n```", "<div>\nb\n</div>", "```\n> q\n> ```"])
    }
}
