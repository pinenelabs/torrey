import Foundation
import Torrey
import XCTest
import TorreyEditor

final class IncrementalRenderTests: XCTestCase {
    func testNativeEditDisambiguatesIdenticalTextAndRejectsStaleHints() throws {
        let hint = MarkdownEditing.Change(range: NSRange(location: 1, length: 0), replacement: "\n")
        XCTAssertEqual(MarkdownEditing.nativeDifference(from: "A\n\nB", to: "A\n\n\nB", proposed: hint), hint)
        XCTAssertEqual(MarkdownEditing.nativeDifference(from: "A\n\nB", to: "A\n\nB\n", proposed: hint)?.range.location, 4)
        XCTAssertNil(MarkdownEditing.nativeDifference(from: "A", to: "A", proposed: hint))
        let wrong = MarkdownEditing.Change(range: NSRange(location: 1, length: 0), replacement: "é")
        let actual = try XCTUnwrap(MarkdownEditing.nativeDifference(from: "A", to: "Ae\u{301}", proposed: wrong))
        XCTAssertEqual(Array(actual.replacement.utf16), [101, 769])
    }

    func testInvalidHintFallsBackWithoutSplittingEmoji() {
        let before = "A🌲B"
        let after = "A\u{FFFD}B"
        let expected = MarkdownEditing.Change(range: NSRange(location: 1, length: 2), replacement: "\u{FFFD}")
        for range in [NSRange(location: NSNotFound, length: 0), NSRange(location: 1, length: Int.max),
                      NSRange(location: -1, length: 1), NSRange(location: 2, length: 1),
                      NSRange(location: 1, length: 1)] {
            let hint = MarkdownEditing.Change(range: range, replacement: "")
            XCTAssertEqual(MarkdownEditing.nativeDifference(from: before, to: after, proposed: hint), expected)
        }
    }

    func testOriginalEditAndStaleHintProduceTheSameUpdate() throws {
        let renderer = MarkdownRenderer()
        let source = "First paragraph\n\nMiddle paragraph\n\nLast paragraph"
        let result = renderer.render(source)
        var original = IncrementalRender(source: source, result: result, editingBlockRange: nil, renderer: renderer)
        var hinted = original
        let edited = source.replacingOccurrences(of: "Middle", with: "Changed")
        let previous = result.attributedString.string
        let current = previous.replacingOccurrences(of: "Middle", with: "Changed")
        let stale = NSRange(location: NSNotFound, length: 0)
        let first = try XCTUnwrap(original.edit(to: edited, editingBlockRange: nil, renderer: renderer,
                                                previousDisplay: previous, currentDisplay: current))
        let second = try XCTUnwrap(hinted.edit(to: edited, editingBlockRange: nil, renderer: renderer,
                                               previousDisplay: previous, currentDisplay: current,
                                               nativeEdit: (stale, stale, "wrong")))
        XCTAssertEqual(first.range, second.range)
        XCTAssertEqual(first.text, second.text)
        XCTAssertEqual(first.editsCodeBlock, second.editsCodeBlock)
        XCTAssertEqual(current.replacingUTF16Range(first.range, with: first.text.string),
                       renderer.render(edited).attributedString.string)
    }

    func testMappedEditRejectsInvalidUTF16Endpoints() throws {
        let input = try XCTUnwrap(NativeTextEdit(from: "ab", to: "axb", proposed: nil))
        let source = "a😀b"
        for range in [NSRange(location: 2, length: 0), NSRange(location: 1, length: 1),
                      NSRange(location: 2, length: 1), NSRange(location: NSNotFound, length: 0),
                      NSRange(location: 1, length: Int.max), NSRange(location: -1, length: 1)] {
            XCTAssertNil(input.replacing(range, in: source))
        }
        XCTAssertEqual(input.replacing(NSRange(location: 1, length: 2), in: source)?.source, "axb")
    }

    func testVerifiedInputRetainsSourceCoordinatesAndRejectsUnrelatedHistory() throws {
        let input = try XCTUnwrap(NativeTextEdit(from: "a🎵b", to: "a🎵e\u{301}b",
            proposed: .init(range: NSRange(location: 3, length: 0), replacement: "é")))
        let source = "**a**🎵b"
        let edit = try XCTUnwrap(input.replacing(NSRange(location: 7, length: 0), in: source))
        XCTAssertEqual(Array(edit.source.utf8), Array("**a**🎵e\u{301}b".utf8))
        XCTAssertNil(input.replacing(NSRange(location: NSNotFound, length: 1), in: source))
        let step = try XCTUnwrap(edit.undoStep(from: source, to: edit.source))
        XCTAssertEqual(step.restoring(edit.source), source)
        XCTAssertNil(edit.undoStep(from: source, to: "**a**🎵éb"))
        XCTAssertNil(edit.undoStep(from: "**b**🎵b", to: edit.source))
        let other = "**b**🎵b"
        let renderer = MarkdownRenderer()
        var state = IncrementalRender(source: other, result: renderer.render(other), editingBlockRange: nil, renderer: renderer)
        XCTAssertNil(state.edit(edit, editingBlockRange: nil, renderer: renderer))
    }

    func testReturnsAboveAndInsideHiddenFenceSpliceLikeFullRender() throws {
        let renderer = MarkdownRenderer()
        renderer.recognizesFootnotes = true
        renderer.frontmatterPresentation = .collapsed
        var source = "# Title\n\nMiddle paragraph\n\n```swift\nlet count = 0\n```\nBelow the block\n\nEnd"
        let result = renderer.render(source)
        let storage = NSMutableAttributedString(attributedString: result.attributedString)
        var state = IncrementalRender(source: source, result: result, editingBlockRange: nil, renderer: renderer)
        var mappedState = state
        for (marker, keys) in [("Middle paragraph", "\n\nRapid"), ("let count = 0", "\nlet answer = 42"), ("Below the block", " more")] {
            var location = NSMaxRange((source as NSString).range(of: marker))
            for key in keys {
                let input = String(key)
                let original = NSRange(location: location, length: 0)
                let display = NSRange(location: state.positionMap.renderedPosition(fromSource: location), length: 0)
                let previous = storage.string
                let old = source
                source = source.replacingUTF16Range(original, with: input)
                storage.replaceCharacters(in: display, with: input)
                let edit = try XCTUnwrap(state.edit(to: source, editingBlockRange: nil, renderer: renderer,
                    previousDisplay: previous, currentDisplay: storage.string, nativeEdit: (display, original, input)),
                    "After \(marker), typing \(input.debugDescription)")
                let verified = try XCTUnwrap(NativeTextEdit(from: previous, to: storage.string,
                    proposed: .init(range: display, replacement: input)))
                let mapped = try XCTUnwrap(verified.replacing(original, in: old))
                let direct = try XCTUnwrap(mappedState.edit(mapped, editingBlockRange: nil, renderer: renderer))
                XCTAssertEqual(direct.range, edit.range)
                XCTAssertEqual(direct.text, edit.text)
                XCTAssertEqual(mapped.undoStep(from: old, to: source)?.restoring(source), old)
                storage.replaceCharacters(in: edit.range, with: edit.text)
                let fresh = renderer.render(source)
                XCTAssertEqual(storage, fresh.attributedString)
                XCTAssertEqual(state.codeBlockPanels, fresh.codeBlockPanels)
                location += input.utf16.count
                XCTAssertEqual(state.positionMap.renderedPosition(fromSource: location),
                               fresh.positionMap.renderedPosition(fromSource: location))
            }
        }
    }
}
