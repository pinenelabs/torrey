//
//  RenderAttributeFixingTests.swift
//  TorreyTests
//
//  Render builds its output in an NSMutableAttributedString and fixes each
//  edited range itself, where it used to rely on NSTextStorage doing so after
//  every edit. Font fallback depends on how often a range is fixed (a second
//  fix gives a character followed by U+FE0E another face) and on text just
//  past the range, so these pin that schedule.
//

import XCTest
@testable import Torrey
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class RenderAttributeFixingTests: XCTestCase {

    private func sameFace(_ a: PlatformFont?, _ b: PlatformFont?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.fontName == b.fontName && a.pointSize == b.pointSize
    }

    /// Theme colors are dynamic and created per use, so compare them resolved.
    private func sameColor(_ a: PlatformColor, _ b: PlatformColor) -> Bool {
        #if canImport(UIKit)
        return [UIUserInterfaceStyle.light, .dark].allSatisfy {
            let traits = UITraitCollection(userInterfaceStyle: $0)
            return a.resolvedColor(with: traits) == b.resolvedColor(with: traits)
        }
        #else
        return [NSAppearance.Name.aqua, .darkAqua].allSatisfy { name in
            var equal = false
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                equal = a.usingColorSpace(.extendedSRGB) == b.usingColorSpace(.extendedSRGB)
            }
            return equal
        }
        #endif
    }

    // MARK: - The fixing helpers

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

    /// Unfixed text mixing clusters that font fallback treats specially, line
    /// and paragraph separators, uneven paragraph styles, and stray attachments.
    private func randomUnfixedString(_ rng: inout SplitMix64) -> NSMutableAttributedString {
        let pieces = ["word", " ", "☐", "☑\u{FE0E}", " \u{FE0E}", "m\u{FE0E}", "\u{2500}\u{FE0E}", "❤️", "👍🏽", "日本語", "e\u{301}",
                      "\u{FFFC}", "\u{200B}", "\n", "\n\u{FE0E}", "\r\n", "\u{2028}", "\u{2029}", "•", "\t", "€"]
        let text = (0..<rng.int(1...40)).map { _ in rng.pick(pieces) }.joined()
        let fonts: [PlatformFont] = [.monospacedSystemFont(ofSize: 16, weight: .regular), .monospacedSystemFont(ofSize: 16, weight: .bold),
                                     .systemFont(ofSize: 13)]
        let string = NSMutableAttributedString(string: text, attributes: [.font: fonts[0]])
        let length = string.length
        for _ in 0..<rng.int(0...8) where length > 0 {
            let start = rng.int(0...(length - 1))
            let range = NSRange(location: start, length: rng.int(1...(length - start)))
            switch rng.int(0...3) {
            case 0: string.addAttribute(.font, value: rng.pick(fonts), range: range)
            case 1:
                let style = NSMutableParagraphStyle()
                style.headIndent = CGFloat(rng.int(0...30))
                string.addAttribute(.paragraphStyle, value: style, range: range)
            case 2: string.addAttribute(.attachment, value: NSTextAttachment(), range: range)
            default: string.addAttribute(.link, value: URL(string: "https://example.com")!, range: range)
            }
        }
        return string
    }

    /// Both helpers must equal `fixAttributes(in:)` applied in place, for any
    /// range, including where a fix reaches across a line break.
    func testHelpersMatchFixAttributesInPlace() {
        var rng = SplitMix64(state: 2026)
        for round in 0..<400 {
            let base = randomUnfixedString(&rng)
            guard base.length > 0 else { continue }
            let start = rng.int(0...(base.length - 1))
            let range = NSRange(location: start, length: rng.int(1...(base.length - start)))

            let expected = NSMutableAttributedString(attributedString: base)
            expected.fixAttributes(in: range)
            let viaHelper = NSMutableAttributedString(attributedString: base)
            MarkdownRenderer.fixAttributes(in: range, of: viaHelper)
            let viaCopy = NSMutableAttributedString(attributedString: base)
            MarkdownRenderer.fixAttributesLocally(in: range, of: viaCopy)

            XCTAssertTrue(viaHelper.isEqual(to: expected), "round \(round) fixAttributes(in:of:) \(range) in \(base.string.debugDescription)")
            XCTAssertTrue(viaCopy.isEqual(to: expected), "round \(round) fixAttributesLocally \(range) in \(base.string.debugDescription)")
        }
    }

    // MARK: - Render output

    /// Steps 5–8 of `render` as they were when the output was built in an
    /// NSTextStorage (soft-break joining off, no images): the storage fixed
    /// each edited range as the edit ended. Valid below 64K UTF-16 units,
    /// where a text storage fixes eagerly.
    private func textStorageReference(_ source: String) -> NSAttributedString {
        let tokens = HighlightTokenizer().tokens(in: source)
        let linkRegex = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\]]+)\\]\\(([^\\)]+)\\)")
        let linkURLs: [URL?] = tokens.filter { $0.kind == .link }.sorted { $0.range.location < $1.range.location }.map { token in
            let text = (source as NSString).substring(with: token.range) as NSString
            guard let match = linkRegex.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return nil }
            return URL(string: text.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "\\s+\"[^\"]*\"\\s*$", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces))
        }
        let taskInfo = tokens.filter { $0.kind == .taskChecked || $0.kind == .taskUnchecked }
            .sorted { $0.range.location < $1.range.location }.map { $0.kind == .taskChecked }
        let result = SyntaxStripper().strip(markdown: source, tokens: tokens)
        let storage = NSTextStorage(string: result.cleanedText)
        let styler = HighlightStyler()
        styler.apply(result.adjustedTokens, to: storage, varyFontSizes: true)
        for token in result.adjustedTokens where token.kind == .horizontalRule {
            storage.addAttributes([.renderedHorizontalRule: true, .foregroundColor: PlatformColor.clear], range: token.range)
        }
        let links = result.adjustedTokens.filter { $0.kind == .link }.sorted { $0.range.location < $1.range.location }
        for (token, url) in zip(links, linkURLs) {
            if let url { storage.addAttribute(.link, value: url, range: token.range) }
        }
        for token in result.adjustedTokens where token.kind == .autoLink {
            let text = (result.cleanedText as NSString).substring(with: token.range)
            let url = text.contains("@") && !text.contains("://") ? URL(string: "mailto:\(text)")
                : text.hasPrefix("www.") ? URL(string: "https://\(text)") : URL(string: text)
            if let url { storage.addAttribute(.link, value: url, range: token.range) }
        }
        let cleaned = result.cleanedText as NSString
        let bodyFont = monoFont(ofSize: 16, family: .vulfMonoCode)
        #if os(macOS)
        let checkboxPointSize: CGFloat = 16
        #else
        let monoWidth = ("M" as NSString).size(withAttributes: [.font: bodyFont]).width
        let checkboxPointSize: CGFloat = 14
        #endif
        let checkboxWidth = MarkdownRenderer.CheckboxImages.makeImage(checked: false, pointSize: checkboxPointSize)
            .flatMap { $0.size.width > 0 ? $0.size.width : nil } ?? checkboxPointSize
        let tasks = result.adjustedTokens.filter { $0.kind == .taskChecked || $0.kind == .taskUnchecked }.sorted { $0.range.location < $1.range.location }
        for (token, isChecked) in zip(tasks, taskInfo) {
            let tokenText = cleaned.substring(with: token.range)
            let box = (tokenText as NSString).range(of: isChecked ? "\u{2611}" : "\u{2610}", options: .literal)
            guard box.location != NSNotFound else { continue }
            let boxRange = NSRange(location: token.range.location + box.location, length: min(2, token.range.length - box.location))
            let replacement = NSMutableAttributedString(attachment: NSTextAttachment())
            if boxRange.length == 2 { replacement.append(NSAttributedString(string: "\u{200B}")) }
            replacement.addAttributes(storage.attributes(at: boxRange.location, effectiveRange: nil), range: NSRange(location: 0, length: replacement.length))
            replacement.addAttribute(.font, value: bodyFont, range: NSRange(location: 0, length: replacement.length))
            #if canImport(UIKit)
            if !isChecked {
                replacement.addAttribute(.foregroundColor, value: PlatformColor.tertiaryLabel, range: NSRange(location: 0, length: replacement.length))
            }
            #endif
            storage.replaceCharacters(in: boxRange, with: replacement)
            var lineStart = 0, lineEnd = 0, contentsEnd = 0
            cleaned.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: token.range.location, length: 0))
            #if !os(macOS)
            let indent = CGFloat(tokenText.prefix { $0 == " " || $0 == "\t" }.count) * monoWidth + checkboxWidth + 2 * monoWidth
            if let style = storage.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle {
                let updated = style.mutableCopy() as! NSMutableParagraphStyle
                updated.headIndent = indent
                storage.addAttribute(.paragraphStyle, value: updated, range: NSRange(location: lineStart, length: lineEnd - lineStart))
            }
            #endif
            let textStart = NSMaxRange(token.range)
            if isChecked, contentsEnd > textStart {
                storage.addAttribute(.foregroundColor, value: PlatformColor.secondaryLabel, range: NSRange(location: textStart, length: contentsEnd - textStart))
            }
        }
        #if os(macOS)
        // Render mode aligns list markers and text with the shared list layout.
        for case .listLayout(let layout, let range) in RenderedListLayout.edits(
            tokens: result.adjustedTokens, in: storage, editingRange: nil, bodyFont: bodyFont, checkboxSize: checkboxWidth) {
            layout.apply(to: storage, paragraph: range)
        }
        #endif
        return NSAttributedString(attributedString: storage)
    }

    /// The first attribute run where `a` and `b` differ, or nil. Attachments
    /// and fallback fonts are fresh objects in every render, so they compare
    /// by kind and by face.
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
                if value is NSTextAttachment { same = other is NSTextAttachment }
                else if let f = value as? PlatformFont, let g = other as? PlatformFont { same = sameFace(f, g) }
                else if let c = value as? PlatformColor, let d = other as? PlatformColor { same = sameColor(c, d) }
                else { same = (value as AnyObject).isEqual(other) }
                if !same { return "\(key.rawValue) differs at \(location): \(value) vs \(other)" }
            }
            location = min(NSMaxRange(ra), NSMaxRange(rb))
        }
        return nil
    }

    /// The output matches a text storage receiving the same edits, including
    /// where font fallback depends on how often a range is fixed: a text
    /// selector (U+FE0E) after a link or a checkbox line, or right after a
    /// line break, takes a different face on a second fix.
    func testMatchesTextStorageSchedule() {
        let sources = [
            "Write to <me@foo.test>\u{FE0E} today", "See [docs](https://x.y)\u{FE0E} now and www.site.org\u{FE0E}.",
            "- [x] done\n\u{FE0E} next", "- [ ] open \u{2500}\u{FE0E} box ☐\u{FE0E}\n- [x] b\u{2028}c m\u{FE0E}\n\nplain ❤️ 👍🏽 日本語",
            "# Title \u{FE0E}\n\n> quote [l](u) \u{FE0E}\n\n1. one `code`\u{FE0E}\n   - [x] nested **bold**\u{FE0E}\n",
            "| a | b |\n| --- | --- |\n| [x](y)\u{FE0E} | e\u{301} |\n\n---\n\n```\ncode \u{FE0E}\n```"
        ]
        for source in sources {
            let renderer = MarkdownRenderer()
            renderer.flowParagraphs = false
            // The reference strips tables in their original display.
            renderer.laysOutTableGrids = false
            let rendered = renderer.render(source).attributedString
            XCTAssertNil(difference(rendered, textStorageReference(source)), source.debugDescription)
        }
    }

    /// Fixing makes the paragraph style uniform within each paragraph, using
    /// the style at its first character (the task's recalculated indent).
    func testParagraphStylesAreUniformPerParagraph() {
        let source = "- [ ] first task with text\n- [x] second\u{2028}continued\n  - nested item\n\n> quote line\nplain"
        let rendered = MarkdownRenderer().render(source).attributedString
        let text = rendered.string as NSString
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            var effective = NSRange()
            let style = rendered.attribute(.paragraphStyle, at: paragraph.location, longestEffectiveRange: &effective, in: paragraph)
            XCTAssertNotNil(style)
            XCTAssertEqual(effective, paragraph, "paragraph \(text.substring(with: paragraph).debugDescription)")
            location = NSMaxRange(paragraph)
        }
    }

    /// A block renders the same in a small document and at the end of one past
    /// 64K UTF-16 units, where a text storage switched to lazy fixing.
    func testRenderingDoesNotDependOnDocumentSize() {
        let block = "- [x] done \u{FE0E} with <me@foo.test>\u{FE0E} and a ☐\u{FE0E} box\n- [ ] open m\u{FE0E}\n\nSee [docs](https://x.y)\u{FE0E}.\n"
        let filler = String(repeating: "Plain prose line number with *some* emphasis.\n\n", count: 1500)
        XCTAssertGreaterThan(filler.utf16.count, 65_536)
        let small = MarkdownRenderer().render("Intro.\n\n" + block).attributedString
        let large = MarkdownRenderer().render(filler + "Intro.\n\n" + block).attributedString
        XCTAssertTrue(large.string.hasSuffix(small.string))
        let smallBlock = small
        let largeBlock = large.attributedSubstring(from: NSRange(location: large.length - small.length, length: small.length))
        XCTAssertGreaterThan(large.length - small.length, 65_536)
        var location = 0
        while location < smallBlock.length {
            var a = NSRange(), b = NSRange()
            let fa = smallBlock.attribute(.font, at: location, longestEffectiveRange: &a, in: NSRange(location: 0, length: smallBlock.length)) as? PlatformFont
            let fb = largeBlock.attribute(.font, at: location, longestEffectiveRange: &b, in: NSRange(location: 0, length: largeBlock.length)) as? PlatformFont
            XCTAssertTrue(sameFace(fa, fb), "font at \(location): \(String(describing: fa)) vs \(String(describing: fb))")
            location = min(NSMaxRange(a), NSMaxRange(b))
        }
    }
}
