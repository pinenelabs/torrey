//
//  MarkdownWikiLink.swift
//  Torrey
//
//  UTF-16 parser for opt-in `[[target]]` and `[[target|alias]]` wikilinks,
//  plus shared link-resolution types consumed by `MarkdownRenderer` and `TorreyEditor`.
//

import Foundation

/// A parsed link target passed to `MarkdownRenderer.linkResolver`.
nonisolated public enum MarkdownLinkTarget: Sendable, Equatable {
    case standard(destination: String)
    case wiki(raw: String, target: String, fragment: String?, alias: String?)
}

/// A resolved link URL and whether it points to a missing/unresolved target.
nonisolated public struct MarkdownResolvedLink: Sendable, Equatable {
    public let url: URL
    public let isUnresolved: Bool

    public init(url: URL, isUnresolved: Bool = false) {
        self.url = url
        self.isUnresolved = isUnresolved
    }
}

/// A single-line `[[...]]` wikilink in UTF-16 coordinates of its source string.
nonisolated public struct MarkdownWikiLink: Sendable, Equatable {
    /// Full `[[...]]` token range in UTF-16 coordinates.
    public let range: NSRange
    /// Exact contiguous UTF-16 subrange inside `range` preserved when syntax is stripped.
    public let keptRange: NSRange
    /// Raw interior substring between `[[` and `]]`.
    public let raw: String
    /// Raw target before `|` / `\|`, trimmed of horizontal whitespace.
    public let rawTarget: String
    /// Target page/path before `#`, trimmed of horizontal whitespace (`""` for `[[#Section]]`).
    public let target: String
    /// Optional heading/block fragment after `#` (`nil` when no `#` is present).
    public let fragment: String?
    /// Optional display alias after `|` or `\|` (`nil` when no pipe is present or alias is empty).
    public let alias: String?

    /// The `MarkdownLinkTarget` representation passed to `linkResolver`.
    public var linkTarget: MarkdownLinkTarget {
        .wiki(raw: raw, target: target, fragment: fragment, alias: alias)
    }

    private static let openBracket: unichar = 0x5B   // [
    private static let closeBracket: unichar = 0x5D  // ]
    private static let bang: unichar = 0x21          // !
    private static let backslash: unichar = 0x5C     // \
    private static let pipe: unichar = 0x7C          // |
    private static let hash: unichar = 0x23          // #
    private static let slash: unichar = 0x2F         // /
    private static let dot: unichar = 0x2E           // .
    private static let space: unichar = 0x20         // ' '
    private static let tab: unichar = 0x09           // '\t'
    private static let backtick: unichar = 0x60      // `

    /// Parses a standalone `[[...]]` token string whose coordinates start at `0`.
    public static func parse(token: NSString) -> MarkdownWikiLink? {
        guard let link = parse(in: token, at: 0, limit: token.length),
              link.range.location == 0,
              link.range.length == token.length else {
            return nil
        }
        return link
    }

    /// Parses a wikilink opening with `[[` at `openingLocation` in `source` (bounded by `limit`).
    public static func parse(in source: NSString, at openingLocation: Int, limit: Int? = nil) -> MarkdownWikiLink? {
        switch parseCandidate(in: source, at: openingLocation, limit: limit ?? source.length) {
        case .matched(let link): return link
        case .rejected: return nil
        }
    }

    package enum ParseOutcome {
        case matched(MarkdownWikiLink)
        /// Rejected at `openingLocation`, along with the earliest offset where a subsequent `[[` can begin.
        case rejected(nextSearchLocation: Int)
    }

    /// Parses a wikilink at `openingLocation`, returning either the matched `MarkdownWikiLink`
    /// or the earliest UTF-16 offset where another `[[` could start (guaranteeing O(n) scanning).
    package static func parseCandidate(in source: NSString, at openingLocation: Int, limit: Int) -> ParseOutcome {
        let endLimit = min(limit, source.length)
        guard openingLocation >= 0, openingLocation + 4 < endLimit else {
            return .rejected(nextSearchLocation: endLimit)
        }
        guard source.character(at: openingLocation) == openBracket,
              source.character(at: openingLocation + 1) == openBracket else {
            return .rejected(nextSearchLocation: openingLocation + 1)
        }

        // `![[` is an image embed, not a wikilink, unless the `!` is escaped (`\![[Page]]`
        // is a literal `!` before a wikilink); `\[[` (odd backslashes) is escaped literal text.
        func backslashes(before location: Int) -> Int {
            var count = 0
            var lookbehind = location - 1
            while lookbehind >= 0, source.character(at: lookbehind) == backslash {
                count += 1
                lookbehind -= 1
            }
            return count
        }
        if openingLocation > 0, source.character(at: openingLocation - 1) == bang,
           backslashes(before: openingLocation - 1).isMultiple(of: 2) {
            return .rejected(nextSearchLocation: openingLocation + 1)
        }
        guard backslashes(before: openingLocation).isMultiple(of: 2) else {
            return .rejected(nextSearchLocation: openingLocation + 1)
        }

        let interiorStart = openingLocation + 2
        var closeStart = NSNotFound
        var cursor = interiorStart
        while cursor < endLimit {
            let unit = source.character(at: cursor)
            if MarkdownSegments.isLineBreak(unit) {
                return .rejected(nextSearchLocation: cursor + 1)
            }
            if unit == openBracket {
                // If `[[[` (`cursor == interiorStart`), `openingLocation + 1` may start `[[`.
                // Otherwise `(interiorStart..<cursor)` held no `[`, so the next `[` is `cursor`.
                return .rejected(nextSearchLocation: cursor == interiorStart ? openingLocation + 1 : cursor)
            }
            if unit == closeBracket {
                guard cursor + 1 < endLimit, source.character(at: cursor + 1) == closeBracket else {
                    return .rejected(nextSearchLocation: cursor + 1)
                }
                closeStart = cursor
                break
            }
            cursor += 1
        }
        guard closeStart != NSNotFound else {
            return .rejected(nextSearchLocation: endLimit)
        }

        let tokenEnd = closeStart + 2
        let tokenRange = NSRange(location: openingLocation, length: tokenEnd - openingLocation)
        let interiorRange = NSRange(location: interiorStart, length: closeStart - interiorStart)

        // Split interior on the first `|`. Support both `[[Target|Alias]]` and `[[Target\|Alias]]`:
        // when an odd run of `\` immediately precedes `|`, the final `\` escapes the separator.
        var pipeIndex = NSNotFound
        for idx in interiorStart..<closeStart where source.character(at: idx) == pipe {
            pipeIndex = idx
            break
        }

        let rawTargetRange: NSRange
        let aliasRange: NSRange?
        if pipeIndex != NSNotFound {
            var pipeBackslashes = 0
            var b = pipeIndex - 1
            while b >= interiorStart, source.character(at: b) == backslash {
                pipeBackslashes += 1
                b -= 1
            }
            let rawTargetEnd = pipeBackslashes.isMultiple(of: 2) ? pipeIndex : (pipeIndex - 1)
            rawTargetRange = NSRange(location: interiorStart, length: rawTargetEnd - interiorStart)
            aliasRange = NSRange(location: pipeIndex + 1, length: closeStart - (pipeIndex + 1))
        } else {
            rawTargetRange = interiorRange
            aliasRange = nil
        }

        let trimmedTargetRange = trimHorizontalWhitespace(in: source, range: rawTargetRange)
        guard trimmedTargetRange.length > 0 else {
            return .rejected(nextSearchLocation: tokenEnd)
        }

        // Split `trimmedTargetRange` on the first `#` into `target` and optional `fragment`.
        var hashIndex = NSNotFound
        for idx in trimmedTargetRange.location..<NSMaxRange(trimmedTargetRange) where source.character(at: idx) == hash {
            hashIndex = idx
            break
        }

        let targetRange: NSRange
        let fragmentRange: NSRange?
        if hashIndex != NSNotFound {
            targetRange = trimHorizontalWhitespace(
                in: source,
                range: NSRange(location: trimmedTargetRange.location, length: hashIndex - trimmedTargetRange.location)
            )
            let rawFragmentRange = NSRange(
                location: hashIndex + 1,
                length: NSMaxRange(trimmedTargetRange) - (hashIndex + 1)
            )
            let trimmedFragment = trimHorizontalWhitespace(in: source, range: rawFragmentRange)
            if targetRange.length == 0, trimmedFragment.length == 0 {
                // `[[#]]` has neither page target nor section fragment.
                return .rejected(nextSearchLocation: tokenEnd)
            }
            fragmentRange = trimmedFragment
        } else {
            targetRange = trimmedTargetRange
            fragmentRange = nil
        }

        let targetDisplayRange = computeTargetDisplayRange(
            in: source,
            targetRange: targetRange,
            fragmentRange: fragmentRange
        )

        let keptRange: NSRange
        let alias: String?
        if let aliasRange, trimHorizontalWhitespace(in: source, range: aliasRange).length > 0 {
            keptRange = aliasRange
            alias = source.substring(with: aliasRange)
        } else {
            keptRange = targetDisplayRange
            alias = nil
        }

        assert(keptRange.location >= tokenRange.location + 2
               && NSMaxRange(keptRange) <= NSMaxRange(tokenRange) - 2
               && keptRange.length > 0,
               "MarkdownWikiLink keptRange must be non-empty and strictly inside [[...]]")

        let link = MarkdownWikiLink(
            range: tokenRange,
            keptRange: keptRange,
            raw: source.substring(with: interiorRange),
            rawTarget: source.substring(with: trimmedTargetRange),
            target: source.substring(with: targetRange),
            fragment: fragmentRange.map { source.substring(with: $0) },
            alias: alias
        )
        return .matched(link)
    }

    /// Matched inline-code backtick spans on a single line (including opening and closing backtick runs),
    /// using the same unescaped-backtick rule as `MarkdownTableLine` and `MarkdownTableSource`.
    package static func closedBacktickSpans(in line: NSString) -> [NSRange] {
        let length = line.length
        var spans: [NSRange] = []
        var backslashCount = 0
        var openStart = 0
        var fenceLength = 0
        var index = 0
        while index < length {
            let ch = line.character(at: index)
            if ch == backtick, backslashCount.isMultiple(of: 2) {
                var runEnd = index + 1
                while runEnd < length, line.character(at: runEnd) == backtick {
                    runEnd += 1
                }
                let runLength = runEnd - index
                if fenceLength == 0 {
                    fenceLength = runLength
                    openStart = index
                } else if fenceLength == runLength {
                    spans.append(NSRange(location: openStart, length: runEnd - openStart))
                    fenceLength = 0
                }
                index = runEnd
                backslashCount = 0
                continue
            }
            backslashCount = ch == backslash ? backslashCount + 1 : 0
            index += 1
        }
        return spans
    }

    // MARK: - Private Helpers

    private static func isHorizontalWhitespace(_ unit: unichar) -> Bool {
        unit == space || unit == tab
    }

    private static func trimHorizontalWhitespace(in source: NSString, range: NSRange) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start < end, isHorizontalWhitespace(source.character(at: start)) { start += 1 }
        while end > start, isHorizontalWhitespace(source.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func computeTargetDisplayRange(
        in source: NSString,
        targetRange: NSRange,
        fragmentRange: NSRange?
    ) -> NSRange {
        if targetRange.length == 0 {
            // Same-page section link `[[#Heading]]`: `fragmentRange` is guaranteed non-empty.
            return fragmentRange!
        }

        var slashIndex = NSNotFound
        var cursor = NSMaxRange(targetRange) - 1
        while cursor >= targetRange.location {
            if source.character(at: cursor) == slash {
                slashIndex = cursor
                break
            }
            cursor -= 1
        }

        if slashIndex != NSNotFound {
            let afterSlash = NSRange(location: slashIndex + 1, length: NSMaxRange(targetRange) - (slashIndex + 1))
            if afterSlash.length == 0 {
                // Edge case `[[folder/]]`: keep `targetRange`.
                return targetRange
            }
            return droppingMarkdownExtension(in: source, range: afterSlash)
        }

        return droppingMarkdownExtension(in: source, range: targetRange)
    }

    private static func droppingMarkdownExtension(in source: NSString, range: NSRange) -> NSRange {
        guard range.length > 3 else { return range }
        let end = NSMaxRange(range)
        guard source.character(at: end - 3) == dot,
              source.character(at: end - 2) == 0x6D || source.character(at: end - 2) == 0x4D,
              source.character(at: end - 1) == 0x64 || source.character(at: end - 1) == 0x44 else {
            return range
        }
        let stem = NSRange(location: range.location, length: range.length - 3)
        guard trimHorizontalWhitespace(in: source, range: stem).length > 0 else { return range }
        return stem
    }
}
