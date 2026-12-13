import XCTest
@testable import Torrey

final class FrontmatterPresentationTests: XCTestCase {
    func testTagChipsKeepQuotedLabelsCommasSourcePositionsAndComments() throws {
        for (marker, field) in [("---", "tags: [sample,'design, iOS',📝] # sample"),
                                 ("+++", "tags = ['sample',\"design, iOS\",\"📝\"] # sample")] {
            let source = marker + "\r\n" + field + "\r\n" + marker + "\r\n# Body"
            let renderer = MarkdownRenderer()
            renderer.frontmatterPresentation = .expanded
            let result = renderer.render(source)
            let ns = result.attributedString.string as NSString
            XCTAssertEqual(result.frontmatterTagRanges.map { ns.substring(with: $0) }, ["sample", "design, iOS", "📝"])
            XCTAssertTrue(ns.hasSuffix("Body"))
            for tag in result.frontmatterTagRanges {
                XCTAssertEqual(result.positionMap.sourceRange(fromRendered: tag), tag)
            }
            let opening = ns.range(of: "[").location
            XCTAssertEqual(result.attributedString.attribute(.foregroundColor, at: opening, effectiveRange: nil) as? PlatformColor, .clear)
            let comment = ns.range(of: "# sample").location
            XCTAssertNotEqual(result.attributedString.attribute(.foregroundColor, at: comment, effectiveRange: nil) as? PlatformColor, .clear)
            let line = try XCTUnwrap(MarkdownFrontmatter.editingLine(in: source, at: opening, prefix: MarkdownFrontmatter.prefixRange(in: source)))
            let raw = renderer.render(source, editingBlockRange: line)
            XCTAssertTrue(raw.frontmatterTagRanges.isEmpty)
            XCTAssertNotEqual(raw.attributedString.attribute(.foregroundColor, at: opening, effectiveRange: nil) as? PlatformColor, .clear)
            XCTAssertEqual(raw.attributedString.string, result.attributedString.string)
            for presentation in [FrontmatterPresentation.source, .collapsed] {
                renderer.frontmatterPresentation = presentation
                XCTAssertTrue(renderer.render(source).frontmatterTagRanges.isEmpty)
            }
        }
    }

    func testYAMLBlockTagLinesRevealIndividuallyAndSupportPlainScalars() throws {
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        for indent in ["", "  "] {
            let source = "---\ntags: # topics\n" + indent + "- one\n# comment\n" + indent + "- 'two words'\ntitle: x\n---"
            let ns = source as NSString
            let result = renderer.render(source)
            XCTAssertEqual(result.frontmatterTagRanges.map { ns.substring(with: $0) }, ["one", "two words"])
            let first = try XCTUnwrap(result.frontmatterTagRanges.first)
            let prefix = MarkdownFrontmatter.prefixRange(in: source)
            let editing = MarkdownFrontmatter.editingLine(in: source, at: first.location, prefix: prefix)
            XCTAssertEqual(renderer.render(source, editingBlockRange: editing).frontmatterTagRanges, Array(result.frontmatterTagRanges.dropFirst()))
        }
        let simple = "---\ntitle: \"Quoted # title\" # note\ncategory: [one, two] # grouping\ntags: café\n---"
        XCTAssertEqual(renderer.render(simple).frontmatterTagRanges, [(simple as NSString).range(of: "café")])
    }

    func testComplexOrNestedFrontmatterTagsStayLiteral() {
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        let examples = [
            "---\nother:\n  tags: [x]\n---",
            "---\nnote: |\n  tags: [x]\n---",
            "---\ntags: [x, {nested: y}]\n---",
            "---\ntags: [x, \"unclosed]\n---",
            "---\ntags:\n  - one\n  - key: subvalue\n---",
            "---\ntags:\n  - one\n    continued\n---",
            "---\ntags: hello, world\n---",
            "+++\n[publication]\ntags = ['private']\n+++",
            "+++\ndoc = \"\"\"\ntags = ['inside a string']\n\"\"\"\n+++",
            "+++\ntags = [\"x\", 27]\n+++",
            "---\ntitle: a\n---\n```yaml\ntags: [not-metadata]\n```"
        ]
        for source in examples {
            let result = renderer.render(source)
            XCTAssertTrue(result.frontmatterTagRanges.isEmpty, source)
        }
    }

    func testRulesReplaceOnlyOuterDelimitersAndKeepSourcePositions() throws {
        let renderer = MarkdownRenderer()
        for marker in ["---", "+++"] {
            let opening = "  " + marker
            let closing = opening + " "
            let fields = "\r\n  title: 📝\r\n    " + marker + "\r\n"
            let source = opening + fields + closing + "\r\n# Body"
            let first = NSRange(location: 0, length: opening.utf16.count)
            let last = NSRange(location: (opening + fields).utf16.count, length: closing.utf16.count)
            let prefix = try XCTUnwrap(MarkdownFrontmatter.prefixRange(in: source))
            renderer.frontmatterPresentation = .expanded
            let rendered = renderer.render(source)
            XCTAssertEqual(rendered.frontmatterRuleRanges, [first, last])
            for rule in rendered.frontmatterRuleRanges {
                XCTAssertEqual(rendered.attributedString.attribute(.foregroundColor, at: rule.location, effectiveRange: nil) as? PlatformColor, .clear)
                XCTAssertEqual(rendered.positionMap.sourceRange(fromRendered: rule), rule)
                XCTAssertEqual(MarkdownFrontmatter.editingDelimiter(in: source, at: NSMaxRange(rule), prefix: prefix), rule)
                let editing = renderer.render(source, editingBlockRange: rule)
                XCTAssertEqual(editing.frontmatterRuleRanges, rule == first ? [last] : [first])
                XCTAssertNotEqual(editing.attributedString.attribute(.foregroundColor, at: rule.location, effectiveRange: nil) as? PlatformColor, .clear)
            }
            for position in [first.length + 2, NSMaxRange(prefix)] {
                XCTAssertNil(MarkdownFrontmatter.editingDelimiter(in: source, at: position, prefix: prefix))
            }
            renderer.frontmatterPresentation = .collapsed
            XCTAssertTrue(renderer.render(source).frontmatterRuleRanges.isEmpty)
            renderer.frontmatterPresentation = .source
            XCTAssertTrue(renderer.render(source).frontmatterRuleRanges.isEmpty)
        }
    }

    func testExpandedMetadataKeepsLiteralValuesAndStylesFields() throws {
        let metadata = "---\ntitle: '🌊 **literal**'\ndetails:\n  author: Jane\n  sources:\n    - name: Book\n      citation: |- # quoted text\n        not-a-key: literal\nnote: |\n  ---\n  example: code\n  ```\n---\n"
        let source = metadata + "# Body\n![Photo](photos/pic.png)"
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        let result = renderer.render(source)
        let display = result.attributedString
        XCTAssertTrue(display.string.hasPrefix(metadata + "Body\n"))
        XCTAssertEqual(result.images.map(\.reference.destination), ["photos/pic.png"])
        XCTAssertEqual(result.positionMap.hiddenSourcePrefixLength, 0)
        let key = (source as NSString).range(of: "title")
        let literal = (source as NSString).range(of: "🌊 **literal**")
        XCTAssertEqual(result.positionMap.sourceRange(fromRendered: literal), literal)
        let keyColor = try XCTUnwrap(display.attribute(.foregroundColor, at: key.location, effectiveRange: nil) as? PlatformColor)
        let valueColor = try XCTUnwrap(display.attribute(.foregroundColor, at: literal.location, effectiveRange: nil) as? PlatformColor)
        XCTAssertNotEqual(keyColor, valueColor)
        for name in ["author:", "sources:", "name:", "citation:"] {
            let nested = (source as NSString).range(of: name)
            XCTAssertEqual(display.attribute(.foregroundColor, at: nested.location, effectiveRange: nil) as? PlatformColor, keyColor)
        }
        let quoted = (source as NSString).range(of: "not-a-key:")
        XCTAssertEqual(display.attribute(.foregroundColor, at: quoted.location, effectiveRange: nil) as? PlatformColor, valueColor)
        let scalar = (source as NSString).range(of: "example:")
        XCTAssertEqual(display.attribute(.foregroundColor, at: scalar.location, effectiveRange: nil) as? PlatformColor, valueColor)
    }

    func testTOMLKeysAndSectionsAreDistinctFromValues() throws {
        let source = "+++\n[build]\nrelease.name = \"Example\"\n+++\n**Body**"
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        renderer.headerSizes = false
        let display = renderer.render(source).attributedString
        XCTAssertEqual(display.string, "+++\n[build]\nrelease.name = \"Example\"\n+++\nBody")
        let ns = source as NSString
        func color(at text: String) -> PlatformColor? {
            display.attribute(.foregroundColor, at: ns.range(of: text).location, effectiveRange: nil) as? PlatformColor
        }
        XCTAssertEqual(color(at: "[build]"), color(at: "release.name"))
        XCTAssertNotEqual(color(at: "release.name"), color(at: "\"Example\""))
    }

    func testCollapsedBodyMappingProtectsMetadataForSelectionAndClipboard() throws {
        let metadata = "---\r\ntitle: 🌊\r\n---\r\n"
        let source = metadata + "# Body\n**next**"
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .collapsed
        let result = renderer.render(source, blockImages: true)
        let display = result.attributedString.string as NSString
        XCTAssertEqual(display as String, "Body\nnext")
        let prefix = try XCTUnwrap(MarkdownFrontmatter.prefixRange(in: source))
        XCTAssertEqual(prefix.length, metadata.utf16.count)
        let map = result.positionMap
        XCTAssertEqual(map.hiddenSourcePrefixLength, prefix.length)
        XCTAssertEqual(map.renderedPosition(fromSource: prefix.length - 3), 0)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0), prefix.length + 2)
        XCTAssertEqual(map.sourcePosition(fromRendered: 0, upstream: true), prefix.length)
        XCTAssertEqual(map.clipboardSourceRange(for: NSRange(location: 0, length: display.length), in: display),
                       NSRange(location: prefix.length, length: "# Body\n**next**".utf16.count))
        XCTAssertEqual(map.clipboardSourceRange(for: NSRange(location: 0, length: 0), in: display, pasting: "new\n").location, prefix.length)
        let body = display.range(of: "Body")
        XCTAssertEqual(map.sourceRange(fromRendered: body), (source as NSString).range(of: "Body"))
    }

    func testEmptyBodyInsertionAndRawBlockBoundaries() throws {
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .collapsed
        for suffix in ["", "\n", "\r\n"] {
            let source = "+++\ntitle = \"🚀\"\n+++" + suffix
            let prefix = try XCTUnwrap(MarkdownFrontmatter.prefixRange(in: source))
            let result = renderer.render(source, editingBlockRange: prefix)
            XCTAssertEqual(result.attributedString.string, "")
            XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: 0), source.utf16.count)
            XCTAssertEqual(MarkdownFrontmatter.needsBodySeparator(in: source, after: prefix), suffix.isEmpty)
            XCTAssertNil(MarkdownFrontmatter.bodyEditingBlock(prefix, after: prefix))
        }
        let source = "+++\ntitle = 'a'\n+++\n# Body"
        let whole = NSRange(location: 0, length: source.utf16.count)
        XCTAssertEqual(renderer.render(source, editingBlockRange: whole).attributedString.string, "# Body")
        XCTAssertFalse(MarkdownFrontmatter.needsBodySeparator(in: source, after: MarkdownFrontmatter.prefixRange(in: source)))
    }

    func testOrdinaryDocumentsAndHostsWithMetadataDisabledKeepTheirPresentation() {
        let renderer = MarkdownRenderer()
        for source in ["---\nunfinished\n# Body", "# Intro\n---\ntitle: Nope\n---\n# Body"] {
            renderer.frontmatterPresentation = .source
            let baseline = renderer.render(source).attributedString.string
            renderer.frontmatterPresentation = .collapsed
            XCTAssertEqual(renderer.render(source).attributedString.string, baseline)
            XCTAssertNil(MarkdownFrontmatter.prefixRange(in: source))
        }
        let source = "---\ntitle: Test\n---\n# Body"
        renderer.recognizesFrontmatter = false
        let result = renderer.render(source)
        XCTAssertEqual(result.positionMap.hiddenSourcePrefixLength, 0)
        XCTAssertTrue(result.attributedString.string.contains("title: Test"))
    }

    func testFrontmatterAlwaysUsesConfiguredMonospaceFontInHighlightAndRender() throws {
        let source = "---\ntitle: Note\ntags: [work, swift]\n---\nPlain body"
        let nsSource = source as NSString

        let styler = HighlightStyler()
        styler.baseFontSize = 15
        styler.fontFamily = .sf
        styler.monospaceFontFamily = .sfMono
        let highlighted = NSMutableAttributedString(string: source)
        styler.apply(HighlightTokenizer().tokens(in: source), to: highlighted)

        let expectedMonoRegular = FontFamily.sfMono.font(ofSize: 15, weight: .regular)
        let expectedMonoSemibold = FontFamily.sfMono.font(ofSize: 15, weight: .semibold)
        let expectedBody = FontFamily.sf.font(ofSize: 15, weight: .regular)

        for snippet in ["---", "title", "Note", "work"] {
            let loc = nsSource.range(of: snippet).location
            let font = try XCTUnwrap(highlighted.attribute(.font, at: loc, effectiveRange: nil) as? PlatformFont)
            XCTAssertEqual(font, expectedMonoRegular, "Highlight frontmatter \(snippet)")
        }
        let bodyLoc = nsSource.range(of: "Plain body").location
        XCTAssertEqual(highlighted.attribute(.font, at: bodyLoc, effectiveRange: nil) as? PlatformFont, expectedBody)

        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 15
        renderer.fontFamily = .sf
        renderer.monospaceFontFamily = .sfMono
        renderer.frontmatterPresentation = .expanded
        let expanded = renderer.render(source).attributedString
        let nsExpanded = expanded.string as NSString

        XCTAssertEqual(expanded.attribute(.font, at: nsExpanded.range(of: "title").location, effectiveRange: nil) as? PlatformFont,
                       expectedMonoSemibold)
        XCTAssertEqual(expanded.attribute(.font, at: nsExpanded.range(of: "Note").location, effectiveRange: nil) as? PlatformFont,
                       expectedMonoRegular)
        XCTAssertEqual(expanded.attribute(.font, at: nsExpanded.range(of: "work").location, effectiveRange: nil) as? PlatformFont,
                       expectedMonoRegular)
        XCTAssertEqual(expanded.attribute(.font, at: nsExpanded.range(of: "Plain body").location, effectiveRange: nil) as? PlatformFont,
                       expectedBody)

        renderer.frontmatterPresentation = .source
        let sourceRendered = renderer.render(source).attributedString
        let nsSourceRendered = sourceRendered.string as NSString
        XCTAssertEqual(sourceRendered.attribute(.font, at: nsSourceRendered.range(of: "title").location, effectiveRange: nil) as? PlatformFont,
                       expectedMonoRegular)
        XCTAssertEqual(sourceRendered.attribute(.font, at: nsSourceRendered.range(of: "Plain body").location, effectiveRange: nil) as? PlatformFont,
                       expectedBody)
    }
}
