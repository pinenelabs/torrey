import Torrey
import TorreySyntax
import XCTest

final class FrontmatterTagsMutationTests: XCTestCase {
    func testNormalizeTagTrimsWhitespaceAndHashes() {
        XCTAssertEqual(MarkdownFrontmatter.normalizeTag("  #work  "), "work")
        XCTAssertEqual(MarkdownFrontmatter.normalizeTag("###project   notes\n"), "project notes")
        XCTAssertNil(MarkdownFrontmatter.normalizeTag("   "))
        XCTAssertNil(MarkdownFrontmatter.normalizeTag("###"))
    }

    func testReadsTagsAcrossYAMLAndTOMLFormats() {
        XCTAssertEqual(
            MarkdownFrontmatter.tags(in: "---\ntags: [swift, 'design, iOS', 📝, SWIFT]\n---\n# Body"),
            ["swift", "design, iOS", "📝"]
        )
        XCTAssertEqual(
            MarkdownFrontmatter.tags(in: "---\ntags:\n  - alpha\n  - two words\n---\nBody"),
            ["alpha", "two words"]
        )
        XCTAssertEqual(
            MarkdownFrontmatter.tags(in: "+++\ntags = [\"macOS\", 'release']\n+++\nBody"),
            ["macOS", "release"]
        )
        XCTAssertEqual(MarkdownFrontmatter.tags(in: "# No frontmatter\ntags: [ignored]"), [])
    }

    func testRoundTripsUntaggedDocumentWithoutLeavingEmptyFrontmatter() throws {
        for original in ["# Heading\n\nBody text.", "", "\nLeading blank line"] {
            let tagged = try MarkdownFrontmatter.settingTags(["work", "design, iOS"], in: original)
            XCTAssertEqual(MarkdownFrontmatter.tags(in: tagged), ["work", "design, iOS"])

            let renderer = MarkdownRenderer()
            renderer.frontmatterPresentation = .expanded
            let rendered = renderer.render(tagged)
            let ns = rendered.attributedString.string as NSString
            XCTAssertEqual(rendered.frontmatterTagRanges.map { ns.substring(with: $0) }, ["work", "design, iOS"])

            let cleared = try MarkdownFrontmatter.settingTags([], in: tagged)
            XCTAssertEqual(cleared, original)
        }
    }

    func testPreservesExistingFieldsCommentsBlockListsAndTOMLTables() throws {
        let yamlInline = "---\ntitle: Spec\ntags: [old] # keep comment\n---\n\n# Doc"
        let updatedInline = try MarkdownFrontmatter.settingTags(["new", "Jane's tag"], in: yamlInline)
        XCTAssertEqual(updatedInline, "---\ntitle: Spec\ntags: [new, \"Jane's tag\"] # keep comment\n---\n\n# Doc")
        XCTAssertEqual(
            try MarkdownFrontmatter.settingTags([], in: updatedInline),
            "---\ntitle: Spec\n---\n\n# Doc"
        )

        let yamlBlock = "---\ntitle: Spec\ntags: # topics\n  - one\n  - two\nauthor: Jane\n---\nBody"
        let updatedBlock = try MarkdownFrontmatter.settingTags(["one", "three"], in: yamlBlock)
        XCTAssertEqual(
            updatedBlock,
            "---\ntitle: Spec\ntags: # topics\n  - one\n  - three\nauthor: Jane\n---\nBody"
        )
        XCTAssertEqual(
            try MarkdownFrontmatter.settingTags([], in: updatedBlock),
            "---\ntitle: Spec\nauthor: Jane\n---\nBody"
        )

        let tomlWithTable = "+++\n[publication]\ntags = ['private']\n+++\nBody"
        let taggedTOML = try MarkdownFrontmatter.settingTags(["public"], in: tomlWithTable)
        XCTAssertEqual(taggedTOML, "+++\ntags = [\"public\"]\n[publication]\ntags = ['private']\n+++\nBody")
        XCTAssertEqual(MarkdownFrontmatter.tags(in: taggedTOML), ["public"])
        XCTAssertEqual(try MarkdownFrontmatter.settingTags([], in: taggedTOML), tomlWithTable)
    }

    func testInlineDraftPreservesSourceAndDoesNotIndexAnEmptyTag() throws {
        let cases = [
            ("---\ntitle: A\n---\nBody", "---\ntitle: A\ntags: []\n---\nBody"),
            ("---\ntags: field # keep\n---", "---\ntags: [field, ] # keep\n---"),
            ("---\ntags: # keep\n---", "---\ntags: [] # keep\n---"),
            ("+++\r\n[table]\r\ntags = ['nested']\r\n+++", "+++\r\ntags = []\r\n[table]\r\ntags = ['nested']\r\n+++"),
            ("---\ntags: [one, ]\n---", "---\ntags: [one, ]\n---")
        ]
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        for (source, expected) in cases {
            let edit = try MarkdownFrontmatter.beginTag(in: source)
            let updated = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            XCTAssertEqual(updated, expected)
            let labels = renderer.render(updated).frontmatterTagRanges
            let caret = NSRange(location: edit.caret, length: 0)
            XCTAssertEqual(labels.last, caret)
            XCTAssertEqual(MarkdownFrontmatter.tags(in: updated), MarkdownFrontmatter.tags(in: source))
            let typed = try XCTUnwrap(MarkdownFrontmatter.editTag(in: updated, labels: labels, selection: caret,
                                                                  replacing: caret, with: "2026"))
            let filled = (updated as NSString).replacingCharacters(in: typed.range, with: typed.replacement)
            XCTAssertTrue(filled.contains("\"2026\""))
            XCTAssertEqual(MarkdownFrontmatter.tags(in: filled).last, "2026")
        }
        XCTAssertThrowsError(try MarkdownFrontmatter.beginTag(in: "---\ntags: [one, {name: nested}]\n---"))
    }

    func testFirstInputFromTrailingBubbleIsOneReversibleEdit() throws {
        for (source, expected) in [
            ("---\ntags: [one]\n---", "---\ntags: [one, \"🧪, x\"]\n---"),
            ("---\ntags: one\n---", "---\ntags: [one, \"🧪, x\"]\n---"),
            ("---\ntags:\n  - one # keep\n---", "---\ntags:\n  - one # keep\n  - \"🧪, x\"\n---"),
            ("+++\r\ntags = ['one', ] # keep\r\n+++", "+++\r\ntags = ['one', \"🧪, x\"] # keep\r\n+++")
        ] {
            let edit = try MarkdownFrontmatter.insertingTag("🧪, x", in: source)
            let result = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            XCTAssertEqual(result, expected)
            XCTAssertEqual(edit.caret, NSMaxRange((result as NSString).range(of: "🧪, x")))
        }
    }

    func testDeleteTappedOccurrencePreservesSurroundingMarkdown() throws {
        let cases = [
            ("---\ntags: ['a',  b, a] # keep\n---", 0, "---\ntags: [b, a] # keep\n---"),
            ("---\ntags: ['a',  b, a] # keep\n---", 2, "---\ntags: ['a',  b] # keep\n---"),
            ("+++\r\ntags = ['one', \"📝\", 'three']\r\n+++", 1, "+++\r\ntags = ['one', 'three']\r\n+++"),
            ("---\ntags:\n  - one\n  - two # keep\n---", 1, "---\ntags:\n  - one\n  # keep\n---"),
            ("---\ntags: [one]\n---\n\nBody", 0, "Body"),
            ("+++\ntags = ['one'] # keep\n+++", 0, "+++\ntags = [] # keep\n+++"),
            ("---\ntags: # topics\n  # middle\n  - one # note\n---", 0, "---\ntags: [] # topics\n  # middle\n  # note\n---")
        ]
        let renderer = MarkdownRenderer()
        renderer.frontmatterPresentation = .expanded
        for (source, index, expected) in cases {
            let label = try XCTUnwrap(renderer.render(source).frontmatterTagRanges.dropFirst(index).first)
            let edit = try MarkdownFrontmatter.deletingTag(at: label, in: source)
            XCTAssertEqual((source as NSString).replacingCharacters(in: edit.range, with: edit.replacement), expected)
        }
    }

    func testRefusesToOverwriteUnsupportedTagsStructure() {
        let complex = "---\ntags:\n  - key: nested\n---\nBody"
        XCTAssertThrowsError(try MarkdownFrontmatter.settingTags(["work"], in: complex)) { error in
            XCTAssertTrue(error is MarkdownFrontmatter.UnsupportedTagsFrontmatterError)
        }
    }
}
