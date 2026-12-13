import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class CodeBlockParagraphSpacingTests: XCTestCase {
    private let source = "Before\n```swift\nfirst\n\nlast\n```\n# After"

    func testHighlightReservesOnlyTheBlockEdges() throws {
        let styler = HighlightStyler()
        styler.headerSpacing = 20
        let storage = NSTextStorage(string: source)
        styler.apply(HighlightTokenizer().tokens(in: source), to: storage)
        XCTAssertEqual(storage.string, source)
        try assertSpacing(storage, at: "Before", before: 0, after: 2)
        try assertSpacing(storage, at: "```swift", before: 16, after: 2)
        try assertSpacing(storage, at: "first", before: 0, after: 2)
        try assertSpacing(storage, at: "\nlast", offset: 1, before: 0, after: 2)
        try assertSpacing(storage, at: "```\n#", before: 0, after: 18)
        try assertSpacing(storage, at: "# After", before: 20, after: 2)
    }

    func testRenderAndRawEditingBlockReserveTheSameOuterSpacing() throws {
        let tokens = HighlightTokenizer().tokens(in: source)
        let code = try XCTUnwrap(tokens.first { $0.kind == .codeBlock })
        for headerSizes in [true, false] {
            let renderer = MarkdownRenderer()
            renderer.headerSizes = headerSizes
            renderer.headerSpacing = 20
            for editingRange in [nil, code.range] as [NSRange?] {
                let result = renderer.render(source, editingBlockRange: editingRange)
                let range = try XCTUnwrap(result.codeBlockRanges.first)
                let styled = result.attributedString
                let first = try paragraphStyle(styled, at: range.location)
                let last = try paragraphStyle(styled, at: NSMaxRange(range) - 1)
                XCTAssertEqual(first.paragraphSpacingBefore, 16)
                XCTAssertEqual(last.paragraphSpacing, 18)
                try assertSpacing(styled, at: "Before", before: 0, after: 2)
                try assertSpacing(styled, at: "After", before: 20, after: 2)
                let sourceOffset = (source as NSString).range(of: "first").location
                XCTAssertEqual(result.positionMap.renderedPosition(fromSource: sourceOffset),
                               (styled.string as NSString).range(of: "first").location)
            }
        }
    }

    func testSingleLineAndEmptyBlocksReserveBothEdges() throws {
        for source in ["```\nonly\n```", "```\n\n```", "~~~\nonly\n~~~"] {
            let renderer = MarkdownRenderer()
            let result = renderer.render(source)
            let range = try XCTUnwrap(result.codeBlockRanges.first, source)
            let first = try paragraphStyle(result.attributedString, at: range.location)
            let last = try paragraphStyle(result.attributedString, at: NSMaxRange(range) - 1)
            XCTAssertEqual(first.paragraphSpacingBefore, 16, source)
            XCTAssertEqual(last.paragraphSpacing, 18, source)
        }
    }

    func testDeletingFencesClearsSpacingOnTheDebouncedPath() throws {
        let styler = HighlightStyler()
        styler.headerSpacing = 20
        let storage = NSTextStorage(string: source)
        styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage)
        storage.replaceCharacters(in: (storage.string as NSString).range(of: "```\n#"), with: "#")
        storage.replaceCharacters(in: (storage.string as NSString).range(of: "```swift\n"), with: "")
        styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage,
                     preserveGeometry: true, skipGeometryAttributes: true, editLocation: 7)
        for word in ["Before", "first", "last"] {
            try assertSpacing(storage, at: word, before: 0, after: 2)
        }
        try assertSpacing(storage, at: "# After", before: 20, after: 2)
    }

    func testNewParagraphDoesNotKeepInheritedBlockSpacing() throws {
        let styler = HighlightStyler()
        let storage = NSTextStorage(string: "Before\n```\ncode\n```")
        styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage)
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "\nAfter")
        styler.apply(HighlightTokenizer().tokens(in: storage.string), to: storage,
                     preserveGeometry: true, skipGeometryAttributes: true, editLocation: storage.length)
        try assertSpacing(storage, at: "After", before: 0, after: 2)
        let closing = (storage.string as NSString).range(of: "```\nAfter").location
        XCTAssertEqual(try paragraphStyle(storage, at: closing).paragraphSpacing, 18)
    }

    func testUnchangedDebouncedPassDoesNotRewriteParagraphs() {
        let styler = HighlightStyler()
        let storage = NSTextStorage(string: source)
        let tokens = HighlightTokenizer().tokens(in: source)
        styler.apply(tokens, to: storage)
        let recorder = SpacingEditRecorder()
        storage.delegate = recorder
        styler.apply(tokens, to: storage, preserveGeometry: true, skipGeometryAttributes: true)
        XCTAssertEqual(recorder.edits, 0)
    }

    func testTextModeHasNoCodePanelSpacing() throws {
        let storage = NSTextStorage(string: source)
        let styler = HighlightStyler()
        styler.applyLayout(HighlightTokenizer().tokens(in: source), to: storage)
        try assertSpacing(storage, at: "```swift", before: 0, after: 2)
        try assertSpacing(storage, at: "```\n#", before: 0, after: 2)
    }

    private func paragraphStyle(_ text: NSAttributedString, at offset: Int) throws -> NSParagraphStyle {
        try XCTUnwrap(text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
    }

    private func assertSpacing(_ text: NSAttributedString, at substring: String, offset: Int = 0,
                               before: CGFloat, after: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        let range = (text.string as NSString).range(of: substring)
        XCTAssertNotEqual(range.location, NSNotFound, file: file, line: line)
        let style = try paragraphStyle(text, at: range.location + offset)
        XCTAssertEqual(style.paragraphSpacingBefore, before, substring, file: file, line: line)
        XCTAssertEqual(style.paragraphSpacing, after, substring, file: file, line: line)
    }
}

private final class SpacingEditRecorder: NSObject, NSTextStorageDelegate {
    #if canImport(UIKit)
    typealias EditActions = NSTextStorage.EditActions
    #else
    typealias EditActions = NSTextStorageEditActions
    #endif
    var edits = 0
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: EditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        edits += 1
    }
}
