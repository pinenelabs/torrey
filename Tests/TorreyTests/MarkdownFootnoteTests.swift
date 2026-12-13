import XCTest
@testable import Torrey

final class MarkdownFootnoteTests: XCTestCase {
    func testResolutionAndLiteralExclusions() {
        let source = "First[^GUI], again[^gui], missing[^no]. `[^code]` \\[^escaped] [^url](https://example.com)\n\n[^gui]: A note.\n[^gui]: Duplicate.\n[^unused]: Unused."
        let index = MarkdownFootnotes(source)
        XCTAssertEqual(index.numbers, ["gui": 1])
        XCTAssertEqual(index.replacements.count, 3)
        XCTAssertFalse(index.markers.contains { ["code", "escaped", "url"].contains($0.label) })
    }

    func testOpaqueNumberMappingAndSeparateDefinitions() {
        let source = "First[^a1] second[^10].\n\n[^a1]: One.\n[^10]: Two."
        let renderer = MarkdownRenderer()
        renderer.recognizesFootnotes = true
        let result = renderer.render(source)
        XCTAssertTrue(result.attributedString.string.contains("First1 second2."))
        XCTAssertTrue(result.attributedString.string.contains("1. One.\n2. Two."))
        let marker = (source as NSString).range(of: "[^a1]")
        let rendered = result.positionMap.renderedRange(fromSource: marker)
        XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: rendered.location), marker.location)
        XCTAssertEqual(result.positionMap.sourcePosition(fromRendered: NSMaxRange(rendered)), NSMaxRange(marker))
    }

    func testOptInAndActiveSource() {
        let source = "Text[^note].\n\n[^note]: Body."
        let renderer = MarkdownRenderer()
        XCTAssertTrue(renderer.render(source).attributedString.string.contains("[^note]"))
        renderer.recognizesFootnotes = true
        let line = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
        XCTAssertTrue(renderer.render(source, editingBlockRange: line).attributedString.string.contains("Text[^note]."))
    }

    func testFrontmatterAndCodeAreExcluded() {
        let index = MarkdownFootnotes("---\ntag: '[^meta]'\n---\n```\n[^code]: code\n```\n\nBody[^a].\n\n[^a]: https://example.com")
        XCTAssertEqual(index.numbers, ["a": 1])
        XCTAssertFalse(index.markers.contains { ["meta", "code"].contains($0.label) })
    }
}

extension MarkdownFootnoteTests {
    func testReturnTracksRepeatedOriginAcrossNoteEdit() throws {
        let source = "First[^a] and second[^a].\n\n[^a]: Original."
        let second = (source as NSString).range(of: "[^a]", options: .backwards, range: NSRange(location: 0, length: 25))
        var navigation = FootnoteNavigation()
        let definition = try XCTUnwrap(navigation.destination(at: second.location, in: source))
        let changed = source.replacingOccurrences(of: "Original", with: "Edited note text")
        XCTAssertEqual(navigation.destination(at: definition.location, in: changed), second)
        let shifted = "Introduction.\n\n" + changed
        let newDefinition = try XCTUnwrap(MarkdownFootnotes(shifted).definitions["a"])
        // Multiple separated changes can invalidate the origin; the fallback remains a real reference.
        let target = try XCTUnwrap(navigation.destination(at: newDefinition.location, in: shifted))
        XCTAssertEqual((shifted as NSString).substring(with: target), "[^a]")
    }

    func testTenNotesUnicodeAndDefinitionBeforeReference() {
        let source = "[^early]: Earlier definition.\n\n🌿 Café[^early] " + (1...11).map { "Word[^n\($0)]" }.joined(separator: " ") + "\n\n" + (1...11).map { "[^n\($0)]: Note \($0)." }.joined(separator: "\n")
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        let result = renderer.render(source)
        XCTAssertTrue(result.attributedString.string.contains("Café1"))
        XCTAssertTrue(result.attributedString.string.contains("Word12"))
        let map = result.positionMap
        XCTAssertEqual(map.renderedPosition(fromSource: source.utf16.count), result.attributedString.length)
    }

    func testReferenceInTableAndCollapsedFrontmatter() {
        let source = "---\ntitle: Test\n---\n\n| Name | Note |\n| --- | --- |\n| Item | Ref[^a] |\n\n[^a]: Body."
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        renderer.frontmatterPresentation = .collapsed
        renderer.availableTableWidth = 80
        let result = renderer.render(source)
        XCTAssertTrue(result.attributedString.string.contains("Ref1"))
        XCTAssertFalse(result.attributedString.string.contains("title:"))
    }
}


extension MarkdownFootnoteTests {
    func testComputingSample() {
        let source = """
        # The Evolution of Personal Computing

        Personal computing has undergone rapid transformation since the late 1970s[^1]. Early machines required users to interact primarily through command-line interfaces, which limited adoption to hobbyists and technical professionals.

        The introduction of the graphical user interface (GUI) changed everything[^gui]. By replacing text commands with visual metaphors like folders, icons, and a desktop, computers became accessible to everyday households.

        ## Key Milestones

        1. **The Altair 8800 (1975):** Widely recognized as the spark that ignited the microcomputer revolution[^altair].
        2. **The Apple Macintosh (1984):** Popularized the mouse-driven GUI for mass-market consumers.
        3. **The Rise of Smartphones (2007):** Shifted primary computing power from the desk to the pocket.

        ---

        [^1]: While mainframes existed decades earlier, the home computer boom truly began with the release of pre-assembled systems like the Apple II, TRS-80, and Commodore PET in 1977.
        [^gui]: Much of the foundational GUI research was pioneered at Xerox PARC in the 1970s before being commercialized by Apple and Microsoft.
        [^altair]: Sold as a mail-order kit, the Altair 8800 also inspired two young programmers to write Altair BASIC, launching Microsoft.
        """
        let index = MarkdownFootnotes(source)
        XCTAssertEqual(index.numbers, ["1": 1, "gui": 2, "altair": 3])
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        let result = renderer.render(source)
        XCTAssertFalse(result.attributedString.string.contains("[^"))
        XCTAssertTrue(result.attributedString.string.contains("1970s1."))
        XCTAssertTrue(result.attributedString.string.contains("everything2."))
        XCTAssertTrue(result.attributedString.string.contains("revolution3."))
        XCTAssertTrue(result.attributedString.string.contains("\n2. Much"))
        XCTAssertTrue(result.attributedString.string.contains("\n3. Sold"))
        XCTAssertEqual(result.positionMap.renderedPosition(fromSource: source.utf16.count), result.attributedString.length)
    }
}


extension MarkdownFootnoteTests {
    func testHighlightLabelEditMatchesFullTokenization() throws {
        let source = "Opening.\n\nReference[^gui] here.\n\nOther paragraph.\n\nAnother paragraph.\n\n[^gui]: Note."
        let tokenizer = HighlightTokenizer(recognizesFootnotes: true)
        var presentation = HighlightPresentation.tokenizing(source, with: tokenizer).presentation
        let range = (source as NSString).range(of: "gui")
        let change = NSRange(location: range.location + 2, length: 1)
        let updated = (source as NSString).replacingCharacters(in: change, with: "")
        _ = try presentation.edit(change, replacement: "", newSource: updated, styling: .highlight(largerHeadings: false), styler: HighlightStyler(), tokenizer: tokenizer)
        let full = HighlightPresentation.tokenizing(updated, with: tokenizer).presentation
        XCTAssertEqual(presentation.tokens.map { "\($0.kind):\($0.range)" }, full.tokens.map { "\($0.kind):\($0.range)" })
    }
}

extension MarkdownFootnoteTests {
    func testCaretBoundaryAndCanonicalDefinitions() throws {
        let source = "First[^a].\n\n[^a]: Body.\n[^a]: Duplicate.\n[^unused]: Unused."
        var navigation = FootnoteNavigation()
        let end = NSMaxRange((source as NSString).range(of: "[^a]"))
        XCTAssertNil(navigation.destination(at: end, in: source))
        XCTAssertNotNil(navigation.destination(at: end, in: source, acceptsTrailingCaret: true))
        let duplicate = (source as NSString).range(of: "[^a]:", options: .backwards)
        XCTAssertNil(navigation.destination(at: duplicate.location, in: source))
        XCTAssertNil(navigation.destination(at: (source as NSString).range(of: "[^unused]").location, in: source))
        let target = try XCTUnwrap(MarkdownFootnotes(source).definitions["a"])
        XCTAssertEqual(MarkdownFootnotes.announcement(at: target, in: source), "Footnote 1. Body.")
    }

    func testAmbiguousInsertionFallsBackToFirstReference() throws {
        let source = "First[^a] and second[^a].\n\n[^a]: Body."
        let second = (source as NSString).range(of: "[^a]", options: [], range: NSRange(location: 10, length: 14))
        var navigation = FootnoteNavigation()
        XCTAssertNotNil(navigation.destination(at: second.location, in: source))
        for location in [second.location, NSMaxRange(second)] {
            let changed = (source as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "[^a]")
            XCTAssertEqual(navigation.returnDestination(in: changed), (changed as NSString).range(of: "[^a]"))
        }
    }

    func testLiteralMarkersHaveBodyStylingOutsideEditingBlock() throws {
        let source = "Plain missing[^no] resolved[^a].\n\n[^a]: Body.\n[^a]: Duplicate.\n[^unused]: Unused."
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        let output = renderer.render(source).attributedString
        let bodyColor = output.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSObject
        for literal in ["[^no]", "[^a]:", "[^unused]:"] {
            let range = (output.string as NSString).range(of: literal)
            XCTAssertNotEqual(range.location, NSNotFound)
            XCTAssertEqual(output.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSObject, bodyColor)
            XCTAssertNil(output.attribute(.link, at: range.location, effectiveRange: nil))
        }
        renderer.linksFootnotes = false
        let preview = renderer.render(source).attributedString
        preview.enumerateAttribute(.link, in: NSRange(location: 0, length: preview.length)) { value, _, _ in XCTAssertNil(value) }
    }

    func testAutolinksDelimiterLabelsAndBodyOnlyFrontmatter() {
        let source = "<https://example.com/[^a]> and [^a|b] [^*x] [^under_score] [^~x].\n\n[^a]: Note."
        XCTAssertTrue(MarkdownFootnotes(source).numbers.isEmpty)
        XCTAssertEqual(MarkdownFootnotes(source).markers.count, 1)
        let tokenizer = HighlightTokenizer(recognizesFootnotes: true)
        XCTAssertTrue(tokenizer.tokens(in: source).contains { $0.kind == .autoLink })
        let body = "---\nText[^a]\n---\n\n[^a]: Body."
        XCTAssertNil(MarkdownFootnotes(body).numbers["a"])
        XCTAssertEqual(MarkdownFootnotes(body, recognizesFrontmatter: false).numbers["a"], 1)
    }

    func testHighlightTypedMarkerMatchesFullPassAtEveryCharacter() throws {
        var source = "Opening.\n\nReference here.\n\nOther paragraph.\n\n[^x]: Note."
        let tokenizer = HighlightTokenizer(recognizesFootnotes: true)
        var presentation = HighlightPresentation.tokenizing(source, with: tokenizer).presentation
        var location = (source as NSString).range(of: "Reference").upperBound
        var splices = 0, fullPasses = 0
        for character in "[^x]" {
            let replacement = String(character)
            let range = NSRange(location: location, length: 0)
            source = (source as NSString).replacingCharacters(in: range, with: replacement)
            do {
                _ = try presentation.edit(range, replacement: replacement, newSource: source, styling: .highlight(largerHeadings: false), styler: HighlightStyler(), tokenizer: tokenizer)
                splices += 1
            } catch {
                XCTAssertEqual(error, .bracket)
                XCTAssertTrue(replacement == "[" || replacement == "]")
                presentation = HighlightPresentation.tokenizing(source, with: tokenizer).presentation
                fullPasses += 1
            }
            let full = HighlightPresentation.tokenizing(source, with: tokenizer).presentation
            XCTAssertEqual(presentation.tokens.map { "\($0.kind):\($0.range)" }, full.tokens.map { "\($0.kind):\($0.range)" })
            location += replacement.utf16.count
        }
        XCTAssertEqual(splices, 2)
        XCTAssertEqual(fullPasses, 2)
    }
}

#if os(macOS)
import AppKit
extension MarkdownFootnoteTests {
    func testSuperscriptInheritsHeadingFontAndTablePipeStaysStructural() throws {
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        let result = renderer.render("# Heading[^a]\n\n[^a]: Body.")
        let text = result.attributedString
        let heading = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let number = (text.string as NSString).range(of: "1")
        let small = try XCTUnwrap(text.attribute(.font, at: number.location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(small.pointSize, heading.pointSize * 0.75, accuracy: 0.01)
        XCTAssertEqual(small.fontDescriptor.symbolicTraits, heading.fontDescriptor.symbolicTraits)
        let table = "| A | B |\n| --- | --- |\n| [^a|b] | Value |\n\n[^a|b]: Literal."
        let enabled = renderer.render(table)
        renderer.recognizesFootnotes = false
        XCTAssertEqual(enabled.attributedString.string, renderer.render(table).attributedString.string)
    }
}
#endif


extension MarkdownFootnoteTests {
    func testAdjacentRepeatedReferencesHaveDistinctStableLinkRanges() throws {
        let renderer = MarkdownRenderer(); renderer.recognizesFootnotes = true
        let source = "First[^a][^a].\n\n[^a]: Body."
        let original = renderer.render(source).attributedString
        let edited = renderer.render("Intro " + source).attributedString
        let start = (original.string as NSString).range(of: "11").location
        let first = try XCTUnwrap(original.attribute(.link, at: start, effectiveRange: nil) as? URL)
        let second = try XCTUnwrap(original.attribute(.link, at: start + 1, effectiveRange: nil) as? URL)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(edited.attribute(.link, at: start + 6, effectiveRange: nil) as? URL, first)
        XCTAssertEqual(edited.attribute(.link, at: start + 7, effectiveRange: nil) as? URL, second)
    }
}
