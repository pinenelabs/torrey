#if os(macOS)
import AppKit
import Torrey

/// Lists-mode display state that a change confined to one row updates in place.
///
/// A full render builds it. Afterwards a text edit inside one row's content, a
/// checkbox toggle, or a change of the raw (editing) row re-renders only that
/// row, from its own source, and splices the result into the position map, the
/// rows, the list document, and (through the returned `StorageEdit`) the hidden
/// text storage. A splice leaves every field equal to a full render of the new
/// source with the same raw row. When that cannot be shown cheaply (the row
/// touches code, tables, HTML, images, frontmatter or multi-line syntax, or the
/// edit could change how other rows parse or render), the splice declines with
/// nil and the caller renders in full.
///
/// Row renders reuse the code-span facts of the last full parse: a row parsed
/// alone would lose its nesting (an item indented four spaces would become an
/// indented code block), so the facts are rebased to the row instead.
struct MacListsPresentation {
    /// What a row render needs besides the source: the editor's renderer and row style.
    struct Rendering {
        let renderer: MarkdownRenderer
        let style: MacListsRenderer.RowStyle
        let imageRendering: (MarkdownImageReference) -> MarkdownRenderer.ImageRendering
    }

    /// A replacement in the hidden text storage, in its coordinates when applied in order.
    struct StorageEdit {
        let range: NSRange
        let replacement: NSAttributedString
    }

    typealias Row = MarkdownListDocument.Row

    private(set) var source: String
    private(set) var document: MarkdownListDocument
    /// The composed map: stage 0 strips syntax, stage 1 flattens rows.
    private(set) var map: PositionMap
    private(set) var rows: [MacListsTextView.ListRow]
    /// The row shown as raw Markdown, if any.
    private(set) var rawRow: Int?
    /// Source ranges a row splice must not touch, sorted and merged.
    private(set) var hazards: [NSRange]
    /// Code spans and inline HTML from the last full parse, sorted by location.
    private(set) var inlineLiterals: [NSRange]
    /// Where each line starts as the caret position counts lines: after every
    /// LF not preceded by CR.
    private(set) var lineStarts: [Int]
    /// The display text's length.
    private(set) var displayLength: Int
    /// Whether splices may update this state; a full render rebuilds it otherwise.
    private(set) var isAuthoritative: Bool
    /// Whether a full render has yet to replace this state: built without one,
    /// or changed by a splice that shows some rows plain or with stale facts.
    private(set) var isProvisional = false
    /// Rows shown plain (their content's text, each position mapping to itself).
    private(set) var plainRows = IndexSet()
    /// The plain rows a row render may still show as a full render would.
    private(set) var pendingRows = IndexSet()
    /// Rows still showing what the last full render showed (every other row
    /// not plain shows what rendering it alone showed).
    private(set) var fullRenderRows = IndexSet()
    let recognizesObsidianEmbeds: Bool

    // MARK: - Full render

    /// Renders `source` in full, as Lists mode shows it with `rawBlock` raw.
    static func render(source: String, document: MarkdownListDocument, rawBlock: NSRange?,
                       using rendering: Rendering) -> (presentation: MacListsPresentation, display: MarkdownRenderer.RenderResult) {
        let full = rendering.renderer.render(source, editingBlockRange: rawBlock, blockImages: false,
                                             imageRendering: rendering.imageRendering)
        let display = MacListsRenderer.compact(full, document: document, style: rendering.style)
        let presentation = MacListsPresentation(source: source, document: document, full: full, display: display,
                                                rawBlock: rawBlock,
                                                recognizesFrontmatter: rendering.renderer.recognizesFrontmatter,
                                                recognizesObsidianEmbeds: rendering.renderer.recognizesObsidianEmbeds)
        return (presentation, display)
    }

    /// The state of a full render: `full` is the renderer's result for `source`
    /// and `display` its compact form for `document`.
    init(source: String, document: MarkdownListDocument, full: MarkdownRenderer.RenderResult,
         display: MarkdownRenderer.RenderResult, rawBlock: NSRange?, recognizesFrontmatter: Bool,
         recognizesObsidianEmbeds: Bool = false) {
        self.source = source
        self.document = document
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        map = display.positionMap
        displayLength = display.attributedString.length
        let ns = source as NSString
        rows = document.rows.map { Self.listRow($0, source: ns, map: display.positionMap) }
        if rows.isEmpty {
            rows = [.init(range: NSRange(location: displayLength, length: 0), label: "Empty row", isChecked: nil)]
        }

        // The stripper's edits never share a character and build its text, so
        // its text, map and tokens agree, and each token lands in its own
        // row's rendered text: no overlap or stray-token check is needed.
        var authoritative = !document.rows.isEmpty && full.syntax != nil && map.stageCount == 2
            && map.editCount(inStage: 1) == document.rows.count + 1
            && Self.mapsRowBoundaries(of: document, source: ns, rendered: full.attributedString.string as NSString, map: full.positionMap)
        rawRow = nil
        if let rawBlock {
            if let row = document.row(atSourceLocation: rawBlock.location), document.rows[row].range == rawBlock {
                rawRow = row
            } else {
                authoritative = false
            }
        }

        var hazards: [NSRange] = []
        for token in full.sourceTokens where Self.isHazard(token, in: ns) { hazards.append(token.range) }
        hazards += full.lineCrossings
        let syntax = full.syntax
        let blockLiterals = syntax?.literalRanges(includeInline: false) ?? []
        let blockSet = Set(blockLiterals)
        let inline = (syntax?.literalRanges(includeInline: true) ?? []).filter { !blockSet.contains($0) }
        hazards += blockLiterals
        hazards += inline.filter { Self.containsLineBreak(ns, in: $0) }
        hazards += (syntax?.references(recognizesFrontmatter: recognizesFrontmatter,
                                       recognizesObsidianEmbeds: recognizesObsidianEmbeds) ?? []).map(\.sourceRange)
        // Whole lines: a token ending at a line break (a closed heading's
        // trailing `\s*` takes it) joins the next line to its rendered line.
        self.hazards = Self.merged(hazards.map { Self.lines(touching: $0, in: ns) })
        inlineLiterals = inline.sorted { $0.location < $1.location }
        lineStarts = Self.lineStarts(in: ns)
        isAuthoritative = authoritative
        fullRenderRows = IndexSet(integersIn: document.rows.indices)
    }

    /// Lists row metadata for `row`: its display range through the composed map.
    static func listRow(_ row: Row, source: NSString, map: PositionMap) -> MacListsTextView.ListRow {
        let start = map.renderedPosition(fromSource: row.contentRange.location)
        let end = map.renderedPosition(fromSource: NSMaxRange(row.contentRange))
        return listRow(row, source: source, range: NSRange(location: start, length: max(0, end - start)))
    }

    /// Lists row metadata for `row` shown at display `range`.
    static func listRow(_ row: Row, source: NSString, range: NSRange) -> MacListsTextView.ListRow {
        let label = String(source.substring(with: row.range).prefix(100)).replacingOccurrences(of: "\n", with: " ")
        return MacListsTextView.ListRow(range: range, label: label, isChecked: row.checkbox == nil ? nil : row.isChecked,
                                        marker: row.marker, headingLevel: row.headingLevel)
    }

    // MARK: - Splices

    /// Shows `newRaw` as raw Markdown (nil: no row), re-rendering the old and new raw rows.
    /// - Returns: The storage edits to apply in order, or nil to render in full.
    mutating func setRawRow(_ newRaw: Int?, using rendering: Rendering) -> [StorageEdit]? {
        guard isAuthoritative else { return nil }
        guard newRaw != rawRow else { return [] }
        if let newRaw { guard document.rows.indices.contains(newRaw) else { return nil } }
        let ns = source as NSString
        // Check both rows before changing anything, so a decline leaves this state intact.
        let changes = [rawRow.map { ($0, false) }, newRaw.map { ($0, true) }].compactMap { $0 }
        var renders: [RowRender] = []
        for (index, raw) in changes {
            let row = document.rows[index]
            guard rowAllowsSplice(row, in: ns), let render = renderRow(row, in: ns, raw: raw, using: rendering) else { return nil }
            renders.append(render)
        }
        var edits: [StorageEdit] = []
        for ((index, raw), render) in zip(changes, renders) {
            let row = document.rows[index]
            guard let edit = spliceRow(index, from: row, to: row, render: render, newSource: source, sourceDelta: 0) else {
                // Declining the first leaves this state as it was; the second, half changed.
                if !edits.isEmpty { isAuthoritative = false }
                return nil
            }
            edits.append(edit)
            rawRow = raw ? index : nil
        }
        return edits
    }

    /// Replaces `range` of the source, inside one row's content or exactly its
    /// checkbox, with `replacement`. `newSource` is the source after the edit.
    /// `storageRowLength`, when the hidden storage already shows a composition
    /// in the edited row, is that row's current display length.
    /// - Returns: The edited row and the storage edit to apply, or nil to render in full.
    mutating func edit(_ range: NSRange, replacement: String, newSource: String, using rendering: Rendering,
                       storageRowLength: Int? = nil) -> (row: Int, storage: StorageEdit)? {
        guard isAuthoritative else { return nil }
        let old = source as NSString, new = newSource as NSString
        let inserted = replacement as NSString
        let delta = inserted.length - range.length
        guard range.location >= 0, NSMaxRange(range) <= old.length, new.length == old.length + delta,
              let index = document.row(atSourceLocation: range.location) else { return nil }
        let row = document.rows[index]
        let removed = old.substring(with: range)
        let isToggle = row.checkbox == range && ["x", "X", " "].contains(removed) && ["x", "X", " "].contains(replacement)
        guard isToggle || (range.location >= row.contentRange.location && NSMaxRange(range) <= NSMaxRange(row.contentRange)),
              rowAllowsSplice(row, in: old) else { return nil }

        let local = NSRange(location: range.location - row.range.location, length: range.length)
        let oldText = old.substring(with: row.range) as NSString
        let newText = oldText.replacingCharacters(in: local, with: replacement) as NSString
        if !isToggle {
            let before = range.location > 0 ? old.character(at: range.location - 1) : 0
            let after = NSMaxRange(range) < old.length ? old.character(at: NSMaxRange(range)) : 0
            guard Self.isInert(removed), Self.isInert(replacement),
                  before != 0x5C, // not after a backslash, which would escape or stop escaping
                  before != 0x60 || after != 0x60, // never splitting or joining a backtick run
                  Self.keepsInlineStructure(oldText, newText),
                  editKeepsLine(at: range, replacement: replacement, row: row, old: old),
                  parensStayLocal(range, removed: removed, inserted: replacement, row: row, old: old, new: new) else { return nil }
        }

        // The edit must not change how this row or its neighbours parse.
        let newRow: Row
        do {
            let previous = index > 0 ? document.rows[index - 1] : nil
            let parsed = MarkdownListDocument.parseRows(in: new, from: (previous ?? row).range.location, count: previous == nil ? 1 : 2)
            guard parsed.count == (previous == nil ? 1 : 2), previous.map({ parsed[0] == $0 }) ?? true,
                  let candidate = parsed.last,
                  candidate.kind == row.kind, candidate.marker == row.marker, candidate.checkbox == row.checkbox,
                  candidate.headingLevel == row.headingLevel, candidate.isChecked == (isToggle ? replacement != " " : row.isChecked),
                  candidate.range.location == row.range.location, candidate.range.length == row.range.length + delta,
                  candidate.contentRange.location == row.contentRange.location,
                  candidate.contentRange.length == row.contentRange.length + delta else { return nil }
            newRow = candidate
        }
        guard let literals = inlineLiterals(splicedBy: range, delta: delta, in: old),
              rowAllowsSplice(newRow, in: new, checksHazards: false),
              let render = renderRow(newRow, in: new, raw: rawRow == index, literals: literals, using: rendering) else { return nil }
        // A decline leaves this state as it was (a failed self-check marks it).
        guard let storage = spliceRow(index, from: row, to: newRow, render: render, newSource: newSource,
                                      sourceDelta: delta, storageRowLength: storageRowLength) else { return nil }
        inlineLiterals = literals
        shiftHazards(after: NSMaxRange(row.range), by: delta)
        shiftLineStarts(after: range.location, by: delta)
        return (index, storage)
    }

    // MARK: - Row rendering

    private struct RowRender {
        /// The row's compact display text.
        let text: NSMutableAttributedString
        /// The row's stripping edits, in source coordinates.
        let edits: [PositionMap.EditSpan]
        /// The content's rendered span, relative to the rendered row.
        let span: Range<Int>
    }

    /// Renders one row as the full render would show it, or nil when the row's
    /// tokens show it depends on other rows.
    private func renderRow(_ row: Row, in source: NSString, raw: Bool, literals: [NSRange]? = nil,
                           using rendering: Rendering) -> RowRender? {
        let window = row.range
        let text = source.substring(with: window)
        var rebased: [NSRange] = []
        for literal in Self.ranges(in: literals ?? inlineLiterals, overlapping: window) {
            guard literal.location >= window.location, NSMaxRange(literal) <= NSMaxRange(window) else { return nil }
            rebased.append(NSRange(location: literal.location - window.location, length: literal.length))
        }
        let parsed = MarkdownImageParser.ParsedSource(text, literalRanges: rebased, blockLiteralRanges: [], references: [])
        let result = rendering.renderer.render(text, editingBlockRange: raw ? NSRange(location: 0, length: window.length) : nil,
                                               blockImages: false, parsed: parsed, imageRendering: rendering.imageRendering)
        let rowText = text as NSString
        guard result.lineCrossings.isEmpty, !result.sourceTokens.contains(where: { Self.isHazard($0, in: rowText) }),
              result.positionMap.stageCount == 1 else { return nil }
        let localEdits = result.positionMap.edits(inStage: 0, indices: 0..<result.positionMap.editCount(inStage: 0))
        // The row's stripped text and map must end together, or the rows after it would drift.
        guard result.positionMap.renderedPosition(fromSource: window.length) == result.attributedString.length else { return nil }
        let content = NSRange(location: row.contentRange.location - window.location, length: row.contentRange.length)
        let rendered = result.positionMap.renderedRange(fromSource: content)
        guard rendered.location >= 0, rendered.length >= 0, NSMaxRange(rendered) <= result.attributedString.length else { return nil }
        let edits = localEdits
            .map { (sourceOffset: $0.sourceOffset + window.location, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) }
        guard edits.allSatisfy({ $0.sourceOffset >= window.location && $0.sourceOffset + $0.sourceLength <= NSMaxRange(window) }) else { return nil }
        let display = MacListsRenderer.compactRow(result.attributedString.attributedSubstring(from: rendered), style: rendering.style)
        return RowRender(text: display, edits: edits, span: rendered.location..<NSMaxRange(rendered))
    }

    /// Splices row `index`'s new render into the map, rows and document.
    /// `old` is the row before the change; `new` the row in `newSource`.
    private mutating func spliceRow(_ index: Int, from old: Row, to new: Row, render: RowRender, newSource: String,
                                    sourceDelta: Int, storageRowLength: Int? = nil) -> StorageEdit? {
        // Stage 0: the row's stripping edits; later edits move with the source.
        let oldIndices = map.editIndices(inStage: 0, sourceOffsets: old.range.location..<NSMaxRange(old.range))
        if oldIndices.lowerBound > 0,
           let before = map.edits(inStage: 0, indices: (oldIndices.lowerBound - 1)..<oldIndices.lowerBound).first,
           before.sourceOffset + before.sourceLength > old.range.location { return nil }
        let oldEdits = map.edits(inStage: 0, indices: oldIndices)
        guard oldEdits.allSatisfy({ $0.sourceOffset + $0.sourceLength <= NSMaxRange(old.range) }) else { return nil }
        let rowStart = map.renderedPosition(fromSource: old.range.location, inStage: 0)
        let stripped = { (edits: [PositionMap.EditSpan]) in edits.reduce(0) { $0 + $1.renderedLength - $1.sourceLength } }
        let renderedDelta = sourceDelta + stripped(render.edits) - stripped(oldEdits)

        // Stage 1: the gaps before and after this row (or the final edit).
        let isLast = index + 1 == document.rows.count
        let gaps = map.edits(inStage: 1, indices: index..<(index + 2))
        guard gaps.count == 2 else { return nil }
        let previousEnd = gaps[0].sourceOffset
        let oldStart = gaps[0].sourceOffset + gaps[0].sourceLength, oldEnd = gaps[1].sourceOffset
        let next = gaps[1].sourceOffset + gaps[1].sourceLength + renderedDelta
        let start = rowStart + render.span.lowerBound, end = rowStart + render.span.upperBound
        let oldDisplay = rows[index].range
        // Spans never clamp, and gaps between rows hold text, so each row's
        // display range is exactly its text (old and new alike).
        guard start >= previousEnd, end >= start, next >= end,
              index == 0 || (start > previousEnd && oldStart > previousEnd),
              isLast || (next > end && gaps[1].sourceLength > 0),
              oldDisplay.length == oldEnd - oldStart, render.text.length == end - start else { return nil }
        let newGaps = [MacListsRenderer.gapEdit(from: previousEnd, to: start, beforeRow: index),
                       isLast ? MacListsRenderer.finalEdit(from: end, length: next)
                              : MacListsRenderer.gapEdit(from: end, to: next, beforeRow: index + 1)]

        map.splice(stage: 0, replacingEditsAt: oldIndices, with: render.edits, shiftingLaterBy: sourceDelta)
        map.splice(stage: 1, replacingEditsAt: index..<(index + 2), with: newGaps, shiftingLaterBy: renderedDelta)
        document.replaceRow(at: index, with: new, source: newSource, shiftingLaterBy: sourceDelta)
        source = newSource

        let displayDelta = render.text.length - oldDisplay.length
        displayLength += displayDelta
        rows[index] = Self.listRow(new, source: newSource as NSString, map: map)
        if displayDelta != 0 {
            rows.withUnsafeMutableBufferPointer { buffer in
                for later in (index + 1)..<buffer.count {
                    let row = buffer[later]
                    buffer[later] = .init(range: NSRange(location: row.range.location + displayDelta, length: row.range.length),
                                          label: row.label, isChecked: row.isChecked, marker: row.marker, headingLevel: row.headingLevel)
                }
            }
        }
        // Self-check, O(row): the row's composed range is where its text goes.
        guard rows[index].range == NSRange(location: oldDisplay.location, length: render.text.length) else {
            assertionFailure("Lists row splice disagrees with its map: \(rows[index].range) vs \(oldDisplay.location)+\(render.text.length)")
            isAuthoritative = false
            return nil
        }
        plainRows.remove(index)
        pendingRows.remove(index)
        fullRenderRows.remove(index)
        return StorageEdit(range: NSRange(location: oldDisplay.location, length: storageRowLength ?? oldDisplay.length),
                           replacement: render.text)
    }

    // MARK: - Eligibility

    /// Whether `row` can be rendered alone: a paragraph, list item, quote, or
    /// one-line heading touching no hazard, whose lines cannot form syntax with
    /// the lines around it.
    /// `checksHazards` is false for a row of an edited source the hazards do
    /// not describe yet (they cannot have changed when the row before the edit passed);
    /// `hazards` replaces them for one that new hazards describe.
    private func rowAllowsSplice(_ row: Row, in source: NSString, checksHazards: Bool = true, hazards: [NSRange]? = nil) -> Bool {
        switch row.kind {
        case .paragraph, .listItem, .quote: break
        case .heading: guard !Self.containsLineBreak(source, in: row.range) else { return false }
        case .code, .table, .rule: return false
        }
        guard !checksHazards
                || !Self.ranges(in: hazards ?? self.hazards, overlapping: row.range).contains(where: { NSIntersectionRange($0, row.range).length > 0 })
        else { return false }
        let end = NSMaxRange(row.range)
        var lineStart = row.range.location
        var lastLine = ""
        while true {
            var start = 0, lineEnd = 0, contentsEnd = 0
            source.getLineStart(&start, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
            lastLine = source.substring(with: NSRange(location: start, length: min(contentsEnd, end) - start))
            guard Self.lineAllowsSplice(lastLine, isFirst: start == row.range.location) else { return false }
            if contentsEnd >= end || lineEnd <= lineStart { break }
            lineStart = lineEnd
        }
        // A trailing backslash is a hard break when a non-blank line follows,
        // and the full render removes it: a row's first line decides that for
        // the line before it, and the next line for the row's last line.
        if row.range.location > 0 {
            let previous = source.lineRange(for: NSRange(location: row.range.location - 1, length: 0))
            var contentsEnd = 0
            source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: previous.location, length: 0))
            if contentsEnd > previous.location, source.character(at: contentsEnd - 1) == 0x5C { return false }
        }
        if lastLine.hasSuffix("\\") {
            // `end` is inside the row's last line, so the next line starts after that line.
            let nextStart = NSMaxRange(source.lineRange(for: NSRange(location: end, length: 0)))
            if nextStart < source.length {
                var contentsEnd = 0
                source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: nextStart, length: 0))
                let next = source.substring(with: NSRange(location: nextStart, length: contentsEnd - nextStart))
                // The stripper's own blank test, so nothing it treats as text counts as blank.
                if !next.trimmingCharacters(in: .whitespaces).isEmpty { return false }
            }
        }
        return true
    }

    /// Whether a row line cannot form a multi-line token or a fence: no fence
    /// run anywhere (after quote or list markers it still opens a code block),
    /// no first line opening frontmatter, and no ATX heading with no content
    /// or with a closing sequence (the heading pattern's white space after the
    /// opening or closing `#` run can take a line break).
    private static func lineAllowsSplice(_ line: String, isFirst: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if line.contains("```") || line.contains("~~~") { return false }
        if isFirst, trimmed == "---" || trimmed == "+++" { return false }
        let units = Array(line.utf16)
        if units.first == 0x23 { // "#"
            let hashes = units.prefix { $0 == 0x23 }.count
            if hashes <= 6, isWhitespace(units.dropFirst(hashes)) { return false }
            if let last = units.lastIndex(where: { !isWhitespace($0) }), units[last] == 0x23 { return false }
        }
        return true
    }

    /// Whether the edited line keeps its structure: indentation (and a quote's
    /// markers) unchanged and untouched, non-blank, and never becoming or
    /// ceasing to be an underline, rule, fence, or frontmatter delimiter.
    private func editKeepsLine(at range: NSRange, replacement: String, row: Row, old: NSString) -> Bool {
        let line = old.lineRange(for: NSRange(location: range.location, length: 0))
        var contentsEnd = 0
        old.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
        guard NSMaxRange(range) <= contentsEnd else { return false }
        let oldLine = old.substring(with: NSRange(location: line.location, length: contentsEnd - line.location)) as NSString
        let local = NSRange(location: range.location - line.location, length: range.length)
        let newLine = oldLine.replacingCharacters(in: local, with: replacement) as NSString
        let prefix = Self.structuralPrefixLength(oldLine, quote: row.kind == .quote)
        guard local.location >= prefix, Self.structuralPrefixLength(newLine, quote: row.kind == .quote) == prefix else { return false }
        // The line's content (after a list item's marker on its first line)
        // keeps its CommonMark block type, which decides how the next line
        // parses: after a heading, say, an indented line is code, while after
        // a paragraph it continues that paragraph.
        let contentStart = row.kind == .listItem && line.location == row.range.location
            ? row.contentRange.location - line.location : prefix
        guard local.location >= contentStart else { return false }
        let oldContent = Array(oldLine.substring(from: contentStart).utf16), newContent = Array(newLine.substring(from: contentStart).utf16)
        guard !Self.isWhitespace(oldContent), !Self.isWhitespace(newContent),
              Self.blockStart(oldContent) == Self.blockStart(newContent) else { return false }
        for text in [oldLine as String, newLine as String] {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if ["---", "...", "+++"].contains(trimmed) || Self.isUnderlineOrRule(trimmed) { return false }
            guard Self.lineAllowsSplice(text, isFirst: line.location == row.range.location) else { return false }
        }
        return true
    }

    /// What kind of block a line's content would start in CommonMark, as bits:
    /// indented code, ATX heading, setext underline, thematic break, bullet or
    /// ordered list marker, or quote, HTML, or fence.
    private static func blockStart(_ content: [UInt16]) -> Int {
        var bits = 0
        var index = 0, column = 0
        while index < content.count, content[index] == 0x20 || content[index] == 0x09 {
            column += content[index] == 0x09 ? 4 - column % 4 : 1
            index += 1
        }
        if column >= 4 { bits |= 1 }
        let rest = content[index...]
        func followedBySpaceOrEnd(_ offset: Int) -> Bool {
            offset >= content.count || content[offset] == 0x20 || content[offset] == 0x09
        }
        let hashes = rest.prefix { $0 == 0x23 }.count
        if (1...6).contains(hashes), followedBySpaceOrEnd(index + hashes) { bits |= 2 }
        let trimmed = String(decoding: rest, as: UTF16.self).trimmingCharacters(in: .whitespaces)
        if let first = trimmed.first, first == "=" || first == "-", trimmed.allSatisfy({ $0 == first }) { bits |= 4 }
        if isUnderlineOrRule(trimmed), let first = trimmed.first, first != "=" { bits |= 8 }
        if let first = rest.first, [0x2D, 0x2B, 0x2A].contains(first), followedBySpaceOrEnd(index + 1) { bits |= 16 }
        let digits = rest.prefix { (0x30...0x39).contains($0) }.count
        if (1...9).contains(digits), index + digits < content.count, [0x2E, 0x29].contains(content[index + digits]),
           followedBySpaceOrEnd(index + digits + 1) { bits |= 32 }
        if let first = rest.first, [0x3E, 0x3C, 0x60, 0x7E].contains(first) { bits |= 64 } // > < ` ~
        return bits
    }

    /// Leading spaces and tabs, then for a quote line its `>` markers and the
    /// whitespace after each.
    private static func structuralPrefixLength(_ line: NSString, quote: Bool) -> Int {
        var index = 0
        while index < line.length, [0x20, 0x09].contains(line.character(at: index)) { index += 1 }
        while quote, index < line.length, line.character(at: index) == 0x3E {
            index += 1
            while index < line.length, [0x20, 0x09].contains(line.character(at: index)) { index += 1 }
        }
        return index
    }

    /// A setext underline (only `=` or only `-`) or a thematic break (three or
    /// more of one of `-*_`, with spaces and tabs between).
    private static func isUnderlineOrRule(_ trimmed: String) -> Bool {
        guard let first = trimmed.first else { return false }
        if first == "=" || first == "-", trimmed.allSatisfy({ $0 == first }) { return true }
        guard "-*_".contains(first) else { return false }
        let marks = trimmed.filter { $0 != " " && $0 != "\t" }
        return marks.count >= 3 && marks.allSatisfy { $0 == first }
    }

    /// Text that an edit may insert or remove: no line breaks, tabs or other
    /// controls, and none of the characters that open or close code, links,
    /// HTML, quotes, tables, escapes, or attachments.
    private static func isInert(_ text: String) -> Bool {
        !text.utf16.contains { unit in
            unit < 0x20 || unit == 0x7F || unit == 0x85 || unit == 0x2028 || unit == 0x2029 || unit == 0xFFFC
                || [0x60, 0x5C, 0x7C, 0x5B, 0x5D, 0x3C, 0x3E].contains(unit) // ` \ | [ ] < >
        }
    }

    /// Whether the row's text before and after the edit has no HTML, images or
    /// link definitions, and the same link and bracket pairs.
    private static func keepsInlineStructure(_ old: NSString, _ new: NSString) -> Bool {
        for text in [old, new] {
            for forbidden in ["<", "![", "]:", "-->", "?>", "]]>"] where text.range(of: forbidden, options: .literal).location != NSNotFound { return false }
        }
        return ["](", "[]", "()", "[[", "]]"].allSatisfy { count(of: $0, in: old) == count(of: $0, in: new) }
    }

    private static func count(of needle: String, in text: NSString) -> Int {
        var count = 0, location = 0
        while location < text.length {
            let found = text.range(of: needle, options: .literal, range: NSRange(location: location, length: text.length - location))
            guard found.location != NSNotFound else { break }
            count += 1
            location = NSMaxRange(found)
        }
        return count
    }

    /// A `)` inserted or removed can end a link's destination: it must not
    /// end or extend a link that reaches outside the row.
    private func parensStayLocal(_ range: NSRange, removed: String, inserted: String, row: Row, old: NSString, new: NSString) -> Bool {
        let removedParens = removed.utf16.filter { $0 == 0x29 }.count, insertedParens = inserted.utf16.filter { $0 == 0x29 }.count
        guard removedParens + insertedParens > 0 else { return true }
        guard removedParens + insertedParens == 1 else { return false }
        // The destination a `)` at the edit would end starts at the nearest
        // `](` before it, unless a `)` comes first.
        guard let opening = Self.pendingDestination(before: range.location, in: old) else { return true }
        guard opening >= row.range.location, Self.linkTextStaysInRow(closingBracket: opening - 1, row: row, in: old) else { return false }
        guard removedParens == 1 else { return true }
        // Without this `)`, the destination runs to the next one, which must stay in the row.
        let newEnd = NSMaxRange(row.range) + inserted.utf16.count - range.length
        let start = range.location + inserted.utf16.count
        let next = new.range(of: ")", options: .literal, range: NSRange(location: start, length: max(0, newEnd - start)))
        return next.location != NSNotFound
    }

    /// The location of the `(` of the nearest `](` before `location` with no
    /// `)` between them, nil when a `)` or the document start comes first, and
    /// -1 (before any row) when 64K code units hold neither.
    private static func pendingDestination(before location: Int, in source: NSString) -> Int? {
        var index = location - 1
        let limit = max(0, location - 65_536)
        while index >= limit {
            let unit = source.character(at: index)
            if unit == 0x29 { return nil }
            if unit == 0x28, index > 0, source.character(at: index - 1) == 0x5D { return index }
            index -= 1
        }
        return limit == 0 ? nil : -1
    }

    /// Whether every `[` that could open the link text ending at `bracket`
    /// lies in the row: a `]` earlier in the row closes any `[` before it.
    private static func linkTextStaysInRow(closingBracket bracket: Int, row: Row, in source: NSString) -> Bool {
        var index = bracket - 1
        while index >= row.range.location {
            if source.character(at: index) == 0x5D { return true }
            index -= 1
        }
        let limit = max(0, row.range.location - 65_536)
        while index >= limit {
            let unit = source.character(at: index)
            if unit == 0x5D { return true }
            if unit == 0x5B { return false }
            index -= 1
        }
        return limit == 0
    }

    // MARK: - Facts after an edit

    /// The inline literals after replacing `range` by `delta` more code units,
    /// or nil when the edit could change a code span: it must leave each span
    /// it touches inside that span's content, with at least one character.
    private func inlineLiterals(splicedBy range: NSRange, delta: Int, in old: NSString) -> [NSRange]? {
        var literals = inlineLiterals
        let first = literals.firstIndex { NSMaxRange($0) > range.location } ?? literals.count
        for index in first..<literals.count {
            let literal = literals[index]
            if literal.location >= NSMaxRange(range) {
                literals[index].location += delta
                continue
            }
            // Overlapping (an insertion strictly inside, or a removal within it).
            guard literal.location < range.location || (range.length > 0 && literal.location < NSMaxRange(range)) else { continue }
            var run = 0
            while literal.location + run < NSMaxRange(literal), old.character(at: literal.location + run) == 0x60 { run += 1 }
            guard run > 0, range.location >= literal.location + run, NSMaxRange(range) <= NSMaxRange(literal) - run,
                  literal.length + delta - 2 * run >= 1 else { return nil }
            literals[index].length += delta
        }
        return literals
    }

    private mutating func shiftHazards(after location: Int, by delta: Int) {
        guard delta != 0 else { return }
        let first = hazards.firstIndex { $0.location >= location } ?? hazards.count
        for index in first..<hazards.count { hazards[index].location += delta }
    }

    private mutating func shiftLineStarts(after location: Int, by delta: Int) {
        guard delta != 0 else { return }
        let first = lineStarts.lastIndex(atOrBefore: location) { $0 }.map { $0 + 1 } ?? 0
        lineStarts.withUnsafeMutableBufferPointer { buffer in
            for index in first..<buffer.count { buffer[index] += delta }
        }
    }

    // MARK: - Verification

    /// The first difference between `actual` with its `display` text and a full
    /// render's `expected` state, or nil: display text and attributes, rows,
    /// document, raw row, hazards, code spans, line index, and both map stages
    /// (their edits, and for small sources every answer).
    static func difference(_ actual: MacListsPresentation, _ display: NSAttributedString,
                           from expected: MacListsPresentation, _ expectedDisplay: NSAttributedString) -> String? {
        if !(actual.source as NSString).isEqual(to: expected.source) { return "source" }
        if actual.isProvisional != expected.isProvisional { return "provisional \(actual.isProvisional) vs \(expected.isProvisional)" }
        if !display.isEqual(to: expectedDisplay) {
            if display.string != expectedDisplay.string { return "display text \(display.string.debugDescription.prefix(300)) vs \(expectedDisplay.string.debugDescription.prefix(300))" }
            var location = 0
            while location < display.length {
                var range = NSRange(), other = NSRange()
                let a = display.attributes(at: location, effectiveRange: &range)
                let b = expectedDisplay.attributes(at: location, effectiveRange: &other)
                if !(a as NSDictionary).isEqual(to: b) {
                    let keys = Set(a.keys).union(b.keys).filter { key in
                        !((a[key] as? NSObject)?.isEqual(b[key]) ?? (b[key] == nil))
                    }
                    let detail = keys.map { "\($0.rawValue): \(String(describing: a[$0])) vs \(String(describing: b[$0]))" }
                    return "display attributes at \(location) of \(display.string.debugDescription): \(detail)"
                }
                location = min(NSMaxRange(range), NSMaxRange(other))
            }
            return "display attributes"
        }
        if actual.displayLength != expected.displayLength { return "displayLength" }
        if actual.document.rows != expected.document.rows { return "document rows" }
        if !(actual.document.source as NSString).isEqual(to: expected.document.source) { return "document source" }
        if actual.rawRow != expected.rawRow { return "raw row \(String(describing: actual.rawRow)) vs \(String(describing: expected.rawRow))" }
        if actual.rows.count != expected.rows.count { return "row count" }
        for (index, (a, b)) in zip(actual.rows, expected.rows).enumerated() {
            if a.range != b.range || a.label != b.label || a.isChecked != b.isChecked || a.marker != b.marker || a.headingLevel != b.headingLevel {
                return "list row \(index): \(a) vs \(b)"
            }
        }
        if actual.hazards != expected.hazards { return "hazards \(actual.hazards) vs \(expected.hazards)" }
        if actual.inlineLiterals != expected.inlineLiterals { return "inline literals \(actual.inlineLiterals) vs \(expected.inlineLiterals)" }
        if actual.lineStarts != expected.lineStarts { return "line starts" }
        // Splices only happen on an authoritative state; a full render's own may not be.
        if actual.isAuthoritative && !expected.isAuthoritative { return "authoritative after a splice the full render rejects" }
        if actual.map.stageCount != expected.map.stageCount { return "stage count" }
        for stage in 0..<actual.map.stageCount {
            let a = actual.map.edits(inStage: stage, indices: 0..<actual.map.editCount(inStage: stage))
            let b = expected.map.edits(inStage: stage, indices: 0..<expected.map.editCount(inStage: stage))
            if a.count != b.count || !zip(a, b).allSatisfy({ $0 == $1 }) {
                let first = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
                return "stage \(stage) edits (\(a.count) vs \(b.count)) first difference \(String(describing: first))"
            }
        }
        let length = (actual.source as NSString).length
        guard length < 4000 else { return nil }
        for position in 0...length where actual.map.renderedPosition(fromSource: position) != expected.map.renderedPosition(fromSource: position) {
            return "renderedPosition(\(position))"
        }
        for position in 0...actual.displayLength {
            for upstream in [false, true] where actual.map.sourcePosition(fromRendered: position, upstream: upstream)
                != expected.map.sourcePosition(fromRendered: position, upstream: upstream) {
                return "sourcePosition(\(position), upstream: \(upstream))"
            }
        }
        return nil
    }

    // MARK: - Helpers

    /// Tokens whose rendering depends on other rows: code blocks, frontmatter,
    /// tables, anything spanning a line break, and images (a row renders
    /// without the document's image references, so it would show an image as text).
    private static func isHazard(_ token: Token, in source: NSString) -> Bool {
        switch token.kind {
        case .codeBlock, .frontmatter, .tableHeader, .tableSeparator, .tableRow, .image: return true
        default: return containsLineBreak(source, in: token.range)
        }
    }

    /// Whether the stripped text and its map agree at every row boundary: the
    /// line break before and after each row maps to that same break (or to the
    /// space a joined soft break became). A heading whose white space takes a
    /// line break strips the boundary after its row (an empty `#` heading
    /// takes the next line as its text; a closed `## x ##` heading takes the
    /// line break before a blank line, which shows when that line ends
    /// differently, as `\r\n` after `\n` or U+2028 does). The row's span then
    /// collapses onto the next row's, and splices beside it (provisional ones
    /// at least) place the rows around it differently from a full render.
    private static func mapsRowBoundaries(of document: MarkdownListDocument, source: NSString, rendered: NSString,
                                          map: PositionMap) -> Bool {
        guard map.renderedPosition(fromSource: source.length) == rendered.length else { return false }
        func agrees(at location: Int) -> Bool {
            guard location >= 0, location < source.length else { return true }
            let position = map.renderedPosition(fromSource: location)
            guard position >= 0, position < rendered.length else { return false }
            let original = source.character(at: location), shown = rendered.character(at: position)
            if shown == original { return true }
            if original == 0x0A && shown == 0x20 { return true }
            // `MarkdownRenderer.joinSoftBreaks` replaces standalone `\r` with `" "` and `\r\n` with `" \u{200B}"`.
            if original == 0x0D && shown == 0x20 {
                if location + 1 < source.length, source.character(at: location + 1) == 0x0A {
                    return position + 1 < rendered.length && rendered.character(at: position + 1) == 0x200B
                }
                return true
            }
            if original == 0x0A && shown == 0x200B {
                return location > 0 && source.character(at: location - 1) == 0x0D
                    && position > 0 && rendered.character(at: position - 1) == 0x20
            }
            return false
        }
        return document.rows.allSatisfy { agrees(at: $0.range.location - 1) && agrees(at: NSMaxRange($0.range)) }
    }

    private static let lineBreaks = CharacterSet(charactersIn: "\n\r\u{85}\u{2028}\u{2029}")

    private static func containsLineBreak(_ source: NSString, in range: NSRange) -> Bool {
        guard range.length > 0, NSMaxRange(range) <= source.length else { return range.length > 0 }
        return source.rangeOfCharacter(from: lineBreaks, options: .literal, range: range).location != NSNotFound
    }

    /// Whether `units` holds only white space as a regex `\s` may match it
    /// (a superset: Unicode spaces, tabs, line breaks, vertical tab, form feed).
    private static func isWhitespace<C: Collection>(_ units: C) -> Bool where C.Element == UInt16 {
        units.allSatisfy(isWhitespace)
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    /// The ranges among sorted, merged-or-not `ranges` that may overlap `window`.
    private static func ranges(in ranges: [NSRange], overlapping window: NSRange) -> ArraySlice<NSRange> {
        // Sorted by location: candidates start before the window's end. Merged
        // hazards and code spans never nest, so their ends ascend too.
        let upper = ranges.lastIndex(atOrBefore: NSMaxRange(window) - 1) { $0.location }.map { $0 + 1 } ?? 0
        var lower = upper
        while lower > 0, NSMaxRange(ranges[lower - 1]) > window.location { lower -= 1 }
        return ranges[lower..<upper]
    }

    /// The lines `range` touches, including the line at its end.
    private static func lines(touching range: NSRange, in source: NSString) -> NSRange {
        let start = source.lineRange(for: NSRange(location: min(range.location, source.length), length: 0)).location
        let end = NSMaxRange(source.lineRange(for: NSRange(location: min(NSMaxRange(range), source.length), length: 0)))
        return NSRange(location: start, length: end - start)
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// 0, then the offset after every LF not preceded by CR, as `CaretPositionCalculator` counts lines.
    static func lineStarts(in source: NSString) -> [Int] {
        var starts = [0]
        var buffer = [unichar](repeating: 0, count: 4096)
        var previous: unichar = 0, offset = 0
        while offset < source.length {
            let count = min(buffer.count, source.length - offset)
            source.getCharacters(&buffer, range: NSRange(location: offset, length: count))
            for index in 0..<count {
                let unit = buffer[index]
                if unit == 0x0A && previous != 0x0D { starts.append(offset + index + 1) }
                previous = unit
            }
            offset += count
        }
        return starts
    }
}

// MARK: - Provisional states (large documents)

/// A document too large to render in full while the editor waits shows a
/// provisional state first: built without a full render, and changed by
/// splices that re-parse only the rows a change can reach. Its list document,
/// rows, raw row, line index and row geometry are always exact, so selections
/// and edits land where they would after a full render; only its display
/// differs, showing some rows plain (their content's text, each position
/// mapping to itself) or rendered with parse facts an edit made stale, until a
/// full render replaces it.
extension MacListsPresentation {
    /// The provisional state for `source`: rows in `window` (when they can be
    /// rendered alone) as a full render shows them, using parse facts of the
    /// blocks around them, and every other row plain.
    static func provisional(source: String, document: MarkdownListDocument, rawRow: Int?, window: Range<Int>,
                            using rendering: Rendering) -> (presentation: MacListsPresentation, display: NSMutableAttributedString) {
        let ns = source as NSString
        // Every row plain: the map is the identity until the compact stage
        // drops the text between rows, and the display is one attribute run.
        let text = NSMutableString(capacity: ns.length)
        var gaps: [PositionMap.EditSpan] = []
        gaps.reserveCapacity(document.rows.count + 1)
        var rows: [MacListsTextView.ListRow] = []
        rows.reserveCapacity(document.rows.count)
        var previousEnd = 0
        for (index, row) in document.rows.enumerated() {
            if index > 0 { text.append("\n") }
            gaps.append(MacListsRenderer.gapEdit(from: previousEnd, to: row.contentRange.location, beforeRow: index))
            previousEnd = NSMaxRange(row.contentRange)
            let location = text.length
            MacListsRenderer.appendPlainText(of: row.contentRange, in: ns, to: text)
            rows.append(listRow(row, source: ns, range: NSRange(location: location, length: row.contentRange.length)))
        }
        gaps.append(MacListsRenderer.finalEdit(from: previousEnd, length: ns.length))
        let display = NSMutableAttributedString(string: text as String, attributes: rendering.style.plainAttributes)
        var presentation = MacListsPresentation(plain: source, document: document, rows: rows,
                                                map: PositionMap(edits: []).followed(by: PositionMap(edits: gaps)),
                                                displayLength: display.length, rawRow: rawRow,
                                                recognizesFrontmatter: rendering.renderer.recognizesFrontmatter,
                                                recognizesObsidianEmbeds: rendering.renderer.recognizesObsidianEmbeds)
        for edit in presentation.renderPendingRows(in: window, using: rendering) {
            MacListsRenderer.replace(edit.range, of: display, with: edit.replacement)
        }
        return (presentation, display)
    }

    /// Every row of `document` plain.
    private init(plain source: String, document: MarkdownListDocument, rows: [MacListsTextView.ListRow], map: PositionMap,
                 displayLength: Int, rawRow: Int?, recognizesFrontmatter: Bool, recognizesObsidianEmbeds: Bool = false) {
        self.source = source
        self.document = document
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        self.map = map
        self.displayLength = displayLength
        self.rows = rows.isEmpty ? [.init(range: NSRange(location: displayLength, length: 0), label: "Empty row", isChecked: nil)] : rows
        self.rawRow = rawRow.flatMap { document.rows.indices.contains($0) ? $0 : nil }
        let ns = source as NSString
        hazards = (recognizesFrontmatter ? MarkdownFrontmatter.range(in: source) : nil).map { [Self.lines(touching: $0, in: ns)] } ?? []
        inlineLiterals = []
        lineStarts = Self.lineStarts(in: ns)
        isAuthoritative = !document.rows.isEmpty
        isProvisional = true
        plainRows = IndexSet(integersIn: document.rows.indices)
        pendingRows = plainRows
    }

    /// Renders the pending rows among `range` as a full render would, after
    /// learning the parse facts of the blocks around them. Rows that cannot
    /// be rendered alone stay plain.
    /// - Returns: The storage edits to apply in order. A state left not
    ///   authoritative afterwards (a failed self-check) needs rebuilding.
    mutating func renderPendingRows(in range: Range<Int>, using rendering: Rendering) -> [StorageEdit] {
        let range = range.clamped(to: document.rows.indices)
        let pending = pendingRows.intersection(IndexSet(integersIn: range))
        guard isAuthoritative, let first = pending.first, let last = pending.last else { return [] }
        learnFacts(forRows: first..<(last + 1), replacingIn: pending)
        let ns = source as NSString
        var edits: [StorageEdit] = []
        for index in pending {
            pendingRows.remove(index)
            let row = document.rows[index]
            guard rowAllowsSplice(row, in: ns), let render = renderRow(row, in: ns, raw: rawRow == index, using: rendering) else { continue }
            if let edit = spliceRow(index, from: row, to: row, render: render, newSource: source, sourceDelta: 0) {
                edits.append(edit)
            } else if !isAuthoritative {
                break
            }
        }
        return edits
    }

    /// Replaces `range` of the source with `replacement` (`newSource` is the
    /// source after it), re-parsing only the rows the change can reach and
    /// showing them rendered alone where they can be and lie in `window` (row
    /// indices after the change), otherwise plain. Facts the change touches
    /// are dropped. A raw row the change reaches is no longer raw.
    ///
    /// Rows the change only moved (their text unchanged: rows between the two
    /// ends of a move, or between rows a multi-row change rewrote) keep what
    /// they show, read from `display` (the current display text), their
    /// stripping edits and facts, so a change costs the rows it rewrote and
    /// arithmetic for the rest; the storage edits leave the rows that keep
    /// their order in place.
    /// - Returns: The storage edits to apply in order, or nil (leaving this
    ///   state as it was unless it is no longer authoritative) when only a
    ///   rebuild can show the change.
    mutating func spliceProvisionally(_ range: NSRange, replacement: String, newSource: String, window: Range<Int>,
                                      display: NSAttributedString? = nil, using rendering: Rendering) -> [StorageEdit]? {
        guard isAuthoritative else { return nil }
        let old = source as NSString, new = newSource as NSString
        let length = (replacement as NSString).length
        let delta = length - range.length
        guard range.location >= 0, NSMaxRange(range) <= old.length, new.length == old.length + delta else { return nil }
        var changed: (old: Range<Int>, new: [Row], reused: [Int?])
        if let display, display.length == displayLength,
           let reparsed = document.reparsedRowsReusing(replacing: range, length: length, in: new) {
            changed = reparsed
        } else if let reparsed = document.reparsedRows(replacing: range, length: length, in: new) {
            changed = (reparsed.old, reparsed.new, [])
        } else {
            let rows = Self.changedRows(from: document, to: MarkdownListDocument(newSource), replacing: range, length: length)
            changed = (rows.old, rows.new, [])
        }
        return replaceRows(changed.old, with: changed.new, reusing: changed.reused, display: display, newSource: newSource,
                           delta: delta, window: window, raw: nil,
                           hazards: Self.ranges(hazards, replacing: range, length: length, stretching: true),
                           literals: Self.ranges(inlineLiterals, replacing: range, length: length, stretching: false),
                           edit: (range, length), using: rendering)
    }

    /// Moves the raw row to `newRaw` (nil: none) as `setRawRow` does, but
    /// shows a row that cannot be rendered alone plain instead of declining.
    /// - Returns: The storage edits to apply in order, or nil when only a rebuild can.
    mutating func setRawRowProvisionally(_ newRaw: Int?, using rendering: Rendering) -> [StorageEdit]? {
        guard isAuthoritative else { return nil }
        guard newRaw != rawRow else { return [] }
        if let newRaw { guard document.rows.indices.contains(newRaw) else { return nil } }
        var edits: [StorageEdit] = []
        for (index, raw) in [rawRow.map { ($0, Int?.none) }, newRaw.map { ($0, Int?.some($0)) }].compactMap({ $0 }) {
            guard let spliced = replaceRows(index..<(index + 1), with: [document.rows[index]], newSource: source, delta: 0,
                                            window: index..<(index + 1), raw: raw, hazards: hazards, literals: inlineLiterals,
                                            edit: nil, using: rendering) else {
                if !edits.isEmpty { isAuthoritative = false }
                return nil
            }
            edits += spliced
        }
        return edits
    }

    /// What a row the change only moved keeps: its stripping edits (indices
    /// into the region's), its content's span relative to where the row
    /// starts in the stripped text, and its stripped length.
    private struct KeptRow {
        let old: Int
        let edits: Range<Int>
        let span: Range<Int>
        let length: Int
    }

    /// One new row's display text: rendered or plain now, or an old row's slice.
    private enum RowText {
        case new(NSAttributedString)
        case kept(NSRange)

        var length: Int {
            switch self {
            case .new(let text): text.length
            case .kept(let range): range.length
            }
        }
    }

    /// Replaces rows `oldRows` with `newRows` of `newSource`, which differs
    /// from the source only between the start of the first and the start of
    /// the row after the last (by `delta` code units, through `edit`).
    /// `reused[i]`, when given, is the row of `oldRows` that `newRows[i]` is,
    /// moved: it keeps its slice of `display` and its state where its edits
    /// and display allow. Neighbours whose stage-0 edits cross into the change
    /// join it. Other rows in `window`, the row `raw` (shown raw) and joined
    /// neighbours are rendered alone where they can be; the rest are plain,
    /// and those outside the window pending.
    private mutating func replaceRows(_ oldRows: Range<Int>, with newRows: [Row], reusing reused: [Int?] = [],
                                      display: NSAttributedString? = nil, newSource: String, delta: Int,
                                      window: Range<Int>, raw: Int?, hazards baseHazards: [NSRange], literals baseLiterals: [NSRange],
                                      edit: (range: NSRange, length: Int)?, using rendering: Rendering) -> [StorageEdit]? {
        let count = document.rows.count
        let oldLength = (source as NSString).length
        var a = oldRows.lowerBound, b = oldRows.upperBound
        var replacements = newRows
        var reusedRows = reused.count == newRows.count && display != nil ? reused : Array(repeating: nil, count: newRows.count)
        guard count > 0, a <= b, b <= count, count - (b - a) + replacements.count > 0,
              map.stageCount == 2, map.editCount(inStage: 1) == count + 1 else { return nil }
        // Widen to whole stage-0 edits: one stripped across a row boundary
        // belongs to both rows.
        var joined = IndexSet()
        var indices: Range<Int>
        while true {
            let start = a < count ? document.rows[a].range.location : oldLength
            let end = b < count ? document.rows[b].range.location : oldLength
            indices = map.editIndices(inStage: 0, sourceOffsets: start..<end)
            if indices.lowerBound > 0,
               let before = map.edits(inStage: 0, indices: (indices.lowerBound - 1)..<indices.lowerBound).first,
               before.sourceOffset + before.sourceLength > start {
                guard a > 0 else { return nil }
                a -= 1
                replacements.insert(document.rows[a], at: 0)
                reusedRows.insert(nil, at: 0)
                joined.insert(a)
                continue
            }
            if !indices.isEmpty, let lastEdit = map.edits(inStage: 0, indices: (indices.upperBound - 1)..<indices.upperBound).first,
               lastEdit.sourceOffset + lastEdit.sourceLength > end {
                guard b < count else { return nil }
                joined.insert(a + replacements.count)
                replacements.append(document.rows[b].shifted(by: delta))
                reusedRows.append(nil)
                b += 1
                continue
            }
            break
        }
        let regionStart = a < count ? document.rows[a].range.location : oldLength
        let new = newSource as NSString
        let oldEdits = map.edits(inStage: 0, indices: indices)
        let rowStart = map.renderedPosition(fromSource: regionStart, inStage: 0)
        let k = replacements.count
        let gaps = map.edits(inStage: 1, indices: a..<(b + 1))

        // Rows the change only moved keep what they show.
        let kept = keptRows(reusedRows, in: oldRows, region: a..<b, edits: oldEdits, gaps: gaps,
                            renderedStart: rowStart, sourceStart: regionStart, raw: raw)
        // Visit replacements in source order so the kept ranges stay sorted.
        var keptRanges: [NSRange] = [], keptHazards: [NSRange] = [], keptLiterals: [NSRange] = []
        for (offset, row) in kept.enumerated() {
            guard let row else { continue }
            let old = document.rows[row.old].range, shift = replacements[offset].range.location - old.location
            keptRanges.append(replacements[offset].range)
            for hazard in Self.ranges(in: hazards, overlapping: old) {
                let piece = NSIntersectionRange(hazard, old)
                if piece.length > 0 { keptHazards.append(NSRange(location: piece.location + shift, length: piece.length)) }
            }
            for literal in Self.ranges(in: inlineLiterals, overlapping: old)
            where literal.location >= old.location && NSMaxRange(literal) <= NSMaxRange(old) {
                keptLiterals.append(NSRange(location: literal.location + shift, length: literal.length))
            }
        }
        let newHazards = keptRanges.isEmpty ? baseHazards
            : Self.merged(Self.subtracting(keptRanges, from: baseHazards) + keptHazards)
        let newLiterals = keptRanges.isEmpty ? baseLiterals
            : (Self.removing(overlapping: keptRanges, from: baseLiterals) + keptLiterals)
                .sorted { $0.location < $1.location }

        // Each new row's render, plain text or kept slice, and its stage-0
        // content span; the text between rows maps to itself.
        var newEdits: [PositionMap.EditSpan] = []
        var spans: [Range<Int>] = []
        var texts: [RowText] = []
        spans.reserveCapacity(k)
        texts.reserveCapacity(k)
        var plain = IndexSet(), pending = IndexSet(), fullRender = IndexSet()
        var sourceCursor = regionStart, renderedCursor = rowStart
        for (offset, row) in replacements.enumerated() {
            let index = a + offset
            renderedCursor += row.range.location - sourceCursor
            if let keep = kept[offset] {
                let shift = row.range.location - document.rows[keep.old].range.location
                for edit in oldEdits[keep.edits] { newEdits.append((edit.sourceOffset + shift, edit.sourceLength, edit.renderedLength)) }
                spans.append((renderedCursor + keep.span.lowerBound)..<(renderedCursor + keep.span.upperBound))
                texts.append(.kept(rows[keep.old].range))
                if plainRows.contains(keep.old) { plain.insert(index) }
                if pendingRows.contains(keep.old) { pending.insert(index) }
                if fullRenderRows.contains(keep.old) { fullRender.insert(index) }
                renderedCursor += keep.length
            } else {
                let tries = window.contains(index) || raw == index || joined.contains(index)
                if tries, rowAllowsSplice(row, in: new, hazards: newHazards),
                   let render = renderRow(row, in: new, raw: raw == index, literals: newLiterals, using: rendering) {
                    newEdits += render.edits
                    spans.append((renderedCursor + render.span.lowerBound)..<(renderedCursor + render.span.upperBound))
                    texts.append(.new(render.text))
                    renderedCursor += row.range.length + render.edits.reduce(0) { $0 + $1.renderedLength - $1.sourceLength }
                } else {
                    let content = renderedCursor + row.contentRange.location - row.range.location
                    spans.append(content..<(content + row.contentRange.length))
                    texts.append(.new(Self.plainRow(row, in: new, style: rendering.style)))
                    plain.insert(index)
                    if !tries { pending.insert(index) }
                    renderedCursor += row.range.length
                }
            }
            sourceCursor = NSMaxRange(row.range)
        }
        let stripped = { (edits: [PositionMap.EditSpan]) in edits.reduce(0) { $0 + $1.renderedLength - $1.sourceLength } }
        let renderedDelta = delta + stripped(newEdits) - stripped(oldEdits)

        // Stage 1: the gaps around the new rows, as `compact` builds them.
        let previousEnd = gaps[0].sourceOffset
        let next = gaps[gaps.count - 1].sourceOffset + gaps[gaps.count - 1].sourceLength + renderedDelta
        var end = previousEnd
        var newGaps: [PositionMap.EditSpan] = []
        newGaps.reserveCapacity(k + 1)
        for (offset, span) in spans.enumerated() {
            // Spans never clamp, and gaps between rows hold text.
            guard span.lowerBound >= end, a + offset == 0 || span.lowerBound > end else { return nil }
            newGaps.append(MacListsRenderer.gapEdit(from: end, to: span.lowerBound, beforeRow: a + offset))
            end = span.upperBound
        }
        guard next >= end, b == count || next > end || a + k == 0 else { return nil }
        newGaps.append(b == count ? MacListsRenderer.finalEdit(from: end, length: next)
                                  : MacListsRenderer.gapEdit(from: end, to: next, beforeRow: a + k))

        // The display: the new rows between the rows kept around them, rows
        // keeping their order left where they are.
        let displayStart = a > 0 ? NSMaxRange(rows[a - 1].range) : 0
        let displayEnd = b < count ? rows[b].range.location : displayLength
        var location = displayStart + (a > 0 ? 1 : 0)
        var listRows: [MacListsTextView.ListRow] = []
        listRows.reserveCapacity(k)
        for (offset, (row, text)) in zip(replacements, texts).enumerated() {
            let range = NSRange(location: location, length: text.length)
            if let keep = kept[offset] {
                let old = rows[keep.old]
                listRows.append(.init(range: range, label: old.label, isChecked: old.isChecked, marker: old.marker, headingLevel: old.headingLevel))
            } else {
                listRows.append(Self.listRow(row, source: new, range: range))
            }
            location += text.length + 1
        }
        let newLength = k == 0 ? (a > 0 && b < count ? 1 : 0)
            : texts.reduce(0) { $0 + $1.length } + (k - 1) + (a > 0 ? 1 : 0) + (b < count ? 1 : 0)
        let displayDelta = newLength - (displayEnd - displayStart)
        guard let storageEdits = Self.storageEdits(texts: texts, kept: kept.map { $0?.old }, display: display, oldRows: rows,
                                                   displayStart: displayStart, displayEnd: displayEnd,
                                                   separatorBefore: a > 0, separatorAfter: b < count, style: rendering.style)
        else { return nil }
        assert(storageEdits.reduce(0) { $0 + $1.replacement.length - $1.range.length } == displayDelta,
               "Lists storage edits change the display by what the rows do")

        map.splice(stage: 0, replacingEditsAt: indices, with: newEdits, shiftingLaterBy: delta)
        map.splice(stage: 1, replacingEditsAt: a..<(b + 1), with: newGaps, shiftingLaterBy: renderedDelta)
        document.replaceRows(a..<b, with: replacements, source: newSource, shiftingLaterBy: delta)
        source = newSource
        if rows.count == count && k == b - a {
            for (offset, row) in listRows.enumerated() { rows[a + offset] = row }
        } else {
            rows.replaceSubrange(a..<b, with: listRows)
        }
        if displayDelta != 0, a + k < rows.count {
            rows.withUnsafeMutableBufferPointer { buffer in
                for later in (a + k)..<buffer.count {
                    let row = buffer[later]
                    buffer[later] = .init(range: NSRange(location: row.range.location + displayDelta, length: row.range.length),
                                          label: row.label, isChecked: row.isChecked, marker: row.marker, headingLevel: row.headingLevel)
                }
            }
        }
        displayLength += displayDelta
        let shift = k - (b - a)
        func respliced(_ rows: IndexSet, adding added: IndexSet) -> IndexSet {
            var result = rows
            result.remove(integersIn: a..<b)
            result.shift(startingAt: b, by: shift)
            return result.union(added)
        }
        plainRows = respliced(plainRows, adding: plain)
        pendingRows = respliced(pendingRows, adding: pending)
        fullRenderRows = respliced(fullRenderRows, adding: fullRender)
        if let old = rawRow { rawRow = old >= b ? old + shift : (old < a ? old : nil) }
        if let raw, raw >= a, raw < a + k { rawRow = raw }
        hazards = newHazards
        inlineLiterals = newLiterals
        if let edit { updateLineStarts(replacing: edit.range, length: edit.length) }
        isProvisional = true

        // Self-check: each new row's composed range is where its text goes:
        // every row rendered or plain now, and the region's ends (kept rows
        // follow the same arithmetic and are checked by the consistency tests).
        for offset in 0..<k {
            guard kept[offset] == nil || offset == 0 || offset == k - 1 else { continue }
            let row = document.rows[a + offset]
            let start = map.renderedPosition(fromSource: row.contentRange.location)
            let end = map.renderedPosition(fromSource: NSMaxRange(row.contentRange))
            guard NSRange(location: start, length: max(0, end - start)) == rows[a + offset].range else {
                assertionFailure("Lists provisional splice disagrees with its map at row \(a + offset)")
                isAuthoritative = false
                return nil
            }
        }
        return storageEdits
    }

    /// For each new row a reparse found to be an old row of `region`, moved,
    /// what it keeps, or nil to render it again: never the raw row (old or
    /// new), and only a row whose stage-0 edits lie inside it and whose
    /// display is exactly its content's stripped span.
    private func keptRows(_ reused: [Int?], in oldRows: Range<Int>, region: Range<Int>, edits: [PositionMap.EditSpan],
                          gaps: [PositionMap.EditSpan], renderedStart: Int, sourceStart: Int, raw: Int?) -> [KeptRow?] {
        var kept = [KeptRow?](repeating: nil, count: reused.count)
        var wanted = [Int](repeating: -1, count: region.count)
        for (offset, old) in reused.enumerated() {
            guard let old, oldRows.contains(old), old != rawRow, raw != region.lowerBound + offset else { continue }
            wanted[old - region.lowerBound] = offset
        }
        guard wanted.contains(where: { $0 >= 0 }) else { return kept }
        // One pass over the region's edits finds each row's.
        var cursor = 0
        var delta = renderedStart - sourceStart
        for index in region {
            let row = document.rows[index]
            var clean = true
            while cursor < edits.count, edits[cursor].sourceOffset < row.range.location {
                let edit = edits[cursor]
                if edit.sourceOffset + edit.sourceLength > row.range.location { clean = false }
                delta += edit.renderedLength - edit.sourceLength
                cursor += 1
            }
            let start = row.range.location + delta
            let first = cursor, rowEnd = NSMaxRange(row.range)
            var previousEnd = row.range.location
            while cursor < edits.count, edits[cursor].sourceOffset <= rowEnd {
                let edit = edits[cursor]
                if edit.sourceOffset < previousEnd || edit.sourceOffset + edit.sourceLength > rowEnd { clean = false }
                previousEnd = max(previousEnd, edit.sourceOffset + edit.sourceLength)
                delta += edit.renderedLength - edit.sourceLength
                cursor += 1
            }
            let offset = wanted[index - region.lowerBound]
            guard offset >= 0, clean else { continue }
            let own = edits[first..<cursor]
            let spanStart = gaps[index - region.lowerBound].sourceOffset + gaps[index - region.lowerBound].sourceLength
            let spanEnd = gaps[index - region.lowerBound + 1].sourceOffset
            guard spanEnd >= spanStart, rows[index].range.length == spanEnd - spanStart,
                  Self.renderedPosition(row.contentRange.location, in: own, rowStart: row.range.location, renderedStart: start) == spanStart,
                  Self.renderedPosition(NSMaxRange(row.contentRange), in: own, rowStart: row.range.location, renderedStart: start) == spanEnd
            else { continue }
            let length = row.range.length + own.reduce(0) { $0 + $1.renderedLength - $1.sourceLength }
            guard spanStart >= start, spanEnd <= start + length else { continue }
            kept[offset] = KeptRow(old: index, edits: first..<cursor, span: (spanStart - start)..<(spanEnd - start), length: length)
        }
        return kept
    }

    /// `PositionMap.renderedPosition(fromSource:)` of `position` in a row whose
    /// stage-0 edits are `edits` (sorted, disjoint, inside the row) and which
    /// starts at `rowStart`, at `renderedStart` in the stripped text.
    private static func renderedPosition(_ position: Int, in edits: ArraySlice<PositionMap.EditSpan>, rowStart: Int, renderedStart: Int) -> Int {
        var delta = renderedStart - rowStart
        for edit in edits {
            if edit.sourceOffset > position { break }
            // Inside an edit's source (or at the start of one removing text): its rendered start.
            if edit.sourceOffset + edit.sourceLength > position { return edit.sourceOffset + delta }
            delta += edit.renderedLength - edit.sourceLength
        }
        return position + delta
    }

    /// The storage edits turning the display's `displayStart..<displayEnd`
    /// (rows of `oldRows`, between separators) into `texts` joined
    /// by separators, with one before them (`separatorBefore`) and after them
    /// (`separatorAfter`) when rows lie there. Kept rows whose old order
    /// ascends (the longest such run) stay where they are; every other piece
    /// is replaced, in order, front to back.
    private static func storageEdits(texts: [RowText], kept: [Int?], display: NSAttributedString?, oldRows: [MacListsTextView.ListRow],
                                     displayStart: Int, displayEnd: Int, separatorBefore: Bool, separatorAfter: Bool,
                                     style: MacListsRenderer.RowStyle) -> [StorageEdit]? {
        let k = texts.count
        let anchors = longestAscendingRun(kept)
        if display == nil, kept.contains(where: { $0 != nil }) { return nil }
        func text(_ piece: RowText) -> NSAttributedString {
            switch piece {
            case .new(let text): text
            case .kept(let range): display!.attributedSubstring(from: range)
            }
        }
        var edits: [StorageEdit] = []
        var applied = 0
        /// Replaces the display between two boundaries (a row on the left
        /// and right, or the region's ends, with or without a row beyond them)
        /// with new rows `rows` and the separators between them all.
        func replace(from oldStart: Int, to oldEnd: Int, rows: Range<Int>, rowBefore: Bool, rowAfter: Bool) {
            // Only the separator between two rows (or nothing), as before: nothing to change.
            if rows.isEmpty, oldEnd - oldStart == (rowBefore && rowAfter ? 1 : 0) { return }
            let replacement = NSMutableAttributedString()
            if rows.isEmpty {
                if rowBefore && rowAfter { replacement.append(style.separator) }
            } else {
                if rowBefore { replacement.append(style.separator) }
                for (number, offset) in rows.enumerated() {
                    if number > 0 { replacement.append(style.separator) }
                    replacement.append(text(texts[offset]))
                }
                if rowAfter { replacement.append(style.separator) }
            }
            edits.append(StorageEdit(range: NSRange(location: oldStart + applied, length: oldEnd - oldStart), replacement: replacement))
            applied += replacement.length - (oldEnd - oldStart)
        }
        var oldCursor = displayStart, newOffset = 0
        for (number, anchor) in anchors.enumerated() {
            let old = oldRows[kept[anchor]!].range
            replace(from: oldCursor, to: old.location, rows: newOffset..<anchor, rowBefore: number > 0 || separatorBefore, rowAfter: true)
            oldCursor = NSMaxRange(old)
            newOffset = anchor + 1
        }
        replace(from: oldCursor, to: displayEnd, rows: newOffset..<k, rowBefore: !anchors.isEmpty || separatorBefore, rowAfter: separatorAfter)
        return edits
    }

    /// The offsets of the longest run of non-nil `values` ascending strictly, in order.
    private static func longestAscendingRun(_ values: [Int?]) -> [Int] {
        // Patience sorting: tails[i] is the offset ending the best run of length i + 1.
        var tails: [Int] = [], previous = [Int](repeating: -1, count: values.count)
        for (offset, value) in values.enumerated() {
            guard let value else { continue }
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]]! < value { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[offset] = tails[low - 1] }
            if low == tails.count { tails.append(offset) } else { tails[low] = offset }
        }
        var run: [Int] = []
        var offset = tails.last ?? -1
        while offset >= 0 {
            run.append(offset)
            offset = previous[offset]
        }
        return run.reversed()
    }

    /// Sorted, disjoint `ranges` without the parts inside `removed` (sorted, disjoint).
    private static func subtracting(_ removed: [NSRange], from ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        var index = 0
        for range in ranges {
            var start = range.location
            let end = NSMaxRange(range)
            while index > 0, NSMaxRange(removed[index - 1]) > start { index -= 1 }
            while index < removed.count, NSMaxRange(removed[index]) <= start { index += 1 }
            var cursor = index
            while start < end, cursor < removed.count, removed[cursor].location < end {
                let cut = removed[cursor]
                if cut.location > start { result.append(NSRange(location: start, length: cut.location - start)) }
                start = max(start, NSMaxRange(cut))
                cursor += 1
            }
            if start < end { result.append(NSRange(location: start, length: end - start)) }
        }
        return result
    }

    /// `ranges` (sorted) without those overlapping any of `removed` (sorted, disjoint).
    private static func removing(overlapping removed: [NSRange], from ranges: [NSRange]) -> [NSRange] {
        ranges.filter { range in
            let candidates = Self.ranges(in: removed, overlapping: range)
            return !candidates.contains { NSIntersectionRange($0, range).length > 0 || (range.length == 0 && NSLocationInRange(range.location, $0)) }
        }
    }

    /// A plain row: its content's text, line breaks and tabs as spaces, in the row font.
    static func plainRow(_ row: Row, in source: NSString, style: MacListsRenderer.RowStyle) -> NSAttributedString {
        let text = NSMutableString()
        MacListsRenderer.appendPlainText(of: row.contentRange, in: source, to: text)
        return NSAttributedString(string: text as String, attributes: style.plainAttributes)
    }

    /// The rows that differ between two parses of a source before and after
    /// replacing `range` by `length` code units: the parses' common rows
    /// before the change, and after it once moved.
    private static func changedRows(from old: MarkdownListDocument, to new: MarkdownListDocument,
                                    replacing range: NSRange, length: Int) -> (old: Range<Int>, new: [Row]) {
        let delta = length - range.length
        let shorter = min(old.rows.count, new.rows.count)
        var prefix = 0
        while prefix < shorter, old.rows[prefix] == new.rows[prefix], NSMaxRange(old.rows[prefix].range) < range.location { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, old.rows[old.rows.count - 1 - suffix].range.location >= NSMaxRange(range),
              old.rows[old.rows.count - 1 - suffix].shifted(by: delta) == new.rows[new.rows.count - 1 - suffix] { suffix += 1 }
        return (prefix..<(old.rows.count - suffix), Array(new.rows[prefix..<(new.rows.count - suffix)]))
    }

    // MARK: Facts

    /// Learns the code spans, inline HTML, block literals and images of
    /// `rows` from one parse of the blocks around them: from the nearest row
    /// at or before the first that starts an unindented block after a blank
    /// line (so no enclosing list or quote changes how the rest parses) to the
    /// last row's end. Code spans change only inside `targets`, so a row
    /// rendered earlier keeps the facts it was rendered with; hazards only grow.
    private mutating func learnFacts(forRows rows: Range<Int>, replacingIn targets: IndexSet) {
        let ns = source as NSString
        var start = rows.lowerBound
        var steps = 0
        while start > 0, steps < 400, !Self.startsBlock(document.rows[start], after: document.rows[start - 1], in: ns) {
            start -= 1
            steps += 1
        }
        let windowStart = document.rows[start].range.location
        let window = NSRange(location: windowStart, length: NSMaxRange(document.rows[rows.upperBound - 1].range) - windowStart)
        let parsed = MarkdownImageParser.ParsedSource(ns.substring(with: window))
        let shifted = { (range: NSRange) in NSRange(location: range.location + windowStart, length: range.length) }
        let block = parsed.literalRanges(includeInline: false)
        let blockSet = Set(block)
        let inline = parsed.literalRanges(includeInline: true).filter { !blockSet.contains($0) }.map(shifted)
        var found = block.map(shifted)
        found += inline.filter { Self.containsLineBreak(ns, in: $0) }
        found += parsed.references(recognizesFrontmatter: false,
                                   recognizesObsidianEmbeds: recognizesObsidianEmbeds).map { shifted($0.sourceRange) }
        if !found.isEmpty { hazards = Self.merged(hazards + found.map { Self.lines(touching: $0, in: ns) }) }
        // A code span belongs to the row holding it whole; spans crossing rows stay out.
        let document = self.document
        func target(_ literal: NSRange) -> Bool {
            guard let index = document.row(atSourceLocation: literal.location), targets.contains(index) else { return false }
            let row = document.rows[index].range
            return literal.location >= row.location && NSMaxRange(literal) <= NSMaxRange(row)
        }
        inlineLiterals = (inlineLiterals.filter { !target($0) } + inline.filter(target)).sorted { $0.location < $1.location }
    }

    /// Whether `row` starts a block that parses the same alone: unindented,
    /// not code, after a blank line.
    private static func startsBlock(_ row: Row, after previous: Row, in source: NSString) -> Bool {
        guard row.kind != .code, row.range.length > 0 else { return false }
        let first = source.character(at: row.range.location)
        guard first != 0x20, first != 0x09 else { return false }
        var breaks = 0
        var index = NSMaxRange(previous.range)
        while index < row.range.location {
            let unit = source.character(at: index)
            if unit == 0x0A || (unit == 0x0D && (index + 1 >= source.length || source.character(at: index + 1) != 0x0A))
                || unit == 0x2028 || unit == 0x2029 || unit == 0x85 { breaks += 1 }
            index += 1
        }
        return breaks >= 2
    }

    /// Sorted, disjoint `ranges` after replacing `range` by `length` code
    /// units: those before it stay, those after it move, and those touching it
    /// are dropped or, `stretching`, stretched over its replacement.
    private static func ranges(_ ranges: [NSRange], replacing range: NSRange, length: Int, stretching: Bool) -> [NSRange] {
        let delta = length - range.length
        var result: [NSRange] = []
        result.reserveCapacity(ranges.count)
        var stretched = false
        for item in ranges {
            if NSMaxRange(item) < range.location {
                result.append(item)
            } else if item.location > NSMaxRange(range) {
                result.append(NSRange(location: item.location + delta, length: item.length))
            } else if stretching {
                let start = min(item.location, range.location)
                let end = max(NSMaxRange(item) + delta, range.location + length)
                result.append(NSRange(location: start, length: end - start))
                stretched = true
            }
        }
        return stretched ? merged(result) : result
    }

    /// The line index after the source's `range` became `length` code units
    /// (the source is already the new one).
    private mutating func updateLineStarts(replacing range: NSRange, length: Int) {
        let delta = length - range.length
        let ns = source as NSString
        // Starts after the edit's start, through the one after the code unit
        // that follows it (an LF there may now follow a CR, or stop to).
        let lower = lineStarts.lastIndex(atOrBefore: range.location) { $0 }.map { $0 + 1 } ?? 0
        let upper = lineStarts.lastIndex(atOrBefore: NSMaxRange(range) + 1) { $0 }.map { $0 + 1 } ?? 0
        var starts: [Int] = []
        let scanEnd = min(ns.length, range.location + length + 1)
        // Read in chunks: a change spanning many rows (a move) scans megabytes.
        var previous: unichar = range.location > 0 && range.location <= ns.length ? ns.character(at: range.location - 1) : 0
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: 4096) { buffer in
            var offset = range.location
            while offset < scanEnd {
                let count = min(4096, scanEnd - offset)
                ns.getCharacters(buffer.baseAddress!, range: NSRange(location: offset, length: count))
                for index in 0..<count {
                    let unit = buffer[index]
                    if unit == 0x0A && previous != 0x0D { starts.append(offset + index + 1) }
                    previous = unit
                }
                offset += count
            }
        }
        lineStarts.replaceSubrange(lower..<upper, with: starts)
        guard delta != 0 else { return }
        lineStarts.withUnsafeMutableBufferPointer { buffer in
            for later in (lower + starts.count)..<buffer.count { buffer[later] += delta }
        }
    }

    // MARK: Verification

    /// The first way `presentation` with its `display` is not a consistent
    /// Lists state for its source, or nil: list document and line index as a
    /// fresh parse finds them; each row's metadata, and its range through the
    /// map, between separators; plain rows' text, each position mapping to
    /// itself; and every other row's text as rendering it alone shows it.
    static func inconsistency(_ presentation: MacListsPresentation, _ display: NSAttributedString,
                              using rendering: Rendering) -> String? {
        let ns = presentation.source as NSString
        let fresh = MarkdownListDocument(presentation.source)
        if fresh.rows != presentation.document.rows {
            let first = zip(fresh.rows, presentation.document.rows).enumerated().first { $0.element.0 != $0.element.1 }?.offset
            return "document rows (\(presentation.document.rows.count) vs \(fresh.rows.count), first difference \(String(describing: first)))"
        }
        if !(presentation.document.source as NSString).isEqual(to: presentation.source) { return "document source" }
        if presentation.lineStarts != lineStarts(in: ns) { return "line starts" }
        if display.length != presentation.displayLength { return "display length \(display.length) vs \(presentation.displayLength)" }
        for list in [presentation.hazards, presentation.inlineLiterals] {
            for (earlier, later) in zip(list, list.dropFirst()) where later.location < NSMaxRange(earlier) { return "unsorted facts" }
        }
        guard !fresh.rows.isEmpty else { return nil }
        if !presentation.pendingRows.isSubset(of: presentation.plainRows) { return "pending rows not plain" }
        if !presentation.fullRenderRows.isDisjoint(with: presentation.plainRows) { return "full-render rows plain" }
        if presentation.rows.count != fresh.rows.count { return "row count" }
        if presentation.map.stageCount != 2 || presentation.map.editCount(inStage: 1) != fresh.rows.count + 1 { return "map stages" }
        if let raw = presentation.rawRow, !fresh.rows.indices.contains(raw) { return "raw row" }
        let text = display.string as NSString
        var previousEnd = -1
        for (index, row) in fresh.rows.enumerated() {
            let actual = presentation.rows[index]
            let expected = listRow(row, source: ns, map: presentation.map)
            if actual.range != expected.range || actual.label != expected.label || actual.isChecked != expected.isChecked
                || actual.marker != expected.marker || actual.headingLevel != expected.headingLevel {
                return "list row \(index): \(actual) vs \(expected)"
            }
            // A full render's own rows can overlap the separators around them
            // (a heading's trailing whitespace crossing lines, say), and keep
            // doing so; every row rendered since sits between separators.
            let fromFullRender = presentation.fullRenderRows.contains(index) || (index > 0 && presentation.fullRenderRows.contains(index - 1))
            if !fromFullRender, index == 0 ? actual.range.location != 0
                : actual.range.location != previousEnd + 1 || text.character(at: previousEnd) != 0x0A { return "separator before row \(index)" }
            previousEnd = NSMaxRange(actual.range)
            let shown = display.attributedSubstring(from: actual.range)
            if presentation.plainRows.contains(index) {
                if !shown.isEqual(to: plainRow(row, in: ns, style: rendering.style)) { return "plain row \(index) text" }
                for offset in 0...row.contentRange.length {
                    // At the end, the display position is also the start of what follows the row.
                    let source = row.contentRange.location + offset, rendered = actual.range.location + offset
                    if presentation.map.renderedPosition(fromSource: source) != rendered
                        || (offset < row.contentRange.length && presentation.map.sourcePosition(fromRendered: rendered) != source) {
                        return "plain row \(index) maps \(source) ↔ \(rendered) differently"
                    }
                }
            } else if presentation.fullRenderRows.contains(index) {
                // As the last full render showed it: its geometry is checked above.
            } else if let render = presentation.renderRow(row, in: ns, raw: presentation.rawRow == index, using: rendering) {
                if !shown.isEqual(to: render.text) { return "rendered row \(index) text \(shown.string.debugDescription) vs \(render.text.string.debugDescription)" }
            } else {
                return "rendered row \(index) no longer renders alone"
            }
        }
        if previousEnd != display.length, !presentation.fullRenderRows.contains(fresh.rows.count - 1) { return "display end" }
        return nil
    }
}
#endif
