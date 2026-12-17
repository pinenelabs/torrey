#if os(macOS)
import AppKit
import Torrey
import TorreySyntax

extension MacEditorViewController {
    /// How Render shows an image reference: the full render's closure, and
    /// every window's (windows hold no images, so they never call it).
    func renderImageRendering(_ reference: MarkdownImageReference) -> MarkdownRenderer.ImageRendering {
        guard imagesEnabled else { return .source }
        guard mode == .render, hasImageAuthorization else { return .marker }
        return isImageReferenceAuthorized(reference) ? .placeholder : .source
    }

    /// The width Render lays photos out at.
    private var photoLayoutWidth: CGFloat {
        max(80, scrollView.contentSize.width - 2 * textView.textContainerInset.width)
    }

    func addPhotos(_ images: [MarkdownRenderer.RenderedImage], to styledText: NSMutableAttributedString, width: CGFloat) {
        for image in images {
            let effectiveMaxWidth: CGFloat
            if case .obsidianEmbed(let widthHint?) = image.reference.syntax, widthHint > 0 {
                effectiveMaxWidth = min(width, CGFloat(widthHint))
            } else {
                effectiveMaxWidth = width
            }
            let photo = loadImage(for: image.reference)
            let attachment = NSTextAttachment()
            if let photo, photo.size.width > 0, photo.size.height > 0 {
                let scale = min(1, effectiveMaxWidth / photo.size.width, 680 / photo.size.height)
                attachment.image = photo
                attachment.bounds = NSRect(x: 0, y: 0, width: max(1, photo.size.width * scale), height: max(1, photo.size.height * scale))
            } else {
                let size = NSSize(width: effectiveMaxWidth, height: 90)
                attachment.image = NSImage(size: size, flipped: false) { rect in
                    NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                    ("Photo unavailable" as NSString).draw(at: NSPoint(x: 12, y: 36), withAttributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 14)])
                    return true
                }
                attachment.bounds = NSRect(origin: .zero, size: size)
            }
            styledText.addAttribute(.attachment, value: attachment, range: image.range)
            // Photos already occupy their own rendered paragraph. Keep their breathing
            // room in layout attributes, never in source or position-map characters.
            let paragraph = (styledText.attribute(.paragraphStyle, at: image.range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            let photoSpacing = max(0, lineSpacing) * 4
            paragraph.paragraphSpacingBefore = photoSpacing
            paragraph.paragraphSpacing = photoSpacing
            paragraph.lineSpacing = 0 // Do not add the prose spacing to the photo gap.
            let paragraphRange = (styledText.string as NSString).paragraphRange(for: image.range)
            styledText.addAttributes([.paragraphStyle: paragraph, .markdownParagraphSpacing: CGFloat.zero,
                                      .markdownHeaderSpacing: CGFloat.zero], range: paragraphRange)
        }
    }

    /// What a full Render's output depends on besides the source and the raw
    /// block: a presentation rendered under another key is not spliced.
    struct RenderStylingKey: Equatable {
        let fontSize: CGFloat
        let fontFamily: FontFamily
        let theme: MarkdownTheme
        let lineSpacing: CGFloat
        let headerSpacing: CGFloat
        let headerSizes: Bool
        let flowParagraphs: Bool
        let recognizesFrontmatter: Bool
        let frontmatterPresentation: FrontmatterPresentation
        let recognizesFootnotes: Bool
        let paragraphSpacing: CGFloat
        let collapseSpacing: Bool
        let monospace: FontFamily?
        let wikiLinks: Bool
        let embeds: Bool
        let imagesEnabled: Bool
        let compact: Bool
        let providers: RenderProviderRevision?
        /// Colors given an alpha resolve in the current drawing appearance as they are made.
        let appearance: NSAppearance.Name
    }

    func renderStylingKey() -> RenderStylingKey {
        RenderStylingKey(fontSize: renderer.baseFontSize, fontFamily: renderer.fontFamily, theme: markdownTheme,
                         lineSpacing: renderer.lineSpacing, headerSpacing: renderer.headerSpacing, headerSizes: renderer.headerSizes,
                         flowParagraphs: renderer.flowParagraphs, recognizesFrontmatter: renderer.recognizesFrontmatter,
                         frontmatterPresentation: frontmatterPresentation, recognizesFootnotes: recognizesFootnotes,
                         paragraphSpacing: renderer.paragraphSpacing, collapseSpacing: renderer.collapseHeaderSpacingAfterBlankLine,
                         monospace: renderer.monospaceFontFamily, wikiLinks: renderer.recognizesWikiLinks,
                         embeds: renderer.recognizesObsidianEmbeds, imagesEnabled: imagesEnabled,
                         compact: compactsImages, providers: renderProviderRevision, appearance: currentRenderAppearance.name)
    }

    /// Whether the Render presentation describes the storage and the source
    /// shown, rendered under the current settings: no storage edit since it
    /// last matched (`revision`: as of a composition's start), the shown source
    /// unchanged since (`sourceRevision`: `listsSourceRevision` before the
    /// caller changed the source), the same settings, photos at the same width.
    func renderPresentationIsCurrent(revision: Int? = nil, sourceRevision: Int? = nil) -> Bool {
        guard mode == .render, renderPresentation != nil, let textView else { return false }
        let sameWidth = compactsImages ? compactLayoutWidth == compactFragmentWidth : imageLayoutWidth == photoLayoutWidth
        return renderPresentationRevision == (revision ?? textView.storageEditRevision)
            && renderPresentationSourceRevision == (sourceRevision ?? listsSourceRevision)
            && renderPresentationKey == renderStylingKey()
            && (renderedImages.isEmpty || sameWidth)
    }

    /// A Render change to show.
    enum RenderChange {
        /// The source changed by this edit (from the presentation's source).
        case edit(NSRange, String)
        /// The source changed; the edit is the code units that differ.
        case difference
        /// Only the raw block may have changed (a caret move).
        case rawBlock
    }

    /// A committed Render composition: the storage already shows its change of
    /// the display the presentation describes (`display`, now
    /// `replacementLength` long), and only the composition edited the storage
    /// since revision `revision`.
    struct RenderComposedChange {
        let display: NSRange
        let replacementLength: Int
        let revision: Int
    }

    /// Render: shows `source` (already `originalTextBeforeRender`, with
    /// `activeEditingBlockRange` for the new caret) by window splices of the
    /// presentation when it accepts `change`, keeping the viewport as
    /// `reRender` does; otherwise renders in full. `sourceRevision` is
    /// `listsSourceRevision` before the caller set the source.
    func showRenderSource(_ source: String, change: RenderChange, sourceRevision: Int,
                          composed: RenderComposedChange? = nil, notifyChange: Bool = true) {
        trailingTagInput?.removeFromSuperview()
        textView.cancelCheckboxInteraction()
        renderedCodeCaret = nil
        textView.cancelPhotoInteraction()
        guard renderSplicesEnabled, !legacyFullPaths, mode == .render, renderPresentation != nil,
              headingReveal == nil, findRevealBlockRange == nil, !tableExpansionIsStale(),
              allowsRenderSplicing, !pendingLinkRefresh, !pendingImageRefresh else {
            reRender(source: source, notifyChange: notifyChange)
            return
        }
        let isMove: Bool
        if case .rawBlock = change { isMove = true } else { isMove = false }
        guard renderPresentationIsCurrent(revision: composed?.revision, sourceRevision: sourceRevision) else {
            if isMove { renderRawBlockDeclines[.syntax(.notExact), default: 0] += 1 } else { renderDeclines[.syntax(.notExact), default: 0] += 1 }
            reRender(source: source, notifyChange: notifyChange)
            return
        }
        // A resize that left existing grids intact may still affect a new cell.
        renderer.availableTableWidth = availableTableWidth
        let rawBlock = showSyntaxForActiveBlock ? activeEditingBlockRange : nil
        renderer.expandedTableRanges = expandedTableRanges(rawBlock: rawBlock)
        var edit: (range: NSRange, replacement: String)?
        switch change {
        case .edit(let range, let replacement):
            // Only the code units that change: a toggle's `[ ]` → `[x]` replaces
            // one character, not the brackets (which would decline).
            edit = composed == nil ? Self.trimmedEdit(range, replacement, in: renderPresentation!.source as NSString) : (range, replacement)
        case .difference: edit = Self.listsDifference(from: renderPresentation!.source as NSString, to: source as NSString)
        case .rawBlock: edit = nil
        }
        // The viewport mapping reads the old state before the splice and the
        // new one after it, exactly as `reRender`'s does.
        var spliced = false
        textView.performWithoutScrolling(mapping: viewportMapping()) {
            let declined: RenderSpliceDecline?
            if let edit {
                declined = commitRenderSplice(composed: composed) { (presentation) throws(RenderSpliceDecline) in
                    try presentation.edit(edit.range, replacement: edit.replacement, newSource: source, rawBlock: rawBlock,
                                          renderer: renderer, imageRendering: { [self] in renderImageRendering($0) })
                }
            } else if composed == nil {
                declined = commitRenderSplice { (presentation) throws(RenderSpliceDecline) in
                    try presentation.setRawBlock(rawBlock, renderer: renderer, imageRendering: { [self] in renderImageRendering($0) })
                }
            } else {
                declined = .syntax(.invalidEdit)
            }
            if let declined {
                if isMove { renderRawBlockDeclines[declined, default: 0] += 1 } else { renderDeclines[declined, default: 0] += 1 }
                reRender(source: source, notifyChange: notifyChange)
                return
            }
            renderPresentationSourceRevision = listsSourceRevision
            if isMove { renderRawBlockSpliceCount += 1 } else { renderSpliceCount += 1 }
            if verifiesRenderSplices, let mismatch = renderSpliceMismatch() {
                renderVerifyMismatchCount += 1
                NSLog("Torrey: Render splice differs from a full render (%@); rendering in full", mismatch)
                reRender(source: source, notifyChange: notifyChange)
                return
            }
            spliced = true
        }
        // As `reRender` does once its storage changed (it did on a decline).
        if spliced {
            if notifyChange { notifyNativeTextChanged() }
            if onHoverLink != nil { scheduleLinkHoverRefresh() }
        }
    }

    /// `range` of `old` replaced by `replacement`, without the code units the
    /// two share at either end (surrogate pairs kept whole): the same change.
    static func trimmedEdit(_ range: NSRange, _ replacement: String, in old: NSString) -> (range: NSRange, replacement: String) {
        let new = replacement as NSString
        guard NSMaxRange(range) <= old.length else { return (range, replacement) }
        var prefix = 0
        while prefix < range.length, prefix < new.length, old.character(at: range.location + prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < range.length - prefix, suffix < new.length - prefix,
              old.character(at: NSMaxRange(range) - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(new.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(new.character(at: new.length - suffix)) { suffix -= 1 }
        return (NSRange(location: range.location + prefix, length: range.length - prefix - suffix),
                new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix)))
    }

    /// One Render splice: `change` updates the presentation; then its storage
    /// edits are applied (the first stretched over a committed composition's
    /// change, which the storage already shows) and the state a full render
    /// sets is taken from it. Returns why it declined, or nil. On a decline
    /// the storage and the controller are unchanged, but the presentation may
    /// not be, so the caller renders in full.
    private func commitRenderSplice(composed: RenderComposedChange? = nil,
                                    _ change: (inout RenderPresentation) throws(RenderSpliceDecline) -> RenderPresentation.Splice)
        -> RenderSpliceDecline? {
        guard renderPresentation != nil, let storage = textView.textStorage else { return .syntax(.notExact) }
        let splice: RenderPresentation.Splice
        do {
            splice = try change(&renderPresentation!)
        } catch {
            return error
        }
        if let composed {
            // The composition must lie in the edit's window, which replaces it.
            guard let first = splice.storageEdits.first, composed.display.location >= first.range.location,
                  NSMaxRange(composed.display) <= NSMaxRange(first.range) else { return .syntax(.invalidEdit) }
        }
        let start = ContinuousClock.now
        // Selection changes while the storage changes report nothing and move
        // no raw block: the caller sets the selection, which reports it.
        let wasBatchEditing = isBatchEditing
        isBatchEditing = true
        caretReportDeferrals += 1
        if splice.editsCodeBlock {
            syncTrailingCodeBlockTypingAttributes(panels: renderPresentation!.codeBlockPanels, length: renderPresentation!.displayLength)
        }
        storage.beginEditing()
        for (index, edit) in splice.storageEdits.enumerated() {
            var range = edit.range
            if index == 0, let composed { range.length += composed.replacementLength - composed.display.length }
            // A window can include many lines above the caret. Preserve
            // TextKit's measured heights for every unchanged paragraph.
            let old = storage.attributedSubstring(from: range)
            if let delta = AttributedStringDelta(from: old, to: edit.replacement) {
                let changed = NSRange(location: range.location + delta.range.location, length: delta.range.length)
                MacListsRenderer.replace(changed, of: storage, with: edit.replacement.attributedSubstring(from: delta.replacement))
            }
        }
        storage.endEditing()
        caretReportDeferrals -= 1
        isBatchEditing = wasBatchEditing
        lastRenderSpliceStorageDuration = ContinuousClock.now - start
        renderPresentationRevision = textView.storageEditRevision
        for edit in splice.storageEdits { recordRenderedTextEdit(edit.range, replacement: edit.replacement.string) }
        adoptRenderPresentationState(changedCode: splice.editsCodeBlock)
        // TextKit shifts every text element it cached after an edit: once that is slow, purge them when changes stop.
        if storage.length >= highlightProvisionalThreshold,
           elementCachePurgeTask != nil || lastRenderSpliceStorageDuration > elementCachePurgeTrigger {
            scheduleElementCachePurge()
        }
        return nil
    }

    /// Sets, from the presentation, what a full render sets from its result:
    /// decorations, photos, the raw block's bookkeeping.
    private func adoptRenderPresentationState(changedCode: Bool) {
        guard let presentation = renderPresentation else { return }
        let panels = presentation.codeBlockPanels
        if changedCode || textView.codeBlockPanels != panels {
            textView.codeBlockPanels = panels
            if !changedCode, let blocks = CodeBlockCopyText.repositioning(textView.codeCopyBlocks, to: panels) {
                textView.codeCopyBlocks = blocks
            } else if let storage = textView.textStorage {
                textView.codeCopyBlocks = CodeBlockCopyText.blocks(from: storage.string, codeBlockRanges: presentation.codeBlockRanges)
            }
        }
        let bars = presentation.blockquoteBars
        if !Self.sameBars(textView.blockquoteBars, bars) { textView.blockquoteBars = bars }
        let tables = presentation.tableLayouts
        if !tables.isEmpty || !textView.tableLayouts.isEmpty { textView.tableLayouts = tables }
        if renderTaskItems != presentation.taskItems { renderTaskItems = presentation.taskItems }
        renderedLinks = presentation.links
        headingSourceStarts = presentation.headingSourceStarts
        renderedImageSources = presentation.images.filter { $0.rendering != .source }.map(\.reference.sourceRange)
        renderedImages = presentation.placeholderImages
        proseTail = nil
        rawEditingBlockRange = presentation.rawBlock
        editingBlockRenderedStart = presentation.rawBlockRenderedStart
    }

    private static func sameBars(_ a: [MarkdownRenderer.BlockquoteBar], _ b: [MarkdownRenderer.BlockquoteBar]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.range == $1.range && $0.nestingLevel == $1.nestingLevel }
    }

    private static func sameTables(_ a: [MarkdownRenderer.TableLayout], _ b: [MarkdownRenderer.TableLayout]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
            $0.sourceRange == $1.sourceRange && $0.fullRange == $1.fullRange && $0.headerRange == $1.headerRange && $0.rowRanges == $1.rowRanges
        }
    }

    /// The first difference between Render's state and a full render of the
    /// source shown with the same raw block, or nil: the presentation (map,
    /// task items, decorations, facts), the storage (with its photos),
    /// decorations, photos, raw block, and the text `textDidChange` compares
    /// with. Nil outside Render or without a presentation (tests, and
    /// `TORREY_RENDER_VERIFY_SPLICE=1` after every splice).
    func renderSpliceMismatch() -> String? {
        guard mode == .render, let presentation = renderPresentation, let source = originalTextBeforeRender,
              let storage = textView.textStorage else { return nil }
        guard renderPresentationIsCurrent() else { return "presentation not current" }
        guard (presentation.source as NSString).isEqual(to: source) else { return "presentation source" }
        let rawBlock = showSyntaxForActiveBlock ? activeEditingBlockRange : nil
        guard presentation.rawBlock == rawBlock else {
            return "raw block \(String(describing: presentation.rawBlock)) vs \(String(describing: rawBlock))"
        }
        let (expected, result) = RenderPresentation.rendering(
            source, rawBlock: rawBlock, blockImages: presentation.blockImages, renderer: renderer,
            stableLinkResolver: renderProviderRevision != nil
        ) { [self] in renderImageRendering($0) }
        if let difference = RenderPresentation.difference(presentation, from: expected) { return "presentation: \(difference)" }
        let display = NSMutableAttributedString(attributedString: result.attributedString)
        let photos = result.images.filter { $0.rendering == .placeholder }
        if compactsImages {
            addCompactPhotos(photos, to: display, width: compactLayoutWidth)
        } else {
            addPhotos(photos, to: display, width: imageLayoutWidth)
        }
        if let difference = RenderPresentation.difference(NSAttributedString(attributedString: storage), display) {
            return "storage: \(difference)"
        }
        if rawEditingBlockRange != rawBlock { return "rawEditingBlockRange" }
        if editingBlockRenderedStart != expected.rawBlockRenderedStart { return "editingBlockRenderedStart" }
        if renderedLinks != result.links || headingSourceStarts != result.headingSourceStarts { return "navigation" }
        if renderedImageSources != result.images.filter({ $0.rendering != .source }).map(\.reference.sourceRange) { return "image sources" }
        if renderTaskItems != result.taskItems { return "task items" }
        if textView.codeBlockPanels != result.codeBlockPanels { return "code blocks" }
        if !Self.sameBars(textView.blockquoteBars, result.blockquoteBars) { return "quote bars" }
        if !Self.sameTables(textView.tableLayouts, result.tableLayouts) { return "tables" }
        if textView.codeCopyBlocks != CodeBlockCopyText.blocks(from: result.attributedString.string, codeBlockRanges: result.codeBlockRanges) {
            return "code copy blocks"
        }
        if renderedImages.map({ [$0.range, $0.reference.sourceRange] }) != photos.map({ [$0.range, $0.reference.sourceRange] }) {
            return "rendered images"
        }
        if !(lastRenderedText as NSString).isEqual(to: storage.string) { return "last rendered text" }
        return nil
    }

    /// Whether Render's presentation describes the storage now (tests).
    var renderPresentationIsCurrentForTests: Bool { renderPresentationIsCurrent() }
    /// Whether Render's presentation lets splices update it (tests).
    var renderPresentationIsAuthoritativeForTests: Bool { renderPresentation?.isAuthoritative ?? false }

    /// Render's own bookkeeping, for comparing two editors (tests): task
    /// items, the raw block's, photos, the text `textDidChange` compares with,
    /// and map answers both ways (every position below 4000 code units, else
    /// a sample).
    func renderStateForTests() -> [String] {
        guard mode == .render, let textView else { return [] }
        var state = ["tasks \(renderTaskItems.map { "\($0.checkboxRange) \($0.originalRange) \($0.isChecked)" })",
                     "raw \(String(describing: rawEditingBlockRange)) at \(editingBlockRenderedStart) active \(String(describing: activeEditingBlockRange))",
                     "images \(renderedImages.map { "\($0.range) \($0.reference.sourceRange)" })",
                     "last \((lastRenderedText as NSString).hash) \((lastRenderedText as NSString).length)"]
        let sourceLength = (text as NSString).length, displayLength = textView.textStorage?.length ?? 0
        let step = max(1, max(sourceLength, displayLength) / 4000)
        state.append("rendered " + stride(from: 0, through: sourceLength, by: step).map { "\(renderedPosition(fromSource: $0))" }.joined(separator: ","))
        state.append("source " + stride(from: 0, through: displayLength, by: step).map {
            "\(sourcePosition(fromRendered: $0)):\(currentPositionMap?.sourcePosition(fromRendered: $0, upstream: true) ?? -1)"
        }.joined(separator: ","))
        return state
    }

    /// Toggles Render's `index`th task item's checkbox, as clicking it does (tests).
    func toggleRenderCheckbox(at index: Int) {
        let items = renderTaskItems
        guard mode == .render, items.indices.contains(index) else { return }
        toggleRenderCheckbox(items[index])
    }
}
#endif
