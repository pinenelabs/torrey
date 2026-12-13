//
//  LegacySyntaxStripper.swift
//  TorreyTests
//

import Foundation
@testable import Torrey

/// Test oracle: `SyntaxStripper.strip` as it was before the single-pass
/// rewrite, which copied the whole text for every stripped token and scanned
/// every earlier adjustment for each token. The per-token stripping rules are
/// shared with production (`stripSyntax`), so this checks only how the edits
/// compose. A deliberate change to that composition must be made here too:
/// tokens are now placed through the map, so nested tokens are not shifted
/// too far. Where this text and map disagree (overlapping tokens, whose
/// stripped text drifts from the map), or it strips inside an image
/// (which now owns its whole range), it is no oracle at all (see
/// `SyntaxStripperEquivalenceTests`).
nonisolated final class LegacySyntaxStripper {
    private let rules = SyntaxStripper()

    func strip(markdown: String, tokens: [Token], editingBlockRange: NSRange? = nil, imageReplacements: [NSRange: String] = [:], recognizesFrontmatter: Bool = true) -> SyntaxStripper.Result {
        var cleanedText = markdown
        var positionAdjustments: [(location: Int, delta: Int)] = []
        let imageReferences = Dictionary(uniqueKeysWithValues: MarkdownImageParser.references(in: markdown, recognizesFrontmatter: recognizesFrontmatter).map { ($0.sourceRange, $0) })
        func stripped(_ text: String, token: Token) -> String {
            guard token.kind == .image else { return rules.stripSyntax(from: text, tokenKind: token.kind) }
            if let replacement = imageReplacements[token.range] { return replacement }
            guard let image = imageReferences[token.range] else { return text }
            return "\u{1F5BC} " + (image.altText.isEmpty ? "(image)" : image.altText)
        }

        // Quote line tokens can overlap either edge of a multiline image.
        // The opaque image edit owns its entire expression; strip only the
        // quote prefix or trailing prose outside it, avoiding overlapping edits.
        let strippingTokens = tokens.map { token -> Token in
            guard token.kind == .blockquote else { return token }
            var start = token.range.location
            var end = NSMaxRange(token.range)
            for image in imageReferences.keys {
                if start < image.location && end > image.location && end < NSMaxRange(image) {
                    end = image.location
                }
                if start >= image.location && start < NSMaxRange(image) && end > NSMaxRange(image) {
                    start = NSMaxRange(image)
                }
            }
            return Token(range: NSRange(location: start, length: end - start),
                         kind: token.kind, prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
        }

        // Sort tokens by position (process from end to start to maintain indices)
        let sortedTokens = strippingTokens.sorted { $0.range.location > $1.range.location }

        for token in sortedTokens {
            let range = token.range
            guard range.location != NSNotFound else { continue }

            // Skip stripping for tokens inside the editing block so the user
            // sees and edits raw Markdown source within that block.
            if let editBlock = editingBlockRange,
               NSIntersectionRange(range, editBlock).length > 0 {
                continue
            }

            // Adjust range length for modifications already made within this token's range
            // (e.g., inline code stripped inside a blockquote line)
            var lengthAdjustment = 0
            for adj in positionAdjustments {
                if adj.location >= range.location && adj.location < range.location + range.length {
                    lengthAdjustment += adj.delta
                }
            }
            let adjustedRange = NSRange(location: range.location, length: range.length + lengthAdjustment)

            guard adjustedRange.length > 0,
                  adjustedRange.location + adjustedRange.length <= (cleanedText as NSString).length else {
                continue
            }

            let substring = (cleanedText as NSString).substring(with: adjustedRange)
            let cleaned = stripped(substring, token: token)

            if cleaned != substring {
                let delta = (cleaned as NSString).length - (substring as NSString).length
                cleanedText = (cleanedText as NSString).replacingCharacters(in: adjustedRange, with: cleaned)
                positionAdjustments.append((location: range.location, delta: delta))
            }
        }

        // Strip backslash hard-break markers. This is a line-level construct,
        // not tied to any Token, so its source locations are computed
        // separately and folded into the same positionAdjustments list used
        // above — every downstream token range and the PositionMap then
        // account for the removed character automatically. Unlike the
        // trailing-double-space hard break (invisible, needs no stripping),
        // the backslash marker is a visible character and must not leak into
        // rendered text.
        let hardBreakLocations = hardBreakBackslashLocations(in: markdown, tokens: tokens, editingBlockRange: editingBlockRange)
            // Images are opaque replacements (or explicitly preserved source).
            // A second removal inside them would delete unrelated rendered text
            // and register overlapping edits in PositionMap.
            .filter { location in !imageReferences.keys.contains { NSLocationInRange(location, $0) } }
        for location in hardBreakLocations.sorted(by: >) {
            // Recompute this point's current offset from every adjustment at
            // a strictly earlier original location (mirrors adjustTokenRanges'
            // cumulativeDelta below) — correct regardless of processing order,
            // since the token loop above may have already touched text before
            // or after this point.
            let shift = positionAdjustments.reduce(0) { $1.location < location ? $0 + $1.delta : $0 }
            let removalRange = NSRange(location: location + shift, length: 1)
            guard removalRange.location >= 0,
                  removalRange.location + removalRange.length <= (cleanedText as NSString).length else { continue }
            cleanedText = (cleanedText as NSString).replacingCharacters(in: removalRange, with: "")
            positionAdjustments.append((location: location, delta: -1))
        }

        // Compute edit spans for PositionMap by comparing each token's original text
        // with its stripped form. Handles removals (bold/italic delimiters),
        // insertions (HR expansion), and opaque replacements (lists, tasks, images).
        let nsMarkdown = markdown as NSString
        var editSpans: [(sourceOffset: Int, sourceLength: Int, renderedLength: Int)] = []
        for token in strippingTokens {
            let range = token.range
            guard range.location != NSNotFound,
                  range.location + range.length <= nsMarkdown.length else { continue }

            // Skip tokens in the editing block (matching the skip above)
            if let editBlock = editingBlockRange,
               NSIntersectionRange(range, editBlock).length > 0 {
                continue
            }

            let originalText = nsMarkdown.substring(with: range)
            let replacement = stripped(originalText, token: token)
            guard replacement != originalText else { continue }

            let nsOrig = originalText as NSString
            // The opening fence's newline is not code content. Locate the
            // preserved body after that fence, including an empty editable line.
            if token.kind == .codeBlock,
               let opening = originalText.range(of: "^(`{3,}|~{3,})[^\\n]*\\n?", options: .regularExpression) {
                let prefix = NSRange(opening, in: originalText).length
                let bodyLength = replacement.utf16.count
                if prefix + bodyLength <= nsOrig.length {
                    editSpans.append((sourceOffset: range.location, sourceLength: prefix, renderedLength: 0))
                    let suffix = prefix + bodyLength
                    if suffix < nsOrig.length {
                        editSpans.append((sourceOffset: range.location + suffix, sourceLength: nsOrig.length - suffix, renderedLength: 0))
                    }
                    continue
                }
            }
            if token.kind == .wikiLink, let wiki = MarkdownWikiLink.parse(token: nsOrig) {
                let kept = wiki.keptRange
                if kept.location > 0 {
                    editSpans.append((sourceOffset: range.location, sourceLength: kept.location, renderedLength: 0))
                }
                let suffixStart = NSMaxRange(kept)
                if suffixStart < nsOrig.length {
                    editSpans.append((sourceOffset: range.location + suffixStart, sourceLength: nsOrig.length - suffixStart, renderedLength: 0))
                }
                continue
            }
            let searchStart = SyntaxStripper.contentSearchStart(in: originalText, nsOrig: nsOrig, kind: token.kind)
            let searchRange = NSRange(location: searchStart, length: max(0, nsOrig.length - searchStart))
            let foundRange = nsOrig.range(of: replacement, options: .literal, range: searchRange)

            if foundRange.location != NSNotFound {
                // Prefix removal
                if foundRange.location > 0 {
                    editSpans.append((sourceOffset: range.location, sourceLength: foundRange.location, renderedLength: 0))
                }
                // Suffix removal
                let suffixStart = foundRange.location + foundRange.length
                if suffixStart < nsOrig.length {
                    editSpans.append((sourceOffset: range.location + suffixStart, sourceLength: nsOrig.length - suffixStart, renderedLength: 0))
                }
            } else {
                // Opaque replacement (list bullets, tasks, images, HR, etc.)
                editSpans.append((sourceOffset: range.location, sourceLength: nsOrig.length, renderedLength: (replacement as NSString).length))
            }
        }

        // Fold the hard-break backslash removals into the same edit-span list
        // so the PositionMap accounts for them (same locations computed above).
        for location in hardBreakLocations {
            editSpans.append((sourceOffset: location, sourceLength: 1, renderedLength: 0))
        }

        let positionMap = PositionMap(edits: editSpans)
        // Nested tokens must not shift too far: each token lands at its
        // map image, moved only by the edits before each of its ends, not by
        // every enclosing token's whole change recorded at that token's start.
        let adjustedTokens = placedTokens(tokens, edits: editSpans, in: cleanedText)
        return SyntaxStripper.Result(cleanedText: cleanedText, adjustedTokens: adjustedTokens, positionMap: positionMap)
    }

    private func hardBreakBackslashLocations(in source: String, tokens: [Token], editingBlockRange: NSRange?) -> [Int] {
        let ns = source as NSString
        guard ns.length > 0 else { return [] }

        let protectedRanges = tokens
            .filter { MarkdownRenderer.lineStructuredKinds.contains($0.kind) }
            .map(\.range) + MarkdownImageParser.literalRanges(in: source)
        func isProtected(_ r: NSRange) -> Bool {
            protectedRanges.contains { NSIntersectionRange($0, r).length > 0 }
        }
        func isBlank(_ r: NSRange) -> Bool {
            ns.substring(with: r).trimmingCharacters(in: .whitespaces).isEmpty
        }

        var lines: [(content: NSRange, newlinePos: Int?)] = []
        var loc = 0
        while loc < ns.length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: loc, length: 0))
            lines.append((content: NSRange(location: start, length: contentsEnd - start),
                           newlinePos: contentsEnd < end ? contentsEnd : nil))
            guard end > loc else { break }  // safety
            loc = end
        }

        var results: [Int] = []
        for i in 0..<max(0, lines.count - 1) {
            let line = lines[i]
            let next = lines[i + 1]
            guard let newlinePos = line.newlinePos,
                  !isBlank(line.content), !isBlank(next.content),
                  !isProtected(line.content), !isProtected(next.content) else { continue }
            if let block = editingBlockRange, NSLocationInRange(newlinePos, block) { continue }

            // Count trailing backslashes: an odd count means the final one is
            // an unescaped hard-break marker. An even count is an escaped
            // `\\` with no hard break, and must be left untouched.
            var trailingCount = 0
            var idx = line.content.location + line.content.length - 1
            while idx >= line.content.location, ns.character(at: idx) == 0x5C {  // '\'
                trailingCount += 1
                idx -= 1
            }
            guard trailingCount % 2 == 1 else { continue }
            results.append(line.content.location + line.content.length - 1)
        }
        return results
    }

    /// Each token at its image under `edits` (a position inside an edit
    /// goes to the edit's rendered start), dropping any left empty or out of
    /// bounds. Meaningful where the edits do not overlap.
    private func placedTokens(_ tokens: [Token], edits: [(sourceOffset: Int, sourceLength: Int, renderedLength: Int)],
                              in finalText: String) -> [Token] {
        let sortedEdits = edits.sorted { $0.sourceOffset < $1.sourceOffset }
        func rendered(_ position: Int) -> Int {
            var delta = 0
            for edit in sortedEdits {
                if edit.sourceOffset > position { break }
                if position < edit.sourceOffset + edit.sourceLength { return edit.sourceOffset + delta }
                delta += edit.renderedLength - edit.sourceLength
            }
            return position + delta
        }

        return tokens.compactMap { token in
            let start = rendered(token.range.location)
            let end = rendered(token.range.location + token.range.length)

            // Validate new range
            guard start >= 0, end > start, end <= (finalText as NSString).length else {
                return nil
            }

            // Preserve prefixLength/nestingLevel — Render decorations
            // (blockquote bar depth) depend on them surviving adjustment.
            return Token(range: NSRange(location: start, length: end - start), kind: token.kind,
                         prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
        }
    }
}
