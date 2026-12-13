//
//  MarkdownWikiLinkTests.swift
//  TorreyTests
//
//  Opt-in `[[...]]` wikilink parsing, exact contiguous `keptRange`
//  PositionMap invariants, table pipe parity (`|` and `\|` in grid & wrapped
//  tables), `linkResolver` & `unresolvedLinkColor`, and window-splice oracles.
//

#if os(macOS)
import AppKit
import CoreGraphics
import XCTest
@testable import Torrey

private struct DefaultUnresolvedStyle: MarkdownStyle {
    nonisolated var headingScales: [CGFloat] { [1.5, 1.35, 1.2, 1.1, 1.05, 1.0] }
    nonisolated var headingColor: NSColor { .labelColor }
    nonisolated var codeColor: NSColor { .systemOrange }
    nonisolated var codeBackgroundColor: NSColor { .quaternaryLabelColor }
    nonisolated var listMarkerColor: NSColor { .secondaryLabelColor }
    nonisolated var blockquoteColor: NSColor { .secondaryLabelColor }
    nonisolated var linkColor: NSColor { NSColor(calibratedRed: 0.1, green: 0.4, blue: 0.8, alpha: 1.0) }
    nonisolated var imageColor: NSColor { .systemPurple }
    nonisolated var completedTaskColor: NSColor { .secondaryLabelColor }
    nonisolated var tableHeaderTintAlpha: CGFloat { 0.08 }
    nonisolated var blockquotePrefixDimAlpha: CGFloat { 0.5 }
}

private struct CustomUnresolvedStyle: MarkdownStyle {
    nonisolated var headingScales: [CGFloat] { [1.5, 1.35, 1.2, 1.1, 1.05, 1.0] }
    nonisolated var headingColor: NSColor { .labelColor }
    nonisolated var codeColor: NSColor { .systemOrange }
    nonisolated var codeBackgroundColor: NSColor { .quaternaryLabelColor }
    nonisolated var listMarkerColor: NSColor { .secondaryLabelColor }
    nonisolated var blockquoteColor: NSColor { .secondaryLabelColor }
    nonisolated var linkColor: NSColor { NSColor(calibratedRed: 0.1, green: 0.4, blue: 0.8, alpha: 1.0) }
    nonisolated var unresolvedLinkColor: NSColor { NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.2, alpha: 1.0) }
    nonisolated var imageColor: NSColor { .systemPurple }
    nonisolated var completedTaskColor: NSColor { .secondaryLabelColor }
    nonisolated var tableHeaderTintAlpha: CGFloat { 0.08 }
    nonisolated var blockquotePrefixDimAlpha: CGFloat { 0.5 }
}

@MainActor
final class MarkdownWikiLinkTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    // MARK: - 1. Default-Off Invariance

    func testDefaultOffInvarianceInTokenizerStripperAndRenderer() throws {
        let tokenizer = HighlightTokenizer()
        let stripper = SyntaxStripper()
        let renderer = MarkdownRenderer()

        XCTAssertFalse(tokenizer.recognizesWikiLinks)
        XCTAssertFalse(stripper.recognizesWikiLinks)
        XCTAssertFalse(renderer.recognizesWikiLinks)

        let source = """
        See [[Alex Morgan]] and [[Alex Morgan|Alex]] and [[#Section]].

        | A | B |
        |---|---|
        | [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |
        """

        let tokens = tokenizer.tokens(in: source)
        XCTAssertFalse(tokens.contains { $0.kind == .wikiLink }, "default-off must emit zero .wikiLink tokens")

        let rendered = renderer.render(source)
        XCTAssertTrue(rendered.attributedString.string.contains("[[Alex Morgan]]"))
        XCTAssertTrue(rendered.attributedString.string.contains("[[Alex Morgan|Alex]]"))
        XCTAssertTrue(rendered.attributedString.string.contains("[[#Section]]"))

        // With `recognizesWikiLinks == false`, the unescaped `|` inside `[[Alex Morgan|Alex]]` splits the row into 3 cells.
        let table = try XCTUnwrap(rendered.tableLayouts.first)
        XCTAssertTrue(table.isGrid)
        XCTAssertEqual(table.columnAlignments.count, 3)
    }

    // MARK: - 2. MarkdownWikiLink Parser & Exact Contiguous `keptRange`

    func testParserValidFormsAndKeptRangeInvariant() throws {
        func check(_ tokenString: String,
                   expectedTarget: String,
                   expectedFragment: String?,
                   expectedAlias: String?,
                   expectedKeptSubstring: String,
                   expectedKeptLocation: Int,
                   file: StaticString = #filePath,
                   line: UInt = #line) {
            let ns = tokenString as NSString
            guard let link = MarkdownWikiLink.parse(token: ns) else {
                XCTFail("Expected valid wikilink for \(tokenString)", file: file, line: line)
                return
            }
            XCTAssertEqual(link.range, NSRange(location: 0, length: ns.length), file: file, line: line)
            XCTAssertGreaterThanOrEqual(link.keptRange.location, link.range.location + 2, file: file, line: line)
            XCTAssertLessThanOrEqual(NSMaxRange(link.keptRange), NSMaxRange(link.range) - 2, file: file, line: line)
            XCTAssertGreaterThan(link.keptRange.length, 0, file: file, line: line)
            XCTAssertEqual(link.target, expectedTarget, file: file, line: line)
            XCTAssertEqual(link.fragment, expectedFragment, file: file, line: line)
            XCTAssertEqual(link.alias, expectedAlias, file: file, line: line)
            XCTAssertEqual(link.keptRange.location, expectedKeptLocation, file: file, line: line)
            XCTAssertEqual(ns.substring(with: link.keptRange), expectedKeptSubstring, file: file, line: line)
        }

        check("[[Alex Morgan]]",
              expectedTarget: "Alex Morgan", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: "Alex Morgan", expectedKeptLocation: 2)

        // Alias substring matches prefix of target: keptRange MUST point to offset 14 (alias), NOT offset 2 (target)!
        check("[[Alex Morgan|Alex]]",
              expectedTarget: "Alex Morgan", expectedFragment: nil, expectedAlias: "Alex",
              expectedKeptSubstring: "Alex", expectedKeptLocation: 14)

        // Identical target and alias: keptRange MUST point to offset 7 (alias), NOT offset 2!
        check("[[Alex|Alex]]",
              expectedTarget: "Alex", expectedFragment: nil, expectedAlias: "Alex",
              expectedKeptSubstring: "Alex", expectedKeptLocation: 7)

        // Escaped pipe inside GFM tables: `\|` ends rawTarget before `\` and starts alias right after `|`.
        check("[[Page\\|Alias]]",
              expectedTarget: "Page", expectedFragment: nil, expectedAlias: "Alias",
              expectedKeptSubstring: "Alias", expectedKeptLocation: 8)

        // Even backslashes before `|`: `|` is NOT escaped, so rawTargetRange keeps both backslashes.
        check("[[Page\\\\|Alias]]",
              expectedTarget: "Page\\\\", expectedFragment: nil, expectedAlias: "Alias",
              expectedKeptSubstring: "Alias", expectedKeptLocation: 9)

        // Path + case-insensitive `.md` + `#fragment` without alias: stem `Alex Morgan` at offset 14.
        check("[[wiki/people/Alex Morgan.md#History]]",
              expectedTarget: "wiki/people/Alex Morgan.md", expectedFragment: "History", expectedAlias: nil,
              expectedKeptSubstring: "Alex Morgan", expectedKeptLocation: 14)

        check("[[Folder/UPPER.MD]]",
              expectedTarget: "Folder/UPPER.MD", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: "UPPER", expectedKeptLocation: 9)

        // Bare `.md` stem is empty before `.md`, so keep `.md`.
        check("[[.md]]",
              expectedTarget: ".md", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: ".md", expectedKeptLocation: 2)
        check("[[folder/.md]]",
              expectedTarget: "folder/.md", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: ".md", expectedKeptLocation: 9)

        // Trailing `/` edge case keeps `targetRange`.
        check("[[folder/]]",
              expectedTarget: "folder/", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: "folder/", expectedKeptLocation: 2)

        // Same-page `#Section` link.
        check("[[#Section]]",
              expectedTarget: "", expectedFragment: "Section", expectedAlias: nil,
              expectedKeptSubstring: "Section", expectedKeptLocation: 3)

        // Empty alias `[[Target|]]` falls back to target display range.
        check("[[Target|]]",
              expectedTarget: "Target", expectedFragment: nil, expectedAlias: nil,
              expectedKeptSubstring: "Target", expectedKeptLocation: 2)

        // Non-empty alias preserves trailing spaces so live typing doesn't swallow spaces.
        check("[[Target|Alias ]]",
              expectedTarget: "Target", expectedFragment: nil, expectedAlias: "Alias ",
              expectedKeptSubstring: "Alias ", expectedKeptLocation: 9)

        // Surrogate-pair emoji UTF-16 coordinates (`🌱` is 2 UTF-16 code units).
        check("[[wiki/🌱 Plant.md#Top]]",
              expectedTarget: "wiki/🌱 Plant.md", expectedFragment: "Top", expectedAlias: nil,
              expectedKeptSubstring: "🌱 Plant", expectedKeptLocation: 7)
        check("[[🌱 Target|🌿 Alias]]",
              expectedTarget: "🌱 Target", expectedFragment: nil, expectedAlias: "🌿 Alias",
              expectedKeptSubstring: "🌿 Alias", expectedKeptLocation: 12)
    }

    func testParserRejectionsAndLookbehindRules() {
        let invalidTokens = [
            "[[]]",
            "[[   ]]",
            "[[\t]]",
            "[[ |alias]]",
            "[[ \\|alias]]",
            "[[#]]",
            "[[ # ]]",
            "[[ # |alias]]",
            "[[multi\nline]]",
            "[[multi\rline]]",
            "[[multi\u{2028}line]]",
            "[[nested [ bracket]]",
            "[[single ] bracket]]",
            "[[unclosed",
            "[single]"
        ]
        for invalid in invalidTokens {
            XCTAssertNil(MarkdownWikiLink.parse(token: invalid as NSString), "Should reject \(invalid.debugDescription)")
        }

        // `![[` image embed is rejected.
        let embed = "![[photo.png]]" as NSString
        XCTAssertNil(MarkdownWikiLink.parse(in: embed, at: 1))

        // Odd backslashes before `[[` are escaped; even backslashes allow `[[`.
        let oddEscaped = "\\[[escaped]]" as NSString
        XCTAssertNil(MarkdownWikiLink.parse(in: oddEscaped, at: 1))
        let tripleEscaped = "\\\\\\[[escaped]]" as NSString
        XCTAssertNil(MarkdownWikiLink.parse(in: tripleEscaped, at: 3))

        let evenEscaped = "\\\\[[Valid]]" as NSString
        let parsedEven = MarkdownWikiLink.parse(in: evenEscaped, at: 2)
        XCTAssertEqual(parsedEven?.target, "Valid")
        XCTAssertEqual(parsedEven?.keptRange, NSRange(location: 4, length: 5))

        // `[[[inner]]]`: index 0 rejects with nextSearchLocation == 1, index 1 matches `[[inner]]`.
        let tripleOpen = "[[[inner]]]" as NSString
        if case .rejected(let next) = MarkdownWikiLink.parseCandidate(in: tripleOpen, at: 0, limit: tripleOpen.length) {
            XCTAssertEqual(next, 1)
        } else {
            XCTFail("Expected rejection at 0 for [[[inner]]]")
        }
        let inner = MarkdownWikiLink.parse(in: tripleOpen, at: 1)
        XCTAssertEqual(inner?.target, "inner")
        XCTAssertEqual(inner?.range, NSRange(location: 1, length: 9))
    }

    // MARK: - 3. Tokenizer Exclusions & Inline Emphasis Interactions

    func testTokenizerExclusionsAndEmphasisIsolation() {
        let tokenizer = HighlightTokenizer(recognizesWikiLinks: true)

        // Code blocks, inline code, inline HTML comments, frontmatter, and images exclude wikilinks.
        let excludedDoc = """
        ---
        title: [[Frontmatter]]
        ---

        Inline `[[CodeSpan]]` and crossing [[open `span]] end` and <!-- [[HTMLComment]] -->.
        Embed ![[image.png]] and ![[[alt]]](image.png) and escaped \\[[NotAWikiLink]].

        ```
        [[FencedCode]]
        ```

        Real [[Valid Page|Valid]].
        """
        let tokens = tokenizer.tokens(in: excludedDoc)
        let wikiTokens = tokens.filter { $0.kind == .wikiLink }
        XCTAssertEqual(wikiTokens.count, 1)
        XCTAssertEqual((excludedDoc as NSString).substring(with: wikiTokens[0].range), "[[Valid Page|Valid]]")

        // Underscores and asterisks inside hidden wikilink targets NEVER trigger italic/bold.
        let underscoreTarget = "See [[foo_bar_baz|label]] and [[alpha_beta]] and [[gamma_delta]]."
        let underscoreTokens = tokenizer.tokens(in: underscoreTarget)
        XCTAssertEqual(underscoreTokens.filter { $0.kind == .wikiLink }.count, 3)
        XCTAssertTrue(underscoreTokens.filter { $0.kind == .italic || $0.kind == .bold }.isEmpty,
                      "Hidden wikilink target underscores must not italicize: \(underscoreTokens)")

        let starTarget = "See [[foo *bar* baz|label]] here."
        let starTokens = tokenizer.tokens(in: starTarget)
        XCTAssertEqual(starTokens.filter { $0.kind == .wikiLink }.count, 1)
        XCTAssertTrue(starTokens.filter { $0.kind == .italic }.isEmpty)

        // Formatting around a wikilink or wholly inside the visible alias still works.
        let boldOuter = "**bold [[Target|Alias]] text**"
        let boldOuterTokens = tokenizer.tokens(in: boldOuter)
        XCTAssertEqual(boldOuterTokens.filter { $0.kind == .bold }.count, 1)
        XCTAssertEqual(boldOuterTokens.filter { $0.kind == .wikiLink }.count, 1)

        let boldAlias = "[[Target|**Bold Alias**]]"
        let boldAliasTokens = tokenizer.tokens(in: boldAlias)
        XCTAssertEqual(boldAliasTokens.filter { $0.kind == .wikiLink }.count, 1)
        XCTAssertEqual(boldAliasTokens.filter { $0.kind == .bold }.count, 1)

        // URLs inside wikilinks do not double-emit `.autoLink`, and `[[Label]](dest)` does not double-emit `.link`.
        let urlWiki = "[[https://example.com]] and [[<https://example.org>]] and [[Label]](dest)"
        let urlTokens = tokenizer.tokens(in: urlWiki)
        XCTAssertEqual(urlTokens.filter { $0.kind == .wikiLink }.count, 3)
        XCTAssertTrue(urlTokens.filter { $0.kind == .autoLink || $0.kind == .link }.isEmpty)
    }

    // MARK: - 4. Alias-Substring `PositionMap` Oracle Test

    func testAliasSubstringPositionMapOracleNeverTouchesTarget() throws {
        struct OracleCase {
            let token: String
            let keptSubstring: String
            let keptOffsetInToken: Int
        }
        let cases: [OracleCase] = [
            OracleCase(token: "[[Alex Morgan|Alex]]", keptSubstring: "Alex", keptOffsetInToken: 14),
            OracleCase(token: "[[Alex|Alex]]", keptSubstring: "Alex", keptOffsetInToken: 7),
            OracleCase(token: "[[Page\\|Alias]]", keptSubstring: "Alias", keptOffsetInToken: 8),
            OracleCase(token: "[[wiki/people/Alex Morgan.md#Now]]", keptSubstring: "Alex Morgan", keptOffsetInToken: 14),
            OracleCase(token: "[[#Section]]", keptSubstring: "Section", keptOffsetInToken: 3)
        ]

        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        let tokenizer = HighlightTokenizer(recognizesWikiLinks: true)
        let stripper = SyntaxStripper(recognizesWikiLinks: true)

        for item in cases {
            let prefix = "Hello "
            let suffix = " world"
            let source = prefix + item.token + suffix
            let prefixLen = (prefix as NSString).length
            let keptLen = (item.keptSubstring as NSString).length
            let expectedSourceKeptStart = prefixLen + item.keptOffsetInToken

            // Check LegacySyntaxStripper equivalence as well.
            let tokens = tokenizer.tokens(in: source)
            let stripped = stripper.strip(markdown: source, tokens: tokens)
            let legacy = LegacySyntaxStripper().strip(markdown: source, tokens: tokens)
            XCTAssertEqual(stripped.cleanedText, legacy.cleanedText)
            for r in 0...(stripped.cleanedText as NSString).length {
                XCTAssertEqual(stripped.positionMap.sourcePosition(fromRendered: r),
                               legacy.positionMap.sourcePosition(fromRendered: r),
                               "PositionMap mismatch vs LegacySyntaxStripper at \(r) for \(item.token)")
            }

            let result = renderer.render(source)
            XCTAssertEqual(result.attributedString.string, prefix + item.keptSubstring + suffix)

            // Every interior and boundary offset of the rendered kept text maps into `keptRange`.
            for k in 0...keptLen {
                let renderedOffset = prefixLen + k
                let mappedSource = result.positionMap.sourcePosition(fromRendered: renderedOffset, upstream: k == keptLen && k > 0)
                if k > 0 && k < keptLen {
                    XCTAssertEqual(mappedSource, expectedSourceKeptStart + k,
                                   "Interior offset \(k) in \(item.token) mapped to \(mappedSource) instead of \(expectedSourceKeptStart + k)")
                } else if k == keptLen {
                    XCTAssertEqual(mappedSource, expectedSourceKeptStart + keptLen,
                                   "Upstream end of \(item.token) mapped to \(mappedSource)")
                }
            }

            // Simulate replacing the entire rendered alias/stem, inserting inside it, and deleting inside it.
            let renderedKeptRange = NSRange(location: prefixLen, length: keptLen)
            let mappedWholeRange = result.positionMap.sourceRange(fromRendered: renderedKeptRange)
            XCTAssertEqual(mappedWholeRange, NSRange(location: expectedSourceKeptStart, length: keptLen),
                           "Whole kept range for \(item.token) must map to exact keptRange")

            let replacedWhole = (source as NSString).replacingCharacters(in: mappedWholeRange, with: "Edited")
            let expectedTokenAfterReplace = (item.token as NSString).replacingCharacters(
                in: NSRange(location: item.keptOffsetInToken, length: keptLen),
                with: "Edited"
            )
            XCTAssertEqual(replacedWhole, prefix + expectedTokenAfterReplace + suffix)

            // Mid-alias insertion (`Al` + `X` + `ex`) must never touch target before `|`.
            let midRendered = prefixLen + keptLen / 2
            let midSource = result.positionMap.sourcePosition(fromRendered: midRendered)
            XCTAssertEqual(midSource, expectedSourceKeptStart + keptLen / 2)
            let midEdited = (source as NSString).replacingCharacters(in: NSRange(location: midSource, length: 0), with: "X")
            if let pipeLoc = (item.token as NSString).range(of: "|").location as Int?, pipeLoc != NSNotFound {
                let targetPrefix = prefix + (item.token as NSString).substring(to: pipeLoc + 1)
                XCTAssertTrue(midEdited.hasPrefix(targetPrefix),
                              "Editing inside alias corrupted target prefix in \(midEdited) (expected prefix \(targetPrefix))")
            }
        }
    }

    // MARK: - 5. Table Pipe Parity (Grid & Wrapped Tables)

    func testGridTableBothPipeFormsAndEdgeCases() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        renderer.linkResolver = { target in
            switch target {
            case .wiki(_, let page, _, _):
                return MarkdownResolvedLink(
                    url: URL(string: "doc://wiki/\(page.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page)")!,
                    isUnresolved: page == "Missing"
                )
            case .standard(let dest):
                return URL(string: dest).map { MarkdownResolvedLink(url: $0) }
            }
        }

        let source = """
        | Person | Nickname |
        |---|---|
        | [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |
        | [[Missing|Ghost \\| Spirit]] | [[#Overview]] |
        """

        let result = renderer.render(source)
        let table = try XCTUnwrap(result.tableLayouts.first)
        XCTAssertTrue(table.isGrid)
        XCTAssertEqual(table.columnAlignments.count, 2)
        XCTAssertEqual(result.attributedString.string,
                       "\tPerson\tNickname\n\tAlex\tSammy\n\tGhost | Spirit\tOverview")

        let nsRendered = result.attributedString.string as NSString
        let nsSource = source as NSString

        // Verify exact PositionMap inside both `[[Alex Morgan|Alex]]` and `[[Sam\|Sammy]]`.
        let alexRendered = nsRendered.range(of: "Alex")
        let alexExpectedSource = nsSource.range(of: "|Alex]]").location + 1
        XCTAssertEqual(result.positionMap.sourceRange(fromRendered: alexRendered),
                       NSRange(location: alexExpectedSource, length: 4))

        let sammyRendered = nsRendered.range(of: "Sammy")
        let sammyExpectedSource = nsSource.range(of: "\\|Sammy]]").location + 2
        XCTAssertEqual(result.positionMap.sourceRange(fromRendered: sammyRendered),
                       NSRange(location: sammyExpectedSource, length: 5))

        // Resolved vs unresolved styling inside grid cells.
        XCTAssertEqual(result.attributedString.attribute(.link, at: alexRendered.location, effectiveRange: nil) as? URL,
                       URL(string: "doc://wiki/Alex%20Morgan"))
        XCTAssertEqual(result.attributedString.attribute(.underlineStyle, at: alexRendered.location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)

        let ghostRendered = nsRendered.range(of: "Ghost | Spirit")
        XCTAssertEqual(result.attributedString.attribute(.link, at: ghostRendered.location, effectiveRange: nil) as? URL,
                       URL(string: "doc://wiki/Missing"))
        XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: ghostRendered.location, effectiveRange: nil) as? NSColor,
                       renderer.style.unresolvedLinkColor)
        XCTAssertEqual(result.attributedString.attribute(.underlineStyle, at: ghostRendered.location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle([.single, .patternDot]).rawValue)

        // Edge cases that MUST still split cells when `recognizesWikiLinks == true`:
        let unclosedLine = MarkdownTableLine("| [[a | b |" as NSString, recognizesWikiLinks: true)
        XCTAssertEqual(unclosedLine.cells.map { ("| [[a | b |" as NSString).substring(with: $0) }, ["[[a", "b"])

        let escapedOpenLine = MarkdownTableLine("| \\[[a | b]] |" as NSString, recognizesWikiLinks: true)
        XCTAssertEqual(escapedOpenLine.cells.map { ("| \\[[a | b]] |" as NSString).substring(with: $0) }, ["\\[[a", "b]]"])

        let inlineCodeLine = MarkdownTableLine("| `[[a` | `b]]` |" as NSString, recognizesWikiLinks: true)
        XCTAssertEqual(inlineCodeLine.cells.map { ("| `[[a` | `b]]` |" as NSString).substring(with: $0) }, ["`[[a`", "`b]]`"])
    }

    func testWrappedTableResolvesAndDrawsWikiLinksAndUnresolvedStyling() throws {
        let style = CustomUnresolvedStyle()
        let renderer = MarkdownRenderer()
        renderer.style = style
        renderer.recognizesWikiLinks = true
        renderer.availableTableWidth = 220
        renderer.linkResolver = { target in
            switch target {
            case .wiki(_, let page, _, _):
                let missing = page == "Missing Page"
                return MarkdownResolvedLink(
                    url: URL(string: "doc://wiki/\(page.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page)")!,
                    isUnresolved: missing
                )
            case .standard(let dest):
                return MarkdownResolvedLink(url: URL(string: dest) ?? URL(string: "doc://doc")!, isUnresolved: true)
            }
        }

        let source = """
        | Col1 | Col2 | Col3 | Col4 | Col5 |
        |---|---|---|---|---|
        | [[Alex Morgan|Alex]] | [[Missing Page\\|Ghost]] | [Broken](missing.md) | Longer cell content to trigger wrapping | Tail cell |
        """
        let result = renderer.render(source)
        let table = try XCTUnwrap(result.tableLayouts.first)
        XCTAssertTrue(table.isWrapped)
        let wrapped = try XCTUnwrap(table.wrapped)

        let bodyCells = wrapped.cells.filter { $0.row == 1 }
        XCTAssertEqual(bodyCells.map(\.text.string),
                       ["Alex", "Ghost", "Broken", "Longer cell content to trigger wrapping", "Tail cell"])

        let nsSource = source as NSString
        XCTAssertEqual(nsSource.substring(with: bodyCells[0].sourceRange), "[[Alex Morgan|Alex]]")
        XCTAssertEqual(nsSource.substring(with: bodyCells[1].sourceRange), "[[Missing Page\\|Ghost]]")

        // Resolved wikilink cell
        XCTAssertEqual(bodyCells[0].text.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "doc://wiki/Alex%20Morgan"))
        XCTAssertEqual(bodyCells[0].text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       style.linkColor)
        XCTAssertEqual(bodyCells[0].text.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)

        // Unresolved wikilink and standard link cells
        for cellIndex in [1, 2] {
            XCTAssertNotNil(bodyCells[cellIndex].text.attribute(.link, at: 0, effectiveRange: nil))
            XCTAssertEqual(bodyCells[cellIndex].text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                           style.unresolvedLinkColor)
            XCTAssertEqual(bodyCells[cellIndex].text.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int,
                           NSUnderlineStyle([.single, .patternDot]).rawValue)
        }

        // Exercise WrappedTableLayout.draw dotted-underline path in a bitmap context.
        let width = max(1, Int(ceil(wrapped.size.width)))
        let height = max(1, Int(ceil(wrapped.size.height)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        wrapped.draw(in: ctx, at: .zero, hairlineWidth: 0.5, ruleColor: NSColor.separatorColor.cgColor)
    }

    // MARK: - 6. `linkResolver` & `unresolvedLinkColor` Protocol Default

    func testLinkResolverAndUnresolvedLinkColor() throws {
        // Default protocol extension: the link color at alpha 0.55, resolved when drawn.
        let defaultStyle = DefaultUnresolvedStyle()
        XCTAssertEqual(defaultStyle.unresolvedLinkColor, appearanceColor(defaultStyle.linkColor, alpha: 0.55))

        let customStyle = CustomUnresolvedStyle()
        XCTAssertNotEqual(customStyle.unresolvedLinkColor, customStyle.linkColor.withAlphaComponent(0.55))

        final class SeenBox: @unchecked Sendable {
            var targets: [MarkdownLinkTarget] = []
        }
        let box = SeenBox()

        let renderer = MarkdownRenderer()
        renderer.style = defaultStyle
        renderer.recognizesWikiLinks = true
        renderer.linkResolver = { target in
            box.targets.append(target)
            switch target {
            case .standard(let destination):
                let missing = destination.contains("missing")
                return MarkdownResolvedLink(url: URL(string: "doc://std/\(destination.count)")!, isUnresolved: missing)
            case .wiki(_, let page, let fragment, _):
                if page == "DropMe" { return nil }
                let missing = page == "Ghost"
                let frag = fragment.map { "#\($0)" } ?? ""
                return MarkdownResolvedLink(url: URL(string: "doc://wiki/\(page.isEmpty ? "self" : page)\(frag)")!,
                                            isUnresolved: missing)
            }
        }

        let source = """
        [Doc](path/to/doc.md "Doc Title") and [Spaced](<my folder/missing.md>) and [[wiki/people/Alex.md#Bio|Alex]] and [[Ghost]] and [[#Top]] and [[DropMe]].
        """
        let result = renderer.render(source)
        XCTAssertEqual(result.attributedString.string, "Doc and Spaced and Alex and Ghost and Top and DropMe.")

        XCTAssertEqual(box.targets, [
            .standard(destination: "path/to/doc.md"),
            .standard(destination: "my folder/missing.md"),
            .wiki(raw: "wiki/people/Alex.md#Bio|Alex", target: "wiki/people/Alex.md", fragment: "Bio", alias: "Alex"),
            .wiki(raw: "Ghost", target: "Ghost", fragment: nil, alias: nil),
            .wiki(raw: "#Top", target: "", fragment: "Top", alias: nil),
            .wiki(raw: "DropMe", target: "DropMe", fragment: nil, alias: nil)
        ])

        let ns = result.attributedString.string as NSString
        let dotted = NSUnderlineStyle([.single, .patternDot]).rawValue

        // Resolved standard & wiki links
        for word in ["Doc", "Alex", "Top"] {
            let loc = ns.range(of: word).location
            XCTAssertNotNil(result.attributedString.attribute(.link, at: loc, effectiveRange: nil))
            XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: loc, effectiveRange: nil) as? NSColor,
                           defaultStyle.linkColor)
            XCTAssertEqual(result.attributedString.attribute(.underlineStyle, at: loc, effectiveRange: nil) as? Int,
                           NSUnderlineStyle.single.rawValue)
        }

        // Unresolved standard & wiki links
        for word in ["Spaced", "Ghost"] {
            let loc = ns.range(of: word).location
            XCTAssertNotNil(result.attributedString.attribute(.link, at: loc, effectiveRange: nil))
            XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: loc, effectiveRange: nil) as? NSColor,
                           defaultStyle.unresolvedLinkColor)
            XCTAssertEqual(result.attributedString.attribute(.underlineStyle, at: loc, effectiveRange: nil) as? Int,
                           dotted)
        }

        // `nil` resolver return leaves `.link` unset while keeping HighlightStyler's base link styling.
        let dropLoc = ns.range(of: "DropMe").location
        XCTAssertNil(result.attributedString.attribute(.link, at: dropLoc, effectiveRange: nil))
    }

    // MARK: - 7. Window-Splice & Provisional-State Oracles with `recognizesWikiLinks = true`

    func testWindowSpliceRulesAndOracleWithWikiLinksEnabled() {
        for textMode in [false, true] {
            let settings = HighlightSettings(textMode: textMode, recognizesWikiLinks: true)

            // Deleting `x` in `[x[foo]]` forms `[[foo]]` without `[` or `]` in the deleted text -> `.linkStructure` decline.
            var formOpen = HighlightSpliceModel("Para [x[foo]] end\n\nNext", settings: settings)
            XCTAssertFalse(formOpen.edit(NSRange(location: 6, length: 1), ""))
            XCTAssertEqual(formOpen.declines[.linkStructure], 1)
            XCTAssertTrue(formOpen.assertMatchesFull(self, "forming [[ via middle delete"))

            // Deleting `x` in `[[foo]x]` forms `]]` -> `.linkStructure` decline.
            var formClose = HighlightSpliceModel("Para [[foo]x] end\n\nNext", settings: settings)
            XCTAssertFalse(formClose.edit(NSRange(location: 11, length: 1), ""))
            XCTAssertEqual(formClose.declines[.linkStructure], 1)
            XCTAssertTrue(formClose.assertMatchesFull(self, "forming ]] via middle delete"))

            // `[[foo]]` -> `![[foo]]` (inserting `!` before `[[`) declines via `.linkStructure` and matches full pass.
            var bangInsert = HighlightSpliceModel("Para [[foo]] end\n\nNext", settings: settings)
            XCTAssertFalse(bangInsert.edit(NSRange(location: 5, length: 0), "!"))
            XCTAssertEqual(bangInsert.declines[.linkStructure], 1)
            XCTAssertTrue(bangInsert.assertMatchesFull(self, "wikilink to image embed"))

            // `![[foo]]` -> `[[foo]]` (deleting `!` before `[[`) declines (image hazard) and matches full pass.
            var bangDelete = HighlightSpliceModel("Para ![[foo]] end\n\nNext", settings: settings)
            XCTAssertFalse(bangDelete.edit(NSRange(location: 5, length: 1), ""))
            XCTAssertTrue(bangDelete.assertMatchesFull(self, "image embed to wikilink"))

            // Ordinary edits inside and beside wikilinks DO splice and match full pass!
            var ordinary = HighlightSpliceModel("See [[Alex_Morgan|Alex]] today\n\nNext para", settings: settings)
            XCTAssertTrue(ordinary.edit(NSRange(location: 22, length: 0), "y"), "typing inside alias should splice")
            XCTAssertTrue(ordinary.assertMatchesFull(self, "typing inside alias"))
            XCTAssertTrue(ordinary.edit(NSRange(location: 31, length: 0), "!"), "typing beside wikilink should splice")
            XCTAssertTrue(ordinary.assertMatchesFull(self, "typing beside wikilink"))
        }

        // Random edit oracle across wikilink-rich documents.
        let wikiFragments = [
            "[[Alex Morgan]]", "[[Alex Morgan|Alex]]", "[[foo_bar_baz|label]]",
            "[[Page\\|Alias]]", "[[#Section]]", "![[embed.png]]", "[x[almost]]", "[[almost]y]"
        ]
        var random = WindowRandom(seed: 0x51A_1A01)
        for docIndex in 0..<25 {
            let settings = HighlightSettings(textMode: docIndex % 3 == 2, recognizesWikiLinks: true)
            var lines: [String] = []
            for _ in 0..<random.int(3...8) {
                let parts = (0..<random.int(2...5)).map { _ in
                    random.chance(40) ? random.element(wikiFragments) : random.element(["word", "**bold**", "*it*", "`code`", "[a](b)"])
                }
                lines.append(parts.joined(separator: " "))
            }
            let initial = lines.joined(separator: "\n\n")
            var model = HighlightSpliceModel(initial, settings: settings)
            for step in 0..<16 {
                let desc = model.randomStep(using: &random)
                guard model.assertMatchesFull(self, "wiki random doc \(docIndex) step \(step): \(desc)") else { return }
            }
        }
    }

    func testProvisionalStateHonorsRecognizesWikiLinksEvenWithDefaultTokenizer() {
        let source = "Intro [[Page One|One]]\n\nSecond paragraph"
        let wikiTokenizer = HighlightTokenizer(recognizesWikiLinks: true)
        let styler = HighlightStyler()
        let (presentation, _) = HighlightPresentation.tokenizing(source, with: wikiTokenizer)

        var provisional = HighlightProvisionalState(exact: presentation)
        XCTAssertTrue(provisional.recognizesWikiLinks)

        // Edit the second paragraph to introduce a wikilink while passing a default `HighlightTokenizer()`.
        let range = NSRange(location: (source as NSString).length, length: 0)
        let addition = " with [[Page Two]]"
        let newSource = source + addition
        _ = provisional.edit(range, replacement: addition, newSource: newSource,
                             styling: .highlight(largerHeadings: false),
                             styler: styler, tokenizer: HighlightTokenizer())

        XCTAssertEqual(provisional.tokens.filter { $0.kind == .wikiLink }.count, 2,
                       "Provisional window tokenization must forward state.recognizesWikiLinks")
    }

    // MARK: - 8. Regressions (Whitespace-Only Alias, Marker Image Links, Checked-Task Dimming)

    func testWhitespaceOnlyAliasFallsBackToTargetDisplayRange() throws {
        for raw in ["[[Page|   ]]", "[[Page|\t  ]]", "[[wiki/Page.md|   ]]", "[[Page\\|   ]]"] {
            let link = try XCTUnwrap(MarkdownWikiLink.parse(token: raw as NSString), "Expected valid wikilink for \(raw)")
            XCTAssertNil(link.alias, "Whitespace-only alias must normalize to nil for \(raw)")
            XCTAssertEqual((raw as NSString).substring(with: link.keptRange), "Page",
                           "Whitespace-only alias must fall back to target display range for \(raw)")
        }

        let renderer = MarkdownRenderer()
        renderer.recognizesWikiLinks = true
        let table = "| A | B |\n|---|---|\n| [[Page|   ]] | [[Page\\|   ]] |"
        let rendered = renderer.render(table)
        XCTAssertEqual(rendered.attributedString.string, "\tA\tB\n\tPage\tPage")
    }

    func testMarkerImageLinkAndCheckedTaskDimmingDefaultOffVsOptIn() throws {
        let style = CustomUnresolvedStyle()
        let doc = """
        ![Photo](https://example.com/photo.png)

        - [x] Done [site](https://example.com) and [[Valid]] and [[Missing]] tail
        """

        // 1. Default-off (`!recognizesWikiLinks && linkResolver == nil`):
        //    `.marker` image keeps `style.imageColor` without `.underlineStyle`, and `.dim` dims whole checked task line.
        let defaultRenderer = MarkdownRenderer()
        defaultRenderer.style = style
        let defaultResult = defaultRenderer.render(doc)
        let defaultNS = defaultResult.attributedString.string as NSString
        let defaultPhotoLoc = defaultNS.range(of: "Photo").location
        XCTAssertNotNil(defaultResult.attributedString.attribute(.link, at: defaultPhotoLoc, effectiveRange: nil))
        XCTAssertEqual(defaultResult.attributedString.attribute(.foregroundColor, at: defaultPhotoLoc, effectiveRange: nil) as? NSColor,
                       style.imageColor)
        XCTAssertNil(defaultResult.attributedString.attribute(.underlineStyle, at: defaultPhotoLoc, effectiveRange: nil))

        let defaultSiteLoc = defaultNS.range(of: "site").location
        XCTAssertEqual(defaultResult.attributedString.attribute(.foregroundColor, at: defaultSiteLoc, effectiveRange: nil) as? NSColor,
                       NSColor.secondaryLabelColor)

        // 2. Opt-in (`recognizesWikiLinks == true` / `linkResolver != nil`):
        //    `.marker` image gets `style.linkColor` + single underline, and `.dim` preserves resolved/unresolved link colors!
        let optInRenderer = MarkdownRenderer()
        optInRenderer.style = style
        optInRenderer.recognizesWikiLinks = true
        optInRenderer.linkResolver = { target in
            switch target {
            case .standard(let dest):
                return URL(string: dest).map { MarkdownResolvedLink(url: $0, isUnresolved: false) }
            case .wiki(_, let page, _, _):
                return MarkdownResolvedLink(url: URL(string: "doc://wiki/\(page)")!, isUnresolved: page == "Missing")
            }
        }

        let optInResult = optInRenderer.render(doc)
        let optInNS = optInResult.attributedString.string as NSString
        let optInPhotoLoc = optInNS.range(of: "Photo").location
        XCTAssertEqual(optInResult.attributedString.attribute(.link, at: optInPhotoLoc, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com/photo.png"))
        XCTAssertEqual(optInResult.attributedString.attribute(.foregroundColor, at: optInPhotoLoc, effectiveRange: nil) as? NSColor,
                       style.linkColor)
        XCTAssertEqual(optInResult.attributedString.attribute(.underlineStyle, at: optInPhotoLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)

        let doneLoc = optInNS.range(of: "Done").location
        let tailLoc = optInNS.range(of: "tail").location
        let validLoc = optInNS.range(of: "Valid").location
        let missingLoc = optInNS.range(of: "Missing").location
        XCTAssertEqual(optInResult.attributedString.attribute(.foregroundColor, at: doneLoc, effectiveRange: nil) as? NSColor,
                       NSColor.secondaryLabelColor)
        XCTAssertEqual(optInResult.attributedString.attribute(.foregroundColor, at: tailLoc, effectiveRange: nil) as? NSColor,
                       NSColor.secondaryLabelColor)
        XCTAssertEqual(optInResult.attributedString.attribute(.foregroundColor, at: validLoc, effectiveRange: nil) as? NSColor,
                       style.linkColor)
        XCTAssertEqual(optInResult.attributedString.attribute(.foregroundColor, at: missingLoc, effectiveRange: nil) as? NSColor,
                       style.unresolvedLinkColor)
        XCTAssertEqual(optInResult.attributedString.attribute(.underlineStyle, at: missingLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle([.single, .patternDot]).rawValue)
    }
}
#endif
