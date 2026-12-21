//
//  RenderFinishingTests.swift
//  TorreyTests
//
//  Render finishes its styled output (fixing attributes, then adding links,
//  checkbox attachments, task indents, and checked-task dimming) in pieces of
//  whole paragraphs, so that no edit shifts the attribute runs of the whole
//  document. The result must equal making every edit on the whole string,
//  as render did before.
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class RenderFinishingTests: XCTestCase {

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }
    }

    private static var bodyFont: PlatformFont { .monospacedSystemFont(ofSize: 16, weight: .regular) }
    private static let checkboxImageSize: CGFloat = 14

    /// Styled-looking text: paragraphs of prose and checkbox lines, with
    /// characters that take fallback fonts (also in a smaller code size, whose
    /// fallback face a later character may reuse), U+FE0E after a line break,
    /// and uneven fonts, colors, and paragraph styles.
    private func randomStyledString(_ rng: inout SplitMix64) -> NSMutableAttributedString {
        let words = ["word", "x", "Plain", "#", "-", "1.", "> q", "`c`", "❤️", "👍🏽", "日本語", "e\u{301}", "\u{2500}\u{FE0E}", "m\u{FE0E}", "•", "\t", "  "]
        var text = ""
        for _ in 0..<rng.int(1...60) {
            switch rng.int(0...5) {
            case 0: text += String(repeating: " ", count: rng.pick([0, 2])) + rng.pick(["\u{2610}\u{FE0E}  ", "\u{2611}\u{FE0E}  ", "\u{2610}"]) + "task " + rng.pick(words)
            case 1: text += ""
            default: text += (0..<rng.int(1...8)).map { _ in rng.pick(words) }.joined(separator: " ")
            }
            text += rng.pick(["\n", "\n", "\n", "\n\u{FE0E}", "\u{2028}", "\r\n", "\n\n"])
        }
        let string = NSMutableAttributedString(string: text, attributes: [.font: Self.bodyFont])
        let fonts: [PlatformFont] = [.monospacedSystemFont(ofSize: 15.04, weight: .regular), .monospacedSystemFont(ofSize: 16, weight: .bold),
                                     .monospacedSystemFont(ofSize: 28, weight: .bold), .systemFont(ofSize: 13)]
        let colors: [PlatformColor] = [.systemBlue, .secondaryLabel, .systemOrange]
        let length = string.length
        for _ in 0..<rng.int(0...(length / 4)) where length > 0 {
            let start = rng.int(0...(length - 1))
            let range = NSRange(location: start, length: rng.int(1...min(30, length - start)))
            switch rng.int(0...2) {
            case 0: string.addAttribute(.font, value: rng.pick(fonts), range: range)
            case 1: string.addAttribute(.foregroundColor, value: rng.pick(colors), range: range)
            default:
                let style = NSMutableParagraphStyle()
                style.headIndent = CGFloat(rng.int(0...30))
                style.lineSpacing = 4
                string.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        return string
    }

    /// Edits as render records them: links anywhere, then per checkbox line
    /// the attachment, the line's indent, and dimming of its text.
    private func randomEdits(in string: NSAttributedString, images: [PlatformImage], _ rng: inout SplitMix64) -> [MarkdownRenderer.OutputEdit] {
        let text = string.string as NSString
        var edits: [MarkdownRenderer.OutputEdit] = []
        for _ in 0..<rng.int(0...6) where text.length > 1 {
            let start = rng.int(0...(text.length - 2))
            edits.append(.link(URL(string: "https://example.com/\(start)")!, NSRange(location: start, length: rng.int(1...min(40, text.length - start)))))
        }
        var location = 0
        while location < text.length {
            var lineStart = 0, lineEnd = 0, contentsEnd = 0
            text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let line = text.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart)) as NSString
            let box = line.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{2610}\u{2611}"))
            if box.location != NSNotFound {
                let boxLength = box.location + 1 < line.length && line.character(at: box.location + 1) == 0xFE0E ? 2 : 1
                edits.append(.checkbox(rng.pick(images), NSRange(location: lineStart + box.location, length: boxLength)))
                edits.append(.headIndent(CGFloat(rng.int(10...40)), NSRange(location: lineStart, length: lineEnd - lineStart)))
                let textStart = lineStart + box.location + boxLength
                if contentsEnd > textStart { edits.append(.dim(NSRange(location: textStart, length: contentsEnd - textStart))) }
            }
            location = lineEnd
        }
        return edits
    }

    /// Render's finishing as it was: every fix and edit on the whole string.
    private func editedWhole(_ string: NSMutableAttributedString, with edits: [MarkdownRenderer.OutputEdit]) -> NSAttributedString {
        func fix(_ range: NSRange) { MarkdownRenderer.fixAttributes(in: range, of: string) }
        fix(NSRange(location: 0, length: string.length))
        for edit in edits {
            switch edit {
            case .horizontalRule(let range):
                string.addAttributes([.renderedHorizontalRule: true, .foregroundColor: PlatformColor.clear], range: range)
                fix(range)
            case .link(let url, let range):
                string.addAttribute(.link, value: url, range: range)
                fix(range)
            case .styledLink(let url, let color, let underline, let range):
                string.addAttributes([
                    .link: url,
                    .foregroundColor: color,
                    .underlineStyle: underline
                ], range: range)
                fix(range)
            case .checkbox(let image, let range):
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = MarkdownRenderer.checkboxBounds(for: image, bodyFont: Self.bodyFont,
                                                                    fallbackSize: Self.checkboxImageSize)
                let existing = string.attributes(at: range.location, effectiveRange: nil)
                let replacement = NSMutableAttributedString(attachment: attachment)
                if range.length == 2 { replacement.append(NSAttributedString(string: "\u{200B}")) }
                replacement.addAttributes(existing, range: NSRange(location: 0, length: replacement.length))
                replacement.addAttribute(.font, value: Self.bodyFont, range: NSRange(location: 0, length: replacement.length))
                #if canImport(UIKit)
                if image.renderingMode == .alwaysTemplate {
                    replacement.addAttribute(.foregroundColor, value: PlatformColor.tertiaryLabel, range: NSRange(location: 0, length: replacement.length))
                }
                #endif
                string.replaceCharacters(in: range, with: replacement)
                fix(NSRange(location: range.location, length: replacement.length))
            case .headIndent(let indent, let range):
                if let style = string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
                    let updated = style.mutableCopy() as! NSMutableParagraphStyle
                    updated.headIndent = indent
                    string.addAttribute(.paragraphStyle, value: updated, range: range)
                    fix(range)
                }
            case .dim(let range):
                string.addAttribute(.foregroundColor, value: PlatformColor.secondaryLabel, range: range)
                fix(range)
            #if os(macOS)
            case .listLayout(let layout, let range):
                layout.apply(to: string, paragraph: range)
                fix(range)
            #endif
            }
        }
        return string
    }

    /// The first character whose attributes differ, or nil. Each side makes
    /// its own attachments and fallback fonts, so those compare by geometry
    /// and image, and by face.
    private func difference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        guard a.string == b.string else { return "strings differ" }
        let all = NSRange(location: 0, length: a.length)
        var location = 0
        while location < a.length {
            var ra = NSRange(), rb = NSRange()
            let x = a.attributes(at: location, longestEffectiveRange: &ra, in: all)
            let y = b.attributes(at: location, longestEffectiveRange: &rb, in: all)
            guard Set(x.keys) == Set(y.keys) else { return "keys differ at \(location)" }
            for (key, value) in x {
                let other = y[key]!
                let same: Bool
                if let p = value as? NSTextAttachment, let q = other as? NSTextAttachment {
                    same = p.bounds == q.bounds && p.image === q.image
                } else if let f = value as? PlatformFont, let g = other as? PlatformFont {
                    same = f.fontName == g.fontName && f.pointSize == g.pointSize
                        && (f.fontDescriptor.fontAttributes as NSDictionary).isEqual(to: g.fontDescriptor.fontAttributes)
                } else {
                    same = (value as AnyObject).isEqual(other)
                }
                if !same { return "\(key.rawValue) differs at \(location): \(value) vs \(other)" }
            }
            location = min(NSMaxRange(ra), NSMaxRange(rb))
        }
        return nil
    }

    func testFinishingInPiecesMatchesEditingTheWholeString() throws {
        let images = [MarkdownRenderer.CheckboxImages.makeImage(checked: false, pointSize: Self.checkboxImageSize),
                      MarkdownRenderer.CheckboxImages.makeImage(checked: true, pointSize: Self.checkboxImageSize)].compactMap { $0 }
        try XCTSkipIf(images.isEmpty, "no SF Symbols")
        var rng = SplitMix64(state: 1_729)
        for round in 0..<300 {
            let styled = randomStyledString(&rng)
            let edits = randomEdits(in: styled, images: images, &rng)
            let expected = editedWhole(NSMutableAttributedString(attributedString: styled), with: edits)
            // Pieces as small as possible, so almost every safe paragraph start splits.
            let pieces = MarkdownRenderer.finishing(NSMutableAttributedString(attributedString: styled), with: edits,
                                                    bodyFont: Self.bodyFont, checkboxImageSize: Self.checkboxImageSize, minimumPieceLength: 1)
            XCTAssertNil(difference(pieces, expected), "round \(round) \(styled.string.debugDescription)")
        }
    }

    /// One fix may give a character the fallback face it chose for an earlier
    /// one, at the earlier size: when a code font ends inside the first
    /// emoji's surrogate pair (as a code span inside an image's alt text can
    /// leave it), AppKit gives the last emoji, in the body font, the code-size
    /// emoji face too. The whole document's fonts are therefore fixed in one
    /// pass, not per piece.
    func testFallbackFaceReuseSpansPieces() {
        let code = PlatformFont.monospacedSystemFont(ofSize: 15.04, weight: .regular)
        let filler = String(repeating: "Plain prose line.\n", count: 400)
        let styled = NSMutableAttributedString(string: "a \u{1F5BC} b\n" + filler + "\u{1F5BC} q\n", attributes: [.font: Self.bodyFont])
        styled.addAttribute(.font, value: code, range: NSRange(location: 0, length: 3))
        XCTAssertGreaterThan(MarkdownRenderer.pieceStarts(in: styled.string as NSString, avoiding: [], minimumLength: 64).count, 10)
        let expected = editedWhole(NSMutableAttributedString(attributedString: styled), with: [])
        let pieces = MarkdownRenderer.finishing(NSMutableAttributedString(attributedString: styled), with: [],
                                                bodyFont: Self.bodyFont, checkboxImageSize: Self.checkboxImageSize, minimumPieceLength: 64)
        XCTAssertNil(difference(pieces, expected))
    }

    #if os(macOS)
    func testListLayoutAcrossFinishingPieces() throws {
        let text = String(repeating: "• Bullet text\n123. Numbered text\n  ☐\u{FE0E}  Task text\n", count: 1_500)
        let styled = NSMutableAttributedString(string: text, attributes: [
            .font: Self.bodyFont, .paragraphStyle: NSParagraphStyle.default
        ])
        let nsText = text as NSString
        let prefixes = ["• ", "123. ", "  ☐\u{FE0E}  "]
        var tokens: [Token] = []
        var offset = 0
        var index = 0
        while offset < nsText.length {
            let prefix = prefixes[index % prefixes.count]
            tokens.append(Token(range: NSRange(location: offset, length: prefix.utf16.count),
                                kind: index % prefixes.count == 2 ? .taskUnchecked : .list))
            offset = NSMaxRange(nsText.lineRange(for: NSRange(location: offset, length: 0)))
            index += 1
        }
        let edits = RenderedListLayout.edits(tokens: tokens, in: styled, editingRange: nil,
                                            bodyFont: Self.bodyFont, checkboxSize: Self.checkboxImageSize)
        let expected = editedWhole(NSMutableAttributedString(attributedString: styled), with: edits)
        let pieces = MarkdownRenderer.finishing(NSMutableAttributedString(attributedString: styled), with: edits,
                                                bodyFont: Self.bodyFont, checkboxImageSize: Self.checkboxImageSize)
        XCTAssertGreaterThan(styled.length, 65_536)
        XCTAssertNil(difference(pieces, expected))
    }
    #endif

    func testPieceStartsAreSafeParagraphStarts() {
        var rng = SplitMix64(state: 42)
        for _ in 0..<200 {
            let text = randomStyledString(&rng).string as NSString
            let ranges = (0..<rng.int(0...10)).compactMap { _ -> NSRange? in
                guard text.length > 1 else { return nil }
                let start = rng.int(0...(text.length - 1))
                return NSRange(location: start, length: rng.int(0...min(200, text.length - start)))
            }
            let minimum = rng.pick([1, 16, 200])
            let starts = MarkdownRenderer.pieceStarts(in: text, avoiding: ranges, minimumLength: minimum)
            XCTAssertEqual(starts.first, 0)
            for (previous, start) in zip(starts, starts.dropFirst()) {
                XCTAssertGreaterThanOrEqual(start - previous, minimum)
                XCTAssertEqual(text.character(at: start - 1), 0x0A, "a piece starts after a line feed")
                XCTAssertEqual(text.rangeOfComposedCharacterSequence(at: start).location, start, "a piece starts a composed character sequence")
                XCTAssertEqual(NSMaxRange(text.rangeOfComposedCharacterSequence(at: start - 1)), start)
                XCTAssertFalse(ranges.contains { $0.location < start && start < NSMaxRange($0) }, "no range crosses a piece start")
            }
        }
    }
}

