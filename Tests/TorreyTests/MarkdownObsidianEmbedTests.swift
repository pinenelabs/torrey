//
//  MarkdownObsidianEmbedTests.swift
//  TorreyTests
//
//  Opt-in Obsidian `![[...]]` image embeds (syntax, parsing and rendering rules),
//  ParsedSource cache isolation, placement & legacy single-line caption detection,
//  rendering modes (.source, .marker, .placeholder), PositionMap round-trip invariants,
//  and window-splice safety.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey
@testable import TorreySyntax

@MainActor
final class MarkdownObsidianEmbedTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // MARK: - 1. Default-Off Invariance & ParsedSource Cache Isolation

    func testDefaultOffLeavesObsidianEmbedsCompletelyUntouchedAndCacheIsolated() {
        let source = """
        Intro paragraph.

        ![[wm-1a2b3c4d5e6f.jpg]]

        ![[2026-08-14-harbor.jpg|400]]

        ![[2026-08-14-harbor.jpg|Sunset at the cove]]
        """

        XCTAssertTrue(MarkdownImageParser.references(in: source).isEmpty)
        XCTAssertFalse(HighlightTokenizer().recognizesObsidianEmbeds)
        XCTAssertFalse(SyntaxStripper().recognizesObsidianEmbeds)
        XCTAssertFalse(MarkdownRenderer().recognizesObsidianEmbeds)
        XCTAssertFalse(HighlightTokenizer().tokens(in: source).contains { $0.kind == .image })

        let defaultRender = MarkdownRenderer().render(source)
        XCTAssertTrue(defaultRender.images.isEmpty)
        XCTAssertTrue(defaultRender.attributedString.string.contains("![[wm-1a2b3c4d5e6f.jpg]]"))
        XCTAssertTrue(defaultRender.attributedString.string.contains("![[2026-08-14-harbor.jpg|400]]"))

        // Querying both `recognizesObsidianEmbeds: false` and `true` on one shared `ParsedSource` never aliases.
        let parsed = MarkdownImageParser.ParsedSource(source)
        XCTAssertEqual(parsed.references(recognizesFrontmatter: true, recognizesObsidianEmbeds: false).count, 0)
        XCTAssertEqual(parsed.references(recognizesFrontmatter: true, recognizesObsidianEmbeds: true).count, 3)
        XCTAssertEqual(parsed.references(recognizesFrontmatter: true, recognizesObsidianEmbeds: false).count, 0)
    }

    // MARK: - 2. Literal Filenames, Embed Parsing Rules, Width Hints, Alt Suffixes, and Rejections

    func testObsidianEmbedSyntaxParsingLiteralFilenamesAndShiftedPreservation() throws {
        // Never percent-decode and never strip `./` from an embed's literal filename.
        let literalName = "![[./Lake%20View%20(1).heic]]"
        let ref0 = try XCTUnwrap(MarkdownImageParser.references(in: literalName, recognizesObsidianEmbeds: true).first)
        XCTAssertEqual(ref0.destination, "./Lake%20View%20(1).heic")
        XCTAssertEqual(ref0.altText, "")
        XCTAssertEqual(ref0.syntax, .obsidianEmbed(widthHint: nil))
        XCTAssertEqual(ref0.sourceRange, NSRange(location: 0, length: (literalName as NSString).length))

        // Width hint `|N` (`N > 0`, ASCII digits) vs escaped `\|N` vs alt-text suffix.
        let widthProse = "![[wm-1a2b3c4d5e6f.jpg|400]]"
        let refWidth = try XCTUnwrap(MarkdownImageParser.references(in: widthProse, recognizesObsidianEmbeds: true).first)
        XCTAssertEqual(refWidth.destination, "wm-1a2b3c4d5e6f.jpg")
        XCTAssertEqual(refWidth.altText, "")
        XCTAssertEqual(refWidth.syntax, .obsidianEmbed(widthHint: 400))
        XCTAssertEqual(refWidth.shifted(by: 12), MarkdownImageReference(
            sourceRange: NSRange(location: 12, length: (widthProse as NSString).length),
            destination: "wm-1a2b3c4d5e6f.jpg",
            altText: "",
            isStandalone: true,
            isTopLevelImageLine: true,
            syntax: .obsidianEmbed(widthHint: 400)
        ))

        let escapedPipeWidth = "| Col |\n|---|\n| ![[wm-1a2b3c4d5e6f.jpg\\|320]] |"
        let refEscaped = try XCTUnwrap(MarkdownImageParser.references(in: escapedPipeWidth, recognizesObsidianEmbeds: true).first)
        XCTAssertEqual(refEscaped.destination, "wm-1a2b3c4d5e6f.jpg")
        XCTAssertEqual(refEscaped.altText, "")
        XCTAssertEqual(refEscaped.syntax, .obsidianEmbed(widthHint: 320))
        XCTAssertFalse(refEscaped.isTopLevelImageLine)
        XCTAssertFalse(refEscaped.isStandalone)

        let altEmbed = "![[2026-08-14-harbor.jpg|Sunset at the cove]]"
        let refAlt = try XCTUnwrap(MarkdownImageParser.references(in: altEmbed, recognizesObsidianEmbeds: true).first)
        XCTAssertEqual(refAlt.destination, "2026-08-14-harbor.jpg")
        XCTAssertEqual(refAlt.altText, "Sunset at the cove")
        XCTAssertEqual(refAlt.syntax, .obsidianEmbed(widthHint: nil))

        // Non-positive or non-numeric suffixes become altText, not widthHint.
        for (raw, expectedAlt) in [
            ("![[harbor.jpg|0]]", "0"),
            ("![[harbor.jpg|400px]]", "400px"),
            ("![[harbor.jpg|   ]]", "")
        ] {
            let ref = try XCTUnwrap(MarkdownImageParser.references(in: raw, recognizesObsidianEmbeds: true).first, raw)
            XCTAssertEqual(ref.syntax, .obsidianEmbed(widthHint: nil), raw)
            XCTAssertEqual(ref.altText, expectedAlt, raw)
        }

        // Even backslashes before `!` allow the embed; emoji + CRLF UTF-16 coordinates match NSString.
        let unicodeDoc = "🌿 café\r\n\r\n\\\\![[湖.jpg|250]]\r\n\r\nAfter"
        let unicodeRef = try XCTUnwrap(MarkdownImageParser.references(in: unicodeDoc, recognizesObsidianEmbeds: true).first)
        XCTAssertEqual(unicodeRef.sourceRange, (unicodeDoc as NSString).range(of: "![[湖.jpg|250]]"))
        XCTAssertEqual(unicodeRef.destination, "湖.jpg")
        XCTAssertEqual(unicodeRef.syntax, .obsidianEmbed(widthHint: 250))
    }

    func testObsidianEmbedCodeFrontmatterEscapeAndMalformedRejections() {
        let rejectedCases = [
            "`![[harbor.jpg]]`",
            "``![[harbor.jpg|400]]``",
            "![[harbor `end.jpg]] tail`",
            "    ![[harbor.jpg]]",
            "\t![[harbor.jpg]]",
            "```\n![[harbor.jpg]]\n```",
            "~~~\n![[harbor.jpg]]\n~~~",
            "<!-- ![[harbor.jpg]] -->",
            "<div>\n![[harbor.jpg]]\n</div>",
            "---\nphoto: ![[harbor.jpg]]\n---",
            "\\![[harbor.jpg]]",
            "\\\\\\![[harbor.jpg]]",
            "!\\[[harbor.jpg]]",
            "!\\![[harbor.jpg]]",
            "![[]]",
            "![[   ]]",
            "![[ |400]]",
            "![[ \\|400]]",
            "![[multi\nline.jpg]]",
            "![[nested [a].jpg]]",
            "![[single ] bracket.jpg]]",
            "![[unclosed.jpg"
        ]

        let tokenizer = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: true)
        for sample in rejectedCases {
            XCTAssertTrue(MarkdownImageParser.references(in: sample, recognizesObsidianEmbeds: true).isEmpty,
                          "Expected zero image references for \(sample.debugDescription)")
            XCTAssertFalse(tokenizer.tokens(in: sample).contains { $0.kind == .image },
                           "Expected zero .image tokens for \(sample.debugDescription)")
        }
    }

    // MARK: - 3. Placement Flags (`isTopLevelImageLine` & `isStandalone`) & Legacy Single-Line Caption

    func testPlacementFlagsAndLegacySingleLineCaption() throws {
        // Standalone single and stacked mixed references
        for standaloneDoc in [
            "![[harbor.jpg]]",
            "![[harbor.jpg]]\n",
            "![](one.jpg)\n![[two.jpg|400]]",
            // Single-line italic caption convention: a caption line directly under a whole-line image reference
            "![[harbor.jpg]]\n*Sunset at the cove*",
            "Intro\n\n![[harbor.jpg|480]]\n*Sunset at the cove*\n\nAfter",
            "![](harbor.jpg)\n*Sunset at the cove*"
        ] {
            let refs = MarkdownImageParser.references(in: standaloneDoc, recognizesObsidianEmbeds: true)
            XCTAssertFalse(refs.isEmpty, standaloneDoc)
            XCTAssertTrue(refs.allSatisfy(\.isTopLevelImageLine), "Expected isTopLevelImageLine in \(standaloneDoc.debugDescription)")
            XCTAssertTrue(refs.allSatisfy(\.isStandalone), "Expected isStandalone in \(standaloneDoc.debugDescription)")
        }

        // Top-level image line adjacent to multi-line prose or preceded by prose: `isTopLevelImageLine == true`, `isStandalone == false`
        for ownLineNonStandalone in [
            "Prose before\n![[harbor.jpg]]",
            "![[harbor.jpg]]\nFirst prose line\nSecond prose line",
            "Before\n![[harbor.jpg]]\nAfter"
        ] {
            let refs = MarkdownImageParser.references(in: ownLineNonStandalone, recognizesObsidianEmbeds: true)
            XCTAssertEqual(refs.count, 1, ownLineNonStandalone)
            XCTAssertTrue(refs[0].isTopLevelImageLine, ownLineNonStandalone)
            XCTAssertFalse(refs[0].isStandalone, ownLineNonStandalone)
        }

        // Nested / inline contexts: both `isTopLevelImageLine` and `isStandalone` are false
        for nested in [
            "Inline ![[harbor.jpg]] in sentence",
            "- ![[harbor.jpg]]",
            "> ![[harbor.jpg]]",
            "| Photo |\n|---|\n| ![[harbor.jpg]] |",
            "# ![[harbor.jpg]]",
            "[![[harbor.jpg]]](https://example.com)",
            "[\n![[harbor.jpg]]\n](https://example.com)",
            "*![[harbor.jpg]]*",
            "![[one.jpg]] ![[two.jpg]]"
        ] {
            let refs = MarkdownImageParser.references(in: nested, recognizesObsidianEmbeds: true)
            XCTAssertFalse(refs.isEmpty, nested)
            XCTAssertTrue(refs.allSatisfy { !$0.isTopLevelImageLine && !$0.isStandalone },
                          "Expected nested/inline flags false for \(nested.debugDescription): \(refs)")
        }
    }

    // MARK: - 4. Rendering Modes, Legacy Caption Line Separation, Coexistence & `PositionMap`

    func testRenderingModesLegacyCaptionSeparationAndPositionMapInvariants() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        renderer.recognizesObsidianEmbeds = true
        renderer.flowParagraphs = true

        // 4a. `.source` mode keeps authored syntax verbatim.
        let embedDoc = "![[media/harbor.jpg|400]]"
        let sourceResult = renderer.render(embedDoc) { _ in .source }
        XCTAssertEqual(sourceResult.attributedString.string, embedDoc)
        XCTAssertEqual(sourceResult.images.first?.rendering, .source)

        // 4b. `.marker` mode uses altText when non-empty, else lastPathComponent, with NO external `.link` URL.
        let markerWidthResult = renderer.render("![[wiki/media/harbor.jpg|400]]") { _ in .marker }
        XCTAssertEqual(markerWidthResult.attributedString.string, "🖼 harbor.jpg")
        XCTAssertNil(markerWidthResult.attributedString.attribute(.link, at: 0, effectiveRange: nil))

        let markerAltResult = renderer.render("![[wiki/media/harbor.jpg|Harbor at dusk]]") { _ in .marker }
        XCTAssertEqual(markerAltResult.attributedString.string, "🖼 Harbor at dusk")
        XCTAssertNil(markerAltResult.attributedString.attribute(.link, at: 0, effectiveRange: nil))

        // 4c. `.placeholder` + single-line italic caption convention:
        //     caption stays on its own line below `\u{FFFC}`, never soft-joined onto the photo's line!
        let legacyDoc = "Intro [[Harbor Page|Harbor]]\n\n![[wm-1a2b3c4d5e6f.jpg|420]]\n*Sunset at the cove*\n\nClosing words."
        for blockImages in [false, true] {
            let result = renderer.render(legacyDoc, blockImages: blockImages) { $0.isStandalone ? .placeholder : .source }
            XCTAssertEqual(result.images.count, 1)
            XCTAssertEqual(result.images[0].reference.syntax, .obsidianEmbed(widthHint: 420))
            XCTAssertEqual(result.attributedString.string,
                           "Intro Harbor\n\n\u{FFFC}\nSunset at the cove\n\nClosing words.")

            // PositionMap round-trip invariants on surrounding prose, wikilink alias, image, and caption.
            let nsSource = legacyDoc as NSString
            let nsRendered = result.attributedString.string as NSString
            for word in ["Intro", "Sunset at the cove", "Closing words."] {
                let srcRange = nsSource.range(of: word)
                let renRange = nsRendered.range(of: word)
                XCTAssertEqual(result.positionMap.renderedRange(fromSource: srcRange), renRange, "word=\(word)")
                XCTAssertEqual(result.positionMap.sourceRange(fromRendered: renRange), srcRange, "word=\(word)")
            }
            let aliasRendered = nsRendered.range(of: "Harbor")
            let aliasSource = NSRange(location: nsSource.range(of: "|Harbor]]").location + 1, length: 6)
            XCTAssertEqual(result.positionMap.sourceRange(fromRendered: aliasRendered), aliasSource)
        }

        // 4d. Underscores across multiple embeds never trigger `.italic`, while wikilinks coexist cleanly.
        let mixed = "See [[Topic_One|One]] with ![[photo_a_1.jpg]] and ![[photo_b_2.jpg|300]]."
        let tokens = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: true).tokens(in: mixed)
        XCTAssertEqual(tokens.filter { $0.kind == .wikiLink }.count, 1)
        XCTAssertEqual(tokens.filter { $0.kind == .image }.count, 2)
        XCTAssertTrue(tokens.filter { $0.kind == .italic }.isEmpty, "Embed underscores must not italicize: \(tokens)")
    }

    // MARK: - 5. Window-Splice & Provisional Oracles with `recognizesObsidianEmbeds = true`

    func testWindowSpliceSafetyWithObsidianEmbedsEnabled() {
        let tokenizer = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: true)
        let styler = HighlightStyler()

        func verifyTransition(_ initial: String, replacing range: NSRange, with text: String) {
            var (presentation, _) = HighlightPresentation.tokenizing(initial, with: tokenizer)
            let storage = NSTextStorage(string: initial)
            styler.apply(presentation.tokens, to: storage, largerHeadings: false)
            let updated = (initial as NSString).replacingCharacters(in: range, with: text)

            do {
                let splice = try presentation.edit(range, replacement: text, newSource: updated,
                                                   styling: .highlight(largerHeadings: false),
                                                   styler: styler, tokenizer: HighlightTokenizer())
                storage.replaceCharacters(in: splice.replacedRange, with: splice.replacement)
            } catch {
                storage.replaceCharacters(in: range, with: text)
                let built = HighlightPresentation.tokenizing(updated, with: tokenizer)
                presentation = built.presentation
                styler.apply(built.tokens, to: storage, largerHeadings: false)
            }

            let expected = HighlightPresentation.tokenizing(updated, with: tokenizer)
            XCTAssertEqual(presentation.tokens.map(TokenKey.init), expected.presentation.tokens.map(TokenKey.init))
            XCTAssertEqual(presentation.facts, expected.presentation.facts)
        }

        // `[[harbor.jpg]]` -> `![[harbor.jpg]]`
        verifyTransition("Para [[harbor.jpg]] end\n\nNext", replacing: NSRange(location: 5, length: 0), with: "!")
        // `![[harbor.jpg]]` -> `[[harbor.jpg]]`
        verifyTransition("Para ![[harbor.jpg]] end\n\nNext", replacing: NSRange(location: 5, length: 1), with: "")
        // `![x[harbor.jpg]]` -> `![[harbor.jpg]]`
        verifyTransition("Para ![x[harbor.jpg]] end\n\nNext", replacing: NSRange(location: 7, length: 1), with: "")
        // Ordinary prose edit in another paragraph splices cleanly alongside an embed hazard
        verifyTransition("![[harbor.jpg|400]]\n\nPlain prose here", replacing: NSRange(location: 37, length: 0), with: "!")
    }

    // MARK: - 6. Wikilink Interplay, Contexts, Captions, Standard Images

    func testEmbedsAndWikiLinksNeverOverlapAndEscapedBangKeepsWikiLink() {
        let tokenizer = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: true)
        let embed = tokenizer.tokens(in: "See ![[x.png]] now")
        XCTAssertEqual(embed.filter { $0.kind == .image }.map(\.range), [NSRange(location: 4, length: 10)])
        XCTAssertTrue(embed.filter { $0.kind == .wikiLink }.isEmpty)

        // `\!` is a literal `!`: what follows is a wikilink, in prose and with either embed setting.
        for embeds in [false, true] {
            let tokens = HighlightTokenizer(recognizesWikiLinks: true, recognizesObsidianEmbeds: embeds)
                .tokens(in: "See \\![[Page]] now")
            XCTAssertEqual(tokens.filter { $0.kind == .wikiLink }.map(\.range), [NSRange(location: 6, length: 8)], "embeds=\(embeds)")
            XCTAssertTrue(tokens.filter { $0.kind == .image }.isEmpty)
        }
        // An escaped backslash before `!` leaves the `!` live: `\\![[x.png]]` is an embed, never a wikilink.
        let live = tokenizer.tokens(in: "\\\\![[x.png]]")
        XCTAssertEqual(live.filter { $0.kind == .image }.count, 1)
        XCTAssertTrue(live.filter { $0.kind == .wikiLink }.isEmpty)

        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        renderer.recognizesObsidianEmbeds = true
        let shown = renderer.render("A \\![[Page]] and ![[b.png]]").attributedString.string
        XCTAssertTrue(shown.hasSuffix("!Page and 🖼 b.png"), shown)
        XCTAssertFalse(shown.contains("[["), shown)
    }

    func testEmbedContextsLinksDefinitionsAndTablePipes() {
        func refs(_ source: String) -> [MarkdownImageReference] {
            MarkdownImageParser.references(in: source, recognizesObsidianEmbeds: true)
        }
        // A link destination or a link reference definition is never displayed: no embed there.
        XCTAssertTrue(refs("[a](![[x.png]])").isEmpty)
        XCTAssertTrue(refs("[id]: ![[x.png]]\n\nText [a][id]").isEmpty)
        // Link text may hold one, as it may hold a standard image.
        XCTAssertEqual(refs("[![[x.png]]](https://example.com)").map(\.destination), ["x.png"])

        // In a GFM table a bare `|` ends the cell, so only `\|` keeps an embed whole.
        XCTAssertTrue(refs("| A |\n|---|\n| ![[x.png|400]] |").isEmpty)
        let escaped = refs("| A |\n|---|\n| ![[x.png\\|400]] |")
        XCTAssertEqual(escaped.map(\.syntax), [.obsidianEmbed(widthHint: 400)])
        XCTAssertEqual(escaped.map(\.destination), ["x.png"])
        // Outside a table the bare pipe is the width separator.
        XCTAssertEqual(refs("![[x.png|400]]").map(\.syntax), [.obsidianEmbed(widthHint: 400)])

        // Lists and quotes hold embeds that are not top-level lines.
        for nested in ["- ![[x.png]]", "> ![[x.png]]", "1. a\n   ![[x.png]]", "- a\n![[x.png]]"] {
            let found = refs(nested)
            XCTAssertEqual(found.count, 1, nested)
            XCTAssertFalse(found[0].isTopLevelImageLine, nested)
            XCTAssertFalse(found[0].isStandalone, nested)
        }
    }

    func testCaptionRuleRequiresOneItalicLineDirectlyBelowImageLines() {
        func standalone(_ source: String) -> [Bool] {
            MarkdownImageParser.references(in: source, recognizesObsidianEmbeds: true).map(\.isStandalone)
        }
        XCTAssertEqual(standalone("![[a.png]]\n*Sunset*"), [true])
        XCTAssertEqual(standalone("![[a.png]]\n_Sunset_"), [true])
        XCTAssertEqual(standalone("![[a.png]]\n![[b.png|300]]\n*Both*"), [true, true])
        XCTAssertEqual(standalone("![[a.png]]\r\n*Sunset* \r\n\r\nNext"), [true])
        // Not a caption: plain, bold, partly italic, or two lines.
        XCTAssertEqual(standalone("![[a.png]]\nSunset"), [false])
        XCTAssertEqual(standalone("![[a.png]]\n**Sunset**"), [false])
        XCTAssertEqual(standalone("![[a.png]]\n*Sunset* at the cove"), [false])
        XCTAssertEqual(standalone("![[a.png]]\n*a* *b*"), [false])
        XCTAssertEqual(standalone("![[a.png]]\n*one*\n*two*"), [false])
        // The caption is below, never above.
        XCTAssertEqual(standalone("*Sunset*\n![[a.png]]"), [false])
        // With a blank line the caption is its own paragraph and the image stands alone.
        XCTAssertEqual(standalone("![[a.png]]\n\n*Sunset*"), [true])
        // A standard image gains the caption rule only when embeds are recognized.
        XCTAssertEqual(MarkdownImageParser.references(in: "![](a.png)\n*Sunset*").map(\.isStandalone), [false])
        XCTAssertEqual(standalone("![](a.png)\n*Sunset*"), [true])
    }

    func testStandardImagesKeepEveryAnswerWithEmbedsOn() {
        // A standard image never loses a placement answer: with embeds on it equals the
        // flag-off reference, except that the caption rule may make it standalone.
        let corpus = [
            "![a](x.jpg)",
            "![a](x.jpg)\n![b](y.jpg)",
            "Intro\n\n![a](x.jpg)\n\nOutro",
            "Text ![a](x.jpg) more",
            "![a](x.jpg) ![b](y.jpg)",
            "- ![a](x.jpg)",
            "> ![a](x.jpg)\n> ![b](y.jpg)",
            "![a](x.jpg)\\\n![b](y.jpg)",
            "| ![a](x.jpg) |\n|---|",
            "[![a](x.jpg)](https://example.com)",
            "---\ntitle: t\n---\n![a](x.jpg)",
            "![a](<a (1).jpg> \"title\")\n![[b.png]]",
            "![a](x.jpg)\n*caption*\n\n![b](y.jpg)\nplain"
        ]
        for source in corpus {
            let off = MarkdownImageParser.references(in: source)
            let on = MarkdownImageParser.references(in: source, recognizesObsidianEmbeds: true).filter { $0.syntax == .standard }
            XCTAssertEqual(on.count, off.count, source)
            for (a, b) in zip(off, on) {
                XCTAssertEqual(a.sourceRange, b.sourceRange, source)
                XCTAssertEqual(a.destination, b.destination, source)
                XCTAssertEqual(a.altText, b.altText, source)
                XCTAssertEqual(a.isTopLevelImageLine, b.isTopLevelImageLine, source)
                XCTAssertTrue(!a.isStandalone || b.isStandalone, "lost standalone: \(source)")
            }
        }
        // Mixed photo blocks: a standard image line beside an embed line is a photo block.
        XCTAssertEqual(MarkdownImageParser.references(in: "![a](<a (1).jpg> \"title\")\n![[b.png]]",
                                                      recognizesObsidianEmbeds: true).map(\.isStandalone), [true, true])
    }

    func testEmphasisMayWrapButNeverEnterAnEmbed() {
        let tokenizer = HighlightTokenizer(recognizesObsidianEmbeds: true)
        let wrapped = tokenizer.tokens(in: "*see ![[a_b.png]] here*")
        XCTAssertEqual(wrapped.filter { $0.kind == .italic }.map(\.range), [NSRange(location: 0, length: 23)])
        XCTAssertEqual(wrapped.filter { $0.kind == .image }.count, 1)
        // `_x ![[a_b.png]]`: an underscore run closing inside the filename is no emphasis.
        XCTAssertTrue(tokenizer.tokens(in: "_x ![[a_b.png]]").filter { $0.kind == .italic }.isEmpty)
        XCTAssertTrue(tokenizer.tokens(in: "![[a_b.png]] y_").filter { $0.kind == .italic }.isEmpty)
    }

    func testPositionMapAroundEmbedsWithNonBMPTextIsExact() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        renderer.recognizesObsidianEmbeds = true
        let source = "🌿🦊 [[Alex Morgan|Alex]] ![[photo_1.jpg|300]] tail 😀 ![[b.png|Bee]] end"
        let ns = source as NSString
        for rendering in [MarkdownRenderer.ImageRendering.marker, .placeholder, .source] {
            let result = renderer.render(source) { _ in rendering }
            let rendered = result.attributedString.string as NSString
            let map = result.positionMap
            let first = ns.range(of: "![[photo_1.jpg|300]]"), second = ns.range(of: "![[b.png|Bee]]")
            let firstRendered = map.renderedRange(fromSource: first)
            let secondRendered = map.renderedRange(fromSource: second)
            switch rendering {
            case .marker:
                XCTAssertEqual(rendered.substring(with: firstRendered), "🖼 photo_1.jpg")
                XCTAssertEqual(rendered.substring(with: secondRendered), "🖼 Bee")
            case .placeholder:
                XCTAssertEqual(rendered.substring(with: firstRendered), "\u{FFFC}")
            case .source:
                XCTAssertEqual(rendered.substring(with: firstRendered), "![[photo_1.jpg|300]]")
            }
            // The edges of each embed map to its source edges, both ways.
            for (src, ren) in [(first, firstRendered), (second, secondRendered)] {
                XCTAssertEqual(map.sourcePosition(fromRendered: ren.location), src.location)
                XCTAssertEqual(map.sourcePosition(fromRendered: NSMaxRange(ren)), NSMaxRange(src))
                XCTAssertEqual(map.renderedPosition(fromSource: src.location), ren.location)
                XCTAssertEqual(map.renderedPosition(fromSource: NSMaxRange(src)), NSMaxRange(ren))
            }
            // Every word outside the embeds maps exactly, after the surrogate pairs.
            for word in ["tail", "end", "😀"] {
                XCTAssertEqual(map.sourceRange(fromRendered: rendered.range(of: word)), ns.range(of: word), word)
            }
        }
    }

    func testPhotoBlocksAreWholeStandaloneParagraphsWithCaptions() {
        let source = "Intro\n\n![[a.png]]\n*Cap*\n\nText ![[b.png]] inline\n\n![](c.png)\n![[d.png|300]]\n\n- ![[e.png]]"
        let ns = source as NSString
        XCTAssertEqual(MarkdownImageParser.photoBlocks(in: source, recognizesObsidianEmbeds: true),
                       [ns.range(of: "![[a.png]]\n*Cap*"), ns.range(of: "![](c.png)\n![[d.png|300]]")])
        // Without embeds only the standard image's own paragraph is a photo block, and only if all images.
        XCTAssertEqual(MarkdownImageParser.photoBlocks(in: "A\n\n![](c.png)\n\n![](x.png) y"), [NSRange(location: 3, length: 10)])
        XCTAssertEqual(MarkdownImageParser.photoBlocks(in: ""), [])
    }
}
#endif
