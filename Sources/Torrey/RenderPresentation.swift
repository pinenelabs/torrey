//
//  RenderPresentation.swift
//  Torrey
//
//  Render-mode state that a keystroke or a caret move updates by rendering
//  one window of the source and splicing it in, instead of rendering the
//  whole document.
//

import TorreySyntax
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Render-specific failures stay local to the package. Shared syntax
/// checks keep their original reason for diagnostics.
nonisolated package enum RenderSpliceDecline: Error, Hashable {
    case syntax(MarkdownSpliceDecline)
    case notAuthoritative, rawBlock, windowRender, overlappingEdits, droppedToken
    case segmentBoundary, composedCharacter, fontFallback, provisional, selfCheck

    package var rawValue: String {
        if case .syntax(let reason) = self { return reason.rawValue }
        return String(describing: self)
    }
}

/// The position map and decorations of the text a Render view shows, kept
/// equal to a full `MarkdownRenderer.render` through edits and raw-block
/// moves that each render only the windows they change.
///
/// A full render builds it (`init(source:result:rawBlock:blockImages:renderer:stableLinkResolver:)`).
/// `edit` then renders the window around an edit (`MarkdownSegments`) alone,
/// with the window's swift-markdown facts from the fact-check reparse, checks
/// that the window's render is the full render's slice there, and
/// splices it: the map's stages, task items, code blocks, tables, images,
/// blockquote bars per level, splice facts and hazards, and the raw block.
/// `setRawBlock` does the same with no source change for a caret move. Each
/// returns the storage edits that turn a storage showing the old full render
/// into one showing the new one. When the edit or move could change anything
/// outside its windows, they throw why (`RenderSpliceDecline`) and leave the
/// state untouched; the caller then renders in full and builds a new one.
///
/// Exact splices exclude changes to fences, frontmatter, images and windows involved
/// in font fallback (`fontFallback`: the full render's font fix is not local).
nonisolated package struct RenderPresentation: Sendable {
    package typealias ImageRendering = MarkdownRenderer.ImageRendering

    /// A replacement in the Render view's text storage.
    package struct StorageEdit {
        /// The range to replace, in the storage as it is once the earlier
        /// edits of the same splice have been applied.
        package let range: NSRange
        /// The window's rendered text: checkbox attachments included, no
        /// photo attachments (windows hold no images).
        package let replacement: NSAttributedString
        /// The re-rendered window, in the new source.
        package let window: NSRange
        /// The window's images (ranges in `replacement`), which a provisional
        /// splice may show; the caller gives placeholders their photos.
        package var images: [MarkdownRenderer.RenderedImage] = []

        /// The storage's change in length.
        package var renderedDelta: Int { replacement.length - range.length }
    }

    /// What one `edit` or `setRawBlock` changed.
    package struct Splice {
        /// Storage edits to apply in order (none when nothing changed).
        package let storageEdits: [StorageEdit]
        /// The source's change in length.
        package let sourceDelta: Int
        /// The storage edit whose window holds the source edit, if any.
        package var editIndex: Int? = 0
        /// Copy text can change without moving either edge of its panel.
        package var editsCodeBlock = false
    }

    /// The source the state describes.
    package private(set) var source: String
    /// The full render's position map (stage 1 holds display breaks around
    /// photos when `blockImages`).
    package private(set) var map: PositionMap
    /// The rendered text's length.
    package private(set) var displayLength: Int
    /// `RenderResult.taskItems`, in location order.
    package private(set) var taskItems: [MarkdownRenderer.TaskItem]
    package private(set) var codeBlockPanels: [CodeBlockPanel]
    package var codeBlockRanges: [NSRange] { codeBlockPanels.map(\.range) }
    /// Blockquote bar ranges per nesting level (index 0 is level 1), each in
    /// location order. Trailing levels may be empty.
    package private(set) var barsByLevel: [[NSRange]]
    package private(set) var links: [MarkdownRenderer.RenderedLink]
    package private(set) var headingSourceStarts: [Int: Int]
    /// `RenderResult.tableLayouts`, in location order.
    package private(set) var tableLayouts: [MarkdownRenderer.TableLayout]
    /// `RenderResult.images` (every rendering, not only placeholders), in location order.
    package private(set) var images: [MarkdownRenderer.RenderedImage]
    /// The block shown as raw Markdown (source coordinates), if any.
    package private(set) var rawBlock: NSRange?
    /// `map.renderedPosition(fromSource: rawBlock.location)`, or 0 without a raw block.
    package private(set) var rawBlockRenderedStart: Int
    /// The swift-markdown facts and hazards of `source`, including segments
    /// where a rendered token lands outside its own segment's rendered span.
    package private(set) var facts: MarkdownSpliceFacts
    /// Whether splices may update this state. False when the full render
    /// fails a condition every window relies on (tokens paired by index,
    /// strips not overlapping, segment boundaries mapping to themselves, no
    /// attributes changing inside a composed character); every edit and move
    /// then declines with `.notAuthoritative`.
    package private(set) var isAuthoritative: Bool
    private let stableLinkResolver: Bool
    /// Whether the render composed display breaks around photos (`blockImages`).
    package let blockImages: Bool
    /// Rendered locations, in order, of the characters shown that the
    /// render's fonts lack (font fallback; see `fontFallback`).
    package private(set) var fallbackLocations: [Int]
    /// The fonts the state was built for and what they draw without fallback.
    private let fonts: Fonts
    private var wideMarkers: [Int: MarkdownRenderer.WideMarker]
    /// Lets edits add or remove line breaks and blank or unblank lines
    /// when enabled. Off by default.
    package var allowsLineStructureChanges = false
    /// Whether provisional splices (`spliceProvisionally`) changed this state:
    /// it describes its storage, but not as a full render would, until a
    /// full render replaces it. `edit` and `setRawBlock` then decline.
    package private(set) var isProvisional = false
    /// Rendered ranges provisional splices re-rendered (or showed plain), in
    /// location order, kept current by later splices.
    package private(set) var provisionalRanges: [NSRange] = []

    /// `RenderResult.blockquoteBars`: the bars flattened level-major, as the renderer emits them.
    package var blockquoteBars: [MarkdownRenderer.BlockquoteBar] {
        var bars: [MarkdownRenderer.BlockquoteBar] = []
        bars.reserveCapacity(barsByLevel.reduce(0) { $0 + $1.count })
        for (index, level) in barsByLevel.enumerated() {
            for range in level { bars.append(MarkdownRenderer.BlockquoteBar(range: range, nestingLevel: index + 1)) }
        }
        return bars
    }

    /// The images shown as photos (`.placeholder`), as the controller keeps them.
    package var placeholderImages: [MarkdownRenderer.RenderedImage] { images.filter { $0.rendering == .placeholder } }

    // MARK: - Full render

    /// The state of a full render: `result` is
    /// `renderer.render(source, editingBlockRange: rawBlock, blockImages: blockImages, imageRendering: ...)`.
    /// Costs one pass over the tokens and lines on top of the render.
    package init(source: String, result: MarkdownRenderer.RenderResult, rawBlock: NSRange?, blockImages: Bool,
                renderer: MarkdownRenderer, stableLinkResolver: Bool = false) {
        let ns = source as NSString
        let rendered = result.attributedString.string as NSString
        let whole = NSRange(location: 0, length: ns.length)
        self.source = source
        self.blockImages = blockImages
        self.stableLinkResolver = stableLinkResolver
        map = result.positionMap
        displayLength = result.attributedString.length
        taskItems = result.taskItems
        codeBlockPanels = result.codeBlockPanels
        var levels: [[NSRange]] = []
        for bar in result.blockquoteBars where bar.nestingLevel >= 1 {
            while levels.count < bar.nestingLevel { levels.append([]) }
            levels[bar.nestingLevel - 1].append(bar.range)
        }
        barsByLevel = levels
        links = result.links
        headingSourceStarts = result.headingSourceStarts
        tableLayouts = result.tableLayouts
        images = result.images
        self.rawBlock = rawBlock
        rawBlockRenderedStart = rawBlock.map { result.positionMap.renderedPosition(fromSource: $0.location) } ?? 0

        let tiles = Self.tiles(in: ns, range: whole)
        let map = result.positionMap
        // A wrapped table deliberately drops every token inside its one
        // placeholder. checkMap keeps these ranges out of splice windows.
        let wrapped = RangeSearchIndex(result.tableLayouts.filter(\.isWrapped).map(\.sourceRange))
        let paired = Self.pairsByIndex(result.sourceTokens, result.renderedTokens, wrapped: wrapped)
        isAuthoritative = result.syntax != nil && paired && (renderer.linkResolver == nil || stableLinkResolver)
            && !result.tableLayouts.contains(where: { !$0.isWrapped && !$0.isGrid && $0.requiredWidth != nil })
            && map.stageCount == (blockImages ? 2 : 1)
            && map.renderedPosition(fromSource: ns.length) == rendered.length
            && !Self.overlaps(map.edits(inStage: 0, indices: 0..<map.editCount(inStage: 0)))
            && Self.boundariesAgree(tiles, in: whole, source: ns, rendered: rendered, map: map)
            && !Self.splitsComposedCharacter(result.attributedString)
        var foreign = paired
            ? (Self.foreignTiles(tokens: result.sourceTokens, rendered: result.renderedTokens, tiles: tiles, offset: 0,
                                 map: map, strict: false) ?? [])
            : []
        // Numbering and links depend on distant definitions. Keep every
        // candidate (even an incomplete or escaped one) out of local renders.
        // A new candidate is caught in renderWindow before any state changes.
        if renderer.recognizesFootnotes {
            var start = 0
            while start < ns.length {
                let marker = ns.range(of: "[^", options: .literal, range: NSRange(location: start, length: ns.length - start))
                guard marker.location != NSNotFound else { break }
                foreign.append(marker)
                start = NSMaxRange(marker)
            }
        }
        if map.hiddenSourcePrefixLength > 0 {
            foreign.append(NSRange(location: 0, length: map.hiddenSourcePrefixLength))
        }
        let parsed = result.syntax ?? MarkdownImageParser.ParsedSource(source, literalRanges: [], blockLiteralRanges: [], references: [])
        facts = MarkdownSpliceFacts(source: source, tokens: result.sourceTokens, parsed: parsed, lineCrossings: result.lineCrossings,
                                    recognizesFrontmatter: renderer.recognizesFrontmatter, recognizesWikiLinks: renderer.recognizesWikiLinks,
                                    recognizesObsidianEmbeds: renderer.recognizesObsidianEmbeds, extraHazards: foreign)
        wideMarkers = result.wideMarkers
        fonts = Fonts(renderer)
        fallbackLocations = Self.fallbackLocations(in: rendered, drawing: fonts.covered)
    }

    /// Renders `source` in full with `rawBlock` raw, as Render mode shows it,
    /// and builds its state.
    package static func rendering(_ source: String, rawBlock: NSRange?, blockImages: Bool, renderer: MarkdownRenderer,
                                 stableLinkResolver: Bool = false,
                                 imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker })
        -> (presentation: RenderPresentation, result: MarkdownRenderer.RenderResult) {
        let result = renderer.render(source, editingBlockRange: rawBlock, blockImages: blockImages, imageRendering: imageRendering)
        return (RenderPresentation(source: source, result: result, rawBlock: rawBlock, blockImages: blockImages,
                                   renderer: renderer, stableLinkResolver: stableLinkResolver), result)
    }

    // MARK: - Edits

    /// Replaces `range` of the source with `replacement`; `newSource` is the
    /// source after the edit and `newRawBlock` the raw block after it
    /// (`MarkdownBlock.editingBlock` of the new caret, or nil when the active
    /// block shows no syntax). On success the state describes `newSource` with
    /// `newRawBlock` raw, and applying the returned storage edits in order to a
    /// storage showing the old full render makes it show the new one.
    ///
    /// `renderer` must carry the full render's settings (font family and size,
    /// line and header spacing, theme, heading sizes, paragraph flow,
    /// frontmatter, appearance); `imageRendering` is the full render's closure
    /// (windows hold no images, so it is not called).
    ///
    /// When the old or new raw block lies outside the edit's window, their
    /// windows are re-rendered too (the edit's window first, then the others,
    /// each storage edit in the coordinates the earlier ones leave).
    ///
    /// - Throws: Why the edit needs a full render; the state is unchanged then.
    package mutating func edit(_ range: NSRange, replacement: String, newSource: String, rawBlock newRawBlock: NSRange?,
                              renderer: MarkdownRenderer,
                              imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker })
        throws(RenderSpliceDecline) -> Splice {
        guard !isProvisional else { throw .provisional }
        guard isAuthoritative, fonts.match(renderer) else { throw .notAuthoritative }
        let old = source as NSString, new = newSource as NSString
        let inserted = replacement as NSString
        let delta = inserted.length - range.length
        guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= old.length, new.length == old.length + delta else {
            throw .syntax(.invalidEdit)
        }
        if let newRawBlock, newRawBlock.location < 0 || newRawBlock.length < 0 || NSMaxRange(newRawBlock) > new.length {
            throw .syntax(.invalidEdit)
        }
        guard let (oldWindow, newWindow) = MarkdownSegments.windows(old: old, new: new, replacing: range, with: inserted.length) else {
            throw .syntax(.windowTooLarge)
        }
        try checkTables(renderer, edit: range, delta: delta)
        if facts.hazardIntersects(oldWindow) {
            guard allowsLineStructureChanges, rawBlock == nil, newRawBlock == nil else { throw .syntax(.hazard) }
            return try editFenceWindow(oldWindow, range: range, replacement: inserted, newSource: newSource,
                                       renderer: renderer, imageRendering: imageRendering)
        }
        do {
            try MarkdownSpliceRules.check(.init(old: old, new: new, range: range, replacement: inserted, oldWindow: oldWindow,
                                                newWindow: newWindow, allowsLineStructureChanges: allowsLineStructureChanges),
                                          facts: facts)
        } catch { throw .syntax(error) }
        try Self.checkWindowText(newWindow, in: new)
        // Link reference definitions are global (see `HighlightPresentation.edit`).
        let markerDelta = MarkdownSpliceFacts.count("]:", in: new, range: newWindow) - MarkdownSpliceFacts.count("]:", in: old, range: oldWindow)
        if MarkdownSpliceFacts.count("]:", in: old, range: oldWindow) > 0 || markerDelta != 0
            || (facts.definitionMarkers > 0 && new.range(of: "![", options: .literal, range: newWindow).location != NSNotFound) {
            throw .syntax(.referenceDefinitions)
        }
        let windowLiterals: [NSRange]
        do {
            windowLiterals = try facts.checkedLiterals(oldWindow: oldWindow, newWindow: newWindow, in: new)
        } catch { throw .syntax(error) }

        // The raw blocks: inside the edit's window, or each in a window of its own.
        let editRaw: NSRange?
        var movedOldRaw: NSRange?  // the old raw block outside the edit's window, in the new source
        if let oldRaw = rawBlock {
            switch Self.placement(of: oldRaw, in: oldWindow) {
            case .inside: break
            case .outside: movedOldRaw = oldRaw.location >= NSMaxRange(oldWindow) ? NSRange(location: oldRaw.location + delta, length: oldRaw.length) : oldRaw
            case .straddling: throw .rawBlock
            }
        }
        if let newRawBlock {
            switch Self.placement(of: newRawBlock, in: newWindow) {
            case .inside: editRaw = newRawBlock
            case .outside: editRaw = nil
            case .straddling: throw .rawBlock
            }
        } else {
            editRaw = nil
        }
        var others: [(window: NSRange, raw: NSRange?)] = []
        if let movedOldRaw, movedOldRaw != newRawBlock {
            others.append((try Self.window(of: movedOldRaw, in: new), nil))
        }
        if let newRawBlock, editRaw == nil, newRawBlock != movedOldRaw {
            others.append((try Self.window(of: newRawBlock, in: new), newRawBlock))
        }
        others = try Self.merged(others, rawBlock: newRawBlock, in: new)
        for other in others {
            if NSIntersectionRange(other.window, newWindow).length > 0
                || (other.window.length == 0 && NSLocationInRange(other.window.location, newWindow)) { throw .rawBlock }
            if let movedOldRaw, Self.placement(of: movedOldRaw, in: other.window) == .straddling { throw .rawBlock }
        }

        // Check and render every window before changing anything. (No copy
        // of `map` is kept: the commit below changes it in place.)
        try checkMap(at: oldWindow)
        var renders = [try renderWindow(newWindow, in: new, raw: editRaw, literals: windowLiterals, renderer: renderer,
                                        imageRendering: imageRendering)]
        for other in others {
            // Outside the edit's window the text is the old one, moved by the edit.
            let oldLocation = other.window.location >= NSMaxRange(newWindow) ? other.window.location - delta : other.window.location
            let oldOther = NSRange(location: oldLocation, length: other.window.length)
            guard !facts.hazardIntersects(oldOther) else { throw .syntax(.hazard) }
            try checkMap(at: oldOther)
            try Self.checkWindowText(other.window, in: new)
            let literals = facts.inlineLiterals(in: oldOther).map { NSRange(location: $0.location + other.window.location, length: $0.length) }
            renders.append(try renderWindow(other.window, in: new, raw: other.raw, literals: literals, renderer: renderer,
                                            imageRendering: imageRendering))
        }

        try checkSharedLayout(at: oldWindow, render: renders[0])
        for render in renders.dropFirst() {
            let oldLocation = render.window.location >= NSMaxRange(newWindow) ? render.window.location - delta : render.window.location
            try checkSharedLayout(at: NSRange(location: oldLocation, length: render.window.length), render: render)
        }

        // Commit: the edit's window, then the others in the new source.
        var edits: [StorageEdit] = []
        edits.append(try commit(renders[0], oldWindow: oldWindow, newSource: newSource, markerDelta: markerDelta))
        for render in renders.dropFirst() {
            edits.append(try commit(render, oldWindow: render.window, newSource: newSource, markerDelta: 0))
        }
        finish(rawBlock: newRawBlock)
        return Splice(storageEdits: edits, sourceDelta: delta)
    }

    /// Re-parse a whole closed fence (including blank code lines) and any
    /// plain text immediately below it. Leaving a block with Return starts
    /// that text without a blank separator. Require unchanged delimiters,
    /// one matching code token, parser literal and panel, and no other hazard.
    private mutating func editFenceWindow(_ window: NSRange, range: NSRange, replacement: NSString, newSource: String,
                                          renderer: MarkdownRenderer, imageRendering: (MarkdownImageReference) -> ImageRendering)
        throws(RenderSpliceDecline) -> Splice {
        let old = source as NSString, new = newSource as NSString
        let delta = replacement.length - range.length
        let index = MarkdownSpliceFacts.count(of: facts.blockLiterals) { $0.location <= range.location }
        guard index > 0 else { throw .syntax(.hazard) }
        let span = facts.blockLiterals[index - 1]
        guard span.length <= MarkdownSegments.maximumWindowLength,
              let block = FencedCodeBlock(token: old.substring(with: span) as NSString),
              let close = block.closingLine, range.location >= span.location + block.content.location,
              span.location == 0 || MarkdownSegments.hasBlankLine(before: span.location, in: old) else { throw .syntax(.hazard) }

        let lines = old.lineRange(for: span)
        let inside = NSMaxRange(range) < span.location + close.location
        let below = range.location >= NSMaxRange(lines) && NSMaxRange(lines) > NSMaxRange(span)
        guard inside || below else { throw .syntax(.hazard) }
        let end = max(NSMaxRange(lines), NSMaxRange(window))
        let hazard = MarkdownSpliceFacts.count(of: facts.hazards) { $0.location < lines.location }
        let panelRange = map.renderedRange(fromSource: span)
        guard hazard < facts.hazards.count, facts.hazards[hazard] == lines,
              hazard + 1 == facts.hazards.count || facts.hazards[hazard + 1].location >= end,
              end == old.length || MarkdownSegments.isBlank(MarkdownSegments.line(containing: end, in: old), in: old),
              codeBlockPanels.contains(where: { $0.range == panelRange }) else { throw .syntax(.hazard) }
        let start = span.location == 0 ? 0 : MarkdownSegments.line(containing: span.location - 1, in: old).start
        let before = NSRange(location: start, length: end - start)
        let after = NSRange(location: start, length: before.length + delta)
        guard max(before.length, after.length) <= MarkdownSegments.maximumWindowLength else { throw .syntax(.windowTooLarge) }
        if end > NSMaxRange(lines) {
            // Do not remove any syntax or reference definitions in the
            // following text. A non-prose suffix needs the general path.
            let tail = NSRange(location: NSMaxRange(lines), length: end - NSMaxRange(lines))
            guard old.rangeOfCharacter(from: Self.nonProse, options: [], range: tail).location == NSNotFound else {
                throw .syntax(.hazard)
            }
        }
        let fenceDelta = inside ? delta : 0
        let shifted = NSRange(location: span.location, length: span.length + fenceDelta)
        guard let next = FencedCodeBlock(token: new.substring(with: shifted) as NSString),
              next.openingLine == block.openingLine, next.closingLine?.location == close.location + fenceDelta,
              MarkdownSpliceFacts.count("]:", in: old, range: before) == 0,
              MarkdownSpliceFacts.count("]:", in: new, range: after) == 0 else { throw .syntax(.hazard) }
        do {
            try MarkdownSpliceRules.check(.init(old: old, new: new, range: range, replacement: replacement,
                                                oldWindow: before, newWindow: after, allowsLineStructureChanges: true), facts: facts)
        } catch { throw .syntax(error) }
        try checkMap(at: before)
        try Self.checkWindowText(after, in: new)
        let render = try renderWindow(after, in: new, raw: nil, literals: [], renderer: renderer,
                                      imageRendering: imageRendering, fence: shifted)
        try checkSharedLayout(at: before, render: render)
        let edit = try commit(render, oldWindow: before, newSource: newSource, markerDelta: 0)
        return Splice(storageEdits: [edit], sourceDelta: delta, editsCodeBlock: inside)
    }

    private static let nonProse = CharacterSet.alphanumerics.union(.whitespacesAndNewlines)
        .union(CharacterSet(charactersIn: ",.?!'")).inverted

    /// Shows `newRawBlock` raw (nil: no block), re-rendering the old and new
    /// raw blocks' windows (one render when they share one). The source does
    /// not change.
    ///
    /// - Throws: Why the move needs a full render; the state is unchanged then.
    package mutating func setRawBlock(_ newRawBlock: NSRange?, renderer: MarkdownRenderer,
                                     imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker })
        throws(RenderSpliceDecline) -> Splice {
        guard !isProvisional else { throw .provisional }
        guard isAuthoritative, fonts.match(renderer) else { throw .notAuthoritative }
        try checkTables(renderer)
        guard newRawBlock != rawBlock else { return Splice(storageEdits: [], sourceDelta: 0) }
        let ns = source as NSString
        if let newRawBlock, newRawBlock.location < 0 || newRawBlock.length < 0 || NSMaxRange(newRawBlock) > ns.length {
            throw .syntax(.invalidEdit)
        }
        var windows: [(window: NSRange, raw: NSRange?)] = []
        if let rawBlock { windows.append((try Self.window(of: rawBlock, in: ns), nil)) }
        if let newRawBlock { windows.append((try Self.window(of: newRawBlock, in: ns), newRawBlock)) }
        windows = try Self.merged(windows, rawBlock: newRawBlock, in: ns)
        if let rawBlock {
            for window in windows where Self.placement(of: rawBlock, in: window.window) == .straddling { throw .rawBlock }
        }
        var renders: [WindowRender] = []
        for window in windows {
            guard !facts.hazardIntersects(window.window) else { throw .syntax(.hazard) }
            try checkMap(at: window.window)
            try Self.checkWindowText(window.window, in: ns)
            let literals = facts.inlineLiterals(in: window.window).map { NSRange(location: $0.location + window.window.location, length: $0.length) }
            renders.append(try renderWindow(window.window, in: ns, raw: window.raw, literals: literals, renderer: renderer,
                                            imageRendering: imageRendering))
        }
        for render in renders { try checkSharedLayout(at: render.window, render: render) }
        var edits: [StorageEdit] = []
        for render in renders {
            edits.append(try commit(render, oldWindow: render.window, newSource: source, markerDelta: 0))
        }
        finish(rawBlock: newRawBlock)
        return Splice(storageEdits: edits, sourceDelta: 0)
    }

    // MARK: - Window renders

    /// One window rendered alone and checked to be the full render's slice there.
    private struct WindowRender {
        /// The window, in the new source.
        let window: NSRange
        let text: NSAttributedString
        let wideMarkers: [Int: MarkdownRenderer.WideMarker]
        /// Stage-0 edits, in the new source.
        let edits: [PositionMap.EditSpan]
        /// Task items: checkbox ranges in the window's rendered text, original ranges in the new source.
        let taskItems: [MarkdownRenderer.TaskItem]
        let barsByLevel: [[NSRange]]
        let links: [MarkdownRenderer.RenderedLink]
        let headings: [Int: Int]
        let tableLayouts: [MarkdownRenderer.TableLayout]
        /// Inline literals, in the new source.
        let literals: [NSRange]
        let blocks: [NSRange]
        let panels: [CodeBlockPanel]
        /// Hazards as a full build finds them in the window (whole lines, in the new source).
        let hazards: [NSRange]
    }

    /// Renders `window` of `new` alone, with `raw` (new-source coordinates,
    /// inside the window) raw and `literals` (new-source coordinates, the
    /// window's exact inline literals), and checks it.
    private func renderWindow(_ window: NSRange, in new: NSString, raw: NSRange?, literals: [NSRange], renderer: MarkdownRenderer,
                              imageRendering: (MarkdownImageReference) -> ImageRendering,
                              fence: NSRange? = nil) throws(RenderSpliceDecline) -> WindowRender {
        if renderer.recognizesFootnotes, new.range(of: "[^", options: .literal, range: window).location != NSNotFound {
            throw .syntax(.hazardToken)
        }
        // An indented paragraph after a blank line can belong to an earlier
        // list. Parsed alone it can become code, losing CommonMark's link
        // spans and truncating destinations containing nested parentheses.
        if window.location > 0, new.range(of: "](", options: .literal, range: window).location != NSNotFound {
            var start = window.location
            while start < NSMaxRange(window) {
                let line = MarkdownSegments.line(containing: start, in: new)
                if !MarkdownSegments.isBlank(line, in: new) {
                    if MarkdownSegments.isSpace(new.character(at: start)) { throw .syntax(.linkStructure) }
                    break
                }
                start = line.end
            }
        }
        let text = new.substring(with: window)
        let local = text as NSString
        let shift = window.location
        let parsed = fence == nil
            ? MarkdownImageParser.ParsedSource(text, literalRanges: literals.map { NSRange(location: $0.location - shift, length: $0.length) },
                                               blockLiteralRanges: [], references: [])
            : MarkdownImageParser.ParsedSource(text)
        let out = renderer.render(text, editingBlockRange: raw.map { NSRange(location: $0.location - shift, length: $0.length) },
                                  blockImages: blockImages, parsed: parsed, listWidths: wideMarkers.mapValues(\.width),
                                  imageRendering: imageRendering)
        // Wrapped cell offsets and expanded table selections are document-relative.
        guard !out.tableLayouts.contains(where: { $0.isWrapped || (!$0.isGrid && $0.requiredWidth != nil) }) else {
            throw .windowRender
        }
        let rendered = out.attributedString.string as NSString
        let windowMap = out.positionMap

        // The map: one stage of strips inside the window (and no display
        // breaks), ending where the text ends.
        guard windowMap.stageCount == (blockImages ? 2 : 1), !blockImages || windowMap.editCount(inStage: 1) == 0 else { throw .windowRender }
        let edits = windowMap.edits(inStage: 0, indices: 0..<windowMap.editCount(inStage: 0))
        guard edits.allSatisfy({ $0.sourceOffset >= 0 && $0.sourceOffset < local.length && $0.sourceOffset + $0.sourceLength <= local.length }),
              windowMap.renderedPosition(fromSource: local.length) == rendered.length else { throw .windowRender }
        guard !Self.overlaps(edits) else { throw .overlappingEdits }

        // Tokens: nothing reaching past the window, no hazard kinds.
        do {
            try HighlightPresentation.checkWindowEnd(out.sourceTokens, out.lineCrossings, in: local, atSourceEnd: NSMaxRange(window) == new.length)
        } catch { throw .syntax(error) }
        if let fence {
            let localFence = NSRange(location: fence.location - shift, length: fence.length)
            guard out.sourceTokens.count == 1, out.sourceTokens.codeBlockRanges == [localFence],
                  out.codeBlockPanels.count == 1, parsed.literalRanges() == [localFence],
                  parsed.literalRanges(includeInline: false) == [localFence] else { throw .syntax(.hazardToken) }
        } else if out.sourceTokens.contains(where: { [.codeBlock, .frontmatter, .image].contains($0.kind) }) {
            throw .syntax(.hazardToken)
        }
        // Pairing by index, and no token stripping moved off the window: a
        // token dropped here although its source maps to rendered text may
        // land outside the window in the document.
        guard out.renderedTokens.count == out.sourceTokens.count, Self.pairsByIndex(out.sourceTokens, out.renderedTokens) else {
            throw .droppedToken
        }
        for (token, rendered) in zip(out.sourceTokens, out.renderedTokens) where rendered == nil {
            if windowMap.renderedRange(fromSource: token.range).length > 0 { throw .droppedToken }
        }

        // Segment boundaries map to themselves; tokens stay in the window's tiles.
        let localTiles = Self.tiles(in: local, range: NSRange(location: 0, length: local.length))
        guard Self.boundariesAgree(localTiles, in: NSRange(location: 0, length: local.length), source: local, rendered: rendered,
                                   map: windowMap, includingEdges: window.location > 0) else { throw .segmentBoundary }
        guard let foreign = Self.foreignTiles(tokens: out.sourceTokens, rendered: out.renderedTokens, tiles: localTiles, offset: 0,
                                              map: windowMap, strict: true) else { throw .droppedToken }
        guard !Self.splitsComposedCharacter(out.attributedString) else { throw .composedCharacter }
        guard Self.fallbackLocations(in: rendered, drawing: fonts.covered).isEmpty else { throw .fontFallback }

        // The window's decorations and hazards, as the full render's.
        let tasks = out.taskItems.map {
            MarkdownRenderer.TaskItem(checkboxRange: $0.checkboxRange,
                                      originalRange: NSRange(location: $0.originalRange.location + shift, length: $0.originalRange.length),
                                      isChecked: $0.isChecked)
        }
        var levels: [[NSRange]] = []
        for bar in out.blockquoteBars where bar.nestingLevel >= 1 {
            while levels.count < bar.nestingLevel { levels.append([]) }
            levels[bar.nestingLevel - 1].append(bar.range)
        }
        let placed = out.sourceTokens.map { Token(range: NSRange(location: $0.range.location + shift, length: $0.range.length),
                                                  kind: $0.kind, prefixLength: $0.prefixLength, nestingLevel: $0.nestingLevel) }
        let crossings = (out.lineCrossings + foreign).map { NSRange(location: $0.location + shift, length: $0.length) }
        let hazards = MarkdownSpliceFacts.hazards(tokens: placed, lineCrossings: crossings, literals: [], references: [], in: new)
        return WindowRender(window: window, text: out.attributedString, wideMarkers: out.wideMarkers,
                            edits: edits.map { (sourceOffset: $0.sourceOffset + shift, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) },
                            taskItems: tasks, barsByLevel: levels, links: out.links, headings: out.headingSourceStarts, tableLayouts: out.tableLayouts,
                            literals: literals, blocks: fence.map { [$0] } ?? [], panels: out.codeBlockPanels, hazards: hazards)
    }

    /// Width and selection belong to the new document. A wrapped grid
    /// outside the window can move intact unless it now needs to expand.
    private func checkTables(_ renderer: MarkdownRenderer, edit: NSRange? = nil, delta: Int = 0) throws(RenderSpliceDecline) {
        for table in tableLayouts {
            guard !table.changesLayout(atAvailableWidth: renderer.availableTableWidth) else { throw .windowRender }
            guard table.isWrapped else { continue }
            var range = table.sourceRange
            if let edit, NSMaxRange(edit) <= range.location { range.location += delta }
            if renderer.expandedTableRanges.contains(where: { MarkdownRenderer.expandedRange($0, reachesTable: range) }) {
                throw .windowRender
            }
        }
    }

    /// Whether the stored map can take a window splice at `window` (current
    /// source coordinates): no strip crosses its edges, and no display break
    /// lies inside it.
    private func checkMap(at window: NSRange) throws(RenderSpliceDecline) {
        if tableLayouts.contains(where: { $0.isWrapped && NSIntersectionRange(window, $0.sourceRange).length > 0 }) {
            throw .windowRender
        }
        let indices = map.editIndices(inStage: 0, sourceOffsets: window.location..<NSMaxRange(window))
        if indices.lowerBound > 0,
           let before = map.edits(inStage: 0, indices: (indices.lowerBound - 1)..<indices.lowerBound).first,
           before.sourceOffset + before.sourceLength > window.location { throw .windowRender }
        for edit in map.edits(inStage: 0, indices: indices) where edit.sourceOffset + edit.sourceLength > NSMaxRange(window) {
            throw .windowRender
        }
        if map.stageCount == 2 {
            let start = map.renderedPosition(fromSource: window.location, inStage: 0)
            let end = map.renderedPosition(fromSource: NSMaxRange(window), inStage: 0)
            guard map.editIndices(inStage: 1, sourceOffsets: start..<end).isEmpty else { throw .windowRender }
        }
    }

    /// Checks the window's text in the new source: paragraph edges (header
    /// spacing and paragraph-uniform fixing see the same paragraphs), no
    /// variation selectors (font fallback), no frontmatter delimiter first.
    private static func checkWindowText(_ window: NSRange, in source: NSString) throws(RenderSpliceDecline) {
        do {
            try HighlightPresentation.checkParagraphEdges(of: window, in: source)
        } catch { throw .syntax(error) }
        var index = window.location
        while index < NSMaxRange(window) {
            let unit = source.character(at: index)
            if unit == 0xFE0E { throw .syntax(.variationSelector) }
            index += 1
        }
        if window.location == 0, MarkdownSpliceFacts.opensWithDelimiter(source) { throw .syntax(.frontmatter) }
    }

    // MARK: - Font fallback

    /// The full render fixes fonts over its whole text in one pass, and the
    /// face it picks for a character the styled font lacks depends on earlier
    /// such characters: it can reuse the face (and size) it picked for one
    /// before, say an emoji in a code span or in bold sizing a later emoji in
    /// a heading. A window that shows no such character takes no part, so it
    /// renders alike alone and in the document. Checkboxes fall back too,
    /// before they become attachments: unseen, but they may still shape
    /// later choices.
    ///
    /// Declines when the stored rendering of `window` (current coordinates)
    /// shows a character the fonts lack, or when its old or new rendering has
    /// checkboxes and such a character shows after it. (`render`'s own
    /// characters were checked as it was rendered.)
    private func checkSharedLayout(at window: NSRange, render: WindowRender) throws(RenderSpliceDecline) {
        let start = map.renderedPosition(fromSource: window.location)
        let end = start + map.renderedPosition(fromSource: NSMaxRange(window), inStage: 0)
            - map.renderedPosition(fromSource: window.location, inStage: 0)
        // A wider marker, or losing the marker that established the shared
        // width, may reindent list items anywhere in the document.
        for (level, marker) in render.wideMarkers where marker.width > (wideMarkers[level]?.width ?? 0) {
            throw .windowRender
        }
        for (level, marker) in wideMarkers where start <= marker.location && marker.location < end {
            guard render.wideMarkers[level]?.width == marker.width else { throw .windowRender }
        }
        guard !fallbackLocations.isEmpty else { return }
        let first = MarkdownSpliceFacts.count(of: fallbackLocations) { $0 < start }
        let after = MarkdownSpliceFacts.count(of: fallbackLocations) { $0 < end }
        guard first == after else { throw .fontFallback }
        guard after < fallbackLocations.count, !fonts.drawsCheckboxes else { return }
        let hadTasks = MarkdownSpliceFacts.count(of: taskItems) { $0.originalRange.location < window.location }
            < MarkdownSpliceFacts.count(of: taskItems) { $0.originalRange.location < NSMaxRange(window) }
        if hadTasks || !render.taskItems.isEmpty { throw .fontFallback }
    }

    /// The fonts a render styles with (body regular, bold and italic, and
    /// code), and the characters all of them draw.
    private struct Fonts: Sendable {
        let family: FontFamily
        let codeFamily: FontFamily
        let size: CGFloat
        let covered: CharacterSet
        /// Whether the fonts draw the checkbox characters themselves.
        let drawsCheckboxes: Bool

        init(_ renderer: MarkdownRenderer) {
            family = renderer.fontFamily
            codeFamily = renderer.effectiveCodeFontFamily
            size = renderer.baseFontSize
            func characters(_ font: PlatformFont) -> CharacterSet { CTFontCopyCharacterSet(font as CTFont) as CharacterSet }
            let body = monoFont(ofSize: size, family: family)
            var covered = characters(body)
            covered.formIntersection(characters(monoFont(ofSize: size, weight: .bold, family: family)))
            covered.formIntersection(characters(platformFont(from: body, withTraits: .traitItalic, size: size)))
            if codeFamily != family {
                covered.formIntersection(characters(monoFont(ofSize: size * HighlightStyler.codeFontScale, family: codeFamily)))
            }
            self.covered = covered
            drawsCheckboxes = ["\u{2610}", "\u{2611}"].allSatisfy { covered.contains($0) }
        }

        func match(_ renderer: MarkdownRenderer) -> Bool { renderer.fontFamily == family && renderer.effectiveCodeFontFamily == codeFamily && renderer.baseFontSize == size }
    }

    private static let nonASCII = CharacterSet(charactersIn: Unicode.Scalar(0x80)!...Unicode.Scalar(0x10FFFF)!)

    /// Locations in `text` of characters `covered` lacks, besides line
    /// breaks, the checkbox attachment's characters, joiners and variation
    /// selectors (which take their neighbour's face).
    static func fallbackLocations(in text: NSString, drawing covered: CharacterSet) -> [Int] {
        var locations: [Int] = []
        var location = 0
        while location < text.length {
            let found = text.rangeOfCharacter(from: nonASCII, options: .literal,
                                              range: NSRange(location: location, length: text.length - location))
            guard found.location != NSNotFound else { break }
            let unit = text.character(at: found.location)
            var value = UInt32(unit)
            var next = found.location + 1
            if UTF16.isLeadSurrogate(unit), next < text.length, UTF16.isTrailSurrogate(text.character(at: next)) {
                value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(text.character(at: next)) - 0xDC00)
                next += 1
            }
            switch value {
            case 0x85, 0x2028, 0x2029, 0xFFFC, 0x200B, 0x200C, 0x200D, 0xFE00...0xFE0F: break
            default:
                if let scalar = Unicode.Scalar(value), !covered.contains(scalar) { locations.append(found.location) }
            }
            location = next
        }
        return locations
    }

    // MARK: - Commit

    /// Splices `render` (the new rendering of `oldWindow`, now `render.window`
    /// in `newSource`) into every field. The checks have passed; only the
    /// self-check can still fail.
    private mutating func commit(_ render: WindowRender, oldWindow: NSRange, newSource: String,
                                 markerDelta: Int) throws(RenderSpliceDecline) -> StorageEdit {
        let newWindow = render.window
        let delta = newWindow.length - oldWindow.length
        let start0 = map.renderedPosition(fromSource: oldWindow.location, inStage: 0)
        let end0 = map.renderedPosition(fromSource: NSMaxRange(oldWindow), inStage: 0)
        let renderedStart = map.renderedPosition(fromSource: oldWindow.location)
        let oldLength = end0 - start0
        let renderedDelta = render.text.length - oldLength
        let oldEnd = renderedStart + oldLength

        // Map: the window's strips; later strips move with the source, later display breaks with the text.
        let indices = map.editIndices(inStage: 0, sourceOffsets: oldWindow.location..<NSMaxRange(oldWindow))
        if map.stageCount == 2 {
            let breaks = map.editIndices(inStage: 1, sourceOffsets: start0..<end0)
            map.splice(stage: 1, replacingEditsAt: breaks, with: [], shiftingLaterBy: renderedDelta)
        }
        map.splice(stage: 0, replacingEditsAt: indices, with: render.edits, shiftingLaterBy: delta)

        // Task items, by source location.
        Self.splice(&taskItems, from: oldWindow.location, to: NSMaxRange(oldWindow), with: render.taskItems.map {
            MarkdownRenderer.TaskItem(checkboxRange: NSRange(location: $0.checkboxRange.location + renderedStart, length: $0.checkboxRange.length),
                                      originalRange: $0.originalRange, isChecked: $0.isChecked)
        }, shifts: delta != 0 || renderedDelta != 0, location: \.originalRange.location) {
            MarkdownRenderer.TaskItem(checkboxRange: NSRange(location: $0.checkboxRange.location + renderedDelta, length: $0.checkboxRange.length),
                                      originalRange: NSRange(location: $0.originalRange.location + delta, length: $0.originalRange.length),
                                      isChecked: $0.isChecked)
        }
        for (level, marker) in wideMarkers where marker.location >= renderedStart {
            let location: Int
            if marker.location < oldEnd {
                guard let replacement = render.wideMarkers[level] else { throw .selfCheck }
                location = renderedStart + replacement.location
            } else {
                location = marker.location + renderedDelta
            }
            wideMarkers[level] = .init(location: location, width: marker.width)
        }
        // Rendered decorations, by rendered location.
        spliceCodePanels(render.panels, from: renderedStart, to: oldEnd, delta: renderedDelta)
        spliceNavigation(render.links, headings: render.headings, replacing: oldWindow, at: renderedStart,
                         sourceDelta: delta, displayDelta: renderedDelta)
        Self.splice(&tableLayouts, from: renderedStart, to: oldEnd,
                    with: render.tableLayouts.map { Self.moved($0, by: renderedStart, source: oldWindow.location) },
                    shifts: delta != 0 || renderedDelta != 0, location: \.fullRange.location) { Self.moved($0, by: renderedDelta, source: delta) }
        Self.splice(&images, from: renderedStart, to: oldEnd, with: [], shifts: delta != 0 || renderedDelta != 0, location: \.range.location) {
            MarkdownRenderer.RenderedImage(reference: $0.reference.shifted(by: delta),
                                           range: NSRange(location: $0.range.location + renderedDelta, length: $0.range.length),
                                           rendering: $0.rendering)
        }
        while barsByLevel.count < render.barsByLevel.count { barsByLevel.append([]) }
        for level in barsByLevel.indices {
            let replacement = level < render.barsByLevel.count
                ? render.barsByLevel[level].map { NSRange(location: $0.location + renderedStart, length: $0.length) } : []
            Self.splice(&barsByLevel[level], from: renderedStart, to: oldEnd, with: replacement, shifts: renderedDelta != 0, location: \.location) {
                NSRange(location: $0.location + renderedDelta, length: $0.length)
            }
        }
        while let last = barsByLevel.last, last.isEmpty { barsByLevel.removeLast() }
        Self.splice(&fallbackLocations, from: renderedStart, to: oldEnd, with: [], shifts: renderedDelta != 0, location: { $0 }) {
            $0 + renderedDelta
        }

        facts.splice(oldWindow: oldWindow, newWindow: newWindow, windowLiterals: render.literals, windowHazards: render.hazards,
                     definitionMarkerDelta: markerDelta, windowBlocks: render.blocks)
        source = newSource
        displayLength += renderedDelta

        // Self-check, O(log n): the window's text ends where its map says.
        guard map.renderedPosition(fromSource: NSMaxRange(newWindow)) == renderedStart + render.text.length,
              map.renderedPosition(fromSource: (newSource as NSString).length) == displayLength else {
            assertionFailure("Render window splice disagrees with its map at \(newWindow)")
            isAuthoritative = false
            throw .selfCheck
        }
        return StorageEdit(range: NSRange(location: renderedStart, length: oldLength), replacement: render.text, window: newWindow)
    }

    /// Records the raw block after every window of a splice is in.
    private mutating func finish(rawBlock newRawBlock: NSRange?) {
        rawBlock = newRawBlock
        rawBlockRenderedStart = newRawBlock.map { map.renderedPosition(fromSource: $0.location) } ?? 0
    }

    /// Replaces the items located in `lower..<upper` with `replacement` and,
    /// when `shifts`, moves later ones with `shift`. Leaves `items` untouched
    /// (unique or not) when nothing changes.
    private static func splice<T>(_ items: inout [T], from lower: Int, to upper: Int, with replacement: [T], shifts: Bool,
                                  location: (T) -> Int, shift: (T) -> T) {
        let first = MarkdownSpliceFacts.count(of: items) { location($0) < lower }
        let last = MarkdownSpliceFacts.count(of: items) { location($0) < upper }
        guard first < last || !replacement.isEmpty || (shifts && last < items.count) else { return }
        if first < last || !replacement.isEmpty { items.replaceSubrange(first..<last, with: replacement) }
        guard shifts else { return }
        let later = first + replacement.count
        items.withUnsafeMutableBufferPointer { buffer in
            for index in later..<buffer.count { buffer[index] = shift(buffer[index]) }
        }
    }

    private mutating func spliceCodePanels(_ panels: [CodeBlockPanel], from start: Int, to end: Int, delta: Int) {
        func moved(_ panel: CodeBlockPanel, by amount: Int) -> CodeBlockPanel {
            var range = panel.range
            range.location += amount
            return CodeBlockPanel(range: range, endsWithEmptyLine: panel.endsWithEmptyLine)
        }
        Self.splice(&codeBlockPanels, from: start, to: end, with: panels.map { moved($0, by: start) },
                    shifts: delta != 0, location: \.range.location) { moved($0, by: delta) }
    }

    private mutating func spliceNavigation(_ replacements: [MarkdownRenderer.RenderedLink], headings: [Int: Int],
                                           replacing old: NSRange, at start: Int,
                                           sourceDelta: Int, displayDelta: Int) {
        func move(_ link: MarkdownRenderer.RenderedLink, _ source: Int, _ display: Int) -> MarkdownRenderer.RenderedLink {
            .init(sourceRange: NSRange(location: link.sourceRange.location + source, length: link.sourceRange.length),
                  renderedRange: NSRange(location: link.renderedRange.location + display, length: link.renderedRange.length),
                  kind: link.kind, url: link.url)
        }
        Self.splice(&links, from: old.location, to: NSMaxRange(old), with: replacements.map { move($0, old.location, start) },
                    shifts: sourceDelta != 0 || displayDelta != 0, location: \.sourceRange.location) {
            move($0, sourceDelta, displayDelta)
        }
        var updated: [Int: Int] = [:]
        for (display, source) in headingSourceStarts {
            if source < old.location { updated[display] = source }
            else if source >= NSMaxRange(old) { updated[display + displayDelta] = source + sourceDelta }
        }
        for (display, source) in headings { updated[display + start] = source + old.location }
        headingSourceStarts = updated
    }

    private static func moved(_ table: MarkdownRenderer.TableLayout, by delta: Int, source: Int) -> MarkdownRenderer.TableLayout {
        func move(_ range: NSRange) -> NSRange { NSRange(location: range.location + delta, length: range.length) }
        return MarkdownRenderer.TableLayout(fullRange: move(table.fullRange),
                                            sourceRange: NSRange(location: table.sourceRange.location + source, length: table.sourceRange.length),
                                            headerRange: move(table.headerRange), rowRanges: table.rowRanges.map(move),
                                            isGrid: table.isGrid, columnAlignments: table.columnAlignments,
                                            columnRuleOffsets: table.columnRuleOffsets, tableWidth: table.tableWidth,
                                            requiredWidth: table.requiredWidth, rowVerticalPadding: table.rowVerticalPadding,
                                            headerTint: table.headerTint, wrapped: table.wrapped?.shiftingSource(by: source))
    }

    // MARK: - Raw blocks and windows

    private enum Placement { case inside, outside, straddling }

    /// Where `block` lies relative to `window`. An empty block counts as
    /// inside a window holding its location.
    private static func placement(of block: NSRange, in window: NSRange) -> Placement {
        if block.location >= window.location, NSMaxRange(block) <= NSMaxRange(window),
           block.length > 0 || block.location < NSMaxRange(window) || window.length == 0 { return .inside }
        if NSMaxRange(block) <= window.location || block.location >= NSMaxRange(window) { return .outside }
        return .straddling
    }

    /// The window of the lines `block` covers (a block ends with its line break).
    private static func window(of block: NSRange, in source: NSString) throws(RenderSpliceDecline) -> NSRange {
        let first = MarkdownSegments.line(containing: block.location, in: source)
        let last = block.length > 0 ? MarkdownSegments.line(containing: NSMaxRange(block) - 1, in: source) : first
        guard let window = MarkdownSegments.window(from: first, through: last, in: source) else { throw .syntax(.windowTooLarge) }
        return window
    }

    /// `windows` with overlapping ones merged into the window of their union,
    /// each showing `rawBlock` raw when it holds it; sorted by location.
    private static func merged(_ windows: [(window: NSRange, raw: NSRange?)], rawBlock: NSRange?,
                               in source: NSString) throws(RenderSpliceDecline) -> [(window: NSRange, raw: NSRange?)] {
        var spans = windows.map(\.window).sorted { $0.location < $1.location }
        var index = 0
        while index + 1 < spans.count {
            let a = spans[index], b = spans[index + 1]
            if b.location < NSMaxRange(a) || (b.location == a.location) {
                let union = NSUnionRange(a, b)
                let first = MarkdownSegments.line(containing: union.location, in: source)
                let last = union.length > 0 ? MarkdownSegments.line(containing: NSMaxRange(union) - 1, in: source) : first
                guard let window = MarkdownSegments.window(from: first, through: last, in: source) else { throw .syntax(.windowTooLarge) }
                spans[index] = window
                spans.remove(at: index + 1)
            } else {
                index += 1
            }
        }
        return try spans.map { (window) throws(RenderSpliceDecline) -> (window: NSRange, raw: NSRange?) in
            guard let rawBlock else { return (window, nil) }
            switch placement(of: rawBlock, in: window) {
            case .inside: return (window, rawBlock)
            case .outside: return (window, nil)
            case .straddling: throw .rawBlock
            }
        }
    }

    // MARK: - Segments and tiles

    /// A segment and the rendered text it owns: from its window's start (the
    /// blank line before it) to the next segment's window start.
    struct Tile: Equatable {
        /// The segment's window start: the blank line before it, or the range's start.
        let start: Int
        /// The segment's first line.
        let segmentStart: Int
        /// The end of the segment's last line, terminator included.
        let end: Int
    }

    /// The segments of `range` of `source`, each with its window start.
    static func tiles(in source: NSString, range: NSRange) -> [Tile] {
        var tiles: [Tile] = []
        var location = range.location
        let end = NSMaxRange(range)
        var lastBlank: Int?
        var current: (start: Int, segmentStart: Int)?
        var lastEnd = location
        while location < end {
            let line = MarkdownSegments.line(containing: location, in: source)
            if MarkdownSegments.isBlank(line, in: source) {
                if let segment = current {
                    tiles.append(Tile(start: segment.start, segmentStart: segment.segmentStart, end: line.start))
                    current = nil
                }
                lastBlank = line.start
            } else if current == nil {
                current = (lastBlank ?? range.location, line.start)
            }
            lastEnd = min(line.end, end)
            guard line.end > location else { break }
            location = line.end
        }
        if let segment = current { tiles.append(Tile(start: segment.start, segmentStart: segment.segmentStart, end: lastEnd)) }
        return tiles
    }

    /// Whether every segment boundary in `range` maps to the same character:
    /// the line break before a segment's window, its blank line, and the line
    /// break ending the segment (a joined soft break may show as a space).
    /// `includingEdges` also checks `range`'s first character (a window's
    /// blank line) and last (its final line break).
    static func boundariesAgree(_ tiles: [Tile], in range: NSRange, source: NSString, rendered: NSString, map: PositionMap,
                                includingEdges: Bool = false) -> Bool {
        func agrees(at location: Int) -> Bool {
            guard location >= range.location, location < NSMaxRange(range) else { return true }
            // The hidden prefix has no displayed line breaks. Its entire
            // source range is a hazard, so a splice can never re-render it.
            if location < map.hiddenSourcePrefixLength { return true }
            let position = map.renderedPosition(fromSource: location)
            guard position >= 0, position < rendered.length else { return false }
            let original = source.character(at: location), shown = rendered.character(at: position)
            return shown == original || (original == 0x0A && shown == 0x20)
        }
        func isLineBreak(_ location: Int) -> Bool {
            location >= 0 && location < source.length && MarkdownSegments.isLineBreak(source.character(at: location))
        }
        if includingEdges, range.length > 0 {
            guard agrees(at: range.location) else { return false }
            if isLineBreak(NSMaxRange(range) - 1), !agrees(at: NSMaxRange(range) - 1) { return false }
        }
        for tile in tiles {
            if tile.start > 0, !agrees(at: tile.start - 1) { return false }
            if tile.start < tile.segmentStart, !agrees(at: tile.start) || !agrees(at: tile.segmentStart - 1) { return false }
            if isLineBreak(tile.end - 1), !agrees(at: tile.end - 1) { return false }
        }
        return true
    }

    /// The source ranges of segments a rendered token from elsewhere lands
    /// in.
    /// Stripping moves a token by every earlier token's whole change, so a
    /// token nested in a heading (moved by its closing syntax too) can land,
    /// and be styled, in an earlier segment. Each tile owns the rendered text
    /// from its start to the next tile's; a token landing outside its own
    /// tile marks every segment from where it lands to its own, since an edit
    /// to any of them moves it relative to the others.
    ///
    /// `strict` (a window): nil when a token lands outside every tile or
    /// starts before the first, where the document's tiles differ from the
    /// window's. `offset` is subtracted from tile locations (window coordinates).
    static func foreignTiles(tokens: [Token], rendered: [Token?], tiles: [Tile], offset: Int, map: PositionMap,
                             strict: Bool) -> [NSRange]? {
        guard !tiles.isEmpty, rendered.count == tokens.count else { return [] }
        let starts = tiles.map { map.renderedPosition(fromSource: $0.start - offset) }
        func lastIndex(_ values: [Int], atOrBefore position: Int) -> Int? {
            var low = 0, high = values.count
            while low < high {
                let middle = (low + high) / 2
                if values[middle] <= position { low = middle + 1 } else { high = middle }
            }
            return low > 0 ? low - 1 : nil
        }
        let sourceStarts = tiles.map { $0.start - offset }
        var marked = IndexSet()
        for (token, rendered) in zip(tokens, rendered) {
            guard let rendered else { continue }
            // A single fence can contain blank lines. Its own hazard already
            // covers all those segments. Only a misplaced token needs to
            // protect the surrounding paragraphs as well.
            if token.kind == .codeBlock, rendered.range == map.renderedRange(fromSource: token.range) { continue }
            let owner = lastIndex(sourceStarts, atOrBefore: token.range.location)
            let lower = rendered.range.location, upper = max(lower, NSMaxRange(rendered.range) - 1)
            if let owner, starts[owner] <= lower, owner + 1 == tiles.count || upper < starts[owner + 1] { continue }
            let landing = lastIndex(starts, atOrBefore: lower)
            if strict, owner == nil || landing == nil { return nil }
            let first = min(landing ?? 0, owner ?? Int.max)
            let last = max(lastIndex(starts, atOrBefore: upper) ?? -1, owner ?? -1)
            if first <= last { marked.insert(integersIn: first...last) }
        }
        return marked.map { NSRange(location: tiles[$0].start, length: tiles[$0].end - tiles[$0].start) }
    }

    // MARK: - Checks

    /// Rendering pairs link, image and task tokens with their
    /// source tokens by index, and table grouping attaches rows to the
    /// previous header: a link, image, task or header token stripped away
    /// would change pairings or tables elsewhere.
    static func pairsByIndex(_ source: [Token], _ rendered: [Token?], wrapped: RangeSearchIndex? = nil) -> Bool {
        source.count == rendered.count && zip(source, rendered).allSatisfy { token, rendered in
            if rendered == nil, let end = wrapped?.end(containing: token.range.location), NSMaxRange(token.range) <= end {
                return true
            }
            return switch token.kind {
            case .link, .wikiLink, .autoLink, .image, .taskChecked, .taskUnchecked, .tableHeader: rendered != nil
            default: true
            }
        }
    }

    /// Whether two of `edits` (sorted) remove the same source text.
    static func overlaps(_ edits: [PositionMap.EditSpan]) -> Bool {
        var end = Int.min
        for edit in edits {
            if edit.sourceOffset < end { return true }
            end = max(end, edit.sourceOffset + edit.sourceLength)
        }
        return false
    }

    /// Whether attributes change strictly inside a composed character
    /// sequence (`**e**\u{301}`, or a nested token's moved styling splitting
    /// an emoji). The full render fixes fonts over the whole text in one
    /// pass, and fallback there is not local: the face chosen for such a
    /// sequence is reused, at that sequence's size, for later characters the
    /// fonts lack. A window render cannot see that, and a splice that adds or
    /// removes such a sequence would change later text it does not render.
    static func splitsComposedCharacter(_ text: NSAttributedString) -> Bool {
        let string = text.string as NSString
        let length = string.length
        // Whether attributes change at `location`, strictly inside a sequence.
        func splits(at location: Int) -> Bool {
            guard location > 0, location < length,
                  string.rangeOfComposedCharacterSequence(at: location).location != location else { return false }
            var run = NSRange()
            let attributes = text.attributes(at: location, effectiveRange: &run)
            guard run.location == location else { return false }  // one run on both sides
            return !(text.attributes(at: location - 1, effectiveRange: nil) as NSDictionary).isEqual(to: attributes)
        }
        // A position inside a sequence holds a character from U+0300 on (a
        // mark, joiner, selector, modifier or trailing surrogate), follows
        // one (a prepended character), or is a line feed after a carriage return.
        var location = 0
        while location < length {
            let found = string.rangeOfCharacter(from: continuing, options: .literal, range: NSRange(location: location, length: length - location))
            guard found.location != NSNotFound else { break }
            for candidate in found.location...NSMaxRange(found) where splits(at: candidate) { return true }
            location = NSMaxRange(found)
        }
        location = 0
        while location < length {
            let found = string.range(of: "\r\n", options: .literal, range: NSRange(location: location, length: length - location))
            guard found.location != NSNotFound else { break }
            if splits(at: found.location + 1) { return true }
            location = NSMaxRange(found)
        }
        return false
    }

    /// Characters from U+0300 on: the only ones that can continue a composed character sequence.
    private static let continuing = CharacterSet(charactersIn: Unicode.Scalar(0x300)!...Unicode.Scalar(0x10FFFF)!)

    // MARK: - Verification

    /// The first difference between this state with its `display` text and a
    /// full render of `source` with the same raw block, or nil. For an opt-in
    /// check after each splice (`TORREY_RENDER_VERIFY_SPLICE=1`); costs a full
    /// render. Pass `display` as the renderer produced it (without photo
    /// attachments), or nil to compare only the state.
    package func difference(fromFullRenderBy renderer: MarkdownRenderer,
                           imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker },
                           display: NSAttributedString?) -> String? {
        let (expected, result) = Self.rendering(source, rawBlock: rawBlock, blockImages: blockImages, renderer: renderer,
                                                stableLinkResolver: stableLinkResolver, imageRendering: imageRendering)
        if let display, let difference = Self.difference(display, result.attributedString) { return difference }
        return Self.difference(self, from: expected)
    }

    /// The first difference between `actual` and a full render's `expected`
    /// state, or nil: source, display length, raw block, decorations, facts
    /// and hazards, both map stages' edits, and for sources under 4000
    /// characters every map answer in both directions.
    package static func difference(_ actual: RenderPresentation, from expected: RenderPresentation) -> String? {
        if !(actual.source as NSString).isEqual(to: expected.source) { return "source" }
        if actual.displayLength != expected.displayLength { return "displayLength \(actual.displayLength) vs \(expected.displayLength)" }
        if actual.rawBlock != expected.rawBlock { return "raw block \(String(describing: actual.rawBlock)) vs \(String(describing: expected.rawBlock))" }
        if actual.rawBlockRenderedStart != expected.rawBlockRenderedStart {
            return "raw block rendered start \(actual.rawBlockRenderedStart) vs \(expected.rawBlockRenderedStart)"
        }
        if actual.blockImages != expected.blockImages { return "blockImages" }
        if actual.taskItems != expected.taskItems {
            let first = zip(actual.taskItems, expected.taskItems).first { $0 != $1 }
            return "task items (\(actual.taskItems.count) vs \(expected.taskItems.count)) first difference \(String(describing: first))"
        }
        if actual.wideMarkers.mapValues(\.width) != expected.wideMarkers.mapValues(\.width) { return "list widths" }
        if actual.links != expected.links { return "links" }
        if actual.headingSourceStarts != expected.headingSourceStarts { return "heading starts" }
        if actual.codeBlockPanels != expected.codeBlockPanels { return "code blocks \(actual.codeBlockRanges) vs \(expected.codeBlockRanges)" }
        if actual.fallbackLocations != expected.fallbackLocations { return "fallback \(actual.fallbackLocations) vs \(expected.fallbackLocations)" }
        let bars = actual.blockquoteBars.map { "\($0.nestingLevel):\($0.range)" }, expectedBars = expected.blockquoteBars.map { "\($0.nestingLevel):\($0.range)" }
        if bars != expectedBars { return "bars \(bars) vs \(expectedBars)" }
        let tables = actual.tableLayouts.map { "\($0.sourceRange) \($0.fullRange) \($0.headerRange) \($0.rowRanges)" }
        let expectedTables = expected.tableLayouts.map { "\($0.sourceRange) \($0.fullRange) \($0.headerRange) \($0.rowRanges)" }
        if tables != expectedTables { return "tables \(tables) vs \(expectedTables)" }
        for (a, b) in zip(actual.tableLayouts, expected.tableLayouts) {
            if a.wrapped?.cells.map(\.sourceRange) != b.wrapped?.cells.map(\.sourceRange) { return "wrapped cell locations" }
        }
        let images = actual.images.map { "\($0.range) \($0.rendering) \($0.reference)" }
        let expectedImages = expected.images.map { "\($0.range) \($0.rendering) \($0.reference)" }
        if images != expectedImages { return "images \(images) vs \(expectedImages)" }
        if actual.facts != expected.facts {
            let (a, b) = (actual.facts, expected.facts)
            if a.hazards != b.hazards { return "hazards \(a.hazards) vs \(b.hazards)" }
            if a.inlineLiterals != b.inlineLiterals { return "inline literals \(a.inlineLiterals) vs \(b.inlineLiterals)" }
            return "facts \(a) vs \(b)"
        }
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

    /// The first difference between two rendered texts, or nil: the strings,
    /// then each attribute run's dictionary by `isEqual`, except attachments,
    /// which every render makes anew: those compare by bounds and image size,
    /// template flag and accessibility description (checkboxes).
    package static func difference(_ actual: NSAttributedString, _ expected: NSAttributedString) -> String? {
        if actual.string != expected.string {
            let a = actual.string as NSString, b = expected.string as NSString
            var index = 0
            while index < min(a.length, b.length), a.character(at: index) == b.character(at: index) { index += 1 }
            let context = { (s: NSString) in s.substring(with: NSRange(location: max(0, index - 20), length: min(s.length, index + 40) - max(0, index - 20))).debugDescription }
            return "text differs at \(index) (\(a.length) vs \(b.length)): \(context(a)) vs \(context(b))"
        }
        var location = 0
        while location < actual.length {
            var range = NSRange(), other = NSRange()
            let a = actual.attributes(at: location, effectiveRange: &range)
            let b = expected.attributes(at: location, effectiveRange: &other)
            if !attributesEqual(a, b) {
                let keys = Set(a.keys).union(b.keys).filter { key in
                    guard let x = a[key], let y = b[key] else { return true }
                    return !valuesEqual(key, x, y)
                }
                let detail = keys.map { "\($0.rawValue): \(String(describing: a[$0])) vs \(String(describing: b[$0]))" }
                let text = (actual.string as NSString).substring(with: NSRange(location: location, length: min(30, actual.length - location)))
                return "attributes at \(location) (\(text.debugDescription)): \(detail)"
            }
            location = min(NSMaxRange(range), NSMaxRange(other))
        }
        return nil
    }

    static func attributesEqual(_ a: [NSAttributedString.Key: Any], _ b: [NSAttributedString.Key: Any]) -> Bool {
        guard a.count == b.count else { return false }
        for (key, value) in a {
            guard let other = b[key], valuesEqual(key, value, other) else { return false }
        }
        return true
    }

    /// Attribute values compared by value: attachments as `attachmentsEqual`,
    /// fonts by name, size and descriptor attributes (a fallback face made in
    /// one render is not `isEqual` to the same face made in a later one: the
    /// first a process makes differs from those its caches give later), all
    /// else by `isEqual`.
    static func valuesEqual(_ key: NSAttributedString.Key, _ a: Any, _ b: Any) -> Bool {
        if key == .attachment { return attachmentsEqual(a, b) }
        if (a as? NSObject)?.isEqual(b) == true { return true }
        guard let x = a as? PlatformFont, let y = b as? PlatformFont else { return false }
        return x.fontName == y.fontName && x.pointSize == y.pointSize
            && (x.fontDescriptor.fontAttributes as NSDictionary).isEqual(to: y.fontDescriptor.fontAttributes)
    }

    static func attachmentsEqual(_ a: Any, _ b: Any) -> Bool {
        guard let a = a as? NSTextAttachment, let b = b as? NSTextAttachment else { return false }
        guard a.bounds == b.bounds else { return false }
        switch (a.image, b.image) {
        case (nil, nil): return true
        case (let x?, let y?):
            #if canImport(UIKit)
            return x.size == y.size && x.renderingMode == y.renderingMode && x.isSymbolImage == y.isSymbolImage
            #else
            return x.size == y.size && x.isTemplate == y.isTemplate && x.accessibilityDescription == y.accessibilityDescription
            #endif
        default: return false
        }
    }
}

// MARK: - Provisional splices

extension RenderPresentation {
    /// How far a provisional window widens over a hazard it touches (a code
    /// block with blank lines, say) to render it whole; a longer hazard is
    /// rendered only where the window covers it.
    static let provisionalWidening = 16_384

    /// Applies `edit` (nil: none, a caret move) and shows `newRawBlock` raw
    /// without a full render and without the checks that keep `edit` exact:
    /// for a large document's change that `edit` or `setRawBlock` declined,
    /// shown at once while a full render is made elsewhere.
    ///
    /// The edit's window and the old and new raw blocks' windows (each closed
    /// to segments, widened over the hazards and map strips it touches, and
    /// merged when they overlap) are each rendered alone, with the facts their
    /// own parse learns. A window whose render does not fit the map (strips
    /// past its ends or overlapping, display breaks at its edges) shows its
    /// source text instead, mapping to itself. The map, display length,
    /// decorations, images, raw block and hazards stay consistent with the
    /// returned storage edits, so later changes splice provisionally too; the
    /// state is `isProvisional` until a full render replaces it, and
    /// `provisionalRanges` records what it showed this way.
    ///
    /// - Returns: The storage edits to apply in order (each with its window's
    ///   images), or nil when the change does not fit this state or a window
    ///   cannot be cut cleanly (the caller renders in full). A failed
    ///   self-check (a bug) also returns nil, leaving the state
    ///   non-authoritative: it must then be rebuilt.
    package mutating func spliceProvisionally(_ edit: (range: NSRange, replacement: String)?, newSource: String,
                                             rawBlock newRawBlock: NSRange?, renderer: MarkdownRenderer,
                                             imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker })
        -> Splice? {
        guard fonts.match(renderer), !tableLayouts.contains(where: { $0.isWrapped }) else { return nil }
        // A full render whose map does not end with its text (a renderer bug
        // a non-authoritative state can carry) cannot be cut into windows.
        guard isAuthoritative || map.renderedPosition(fromSource: (source as NSString).length) == displayLength else { return nil }
        let old = source as NSString, new = newSource as NSString
        let delta = new.length - old.length
        let geometry: ProvisionalGeometry
        if let edit {
            let inserted = (edit.replacement as NSString).length
            guard edit.range.location >= 0, edit.range.length >= 0, NSMaxRange(edit.range) <= old.length,
                  new.length == old.length + inserted - edit.range.length else { return nil }
            geometry = ProvisionalGeometry(start: edit.range.location, oldEnd: NSMaxRange(edit.range),
                                           newEnd: edit.range.location + inserted)
        } else {
            guard delta == 0 else { return nil }
            geometry = ProvisionalGeometry(start: 0, oldEnd: 0, newEnd: 0)
        }
        if let newRawBlock, newRawBlock.location < 0 || newRawBlock.length < 0 || NSMaxRange(newRawBlock) > new.length { return nil }

        // What to re-render, in the new source.
        var spans: [NSRange] = []
        if let edit {
            let inserted = geometry.newEnd - geometry.start
            spans.append(MarkdownSegments.windows(old: old, new: new, replacing: edit.range, with: inserted)?.new
                         ?? Self.lines(covering: NSRange(location: geometry.start, length: inserted), in: new))
        }
        let movedRaw = rawBlock.map { geometry.toNew($0) }
        if let movedRaw, movedRaw != newRawBlock { spans.append(movedRaw) }
        if let newRawBlock, newRawBlock != movedRaw { spans.append(newRawBlock) }
        guard !spans.isEmpty else {
            finish(rawBlock: newRawBlock)
            return Splice(storageEdits: [], sourceDelta: 0, editIndex: nil)
        }
        guard let regions = provisionalRegions(spans, in: new, old: old, rawBlock: newRawBlock, geometry: geometry) else { return nil }

        // Render every window before changing anything.
        let renders = regions.map { region in
            renderProvisionally(region, in: new, raw: newRawBlock.flatMap { Self.placement(of: $0, in: region) == .inside ? $0 : nil },
                                renderer: renderer, imageRendering: imageRendering)
        }

        // Commit in order: windows before the edit's keep their coordinates,
        // and once the edit's is in, the map is in the new source's.
        var edits: [StorageEdit] = []
        var editIndex: Int?
        for render in renders {
            let holdsEdit = edit != nil && render.window.location <= geometry.start && NSMaxRange(render.window) >= geometry.newEnd
            if holdsEdit { editIndex = edits.count }
            let current = NSRange(location: render.window.location, length: render.window.length - (holdsEdit ? delta : 0))
            let markerDelta = holdsEdit
                ? MarkdownSpliceFacts.count("]:", in: new, range: render.window) - MarkdownSpliceFacts.count("]:", in: old, range: current)
                : 0
            guard let storageEdit = commitProvisionally(render, current: current, markerDelta: markerDelta) else {
                isAuthoritative = false
                return nil
            }
            edits.append(storageEdit)
        }
        source = newSource
        finish(rawBlock: newRawBlock)
        isProvisional = true
        guard map.renderedPosition(fromSource: new.length) == displayLength else {
            isAuthoritative = false
            return nil
        }
        return Splice(storageEdits: edits, sourceDelta: delta, editIndex: editIndex)
    }

    /// Positions outside an edit replacing `start..<oldEnd` with `start..<newEnd`.
    private struct ProvisionalGeometry {
        let start: Int
        let oldEnd: Int
        let newEnd: Int

        /// `range` of the old source in the new one (an end inside the edit covers all of it).
        func toNew(_ range: NSRange) -> NSRange {
            let lower = range.location <= start ? range.location : range.location >= oldEnd ? range.location + newEnd - oldEnd : start
            let end = NSMaxRange(range)
            let upper = end <= start ? end : end >= oldEnd ? end + newEnd - oldEnd : newEnd
            return NSRange(location: lower, length: max(lower, upper) - lower)
        }

        /// `range` of the new source in the old one (an end inside the edit covers all of it).
        func toOld(_ range: NSRange) -> NSRange {
            let lower = range.location <= start ? range.location : range.location >= newEnd ? range.location - newEnd + oldEnd : start
            let end = NSMaxRange(range)
            let upper = end <= start ? end : end >= newEnd ? end - newEnd + oldEnd : oldEnd
            return NSRange(location: lower, length: max(lower, upper) - lower)
        }
    }

    /// The whole lines `range` covers (an empty range: its line).
    private static func lines(covering range: NSRange, in source: NSString) -> NSRange {
        let first = MarkdownSegments.line(containing: range.location, in: source)
        let last = range.length > 0 ? MarkdownSegments.line(containing: NSMaxRange(range) - 1, in: source) : first
        return NSRange(location: first.start, length: last.end - first.start)
    }

    /// The window of the segments `range` covers, or its lines when that is too long.
    private static func closedWindow(covering range: NSRange, in source: NSString) -> NSRange {
        let first = MarkdownSegments.line(containing: range.location, in: source)
        let last = range.length > 0 ? MarkdownSegments.line(containing: NSMaxRange(range) - 1, in: source) : first
        return MarkdownSegments.window(from: first, through: last, in: source)
            ?? NSRange(location: first.start, length: last.end - first.start)
    }

    /// `spans` (new source) closed to segment windows, each holding the new
    /// raw block whole or not at all, widened over the hazards they touch
    /// (up to `provisionalWidening`) and over map strips crossing their edges,
    /// merged where they overlap, in location order. Nil when a window cannot
    /// be cut cleanly (a strip of no source text at its edge).
    private func provisionalRegions(_ spans: [NSRange], in new: NSString, old: NSString, rawBlock: NSRange?,
                                    geometry: ProvisionalGeometry) -> [NSRange]? {
        var regions = spans
        for _ in 0..<64 {
            var grown: [NSRange] = []
            for span in regions {
                var region = Self.closedWindow(covering: span, in: new)
                if let rawBlock, NSIntersectionRange(region, rawBlock).length > 0 || (rawBlock.length == 0 && region.contains(rawBlock.location)),
                   NSUnionRange(region, rawBlock) != region {
                    region = NSUnionRange(region, rawBlock)
                }
                var oldRegion = geometry.toOld(region)
                // Hazards the region touches (code blocks, multi-line syntax), whole.
                let hazards = facts.hazards
                var index = MarkdownSpliceFacts.count(of: hazards) { NSMaxRange($0) <= oldRegion.location }
                while index < hazards.count, hazards[index].location < NSMaxRange(oldRegion) {
                    let union = NSUnionRange(oldRegion, hazards[index])
                    if union.length <= max(Self.provisionalWidening, oldRegion.length) { oldRegion = union }
                    index += 1
                }
                // Strips crossing the region's edges, whole.
                guard let clean = cleanCut(oldRegion) else { return nil }
                region = NSUnionRange(region, geometry.toNew(clean))
                grown.append(region)
            }
            grown.sort { $0.location < $1.location }
            var merged: [NSRange] = []
            for region in grown {
                if let last = merged.last, region.location < NSMaxRange(last) || region == last {
                    merged[merged.count - 1] = NSUnionRange(last, region)
                } else {
                    merged.append(region)
                }
            }
            if merged == regions { return merged }
            regions = merged
        }
        return nil
    }

    /// `range` (current source) grown until no stage-0 strip crosses its
    /// edges; nil when a strip of no source text lies at an edge (its text
    /// would belong to both sides).
    private func cleanCut(_ range: NSRange) -> NSRange? {
        var lower = range.location, upper = NSMaxRange(range)
        let count = map.editCount(inStage: 0)
        for _ in 0..<64 {
            let indices = map.editIndices(inStage: 0, sourceOffsets: lower..<upper)
            var grown = false
            // Earlier strips reaching into the range (several, when strips overlap).
            var scan = indices.lowerBound
            while scan > 0, indices.lowerBound - scan < 64 {
                scan -= 1
                guard let edit = map.edits(inStage: 0, indices: scan..<(scan + 1)).first else { break }
                if edit.sourceOffset + edit.sourceLength > lower {
                    lower = edit.sourceOffset
                    grown = true
                }
            }
            for edit in map.edits(inStage: 0, indices: indices) where edit.sourceOffset + edit.sourceLength > upper {
                upper = edit.sourceOffset + edit.sourceLength
                grown = true
            }
            if !grown {
                // A pure insertion at an edge maps to both sides of it.
                let atEdges = map.edits(inStage: 0, indices: indices).contains { $0.sourceOffset == lower && $0.sourceLength == 0 }
                    || (indices.upperBound < count
                        && map.edits(inStage: 0, indices: indices.upperBound..<(indices.upperBound + 1)).contains {
                            $0.sourceOffset == upper && $0.sourceLength == 0 })
                return atEdges ? nil : NSRange(location: lower, length: upper - lower)
            }
        }
        return nil
    }

    /// One window rendered alone for a provisional splice (or shown as its source).
    private struct ProvisionalRender {
        /// The window, in the new source.
        let window: NSRange
        let text: NSAttributedString
        /// Stage-0 edits and display breaks, in the window's coordinates.
        let edits: [PositionMap.EditSpan]
        let breaks: [PositionMap.EditSpan]
        /// The window's stage-0 rendered length.
        let stripped: Int
        /// In the window's rendered text, except `originalRange` (window source).
        let taskItems: [MarkdownRenderer.TaskItem]
        let codeBlockPanels: [CodeBlockPanel]
        let barsByLevel: [[NSRange]]
        let links: [MarkdownRenderer.RenderedLink]
        let headings: [Int: Int]
        let tableLayouts: [MarkdownRenderer.TableLayout]
        let images: [MarkdownRenderer.RenderedImage]
        let fallbackLocations: [Int]
        /// Hazards, whole lines of the new source.
        let hazards: [NSRange]
    }

    /// Renders `window` of `new` alone with `raw` raw and the facts its own
    /// parse learns; when that render does not fit a splice, the window's
    /// source text in the body attributes, mapping to itself.
    private func renderProvisionally(_ window: NSRange, in new: NSString, raw: NSRange?, renderer: MarkdownRenderer,
                                     imageRendering: (MarkdownImageReference) -> ImageRendering) -> ProvisionalRender {
        let text = new.substring(with: window)
        let local = text as NSString
        let shift = window.location
        let out = renderer.render(text, editingBlockRange: raw.map { NSRange(location: $0.location - shift, length: $0.length) },
                                  blockImages: blockImages, imageRendering: imageRendering)
        let windowMap = out.positionMap
        let rendered = out.attributedString.string as NSString
        let edits = windowMap.edits(inStage: 0, indices: 0..<windowMap.editCount(inStage: 0))
        let stripped = windowMap.renderedPosition(fromSource: local.length, inStage: 0)
        let breaks = windowMap.stageCount == 2 ? windowMap.edits(inStage: 1, indices: 0..<windowMap.editCount(inStage: 1)) : []
        let fits = !out.tableLayouts.contains(where: { $0.isWrapped }) && windowMap.stageCount == (blockImages ? 2 : 1)
            && edits.allSatisfy { $0.sourceOffset >= 0 && $0.sourceOffset < local.length && $0.sourceOffset + $0.sourceLength <= local.length }
            && !Self.overlaps(edits)
            && breaks.allSatisfy { $0.sourceOffset > 0 && $0.sourceOffset < stripped && $0.sourceLength == 0 }
            && windowMap.renderedPosition(fromSource: local.length) == rendered.length
        guard fits else {
            return ProvisionalRender(window: window, text: Self.plainText(text, renderer: renderer), edits: [], breaks: [],
                                     stripped: local.length, taskItems: [], codeBlockPanels: [], barsByLevel: [], links: [], headings: [:], tableLayouts: [],
                                     images: [], fallbackLocations: [], hazards: window.length > 0 ? [window] : [])
        }
        var levels: [[NSRange]] = []
        for bar in out.blockquoteBars where bar.nestingLevel >= 1 {
            while levels.count < bar.nestingLevel { levels.append([]) }
            levels[bar.nestingLevel - 1].append(bar.range)
        }
        let placed = out.sourceTokens.map { Token(range: NSRange(location: $0.range.location + shift, length: $0.range.length),
                                                  kind: $0.kind, prefixLength: $0.prefixLength, nestingLevel: $0.nestingLevel) }
        let blocks = (out.syntax?.literalRanges(includeInline: false) ?? []).map { NSRange(location: $0.location + shift, length: $0.length) }
        let hazards = MarkdownSpliceFacts.hazards(tokens: placed, lineCrossings: out.lineCrossings.map { NSRange(location: $0.location + shift, length: $0.length) },
                                                  literals: blocks, references: [], in: new)
        return ProvisionalRender(window: window, text: out.attributedString, edits: edits, breaks: breaks, stripped: stripped,
                                 taskItems: out.taskItems.map {
                                     MarkdownRenderer.TaskItem(checkboxRange: $0.checkboxRange,
                                                               originalRange: NSRange(location: $0.originalRange.location + shift,
                                                                                      length: $0.originalRange.length),
                                                               isChecked: $0.isChecked)
                                 },
                                 codeBlockPanels: out.codeBlockPanels, barsByLevel: levels, links: out.links, headings: out.headingSourceStarts, tableLayouts: out.tableLayouts,
                                 images: out.images.map {
                                     MarkdownRenderer.RenderedImage(reference: $0.reference.shifted(by: shift), range: $0.range, rendering: $0.rendering)
                                 },
                                 fallbackLocations: Self.fallbackLocations(in: rendered, drawing: fonts.covered), hazards: hazards)
    }

    /// `text` in the body attributes a render gives text without syntax.
    private static func plainText(_ text: String, renderer: MarkdownRenderer) -> NSAttributedString {
        let styler = HighlightStyler()
        styler.baseFontSize = renderer.baseFontSize
        styler.fontFamily = renderer.fontFamily
        styler.style = renderer.style
        styler.lineSpacing = renderer.lineSpacing
        styler.headerSpacing = renderer.headerSpacing
        let styled = NSMutableAttributedString(string: text)
        styler.apply([], to: styled)
        return styled
    }

    /// Splices `render` over `current` (the window before the change, in the
    /// map's current source coordinates) into every field, and checks the
    /// map where the window ends. Nil when that check fails.
    private mutating func commitProvisionally(_ render: ProvisionalRender, current: NSRange, markerDelta: Int) -> StorageEdit? {
        let window = render.window
        let delta = window.length - current.length
        let start0 = map.renderedPosition(fromSource: current.location, inStage: 0)
        let end0 = map.renderedPosition(fromSource: NSMaxRange(current), inStage: 0)
        let renderedStart = map.renderedPosition(fromSource: current.location)
        let renderedEnd = map.renderedPosition(fromSource: NSMaxRange(current))
        guard renderedEnd >= renderedStart, end0 >= start0 else { return nil }
        let renderedDelta = render.text.length - (renderedEnd - renderedStart)

        // Display breaks after the window's stage-0 start, through its end
        // (a break at the start shows before the window, one at the end in it).
        if map.stageCount == 2 {
            let breaks = map.editIndices(inStage: 1, sourceOffsets: (start0 + 1)..<(end0 + 1))
            map.splice(stage: 1, replacingEditsAt: breaks,
                       with: render.breaks.map { (sourceOffset: $0.sourceOffset + start0, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) },
                       shiftingLaterBy: render.stripped - (end0 - start0))
        }
        let indices = map.editIndices(inStage: 0, sourceOffsets: current.location..<NSMaxRange(current))
        map.splice(stage: 0, replacingEditsAt: indices,
                   with: render.edits.map { (sourceOffset: $0.sourceOffset + window.location, sourceLength: $0.sourceLength, renderedLength: $0.renderedLength) },
                   shiftingLaterBy: delta)

        Self.splice(&taskItems, from: current.location, to: NSMaxRange(current), with: render.taskItems.map {
            MarkdownRenderer.TaskItem(checkboxRange: NSRange(location: $0.checkboxRange.location + renderedStart, length: $0.checkboxRange.length),
                                      originalRange: $0.originalRange, isChecked: $0.isChecked)
        }, shifts: delta != 0 || renderedDelta != 0, location: \.originalRange.location) {
            MarkdownRenderer.TaskItem(checkboxRange: NSRange(location: $0.checkboxRange.location + renderedDelta, length: $0.checkboxRange.length),
                                      originalRange: NSRange(location: $0.originalRange.location + delta, length: $0.originalRange.length),
                                      isChecked: $0.isChecked)
        }
        let moved = { (range: NSRange) in NSRange(location: range.location + renderedStart, length: range.length) }
        spliceCodePanels(render.codeBlockPanels, from: renderedStart, to: renderedEnd, delta: renderedDelta)
        spliceNavigation(render.links, headings: render.headings, replacing: current, at: renderedStart,
                         sourceDelta: delta, displayDelta: renderedDelta)
        Self.splice(&tableLayouts, from: renderedStart, to: renderedEnd,
                    with: render.tableLayouts.map { Self.moved($0, by: renderedStart, source: current.location) },
                    shifts: delta != 0 || renderedDelta != 0, location: \.fullRange.location) { Self.moved($0, by: renderedDelta, source: delta) }
        Self.splice(&images, from: renderedStart, to: renderedEnd, with: render.images.map {
            MarkdownRenderer.RenderedImage(reference: $0.reference, range: moved($0.range), rendering: $0.rendering)
        }, shifts: delta != 0 || renderedDelta != 0, location: \.range.location) {
            MarkdownRenderer.RenderedImage(reference: $0.reference.shifted(by: delta),
                                           range: NSRange(location: $0.range.location + renderedDelta, length: $0.range.length),
                                           rendering: $0.rendering)
        }
        while barsByLevel.count < render.barsByLevel.count { barsByLevel.append([]) }
        for level in barsByLevel.indices {
            let replacement = level < render.barsByLevel.count ? render.barsByLevel[level].map(moved) : []
            Self.splice(&barsByLevel[level], from: renderedStart, to: renderedEnd, with: replacement, shifts: renderedDelta != 0,
                        location: \.location) { NSRange(location: $0.location + renderedDelta, length: $0.length) }
        }
        while let last = barsByLevel.last, last.isEmpty { barsByLevel.removeLast() }
        Self.splice(&fallbackLocations, from: renderedStart, to: renderedEnd, with: render.fallbackLocations.map { $0 + renderedStart },
                    shifts: renderedDelta != 0, location: { $0 }) { $0 + renderedDelta }
        Self.splice(&provisionalRanges, from: renderedStart, to: renderedEnd,
                    with: render.text.length > 0 ? [NSRange(location: renderedStart, length: render.text.length)] : [],
                    shifts: renderedDelta != 0, location: \.location) { NSRange(location: $0.location + renderedDelta, length: $0.length) }
        facts.splice(oldWindow: current, newWindow: window, windowLiterals: [], windowHazards: render.hazards,
                     definitionMarkerDelta: markerDelta)
        displayLength += renderedDelta

        // Self-check, O(log n): the window's text ends where its map says.
        guard map.renderedPosition(fromSource: NSMaxRange(window)) == renderedStart + render.text.length else { return nil }
        var edit = StorageEdit(range: NSRange(location: renderedStart, length: renderedEnd - renderedStart), replacement: render.text, window: window)
        edit.images = render.images
        return edit
    }
}
