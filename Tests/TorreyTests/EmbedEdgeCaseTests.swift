//
//  EmbedEdgeCaseTests.swift
//  TorreyTests
//
//  Edge cases in the syntax and rendering layer: generated image markers are
//  one opaque replacement, Markdown punctuation inside an embed's literal
//  filename never changes its classification, an escaped bang before a
//  wikilink, and links whose destinations hold parentheses.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey
@testable import TorreySyntax

@MainActor
final class EmbedEdgeCaseTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // A generated image marker maps as one opaque unit, even when its text also appears in the source.
    func testGeneratedMarkerIsOneOpaqueReplacementEvenWhenItsTextIsInTheSource() throws {
        for (source, embeds) in [("![[🖼 cat|cat]]", true), ("Hi ![[🖼 cat|cat]] there", true),
                                 ("![x](<🖼 x>)", false), ("![x](<🖼 x>)", true), ("A ![x](<a 🖼 x b>) B", false)] {
            let renderer = MarkdownRenderer()
            renderer.recognizesFrontmatter = false
            renderer.recognizesObsidianEmbeds = embeds
            let ns = source as NSString
            let result = renderer.render(source)
            let token = try XCTUnwrap(MarkdownImageParser.references(in: source, recognizesObsidianEmbeds: embeds).first).sourceRange
            let marker = result.positionMap.renderedRange(fromSource: token)
            XCTAssertTrue((result.attributedString.string as NSString).substring(with: marker).hasPrefix("🖼 "), source)
            // Both edges of the marker map to the image's edges; nothing inside it maps into the filename.
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: marker.location), token.location, source)
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: NSMaxRange(marker), upstream: true), NSMaxRange(token), source)
            XCTAssertEqual(result.positionMap.sourceRange(fromRendered: marker), token, source)
            for offset in (token.location + 1)..<NSMaxRange(token) {
                XCTAssertEqual(result.positionMap.renderedPosition(fromSource: offset), marker.location, "\(source) @\(offset)")
            }
            XCTAssertGreaterThan(ns.length, 0)
        }
    }

    // Markdown punctuation inside an embed's literal filename never changes how the embed is classified.
    func testPunctuationInsideAnEmbedFilenameNeverChangesItsClassification() {
        for name in ["a*b*c.png", "a_b_c.png", "a**b**c.png", "a`b`c.png", "a~~b~~c.png", "a[b.png", "a(b).png", "a<b>c.png"] {
            let embed = "![[\(name)]]"
            for source in [embed, "Intro\n\n\(embed)\n\nOutro", "\(embed)\n*Caption*"] {
                let refs = MarkdownImageParser.references(in: source, recognizesObsidianEmbeds: true)
                XCTAssertEqual(refs.map(\.destination), [name], source)
                XCTAssertEqual(refs.map(\.isStandalone), [true], source)
                XCTAssertEqual(refs.map(\.isTopLevelImageLine), [true], source)
            }
            let paragraph = "Intro\n\n\(embed)\n\nOutro"
            XCTAssertEqual(MarkdownImageParser.photoBlocks(in: paragraph, recognizesObsidianEmbeds: true),
                           [(paragraph as NSString).range(of: embed)], name)
            // Syntax that surrounds or straddles the embed still counts.
            XCTAssertEqual(MarkdownImageParser.references(in: "*\(embed)*", recognizesObsidianEmbeds: true).map(\.isStandalone), [false], name)
            XCTAssertTrue(MarkdownImageParser.references(in: "`\(embed)`", recognizesObsidianEmbeds: true).isEmpty, name)
        }
    }

    // An escaped bang before `[[...]]` still yields a wikilink, whatever the embed setting.
    func testEscapedBangBeforeWikiLinkIsAWikiLinkWithEitherEmbedSetting() {
        for embeds in [false, true] {
            let tokenizer = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: embeds)
            let tokens = tokenizer.tokens(in: "\\![[Page]]")
            XCTAssertEqual(tokens.filter { $0.kind == .wikiLink }.map(\.range), [NSRange(location: 2, length: 8)], "embeds=\(embeds)")
            XCTAssertTrue(tokens.filter { $0.kind == .image }.isEmpty)
            // Unescaped: never a wikilink; an image only with embeds on.
            let bare = tokenizer.tokens(in: "![[Page]]")
            XCTAssertTrue(bare.filter { $0.kind == .wikiLink }.isEmpty)
            XCTAssertEqual(bare.filter { $0.kind == .image }.count, embeds ? 1 : 0)
        }
    }

    // A resolver that returns nil leaves standard links with their own URL and wikilinks as plain text.
    func testResolverNilLeavesStandardLinksTheirOwnURL() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesFrontmatter = false
        renderer.recognizesWikiLinks = true
        renderer.linkResolver = { target in
            if case .wiki(_, "Missing", _, _) = target { return MarkdownResolvedLink(url: URL(string: "test://missing")!, isUnresolved: true) }
            if case .standard("https://broken.test") = target { return MarkdownResolvedLink(url: URL(string: "https://broken.test")!, isUnresolved: true) }
            return nil
        }
        let source = "[Site](https://example.org) [Email](mailto:a@example.org) [Doc](notes/a.md) [Bad](https://broken.test) [[Page]] [[Missing]] <https://broken.test>"
        let result = renderer.render(source)
        let shown = result.attributedString.string as NSString
        func link(_ word: String) -> URL? {
            result.attributedString.attribute(.link, at: shown.range(of: word).location, effectiveRange: nil) as? URL
        }
        XCTAssertEqual(link("Site"), URL(string: "https://example.org"))
        XCTAssertEqual(link("Email"), URL(string: "mailto:a@example.org"))
        XCTAssertEqual(link("Doc"), URL(string: "notes/a.md"))
        XCTAssertEqual(link("Bad"), URL(string: "https://broken.test"))
        XCTAssertNil(link("Page"), "a wikilink the resolver returns nil for is plain text")
        XCTAssertEqual(link("Missing"), URL(string: "test://missing"))
        func underline(_ word: String) -> Int? {
            result.attributedString.attribute(.underlineStyle, at: shown.range(of: word).location, effectiveRange: nil) as? Int
        }
        XCTAssertEqual(underline("Bad"), MarkdownRenderer.unresolvedUnderlineStyle, "explicit unresolved draws the broken style")
        XCTAssertEqual(underline("Missing"), MarkdownRenderer.unresolvedUnderlineStyle)
        XCTAssertNotEqual(underline("Site"), MarkdownRenderer.unresolvedUnderlineStyle)
        // A wikilink with no URL reads as plain text: no link color, no underline.
        XCTAssertNil(underline("Page"))
        XCTAssertNotEqual(result.attributedString.attribute(.foregroundColor, at: shown.range(of: "Page").location, effectiveRange: nil) as? NSColor,
                          renderer.style.linkColor)
        // An autolink goes through the resolver too: an explicit unresolved result draws the broken style.
        let auto = shown.range(of: "https://broken.test")
        XCTAssertEqual(result.attributedString.attribute(.underlineStyle, at: auto.location, effectiveRange: nil) as? Int,
                       MarkdownRenderer.unresolvedUnderlineStyle)
        XCTAssertEqual(result.links.map(\.kind).filter { $0 == .wikiLink }.count, 1, "no entry for the wikilink without a URL")
    }

    // An escaped `)` inside a destination
    func testEscapedParenthesisLinkUsesTheParsedSpanAndDestination() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesFrontmatter = false
        let source = "A [x](https://e.test/a\\)b) B"
        let result = renderer.render(source)
        XCTAssertEqual(result.attributedString.string, "A x B")
        XCTAssertEqual(result.attributedString.attribute(.link, at: 2, effectiveRange: nil) as? URL, URL(string: "https://e.test/a)b"))
        XCTAssertEqual(result.links.first?.sourceRange, NSRange(location: 2, length: (source as NSString).length - 4))
    }

    // Wrapped-table cells read links as normal rendering does
    func testWrappedTableCellsUseTheParsedDestinationAndTheResolver() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesFrontmatter = false
        renderer.availableTableWidth = 300
        renderer.linkResolver = { target in
            if case .standard("https://broken.test") = target { return MarkdownResolvedLink(url: URL(string: "https://broken.test")!, isUnresolved: true) }
            return nil
        }
        let source = "| [p](https://e.test/a(b)c) | <https://broken.test> | x | y | z | w | v |\n|---|---|---|---|---|---|---|\n| one | two | three | four | five | six | a much longer cell that has to wrap |"
        let wrapped = try XCTUnwrap(renderer.render(source).tableLayouts.first?.wrapped)
        let header = wrapped.cells.filter { $0.row == 0 }
        XCTAssertEqual(header[0].text.string, "p")
        XCTAssertEqual(header[0].text.attribute(.link, at: 0, effectiveRange: nil) as? URL, URL(string: "https://e.test/a(b)c"))
        XCTAssertEqual(header[1].text.attribute(.link, at: 0, effectiveRange: nil) as? URL, URL(string: "https://broken.test"))
        XCTAssertEqual(header[1].text.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, MarkdownRenderer.unresolvedUnderlineStyle)
    }

    // An angle-bracket destination holding `)`
    func testAngleBracketDestinationWithParenthesisUsesTheParsedSpan() {
        let renderer = MarkdownRenderer()
        renderer.recognizesFrontmatter = false
        let source = "[x](<https://e.test/a)b>)"
        let result = renderer.render(source)
        XCTAssertEqual(result.attributedString.string, "x", "no tail outside the link to edit")
        XCTAssertEqual(result.attributedString.attribute(.link, at: 0, effectiveRange: nil) as? URL, URL(string: "https://e.test/a)b"))
        XCTAssertEqual(result.links.first?.sourceRange, NSRange(location: 0, length: (source as NSString).length))
    }
}
#endif
