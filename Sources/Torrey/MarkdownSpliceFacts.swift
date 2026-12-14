//
//  MarkdownSpliceFacts.swift
//  Torrey
//
//  What a window re-tokenize needs to know about the rest of the document,
//  and the check that an edit left it unchanged.
//

import TorreySyntax
import Foundation

/// Why an incremental (window) pass declined an edit. The caller then runs
/// its full pass, which is always correct.
nonisolated public enum MarkdownSpliceDecline: String, Error, CaseIterable, Sendable {
    /// The state is not exact (a debounced pass or an outside storage edit ran).
    case notExact
    /// The edit's range or new source does not fit the state's source.
    case invalidEdit
    /// R6: a line break inserted or removed.
    case lineBreak
    /// R6: a control character other than tab inserted or removed.
    case controlCharacter
    /// R6: U+FFFC inserted or removed.
    case objectReplacement
    /// R7: a line became blank or stopped being blank.
    case blankLineChange
    /// The window would exceed `MarkdownSegments.maximumWindowLength`.
    case windowTooLarge
    /// The old window touches a hazard (code, frontmatter, images, multi-line syntax).
    case hazard
    /// A window edge is not a paragraph edge (a U+2028 or U+0085 line break there).
    case paragraphBoundary
    /// The new window holds U+FE0E, whose font fallback depends on the fix schedule.
    case variationSelector
    /// R1: a touched line holds a fence run (``` or ~~~).
    case fence
    /// R2: `[` or `]` inserted or removed.
    case bracket
    /// R2: the touched lines' counts of `](`, `[]`, `()` or `![` changed.
    case linkStructure
    /// R2: a touched line holds `]:` (a possible link reference definition).
    case linkDefinition
    /// R2: a `)` inserted or removed could end a link reaching outside the window.
    case parenthesis
    /// The window holds `]:` (a possible link reference definition), or the
    /// document does and the new window holds `![`.
    case referenceDefinitions
    /// R3: the window's last non-blank line is an empty ATX heading.
    case emptyHeading
    /// R3: a heading and a bare `#` run would pair across the window's edge.
    case headingClosingSequence
    /// R4: a window token reaches the window's final line break.
    case tokenReachesWindowEnd
    /// R5: the edit could open, close or move frontmatter.
    case frontmatter
    /// The fact-check region would exceed `MarkdownSegments.maximumWindowLength`.
    case regionTooLarge
    /// The fact-check parse disagrees with the stored facts outside the window.
    case factsChanged
    /// The new window holds (part of) a code or HTML block.
    case blockLiteral
    /// The new window holds a code span or inline HTML spanning a line break.
    case multilineLiteral
    /// The new window holds an image.
    case reference
    /// The window's tokens include code-block, frontmatter or image tokens.
    case hazardToken
}

/// The swift-markdown facts and hazards an incremental pass needs, built from
/// a full pass's parse and tokenization without parsing again.
///
/// - `inlineLiterals`, `blockLiterals`: every code and HTML range, inline and
///   block (sorted by location).
/// - `references`: images (sorted by location).
/// - `hazards`: sorted, merged whole-line ranges a window must not touch: the
///   lines of code-block, frontmatter and image tokens, of any token or
///   tokenizer match spanning a line break, of block literals, of inline
///   literals spanning a line break, and of image references.
/// - `definitionMarkers`: occurrences of `]:`, an upper bound on link
///   reference definitions (which make `[...]` anywhere an image or a link).
///
/// After a splice, the facts after the window shift with the edit and those
/// inside it are replaced by the window's own (`splice`); the result equals
/// the facts of a full pass on the new source.
///
/// Render-only conditions are not built here. The Render integrator adds, as
/// in `MacListsPresentation`: segments where a rendered token lands outside
/// its own segment's rendered span (`rowsShowingForeignTokens`), and the
/// global non-authoritative states (`pairsByIndex` failing, overlapping
/// stage-0 edits, a segment boundary not mapping back to itself). See
/// `extraHazards` on `init`.
nonisolated public struct MarkdownSpliceFacts: Equatable, Sendable {
    /// Code spans and inline HTML, sorted by location.
    public private(set) var inlineLiterals: [NSRange]
    /// Code and HTML blocks, sorted by location.
    public private(set) var blockLiterals: [NSRange]
    /// Images, sorted by location.
    public private(set) var references: [MarkdownImageReference]
    /// Whole-line ranges no window may touch, sorted and merged.
    public private(set) var hazards: [NSRange]
    /// Occurrences of `]:` in the source.
    public private(set) var definitionMarkers: Int
    /// The frontmatter range (it starts at 0 and no splice changes it).
    public let frontmatter: NSRange?
    /// Whether the source's first line is a frontmatter delimiter (`---`, `+++`),
    /// closed or not. No splice changes it.
    public let opensWithDelimiter: Bool
    /// Whether the pass that built these facts recognized frontmatter.
    public let recognizesFrontmatter: Bool
    /// Whether the pass that built these facts recognized wikilinks.
    public let recognizesWikiLinks: Bool
    /// Whether the pass that built these facts recognized Obsidian `![[...]]` embeds.
    public let recognizesObsidianEmbeds: Bool

    /// The facts of a full pass over `source`: its `parsed` parse and its
    /// `tokens` and `lineCrossings` from
    /// `HighlightTokenizer.tokens(in:range:recognizesFrontmatter:parsed:lineCrossings:)`
    /// (or a `RenderResult`'s `syntax`, `sourceTokens` and `lineCrossings`).
    /// `extraHazards` (source ranges, extended to whole lines) is for
    /// conditions only the caller sees, such as Render's foreign tokens.
    public init(source: String, tokens: [Token], parsed: MarkdownImageParser.ParsedSource, lineCrossings: [NSRange],
                recognizesFrontmatter: Bool = true, recognizesWikiLinks: Bool = false,
                recognizesObsidianEmbeds: Bool = false, extraHazards: [NSRange] = []) {
        let ns = source as NSString
        let all = parsed.literalRanges(includeInline: true)
        let blocks = parsed.literalRanges(includeInline: false)
        let blockSet = Set(blocks)
        inlineLiterals = all.filter { !blockSet.contains($0) }.sorted(by: Self.precedes)
        blockLiterals = blocks.sorted(by: Self.precedes)
        references = parsed.references(recognizesFrontmatter: recognizesFrontmatter,
                                       recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            .sorted { Self.precedes($0.sourceRange, $1.sourceRange) }
        frontmatter = tokens.first { $0.kind == .frontmatter }?.range
        opensWithDelimiter = Self.opensWithDelimiter(ns)
        self.recognizesFrontmatter = recognizesFrontmatter
        self.recognizesWikiLinks = recognizesWikiLinks
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        definitionMarkers = Self.count("]:", in: ns, range: NSRange(location: 0, length: ns.length))
        hazards = Self.hazards(tokens: tokens, lineCrossings: lineCrossings + extraHazards,
                               literals: inlineLiterals.filter { Self.containsLineBreak($0, in: ns) } + blockLiterals,
                               references: references.map(\.sourceRange), in: ns)
    }

    // MARK: - Queries

    /// Whether some hazard intersects `range`. An empty range (the empty line
    /// after a source's final line break) also touches a hazard ending at it:
    /// a token whose trailing `\s*` reaches the source's end has no line of
    /// its own there to cover.
    public func hazardIntersects(_ range: NSRange) -> Bool {
        // Hazards are disjoint and sorted: only the last one starting before
        // the range's end can reach into it.
        guard range.length > 0 else {
            let upper = Self.count(of: hazards, where: { $0.location <= range.location })
            return upper > 0 && NSMaxRange(hazards[upper - 1]) >= range.location
        }
        let upper = Self.count(of: hazards, where: { $0.location < NSMaxRange(range) })
        return upper > 0 && NSIntersectionRange(hazards[upper - 1], range).length > 0
    }

    /// The inline literals inside `window`, rebased to its start.
    func inlineLiterals(in window: NSRange) -> [NSRange] {
        let lower = Self.count(of: inlineLiterals) { $0.location < window.location }
        let upper = Self.count(of: inlineLiterals) { $0.location < NSMaxRange(window) }
        return inlineLiterals[lower..<upper].map { NSRange(location: $0.location - window.location, length: $0.length) }
    }

    /// Whether a stored block literal or the frontmatter holds `location`
    /// strictly inside (a block starting there does not).
    func blockHolds(_ location: Int) -> Bool {
        if let frontmatter, location > frontmatter.location, location < NSMaxRange(frontmatter) { return true }
        let upper = Self.count(of: blockLiterals) { $0.location < location }
        return upper > 0 && NSMaxRange(blockLiterals[upper - 1]) > location
    }

    // MARK: - Fact check

    /// The exact inline literals of `newWindow` in `new` (the source after an
    /// edit that changed only `oldWindow` of the old source into it), or why
    /// they cannot be known locally.
    ///
    /// Parses the region from the last *safe start* at or before the window's
    /// first segment to the first safe start at or after its end (or the
    /// source's end). A safe start is the source's start, or a line that
    /// begins in column 0 with a non-space, follows a CommonMark blank line
    /// (only spaces and tabs, ended by LF or CR), and lies in no stored block
    /// literal or frontmatter. No paragraph, list item, quote or indented code
    /// continues onto such a line, and any fence or HTML block spanning it is
    /// a stored hazard, so the parse of the source from there on does not
    /// depend on what precedes it (link reference definitions aside, which
    /// the rules keep out). Outside the window, the region's literals and
    /// images must equal the stored ones; inside it there may be no block
    /// literal, no literal spanning a line break, and no image.
    func checkedLiterals(oldWindow: NSRange, newWindow: NSRange, in new: NSString) throws(MarkdownSpliceDecline) -> [NSRange] {
        let delta = newWindow.length - oldWindow.length
        let limit = MarkdownSegments.maximumWindowLength
        // A position after the window in the new source, in the old one.
        func oldPosition(_ location: Int) -> Int { location >= NSMaxRange(newWindow) ? location - delta : location }

        // Region start: the window's first non-blank line, or a safe start before it.
        var start = newWindow.location
        while start < NSMaxRange(newWindow) {
            let line = MarkdownSegments.line(containing: start, in: new)
            if !MarkdownSegments.isBlank(line, in: new) || line.end <= start { break }
            start = line.end
        }
        start = min(start, NSMaxRange(newWindow))
        while !isSafeStart(start, in: new, oldLocation: oldPosition(start)) {
            start = MarkdownSegments.line(containing: start - 1, in: new).start
            guard newWindow.location - start <= limit else { throw .regionTooLarge }
        }
        // Region end: the first safe start at or after the window's end.
        var end = NSMaxRange(newWindow)
        while end < new.length, !isSafeStart(end, in: new, oldLocation: oldPosition(end)) {
            end = MarkdownSegments.line(containing: end, in: new).end
            guard end - NSMaxRange(newWindow) <= limit else { throw .regionTooLarge }
        }
        let region = NSRange(location: start, length: end - start)
        guard region.length <= limit + newWindow.length else { throw .regionTooLarge }

        let parsed = MarkdownImageParser.ParsedSource(new.substring(with: region))
        let all = parsed.literalRanges(includeInline: true)
        let blockSet = Set(parsed.literalRanges(includeInline: false))
        let rebase = { (range: NSRange) in NSRange(location: range.location + region.location, length: range.length) }

        // Partition the region's facts by the new window.
        func side(_ range: NSRange) -> Int {  // -1 outside, 0 inside, 1 crossing an edge
            if NSMaxRange(range) <= newWindow.location || range.location >= NSMaxRange(newWindow) { return -1 }
            if range.location >= newWindow.location, NSMaxRange(range) <= NSMaxRange(newWindow) { return 0 }
            return 1
        }
        var windowLiterals: [NSRange] = [], outsideInline: [NSRange] = [], outsideBlock: [NSRange] = []
        for literal in all {
            let range = rebase(literal)
            let isBlock = blockSet.contains(literal)
            switch side(range) {
            case -1: if isBlock { outsideBlock.append(range) } else { outsideInline.append(range) }
            case 0:
                if isBlock { throw .blockLiteral }
                if Self.containsLineBreak(range, in: new) { throw .multilineLiteral }
                windowLiterals.append(range)
            default: throw isBlock ? .blockLiteral : .multilineLiteral
            }
        }
        let frontmatterAware = region.location == 0 && recognizesFrontmatter
        var outsideReferences: [MarkdownImageReference] = []
        for reference in parsed.references(recognizesFrontmatter: frontmatterAware,
                                           recognizesObsidianEmbeds: recognizesObsidianEmbeds) {
            let shifted = reference.shifted(by: region.location)
            guard side(shifted.sourceRange) == -1 else { throw .reference }
            outsideReferences.append(shifted)
        }

        // The stored facts of the region outside the window, in new coordinates.
        func stored<T>(_ items: [T], location: (T) -> Int, shift: (T) -> T) -> [T] {
            let beforeLower = Self.count(of: items) { location($0) < region.location }
            let beforeUpper = Self.count(of: items) { location($0) < oldWindow.location }
            let afterLower = Self.count(of: items) { location($0) < NSMaxRange(oldWindow) }
            let afterUpper = Self.count(of: items) { location($0) < NSMaxRange(region) - delta }
            return Array(items[beforeLower..<max(beforeLower, beforeUpper)])
                + items[afterLower..<max(afterLower, afterUpper)].map(shift)
        }
        let shiftRange = { (range: NSRange) in NSRange(location: range.location + delta, length: range.length) }
        guard stored(inlineLiterals, location: \.location, shift: shiftRange) == outsideInline.sorted(by: Self.precedes),
              stored(blockLiterals, location: \.location, shift: shiftRange) == outsideBlock.sorted(by: Self.precedes),
              stored(references, location: \.sourceRange.location, shift: { $0.shifted(by: delta) })
                == outsideReferences.sorted(by: { Self.precedes($0.sourceRange, $1.sourceRange) })
        else { throw .factsChanged }
        return windowLiterals.sorted(by: Self.precedes)
    }

    /// See `checkedLiterals`. `oldLocation` is `location` in the stored facts' source.
    private func isSafeStart(_ location: Int, in source: NSString, oldLocation: Int) -> Bool {
        if location == 0 { return true }
        guard location < source.length else { return false }
        let first = source.character(at: location)
        guard first != 0x20, first != 0x09, !MarkdownSegments.isLineBreak(first) else { return false }
        var index = location - 1
        let terminator = source.character(at: index)
        guard terminator == 0x0A || terminator == 0x0D else { return false }
        if terminator == 0x0A, index > 0, source.character(at: index - 1) == 0x0D { index -= 1 }
        // The CommonMark line before: only spaces and tabs back to a line break or the start.
        index -= 1
        while index >= 0 {
            let unit = source.character(at: index)
            if unit == 0x0A || unit == 0x0D { break }
            guard unit == 0x20 || unit == 0x09 else { return false }
            index -= 1
        }
        return !blockHolds(oldLocation)
    }

    // MARK: - Splicing

    /// The facts after `oldWindow` became `newWindow` (same start): facts
    /// after the window shift, and the window's are replaced by
    /// `windowLiterals` (inline, no line breaks) and `windowHazards` (whole
    /// lines). Render may also supply a verified, self-contained code fence.
    mutating func splice(oldWindow: NSRange, newWindow: NSRange, windowLiterals: [NSRange], windowHazards: [NSRange],
                         definitionMarkerDelta: Int, windowBlocks: [NSRange] = []) {
        let delta = newWindow.length - oldWindow.length
        Self.splice(&inlineLiterals, oldWindow: oldWindow, with: windowLiterals, delta: delta, location: \.location) {
            NSRange(location: $0.location + delta, length: $0.length)
        }
        Self.splice(&blockLiterals, oldWindow: oldWindow, with: windowBlocks, delta: delta, location: \.location) {
            NSRange(location: $0.location + delta, length: $0.length)
        }
        Self.splice(&references, oldWindow: oldWindow, with: [], delta: delta, location: \.sourceRange.location) {
            $0.shifted(by: delta)
        }
        let lower = Self.count(of: hazards) { $0.location < oldWindow.location }
        Self.splice(&hazards, oldWindow: oldWindow, with: windowHazards, delta: delta, location: \.location) {
            NSRange(location: $0.location + delta, length: $0.length)
        }
        // Merge across the window's edges, as a full build would.
        var index = max(0, lower - 1)
        let last = min(hazards.count - 1, lower + windowHazards.count)
        var end = last
        while index < end, index + 1 < hazards.count {
            if hazards[index + 1].location <= NSMaxRange(hazards[index]) {
                let merged = max(NSMaxRange(hazards[index]), NSMaxRange(hazards[index + 1]))
                hazards[index].length = merged - hazards[index].location
                hazards.remove(at: index + 1)
                end -= 1
            } else {
                index += 1
            }
        }
        definitionMarkers += definitionMarkerDelta
    }

    /// Replaces the items located in `oldWindow` with `replacement` and shifts later ones.
    private static func splice<T>(_ items: inout [T], oldWindow: NSRange, with replacement: [T], delta: Int,
                                  location: (T) -> Int, shift: (T) -> T) {
        let lower = count(of: items) { location($0) < oldWindow.location }
        let upper = count(of: items) { location($0) < NSMaxRange(oldWindow) }
        items.replaceSubrange(lower..<upper, with: replacement)
        guard delta != 0 else { return }
        let first = lower + replacement.count
        items.withUnsafeMutableBufferPointer { buffer in
            for index in first..<buffer.count { buffer[index] = shift(buffer[index]) }
        }
    }

    // MARK: - Helpers

    /// The hazards of tokens, tokenizer line crossings, literals and image
    /// references: whole lines, sorted and merged.
    static func hazards(tokens: some Sequence<Token>, lineCrossings: [NSRange], literals: [NSRange], references: [NSRange],
                        in source: NSString) -> [NSRange] {
        var ranges = lineCrossings + literals + references
        for token in tokens {
            switch token.kind {
            case .codeBlock, .frontmatter, .image: ranges.append(token.range)
            default: if containsLineBreak(token.range, in: source) { ranges.append(token.range) }
            }
        }
        return merged(ranges.map { MarkdownSegments.lines(touching: $0, in: source) })
    }

    static let lineBreaks = CharacterSet(charactersIn: "\n\r\u{85}\u{2028}\u{2029}")

    static func containsLineBreak(_ range: NSRange, in source: NSString) -> Bool {
        guard range.length > 0, NSMaxRange(range) <= source.length else { return range.length > 0 }
        return source.rangeOfCharacter(from: lineBreaks, options: .literal, range: range).location != NSNotFound
    }

    static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: precedes) {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// Location order, shorter first.
    static func precedes(_ a: NSRange, _ b: NSRange) -> Bool {
        (a.location, a.length) < (b.location, b.length)
    }

    /// Occurrences of `needle` in `range` of `source`, not overlapping.
    static func count(_ needle: String, in source: NSString, range: NSRange) -> Int {
        var count = 0, location = range.location
        while location < NSMaxRange(range) {
            let found = source.range(of: needle, options: .literal, range: NSRange(location: location, length: NSMaxRange(range) - location))
            guard found.location != NSNotFound else { break }
            count += 1
            location = NSMaxRange(found)
        }
        return count
    }

    /// Whether the first line, trimmed of `.whitespaces`, is `---` or `+++`.
    static func opensWithDelimiter(_ source: NSString) -> Bool {
        let line = MarkdownSegments.line(containing: 0, in: source)
        let first = source.substring(with: line.contents).trimmingCharacters(in: .whitespaces)
        return first == "---" || first == "+++"
    }

    /// The length of the prefix of `items` satisfying `isBefore`, which must
    /// hold for a prefix and fail for the rest.
    static func count<T>(of items: [T], where isBefore: (T) -> Bool) -> Int {
        var low = 0, high = items.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(items[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
