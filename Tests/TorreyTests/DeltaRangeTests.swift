import Foundation
import Testing
@testable import Torrey

@Suite("Delta source ranges")
@MainActor
struct DeltaRangeTests {
    @Test(arguments: [
        "![x](p.jpg)\\\n![x](p.jpg)", "Caption\\\n![x](p.jpg)",
        "![x](p.jpg)\\\n![x](p.jpg)\\\n![x](p.jpg)",
        "> Caption\\\n> ![x](p.jpg)", "- Caption\\\n  ![x](p.jpg)",
        "Caption\\\r\n   ![x](p.jpg)", "Caption\\\nline\n   ![x](p.jpg)",
        ">\t- one\n>\t  ![x](p.jpg)", ">\t1. one\n>\t   ![x](p.jpg)", " >\t- one\n >\t  ![x](p.jpg)",
        "[r]: /u\n![x](p.jpg)", "[r]: /u \"title\"\n![x](p.jpg)",
        "[r]: /u\n  \"title\"\n![x](p.jpg)", "[r]: /u\n[s]: /v\n![x](p.jpg)",
        "- [r]: /u\n  ![x](p.jpg)", "[long\nlabel]: /u\n![x](p.jpg)", "> [r]: /u\n> ![x](p.jpg)",
        "one `code\\\nmore` then\n![x](p.jpg)", "one <span\\\nclass=a> then\n![x](p.jpg)",
        "one <span\\\n title=\"![x](p.jpg)\"> after", "\\\n\n![x](p.jpg)",
        "\\\n---\n\n![x](p.jpg)", "![x](p.jpg)\\\n\\\n\n![x](p.jpg)"
    ])
    func imageRanges(_ source: String) {
        let images = MarkdownImageParser.references(in: source)
        #expect(images.count == source.components(separatedBy: "![x](p.jpg)").count - 1)
        #expect(HighlightTokenizer().tokens(in: source).filter { $0.kind == .image }.map(\.range) == images.map(\.sourceRange))
        let rendered = MarkdownRenderer().render(source, imageRendering: { _ in .placeholder })
        #expect(rendered.images.count == images.count)
        #expect(!rendered.attributedString.string.contains("jpg)"))
        for image in images {
            #expect((source as NSString).substring(with: image.sourceRange) == "![x](p.jpg)")
        }
    }

    @Test("Hard breaks retain source and rendered photo positions", arguments:
        ["\\\n", "  \n", "\\\r\n", "  \r\n"].flatMap { separator in
            ["", "> ", "- ", ">\t- ", " >\t1. "].map { prefix in
                let continuation = prefix.replacingOccurrences(of: "- ", with: "  ").replacingOccurrences(of: "1. ", with: "   ")
                return prefix + "![🌿](p.jpg)" + separator + continuation + "![🌿](p.jpg)" + separator + continuation + "![🌿](p.jpg)"
            }
        }
    )
    func hardBreaks(_ source: String) {
        let references = MarkdownImageParser.references(in: source)
        #expect(references.count == 3)
        #expect(references.allSatisfy { (source as NSString).substring(with: $0.sourceRange) == "![🌿](p.jpg)" })
        #expect(references.allSatisfy { $0.altText == "🌿" && $0.destination == "p.jpg" })
        #expect(references.map(\.isStandalone) == Array(repeating: source.hasPrefix("!"), count: 3))
        #expect(HighlightTokenizer().tokens(in: source).filter { $0.kind == .image }.map(\.range) == references.map(\.sourceRange))
        let rendered = MarkdownRenderer().render(source, imageRendering: { _ in .placeholder })
        #expect(rendered.images.count == 3)
        #expect(rendered.images.allSatisfy { (rendered.attributedString.string as NSString).substring(with: $0.range) == "\u{FFFC}" })
        #expect(!rendered.attributedString.string.contains("jpg)"))
    }

    @Test("Position repair preserves image metadata and literal recognition", arguments: [
        "[p]: <photo%20one.jpg>\n![A &amp; B][p]\\\n![A &amp; B][p]",
        "![A &amp; B](photo%20one.jpg)\\\n![A &amp; B](photo%20one.jpg)",
        "`![literal](no.jpg)\\\nmore`\n![A &amp; B](photo%20one.jpg)",
        "```\n![literal](no.jpg)\\\n```\n\n![A &amp; B](photo%20one.jpg)\\\nwords",
        "<!--\n![literal](no.jpg)\\\n-->\n\n![A &amp; B](photo%20one.jpg)\\\nwords"
    ])
    func semanticAuthority(_ source: String) {
        let references = MarkdownImageParser.references(in: source)
        #expect(references.count == source.components(separatedBy: "![A &amp; B]").count - 1)
        #expect(references.allSatisfy { $0.destination == "photo%20one.jpg" && $0.altText == "A & B" })
        #expect(references.allSatisfy { (source as NSString).substring(with: $0.sourceRange).hasPrefix("![A &amp; B]") })
    }

    @Test(arguments: ["<span\n   class=a>", "one <span\n   class=a> after", "> one <span\n>   class=a> after"])
    func htmlRanges(_ source: String) throws {
        let range = try #require(MarkdownImageParser.literalRanges(in: source).first)
        #expect((source as NSString).substring(with: range).hasSuffix(">"))
    }

    @Test("Position repair never assigns another image's range")
    func changedReferenceRecognition() {
        let source = "[a\\ b]: a.jpg\n![a\\\nb] ![c](c.jpg)"
        let references = MarkdownImageParser.references(in: source)
        // Quoting the hard break changes the first reference's resolution in
        // the position-only parse. It must not borrow the later image's range.
        #expect(references.map(\.destination) == ["c.jpg"])
        #expect(references.map { (source as NSString).substring(with: $0.sourceRange) } == ["![c](c.jpg)"])
    }

    @Test("Backslash breaks inside image alt text retain recognition and positions", arguments: [
        "![Our cabin\\\nwinter](cabin.jpg)",
        "![first](a.jpg)\\\n![Our cabin\\\nwinter](cabin.jpg)\\\n![last](z.jpg)",
        "> ![Our cabin\\\n> winter](cabin.jpg)",
        "[![Our cabin\\\nwinter](cabin.jpg)](https://example.com)",
        "[r]: cabin.jpg\n![Our cabin\\\nwinter][r]",
        "![Our cabin\\\r\nwinter](cabin.jpg)",
        "![🌿 cabin\\\nwinter](cabin.jpg)"
    ])
    func altTextHardBreaks(_ source: String) throws {
        let references = MarkdownImageParser.references(in: source)
        let expectedCount = source.contains("![first]") ? 3 : 1
        #expect(references.count == expectedCount)
        let cabin = try #require(references.first { $0.destination == "cabin.jpg" })
        let start = (source as NSString).range(of: source.contains("🌿") ? "![🌿" : "![Our").location
        let ending = (source as NSString).range(of: source.contains("[r]:") ? "][r]" : "](cabin.jpg)")
        #expect(cabin.sourceRange == NSRange(location: start, length: NSMaxRange(ending) - start))
        #expect(cabin.altText == (source.contains("🌿") ? "🌿 cabin\nwinter" : "Our cabin\nwinter"))
        #expect(HighlightTokenizer().tokens(in: source).filter { $0.kind == .image }.map(\.range) == references.map(\.sourceRange))
        let rendered = MarkdownRenderer().render(source, imageRendering: { _ in .placeholder })
        #expect(rendered.images.count == expectedCount)
        let visible = MarkdownRenderer().render(source, imageRendering: { _ in .source })
        for image in visible.images {
            #expect((visible.attributedString.string as NSString).substring(with: image.range) == (source as NSString).substring(with: image.reference.sourceRange))
        }
        #expect(rendered.images.allSatisfy { (rendered.attributedString.string as NSString).substring(with: $0.range) == "\u{FFFC}" })
    }

    @Test("An ambiguous matching group never borrows a later image's position", arguments: ["c", "a\\ b"])
    func ambiguousDestinationGroup(_ alt: String) {
        let source = "[a\\ b]: shared.jpg\n![a\\\nb] ![\(alt)](shared.jpg) ![later](later.jpg)"
        let references = MarkdownImageParser.references(in: source)
        let expected = alt == "c" ? ["![c](shared.jpg)", "![later](later.jpg)"] : ["![later](later.jpg)"]
        #expect(references.map(\.destination) == (alt == "c" ? ["shared.jpg", "later.jpg"] : ["later.jpg"]))
        #expect(references.map { (source as NSString).substring(with: $0.sourceRange) } == expected)
    }

    @Test("Quote tails after multiline images preserve all output ranges", arguments: [
        "> ![Our cabin\\\n> winter](cabin.jpg) after\n> next line",
        "> ![x\n> y](p.jpg) tail\n> next line"
    ])
    func multilineQuoteTails(_ source: String) throws {
        let reference = try #require(MarkdownImageParser.references(in: source).first)
        let expression = (source as NSString).substring(with: reference.sourceRange)
        let tail = source.contains(" after") ? " after next line" : " tail next line"
        for mode in [MarkdownRenderer.ImageRendering.placeholder, .source, .marker] {
            let imageText: String
            switch mode {
            case .placeholder: imageText = "\u{FFFC}"
            case .source: imageText = source.contains("\\\n") ? expression : expression.replacingOccurrences(of: "\n", with: " ")
            case .marker: imageText = "🖼 " + reference.altText
            }
            let result = MarkdownRenderer().render(source, imageRendering: { _ in mode })
            let image = try #require(result.images.first)
            let rendered = result.attributedString.string as NSString
            #expect(result.images.count == 1)
            #expect(rendered as String == imageText + tail)
            #expect(image.range == NSRange(location: 0, length: (imageText as NSString).length))
            #expect(result.positionMap.renderedPosition(fromSource: (source as NSString).length) == rendered.length)
            #expect(result.positionMap.sourcePosition(fromRendered: rendered.length) == (source as NSString).length)
            for word in [source.contains(" after") ? "after" : "tail", "next line"] {
                let original = (source as NSString).range(of: word)
                let visible = rendered.range(of: word)
                for offset in 0...original.length {
                    #expect(result.positionMap.renderedPosition(fromSource: original.location + offset) == visible.location + offset)
                    #expect(result.positionMap.sourcePosition(fromRendered: visible.location + offset) == original.location + offset)
                }
            }
        }
    }

    @Test("Position repair cannot exchange lost and gained references to one destination")
    func exchangedReferenceRecognition() {
        let source = "[a\\ b]: x.jpg\n[c\\\\ d]: x.jpg\n![a\\\nb] ![c\\\nd] tail\n\n![later](later.jpg)"
        let references = MarkdownImageParser.references(in: source)
        #expect(references.map(\.destination) == ["later.jpg"])
        #expect(references.map { (source as NSString).substring(with: $0.sourceRange) } == ["![later](later.jpg)"])
        let rendered = MarkdownRenderer().render(source, imageRendering: { _ in .placeholder })
        #expect(rendered.images.count == 1)
        #expect(rendered.attributedString.string.contains("![c"))
    }

    @Test("Definitions before setext headings retain exact image ranges", arguments: [
        "[r]: /u\n![x](p.jpg)\n===", "[r]: /u\n![x](p.jpg)\n---",
        "> [r]: /u\n> ![x](p.jpg)\n> ===", "- [r]: /u\n  ![x](p.jpg)\n  ==="
    ])
    func setextDefinitions(_ source: String) {
        imageRanges(source)
    }

    @Test("Definition lookahead preserves valid labels and ordinary bracket prose")
    func boundedDefinitionLookahead() {
        let sources: [String] = [
            "[link](u) words\n![x](p.jpg)",
            "[r]: /u\n[link](u) words\n![x](p.jpg)",
            "[r]: /u\n[s]: /v\n  \"a multiline\n  title\"\n![x](p.jpg)",
            "[escaped\\]label]: /u\n![x](p.jpg)",
            "[" + String(repeating: "a", count: 999) + "]: /u\n![x](p.jpg)",
            "[" + String(repeating: "a", count: 1000) + "]: /u\n![x](p.jpg)",
            "[" + String(repeating: "a", count: 1001) + "]: /u\n![x](p.jpg)",
            "[" + String(repeating: "a\r\n", count: 499) + "a]: /u\r\n![x](p.jpg)",
            "[" + String(repeating: "🌿", count: 249) + "aaa]: /u\n![x](p.jpg)",
            "[" + String(repeating: "a\n", count: 1000) + "![x](p.jpg)"
        ]
        for source in sources { imageRanges(source) }
    }
}
