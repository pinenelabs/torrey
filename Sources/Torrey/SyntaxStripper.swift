//
//  SyntaxStripper.swift
//  Torrey
//

import TorreySyntax
import Foundation

/// Strips Markdown syntax characters while preserving content and adjusting token positions
nonisolated public final class SyntaxStripper {

    /// Opt-in recognition for `[[target]]` and `[[target|alias]]` wikilinks (including inside table cells).
    public var recognizesWikiLinks: Bool = false

    /// Opt-in recognition for `![[...]]` Obsidian image embeds.
    public var recognizesObsidianEmbeds: Bool = false

    /// Creates a syntax stripper.
    public init(recognizesWikiLinks: Bool = false, recognizesObsidianEmbeds: Bool = false) {
        self.recognizesWikiLinks = recognizesWikiLinks
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
    }

    public struct Result {
        public let cleanedText: String
        /// The input tokens in rendered coordinates, in input order, without
        /// those left empty, out of bounds, or not stripped for meeting an
        /// opaque token claimed before them (see `strip`).
        public let adjustedTokens: [Token]
        public let positionMap: PositionMap
        /// For each adjusted token, the index of its token in the input (nil when not recorded).
        let adjustedTokenSources: [Int]?
        /// The GFM tables found, in source order, and how each was shown
        /// (empty unless `strip` was given `TableStripping`).
        let tables: [Table]

        init(cleanedText: String, adjustedTokens: [Token], positionMap: PositionMap, adjustedTokenSources: [Int]? = nil,
             tables: [Table] = []) {
            self.cleanedText = cleanedText
            self.adjustedTokens = adjustedTokens
            self.positionMap = positionMap
            self.adjustedTokenSources = adjustedTokenSources
            self.tables = tables
        }
    }

    // MARK: - Tables

    /// How `strip` shows GFM tables outside the editing block.
    ///
    /// Without it (`strip`'s public form) a table keeps the stripper's
    /// original display: outer pipes removed, inner pipes kept, the
    /// delimiter row emptied but its line kept.
    struct TableStripping {
        /// Header source locations of tables to show in the fallback display
        /// even where they could be grids (the renderer's overflow fallback).
        var fallback: Set<Int> = []
        /// Header source locations of tables to show as one placeholder
        /// (U+FFFC) for the whole table (the renderer's wrapped tables).
        /// Only a table that could be a grid becomes one.
        var wrapped: Set<Int> = []
        /// False keeps every table in the original display (delimiter row
        /// emptied, its line kept), only describing the tables.
        var laysOutGrids = true
    }

    /// One GFM table: a header line, its delimiter row, and the rows after it.
    struct Table {
        enum Display: Equatable {
            /// Each line is a tab before every cell, cells trimmed, `\|` shown as `|`.
            case grid
            /// Outer pipes removed, inner pipes kept; `canBeGrid` when only
            /// `TableStripping.fallback` kept it from being a grid.
            case fallback(canBeGrid: Bool)
            /// Inside the editing block: every line as written.
            case raw
            /// One U+FFFC for the whole table, header start through the end
            /// of its last line's content; the renderer reserves the table's
            /// laid-out rectangle on that character's line and a text view draws it.
            case wrapped
        }

        /// The header token's source location; identifies the table between renders of one source.
        var headerLocation: Int { lines[0].location }
        /// Source content ranges (no line terminators) of the header, then each row.
        let lines: [NSRange]
        /// The delimiter row's source content range.
        let delimiter: NSRange
        /// Each delimiter cell's alignment, left where it has no colons.
        let alignments: [MarkdownRenderer.TableLayout.ColumnAlignment]
        /// The most cells on any line of the header and rows.
        let columnCount: Int
        let display: Display
    }

    /// The tables among `tokens` (header, then delimiter, then rows, as the
    /// tokenizer and `MarkdownTableSource` group them), each with its
    /// display and its header and row tokens' indices.
    private static func tables(in nsMarkdown: NSString, tokens: [Token], editingBlockRange: NSRange?,
                               imageRanges: RangeSearchIndex, stripping: TableStripping,
                               recognizesWikiLinks: Bool = false) -> [(table: Table, lineTokens: [Int])] {
        let tableTokens = tokens.indices
            .filter { [.tableHeader, .tableSeparator, .tableRow].contains(tokens[$0].kind) }
            .sorted { tokens[$0].range.location < tokens[$1].range.location }
        var tables: [(table: Table, lineTokens: [Int])] = []
        var i = 0
        while i < tableTokens.count {
            guard tokens[tableTokens[i]].kind == .tableHeader, i + 1 < tableTokens.count,
                  tokens[tableTokens[i + 1]].kind == .tableSeparator else { i += 1; continue }
            var lineTokens = [tableTokens[i]]
            let delimiter = tokens[tableTokens[i + 1]].range
            i += 2
            while i < tableTokens.count, tokens[tableTokens[i]].kind == .tableRow {
                lineTokens.append(tableTokens[i])
                i += 1
            }
            let lines = lineTokens.map { tokens[$0].range }
            let structures = lines.map { MarkdownTableLine(nsMarkdown.substring(with: $0) as NSString, recognizesWikiLinks: recognizesWikiLinks) }
            let delimiterText = nsMarkdown.substring(with: delimiter) as NSString
            let alignments = MarkdownTableLine(delimiterText).alignments(in: delimiterText)

            let display: Table.Display
            if let block = editingBlockRange,
               (lines + [delimiter]).contains(where: { NSIntersectionRange($0, block).length > 0 }) {
                display = .raw
            } else {
                // The tab model needs a leading pipe (its tab), at least one
                // cell and no tab inside a cell on every line; an image could
                // become a photo on a line of its own. A grid line has no
                // indent, so an indented table (one in a list item, say)
                // keeps the fallback display and its indentation.
                let canBeGrid = stripping.laysOutGrids
                    && structures.allSatisfy { $0.hasLeadingPipe && !$0.cells.isEmpty && !$0.hasTabInContent }
                    && (lines + [delimiter]).allSatisfy { $0.length > 0 && nsMarkdown.character(at: $0.location) == 0x7C }
                    && !lines.contains { imageRanges.intersects($0) }
                if canBeGrid, stripping.wrapped.contains(lines[0].location) {
                    display = .wrapped
                } else {
                    display = canBeGrid && !stripping.fallback.contains(lines[0].location) ? .grid : .fallback(canBeGrid: canBeGrid)
                }
            }
            tables.append((Table(lines: lines, delimiter: delimiter, alignments: alignments,
                                 columnCount: structures.map(\.cells.count).max() ?? 0, display: display), lineTokens))
        }
        return tables
    }

    /// The edits that show the table line at `range` as a grid row: a tab for
    /// the leading pipe and each inner pipe (with the padding around them),
    /// the trailing pipe and padding removed, each `\|`'s backslash removed.
    ///
    /// Each tab replaces its source as one edit, and so does the line break
    /// `lineBreak` (when given) together with the trailing pipe and padding
    /// before it. A Render caret at a cell's end then maps to the end of
    /// that cell's content, one at its start to its start, and typing at
    /// either lands inside the cell. (A row ending the document has no line
    /// break to carry its trailing pipe, so a caret at the very end maps past it.)
    private static func gridEdits(ofLine range: NSRange, mergingLineBreak lineBreak: NSRange?,
                                  in nsMarkdown: NSString, recognizesWikiLinks: Bool = false) -> (owned: [SourceEdit], removals: [NSRange]) {
        let line = MarkdownTableLine(nsMarkdown.substring(with: range) as NSString, recognizesWikiLinks: recognizesWikiLinks)
        var owned: [SourceEdit] = []
        var removals: [NSRange] = []
        var boundaryStart = 0
        for cell in line.cells {
            owned.append(SourceEdit(range: NSRange(location: range.location + boundaryStart, length: cell.location - boundaryStart),
                                    replacement: "\t"))
            boundaryStart = NSMaxRange(cell)
        }
        let trailing = NSRange(location: range.location + boundaryStart, length: range.length - boundaryStart)
        if let lineBreak, NSMaxRange(trailing) == lineBreak.location {
            owned.append(SourceEdit(range: NSUnionRange(trailing, lineBreak), replacement: nsMarkdown.substring(with: lineBreak)))
        } else if trailing.length > 0 {
            removals.append(trailing)
        }
        for backslash in line.escapedPipeBackslashes where line.cells.contains(where: { NSLocationInRange(backslash, $0) }) {
            removals.append(NSRange(location: range.location + backslash, length: 1))
        }
        return (owned, removals)
    }

    /// The line break that goes with a delimiter row at `delimiter`: the one
    /// ending its line, or, on the last line, the one before it.
    private static func delimiterLineBreak(_ delimiter: NSRange, in nsMarkdown: NSString) -> NSRange? {
        var lineEnd = 0, contentsEnd = 0
        nsMarkdown.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: delimiter.location, length: 0))
        if lineEnd > contentsEnd { return NSRange(location: contentsEnd, length: lineEnd - contentsEnd) }
        guard delimiter.location > 0 else { return nil }
        var previousStart = 0, previousEnd = 0, previousContentsEnd = 0
        nsMarkdown.getLineStart(&previousStart, end: &previousEnd, contentsEnd: &previousContentsEnd,
                                for: NSRange(location: delimiter.location - 1, length: 0))
        return previousEnd > previousContentsEnd
            ? NSRange(location: previousContentsEnd, length: previousEnd - previousContentsEnd) : nil
    }

    /// Strip Markdown syntax from text and adjust token ranges
    ///
    /// The text, the PositionMap and the token ranges all come from one set of
    /// source edits that never share a character. Each stripped token's edits
    /// come from its own source text: the syntax removed around content kept
    /// as written, or one opaque replacement of the whole token. Where tokens
    /// overlap:
    /// - An opaque token (an image, rule, list or task marker: any token whose
    ///   stripped form is no slice of its source) owns its whole range; other
    ///   tokens' edits inside it are dropped (a code span in an image's alt text
    ///   is part of the image). Owners are claimed from the start, the longer
    ///   first when two start together, and one meeting an owner already
    ///   claimed is not stripped (`- - -` is a rule, not a list item; `*****`
    ///   a rule, not bold).
    /// - Removals that overlap merge: a character any token removes goes once.
    ///
    /// Each token then lands at the map's image of its source range, moved
    /// only by the edits before each of its ends, so a token nested in a
    /// heading or code block never moves by the closing syntax after it. An
    /// opaque token that was not claimed lands nowhere: the map would clamp
    /// it over the replacement that claimed its start, where render would
    /// style or pair it as if it were that text.
    /// - Parameters:
    ///   - editingBlockRange: When provided, all tokens overlapping this source range
    ///     are excluded from stripping so the block can be edited with raw Markdown visible.
    ///   - parsed: A parse of exactly `markdown` to reuse for image references and
    ///     literal ranges. `nil` parses here, once.
    public func strip(markdown: String, tokens: [Token], editingBlockRange: NSRange? = nil, imageReplacements: [NSRange: String] = [:], recognizesFrontmatter: Bool = true, parsed: MarkdownImageParser.ParsedSource? = nil) -> Result {
        strip(markdown: markdown, tokens: tokens, editingBlockRange: editingBlockRange, imageReplacements: imageReplacements,
              recognizesFrontmatter: recognizesFrontmatter, parsed: parsed, tableStripping: nil)
    }

    /// `strip`, showing GFM tables as `tableStripping` says when given one:
    /// each table outside the editing block either a grid (see
    /// `Table.Display.grid`) or the fallback display, and in both its
    /// delimiter row removed with its line break. `Result.tables` then
    /// describes every table.
    func strip(markdown: String, tokens: [Token], editingBlockRange: NSRange?, imageReplacements: [NSRange: String],
               recognizesFrontmatter: Bool, parsed: MarkdownImageParser.ParsedSource?,
               tableStripping: TableStripping?, hiddenPrefix: NSRange? = nil, footnoteReplacements: [NSRange: String] = [:]) -> Result {
        // Bridge once; every read below goes through this NSString, never
        // through a per-token rebuild of the whole text.
        let nsMarkdown = markdown as NSString
        let parsed = parsed ?? MarkdownImageParser.ParsedSource(markdown)
        let imageReferences = Dictionary(uniqueKeysWithValues: parsed.references(
            recognizesFrontmatter: recognizesFrontmatter,
            recognizesObsidianEmbeds: recognizesObsidianEmbeds
        ).map { ($0.sourceRange, $0) })
        func stripped(_ text: String, token: Token) -> String {
            if let value = footnoteReplacements[token.range] { return value }
            guard token.kind == .image else { return stripSyntax(from: text, tokenKind: token.kind) }
            if let replacement = imageReplacements[token.range] { return replacement }
            guard let image = imageReferences[token.range] else { return text }
            switch image.syntax {
            case .standard:
                return "\u{1F5BC} " + (image.altText.isEmpty ? "(image)" : image.altText)
            case .obsidianEmbed:
                if !image.altText.isEmpty {
                    return "\u{1F5BC} " + image.altText
                }
                let lastComponent = (image.destination as NSString).lastPathComponent
                let label = lastComponent.isEmpty ? image.destination : lastComponent
                return "\u{1F5BC} " + (label.isEmpty ? "(image)" : label)
            }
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

        // Each stripped token's edits, from its own source text alone.
        var owners: [Owner] = []
        var removals = hiddenPrefix.map { [$0] } ?? []

        // Tables: a grid's lines take their edits from their cells rather
        // than from their tokens; every shown table loses its delimiter row.
        var tables: [Table] = []
        var gridLineTokens = Set<Int>()
        var wrappedTableRanges: [NSRange] = []
        if let tableStripping {
            let found = Self.tables(in: nsMarkdown, tokens: tokens, editingBlockRange: editingBlockRange,
                                    imageRanges: RangeSearchIndex(Array(imageReferences.keys)), stripping: tableStripping,
                                    recognizesWikiLinks: recognizesWikiLinks)
            for (table, lineTokens) in found {
                tables.append(table)
                guard table.display != .raw, tableStripping.laysOutGrids else { continue }
                if table.display == .wrapped {
                    // The whole table, delimiter row included, is one opaque edit.
                    let whole = NSUnionRange(table.lines[0], NSUnionRange(table.lines[table.lines.count - 1], table.delimiter))
                    wrappedTableRanges.append(whole)
                    gridLineTokens.formUnion(lineTokens)
                    owners.append(Owner(range: whole, edits: [SourceEdit(range: whole, replacement: "\u{FFFC}")],
                                        order: -1 - owners.count))
                    continue
                }
                let delimiterBreak = Self.delimiterLineBreak(table.delimiter, in: nsMarkdown)
                if let delimiterBreak { removals.append(delimiterBreak) }
                guard table.display == .grid else { continue }
                gridLineTokens.formUnion(lineTokens)
                for line in table.lines {
                    var lineEnd = 0, contentsEnd = 0
                    nsMarkdown.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
                    // The removed delimiter row may have taken the header's line break.
                    let lineBreak = NSRange(location: contentsEnd, length: lineEnd - contentsEnd)
                    let keepsBreak = lineBreak.length > 0 && delimiterBreak.map { NSIntersectionRange($0, lineBreak).length == 0 } ?? true
                    let edits = Self.gridEdits(ofLine: line, mergingLineBreak: keepsBreak ? lineBreak : nil, in: nsMarkdown,
                                               recognizesWikiLinks: recognizesWikiLinks)
                    // Negative orders: these edits are no token's, so none is ever reported unclaimed.
                    owners.append(contentsOf: edits.owned.map { Owner(range: $0.range, edits: [$0], order: -1 - owners.count) })
                    removals.append(contentsOf: edits.removals)
                }
            }
        }

        for (index, token) in strippingTokens.enumerated() where !gridLineTokens.contains(index) {
            let range = token.range
            guard range.location != NSNotFound, range.location >= 0, range.length > 0,
                  range.location + range.length <= nsMarkdown.length else { continue }

            // Skip stripping for tokens inside the editing block so the user
            // sees and edits raw Markdown source within that block.
            if let editBlock = editingBlockRange,
               NSIntersectionRange(range, editBlock).length > 0 {
                continue
            }

            let originalText = nsMarkdown.substring(with: range)
            let replacement = stripped(originalText, token: token)
            // Images are opaque replacements (or explicitly preserved source),
            // owning their alt text even when shown as written.
            let isImage = footnoteReplacements[range] != nil || (token.kind == .image && (imageReplacements[range] != nil || imageReferences[range] != nil))
            guard replacement != originalText || isImage else { continue }
            // A generated image marker or placeholder replaces the whole image, even
            // when its text also occurs inside the source (a filename or alt text).
            let edits = replacement == originalText ? []
                : isImage ? [SourceEdit(range: range, replacement: replacement)]
                : Self.edits(of: originalText, at: range.location, strippedTo: replacement, kind: token.kind)
            if isImage || (edits.count == 1 && edits[0].range == range && edits[0].renderedLength > 0) {
                owners.append(Owner(range: range, edits: edits, order: index))
            } else {
                // Everything else removes syntax around content kept as written.
                removals.append(contentsOf: edits.map(\.range))
            }
        }

        // Strip backslash hard-break markers. This is a line-level construct,
        // not tied to any Token, so its source locations are computed
        // separately and join the same removals as token syntax: the text,
        // every token range and the PositionMap then account for the removed
        // character automatically. Unlike the trailing-double-space hard break
        // (invisible, needs no stripping), the backslash marker is a visible
        // character and must not leak into rendered text.
        let hardBreakLocations = hardBreakBackslashLocations(in: markdown, tokens: tokens, literalRanges: parsed.literalRanges(), editingBlockRange: editingBlockRange)
            // Images are opaque replacements (or explicitly preserved source).
            // A second removal inside them would delete unrelated rendered text.
            .filter { location in !imageReferences.keys.contains { NSLocationInRange(location, $0) } }
        removals.append(contentsOf: hardBreakLocations.map { NSRange(location: $0, length: 1) })

        let (edits, unclaimed) = Self.resolved(owners: owners, removals: removals)

        // The text: the source with every edit applied, in one forward pass.
        let cleanedText: String
        let textLength: Int
        if edits.isEmpty {
            cleanedText = markdown
            textLength = nsMarkdown.length
        } else {
            textLength = edits.reduce(nsMarkdown.length) { $0 + $1.renderedLength - $1.range.length }
            let units = UnsafeMutablePointer<unichar>.allocate(capacity: max(textLength, 1))
            defer { units.deallocate() }
            var filled = 0
            func append(_ string: NSString, _ range: NSRange) {
                guard range.length > 0 else { return }
                string.getCharacters(units + filled, range: range)
                filled += range.length
            }
            var position = 0
            for edit in edits {
                append(nsMarkdown, NSRange(location: position, length: edit.range.location - position))
                append(edit.replacement as NSString, NSRange(location: 0, length: edit.renderedLength))
                position = NSMaxRange(edit.range)
            }
            append(nsMarkdown, NSRange(location: position, length: nsMarkdown.length - position))
            assert(filled == textLength, "edits must fill the text exactly")
            cleanedText = String(utf16CodeUnits: units, count: textLength)
        }

        let positionMap = PositionMap(edits: edits.map {
            (sourceOffset: $0.range.location, sourceLength: $0.range.length, renderedLength: $0.renderedLength)
        }, hiddenSourcePrefixLength: hiddenPrefix?.length ?? 0)

        // Every token at the map's image of its source range, dropping any
        // left empty or out of bounds and every opaque token not claimed.
        var adjustedTokens: [Token] = []
        var adjustedTokenSources: [Int] = []
        adjustedTokens.reserveCapacity(tokens.count)
        adjustedTokenSources.reserveCapacity(tokens.count)
        // A wrapped table's tokens are inside its placeholder: none is placed.
        let wrappedTables = RangeSearchIndex(wrappedTableRanges)
        for (index, token) in tokens.enumerated() where token.range.location != NSNotFound && !unclaimed.contains(index) {
            if !wrappedTableRanges.isEmpty, wrappedTables.intersects(token.range),
               wrappedTableRanges.contains(where: { token.range.location >= $0.location && NSMaxRange(token.range) <= NSMaxRange($0) }) {
                continue
            }
            let start = positionMap.renderedPosition(fromSource: token.range.location)
            let end = positionMap.renderedPosition(fromSource: token.range.location + token.range.length)
            guard start >= 0, end > start, end <= textLength else { continue }
            // Preserve prefixLength/nestingLevel — Render decorations
            // (blockquote bar depth) depend on them surviving adjustment.
            adjustedTokens.append(Token(range: NSRange(location: start, length: end - start), kind: token.kind,
                                        prefixLength: token.prefixLength, nestingLevel: token.nestingLevel))
            adjustedTokenSources.append(index)
        }

        return Result(cleanedText: cleanedText, adjustedTokens: adjustedTokens, positionMap: positionMap,
                      adjustedTokenSources: adjustedTokenSources, tables: tables)
    }

    // MARK: - Source Edits

    /// One edit of the source: `range` becomes `replacement`.
    private struct SourceEdit {
        let range: NSRange
        let replacement: String
        /// `replacement`'s UTF-16 length.
        let renderedLength: Int

        init(range: NSRange, replacement: String = "") {
            self.range = range
            self.replacement = replacement
            renderedLength = replacement.utf16.count
        }
    }

    /// An opaque token: its whole source range and its own edits (none for
    /// an image shown as written). `order` is the token's index.
    private struct Owner {
        let range: NSRange
        let edits: [SourceEdit]
        let order: Int
    }

    /// The edits that turn `original`, a token's source text at `location`,
    /// into `replacement`, its stripped form: the syntax removed before and
    /// after the content kept as written, or one opaque replacement of the
    /// whole token when that content is no slice of the source (list bullets,
    /// tasks, images, rules) or is empty.
    private static func edits(of original: String, at location: Int, strippedTo replacement: String, kind: TokenKind) -> [SourceEdit] {
        let nsOrig = original as NSString
        // The opening fence's newline is not code content. Locate the
        // preserved body after that fence, including an empty editable line.
        if kind == .codeBlock, let block = FencedCodeBlock(token: nsOrig) {
            let prefix = block.openingLine.length
            let bodyLength = replacement.utf16.count
            if prefix + bodyLength <= nsOrig.length {
                var edits = [SourceEdit(range: NSRange(location: location, length: prefix))]
                let suffix = prefix + bodyLength
                if suffix < nsOrig.length {
                    edits.append(SourceEdit(range: NSRange(location: location + suffix, length: nsOrig.length - suffix)))
                }
                return edits
            }
        }
        if kind == .wikiLink, let wiki = MarkdownWikiLink.parse(token: nsOrig) {
            let kept = wiki.keptRange
            var edits: [SourceEdit] = []
            if kept.location > 0 {
                edits.append(SourceEdit(range: NSRange(location: location, length: kept.location)))
            }
            let suffixStart = NSMaxRange(kept)
            if suffixStart < nsOrig.length {
                edits.append(SourceEdit(range: NSRange(location: location + suffixStart, length: nsOrig.length - suffixStart)))
            }
            return edits
        }
        // Skip the token's stripped opening delimiter before locating the kept content,
        // so content starting with the same character (`# #`, `## ##`, `| | |`, `[[](u)`)
        // never collides with the leading syntax marker at offset 0.
        let searchStart = Self.contentSearchStart(in: original, nsOrig: nsOrig, kind: kind)
        let searchRange = NSRange(location: searchStart, length: max(0, nsOrig.length - searchStart))
        let found = nsOrig.range(of: replacement, options: .literal, range: searchRange)
        guard found.location != NSNotFound else {
            return [SourceEdit(range: NSRange(location: location, length: nsOrig.length), replacement: replacement)]
        }
        var edits: [SourceEdit] = []
        if found.location > 0 {
            edits.append(SourceEdit(range: NSRange(location: location, length: found.location)))
        }
        let suffixStart = found.location + found.length
        if suffixStart < nsOrig.length {
            edits.append(SourceEdit(range: NSRange(location: location + suffixStart, length: nsOrig.length - suffixStart)))
        }
        return edits
    }

    /// Render and position mapping must remove the same delimiters. A pair
    /// of spaces separates literal edge backticks from the enclosing runs.
    package static func inlineCodeDelimiterWidth(_ text: String) -> Int {
        let bytes = text.utf8
        let ticks = bytes.prefix(while: { $0 == 0x60 }).count
        guard ticks > 0, bytes.count >= ticks * 2,
              bytes.suffix(ticks).allSatisfy({ $0 == 0x60 }) else { return 0 }
        let body = bytes.dropFirst(ticks).dropLast(ticks)
        if body.count >= 3, body.first == 0x20, body.last == 0x20,
           body.dropFirst().first == 0x60 || body.dropLast().last == 0x60 {
            return ticks + 1
        }
        return ticks
    }

    /// The UTF-16 offset where kept content begins inside `original` after its
    /// leading syntax delimiter is removed by `stripSyntax(from:tokenKind:)`.
    /// Internal so the test oracle shares per-token placement rules with production.
    static func contentSearchStart(in original: String, nsOrig: NSString, kind: TokenKind) -> Int {
        let full = NSRange(location: 0, length: nsOrig.length)
        switch kind {
        case .h1, .h2, .h3, .h4, .h5, .h6:
            return Pattern.headingOpening.firstMatch(in: original, range: full)?.range.length ?? 0
        case .bold:
            return Pattern.boldOpening.firstMatch(in: original, range: full)?.range.length ?? 0
        case .boldItalic:
            return Pattern.boldItalicOpening.firstMatch(in: original, range: full)?.range.length ?? 0
        case .italic:
            return Pattern.italicOpening.firstMatch(in: original, range: full)?.range.length ?? 0
        case .strikethrough:
            guard original.count >= 4 else { return 0 }
            return (String(original.prefix(2)) as NSString).length
        case .codeInline:
            return inlineCodeDelimiterWidth(original)
        case .blockquote:
            return Pattern.quoteMarkers.firstMatch(in: original, range: full)?.range.length ?? 0
        case .link:
            if let match = Pattern.link.firstMatch(in: original, range: full), match.numberOfRanges >= 2 {
                let r = match.range(at: 1)
                if r.location != NSNotFound { return r.location }
            }
            return 0
        case .autoLink:
            return (nsOrig.length >= 2 && original.hasPrefix("<") && original.hasSuffix(">")) ? 1 : 0
        case .tableHeader, .tableRow:
            var offset = original.hasPrefix("|") ? 1 : 0
            while offset < nsOrig.length,
                  let scalar = UnicodeScalar(nsOrig.character(at: offset)),
                  CharacterSet.whitespaces.contains(scalar) {
                offset += 1
            }
            return offset
        default:
            return 0
        }
    }

    /// `owners`' edits and `removals` as one list of edits in source order,
    /// no two sharing a character (see `strip`): owners claimed from the
    /// start, the longer first, dropping each that meets one already claimed;
    /// removals merged where they overlap and cut away where an owner claimed
    /// the source. Edits that only touch stay apart, as their tokens made them.
    /// `unclaimed` holds the `order` of each owner dropped.
    private static func resolved(owners: [Owner], removals: [NSRange]) -> (edits: [SourceEdit], unclaimed: Set<Int>) {
        var claimed: [Owner] = []
        var unclaimed = Set<Int>()
        for owner in owners.sorted(by: {
            ($0.range.location, -$0.range.length, $0.order) < ($1.range.location, -$1.range.length, $1.order)
        }) {
            if let last = claimed.last, owner.range.location < NSMaxRange(last.range) {
                unclaimed.insert(owner.order)
                continue
            }
            claimed.append(owner)
        }

        var merged: [NSRange] = []
        merged.reserveCapacity(removals.count)
        for removal in removals.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, removal.location < NSMaxRange(last) {
                merged[merged.count - 1].length = max(NSMaxRange(last), NSMaxRange(removal)) - last.location
            } else {
                merged.append(removal)
            }
        }

        // Both lists are in source order and disjoint: cut the claimed ranges
        // out of the removals, then interleave the pieces with owners' edits.
        var pieces: [SourceEdit] = []
        pieces.reserveCapacity(merged.count)
        var claim = 0
        for removal in merged {
            var start = removal.location
            let end = NSMaxRange(removal)
            while start < end {
                while claim < claimed.count, NSMaxRange(claimed[claim].range) <= start { claim += 1 }
                guard claim < claimed.count, claimed[claim].range.location < end else {
                    pieces.append(SourceEdit(range: NSRange(location: start, length: end - start)))
                    break
                }
                let claimRange = claimed[claim].range
                if claimRange.location > start {
                    pieces.append(SourceEdit(range: NSRange(location: start, length: claimRange.location - start)))
                }
                start = NSMaxRange(claimRange)
            }
        }
        var result: [SourceEdit] = []
        result.reserveCapacity(pieces.count + claimed.count)
        var piece = 0
        for owner in claimed {
            while piece < pieces.count, pieces[piece].range.location < owner.range.location {
                result.append(pieces[piece])
                piece += 1
            }
            result.append(contentsOf: owner.edits)
        }
        result.append(contentsOf: pieces[piece...])
        return (result, unclaimed)
    }

    // MARK: - Private Helpers

    /// Source-coordinate locations of backslash hard-break markers: a single
    /// (unescaped) trailing `\` at the end of a non-blank prose line that is
    /// followed by another non-blank, non-protected line — mirrors the
    /// hard-break line scan in `MarkdownRenderer.joinSoftBreaks`, which keeps
    /// the newline intact for exactly these lines. The marker itself must
    /// still be removed from rendered text (CommonMark hard breaks are
    /// invisible), but the removal isn't same-length, so it's threaded
    /// through the normal removed-ranges PositionMap machinery rather than
    /// the in-place newline→space substitution used for soft breaks.
    private func hardBreakBackslashLocations(in source: String, tokens: [Token], literalRanges: @autoclosure () -> [NSRange], editingBlockRange: NSRange?) -> [Int] {
        let ns = source as NSString
        guard ns.length > 0 else { return [] }

        let protectedRanges = tokens
            .filter { MarkdownRenderer.lineStructuredKinds.contains($0.kind) }
            .map(\.range) + literalRanges()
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
        let protected = Self.intersections(of: lines.map { $0.content }, with: protectedRanges, textLength: ns.length)

        var results: [Int] = []
        for i in 0..<max(0, lines.count - 1) {
            let line = lines[i]
            let next = lines[i + 1]
            guard let newlinePos = line.newlinePos,
                  !protected[i], !protected[i + 1] else { continue }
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
            guard trailingCount % 2 == 1,
                  !isBlank(line.content), !isBlank(next.content) else { continue }
            results.append(line.content.location + line.content.length - 1)
        }
        return results
    }

    /// The patterns `stripSyntax` removes or replaces, compiled once (an
    /// `NSRegularExpression` is immutable, so sharing one across threads is
    /// safe). `replacing(_:in:with:)` applies one exactly as
    /// `replacingOccurrences(of:with:options: .regularExpression)` would
    /// apply its pattern string.
    private enum Pattern {
        static let headingOpening = regex("^#{1,6}\\h+")
        static let headingClosing = regex("\\h+#+\\h*$")
        static let boldOpening = regex("^(\\*\\*|__)")
        static let boldClosing = regex("(\\*\\*|__)$")
        static let boldItalicOpening = regex("^(\\*\\*\\*|___)")
        static let boldItalicClosing = regex("(\\*\\*\\*|___)$")
        static let italicOpening = regex("^(\\*|_)")
        static let italicClosing = regex("(\\*|_)$")
        static let unorderedMarker = regex("^([ \\t]*)[-*+][ \\t]+")
        static let orderedMarker = regex("^([ \\t]*)(\\d+)[.)][  \\t]+")
        static let quoteMarkers = regex("^(?:>[ \\t]*)+")
        static let link = regex("\\[([^\\]]+)\\]\\([^\\)]+\\)")
        // `\h` (horizontal white space), not `\s`: a task marker never takes the line break after it.
        static let uncheckedTask = regex("^([ \\t]*)[-*+] \\[ \\]\\h*")
        static let checkedTask = regex("^([ \\t]*)[-*+] \\[[xX]\\]\\h*")

        private static func regex(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern)
        }
    }

    /// `text` with every match of `pattern` replaced by `template`.
    private func replacing(_ pattern: NSRegularExpression, in text: String, with template: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    /// The stripped form of one token's text. Internal (not private) so the
    /// test oracle shares these rules and checks only how edits compose.
    func stripSyntax(from text: String, tokenKind: TokenKind) -> String {
        var cleaned = text

        switch tokenKind {
        case .h1, .h2, .h3, .h4, .h5, .h6:
            // Remove # symbols at start: "# Heading" → "Heading"
            cleaned = replacing(Pattern.headingOpening, in: cleaned, with: "")
            // Remove optional closing # sequence: "Heading ##" → "Heading"
            cleaned = replacing(Pattern.headingClosing, in: cleaned, with: "")

        case .bold:
            // Remove ** or __: "**bold**" → "bold"
            cleaned = replacing(Pattern.boldOpening, in: cleaned, with: "")
            cleaned = replacing(Pattern.boldClosing, in: cleaned, with: "")

        case .boldItalic:
            // Remove *** or ___: "***bold italic***" → "bold italic"
            cleaned = replacing(Pattern.boldItalicOpening, in: cleaned, with: "")
            cleaned = replacing(Pattern.boldItalicClosing, in: cleaned, with: "")

        case .italic:
            // Remove * or _: "*italic*" → "italic"
            cleaned = replacing(Pattern.italicOpening, in: cleaned, with: "")
            cleaned = replacing(Pattern.italicClosing, in: cleaned, with: "")

        case .codeInline:
            let width = Self.inlineCodeDelimiterWidth(cleaned)
            if width > 0 {
                cleaned = String(decoding: cleaned.utf8.dropFirst(width).dropLast(width), as: UTF8.self)
            }

        case .codeBlock:
            // Remove the fences: "```swift\ncode\n```" or "~~~\ncode\n~~~" → "code".
            // The opening fence's line goes with its terminator, the closing
            // fence with the terminator before it. A block that never closes
            // keeps all of its code, final line terminator included: the
            // empty line after it is still code ("```\nx\n" → "x\n").
            let source = text as NSString
            guard let block = FencedCodeBlock(token: source) else { break }
            let content = source.substring(with: block.content)
            if !block.isClosed || content == "\n" || content == "\r\n" || content == "\r" {
                // Keep one empty code line addressable so typing in a newly
                // inserted empty block stays inside its fences in Render mode.
                cleaned = content
            } else if content.hasSuffix("\r\n") {
                cleaned = String((content as NSString).substring(to: (content as NSString).length - 2))
            } else if content.hasSuffix("\n") || content.hasSuffix("\r") {
                cleaned = String((content as NSString).substring(to: (content as NSString).length - 1))
            } else {
                cleaned = content
            }

        case .list:
            // Replace marker but preserve indentation for nesting: "  - Item" → "  • Item"
            // Unordered lists
            cleaned = replacing(Pattern.unorderedMarker, in: cleaned, with: "$1• ")
            // Ordered lists: preserve indentation and number (supports both . and ) delimiters)
            cleaned = replacing(Pattern.orderedMarker, in: cleaned, with: "$1$2. ")

        case .strikethrough:
            // Remove ~~ delimiters: "~~deleted~~" → "deleted"
            // Token is always exactly "~~content~~" (guaranteed by tokenizer regex)
            if cleaned.count >= 4 {
                cleaned = String(cleaned.dropFirst(2).dropLast(2))
            }

        case .blockquote:
            // Remove all > levels: "> Quote" → "Quote", ">> Deep" → "Deep", "> > Spaced" → "Spaced"
            cleaned = replacing(Pattern.quoteMarkers, in: cleaned, with: "")

        case .link:
            // Extract link text: "[text](url)" → "text"
            if let match = Pattern.link.firstMatch(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length)) {
                if match.numberOfRanges >= 2 {
                    let textRange = match.range(at: 1)
                    cleaned = (cleaned as NSString).substring(with: textRange)
                }
            }

        case .wikiLink:
            if let wiki = MarkdownWikiLink.parse(token: cleaned as NSString) {
                cleaned = (cleaned as NSString).substring(with: wiki.keptRange)
            }

        case .taskUnchecked:
            // U+2610 BALLOT BOX + U+FE0E text variation selector for consistent rendering
            cleaned = replacing(Pattern.uncheckedTask, in: cleaned, with: "$1\u{2610}\u{FE0E}  ")

        case .taskChecked:
            // U+2611 BALLOT BOX WITH CHECK + U+FE0E text variation selector
            cleaned = replacing(Pattern.checkedTask, in: cleaned, with: "$1\u{2611}\u{FE0E}  ")

        case .autoLink:
            // Strip angle brackets from <url> or <email> autolinks
            if cleaned.hasPrefix("<") && cleaned.hasSuffix(">") {
                cleaned = String(cleaned.dropFirst().dropLast())
            }

        case .image:
            break // Image replacement uses the parsed reference in strip().

        case .horizontalRule:
            // Keep one display position for the rule, independent of the column width.
            cleaned = "\u{2500}"

        case .tableHeader, .tableRow:
            // Strip leading/trailing pipe; inner pipes remain as visual column separators
            var s = cleaned
            if s.hasPrefix("|") { s = String(s.dropFirst()) }
            if s.hasSuffix("|") { s = String(s.dropLast()) }
            cleaned = s.trimmingCharacters(in: .whitespaces)

        case .tableSeparator:
            // Stripped to empty; the visual separator is drawn by the editor's table grid
            cleaned = ""

        case .footnoteReference, .footnoteDefinition:
            break

        case .frontmatter:
            // Kept verbatim (dimmed by the styler): stripping metadata would
            // hide content the user may need to edit, and the delimiters must
            // not fall through to horizontal-rule replacement.
            break
        }

        return cleaned
    }

    /// Whether each line intersects any of `ranges`. `lines` must be sorted
    /// and non-overlapping (as a line scan produces them), so one sweep over
    /// the ranges sorted by start answers every line: O(L + R log R) rather
    /// than testing every range against every line.
    private static func intersections(of lines: [NSRange], with ranges: [NSRange], textLength: Int) -> [Bool] {
        // Only non-empty ranges starting inside the text can meet a line; ends
        // are clamped to the text, which keeps every comparison unchanged.
        let spans = ranges
            .compactMap { range -> (start: Int, end: Int)? in
                guard range.length > 0, range.location >= 0, range.location < textLength else { return nil }
                return (range.location, range.location + min(range.length, textLength - range.location))
            }
            .sorted { $0.start < $1.start }
        var next = 0
        var furthestEnd = Int.min
        return lines.map { line in
            guard line.length > 0 else { return false }
            let lineEnd = line.location + line.length
            while next < spans.count, spans[next].start < lineEnd {
                furthestEnd = max(furthestEnd, spans[next].end)
                next += 1
            }
            return furthestEnd > line.location
        }
    }
}
