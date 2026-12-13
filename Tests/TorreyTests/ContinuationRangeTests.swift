import Foundation
import Testing
@testable import Torrey

@Suite("Continuation source ranges")
@MainActor
struct ContinuationRangeTests {
    @Test(arguments: [
        "one\n   ![x](p.jpg)", "one\n\t![x](p.jpg)", "one\r\n   ![x](p.jpg)",
        "> one\n![x](p.jpg)", "> one\n   ![x](p.jpg)", "> one\n>   ![x](p.jpg)",
        "- one\n  ![x](p.jpg)", "- one\n    ![x](p.jpg)", "- one\n![x](p.jpg)",
        "- one\n\t![x](p.jpg)", "> - one\n>   ![x](p.jpg)",
        "one\n   before ![x](p.jpg) after", "one\n   `code` ![x](p.jpg)",
        "one\n   🌿 ![x](p.jpg)", "![](a.jpg)\n   ![x](p.jpg)",
        "one\n   ![x](p.jpg) ![x](p.jpg)",
        "> one `two\n> three` ![x](p.jpg)", "one `two\n   three` ![x](p.jpg)",
        "> - one\n>     ![x](p.jpg)", "> > one\n> ![x](p.jpg)",
        "- - one\n    ![x](p.jpg)", "  - one\n      ![x](p.jpg)",
        "12. one\n    ![x](p.jpg)", "-\tone\n\t![x](p.jpg)",
        "- one\n  - two\n      ![x](p.jpg)",
        "one\r   ![x](p.jpg)", "one\n   *before ![x](p.jpg) after*"
    ])
    func imageRanges(_ source: String) throws {
        let references = MarkdownImageParser.references(in: source).filter { $0.destination == "p.jpg" }
        let expectedCount = source.components(separatedBy: "![x](p.jpg)").count - 1
        #expect(references.count == expectedCount)
        for reference in references {
            #expect((source as NSString).substring(with: reference.sourceRange) == "![x](p.jpg)")
        }
        let rendered = MarkdownRenderer().render(source).attributedString.string
        #expect(!rendered.contains("pg)"))
    }

    @Test(arguments: ["one\n   `![x](p.jpg)`", "one\n\t`![x](p.jpg)`", "> one\n`![x](p.jpg)`", "- one\n    `![x](p.jpg)`"])
    func codeRanges(_ source: String) {
        let expected = (source as NSString).range(of: "`![x](p.jpg)`")
        #expect(MarkdownImageParser.literalRanges(in: source).contains(expected))
        #expect(MarkdownImageParser.references(in: source).isEmpty)
        #expect(!MarkdownRenderer().render(source).attributedString.string.contains("`"))
    }

    @Test("Container indentation maps back to authored bytes", arguments:
        ["one", "   one", "> one", "  > one", "- one", "  - one", "> - one", "- > one", "- - one", "123. one"]
            .flatMap { first in ["", " ", "  ", "   ", "    ", "      ", "\t", " \t", "\t ", "\t\t"].map { first + "\n" + $0 + "![x](p.jpg)" } }
    )
    func containerIndentation(_ source: String) throws {
        let reference = try #require(MarkdownImageParser.references(in: source).first)
        #expect(reference.sourceRange == (source as NSString).range(of: "![x](p.jpg)"))
    }

    @Test("Image-only continuation lines and hard breaks remain standalone")
    func standaloneContinuations() {
        for source in ["![](a.jpg)\n   ![](b.jpg)", "![](a.jpg)  \n![](b.jpg)", "![](a.jpg)\r\n\t![](b.jpg)"] {
            #expect(MarkdownImageParser.references(in: source).map(\.isStandalone) == [true, true])
            let rendered = MarkdownRenderer().render(source, imageRendering: { _ in .placeholder })
            #expect(rendered.images.count == 2)
            #expect(rendered.images.allSatisfy { (rendered.attributedString.string as NSString).substring(with: $0.range) == "\u{FFFC}" })
        }
    }

    @Test("Tokenizer, syntax API and renderer share the optional metadata boundary")
    func frontmatterBoundary() {
        for delimiter in ["--- ", "\t---", "+++"] {
            let source = "\(delimiter)\n![x](p.jpg)\nwords\n\(delimiter)\n\n![](after.jpg)"
            #expect(MarkdownImageParser.references(in: source).map(\.destination) == ["after.jpg"])
            #expect(HighlightTokenizer().tokens(in: source).filter { $0.kind == .image }.count == 1)
            #expect(MarkdownRenderer().render(source).images.map { $0.reference.destination } == ["after.jpg"])
            let renderer = MarkdownRenderer()
            renderer.recognizesFrontmatter = false
            #expect(renderer.render(source).images.map { $0.reference.destination } == ["p.jpg", "after.jpg"])
            #expect(MarkdownImageParser.references(in: source, recognizesFrontmatter: false).map(\.destination) == ["p.jpg", "after.jpg"])
        }
    }
}
