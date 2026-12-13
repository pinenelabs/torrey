import Foundation
import Testing
@testable import Torrey
@testable import TorreySyntax

@Suite("Image references and rendering")
@MainActor
struct MarkdownImageTests {
    @Test("Image examples remain literal", arguments: [
        "`![x](p.jpg)`", "``![x](p.jpg)``", "    ![x](p.jpg)", "\t![x](p.jpg)",
        "\\![x](p.jpg)", "```\n![x](p.jpg)\n```", "```\n![x](p.jpg)",
        "   ```\n![x](p.jpg)\n   ```", "```\n![x](p.jpg)\n````", "~~~\n![x](p.jpg)\n~~~",
        "> ```\n> ![x](p.jpg)\n> ```", "- ```\n  ![x](p.jpg)\n  ```",
        "<!-- ![x](p.jpg) -->", "---\nphoto: ![x](p.jpg)\n---", "![[p.jpg]]"
    ])
    func literalExamples(source: String) {
        #expect(MarkdownImageParser.references(in: source).isEmpty)
        #expect(!HighlightTokenizer().tokens(in: source).contains { $0.kind == .image })
        #expect(MarkdownRenderer().render(source).images.isEmpty)
    }

    @Test("Image syntax in code retains its alt markup and line breaks", arguments: [
        "```\n![**x**](p.jpg)\nsecond line", "    ![**x**](p.jpg)\n    second line",
        "   ```\n![**x**](p.jpg)\nsecond line\n   ````", "`![**x**](p.jpg)`"
    ])
    func literalContent(source: String) {
        let result = MarkdownRenderer().render(source)
        #expect(result.attributedString.string.contains("![**x**](p.jpg)"))
        if source.contains("second line") { #expect(result.attributedString.string.contains("\n")) }
    }

    @Test("Destinations retain percent escapes and parse balanced syntax", arguments: [
        ("![x](<Lake Powell (1).jpg>)", "Lake Powell (1).jpg"),
        ("![x](Lake%20Powell%20%281%29.jpg)", "Lake%20Powell%20%281%29.jpg"),
        ("![x](photo%2520.jpg)", "photo%2520.jpg"),
        ("![x](p.jpg \"A title\")", "p.jpg"),
        ("![x](p(1).jpg)", "p(1).jpg"),
        ("![x](p\\(1\\).jpg)", "p(1).jpg"),
        ("![x](a&amp;b.jpg)", "a&b.jpg"),
        ("![x](./p.jpg)", "./p.jpg")
    ])
    func destinations(example: (String, String)) throws {
        let reference = try #require(MarkdownImageParser.references(in: example.0).first)
        #expect(reference.destination == example.1)
        #expect(reference.sourceRange == NSRange(location: 0, length: (example.0 as NSString).length))
        #expect(reference.isStandalone)
    }

    @Test("UTF-8 parser positions map to original UTF-16, including CRLF")
    func unicodePositions() throws {
        let source = "🌿 café\r\n\r\n![湖](湖.jpg)\r\n\r\nAfter"
        let reference = try #require(MarkdownImageParser.references(in: source).first)
        #expect(reference.sourceRange == (source as NSString).range(of: "![湖](湖.jpg)"))
        #expect(reference.altText == "湖")
        #expect(reference.destination == "湖.jpg")
        #expect(reference.isStandalone)
    }

    @Test("Unsupported contexts stay distinguishable", arguments: [
        "Before ![x](p.jpg) after", "- ![x](p.jpg)", "> ![x](p.jpg)",
        "| Photo |\n| --- |\n| ![x](p.jpg) |", "[![x](p.jpg)](https://example.com)",
        "![x](p.jpg)\nA caption without a blank line", "![x](p.jpg) ![y](q.jpg)"
    ])
    func unsupportedPlacement(source: String) {
        let references = MarkdownImageParser.references(in: source)
        #expect(!references.isEmpty)
        #expect(references.allSatisfy { !$0.isStandalone })
    }

    @Test("Own-line photos remain distinguishable beside prose", arguments: [
        "Before\n![Lake](p.jpg)", "![Lake](p.jpg)\nAfter",
        "Before\n![Lake](p.jpg)\nAfter", "🌿 Before\r\n![Lake](p.jpg)\r\nAfter",
        "Before\n![Lake](p.jpg)\nAfter\n![](q.jpg)\nEnd"
    ])
    func ownLineBesideProse(_ source: String) throws {
        let references = MarkdownImageParser.references(in: source)
        #expect(!references.isEmpty)
        #expect(references.allSatisfy { $0.isTopLevelImageLine })
        #expect(references.allSatisfy { !$0.isStandalone })
        let result = MarkdownRenderer().render(source) { $0.isTopLevelImageLine ? .placeholder : .source }
        #expect(!result.attributedString.string.contains("!["))
        let rendered = result.attributedString.string as NSString
        for image in result.images {
            #expect(image.rendering == .placeholder)
            #expect(rendered.substring(with: image.range) == "\u{FFFC}")
            #expect(result.positionMap.renderedRange(fromSource: image.reference.sourceRange) == image.range)
            if image.range.location > 0 { #expect(rendered.character(at: image.range.location - 1) == 10) }
            if NSMaxRange(image.range) < rendered.length {
                #expect([10, 13].contains(Int(rendered.character(at: NSMaxRange(image.range)))))
            }
        }
        for word in ["Before", "After", "End"] {
            let original = (source as NSString).range(of: word)
            if original.location != NSNotFound {
                #expect(result.positionMap.renderedRange(fromSource: original) == rendered.range(of: word))
            }
        }
    }

    @Test("Own-line presentation excludes nested and sentence images", arguments: [
        "Before ![x](p.jpg) after", "- ![x](p.jpg)", "> ![x](p.jpg)",
        "| Photo |\n| --- |\n| ![x](p.jpg) |", "[![x](p.jpg)](https://example.com)",
        "![x](p.jpg) ![y](q.jpg)", "*![x](p.jpg)*", "- Text\n  ![x](p.jpg)"
    ])
    func ownLineExclusions(_ source: String) {
        let references = MarkdownImageParser.references(in: source)
        #expect(!references.isEmpty)
        #expect(references.allSatisfy { !$0.isTopLevelImageLine })
    }

    @Test("Repeated standalone photos retain each occurrence and source order")
    func repeatedImages() {
        let references = MarkdownImageParser.references(in: "![](a.jpg)\n![](b.jpg)\n\n![](a.jpg)")
        #expect(references.map(\.destination) == ["a.jpg", "b.jpg", "a.jpg"])
        #expect(references.allSatisfy { $0.isStandalone })
    }

    @Test("Placeholder insertion preserves image, decoration, and selection ranges")
    func placeholders() throws {
        let source = "# Title\n\n![**Lake**](<Lake (1).jpg>)\n![](two.jpg)\n\n> A quote\n\n```\n![code](literal.jpg)\n```\n\n- [ ] Task\n\n| A | B |\n| --- | --- |\n| 1 | 2 |"
        let result = MarkdownRenderer().render(source, imageRendering: { $0.isStandalone ? .placeholder : .source })
        #expect(result.images.count == 2)
        #expect(result.attributedString.string.contains("\u{FFFC}\n\u{FFFC}"))
        #expect(result.attributedString.string.contains("![code](literal.jpg)"))
        #expect(result.images[0].reference.altText == "Lake")
        for image in result.images {
            #expect(image.range.length == 1)
            #expect((result.attributedString.string as NSString).substring(with: image.range) == "\u{FFFC}")
            #expect(result.positionMap.renderedRange(fromSource: image.reference.sourceRange) == image.range)
        }
        for range in result.codeBlockRanges + result.blockquoteBars.map(\.range)
            + result.taskItems.map(\.checkboxRange) + result.tableLayouts.map(\.fullRange) {
            #expect(range.location >= 0 && NSMaxRange(range) <= result.attributedString.length)
        }
        let taskLocation = (source as NSString).range(of: "Task").location
        let renderedLocation = result.positionMap.renderedPosition(fromSource: taskLocation)
        #expect((result.attributedString.string as NSString).substring(with: NSRange(location: renderedLocation, length: 4)) == "Task")
    }

    @Test("Source rendering keeps image syntax and default rendering remains a linked marker")
    func sourceAndDefault() throws {
        let source = "![**Lake**](<Lake (1).jpg> \"title\")"
        let literal = MarkdownRenderer().render(source, imageRendering: { _ in .source })
        #expect(literal.attributedString.string == source)
        let marker = MarkdownRenderer().render(source)
        #expect(marker.attributedString.string == "🖼 Lake")
        #expect(marker.images.count == 1)
    }

    /// A code span in the alt text once threw NSRangeException: it was stripped
    /// inside the image's placeholder too, and the map placed the image past
    /// the text's end.
    @Test("A placeholder image owns the code spans in its alt text", arguments: [
        "![a `code` b](p.png)", "Before ![a `code` b](p.png) after `x`", "> ![a `c`\n> b](p.jpg) tail",
        "| ![a `b`](p.png) | x |\n|---|---|\n| `y` | z |", "**![a `b`](p.png)** and ![`c`](q.png)"
    ])
    func placeholderWithCodeSpanInAltText(source: String) {
        for blockImages in [false, true] {
            let result = MarkdownRenderer().render(source, blockImages: blockImages, imageRendering: { _ in .placeholder })
            let rendered = result.attributedString.string as NSString
            #expect(!result.images.isEmpty)
            #expect(result.positionMap.renderedPosition(fromSource: (source as NSString).length) == rendered.length)
            for image in result.images {
                #expect(image.range.length == 1)
                #expect(image.range.location != NSNotFound && NSMaxRange(image.range) <= rendered.length)
                if image.range.location != NSNotFound, NSMaxRange(image.range) <= rendered.length {
                    #expect(rendered.substring(with: image.range) == "\u{FFFC}")
                }
                if !blockImages {
                    #expect(result.positionMap.renderedRange(fromSource: image.reference.sourceRange) == image.range)
                }
            }
        }
    }

    @Test("The placeholder lookup finds nothing, rather than raising, for a range outside the text")
    func placeholderLookupClampsItsRange() {
        let text = "a\u{FFFC}b" as NSString
        #expect(MarkdownRenderer.placeholderRange(in: text, within: NSRange(location: 0, length: -1)).location == NSNotFound)
        #expect(MarkdownRenderer.placeholderRange(in: text, within: NSRange(location: 9, length: 2)).location == NSNotFound)
        #expect(MarkdownRenderer.placeholderRange(in: text, within: NSRange(location: -3, length: 5)) == NSRange(location: 1, length: 1))
        #expect(MarkdownRenderer.placeholderRange(in: text, within: NSRange(location: 1, length: 40)) == NSRange(location: 1, length: 1))
    }

    /// The editor attaches each placeholder image's photo at its range, which
    /// raised for NSNotFound. An image whose start an earlier opaque token
    /// claimed (here a list marker, against a parse that reports the image
    /// from the marker's space, as rebased answers could) is shown as written
    /// with no placeholder, and an image starting inside another image would
    /// have found that image's placeholder.
    @Test("Only images with their own placeholder in the text are rendered images")
    func unplacedPlaceholderImagesAreLeftOut() {
        func reference(_ location: Int, _ length: Int) -> MarkdownImageReference {
            MarkdownImageReference(sourceRange: NSRange(location: location, length: length), destination: "p.png", altText: "a",
                                   isStandalone: false, isTopLevelImageLine: false)
        }
        let cases: [(source: String, references: [MarkdownImageReference], placed: [NSRange])] = [
            ("- ![a](p.png)", [reference(1, 12)], []),
            ("![a](p.png) b", [reference(0, 11), reference(5, 8)], [NSRange(location: 0, length: 11)]),
            ("![a](p.png) b", [reference(0, 11)], [NSRange(location: 0, length: 11)]),
        ]
        for (source, references, placed) in cases {
            let parsed = MarkdownImageParser.ParsedSource(source, literalRanges: [], blockLiteralRanges: [], references: references)
            for blockImages in [false, true] {
                let result = MarkdownRenderer().render(source, blockImages: blockImages, parsed: parsed, imageRendering: { _ in .placeholder })
                let rendered = result.attributedString.string as NSString
                #expect(result.images.map(\.reference.sourceRange) == placed, "\(source.debugDescription)")
                for image in result.images {
                    #expect(image.range.location != NSNotFound && NSMaxRange(image.range) <= rendered.length)
                    if image.range.location != NSNotFound, NSMaxRange(image.range) <= rendered.length {
                        #expect(rendered.substring(with: image.range) == "\u{FFFC}")
                    }
                }
            }
        }
    }

    @Test("Image placeholders do not replace an actively edited block")
    func editing() {
        let source = "![x](p.jpg)"
        let range = NSRange(location: 0, length: (source as NSString).length)
        let result = MarkdownRenderer().render(source, editingBlockRange: range, imageRendering: { _ in .placeholder })
        #expect(result.attributedString.string == source)
        #expect(result.images.first?.rendering == .source)
    }
}
