//
//  MacEditorViewController+Render.swift
//  TorreyEditor
//
//  Render-mode pipeline, checkbox/tag interaction, outline navigation, and position mapping.
//

#if os(macOS)
import AppKit
import Torrey

extension MacEditorViewController {

    func currentEditingBlock(in source: String, at position: Int) -> NSRange? {
        var fences: [FencedCodeBlock]?
        var frontmatter: NSRange?
        if mode == .render {
            if recognizesFrontmatter, frontmatterPresentation != .source {
                frontmatter = MarkdownFrontmatter.prefixRange(in: source)
                if frontmatterPresentation == .expanded, isEditable,
                   let line = MarkdownFrontmatter.editingLine(in: source, at: position, prefix: frontmatter) {
                    return line
                }
                if let frontmatter, position < NSMaxRange(frontmatter) { return nil }
            }
            let bodyStart = frontmatter.map(NSMaxRange) ?? 0
            let matchesStored = originalTextBeforeRender.map { stored in
                source.utf8.withContiguousStorageIfAvailable { incoming in
                    stored.utf8.withContiguousStorageIfAvailable { cached in
                        guard incoming.count == cached.count else { return false }
                        guard incoming.count > 0, incoming.baseAddress != cached.baseAddress else { return true }
                        return memcmp(incoming.baseAddress!, cached.baseAddress!, incoming.count) == 0
                    } ?? false
                } ?? false
            } ?? false
            if matchesStored, let stored = originalTextBeforeRender {
                if let tail = proseTail, position >= tail.sourceStart {
                    return tail.editingBlock(at: position)
                }
                if cachedRenderFences?.bodyStart != bodyStart {
                    cachedRenderFences = (bodyStart, FencedCodeBlock.blocks(in: stored as NSString, startingAt: bodyStart))
                    renderFenceIndexBuildCount += 1
                }
                fences = cachedRenderFences?.blocks
            } else {
                fences = FencedCodeBlock.blocks(in: source as NSString, startingAt: bodyStart)
            }
        }
        guard mode == .lists else {
            let blockPosition: Int
            if mode == .render,
               let opening = MarkdownEditing.openingFenceLocation(in: source, at: position, startingAt: frontmatter.map(NSMaxRange) ?? 0) {
                // Keep the entire code fence raw, even when its body contains blank lines.
                blockPosition = opening
            } else {
                // The final empty line belongs outside the preceding block.
                if mode == .render, position == source.utf16.count, source.last?.isNewline == true { return nil }
                blockPosition = position
            }
            let block = MarkdownBlock.editingBlock(in: source, at: blockPosition, fencedBlocks: fences,
                                                   scope: mode == .render ? .line : .block)
            return MarkdownFrontmatter.bodyEditingBlock(block, after: frontmatter)
        }
        guard textView.listsEditing else { return nil }
        let document = listDocument(for: source)
        return document.row(atSourceLocation: position).map { document.rows[$0].range }
            ?? NSRange(location: (source as NSString).length, length: 0)
    }


    // MARK: - Render Checkbox Interaction

    /// Padding (points) added symmetrically around each checkbox glyph's
    /// resolved rect before hit-testing a click. Small and deliberate: a
    /// well-aimed click near the glyph's edge still registers, but this
    /// stays far short of covering the task's text or the line's leading
    /// indent. See `CheckboxHitTest.swift` for why this uses geometry rather
    /// than a character-index test.
    static let checkboxClickPadding: CGFloat = 4

    /// Resolves the on-screen rect for every current render-mode task
    /// item's checkbox glyph, in `textView`'s own coordinate space (matching
    /// mouse events converted into the view). Items whose fragment isn't
    /// laid out yet are silently skipped — `boundingRect(for:)` already
    /// bounds its own `ensureLayout` call to just that item's narrow
    /// `checkboxRange`, so this stays cheap regardless of document size.
    func checkboxHitRegions(in visibleRange: NSRange? = nil) -> [CheckboxHitRegion] {
        renderTaskItems.compactMap { item in
            if let visibleRange, NSIntersectionRange(item.checkboxRange, visibleRange).length == 0 { return nil }
            let glyph = NSRange(location: item.checkboxRange.location, length: 1)
            guard let rect = textView.boundingRect(for: glyph) else { return nil }
            return CheckboxHitRegion(item: item, rect: rect)
        }
    }

    func taskItem(atRenderPoint point: NSPoint) -> MarkdownRenderer.TaskItem? {
        guard mode == .render, isEditable, !textView.hasMarkedText() else { return nil }
        return CheckboxHitTester.hitTest(at: point, regions: checkboxHitRegions(), padding: Self.checkboxClickPadding)
    }

    /// Toggles only the task marker under a point, retaining the editor selection.
    @discardableResult
    func toggleRenderCheckbox(at point: NSPoint) -> Bool {
        guard let item = taskItem(atRenderPoint: point) else { return false }
        return toggleRenderCheckbox(item)
    }

    @discardableResult
    func toggleRenderCheckbox(_ item: MarkdownRenderer.TaskItem) -> Bool {
        let source = text as NSString
        guard NSMaxRange(item.originalRange) <= source.length else { return false }
        let prefix = source.substring(with: item.originalRange) as NSString
        let marker = prefix.range(of: item.isChecked ? "[x]" : "[ ]", options: .caseInsensitive)
        guard marker.location != NSNotFound else { return false }
        let range = NSRange(location: item.originalRange.location + marker.location, length: marker.length)
        let selection = sourceRange(fromRendered: textView.selectedRange())
        applyFormattingChange(.init(range: range, replacement: item.isChecked ? "[ ]" : "[x]"),
                              selection: selection, name: "Toggle Checkbox")
        return true
    }

    /// Width changes re-render tables at most this often, then once more at the final width.
    private static let tableWidthRenderInterval: Duration = .milliseconds(150)

    /// Re-renders for a new width that changes some table's layout,
    /// coalesced for every width change (live resize, sidebar toggles,
    /// zoom and full-screen animations alike): a render now if none ran in
    /// the last `tableWidthRenderInterval` (so the first is never delayed),
    /// otherwise one when the interval has passed. Each render reads the
    /// width current when it runs and rechecks `changesLayout`, so the last
    /// one always lays out at the final width; in between, a table may show
    /// its previous width's layout for up to the interval.
    func refreshTablesForWidthChange() {
        guard tableWidthRenderTask == nil else { return }
        let elapsed = lastTableWidthRender.map { ContinuousClock.now - $0 } ?? Self.tableWidthRenderInterval
        let wait = Self.tableWidthRenderInterval - elapsed
        guard wait > .zero else {
            lastTableWidthRender = .now
            refreshImages()
            return
        }
        tableWidthRenderTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            self.tableWidthRenderTask = nil
            guard self.mode == .render,
                  self.textView.tableLayouts.contains(where: { $0.changesLayout(atAvailableWidth: self.availableTableWidth) }) else { return }
            self.lastTableWidthRender = .now
            self.refreshImages()
        }
    }


    func findBarVisibilityChanged(_ visible: Bool) {
        guard visible != isFindBarShown else { return }
        isFindBarShown = visible
        // The format bar keeps clear of the find bar.
        scheduleSelectionFormatBarUpdate()
        if mode == .render, isViewLoaded,
           textView.tableLayouts.contains(where: { $0.isWrapped || ($0.requiredWidth != nil && !$0.isGrid) }) {
            refreshImages()
        }
    }


    /// Source ranges whose tables Render shows as text instead of wrapped
    /// (`MarkdownRenderer.expandedTableRanges`): every table while Find is
    /// shown; otherwise the selection (collapsed or ranged), and, when the
    /// active block's syntax is hidden, the caret's block. A table therefore
    /// collapses only once the selection is entirely outside it. (With the
    /// syntax shown, the caret's block is raw Markdown already.)
    func expandedTableRanges(rawBlock: NSRange?) -> [NSRange] {
        guard mode == .render else { return [] }
        if isFindBarShown { return [NSRange(location: 0, length: (text as NSString).length)] }
        var ranges: [NSRange] = []
        if let selection = expansionSelection { ranges.append(selection) }
        if rawBlock == nil, !showSyntaxForActiveBlock, let block = activeEditingBlockRange { ranges.append(block) }
        return ranges
    }

    /// Whether the displayed tables disagree with `expandedTableRanges`: a
    /// wrapped table that should now show as text, or a table shown as text
    /// for expansion that nothing reaches any more.
    func tableExpansionIsStale() -> Bool {
        guard mode == .render, !isFindBarShown else { return false }
        let ranges = expandedTableRanges(rawBlock: showSyntaxForActiveBlock ? activeEditingBlockRange : nil)
        func reached(_ table: NSRange) -> Bool {
            ranges.contains { MarkdownRenderer.expandedRange($0, reachesTable: table) }
        }
        return textView.tableLayouts.contains { layout in
            (layout.isWrapped && reached(layout.sourceRange))
                || (!layout.isWrapped && !layout.isGrid && layout.requiredWidth != nil && !reached(layout.sourceRange))
        }
    }

    /// Puts the caret in a wrapped table that was clicked, at the end of the
    /// clicked cell's content (the table's start between cells), showing the
    /// table as text: raw Markdown with the active block's syntax shown,
    /// the fallback display without.
    func placeCaret(inWrappedTable layout: MarkdownRenderer.TableLayout, cell: WrappedTableLayout.Cell?) {
        var location = layout.sourceRange.location
        if let cell, cell.sourceRange.location != NSNotFound { location = NSMaxRange(cell.sourceRange) }
        placeRenderCaret(at: location)
    }

    /// The block a Backspace revealed (`headingReveal`) while `selection`
    /// touches it: a caret in it, or a range intersecting it. A range that
    /// starts or ends in the heading keeps it raw, so its ends stay exact.
    func revealedBlock(touching selection: NSRange, in source: String) -> NSRange? {
        guard mode == .render, let start = headingReveal?.blockStart,
              let block = currentEditingBlock(in: source, at: start), block.location == start else { return nil }
        let touches = selection.length > 0 ? NSIntersectionRange(selection, block).length > 0
            : currentEditingBlock(in: source, at: selection.location) == block
        return touches ? block : nil
    }

    /// Reveals the block at a known source position before placing the caret.
    func placeRenderCaret(at location: Int) {
        guard mode == .render, let source = originalTextBeforeRender else { return }
        let location = min(max(0, location), (source as NSString).length)
        activeEditingBlockRange = currentEditingBlock(in: source, at: location)
        expansionSelection = NSRange(location: location, length: 0)
        isBatchEditing = true
        reRender(source: source)
        let target = min(max(0, renderedPosition(fromSource: location)), textView.string.utf16.count)
        textView.setSelectedRange(NSRange(location: target, length: 0))
        isBatchEditing = false
        textView.window?.makeFirstResponder(textView)
        reportCaretPosition()
        updateTableContext()
    }

    /// Guards collapsed wrapped tables against edits through a neighbouring
    /// position. Rule: an edit whose source range `edit` touches a collapsed
    /// table — overlaps it, removes the character directly before or after
    /// it (such as the line break between it and the line above or below),
    /// or inserts at its first or last position — writes nothing; the caret
    /// moves into the table instead (to its start when the edit was before
    /// or at its start, else to its end), which shows the table as text, and
    /// the next keystroke edits it with normal semantics. The one edit let
    /// through is replacing a range selection that covers the whole table.
    /// Returns whether the edit was turned into that caret move.
    func guardCollapsedTable(against edit: NSRange) -> Bool {
        guard mode == .render else { return false }
        let selection = textView.selectedRange()
        for layout in textView.tableLayouts where layout.isWrapped {
            let table = layout.sourceRange
            let touches = NSIntersectionRange(edit, table).length > 0
                || NSMaxRange(edit) == table.location || edit.location == NSMaxRange(table)
                || (edit.length == 0 && edit.location >= table.location && edit.location <= NSMaxRange(table))
            guard touches else { continue }
            if selection.length > 0, edit.location <= table.location, NSMaxRange(edit) >= NSMaxRange(table) { return false }
            let toStart: Bool
            if NSMaxRange(edit) <= table.location { toStart = true }
            else if edit.location >= NSMaxRange(table) { toStart = false }
            else { toStart = selection.location <= layout.fullRange.location }
            placeRenderCaret(at: toStart ? table.location : NSMaxRange(table))
            return true
        }
        return false
    }

    /// The width a Render-mode table may take in tab-location space: the
    /// text container's width less its line fragment padding on both sides.
    var availableTableWidth: CGFloat {
        let padding = textView.textContainer?.lineFragmentPadding ?? 0
        return max(80, scrollView.contentSize.width - 2 * textView.textContainerInset.width) - 2 * padding
    }

    /// The filename a `.compact` attachment's help names: the destination's last component.
    static func compactImageFilename(_ reference: MarkdownImageReference) -> String {
        var destination = reference.destination
        if reference.syntax == .standard { destination = destination.removingPercentEncoding ?? destination }
        return (destination as NSString).lastPathComponent
    }

    /// The label `.compact` shows for `reference`: the host's, else the default.
    func compactLabel(for reference: MarkdownImageReference) -> String {
        if let label = compactImageLabel?(reference)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        return ImagePresentation.defaultCompactLabel(for: reference)
    }

    /// A `.compact` photo's glyph and label color: the theme's text color, dimmed, resolved
    /// under the current appearance (call it while drawing).
    nonisolated static func compactImageColor(_ textColor: NSColor) -> NSColor {
        (textColor.usingColorSpace(.sRGB) ?? textColor).withAlphaComponent(0.62)
    }

    /// The hairline around a `.compact` thumbnail, so a white photo shows on a white page:
    /// the theme's text color, faint, resolved under the current appearance (call it while
    /// drawing).
    nonisolated static func compactThumbnailBorderColor(_ textColor: NSColor) -> NSColor {
        (textColor.usingColorSpace(.sRGB) ?? textColor).withAlphaComponent(0.2)
    }

    /// What VoiceOver reads for a `.compact` attachment: "Photo" and its label.
    static func compactAccessibilityName(_ label: String) -> String {
        label.compare("Photo", options: [.caseInsensitive]) == .orderedSame ? "Photo" : "Photo, " + label
    }

    /// The widest a `.compact` attachment grows before its label truncates.
    static let compactImageMaxWidth: CGFloat = 360

    /// The width the paragraph at `location` takes from a line of the `column`: its
    /// leading indent and its tail indent.
    static func lineIndents(in text: NSAttributedString, at location: Int, column: CGFloat) -> CGFloat {
        guard location < text.length,
              let style = text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle else { return 0 }
        let lead = max(style.firstLineHeadIndent, style.headIndent)
        let tail = style.tailIndent < 0 ? -style.tailIndent : style.tailIndent > 0 ? max(0, column - style.tailIndent) : 0
        return max(0, lead) + tail
    }


    @discardableResult
    func addCompactPhotos(_ images: [MarkdownRenderer.RenderedImage], to styledText: NSMutableAttributedString,
                          width: CGFloat) -> (needed: CGFloat, clamped: Bool) {
        var needed: CGFloat = 0
        var clamped = false
        for image in images {
            // A line of text: the paragraph keeps its rendered style and no photo spacing.
            // Its line is the column less the paragraph's indents (a quote, a list item).
            let indents = Self.lineIndents(in: styledText, at: image.range.location, column: width)
            let (attachment, natural) = compactImageAttachment(for: image.reference, photo: loadImage(for: image.reference),
                                                               in: styledText, at: image.range.location,
                                                               maxWidth: max(1, width - indents - 1))
            let wanted = min(natural, Self.compactImageMaxWidth)
            needed = max(needed, wanted + indents + 1)
            if attachment.bounds.width < wanted - 0.5 { clamped = true }
            styledText.addAttribute(.attachment, value: attachment, range: image.range)
            styledText.addAttribute(.toolTip, value: Self.compactImageFilename(image.reference), range: image.range)
        }
        return (needed, clamped)
    }

    /// A `.compact` photo: a square slot as tall as a line of the line's font, then its label
    /// in that font, slightly smaller, in the theme's text color dimmed, on a transparent
    /// ground so the selection highlight shows through. The slot holds `photo`'s thumbnail
    /// (aspect fill, rounded, with a faint hairline), or the photo glyph centred when there
    /// is none; it is the same size either way, so nothing moves when the image arrives.
    /// Exactly a line of that font tall, sitting on the baseline, so the line's height never
    /// changes; at most `compactImageMaxWidth` and `maxWidth` wide. Returns the attachment
    /// and the width it takes with its whole label.
    private func compactImageAttachment(for reference: MarkdownImageReference, photo: NSImage?, in text: NSAttributedString,
                                        at location: Int, maxWidth: CGFloat) -> (NSTextAttachment, CGFloat) {
        let lineFont = (location < text.length ? text.attribute(.font, at: location, effectiveRange: nil) as? NSFont : nil)
            ?? textView.font ?? NSFont.systemFont(ofSize: fontSize)
        let labelFont = NSFontManager.shared.convert(lineFont, toSize: max(6, (lineFont.pointSize * 0.92).rounded()))
        let textColor = renderer.style.textColor
        let label = compactLabel(for: reference)
        let ascender = lineFont.ascender, descender = lineFont.descender
        let height = max(1, ascender - descender)
        let slot = height
        let symbolPointSize = NSImage.SymbolConfiguration(pointSize: labelFont.pointSize, weight: .regular)
        let symbolSize = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolPointSize)?.size ?? NSSize(width: labelFont.pointSize, height: labelFont.pointSize)
        let gap = (labelFont.pointSize * 0.35).rounded()
        let labelAttributes: [NSAttributedString.Key: Any] = [.font: labelFont]
        let labelWidth = ceil((label as NSString).size(withAttributes: labelAttributes).width)
        let available = max(1, min(maxWidth, Self.compactImageMaxWidth))
        // The label shows only with room for a few of its characters; otherwise the slot alone.
        let fewCharacters = ceil(("Ab\u{2026}" as NSString).size(withAttributes: labelAttributes).width)
        let showsLabel = available - slot - gap - 2 >= fewCharacters
        let width = showsLabel ? min(available, slot + gap + labelWidth + 2) : min(available, slot)
        let size = NSSize(width: max(1, width), height: height)
        // The slot scales down, centred on the line, when even it is wider than the line.
        let side = min(slot, size.width)
        let slotRect = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        // Twice the slot's size, or the window's backing scale when that is larger.
        let scale = max(2, textView.window?.backingScaleFactor ?? 2)
        let thumbnail = photo.flatMap { compactThumbnails.thumbnail(of: $0, pixels: Int(ceil(slot * scale))) }
        let glyphScale = min(1, side / max(1, symbolSize.width), side / max(1, symbolSize.height))
        let glyphSize = NSSize(width: symbolSize.width * glyphScale, height: symbolSize.height * glyphScale)
        let labelX = slot + gap
        // Colors resolve when the image is drawn, under the appearance drawing it.
        let image = NSImage(size: size, flipped: false) { _ in
            let color = Self.compactImageColor(textColor)
            if let thumbnail {
                let radius = (side * 0.18).rounded()
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: slotRect, xRadius: radius, yRadius: radius).addClip()
                if let context = NSGraphicsContext.current?.cgContext {
                    context.interpolationQuality = .high
                    context.draw(thumbnail, in: slotRect)
                }
                NSGraphicsContext.restoreGraphicsState()
                // One device pixel, whatever the scale of the screen drawing it.
                let deviceScale = NSGraphicsContext.current.map {
                    abs($0.cgContext.convertToDeviceSpace(CGSize(width: 1, height: 1)).width)
                } ?? scale
                let hairline = 1 / max(1, deviceScale)
                let border = NSBezierPath(roundedRect: slotRect.insetBy(dx: hairline / 2, dy: hairline / 2),
                                          xRadius: max(0, radius - hairline / 2), yRadius: max(0, radius - hairline / 2))
                border.lineWidth = hairline
                Self.compactThumbnailBorderColor(textColor).setStroke()
                border.stroke()
            } else if let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolPointSize.applying(NSImage.SymbolConfiguration(paletteColors: [color]))) {
                symbol.draw(in: NSRect(x: slotRect.midX - glyphSize.width / 2, y: slotRect.midY - glyphSize.height / 2,
                                       width: glyphSize.width, height: glyphSize.height))
            }
            guard showsLabel else { return true }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            var attributes = labelAttributes
            attributes[.foregroundColor] = color
            attributes[.paragraphStyle] = paragraph
            // One line, truncated at the tail, its baseline on the line's.
            let lineHeight = ceil(labelFont.ascender - labelFont.descender + labelFont.leading) + 1
            let top = -descender + labelFont.ascender
            (label as NSString).draw(in: NSRect(x: labelX, y: top - lineHeight, width: max(0, size.width - labelX), height: lineHeight),
                                     withAttributes: attributes)
            return true
        }
        // Never reuse a drawing made under another appearance.
        image.cacheMode = .never
        image.accessibilityDescription = Self.compactAccessibilityName(label)
        let attachment = CompactImageAttachment()
        attachment.showsLabel = showsLabel
        attachment.showsThumbnail = thumbnail != nil
        attachment.slotRect = slotRect
        attachment.labelX = labelX
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: descender, width: size.width, height: height)
        return (attachment, slot + gap + labelWidth + 2)
    }

    /// A `.compact` photo's attachment, and where its parts are drawn.
    final class CompactImageAttachment: NSTextAttachment {
        /// False when only the slot fits.
        nonisolated(unsafe) var showsLabel = true
        /// Whether the slot shows the photo's thumbnail rather than the glyph.
        nonisolated(unsafe) var showsThumbnail = false
        /// The slot, in the attachment image's coordinates.
        nonisolated(unsafe) var slotRect = NSRect.zero
        /// Where the label starts, in the attachment image's coordinates.
        nonisolated(unsafe) var labelX: CGFloat = 0
    }

    /// Re-render the source Markdown and update the text view.
    /// The active block is left raw only when `showSyntaxForActiveBlock` is enabled.
    /// Returns the new PositionMap for cursor restoration.
    @discardableResult
    func reRender(source: String, notifyChange: Bool = true) -> PositionMap {
        trailingTagInput?.removeFromSuperview()
        textView.cancelCheckboxInteraction()
        renderedCodeCaret = nil
        textView.cancelPhotoInteraction()
        let rawBlock: NSRange?
        var revealEnded = false
        if mode == .lists {
            rawBlock = textView.listsEditing ? activeEditingBlockRange : nil
        } else if showSyntaxForActiveBlock {
            headingReveal = nil
            rawBlock = activeEditingBlockRange
        } else if let reveal = headingReveal, let selection = expansionSelection,
                  MarkdownEditing.changeStaysInLine(from: reveal.source, to: source, lineStart: reveal.blockStart),
                  let block = revealedBlock(touching: selection, in: source) {
            headingReveal?.source = source
            rawBlock = block
        } else {
            revealEnded = headingReveal != nil
            headingReveal = nil
            rawBlock = findRevealBlockRange
        }
        renderer.recognizesFootnotes = recognizesFootnotes && mode == .render
        renderer.appearance = isViewLoaded ? view.appearance : nil
        renderer.frontmatterPresentation = mode == .render ? frontmatterPresentation : .source
        renderer.availableTableWidth = availableTableWidth
        renderer.expandedTableRanges = expandedTableRanges(rawBlock: rawBlock)
        if mode == .render { renderCount += 1 }
        let blockImages = imagesEnabled && mode == .render
        var renderResult = renderer.render(source, editingBlockRange: rawBlock, blockImages: blockImages,
                                           imageRendering: renderImageRendering)
        renderedImages = renderResult.images.filter { $0.rendering == .placeholder }
        renderedLinks = mode == .render ? renderResult.links : []
        headingSourceStarts = mode == .render ? renderResult.headingSourceStarts : [:]
        // Opaque only where the text shows a marker or an attachment, not the Markdown as written.
        renderedImageSources = renderResult.images.filter { $0.rendering != .source }.map(\.reference.sourceRange)
        if mode == .lists {
            // A full render leaves nothing provisional to replace.
            cancelListsRendering()
            let document = listDocument(for: source)
            let style = MacListsRenderer.RowStyle(fontSize: fontSize, fontFamily: fontFamily)
            let display = MacListsRenderer.compact(renderResult, document: document, style: style)
            listsPresentation = MacListsPresentation(source: source, document: document, full: renderResult, display: display,
                                                     rawBlock: rawBlock,
                                                     recognizesFrontmatter: renderer.recognizesFrontmatter,
                                                     recognizesObsidianEmbeds: renderer.recognizesObsidianEmbeds)
            listsRowStyle = style
            listsFullRenderCount += 1
            renderResult = display
            textView.listRowHeight = MacListsRenderer.rowHeight(fontSize: fontSize)
            textView.listRowLineHeight = MacListsRenderer.lineHeight(fontSize: fontSize, fontFamily: fontFamily)
            updateTextContainerInset()
        } else {
            listsPresentation = nil
            listsRowStyle = nil
        }
        let styledText = NSMutableAttributedString(attributedString: renderResult.attributedString)
        let width = max(80, scrollView.contentSize.width - 2 * textView.textContainerInset.width)
        imageLayoutWidth = width
        compactLayoutWidth = compactFragmentWidth
        compactWidthNeeded = 0
        compactClamped = false
        compactThumbnails.beginRender()
        if compactsImages && mode == .render {
            (compactWidthNeeded, compactClamped) = addCompactPhotos(renderedImages, to: styledText, width: compactLayoutWidth)
        } else {
            addPhotos(renderedImages, to: styledText, width: width)
        }
        // The text at the top of the viewport, found again through the source
        // (see `performWithoutScrolling`): the new display maps it as
        // `renderedPosition(fromSource:)` will once the state below is set.
        let newMap = renderResult.positionMap
        let rawStart = rawBlock.map { newMap.renderedPosition(fromSource: $0.location) }
        let mapping = mode == .lists ? nil : MacEditorTextView.ViewportMapping(
            toSource: { [unowned self] in sourcePosition(fromRendered: $0) },
            fromSource: { source in
                if let rawBlock, let rawStart, source >= rawBlock.location, source <= NSMaxRange(rawBlock) {
                    return rawStart + (source - rawBlock.location)
                }
                return newMap.renderedPosition(fromSource: source)
            })
        let wasBatchEditing = isBatchEditing
        if mode == .render { isBatchEditing = true }
        syncTrailingCodeBlockTypingAttributes(panels: renderResult.codeBlockPanels, length: styledText.length)
        textView.performWithoutScrolling(mapping: mapping) {
            textView.textStorage?.beginEditing()
            if legacyFullPaths, mode != .lists {
                textView.textStorage?.setAttributedString(styledText)
            } else if let storage = textView.textStorage {
                // Render replaces only what the new display changes, so TextKit
                // keeps the layout of every other paragraph. A composition's
                // marked range belongs to the whole replacement.
                var range = NSRange(location: 0, length: storage.length)
                var replacement: NSAttributedString? = styledText
                if mode == .render, !textView.hasMarkedText() {
                    if let delta = AttributedStringDelta(from: storage, to: styledText) {
                        range = delta.range
                        replacement = styledText.attributedSubstring(from: delta.replacement)
                    } else {
                        replacement = nil
                    }
                }
                // Replacing every run of the last display at once is quadratic
                // in the runs (seconds at 2 MB); deleting, then inserting, is linear.
                if let replacement { MacListsRenderer.replace(range, of: storage, with: replacement) }
            }
            textView.textStorage?.endEditing()
        }
        isBatchEditing = wasBatchEditing
        if notifyChange { notifyNativeTextChanged() }
        lastRenderedText = textView.string
        renderTaskItems = renderResult.taskItems
        renderPresentation = nil
        if mode == .render, renderSplicesEnabled, !legacyFullPaths, allowsRenderSplicing,
           headingReveal == nil, findRevealBlockRange == nil {
            var presentation = RenderPresentation(source: source, result: renderResult, rawBlock: rawBlock,
                                                  blockImages: blockImages, renderer: renderer,
                                                  stableLinkResolver: renderProviderRevision != nil)
            presentation.allowsLineStructureChanges = renderLineStructureSplices
            renderPresentation = presentation
            renderPresentationKey = renderStylingKey()
            renderPresentationRevision = textView.storageEditRevision
            renderPresentationSourceRevision = listsSourceRevision
        }
        currentPositionMap = mode == .lists || renderPresentation != nil ? nil : renderResult.positionMap
        textView.codeBlockPanels = renderResult.codeBlockPanels
        textView.blockquoteBars = renderResult.blockquoteBars
        textView.frontmatterTagRanges = renderResult.frontmatterTagRanges
        textView.frontmatterRuleRanges = renderResult.frontmatterRuleRanges
        textView.tableLayouts = renderResult.tableLayouts
        textView.codeCopyBlocks = CodeBlockCopyText.blocks(
            from: renderResult.attributedString.string,
            codeBlockRanges: renderResult.codeBlockRanges
        )

        if mode == .lists, let rawBlock {
            let document = listDocument(for: source)
            rawEditingBlockRange = document.row(atSourceLocation: rawBlock.location).map { document.rows[$0].contentRange } ?? rawBlock
        } else {
            rawEditingBlockRange = rawBlock
        }

        if let block = rawEditingBlockRange {
            editingBlockRenderedStart = renderResult.positionMap.renderedPosition(fromSource: block.location)
        } else {
            editingBlockRenderedStart = 0
        }

        if mode == .lists {
            lastListsRenderedText = textView.string
            textView.listRows = listsPresentation?.rows ?? []
        }
        proseTail = nil
        if mode == .render, !showsActiveBlockSyntax, !legacyFullPaths, !imagesEnabled,
           linkResolver == nil, let storage = textView.textStorage {
            proseTail = RenderProseTail(source: source, result: renderResult, renderer: renderer,
                                        storage: storage, revision: textView.storageEditRevision)
        }
        if onHoverLink != nil { scheduleLinkHoverRefresh() }
        if revealEnded { refreshFindHighlightsAfterRawBlockChange() }
        return renderResult.positionMap
    }

    /// Re-render after the menu toggle changes while preserving the source selection.
    func updateRenderSyntaxVisibility() {
        guard mode.usesRenderedText,
              textView != nil,
              let source = originalTextBeforeRender,
              currentPositionMap != nil else { return }

        let sourceSelection = sourceRange(fromRendered: textView.selectedRange())
        expansionSelection = sourceSelection
        if mode == .render { activeEditingBlockRange = currentEditingBlock(in: source, at: sourceSelection.location) }

        isBatchEditing = true
        if mode == .lists { renderLists(source: source, selection: sourceSelection.location) }
        else { reRender(source: source) }

        let renderedStart = renderedPosition(fromSource: sourceSelection.location)
        let renderedEnd = renderedPosition(
            fromSource: sourceSelection.location + sourceSelection.length
        )
        let textLength = (textView.string as NSString).length
        let clampedStart = min(max(0, renderedStart), textLength)
        let clampedEnd = min(max(clampedStart, renderedEnd), textLength)
        textView.setSelectedRange(NSRange(
            location: clampedStart,
            length: clampedEnd - clampedStart
        ))
        isBatchEditing = false
    }

    // MARK: - Outline Navigation


    func tagHit(at point: CGPoint) -> FrontmatterTagLayout.Hit? {
        guard mode == .render, isEditable, !showSyntaxForActiveBlock, frontmatterPresentation == .expanded,
              !textView.hasMarkedText(), !textView.frontmatterTagRanges.isEmpty, let layout = textView.textLayoutManager else { return nil }
        let origin = textView.textContainerOrigin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return FrontmatterTagLayout.hit(at: local, tags: textView.frontmatterTagRanges, in: layout,
            text: textView.string as NSString, fontSize: textView.decorationBaseFontSize)
    }

    @objc func clickTagRow(_ click: NSClickGestureRecognizer) {
        let point = click.location(in: textView)
        switch tagHit(at: point) {
        case .label(let label):
            let menu = tagMenu(for: label, insertionOffset: textView.characterIndexForInsertion(at: point))
            menu.popUp(positioning: nil, at: point, in: textView)
        case .newTag(let frame):
            let origin = textView.textContainerOrigin
            showTrailingTagInput(in: frame.offsetBy(dx: origin.x, dy: origin.y))
        case nil: break
        }
    }

    private struct TagMenuCommand {
        let action: FrontmatterTagMenuAction
        let label: NSRange
        let offset: Int
        let revision: Int
    }

    func tagMenu(for label: NSRange, insertionOffset: Int) -> NSMenu {
        let menu = NSMenu()
        for action in FrontmatterTagMenuAction.allCases {
            let item = menu.addItem(withTitle: action.rawValue, action: #selector(performTagCommand(_:)), keyEquivalent: "")
            item.setAccessibilityIdentifier("frontmatterTag." + action.rawValue)
            item.target = self
            item.representedObject = TagMenuCommand(action: action, label: label, offset: insertionOffset, revision: sourceRevision)
        }
        return menu
    }

    @objc private func performTagCommand(_ item: NSMenuItem) {
        guard let command = item.representedObject as? TagMenuCommand, command.revision == sourceRevision,
              mode == .render, isEditable, !showSyntaxForActiveBlock, frontmatterPresentation == .expanded,
              !textView.hasMarkedText(), textView.frontmatterTagRanges.contains(command.label) else { return }
        textView.window?.makeFirstResponder(textView)
        if let selection = command.action.selection(for: command.label, insertionOffset: command.offset) {
            textView.setSelectedRange(selection)
        } else {
            do { applyTagEdit(try MarkdownFrontmatter.deletingTag(at: command.label, in: text)) }
            catch { NSSound.beep() }
        }
    }

    @discardableResult
    func showTrailingTagInput(in frame: CGRect) -> Bool {
        guard mode == .render, isEditable, !showSyntaxForActiveBlock, frontmatterPresentation == .expanded,
              let label = textView.frontmatterTagRanges.last, let storage = textView.textStorage,
              label.location < storage.length else { return false }
        let input = TrailingTagInput(frame: frame)
        let revision = sourceRevision
        input.commit = { [weak self] value in
            guard let self, self.sourceRevision == revision, self.mode == .render,
                  self.isEditable, !self.showSyntaxForActiveBlock, self.frontmatterPresentation == .expanded else { return true }
            do { self.applyTagEdit(try MarkdownFrontmatter.insertingTag(value, in: self.text)) }
            catch { NSSound.beep(); return false }
            return true
        }
        trailingTagInput?.removeFromSuperview()
        trailingTagInput = input
        input.present(in: textView, font: storage.attribute(.font, at: label.location, effectiveRange: nil) as? NSFont)
        return true
    }

    /// Begins a tag in the expanded Render editor and gives the bubble keyboard focus.
    public func beginFrontmatterTag() throws -> Bool {
        guard isEditable, recognizesFrontmatter, mode == .render, !showSyntaxForActiveBlock,
              isViewLoaded, textView.window != nil else { return false }
        settleComposition()
        let edit = try MarkdownFrontmatter.beginTag(in: text)
        setFrontmatterPresentation(.expanded, animated: false)
        applyTagEdit(edit)
        return true
    }

    private func applyTagEdit(_ edit: MarkdownFrontmatter.TagEdit) {
        if edit.range.length > 0 || !edit.replacement.isEmpty {
            applyFormattingChange(.init(range: edit.range, replacement: edit.replacement),
                                  selection: NSRange(location: edit.caret, length: 0), name: "Edit Tag")
        }
        goToSourceLocation(edit.caret)
    }

    func editTag(replacing range: NSRange, with string: String) -> Bool {
        guard mode == .render, !showSyntaxForActiveBlock, !textView.frontmatterTagRanges.isEmpty,
              !textView.hasMarkedText() else { return false }
        do {
            guard let edit = try MarkdownFrontmatter.editTag(in: text, labels: textView.frontmatterTagRanges,
                selection: textView.selectedRange(), replacing: range, with: string) else { return false }
            applyTagEdit(edit)
        } catch { NSSound.beep() }
        return true
    }

    /// Move the cursor to `location` (source coordinates) and scroll it
    /// visible. In Render mode the position maps through the PositionMap.
    public func goToSourceLocation(_ location: Int) {
        let target = mode.usesRenderedText ? renderedPosition(fromSource: location) : location
        // Source navigation can target the content side of a hidden heading marker,
        // or a cell inside a table placeholder. Reveal it to reach the exact offset.
        let headingStart = showSyntaxForActiveBlock ? headingSourceStarts[target] : nil
        if mode == .render, (headingStart.map { $0 != location } ?? false) || textView.tableLayouts.contains(where: {
            $0.isWrapped && location > $0.sourceRange.location && location < NSMaxRange($0.sourceRange)
        }) {
            placeRenderCaret(at: location)
            textView.scrollRangeToVisible(textView.selectedRange())
            return
        }
        let length = (textView.string as NSString).length
        let range = NSRange(location: min(max(0, target), length), length: 0)
        setMappedCaret(range, source: location)
        textView.scrollRangeToVisible(range)
        textView.window?.makeFirstResponder(activeEditorResponder)
    }

    // The last code line and the end of the hidden closing fence share a stop.
    func hiddenClosingFence(at rendered: Int) -> Range<Int>? {
        guard mode == .render, let map = currentPositionMap else { return nil }
        let start = map.sourcePosition(fromRendered: rendered, upstream: true)
        let end = map.sourcePosition(fromRendered: rendered)
        guard start < end else { return nil }
        // A selection can extend out of the block showing its raw syntax.
        // Only the source actually revealed in that block is exempt.
        let hiddenRange = NSRange(location: start, length: end - start)
        if let raw = rawEditingBlockRange, NSIntersectionRange(raw, hiddenRange).length > 0 { return nil }
        // A zero-length panel represents an unclosed opener at EOF.
        if textView.codeBlockPanels.contains(where: { $0.range.length > 0 && NSMaxRange($0.range) == rendered }) {
            return start..<end
        }

        // Adjacent opening and closing lines have no displayed code or panel.
        // Both fences collapse into one stop. Only the closing line belongs
        // after a caret explicitly placed between them.
        guard end - start >= 7, let source = originalTextBeforeRender as NSString?, end <= source.length else { return nil }
        let hidden = source.substring(with: hiddenRange)
        guard let block = FencedCodeBlock(token: hidden as NSString), block.content.length == 0,
              let closing = block.closingLine else { return nil }
        return (start + closing.location)..<end
    }

    /// Keep the closing marker on its own line, after table and photo rules
    /// have adjusted the edit. A nil result needs no adjustment. An empty
    /// edit means the only selected character was a required separator.
    func protectingClosingFence(_ change: MarkdownEditing.Change, at rendered: Int,
                                in text: String) -> MarkdownEditing.Change? {
        let range = change.range
        guard let fence = hiddenClosingFence(at: rendered) else { return nil }
        let source = text as NSString
        let end = NSMaxRange(range)
        guard end <= source.length, fence.upperBound <= source.length else { return nil }

        // At an empty block's closing marker there is no hidden separator
        // yet. Reserve one even if the insertion ends in a newline. That
        // newline belongs to the code and the next keystroke goes after it.
        if fence.contains(range.location), range.length == 0, !change.replacement.isEmpty,
           range.location > 0, ![10, 13].contains(source.character(at: range.location)),
           [10, 13].contains(source.character(at: range.location - 1)) {
            var contentsEnd = 0
            source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: range.location - 1, length: 0))
            guard contentsEnd < range.location else { return nil }
            let separator = source.substring(with: NSRange(location: contentsEnd, length: range.location - contentsEnd))
            let caret = change.selectionAfter ?? NSRange(location: range.location + change.replacement.utf16.count, length: 0)
            return .init(range: range, replacement: change.replacement + separator, selectionAfter: caret)
        }
        guard range.location == fence.upperBound else { return nil }
        let next = change.replacement.utf16.first ?? (end < source.length ? source.character(at: end) : nil)
        let deleting = change.replacement.isEmpty
        let keepCaret = deleting && renderedCodeCaret?.source == fence.lowerBound
        var separator = ""
        if let next, next != 10, next != 13 {
            // Reuse the closing line's terminator, or the preceding one
            // at EOF. An empty block may display that preceding break.
            var start = 0, stop = 0, contentEnd = 0
            source.getLineStart(&start, end: &stop, contentsEnd: &contentEnd,
                                for: NSRange(location: range.location - 1, length: 0))
            if stop == contentEnd, start > 0 {
                source.getLineStart(nil, end: &stop, contentsEnd: &contentEnd,
                                    for: NSRange(location: start - 1, length: 0))
            }
            guard stop > contentEnd else { return nil }
            separator = source.substring(with: NSRange(location: contentEnd, length: stop - contentEnd))
            if deleting, end == stop {
                return .init(range: NSRange(location: range.location, length: 0), replacement: "")
            }
        } else if !keepCaret {
            return nil
        }
        let caret = keepCaret ? NSRange(location: fence.lowerBound, length: 0)
            : change.selectionAfter.map { NSRange(location: $0.location + separator.utf16.count, length: $0.length) }
        return .init(range: range, replacement: separator + change.replacement, selectionAfter: caret)
    }

    func setMappedCaret(_ range: NSRange, source location: Int) {
        reportingCaretOnce {
            renderedCodeCaret = nil
            textView.setSelectedRange(range)
            // The selection delegate clears the old affinity synchronously.
            // Restore the requested side before notifying the host.
            if let fence = hiddenClosingFence(at: range.location), (fence.lowerBound == location || fence.upperBound == location),
               textView.selectedRange() == range {
                renderedCodeCaret = (location, range.location, false)
                expansionSelection = NSRange(location: location, length: 0)
            }
        }
    }

    /// Select the display stop directly to the right of an imported/moved photo.
    /// Mapping the source endpoint alone can land beyond a display-only separator.
    public func placeCaretAfterPhoto(endingAt sourceEnd: Int) {
        guard sourceEnd >= 0, sourceEnd <= text.utf16.count else { return }
        if mode == .render, let image = renderedImages.first(where: { NSMaxRange($0.reference.sourceRange) == sourceEnd }) {
            let caret = NSRange(location: NSMaxRange(image.range), length: 0)
            textView.setSelectedRange(caret)
            textView.scrollRangeToVisible(caret)
            textView.window?.makeFirstResponder(activeEditorResponder)
        } else {
            goToSourceLocation(sourceEnd)
        }
    }

    // MARK: - Render Position Helpers

    /// Source ranges of the tables the current Render display shows as grids.
    var gridTableSourceRanges: [NSRange] {
        guard mode == .render else { return [] }
        return textView.tableLayouts.filter(\.isGrid).map(\.sourceRange)
    }

    /// Whether `location` (source) is on a line of a table shown as a grid.
    func isInGridTable(_ location: Int) -> Bool {
        gridTableSourceRanges.contains { location >= $0.location && location <= NSMaxRange($0) }
    }

    var hiddenFrontmatterLength: Int {
        mode == .render ? currentPositionMap?.hiddenSourcePrefixLength ?? 0 : 0
    }

    /// A header ending at EOF has no line break separating it from a new
    /// body. The first insertion owns that separator so Undo removes it too.
    func needsFrontmatterBodySeparator(at location: Int) -> Bool {
        let length = hiddenFrontmatterLength
        guard length > 0, location == length, let source = originalTextBeforeRender else { return false }
        return MarkdownFrontmatter.needsBodySeparator(in: source, after: NSRange(location: 0, length: length))
    }

    /// Convert a rendered position to source, using direct arithmetic inside the raw block.
    func sourcePosition(fromRendered rendered: Int, useCaret: Bool = true) -> Int {
        if mode == .render, let caret = renderedCodeCaret, caret.rendered == rendered,
           useCaret || caret.inGridTable, textView.selectedRange().length == 0 {
            return caret.source
        }
        if let block = rawEditingBlockRange {
            let blockEnd = editingBlockRenderedStart + block.length
            if rendered >= editingBlockRenderedStart && rendered <= blockEnd {
                return block.location + (rendered - editingBlockRenderedStart)
            }
        }
        return currentPositionMap?.sourcePosition(fromRendered: rendered) ?? rendered
    }

    /// Shows `source` again after a refused edit: the display and the selection from before
    /// it (`selection`, rendered, or the last one), without publishing anything to the host.
    func restoreDisplay(_ source: String, renderedSelection selection: NSRange? = nil) {
        isBatchEditing = true
        defer { isBatchEditing = false }
        originalTextBeforeRender = source
        _ = reRender(source: source, notifyChange: false)
        let restored = selection ?? lastRenderedSelection
        let length = textView.string.utf16.count
        let location = min(max(0, restored.location), length)
        textView.setSelectedRange(NSRange(location: location, length: min(restored.length, length - location)))
    }

    /// Convert a source position to rendered, using direct arithmetic inside the raw block.
    func renderedPosition(fromSource source: Int) -> Int {
        if let block = rawEditingBlockRange {
            if source >= block.location && source <= block.location + block.length {
                return editingBlockRenderedStart + (source - block.location)
            }
        }
        return currentPositionMap?.renderedPosition(fromSource: source) ?? source
    }

    func clipboardSourceRange(_ range: NSRange, pasting markdown: String = "") -> NSRange? {
        guard mode == .render, textView.selectedRanges.count == 1, !textView.hasMarkedText(),
              let map = currentPositionMap else { return nil }
        if range.length == 0 {
            guard PositionMap.pasteEndsInLineBreak(markdown) else { return nil }
            // Row normalization must not move a paste across a hidden closing fence.
            if hiddenClosingFence(at: range.location) != nil || textView.codeBlockPanels.contains(where: {
                $0.range.location <= range.location && range.location <= NSMaxRange($0.range)
            }) { return nil }
        }
        // A photo can occupy its own display line inside an authored paragraph.
        if let photo = renderedImages.first(where: { $0.range == range }) {
            return photo.reference.sourceRange
        }
        let selection = map.clipboardSourceRange(for: range, in: textView.string as NSString, pasting: markdown)
        // A selected break at a panel's end can itself start a display row.
        // Copy and replace that row without claiming the hidden closing line.
        if range.length > 0, range.length != textView.string.utf16.count,
           let fence = hiddenClosingFence(at: range.location), selection.location < fence.upperBound {
            return NSRange(location: fence.upperBound, length: max(0, NSMaxRange(selection) - fence.upperBound))
        }
        return selection
    }

    /// The source behind a selection of every displayed line, as Cut and Paste map it: deleting or typing over it
    /// must not leave the syntax Render hides at either end. Within one line the block keeps its marker instead,
    /// so a one-line title stays a heading when its words are replaced.
    func wholeNoteSourceRange(_ range: NSRange) -> NSRange? {
        guard mode == .render, range.length > 0, range == textView.selectedRange(),
              let display = textView.textStorage?.mutableString,
              range == NSRange(location: 0, length: display.length) else { return nil }
        var firstLineEnd = 0
        display.getLineStart(nil, end: nil, contentsEnd: &firstLineEnd, for: NSRange(location: 0, length: 0))
        return firstLineEnd < display.length ? clipboardSourceRange(range) : nil
    }

    func replaceMarkdownSelection(with markdown: String) -> Bool {
        guard mode == .render, isEditable, !textView.hasMarkedText(),
              textView.selectedRanges.count == 1 else { return false }
        let display = textView.selectedRange()
        if editTag(replacing: display, with: markdown) { return true }
        // At a photo's edge a paste goes on its own line, as typing does.
        if display.length == 0, !markdown.isEmpty,
           let photoEdit = photoBoundaryEdit(range: display, replacement: markdown, source: text) {
            applyFormattingChange(.init(range: photoEdit.range, replacement: photoEdit.replacement),
                                  selection: NSRange(location: photoEdit.cursor, length: 0), name: "Paste")
            scrollCaretIntoViewAfterEdit()
            return true
        }
        let range = clipboardSourceRange(display, pasting: markdown) ?? sourceRange(fromRendered: display)
        if display.length == 0, guardCollapsedTable(against: range) { return true }
        var change = GridTableEditPolicy.edit(replacing: range, with: markdown, in: text, gridTables: gridTableSourceRanges,
                                              recognizesWikiLinks: recognizesWikiLinks,
                                              recognizesFrontmatter: recognizesFrontmatter)
            ?? MarkdownEditing.Change(range: range, replacement: markdown)
        if let kept = keepingPhotoLines(change.range, change.replacement, in: text) {
            let caret = change.selectionAfter.map { NSRange(location: $0.location + kept.leading, length: $0.length) }
                ?? NSRange(location: change.range.location + kept.leading + change.replacement.utf16.count, length: 0)
            change = MarkdownEditing.Change(range: change.range, replacement: kept.replacement, selectionAfter: caret)
        }
        if let protected = protectingClosingFence(change, at: display.location, in: text) {
            guard protected.range.length > 0 || !protected.replacement.isEmpty else { return true }
            change = protected
        }
        let caret = change.selectionAfter ?? NSRange(location: change.range.location + change.replacement.utf16.count, length: 0)
        applyFormattingChange(change, selection: caret, name: markdown.isEmpty ? "Cut" : "Paste")
        scrollCaretIntoViewAfterEdit()
        return true
    }

    /// Convert a rendered NSRange to source, using direct arithmetic inside the raw block.
    func sourceRange(fromRendered range: NSRange, insertingLineBreak: Bool = false) -> NSRange {
        guard mode.usesRenderedText else { return range }
        if mode == .render, range.length == 0, renderedCodeCaret?.rendered != range.location,
           let map = currentPositionMap, let display = textView.textStorage?.mutableString,
           let inside = map.codeBlockInsertionPosition(fromRendered: range.location, in: display, panels: textView.codeBlockPanels) {
            return NSRange(location: inside, length: 0)
        }
        if mode == .render, showSyntaxForActiveBlock || insertingLineBreak, range.length == 0,
           let headingStart = headingSourceStarts[range.location] {
            return NSRange(location: headingStart, length: 0)
        }
        // A remembered insertion point must not extend a deletion across hidden syntax.
        let start = sourcePosition(fromRendered: range.location, useCaret: range.length == 0)
        let end: Int
        if range.length > 0 {
            if let block = rawEditingBlockRange {
                let endRendered = range.location + range.length
                let blockEnd = editingBlockRenderedStart + block.length
                if endRendered >= editingBlockRenderedStart && endRendered <= blockEnd {
                    end = block.location + (endRendered - editingBlockRenderedStart)
                } else {
                    end = currentPositionMap?.sourcePosition(fromRendered: endRendered, upstream: true) ?? endRendered
                }
            } else {
                end = currentPositionMap?.sourcePosition(fromRendered: range.location + range.length, upstream: true) ?? (range.location + range.length)
            }
        } else {
            end = start
        }
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Checkbox Toggle

    /// Toggle the checkbox on the line containing the cursor.
    public func toggleCheckboxOnCurrentLine() {
        guard isEditable, let textView, !textView.hasMarkedText() else { return }

        if mode == .render { return formatRenderParagraphs(.prefix("- [ ] "), name: "Checklist") }
        if mode == .lists, !textView.listsEditing {
            let rows = textView.selectedListRows
            let document = listDocument(for: text)
            let checked = !rows.allSatisfy { document.rows.indices.contains($0) && document.rows[$0].isChecked }
            if let change = document.changingRows(rows, transform: { $0.checkboxEdit(in: $1, checked: checked) }) {
                changeListRows(change, name: "Toggle Checkbox")
            }
            return
        }
        if mode != .lists, textView.selectedRange().length > 0 {
            toggleListPrefix("- [ ] ", name: "Checklist")
            return
        }
        let text = self.text
        let loc = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()).location : textView.selectedRange().location
        guard let (line, lineRange) = getCurrentLine(at: loc, in: text) else { return }

        let nsLine = line as NSString
        let lineNSRange = NSRange(location: 0, length: nsLine.length)

        if let m = Self.checkboxCheckedLineRegex.firstMatch(in: line, range: lineNSRange) {
            let searchLen = m.range.location + m.range.length
            let cbRange = nsLine.range(of: "[x]", options: .caseInsensitive,
                                       range: NSRange(location: 0, length: searchLen))
            guard cbRange.location != NSNotFound else { return }
            performCheckboxEdit(
                replaceRange: NSRange(location: lineRange.location + cbRange.location, length: cbRange.length),
                replacement: "[ ]"
            )
        } else if let m = Self.checkboxUncheckedLineRegex.firstMatch(in: line, range: lineNSRange) {
            let searchLen = m.range.location + m.range.length
            let cbRange = nsLine.range(of: "[ ]", range: NSRange(location: 0, length: searchLen))
            guard cbRange.location != NSNotFound else { return }
            performCheckboxEdit(
                replaceRange: NSRange(location: lineRange.location + cbRange.location, length: cbRange.length),
                replacement: "[x]"
            )
        } else if let listMatch = Self.listMarkerRegex.firstMatch(in: line, options: [], range: lineNSRange) {
            let insertionAbs = lineRange.location + listMatch.range.location + listMatch.range.length
            performCheckboxEdit(
                replaceRange: NSRange(location: insertionAbs, length: 0),
                replacement: "[ ] "
            )
        } else {
            performCheckboxEdit(
                replaceRange: NSRange(location: lineRange.location, length: 0),
                replacement: "- [ ] "
            )
        }
    }

    private func performCheckboxEdit(replaceRange: NSRange, replacement: String) {
        applyFormattingChange(.init(range: replaceRange, replacement: replacement),
                              selection: NSRange(location: replaceRange.location + replacement.utf16.count, length: 0),
                              name: "Toggle Checkbox")
    }

    // MARK: - Highlight Mode Checkbox Click

    func setupHighlightCheckboxClick() {
        guard highlightCheckboxClick == nil else { return }
        let click = NSClickGestureRecognizer(target: self, action: #selector(handleHighlightCheckboxClick(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        click.delegate = self
        textView.addGestureRecognizer(click)
        highlightCheckboxClick = click
    }

    func removeHighlightCheckboxClick() {
        if let click = highlightCheckboxClick {
            textView?.removeGestureRecognizer(click)
            highlightCheckboxClick = nil
        }
    }

    @objc private func handleHighlightCheckboxClick(_ gesture: NSClickGestureRecognizer) {
        guard mode == .highlight, let textView else { return }
        guard !textView.hasMarkedText() else { return }

        let point = gesture.location(in: textView)
        toggleHighlightCheckbox(at: textView.characterIndexForInsertion(at: point))
    }

    /// Toggles the Highlight-mode task checkbox at `index` (a click there), if any.
    func toggleHighlightCheckbox(at index: Int) {
        guard mode == .highlight, let textView, !textView.hasMarkedText() else { return }
        guard let token = currentHighlightTokens.first(where: {
            ($0.kind == .taskChecked || $0.kind == .taskUnchecked) && NSLocationInRange(index, $0.range)
        }) else { return }

        let ns = textView.string as NSString
        let tokenText = ns.substring(with: token.range)
        let nsToken = tokenText as NSString
        let tokenNSRange = NSRange(location: 0, length: nsToken.length)

        if token.kind == .taskChecked {
            let cbRange = nsToken.range(of: "[x]", options: .caseInsensitive, range: tokenNSRange)
            guard cbRange.location != NSNotFound else { return }
            let absRange = NSRange(location: token.range.location + cbRange.location, length: cbRange.length)
            performCheckboxEdit(replaceRange: absRange, replacement: "[ ]")
        } else {
            let cbRange = nsToken.range(of: "[ ]", range: tokenNSRange)
            guard cbRange.location != NSNotFound else { return }
            let absRange = NSRange(location: token.range.location + cbRange.location, length: cbRange.length)
            performCheckboxEdit(replaceRange: absRange, replacement: "[x]")
        }
    }
}
#endif
