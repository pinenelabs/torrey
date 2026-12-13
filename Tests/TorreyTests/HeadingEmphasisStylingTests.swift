//
//  HeadingEmphasisStylingTests.swift
//  TorreyTests
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Bold, italic and bold-italic inside a heading keep the heading's size and
/// colour and add only their trait on top of the heading's bold weight, in
/// Highlight mode, Render mode and Render's raw editing block, with heading
/// sizes on and off, for every font family. Inline code keeps the heading's
/// scale; strikethrough and links keep the heading size. Emphasis outside a
/// heading is unchanged.
final class HeadingEmphasisStylingTests: XCTestCase {

    private struct Run {
        let text: String
        let bold: Bool
        let italic: Bool
    }

    private struct Case {
        let source: String
        let level: Int
        let heading: String
        let runs: [Run]
    }

    private static let cases: [Case] = [
        // Two bold runs in one heading, trailing space included.
        Case(source: "# **Daily Review** and **Complete presentation** ", level: 1, heading: "and",
             runs: [Run(text: "Daily Review", bold: true, italic: false),
                    Run(text: "Complete presentation", bold: true, italic: false)]),
        Case(source: "# *Ital* and plain", level: 1, heading: "and plain",
             runs: [Run(text: "Ital", bold: true, italic: true)]),
        Case(source: "# ***Both*** and plain", level: 1, heading: "and plain",
             runs: [Run(text: "Both", bold: true, italic: true)]),
        Case(source: "### **Bold** then *ital* then ***both*** end", level: 3, heading: "end",
             runs: [Run(text: "Bold", bold: true, italic: false),
                    Run(text: "ital", bold: true, italic: true),
                    Run(text: "both", bold: true, italic: true)]),
    ]

    private static let trailer = "\n\nBody **bold** and *ital* and ***both***.\n"

    // MARK: - Highlight

    func testEmphasisInHeadingKeepsHeadingStyleInHighlightMode() {
        for family in FontFamily.allCases {
            let styler = HighlightStyler()
            styler.fontFamily = family
            for larger in [false, true] {
                for testCase in Self.cases {
                    let source = testCase.source + Self.trailer
                    let storage = NSTextStorage(string: source)
                    styler.apply(HighlightTokenizer().tokens(in: source), to: storage, largerHeadings: larger)
                    assertHeadingRuns(testCase, in: storage, style: styler.style, family: family,
                                      "Highlight \(family) larger \(larger) \(testCase.source.debugDescription)")
                    assertBodyEmphasisUnchanged(in: storage, styler: styler, "Highlight \(family) larger \(larger)")
                }
            }
        }
    }

    // MARK: - Render

    func testEmphasisInHeadingKeepsHeadingStyleInRenderMode() {
        for family in FontFamily.allCases {
            let renderer = MarkdownRenderer()
            renderer.fontFamily = family
            for sizes in [false, true] {
                renderer.headerSizes = sizes
                for testCase in Self.cases {
                    let source = testCase.source + Self.trailer
                    let rendered = renderer.render(source).attributedString
                    assertHeadingRuns(testCase, in: rendered, style: renderer.style, family: family,
                                      "Render \(family) sizes \(sizes) \(testCase.source.debugDescription)")
                }
            }
        }
    }

    func testEmphasisInHeadingKeepsHeadingStyleInRenderEditingBlock() {
        for family in FontFamily.allCases {
            let renderer = MarkdownRenderer()
            renderer.fontFamily = family
            for sizes in [false, true] {
                renderer.headerSizes = sizes
                for testCase in Self.cases {
                    let source = testCase.source + Self.trailer
                    let line = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
                    let rendered = renderer.render(source, editingBlockRange: line).attributedString
                    XCTAssertTrue(rendered.string.hasPrefix(testCase.source), "editing block stays raw")
                    assertHeadingRuns(testCase, in: rendered, style: renderer.style, family: family,
                                      "Editing \(family) sizes \(sizes) \(testCase.source.debugDescription)")
                }
            }
        }
    }

    // MARK: - Other inline kinds

    func testStrikethroughCodeAndLinksInHeadingKeepHeadingSize() {
        let source = "## ~~Gone~~ and `code` and [link](https://example.com) end\n"
        for larger in [false, true] {
            let styler = HighlightStyler()
            let storage = NSTextStorage(string: source)
            styler.apply(HighlightTokenizer().tokens(in: source), to: storage, largerHeadings: larger)
            let headingSize = font(in: storage, at: location(of: "end", in: storage)).pointSize
            XCTAssertEqual(font(in: storage, at: location(of: "Gone", in: storage)).pointSize, headingSize, "strikethrough")
            XCTAssertEqual(font(in: storage, at: location(of: "link", in: storage)).pointSize, headingSize, "link")
            XCTAssertEqual(font(in: storage, at: location(of: "code", in: storage)).pointSize, headingSize * 0.9, accuracy: 0.01, "code")
            XCTAssertNotNil(storage.attribute(.backgroundColor, at: location(of: "code", in: storage), effectiveRange: nil))
        }
        let renderer = MarkdownRenderer()
        let rendered = renderer.render(source).attributedString
        let headingSize = font(in: rendered, at: location(of: "end", in: rendered)).pointSize
        XCTAssertGreaterThan(headingSize, renderer.baseFontSize)
        XCTAssertEqual(font(in: rendered, at: location(of: "Gone", in: rendered)).pointSize, headingSize)
        XCTAssertEqual(font(in: rendered, at: location(of: "link", in: rendered)).pointSize, headingSize)
        XCTAssertEqual(font(in: rendered, at: location(of: "code", in: rendered)).pointSize, headingSize * 0.9, accuracy: 0.01)
    }

    /// The splice's window styles a heading line with emphasis as the whole
    /// document does.
    func testWindowedStylingMatchesWholeDocumentForHeadingEmphasis() {
        let styler = HighlightStyler()
        let prefix = "Intro paragraph.\n\n"
        let source = prefix + Self.cases[0].source + Self.trailer
        let whole = NSTextStorage(string: source)
        styler.apply(HighlightTokenizer().tokens(in: source), to: whole, largerHeadings: true)
        let lineText = "\n" + Self.cases[0].source + "\n"
        let window = NSMutableAttributedString(string: lineText)
        styler.apply(HighlightTokenizer().tokens(in: lineText), to: window, largerHeadings: true)
        let wholeLine = whole.attributedSubstring(from: NSRange(location: (prefix as NSString).length, length: (Self.cases[0].source as NSString).length))
        let windowLine = window.attributedSubstring(from: NSRange(location: 1, length: (Self.cases[0].source as NSString).length))
        XCTAssertTrue(wholeLine.isEqual(to: windowLine))
    }

    // MARK: - Helpers

    private func assertHeadingRuns(_ testCase: Case, in string: NSAttributedString, style: any MarkdownStyle,
                                   family: FontFamily, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let headingLocation = location(of: testCase.heading, in: string)
        let headingFont = font(in: string, at: headingLocation)
        let headingColor = string.attribute(.foregroundColor, at: headingLocation, effectiveRange: nil) as? PlatformColor
        XCTAssertEqual(headingColor, style.headingColor(for: testCase.level), "\(message): heading colour", file: file, line: line)
        for run in testCase.runs {
            let start = location(of: run.text, in: string)
            var effective = NSRange()
            let runFont = font(in: string, at: start, effective: &effective)
            XCTAssertGreaterThanOrEqual(NSMaxRange(effective), start + (run.text as NSString).length,
                                        "\(message): \(run.text) is one font run", file: file, line: line)
            XCTAssertEqual(runFont.pointSize, headingFont.pointSize, "\(message): \(run.text) size", file: file, line: line)
            let color = string.attribute(.foregroundColor, at: start, effectiveRange: nil) as? PlatformColor
            XCTAssertEqual(color, style.headingColor(for: testCase.level), "\(message): \(run.text) colour", file: file, line: line)
            let traits = symbolicTraits(of: runFont)
            if run.bold {
                XCTAssertEqual(isBold(runFont), isBold(headingFont), "\(message): \(run.text) keeps heading weight", file: file, line: line)
            }
            // A family without an italic face falls back; only require the trait where one exists.
            if run.italic, hasItalicFace(family, size: headingFont.pointSize) {
                XCTAssertTrue(traits.contains(.italicTrait), "\(message): \(run.text) italic", file: file, line: line)
            }
            if !run.italic {
                XCTAssertFalse(traits.contains(.italicTrait), "\(message): \(run.text) not italic", file: file, line: line)
            }
        }
    }

    private func assertBodyEmphasisUnchanged(in string: NSAttributedString, styler: HighlightStyler, _ message: String,
                                             file: StaticString = #filePath, line: UInt = #line) {
        let ns = string.string as NSString
        let body = ns.range(of: "Body ")
        let bold = ns.range(of: "bold", range: NSRange(location: body.location, length: ns.length - body.location)).location
        let boldFont = font(in: string, at: bold)
        XCTAssertEqual(boldFont.pointSize, styler.baseFontSize, "\(message): body bold size", file: file, line: line)
        if let emphasis = styler.style.emphasisColor {
            XCTAssertEqual(string.attribute(.foregroundColor, at: bold, effectiveRange: nil) as? PlatformColor, emphasis,
                           "\(message): body bold colour", file: file, line: line)
        }
    }

    private func location(of text: String, in string: NSAttributedString) -> Int {
        let found = (string.string as NSString).range(of: text)
        XCTAssertNotEqual(found.location, NSNotFound, "\(text.debugDescription) in \(string.string.debugDescription)")
        return found.location == NSNotFound ? 0 : found.location
    }

    private func font(in string: NSAttributedString, at location: Int) -> PlatformFont {
        var effective = NSRange()
        return font(in: string, at: location, effective: &effective)
    }

    private func font(in string: NSAttributedString, at location: Int, effective: inout NSRange) -> PlatformFont {
        guard let font = string.attribute(.font, at: location, effectiveRange: &effective) as? PlatformFont else {
            XCTFail("no font at \(location)")
            return PlatformFont.systemFont(ofSize: 1)
        }
        return font
    }

    private enum Trait { case italicTrait, boldTrait }

    private func symbolicTraits(of font: PlatformFont) -> Set<Trait> {
        var result = Set<Trait>()
        #if canImport(UIKit)
        let traits = font.fontDescriptor.symbolicTraits
        if traits.contains(.traitItalic) { result.insert(.italicTrait) }
        if traits.contains(.traitBold) { result.insert(.boldTrait) }
        #else
        let traits = font.fontDescriptor.symbolicTraits
        if traits.contains(.italic) { result.insert(.italicTrait) }
        if traits.contains(.bold) { result.insert(.boldTrait) }
        #endif
        return result
    }

    private func isBold(_ font: PlatformFont) -> Bool {
        symbolicTraits(of: font).contains(.boldTrait)
    }

    private func hasItalicFace(_ family: FontFamily, size: CGFloat) -> Bool {
        let styler = HighlightStyler()
        styler.fontFamily = family
        let source = "*x*"
        let storage = NSTextStorage(string: source)
        styler.apply(HighlightTokenizer().tokens(in: source), to: storage)
        return symbolicTraits(of: font(in: storage, at: 1)).contains(.italicTrait)
    }
}
