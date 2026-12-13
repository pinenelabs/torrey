//
//  HighlightPresentation.swift
//  Torrey
//
//  Highlight- and Text-mode state that a keystroke updates by re-tokenizing
//  and re-styling one window instead of the whole document.
//

import TorreySyntax
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The tokens and splice facts of the text a Highlight or Text view shows,
/// kept equal to a full pass's through keystrokes that each re-tokenize and
/// re-style only the window around them.
///
/// The full Highlight pass (`styler.apply` with no visible range) begins by
/// resetting every attribute, so its result is a pure function of the text and
/// the settings; the full Text pass likewise (base attributes, then
/// `applyLayout`). A window whose tokens equal the full tokenization's tokens
/// there therefore gets identical attributes, and outside it the full pass
/// would rewrite the same values. Starting from an exact state, replacing only
/// the window keeps it exact.
///
/// `edit` returns the old window's range in the storage and the new window's
/// fully styled text: replacing one with the other carries both the keystroke
/// and the re-style. When the edit could change anything outside the window,
/// it throws why (`MarkdownSpliceDecline`) and leaves the state untouched; the
/// caller then runs its full pass and builds a new presentation.
nonisolated public struct HighlightPresentation {
    /// How the window is styled: the controller's full pass, applied to the window.
    public enum Styling {
        /// Highlight mode: `HighlightStyler.apply(_:to:largerHeadings:)` (the full branch).
        case highlight(largerHeadings: Bool)
        /// Text mode: `baseAttributes` over everything, then `HighlightStyler.applyLayout`.
        case text(baseAttributes: [NSAttributedString.Key: Any])
    }

    /// One window re-styled after an edit.
    public struct Splice {
        /// The old window, in the storage's coordinates before the edit.
        public let replacedRange: NSRange
        /// The new window's text, styled as a full pass styles it there.
        public let replacement: NSAttributedString
        /// The new window, in the new source.
        public let window: NSRange
        /// The edit's change in source length.
        public let sourceDelta: Int
    }

    /// The source the state describes.
    public private(set) var source: String
    /// The full tokenization's tokens, in `locationOrder`.
    public private(set) var tokens: [Token]
    /// Ranges of `.codeBlock` tokens, in location order (`[Token].codeBlockRanges`).
    public private(set) var codeBlockRanges: [NSRange]
    /// The swift-markdown facts and hazards of `source`.
    public private(set) var facts: MarkdownSpliceFacts
    /// Whether the styled storage equals a full pass over `source`. The owner
    /// clears it after any storage change made outside `edit` (a debounced
    /// pass, an IME edit, a photo drop gap); `edit` then declines until a full
    /// pass builds a new presentation.
    public var isExact = true
    /// Lets edits add or remove line breaks and blank or unblank lines
    /// (lifting R6 and R7). Off by default.
    public var allowsLineStructureChanges = false

    /// The state after a full pass over `source` whose tokens came from
    /// `HighlightTokenizer.tokens(in:range:recognizesFrontmatter:parsed:lineCrossings:)`
    /// with `parsed` (pass the same parse in so nothing parses twice).
    public init(source: String, tokens: [Token], parsed: MarkdownImageParser.ParsedSource, lineCrossings: [NSRange],
                recognizesFrontmatter: Bool = true, recognizesWikiLinks: Bool = false,
                recognizesObsidianEmbeds: Bool = false) {
        self.source = source
        self.tokens = Self.locationOrder(tokens)
        codeBlockRanges = tokens.codeBlockRanges.sorted(by: MarkdownSpliceFacts.precedes)
        facts = MarkdownSpliceFacts(source: source, tokens: tokens, parsed: parsed, lineCrossings: lineCrossings,
                                    recognizesFrontmatter: recognizesFrontmatter,
                                    recognizesWikiLinks: recognizesWikiLinks,
                                    recognizesObsidianEmbeds: recognizesObsidianEmbeds)
    }

    /// Tokenizes `source` in full (one parse) and builds its state. The
    /// tokens come back in the tokenizer's order, for the full pass to style.
    public static func tokenizing(_ source: String, with tokenizer: HighlightTokenizer,
                                  recognizesFrontmatter: Bool = true) -> (presentation: HighlightPresentation, tokens: [Token]) {
        let parsed = MarkdownImageParser.ParsedSource(source)
        var lineCrossings: [NSRange] = []
        let tokens = tokenizer.tokens(in: source, recognizesFrontmatter: recognizesFrontmatter, parsed: parsed, lineCrossings: &lineCrossings)
        return (HighlightPresentation(source: source, tokens: tokens, parsed: parsed, lineCrossings: lineCrossings,
                                      recognizesFrontmatter: recognizesFrontmatter,
                                      recognizesWikiLinks: tokenizer.recognizesWikiLinks,
                                      recognizesObsidianEmbeds: tokenizer.recognizesObsidianEmbeds), tokens)
    }

    // MARK: - Edits

    /// Replaces `range` of the source with `replacement`; `newSource` is the
    /// source after the edit. On success the state describes `newSource`, and
    /// the returned splice's `replacement` replaces its `replacedRange` in a
    /// storage styled exactly for the old source.
    ///
    /// `styler` must carry the settings of the owner's full pass (font family
    /// and size, line spacing, header spacing, theme); `tokenizer` is any
    /// tokenizer (they hold no state).
    ///
    /// - Throws: Why the edit needs a full pass; the state is unchanged then.
    public mutating func edit(_ range: NSRange, replacement: String, newSource: String, styling: Styling,
                              styler: HighlightStyler, tokenizer: HighlightTokenizer) throws(MarkdownSpliceDecline) -> Splice {
        guard isExact else { throw .notExact }
        let old = source as NSString, new = newSource as NSString
        let inserted = replacement as NSString
        let delta = inserted.length - range.length
        guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= old.length, new.length == old.length + delta else {
            throw .invalidEdit
        }
        guard let (oldWindow, newWindow) = MarkdownSegments.windows(old: old, new: new, replacing: range, with: inserted.length) else {
            throw .windowTooLarge
        }
        guard !facts.hazardIntersects(oldWindow) else { throw .hazard }
        try MarkdownSpliceRules.check(.init(old: old, new: new, range: range, replacement: inserted, oldWindow: oldWindow,
                                            newWindow: newWindow, allowsLineStructureChanges: allowsLineStructureChanges),
                                      facts: facts)
        try Self.checkParagraphEdges(of: newWindow, in: new)
        let windowText = new.substring(with: newWindow)
        if windowText.utf16.contains(0xFE0E) { throw .variationSelector }
        // Link reference definitions are global. One in the window can start
        // or stop being one (the line before decides whether it interrupts a
        // paragraph), and with one anywhere a `![...]` in the window may be an
        // image the region parse cannot resolve. Links change no fact.
        let markerDelta = MarkdownSpliceFacts.count("]:", in: new, range: newWindow) - MarkdownSpliceFacts.count("]:", in: old, range: oldWindow)
        if MarkdownSpliceFacts.count("]:", in: old, range: oldWindow) > 0 || markerDelta != 0
            || (facts.definitionMarkers > 0 && windowText.contains("![")) { throw .referenceDefinitions }

        // The window's exact facts, then its tokens as the full tokenization finds them.
        let windowLiterals = try facts.checkedLiterals(oldWindow: oldWindow, newWindow: newWindow, in: new)
        let parsed = MarkdownImageParser.ParsedSource(
            windowText, literalRanges: windowLiterals.map { NSRange(location: $0.location - newWindow.location, length: $0.length) },
            blockLiteralRanges: [], references: [])
        var crossings: [NSRange] = []
        let windowTokens = tokenizer.tokens(in: windowText, recognizesFrontmatter: facts.recognizesFrontmatter,
                                            recognizesWikiLinks: facts.recognizesWikiLinks,
                                            recognizesObsidianEmbeds: facts.recognizesObsidianEmbeds,
                                            parsed: parsed, lineCrossings: &crossings)
        try Self.checkWindowEnd(windowTokens, crossings, in: windowText as NSString, atSourceEnd: NSMaxRange(newWindow) == new.length)
        guard !windowTokens.contains(where: { [.codeBlock, .frontmatter, .image].contains($0.kind) }) else { throw .hazardToken }

        // Styled as the full pass styles it: the leading blank line keeps a
        // first heading off location 0, as in the document.
        let styled: NSMutableAttributedString
        switch styling {
        case .highlight(let largerHeadings):
            styled = NSMutableAttributedString(string: windowText)
            styler.apply(windowTokens, to: styled, largerHeadings: largerHeadings)
        case .text(let baseAttributes):
            styled = NSMutableAttributedString(string: windowText, attributes: baseAttributes)
            styler.applyLayout(windowTokens, to: styled)
            #if canImport(AppKit)
            styled.fixAttributes(in: NSRange(location: 0, length: styled.length))
            #endif
        }

        // Commit: nothing below can fail.
        let shift = newWindow.location
        let placed = windowTokens.map { Token(range: NSRange(location: $0.range.location + shift, length: $0.range.length),
                                              kind: $0.kind, prefixLength: $0.prefixLength, nestingLevel: $0.nestingLevel) }
        let placedCrossings = crossings.map { NSRange(location: $0.location + shift, length: $0.length) }
        let windowHazards = MarkdownSpliceFacts.hazards(tokens: placed, lineCrossings: placedCrossings, literals: [], references: [], in: new)
        spliceTokens(Self.locationOrder(placed), oldWindow: oldWindow, delta: delta)
        if delta != 0 {
            let first = MarkdownSpliceFacts.count(of: codeBlockRanges) { $0.location < NSMaxRange(oldWindow) }
            for index in first..<codeBlockRanges.count { codeBlockRanges[index].location += delta }
        }
        facts.splice(oldWindow: oldWindow, newWindow: newWindow, windowLiterals: windowLiterals, windowHazards: windowHazards,
                     definitionMarkerDelta: markerDelta)
        source = newSource
        return Splice(replacedRange: oldWindow, replacement: styled, window: newWindow, sourceDelta: delta)
    }

    private mutating func spliceTokens(_ placed: [Token], oldWindow: NSRange, delta: Int) {
        let lower = MarkdownSpliceFacts.count(of: tokens) { $0.range.location < oldWindow.location }
        let upper = MarkdownSpliceFacts.count(of: tokens) { $0.range.location < NSMaxRange(oldWindow) }
        tokens.replaceSubrange(lower..<upper, with: placed)
        guard delta != 0 else { return }
        let first = lower + placed.count
        tokens.withUnsafeMutableBufferPointer { buffer in
            for index in first..<buffer.count {
                let token = buffer[index]
                buffer[index] = Token(range: NSRange(location: token.range.location + delta, length: token.range.length),
                                      kind: token.kind, prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
            }
        }
    }

    // MARK: - Checks

    /// The window's edges must be paragraph edges, so paragraph styles (header
    /// spacing, and the storage's paragraph-uniform fixing) see the same
    /// paragraphs in the window as in the document. A U+2028 or U+0085 line
    /// break ends a line but not a paragraph.
    private static func checkParagraphEdges(of window: NSRange, in source: NSString) throws(MarkdownSpliceDecline) {
        if window.location > 0 {
            guard MarkdownSegments.isParagraphBreak(source.character(at: window.location - 1)) else { throw .paragraphBoundary }
            // The leading blank line must be its own paragraph, or a heading
            // after it would start at the window's location 0 (no spacing).
            let first = MarkdownSegments.line(containing: window.location, in: source)
            if first.end > first.contentsEnd, first.end <= NSMaxRange(window),
               !MarkdownSegments.isParagraphBreak(source.character(at: first.end - 1)) { throw .paragraphBoundary }
        }
        if NSMaxRange(window) < source.length, window.length > 0,
           !MarkdownSegments.isParagraphBreak(source.character(at: NSMaxRange(window) - 1)) { throw .paragraphBoundary }
    }

    /// R4: no token (or tokenizer match) may reach the window's final line
    /// break, since the match could extend beyond the window in the full source.
    private static func checkWindowEnd(_ tokens: [Token], _ crossings: [NSRange], in window: NSString,
                                       atSourceEnd: Bool) throws(MarkdownSpliceDecline) {
        guard !atSourceEnd, window.length > 0 else { return }
        let last = MarkdownSegments.line(containing: window.length - 1, in: window)
        let limit = last.contentsEnd
        guard limit < last.end else { return }
        if tokens.contains(where: { NSMaxRange($0.range) > limit }) || crossings.contains(where: { NSMaxRange($0) > limit }) {
            throw .tokenReachesWindowEnd
        }
    }

    // MARK: - Order

    /// `tokens` sorted by location, then length, the tokenizer's kind order,
    /// prefix length and nesting level: a total order on distinct tokens, so
    /// two token lists compare equal as sets once sorted.
    public static func locationOrder(_ tokens: [Token]) -> [Token] {
        tokens.sorted { a, b in
            (a.range.location, a.range.length, a.kind.emissionRank, a.prefixLength, a.nestingLevel)
                < (b.range.location, b.range.length, b.kind.emissionRank, b.prefixLength, b.nestingLevel)
        }
    }
}

extension TokenKind {
    /// The tokenizer's emission order of kinds.
    var emissionRank: Int {
        switch self {
        case .codeBlock: 0
        case .h1: 1
        case .h2: 2
        case .h3: 3
        case .h4: 4
        case .h5: 5
        case .h6: 6
        case .boldItalic: 7
        case .bold: 8
        case .italic: 9
        case .strikethrough: 10
        case .codeInline: 11
        case .taskUnchecked: 12
        case .taskChecked: 13
        case .list: 14
        case .blockquote: 15
        case .image: 16
        case .wikiLink: 17
        case .link: 18
        case .autoLink: 19
        case .horizontalRule: 20
        case .tableHeader: 21
        case .tableSeparator: 22
        case .tableRow: 23
        case .frontmatter: 24
        case .footnoteReference: 25
        case .footnoteDefinition: 26
        }
    }
}
