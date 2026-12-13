//
//  MacEditorTextView+Decorations.swift
//  TorreyEditor
//
//  Wrapped table hit-testing/scrolling, paragraph hover, link attributes,
//  blockquote bars, code copy buttons, drawBackground helpers, geometry
//  queries, and line-number gutter layout for MacEditorTextView.
//

#if os(macOS)
import Torrey
import AppKit

extension MacEditorTextView {

    // MARK: - Wrapped Tables

    /// One element per wrapped table (`TableLayout.wrapped`), labelled with
    /// its rows and cells: the text view's own text holds only its placeholder.
    func wrappedTableAccessibilityElements() -> [NSAccessibilityElement] {
        tableLayouts.compactMap { layout -> NSAccessibilityElement? in
            guard let wrapped = layout.wrapped, let rect = wrappedTableRect(for: layout, window: decorationWindow()), let window else { return nil }
            let screen = window.convertToScreen(convert(rect, to: nil))
            let element = NSAccessibilityElement.element(withRole: .table, frame: screen, label: wrapped.accessibilityDescription,
                                                         parent: self) as? NSAccessibilityElement
            element?.setAccessibilityValue(wrapped.accessibilityDescription)
            return element
        }
    }

    /// Where a wrapped table is drawn, in view coordinates: its placeholder
    /// line's top, at the line fragment's start (as grid tables), its
    /// visible width wide (a scrollable table's content extends past it).
    func wrappedTableRect(for layout: MarkdownRenderer.TableLayout, window: NSRange? = nil) -> NSRect? {
        guard let wrapped = layout.wrapped, let range = windowed(layout.fullRange, window),
              let line = boundingRect(for: range, ensuringLayout: window == nil) else { return nil }
        let left = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        return NSRect(x: left, y: line.minY, width: wrapped.visibleWidth, height: wrapped.size.height)
    }

    /// The horizontal offset of the wrapped table at `index` in `tableLayouts` (0 unless scrollable).
    func horizontalOffset(forTableAt index: Int) -> CGFloat {
        guard wrappedTableKeys.indices.contains(index), let key = wrappedTableKeys[index] else { return 0 }
        return wrappedTableOffsets[key] ?? 0
    }

    /// Scrolls the wrapped table at `index` to `offset`, clamped to
    /// 0 through its `maximumHorizontalOffset`; returns the offset set.
    @discardableResult
    func setHorizontalOffset(_ offset: CGFloat, forTableAt index: Int) -> CGFloat {
        guard tableLayouts.indices.contains(index), let wrapped = tableLayouts[index].wrapped, wrapped.isScrollable,
              wrappedTableKeys.indices.contains(index), let key = wrappedTableKeys[index] else { return 0 }
        let clamped = min(max(0, offset), wrapped.maximumHorizontalOffset)
        guard clamped != wrappedTableOffsets[key] ?? 0 else { return clamped }
        wrappedTableOffsets[key] = clamped
        if let rect = wrappedTableRect(for: tableLayouts[index], window: decorationWindow()) { setNeedsDisplay(rect.insetBy(dx: -2, dy: -2)) }
        return clamped
    }

    /// Keeps each offset whose table is still scrollable, clamped; drops the rest.
    func reconcileWrappedTableOffsets() {
        wrappedTableKeys = WrappedTableLayout.scrollKeys(for: tableLayouts)
        var kept: [String: CGFloat] = [:]
        for (layout, key) in zip(tableLayouts, wrappedTableKeys) {
            guard let key, let offset = wrappedTableOffsets[key], let wrapped = layout.wrapped, wrapped.isScrollable else { continue }
            kept[key] = min(offset, wrapped.maximumHorizontalOffset)
        }
        wrappedTableOffsets = kept
    }

    /// The wrapped table under `point` (view coordinates), its index in
    /// `tableLayouts`, and the cell there (its scroll offset accounted for).
    func wrappedTable(at point: NSPoint) -> (layout: MarkdownRenderer.TableLayout, cell: WrappedTableLayout.Cell?)? {
        wrappedTableHit(at: point).map { ($0.layout, $0.cell) }
    }

    func wrappedTableHit(at point: NSPoint)
        -> (index: Int, layout: MarkdownRenderer.TableLayout, cell: WrappedTableLayout.Cell?)? {
        for (index, layout) in tableLayouts.enumerated() where layout.isWrapped {
            guard let rect = wrappedTableRect(for: layout, window: decorationWindow()), rect.contains(point) else { continue }
            let offset = horizontalOffset(forTableAt: index)
            return (index, layout, layout.wrapped?.cell(at: CGPoint(x: point.x - rect.minX + offset, y: point.y - rect.minY)))
        }
        return nil
    }

    // MARK: - Links & Paragraph Hover

    /// The character carrying a `.link` whose glyphs are under `point`, and that link's range.
    func linkCharacter(at point: NSPoint) -> (index: Int, range: NSRange, value: Any)? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let insertion = characterIndexForInsertion(at: point)
        for index in [insertion, insertion - 1] where index >= 0 && index < storage.length {
            var range = NSRange(location: NSNotFound, length: 0)
            guard let value = storage.attribute(.link, at: index, longestEffectiveRange: &range,
                                                in: NSRange(location: 0, length: storage.length)),
                  let glyphs = boundingRect(for: NSRange(location: index, length: 1)),
                  glyphs.insetBy(dx: -1, dy: -1).contains(point) else { continue }
            return (index, range, value)
        }
        return nil
    }

    /// The one place `linkTextAttributes` is set: from the current theme and link settings.
    func updateLinkTextAttributes() {
        if stylesLinksPerRun {
            linkTextAttributes = [.cursor: NSCursor.pointingHand]
            return
        }
        var attributes = Self.systemLinkTextAttributes
        // The Torrey theme colors links itself.
        if markdownStyle is TorreyMarkdownStyle { attributes?.removeValue(forKey: .foregroundColor) }
        linkTextAttributes = attributes
    }

    /// Resolve against current layout, so edits, wrapping and scrolling cannot
    /// leave a cached highlight attached to the previous paragraph.
    func paragraphHoverRect(at point: NSPoint) -> NSRect? {
        guard showsParagraphHover, visibleRect.contains(point), !string.isEmpty else { return nil }
        if #available(macOS 27, *),
           let host = subviews.compactMap({ $0 as? ParagraphReorderHostingView }).first,
           !host.isHidden, !host.presentation.dragging,
           let row = host.presentation.rows.first(where: { $0.grabberRect.contains(point) }),
           let content = row.contentRect {
            return paragraphHoverPanel(for: content)
        }
        let text = string as NSString
        let index = min(text.length - 1, characterIndexForInsertion(at: point))
        let paragraph = text.paragraphRange(for: NSRange(location: index, length: 0))
        let content = text.substring(with: paragraph)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content != "\u{FFFC}",
              let glyphs = boundingRect(for: paragraph),
              point.y >= glyphs.minY, point.y <= glyphs.maxY else { return nil }
        let panel = paragraphHoverPanel(for: glyphs)
        return point.x >= panel.minX && point.x <= panel.maxX ? panel : nil
    }

    func paragraphHoverPanel(for content: NSRect) -> NSRect {
        let left = textContainerOrigin.x
        return NSRect(x: left - 4, y: content.minY - 2,
            width: max(0, bounds.width - left * 2 + 8), height: content.height + 4)
    }

    func drawParagraphHover(in dirtyRect: NSRect) {
        let panel: NSRect
        if isCapturingReorderSnapshot {
            guard let highlight = reorderSnapshotHighlightRect else { return }
            panel = highlight
        } else {
            guard let window, window.isKeyWindow, NSApp.isActive,
                  NSEvent.pressedMouseButtons == 0, photoDragPreview == nil,
                  let highlight = paragraphHoverRect(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
            panel = highlight
        }
        guard panel.intersects(dirtyRect) else { return }
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: panel, xRadius: Self.paragraphHoverCornerRadius,
                     yRadius: Self.paragraphHoverCornerRadius).fill()
    }

    // MARK: - Decoration Lifecycle

    /// Remove all decorations (call when switching modes).
    public func clearDecorations() {
        cancelFrontmatterTransition()
        frontmatterRuleRanges = []
        frontmatterTagRanges = []
        blockquoteBars = []
        blockquoteBarViews.forEach { $0?.removeFromSuperview() }
        blockquoteBarViews.removeAll()

        codeBlockRanges = []
        tableLayouts = []

        codeCopyBlocks = []
        for area in codeCopyTrackingAreas { removeTrackingArea(area) }
        codeCopyTrackingAreas.removeAll()
        codeCopyButtons.forEach { $0?.removeFromSuperview() }
        codeCopyButtons.removeAll()
    }

    // MARK: - Blockquote Bars

    func repositionBlockquoteBars() {
        // Mirrors HighlightStyler's blockquote indent math: one baseFontSize
        // unit per nesting level — bar (0.25× wide) at the level boundary,
        // 0.75× of clear space after it before the next bar or the text.
        let baseSize = decorationBaseFontSize
        let barWidth = baseSize * 0.25
        let barGap = baseSize * 0.75  // Clear space after each bar

        // Each BlockquoteBar is one bar at one depth; the renderer emits a
        // separate bar per nesting level, so nested quotes get parallel bars.
        while blockquoteBarViews.count > blockquoteBars.count { blockquoteBarViews.removeLast()?.removeFromSuperview() }
        while blockquoteBarViews.count < blockquoteBars.count { blockquoteBarViews.append(nil) }

        let baseX = textContainerOrigin.x
        let visibleRect = enclosingScrollView?.documentVisibleRect ?? bounds
        let window = decorationWindow()
        var lineColor: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            lineColor = markdownStyle.blockquoteLineColor.cgColor
        }

        for (i, bar) in blockquoteBars.enumerated() {
            // Only bars near the viewport get geometry (and a view).
            guard let range = windowed(bar.range, window) else {
                blockquoteBarViews[i]?.isHidden = true
                continue
            }
            let rect = boundingRect(for: range, ensuringLayout: window == nil)
            // Hide when the range has no layout or is off-screen (padding for smooth scrolling)
            let offscreen = rect.map { $0.maxY < visibleRect.minY - 200 || $0.minY > visibleRect.maxY + 200 } ?? true
            guard let rect, !offscreen else {
                blockquoteBarViews[i]?.isHidden = true
                continue
            }
            let barView = blockquoteBarViews[i] ?? {
                let v = NSView()
                v.wantsLayer = true
                v.layer?.cornerRadius = barWidth / 2
                addSubview(v)
                blockquoteBarViews[i] = v
                return v
            }()

            barView.layer?.backgroundColor = lineColor

            // Offset bar x by depth: level 1 = baseX, level 2 = baseX + barWidth + barGap, etc.
            let xPos = baseX + CGFloat(bar.nestingLevel - 1) * (barWidth + barGap)
            barView.frame = NSRect(x: xPos, y: rect.minY, width: barWidth, height: rect.height)
            barView.isHidden = false
        }
    }

    // MARK: - Code Copy Buttons (Render Mode)

    /// Matches the button slots to `codeCopyBlocks.count`. A block keeps its
    /// button (and any confirmation it shows) while the blocks keep their
    /// order; buttons are made only for blocks near the viewport.
    private func syncCodeCopyButtonPool(count: Int) {
        while codeCopyButtons.count > count {
            codeCopyButtons.removeLast()?.removeFromSuperview()
        }
        while codeCopyButtons.count < count {
            codeCopyButtons.append(nil)
        }
    }

    /// Repositions the floating copy button for each Render-mode code block
    /// and rebuilds its hover-tracking area.
    ///
    /// Geometry comes from the same `boundingRect(for:)` → `panelRect(for:)`
    /// pipeline `drawCodeBlockBackgrounds()` uses, so the button always lines
    /// up with the panel underneath it. Tracking areas are removed and
    /// re-added from scratch every pass rather than diffed/reused: geometry
    /// shifts on scroll, resize, and edits, and a stale rect left over from a
    /// previous pass is the classic cause of hover breaking after scrolling.
    ///
    /// AppKit does not synthesize a `mouseExited` for a tracking area removed
    /// while the cursor sits inside it, so a rebuild alone can leave a button
    /// stuck in whatever reveal state it had before geometry moved under a
    /// stationary cursor (e.g. scrolling with the pointer parked over a code
    /// block). Re-deriving reveal state from the actual current cursor
    /// position after every rebuild — not solely from the next enter/exit
    /// event — keeps hover correct in that case too.
    func repositionCodeCopyButtons() {
        syncCodeCopyButtonPool(count: codeCopyBlocks.count)

        for area in codeCopyTrackingAreas { removeTrackingArea(area) }
        codeCopyTrackingAreas.removeAll()

        let visibleRect = enclosingScrollView?.documentVisibleRect ?? bounds
        let buttonSize = max(20, decorationBaseFontSize + 8)
        let iconPointSize = max(9, decorationBaseFontSize - 4)
        let margin: CGFloat = 6

        let mouseLocal: CGPoint? = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }

        let window = decorationWindow()
        for (i, block) in codeCopyBlocks.enumerated() {
            // Only blocks near the viewport get geometry (and a button).
            guard let range = windowed(block.range, window) else {
                codeCopyButtons[i]?.hideImmediately()
                continue
            }
            let button = codeCopyButtons[i] ?? {
                let button = CodeCopyButton()
                addSubview(button)
                codeCopyButtons[i] = button
                return button
            }()
            button.copyText = block.text
            button.applyGeometry(iconPointSize: iconPointSize, cornerRadius: buttonSize / 4)

            guard let contentRect = boundingRect(for: range, ensuringLayout: window == nil) else {
                button.hideImmediately()
                continue
            }
            let panel = panelRect(for: contentRect)

            let offscreen = panel.maxY < visibleRect.minY - 200 || panel.minY > visibleRect.maxY + 200
            guard !offscreen else {
                button.hideImmediately()
                continue
            }

            button.frame = NSRect(
                x: panel.maxX - buttonSize - margin,
                y: panel.minY + margin,
                width: buttonSize,
                height: buttonSize
            )

            // The hover target is the WHOLE panel, not just the button —
            // moving anywhere over the code block reveals it (Xcode/GitHub
            // convention), not only a precise hover over the small control.
            let area = NSTrackingArea(
                rect: panel,
                options: [.mouseEnteredAndExited, .activeInKeyWindow],
                owner: self,
                userInfo: ["button": button]
            )
            addTrackingArea(area)
            codeCopyTrackingAreas.append(area)

            if let mouseLocal {
                button.setRevealed(panel.contains(mouseLocal))
            }
        }
    }

    // MARK: - Background Painting Helpers

    /// `textContainerInset` is symmetric on macOS (`.width` applies to both
    /// left and right), unlike `UIEdgeInsets` on iOS.
    private var decorationInset: CGFloat { textContainerInset.width }

    func invalidateEmptyTag() {
        if frontmatterTagRanges.contains(where: { $0.length == 0 }) { needsDisplay = true }
    }

    func drawFrontmatterTags(in dirtyRect: NSRect) {
        guard !frontmatterTagRanges.isEmpty, let layout = textLayoutManager else { return }
        let visible = drawingWindow()
        let selection = window?.firstResponder === self ? selectedRange() : nil
        let visibleTags = frontmatterTagRanges.filter { $0.length > 0 || $0 == selection }
        let frames = FrontmatterTagLayout.frames(for: visibleTags, in: layout,
                                                  visibleRange: visible, ensureLayout: visible == nil,
                                                  fontSize: decorationBaseFontSize)
        NSColor.tertiarySystemFill.setFill()
        for frame in frames {
            let rect = frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            guard rect.intersects(dirtyRect) else { continue }
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        }
    }

    func drawFindHighlights(in dirtyRect: NSRect) {
        let all = findHighlightRanges.all
        guard !all.isEmpty,
              let tlm = textLayoutManager,
              let cm = tlm.textContentManager,
              let storage = textStorage, storage.length > 0 else { return }

        let viewport = drawingWindow()
        let startIndex: Int
        if let viewport {
            var low = 0, high = all.count
            while low < high {
                let mid = low + (high - low) / 2
                if NSMaxRange(all[mid]) <= viewport.location { low = mid + 1 } else { high = mid }
            }
            startIndex = low
        } else {
            startIndex = 0
        }

        let origin = textContainerOrigin
        let current = findHighlightRanges.current
        let maxLen = storage.length

        for idx in startIndex..<all.count {
            let match = all[idx]
            if let viewport, match.location >= NSMaxRange(viewport) { break }
            guard match.length > 0, match.location >= 0, NSMaxRange(match) <= maxLen else { continue }
            let clipped = viewport.flatMap { windowed(match, $0) } ?? match
            guard clipped.length > 0,
                  let start = cm.location(cm.documentRange.location, offsetBy: clipped.location),
                  let end = cm.location(start, offsetBy: clipped.length),
                  let textRange = NSTextRange(location: start, end: end) else { continue }

            let isCurrent = (current == match)
            let fillColor = isCurrent ? FindController.currentMatchColor : FindController.findHighlightColor
            fillColor.setFill()

            tlm.enumerateTextSegments(in: textRange, type: .highlight, options: []) { _, frame, _, _ in
                guard frame.width > 0, frame.height > 0 else { return true }
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if rect.intersects(dirtyRect) {
                    NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
                }
                return true
            }
        }
    }

    func horizontalRuleRects(in dirtyRect: NSRect) -> [CGRect] {
        guard let container = textContainer else { return [] }
        let left = textContainerOrigin.x + container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding
        let scale = window?.backingScaleFactor ?? 2
        let viewport = drawingWindow()
        let thematicBreaks = textStorage?.renderedHorizontalRules(in: viewport) ?? []
        return (frontmatterRuleRanges + thematicBreaks).compactMap { range in
            guard let visible = windowed(range, viewport),
                  let bounds = boundingRect(for: visible, ensuringLayout: viewport == nil) else { return nil }
            let rect = CGRect(x: left, y: (bounds.midY * scale - 0.5).rounded() / scale,
                              width: width, height: 1 / scale)
            return rect.intersects(dirtyRect) ? rect : nil
        }
    }

    private func panelRect(for contentRect: CGRect) -> NSRect {
        NSRect(
            x: decorationInset - CodeBlockLayout.padding,
            y: contentRect.minY - CodeBlockLayout.padding,
            width: bounds.width - decorationInset * 2 + CodeBlockLayout.padding * 2,
            height: contentRect.height + CodeBlockLayout.padding * 2
        )
    }

    func drawCodeBlockBackgrounds(in dirtyRect: NSRect) {
        guard !codeBlockPanels.isEmpty else { return }

        let window = drawingWindow()
        for codeBlock in codeBlockPanels {
            guard let contentRect = lineBounds(for: codeBlock, window: window) else { continue }
            let panel = panelRect(for: contentRect)
            guard panel.intersects(dirtyRect) else { continue }

            markdownStyle.codeBlockBackgroundColor.setFill()
            NSBezierPath(roundedRect: panel, xRadius: 8, yRadius: 8).fill()
        }
    }

    func drawTableGrids(in dirtyRect: NSRect) {
        guard !tableLayouts.isEmpty else { return }

        let window = drawingWindow()
        for (index, layout) in tableLayouts.enumerated() {
            guard let fullRange = windowed(layout.fullRange, window) else { continue }
            if layout.isWrapped {
                drawWrappedTable(layout, offset: horizontalOffset(forTableAt: index), in: dirtyRect)
                continue
            }
            if layout.isGrid {
                drawTableGrid(layout, in: dirtyRect)
                continue
            }
            guard let fullContentRect = boundingRect(for: fullRange, ensuringLayout: window == nil) else { continue }
            let panel = panelRect(for: fullContentRect)
            guard panel.intersects(dirtyRect) else { continue }

            var headerHeight: CGFloat = 0
            // A header cut off by the window is far above the viewport.
            if windowed(layout.headerRange, window) == layout.headerRange, fullRange.location == layout.fullRange.location,
               let headerRect = boundingRect(for: layout.headerRange, ensuringLayout: window == nil) {
                headerHeight = headerRect.maxY - fullContentRect.minY + CodeBlockLayout.padding
            }

            // Clip header fill + separator to the panel's rounded corners,
            // as a layer with `masksToBounds` would.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: panel, xRadius: 6, yRadius: 6).addClip()

            if headerHeight > 0 {
                NSColor.appAccent.withAlphaComponent(0.06).setFill()
                NSRect(x: panel.minX, y: panel.minY, width: panel.width, height: headerHeight).fill()

                let separator = NSBezierPath()
                separator.move(to: NSPoint(x: panel.minX, y: panel.minY + headerHeight))
                separator.line(to: NSPoint(x: panel.maxX, y: panel.minY + headerHeight))
                separator.lineWidth = 1
                NSColor.separatorColor.setStroke()
                separator.stroke()
            }

            let borderRect = panel.insetBy(dx: 0.25, dy: 0.25)
            let borderPath = NSBezierPath(roundedRect: borderRect, xRadius: 6, yRadius: 6)
            borderPath.lineWidth = 0.5
            NSColor.separatorColor.setStroke()
            borderPath.stroke()

            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Draws a grid table (`TableLayout.isGrid`): a rounded box exactly as
    /// wide as the table, the header band in the theme's tint, a hairline
    /// between every two rows and at every interior column boundary.
    ///
    /// Horizontal geometry is the layout's tab-location space shifted to the
    /// line fragment's start (`textContainerOrigin.x + lineFragmentPadding`).
    /// Each row's cell is its line's text bounds outset by
    /// `rowVerticalPadding`, which the renderer's row spacing makes adjacent
    /// cells share as their edge.
    private func drawTableGrid(_ layout: MarkdownRenderer.TableLayout, in dirtyRect: NSRect) {
        let rows = [layout.headerRange] + layout.rowRanges
        let viewport = drawingWindow()
        var cells: [(top: CGFloat, bottom: CGFloat, isHeader: Bool)] = []
        for (index, row) in rows.enumerated() {
            guard let range = windowed(row, viewport),
                  let rect = boundingRect(for: range, ensuringLayout: viewport == nil) else { continue }
            cells.append((rect.minY - layout.rowVerticalPadding, rect.maxY + layout.rowVerticalPadding, index == 0))
        }
        guard let first = cells.first, let last = cells.last else { return }
        let left = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        let box = NSRect(x: left, y: first.top, width: layout.tableWidth, height: last.bottom - first.top)
        guard box.insetBy(dx: -1, dy: -1).intersects(dirtyRect) else { return }

        let scale = window?.backingScaleFactor ?? 2
        let hairline = 1 / scale
        // Centre a hairline on a device pixel so it stays one pixel wide.
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale + hairline / 2 }

        NSGraphicsContext.saveGraphicsState()
        let outline = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        outline.addClip()

        if first.isHeader, let tint = layout.headerTint {
            tint.setFill()
            NSRect(x: box.minX, y: first.top, width: box.width, height: first.bottom - first.top).fill()
        }

        let rules = NSBezierPath()
        rules.lineWidth = hairline
        for cell in cells.dropFirst() {
            let y = aligned(cell.top)
            rules.move(to: NSPoint(x: box.minX, y: y))
            rules.line(to: NSPoint(x: box.maxX, y: y))
        }
        for offset in layout.columnRuleOffsets {
            let x = aligned(left + offset)
            rules.move(to: NSPoint(x: x, y: box.minY))
            rules.line(to: NSPoint(x: x, y: box.maxY))
        }
        NSColor.separatorColor.setStroke()
        rules.stroke()

        let border = NSBezierPath(roundedRect: box.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
        border.lineWidth = 0.5
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Draws a wrapped table (`TableLayout.wrapped`) in the rectangle its
    /// placeholder line reserves, and tints it while a selection covers it.
    private func drawWrappedTable(_ layout: MarkdownRenderer.TableLayout, offset: CGFloat, in dirtyRect: NSRect) {
        guard let wrapped = layout.wrapped, let rect = wrappedTableRect(for: layout, window: drawingWindow()),
              rect.insetBy(dx: -1, dy: -1).intersects(dirtyRect),
              let context = NSGraphicsContext.current?.cgContext else { return }
        // This view is flipped, so its context is the y-down space `draw` expects.
        wrapped.draw(in: context, at: rect.origin, hairlineWidth: 1 / (window?.backingScaleFactor ?? 2),
                     ruleColor: NSColor.separatorColor.cgColor, dirtyRect: dirtyRect,
                     horizontalOffset: offset, edgeFadeColor: backgroundColor.cgColor)
        if selectedRanges.contains(where: { NSIntersectionRange($0.rangeValue, layout.fullRange).length > 0 }) {
            let color = window?.isKeyWindow == true && window?.firstResponder === self
                ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
            color.withAlphaComponent(0.45).setFill()
            NSBezierPath(roundedRect: rect, xRadius: wrapped.cornerRadius, yRadius: wrapped.cornerRadius).fill()
        }
    }

    // MARK: - Decoration Geometry Helpers

    /// The code units TextKit has laid out for the viewport (its visible area
    /// and overdraw), or nil (every decoration, as before) below the anchoring
    /// threshold, before viewport layout, or with `legacyFullLayout`. Only decorations meeting it
    /// get geometry, read from that layout: the rest are off screen, and
    /// computing their rectangles would lay out text all over the document
    /// while the text view lays out or draws, which moves laid-out text and
    /// leaves `characterIndexForInsertion(at:)` answering the document end.
    func decorationWindow() -> NSRange? {
        anchorsViewport ? viewportWindow() : nil
    }

    /// `decorationWindow()` for painting, at any document length: TextKit
    /// draws only the viewport's fragments, so a decoration outside them is
    /// outside the dirty rectangle too. Without it, every draw of a document
    /// below the anchoring threshold measured each of its decorations.
    private func drawingWindow() -> NSRange? {
        guard !legacyFullLayout, enclosingScrollView?.documentView.map({ isDescendant(of: $0) }) ?? false else { return nil }
        return viewportWindow()
    }

    private func viewportWindow() -> NSRange? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// The part of `range` inside `window` (all of it without a window), or nil
    /// when they do not meet. A decoration reaching far outside the viewport
    /// only shows its part near it.
    private func windowed(_ range: NSRange, _ window: NSRange?) -> NSRange? {
        guard let window else { return range }
        let clipped = NSIntersectionRange(range, window)
        return clipped.length > 0 ? clipped : nil
    }

    /// Insertion geometry includes the empty final line; glyph rectangles do not.
    func insertionRect(at offset: Int) -> CGRect? {
        guard let manager = textLayoutManager, let content = manager.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: offset),
              let range = NSTextRange(location: location, end: location) else { return nil }
        manager.ensureLayout(for: range)
        var result: CGRect?
        manager.enumerateTextSegments(in: range, type: .selection, options: []) { _, frame, _, _ in
            if frame.height > 0 { result = frame.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y) }
            return false
        }
        return result
    }

    /// Attachment pixels exclude the line's leading, descender and paragraph spacing.
    func imageAttachmentRect(for range: NSRange) -> CGRect? {
        guard let attachment = textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
              let layout = textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return nil }
        layout.ensureLayout(for: textRange)
        var result: CGRect?
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            result = CGRect(x: frame.minX + attachment.bounds.minX + self.textContainerOrigin.x,
                            y: frame.minY + self.textContainerOrigin.y,
                            width: attachment.bounds.width, height: attachment.bounds.height)
            return false
        }
        return result
    }

    /// The union of the line fragments a code block covers, in view
    /// coordinates. Unlike `boundingRect(for:)`, an empty line counts: its
    /// newline (or the extra line fragment) lays out with zero width.
    func lineBounds(for codeBlock: CodeBlockPanel, window: NSRange? = nil) -> CGRect? {
        guard let tlm = textLayoutManager, let cm = tlm.textContentManager else { return nil }
        let text = string as NSString
        guard codeBlock.range.location >= 0, NSMaxRange(codeBlock.range) <= text.length else { return nil }
        func bounds(of range: NSRange) -> CGRect {
            var union = CGRect.null
            let visible: NSRange
            if range.length == 0 {
                guard window.map({ range.location >= $0.location && range.location <= NSMaxRange($0) }) ?? true else { return union }
                visible = range
            } else {
                guard let clipped = windowed(range, window) else { return union }
                visible = clipped
            }
            guard let start = cm.location(cm.documentRange.location, offsetBy: visible.location),
                  let end = cm.location(start, offsetBy: visible.length),
                  let textRange = NSTextRange(location: start, end: end) else { return union }
            if window == nil { tlm.ensureLayout(for: textRange) }
            tlm.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                if frame.height > 0 { union = union.union(frame) }
                return true
            }
            return union
        }
        let characters = codeBlock.lineCharacters(in: text)
        var union = characters.length > 0 ? bounds(of: characters) : .null
        if let empty = codeBlock.emptyLineLocation(in: text) {
            var line = bounds(of: NSRange(location: empty, length: 0))
            // An empty line after the first lays out with its line spacing
            // above it inside its segment (the caret is that tall), where a
            // line of text keeps it outside. As a block's only line, trim it
            // so typing the first character leaves the panel's top in place.
            if characters.length == 0, empty > 0, empty < text.length, !line.isNull,
               let style = textStorage?.attribute(.paragraphStyle, at: empty, effectiveRange: nil) as? NSParagraphStyle,
               line.height > style.lineSpacing {
                line.origin.y += style.lineSpacing
                line.size.height -= style.lineSpacing
            }
            union = union.union(line)
        }
        guard !union.isNull else { return nil }
        return union.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Compute the union bounding rect for a text range in view coordinates.
    /// Internal (not `private`) so `MacEditorViewController` can reuse it for
    /// checkbox glyph hit-testing — see `CheckboxHitTest.swift`.
    public func boundingRect(for range: NSRange) -> CGRect? {
        boundingRect(for: range, ensuringLayout: true)
    }

    /// `boundingRect(for:)`, optionally from the layout TextKit already has
    /// (decorations inside `decorationWindow`).
    private func boundingRect(for range: NSRange, ensuringLayout: Bool) -> CGRect? {
        guard range.length > 0,
              let tlm = textLayoutManager,
              let cm = tlm.textContentManager else { return nil }

        let docStart = cm.documentRange.location
        guard let start = cm.location(docStart, offsetBy: range.location),
              let end = cm.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return nil }

        if ensuringLayout { tlm.ensureLayout(for: textRange) }

        var union = CGRect.null
        tlm.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            if !frame.isEmpty && frame.height > 0 {
                union = union.union(frame)
            }
            return true
        }
        guard !union.isNull else { return nil }

        union.origin.x += textContainerOrigin.x
        union.origin.y += textContainerOrigin.y
        return union
    }

    // MARK: - Line Numbers

    func repositionLineNumbers() {
        guard showLineNumbers,
              let tlm = textLayoutManager,
              let cm = tlm.textContentManager else {
            clearLineNumbers()
            return
        }

        let text = string as NSString
        let textLength = text.length
        guard textLength > 0 else {
            clearLineNumbers()
            return
        }

        // Determine visible rect
        let visibleRect = enclosingScrollView?.documentVisibleRect ?? bounds
        guard visibleRect.height > 0 else {
            clearLineNumbers()
            return
        }

        // `textLayoutFragment(for:)` only returns geometry for locations
        // TextKit 2 has actually finished laying out. That's normally true
        // for the visible viewport because continuous scrolling/typing keeps
        // it current, but a location can still be queried a frame before
        // its fragment exists — e.g. right after a fast, non-incremental
        // jump to a new scroll position. When that happens the lookup below
        // returns nil and that line is silently skipped, which shifts every
        // later label in the pool up by one slot for the rest of this pass
        // (the "numbers drift above their lines, worse further down"
        // symptom). Ensuring layout for the current viewport range first —
        // bounded to the viewport plus a padding margin, never the whole
        // document — guarantees every fragment we're about to query is
        // fully resolved (not merely usage-bounds-estimated; see
        // NSTextLayoutFragmentState) before we read it. This mirrors
        // `boundingRect(for:)` and `layoutFragmentRect(for:)` above, which
        // already do this for their own ranges.
        if let viewportRange = tlm.textViewportLayoutController.viewportRange {
            let padding = 2000
            let paddedStart = cm.location(viewportRange.location, offsetBy: -padding) ?? viewportRange.location
            let paddedEnd = cm.location(viewportRange.endLocation, offsetBy: padding) ?? viewportRange.endLocation
            if let paddedRange = NSTextRange(location: paddedStart, end: paddedEnd) {
                tlm.ensureLayout(for: paddedRange)
            }
        }

        let lineStarts = self.lineStarts(of: text)
        // Lines starting before the padded viewport lie above it: start at the
        // line holding its first code unit rather than at the first line.
        var firstLine = 0
        if !legacyFullLayout, let viewportRange = tlm.textViewportLayoutController.viewportRange {
            let paddedStart = max(0, cm.offset(from: cm.documentRange.location, to: viewportRange.location) - 2000)
            var low = 0, high = lineStarts.count
            while low < high {
                let middle = (low + high) / 2
                if lineStarts[middle] <= paddedStart { low = middle + 1 } else { high = middle }
            }
            firstLine = max(0, low - 1)
        }

        // Collect visible lines with their Y positions
        let docLoc = cm.documentRange.location
        let origin = textContainerOrigin

        var visibleLines: [(lineNumber: Int, y: CGFloat, textLineHeight: CGFloat)] = []
        for i in firstLine..<lineStarts.count {
            let start = lineStarts[i]
            guard let loc = cm.location(docLoc, offsetBy: start),
                  let fragment = tlm.textLayoutFragment(for: loc) else { continue }
            let fragFrame = fragment.layoutFragmentFrame
            let y = fragFrame.minY + origin.y
            let height = fragFrame.height

            // Skip lines outside visible rect (with some padding)
            if y + height < visibleRect.minY - 100 { continue }
            if y > visibleRect.maxY + 100 { break }

            // Use the fragment's own first line fragment for the text's
            // typographic height — TextKit 2-native geometry, in contrast
            // to the previous approach of instantiating a bare, unattached
            // NSLayoutManager (a TextKit 1 object never wired to this text
            // view) purely to estimate a font's default line height. That
            // estimate could disagree with the real laid-out line height
            // whenever paragraph styles (line/paragraph spacing) factor
            // into `layoutFragmentFrame.height`, producing a constant
            // baseline offset. Falls back to the fragment frame height if
            // line fragments aren't populated yet (defensive; shouldn't
            // happen after the ensureLayout call above).
            let textLineHeight = fragment.textLineFragments.first?.typographicBounds.height ?? height

            visibleLines.append((lineNumber: i + 1, y: y, textLineHeight: textLineHeight))
        }

        // Sync view pool
        syncLineNumberPool(count: visibleLines.count)

        let gutterWidth = Self.gutterWidth
        let gutterRight: CGFloat = 4

        for (i, info) in visibleLines.enumerated() {
            let label = lineNumberViews[i]
            label.stringValue = "\(info.lineNumber)"

            let labelHeight = label.font!.ascender - label.font!.descender + label.font!.leading
            // Text is drawn at the top of the fragment frame in macOS (flipped coords)
            let labelY = info.y + (info.textLineHeight - labelHeight) / 2

            label.frame = NSRect(
                x: 0,
                y: labelY,
                width: gutterWidth - gutterRight,
                height: labelHeight
            )
            label.isHidden = false
        }
    }

    private func lineStarts(of text: NSString) -> [Int] {
        let revision = characterRevision
        let editing = textStorage?.editedMask.contains(.editedCharacters) ?? false
        if !legacyFullLayout, !editing, let cache = lineStartsCache, cache.revision == revision { return cache.starts }
        var lineStarts: [Int] = [0]
        var searchStart = 0
        let textLength = text.length
        while searchStart < textLength {
            let nlRange = text.range(of: "\n", range: NSRange(location: searchStart, length: textLength - searchStart))
            if nlRange.location == NSNotFound { break }
            lineStarts.append(nlRange.location + 1)
            searchStart = nlRange.location + 1
        }
        lineStartsCache = editing ? nil : (revision, lineStarts)
        return lineStarts
    }

    public func clearLineNumbers() {
        lineNumberViews.forEach { $0.removeFromSuperview() }
        lineNumberViews.removeAll()
    }

    /// Forces TextKit 2 to lay out enough of the document that the gutter's
    /// next `repositionLineNumbers()` pass sees fresh fragment geometry.
    ///
    /// `repositionLineNumbers()` queries `textLayoutFragment(for:)` for each
    /// line start, which only returns a fragment once TextKit 2 has actually
    /// laid it out — normally true because scrolling/typing keeps the visible
    /// viewport laid out continuously. A full-content `string` swap (a
    /// host's in-place document switch) breaks that assumption: it
    /// replaces the text without going through the incremental edit path
    /// that keeps layout current, so the very next layout pass can read back
    /// fragments TextKit 2 hasn't recomputed yet — geometry left over from
    /// whatever was in `string` before. Called once, right after such a
    /// swap, this makes the following `repositionLineNumbers()` correct on
    /// the first frame instead of only self-healing on a later pass (which
    /// reads as a stale/garbled first line for one frame, or worse on rapid
    /// consecutive swaps where each stale frame is itself replaced mid-flight).
    ///
    /// Bounded rather than a full-document `ensureLayout` so this stays cheap
    /// on large files — a swap always lands scrolled to the top, so the first
    /// ~20k characters comfortably cover any realistic viewport.
    public func ensureLayoutForGutterRefresh() {
        guard let tlm = textLayoutManager,
              let cm = tlm.textContentManager else { return }
        let docRange = cm.documentRange
        let boundedLength = 20_000
        guard (string as NSString).length > boundedLength else {
            tlm.ensureLayout(for: docRange)
            return
        }
        if let end = cm.location(docRange.location, offsetBy: boundedLength),
           let boundedRange = NSTextRange(location: docRange.location, end: end) {
            tlm.ensureLayout(for: boundedRange)
        }
    }

    private func syncLineNumberPool(count: Int) {
        while lineNumberViews.count > count {
            lineNumberViews.removeLast().removeFromSuperview()
        }
        while lineNumberViews.count < count {
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .tertiaryLabelColor
            label.alignment = .right
            label.isEditable = false
            label.isSelectable = false
            label.isBordered = false
            label.drawsBackground = false
            addSubview(label)
            lineNumberViews.append(label)
        }
    }
}
#endif
