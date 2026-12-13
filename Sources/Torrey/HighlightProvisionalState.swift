//
//  HighlightProvisionalState.swift
//  Torrey
//
//  A large document's Highlight or Text state while edits the window splice
//  declines wait for a full pass made off the main actor.
//

import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The Highlight or Text state of a storage some of whose windows were
/// restyled on their own, after edits `HighlightPresentation.edit` declined.
///
/// Each edit replaces the window around it (its segments, or its paragraphs
/// when they are too long) with the window tokenized and styled alone, which
/// is close to a full pass but not equal to it: a fence the edit opens, say,
/// shows only in its window. Every paragraph whose attributes may therefore
/// differ from the last exact state's is `dirty`.
///
/// A full pass over the final source then needs installing only where it can
/// differ from the storage (`installRanges(fullTokens:)`). Outside `dirty` the
/// storage holds the last exact state's attributes, moved with the edits, and
/// those depend, paragraph by paragraph, only on the paragraph's text, the
/// tokens covering it and whether it starts the source: every attribute a
/// full pass writes lies inside its token's range or line (checked-task text,
/// table pipes, blockquote prefixes), paragraph styles are uniform per
/// paragraph. Header spacing also depends on the preceding line being blank. So
/// a paragraph outside `dirty` that the full pass's tokens cover exactly as
/// the exact state's tokens did needs nothing; the others are installed.
nonisolated public struct HighlightProvisionalState: Sendable {
    /// The source the storage shows.
    public private(set) var source: String
    /// The tokens shown: the last exact state's, moved with the edits, and
    /// each restyled window's own (location order). Approximate inside `dirty`.
    public private(set) var tokens: [Token]
    /// Code-block ranges as shown, moved with the edits (location order).
    public private(set) var codeBlockRanges: [NSRange]
    /// Whole paragraphs whose attributes may differ from the last exact
    /// state's, sorted, disjoint and not touching; nil when nothing is known
    /// (the state began from a storage that was not exact).
    public private(set) var dirty: [NSRange]?
    /// The last exact state's tokens that no restyled window reached, moved
    /// with the edits (location order). Every token of that state meeting a
    /// paragraph outside `dirty` is one of them: those a window reached
    /// made their paragraphs dirty.
    private var exactTokens: [Token]
    /// Whether the window tokenizations recognize frontmatter (at the source's start only).
    public let recognizesFrontmatter: Bool
    /// Whether the window tokenizations recognize wikilinks.
    public let recognizesWikiLinks: Bool
    /// Whether the window tokenizations recognize Obsidian `![[...]]` embeds.
    public let recognizesObsidianEmbeds: Bool
    /// Edits applied since the state began.
    public private(set) var edits = 0

    /// Begins from an exact state: nothing is dirty yet.
    public init(exact presentation: HighlightPresentation) {
        source = presentation.source
        tokens = presentation.tokens
        codeBlockRanges = presentation.codeBlockRanges
        exactTokens = presentation.tokens
        dirty = []
        recognizesFrontmatter = presentation.facts.recognizesFrontmatter
        recognizesWikiLinks = presentation.facts.recognizesWikiLinks
        recognizesObsidianEmbeds = presentation.facts.recognizesObsidianEmbeds
    }

    /// Begins from a storage showing `source` whose attributes are not known
    /// to equal any full pass (`tokens` and `codeBlockRanges` are what it shows).
    public init(source: String, tokens: [Token], codeBlockRanges: [NSRange], recognizesFrontmatter: Bool = true,
                recognizesWikiLinks: Bool = false, recognizesObsidianEmbeds: Bool = false) {
        self.source = source
        self.tokens = HighlightPresentation.locationOrder(tokens)
        self.codeBlockRanges = codeBlockRanges.sorted(by: MarkdownSpliceFacts.precedes)
        exactTokens = []
        dirty = nil
        self.recognizesFrontmatter = recognizesFrontmatter
        self.recognizesWikiLinks = recognizesWikiLinks
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
    }

    /// Forgets what the storage's attributes are: an edit not made through
    /// `edit` changed them (`source` is the text the storage shows now).
    public mutating func markUnknown(source: String) {
        self.source = source
        dirty = nil
        exactTokens = []
    }

    // MARK: - Edits

    /// Replaces `range` of the source with `replacement` (`newSource` is the
    /// result) and restyles the window around it on its own. The returned
    /// splice's `replacement` replaces its `replacedRange` in the storage.
    public mutating func edit(_ range: NSRange, replacement: String, newSource: String, styling: HighlightPresentation.Styling,
                              styler: HighlightStyler, tokenizer: HighlightTokenizer) -> HighlightPresentation.Splice {
        let old = source as NSString, new = newSource as NSString
        let insertedLength = (replacement as NSString).length
        let delta = insertedLength - range.length
        precondition(range.location >= 0 && NSMaxRange(range) <= old.length && new.length == old.length + delta, "edit does not fit the source")

        var (oldWindow, newWindow) = MarkdownSegments.windows(old: old, new: new, replacing: range, with: insertedLength)
            ?? Self.paragraphWindows(old: old, new: new, replacing: range, with: insertedLength)
        if max(oldWindow.length, newWindow.length) > MarkdownSegments.maximumWindowLength {
            // A window too long to restyle at once: only the inserted text, styled alone.
            (oldWindow, newWindow) = (range, NSRange(location: range.location, length: insertedLength))
        }

        let windowText = new.substring(with: newWindow)
        var crossings: [NSRange] = []
        let windowTokens = tokenizer.tokens(in: windowText, recognizesFrontmatter: recognizesFrontmatter && newWindow.location == 0,
                                            recognizesWikiLinks: recognizesWikiLinks,
                                            recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                                            parsed: MarkdownImageParser.ParsedSource(windowText), lineCrossings: &crossings)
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
        let placed = HighlightPresentation.locationOrder(windowTokens.map {
            Token(range: NSRange(location: $0.range.location + newWindow.location, length: $0.range.length),
                  kind: $0.kind, prefixLength: $0.prefixLength, nestingLevel: $0.nestingLevel)
        })

        // Shown tokens and code blocks: the window's replace those starting in it.
        Self.splice(&tokens, oldWindow: oldWindow, delta: delta, with: placed)
        Self.splice(&codeBlockRanges, oldWindow: oldWindow, edit: range, delta: delta,
                    with: placed.filter { $0.kind == TokenKind.codeBlock }.map { $0.range })

        if let dirty {
            /// A range meeting or touching the old window, in the new source:
            /// its parts outside the window keep their text, and the window
            /// becomes the new one.
            func moved(_ old: NSRange) -> NSRange {
                let start = old.location < oldWindow.location ? old.location : newWindow.location
                let end = NSMaxRange(old) > NSMaxRange(oldWindow) ? NSMaxRange(old) + delta : NSMaxRange(newWindow)
                return NSRange(location: start, length: max(0, end - start))
            }
            // The new window is dirty, and so are the paragraphs of the exact
            // tokens the old one reaches, which leave the exact ones (their
            // writes outside the window stay in the storage).
            var added = [moved(oldWindow)]
            var kept: [Token] = []
            kept.reserveCapacity(exactTokens.count)
            for token in exactTokens {
                if Self.meets(token.range, oldWindow) {
                    added.append(moved(token.range))
                } else if token.range.location >= NSMaxRange(oldWindow) {
                    kept.append(Self.shifted(token, by: delta))
                } else {
                    kept.append(token)
                }
            }
            exactTokens = kept
            let shifted = dirty.map { range in
                if NSMaxRange(range) < oldWindow.location { return range }
                if range.location > NSMaxRange(oldWindow) { return NSRange(location: range.location + delta, length: range.length) }
                return moved(range)
            }
            self.dirty = Self.normalized(shifted + added, in: new)
        }
        source = newSource
        edits += 1
        return HighlightPresentation.Splice(replacedRange: oldWindow, replacement: styled, window: newWindow, sourceDelta: delta)
    }

    // MARK: - Installing a full pass

    /// The ranges of `source` where a full pass over it (whose tokens, in any
    /// order, are `fullTokens`) must replace the storage's attributes for the
    /// storage to equal the full pass everywhere: sorted, disjoint whole
    /// paragraphs. Nil when that is the whole source (nothing is known).
    public func installRanges(fullTokens: [Token]) -> [NSRange]? {
        guard let dirty else { return nil }
        let text = source as NSString
        var ranges = dirty
        // Reconcile the document-start exception and headings following an edited paragraph.
        let dirtyEnds = Set(dirty.map(NSMaxRange))
        if text.length > 0 { ranges.append(NSRange(location: 0, length: 0)) }
        // An exact token meeting a dirty paragraph has no counterpart among
        // the tokens wholly outside; unmatched, its paragraphs install.
        var outside: [Token] = []
        outside.reserveCapacity(fullTokens.count)
        for token in fullTokens {
            guard let index = Self.firstMeeting(token.range, in: dirty) else {
                if token.kind.isHeading, dirtyEnds.contains(token.range.location) { ranges.append(token.range) }
                outside.append(token)
                continue
            }
            // A token reaching out of the dirty paragraphs writes outside them.
            let holder = dirty[index]
            if token.range.location < holder.location || NSMaxRange(token.range) > NSMaxRange(holder) { ranges.append(token.range) }
        }
        // Tokens wholly outside: every one the exact state lacked or had is a difference.
        outside = HighlightPresentation.locationOrder(outside)
        var i = 0, j = 0
        while i < exactTokens.count || j < outside.count {
            if i < exactTokens.count, j < outside.count, Self.same(exactTokens[i], outside[j]) {
                i += 1; j += 1
            } else if j >= outside.count || (i < exactTokens.count && Self.precedes(exactTokens[i], outside[j])) {
                ranges.append(exactTokens[i].range); i += 1
            } else {
                ranges.append(outside[j].range); j += 1
            }
        }
        return Self.normalized(ranges, in: text)
    }

    // MARK: - Helpers

    /// Paragraph windows (`paragraphRange(for:)`) around an edit, grown until
    /// the text before and after them is the same in both sources.
    static func paragraphWindows(old: NSString, new: NSString, replacing range: NSRange, with length: Int) -> (old: NSRange, new: NSRange) {
        let delta = length - range.length
        var start = range.location, oldEnd = NSMaxRange(range)
        while true {
            let oldWindow = old.paragraphRange(for: NSRange(location: start, length: oldEnd - start))
            let newWindow = new.paragraphRange(for: NSRange(location: start, length: oldEnd + delta - start))
            let lower = min(oldWindow.location, newWindow.location)
            let upper = max(NSMaxRange(oldWindow), NSMaxRange(newWindow) - delta)
            if oldWindow.location == lower, newWindow.location == lower, NSMaxRange(oldWindow) == upper, NSMaxRange(newWindow) == upper + delta {
                return (oldWindow, newWindow)
            }
            start = lower
            oldEnd = upper
        }
    }

    /// Whether `token` and `range` share a code unit, or an empty token lies
    /// at the start of or inside `range` (its paragraph is `range`'s).
    static func meets(_ token: NSRange, _ range: NSRange) -> Bool {
        if token.length == 0 {
            return token.location >= range.location && (token.location < NSMaxRange(range) || (range.length == 0 && token.location == range.location))
        }
        if range.length == 0 { return range.location > token.location && range.location < NSMaxRange(token) }
        return token.location < NSMaxRange(range) && NSMaxRange(token) > range.location
    }

    /// The index of the range of `ranges` (sorted, disjoint) that `token` meets first, if any.
    static func firstMeeting(_ token: NSRange, in ranges: [NSRange]) -> Int? {
        // The first range ending after the token's start (or at it, for an empty token).
        var index = MarkdownSpliceFacts.count(of: ranges) { NSMaxRange($0) <= token.location && !(token.length == 0 && $0.length == 0 && $0.location == token.location) }
        while index < ranges.count, ranges[index].location <= NSMaxRange(token) {
            if meets(token, ranges[index]) { return index }
            index += 1
        }
        return nil
    }

    /// `ranges` grown to whole paragraphs, sorted and merged (touching ones too).
    static func normalized(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        let paragraphs = ranges.map { range -> NSRange in
            let location = min(range.location, text.length)
            let clipped = NSRange(location: location, length: max(0, min(NSMaxRange(range), text.length) - location))
            return text.paragraphRange(for: clipped)
        }.sorted(by: MarkdownSpliceFacts.precedes)
        var merged: [NSRange] = []
        for range in paragraphs {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    static func shifted(_ token: Token, by delta: Int) -> Token {
        Token(range: NSRange(location: token.range.location + delta, length: token.range.length),
              kind: token.kind, prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
    }

    /// `tokens` (location order) with those starting in `oldWindow` replaced
    /// by `placed` and those after it moved by `delta`.
    static func splice(_ tokens: inout [Token], oldWindow: NSRange, delta: Int, with placed: [Token]) {
        let lower = MarkdownSpliceFacts.count(of: tokens) { $0.range.location < oldWindow.location }
        let upper = MarkdownSpliceFacts.count(of: tokens) { $0.range.location < NSMaxRange(oldWindow) }
        tokens.replaceSubrange(lower..<upper, with: placed)
        if delta != 0 {
            tokens.withUnsafeMutableBufferPointer { buffer in
                for index in (lower + placed.count)..<buffer.count { buffer[index] = shifted(buffer[index], by: delta) }
            }
        }
    }

    /// Code-block ranges (location order) with those starting in `oldWindow`
    /// replaced by `placed`, those after it moved, and those holding the edit resized.
    static func splice(_ ranges: inout [NSRange], oldWindow: NSRange, edit: NSRange, delta: Int, with placed: [NSRange]) {
        let lower = MarkdownSpliceFacts.count(of: ranges) { $0.location < oldWindow.location }
        let upper = MarkdownSpliceFacts.count(of: ranges) { $0.location < NSMaxRange(oldWindow) }
        ranges.replaceSubrange(lower..<upper, with: placed)
        for index in 0..<lower where NSMaxRange(ranges[index]) > edit.location {
            ranges[index].length = max(0, ranges[index].length + delta)
        }
        if delta != 0 {
            for index in (lower + placed.count)..<ranges.count { ranges[index].location += delta }
        }
    }

    static func same(_ a: Token, _ b: Token) -> Bool {
        a.range == b.range && a.kind == b.kind && a.prefixLength == b.prefixLength && a.nestingLevel == b.nestingLevel
    }

    /// `HighlightPresentation.locationOrder`'s order.
    static func precedes(_ a: Token, _ b: Token) -> Bool {
        (a.range.location, a.range.length, a.kind.emissionRank, a.prefixLength, a.nestingLevel)
            < (b.range.location, b.range.length, b.kind.emissionRank, b.prefixLength, b.nestingLevel)
    }
}
