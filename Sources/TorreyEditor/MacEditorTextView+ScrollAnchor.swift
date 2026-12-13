//
//  MacEditorTextView+ScrollAnchor.swift
//  TorreyEditor
//
//  Character/storage revision observation, scroll suppression, live-resize
//  scroll anchoring, and viewport-anchored layout preservation for
//  MacEditorTextView.
//

#if os(macOS)
import Torrey
import AppKit

extension MacEditorTextView {

    // MARK: - Character Revision

    /// Changes whenever the text storage's characters change, however they
    /// change (typing, composition, undo, programmatic edits), so text read
    /// earlier can be reused without comparing it. Attribute-only edits keep it.
    var characterRevision: Int {
        observeCharacterEditsIfNeeded()
        return characterEdits
    }

    /// Changes whenever the text storage processes an edit of any kind
    /// (characters or attributes), however it is made. A state describing
    /// the storage's attributes stays valid while this keeps the value it
    /// had when the state was made: the sentinel for Text and Highlight splices.
    var storageEditRevision: Int {
        observeCharacterEditsIfNeeded()
        return storageEdits
    }

    /// Counts the storage edits processed while a composition changed the
    /// text (`isChangingTextComposition`): with `storageEditRevision`, it
    /// tells whether only a composition edited the storage since some point.
    var compositionEditRevision: Int {
        observeCharacterEditsIfNeeded()
        return compositionEdits
    }

    private func observeCharacterEditsIfNeeded() {
        guard let storage = textStorage, storage !== observedStorage else { return }
        let center = NotificationCenter.default
        if let observedStorage { center.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: observedStorage) }
        observedStorage = storage
        // Reads from another storage are not current either.
        characterEdits &+= 1
        storageEdits &+= 1
        center.addObserver(self, selector: #selector(editorStorageDidProcessEditing(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: storage)
    }

    @objc private func editorStorageDidProcessEditing(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage else { return }
        storageEdits &+= 1
        if isChangingTextComposition { compositionEdits &+= 1 }
        if storage.editedMask.contains(.editedCharacters) { characterEdits &+= 1 }
    }

    // MARK: - Scroll Suppression

    public func beginScrollSuppression() {
        suppressScrollToVisible = true
    }

    public func endScrollSuppression() {
        suppressScrollToVisible = false
    }

    /// Execute `block` with scroll suppression active.
    ///
    /// Saves the scroll position before the block, applies attribute changes,
    /// then forces TextKit 2 to complete layout before restoring the viewport.
    /// The layout-before-restore ordering is critical: if we restore the scroll
    /// origin before layout completes, NSScrollView's content-size update will
    /// clamp or re-adjust the position through NSClipView.constrainBoundsRect,
    /// bypassing the adjustScroll override entirely.
    ///
    /// For large documents and mapped changes near the bottom of a scrolled
    /// document, keep the first visible layout fragment in place (see
    /// `restoreViewport`). Laying out the whole document
    /// costs ~0.9 s at 2 MB, and keeps every text element cached, so every
    /// later edit pays TextKit to shift the elements after it. `mapping`
    /// finds that fragment's text again when the block changes the text in
    /// ways a single change cannot describe (a Render re-render).
    ///
    /// Suppression remains active for one additional run-loop turn after restore
    /// to absorb any deferred adjustScroll calls that fire during the same pass.
    ///
    /// When `highlightScrollSuppression` debug flag is OFF, just runs the block.
    public func performWithoutScrolling(mapping: ViewportMapping? = nil, _ block: () -> Void) {
        guard DebugSettings.shared.highlightScrollSuppression else {
            block()
            return
        }
        let anchors = anchorsViewport || (mapping != nil && viewportIncludesDocumentEnd)
        // An enclosing call keeps the viewport across the whole change.
        if anchors && anchoringDepth > 0 {
            block()
            return
        }

        let savedOrigin = enclosingScrollView?.contentView.bounds.origin
        let savedTopInset = enclosingScrollView?.contentInsets.top ?? 0
        // Lists mode hides this view outside the scroll view, whose document is
        // then the native table: no viewport depends on this view's height.
        let isScrolledDocument = enclosingScrollView?.documentView.map { isDescendant(of: $0) } ?? false
        let anchor = anchors ? viewportAnchor(mapping: mapping) : nil

        scrollPreservationDepth += 1
        beginScrollSuppression()
        if anchors { anchoringDepth += 1 }
        block()
        if anchors { anchoringDepth -= 1 }

        if anchors {
            // The block may have moved this view out of the scroll view (Lists).
            if enclosingScrollView?.documentView.map({ isDescendant(of: $0) }) ?? false {
                restoreViewport(anchor, mapping: mapping, savedOrigin: savedOrigin, savedTopInset: savedTopInset)
            }
        } else {
            // Force TextKit 2 to complete layout for the document range so the
            // content view size is stable before we restore the scroll origin.
            // Without this, NSScrollView may re-adjust the position after layout
            // completes in a later run-loop pass, overwriting our restore.
            // Outside a scrolled document it would only lay out the whole text
            // for nothing; TextKit still lays out any range asked for geometry.
            if isScrolledDocument, let tlm = textLayoutManager,
               let docRange = tlm.textContentManager?.documentRange {
                tlm.ensureLayout(for: docRange)
            }

            // Restore the scroll origin now that layout is stable and the content
            // size is final. adjustScroll is still suppressed at this point.
            if var savedOrigin, let scrollView = enclosingScrollView {
                // Initial layout may discover the toolbar while styling text.
                // Preserve the position below that toolbar, not the stale origin.
                savedOrigin.y += savedTopInset - scrollView.contentInsets.top
                scrollView.contentView.scroll(to: savedOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        scrollPreservationDepth -= 1
        if scrollPreservationDepth == 0, let resizeAnchor = pendingLiveResizeScrollAnchor {
            pendingLiveResizeScrollAnchor = nil
            restoreScrollAnchor(resizeAnchor)
        }

        // Run-loop ordering: AppKit can enqueue deferred adjustScroll /
        // setNeedsDisplay layout passes during this turn; clearing suppression
        // on the next main run-loop turn absorbs them cleanly.
        DispatchQueue.main.async { [weak self] in
            self?.endScrollSuppression()
        }
    }

    // MARK: - Live Resize Scroll Anchor

    /// Where the visible text area (below the scroll view's top content inset)
    /// began when a live resize started: how far below the top of the line at
    /// `index`, or — while the document's top margin is showing (`index` nil) —
    /// how far below this view's top, since Render mode can change that margin.
    struct ScrollAnchor {
        let index: Int?
        let offset: CGFloat
    }

    var hasLiveResizeScrollAnchor: Bool {
        liveResizeScrollAnchor != nil || pendingLiveResizeScrollAnchor != nil
    }

    /// The enclosing scroll view when this view is its document (not in Lists
    /// mode, where the scroll view shows the native table instead).
    var scrollViewShowingSelf: NSScrollView? {
        guard let scrollView = enclosingScrollView, let document = scrollView.documentView,
              isDescendant(of: document) else { return nil }
        return scrollView
    }

    /// The visible text area's top, in this view's coordinates.
    private func visibleTextTop(in scrollView: NSScrollView) -> CGFloat {
        let clipTop = NSPoint(x: 0, y: scrollView.contentView.bounds.minY + scrollView.contentInsets.top)
        return convert(clipTop, from: scrollView.contentView).y
    }

    func captureScrollAnchor() -> ScrollAnchor? {
        guard let scrollView = scrollViewShowingSelf, let layout = textLayoutManager,
              let content = layout.textContentManager else { return nil }
        let viewTop = visibleTextTop(in: scrollView)
        let top = viewTop - textContainerOrigin.y
        // The container's top margin is showing (a document at its top, or a
        // short note): keep this view's top where it is, below the toolbar.
        if top <= 0 { return ScrollAnchor(index: nil, offset: viewTop - bounds.minY) }
        // Only the viewport's fragments are needed; the visible top is in it,
        // or below the last line when a short document is scrolled to its end.
        var fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: top))
        if fragment == nil {
            layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: [.reverse]) {
                fragment = $0
                return false
            }
        }
        guard let fragment,
              let line = fragment.textLineFragments.first(where: {
                  fragment.layoutFragmentFrame.minY + $0.typographicBounds.maxY > top
              }) ?? fragment.textLineFragments.last else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let lineTop = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY
        return ScrollAnchor(index: start + line.characterRange.location, offset: top - lineTop)
    }

    func restoreScrollAnchor(_ anchor: ScrollAnchor) {
        guard let scrollView = scrollViewShowingSelf, let viewTop = anchoredViewTop(anchor) else { return }
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let target = convert(NSPoint(x: 0, y: viewTop), to: clip).y
        let minimum = -insets.top
        let maximum = max(minimum, convert(bounds, to: clip).maxY - clip.bounds.height + insets.bottom)
        let originY = min(max(minimum, target - insets.top), maximum)
        guard abs(originY - clip.bounds.minY) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Where `anchor` puts the visible text area's top in the current layout,
    /// in this view's coordinates.
    private func anchoredViewTop(_ anchor: ScrollAnchor) -> CGFloat? {
        guard let index = anchor.index else { return bounds.minY + anchor.offset }
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: index),
              let range = NSTextRange(location: location, end: location) else { return nil }
        // Lays out (at most) the anchor's paragraph in the reflowed width.
        layout.ensureLayout(for: range)
        guard let fragment = layout.textLayoutFragment(for: location) else { return nil }
        let relative = index - content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard let line = fragment.textLineFragments.first(where: { NSLocationInRange(relative, $0.characterRange) })
                ?? fragment.textLineFragments.first else { return nil }
        return fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + anchor.offset + textContainerOrigin.y
    }

    // MARK: - Viewport-Anchored Preservation

    /// Whether `performWithoutScrolling` keeps the viewport by an anchor fragment.
    var anchorsViewport: Bool {
        !legacyFullLayout && (textStorage?.length ?? 0) >= viewportAnchoringThreshold
            && (enclosingScrollView?.documentView.map { isDescendant(of: $0) } ?? false)
    }

    /// Even below the character threshold, a document with many short lines
    /// can be very tall. Forcing full layout while editing its last screen
    /// can leave the clip view beyond TextKit's next height estimate, with
    /// a blinking caret but no text drawn. Check the pre-edit viewport range
    /// because the frame height itself may still be an estimate.
    private var viewportIncludesDocumentEnd: Bool {
        guard !legacyFullLayout, let scroll = scrollViewShowingSelf,
              scroll.contentView.bounds.minY > 0, let layout = textLayoutManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return false }
        return viewport.endLocation.compare(layout.documentRange.endLocation) == .orderedSame
    }

    /// How a viewport anchor's offset in the text shown before a change maps
    /// to the text shown after it, through source coordinates. `toSource` is
    /// called before the change, `fromSource` after it.
    public struct ViewportMapping {
        /// Converts an offset in the old presentation to its source offset.
        public let toSource: (Int) -> Int
        /// Converts a source offset to its offset in the new presentation.
        public let fromSource: (Int) -> Int
        /// Creates mappings around a presentation update.
        public init(toSource: @escaping (Int) -> Int, fromSource: @escaping (Int) -> Int) {
            self.toSource = toSource
            self.fromSource = fromSource
        }
    }

    /// The first layout fragment showing at the top of the visible area.
    private struct ViewportAnchor {
        /// The fragment's first character in the text shown, and in source
        /// coordinates when a mapping gave them.
        let offset: Int
        let sourceOffset: Int?
        let text: NSString
        let revision: Int
        /// The fragment's top edge below the top of the visible area (≤ 0 when
        /// it starts above it).
        let distanceFromTop: CGFloat
        /// How many code units the viewport showed.
        let viewportLength: Int
    }

    private func viewportAnchor(mapping: ViewportMapping?) -> ViewportAnchor? {
        guard let scrollView = enclosingScrollView, let layout = textLayoutManager, let content = layout.textContentManager,
              let storage = textStorage, let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        let originY = textContainerOrigin.y
        let start = content.documentRange.location
        var found: (offset: Int, distance: CGFloat)?
        // Only the laid-out viewport: fragments after it may have no geometry yet.
        layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            let frame = fragment.layoutFragmentFrame
            guard frame.maxY + originY > top else { return true }
            found = (content.offset(from: start, to: fragment.rangeInElement.location), frame.minY + originY - top)
            return false
        }
        guard let found else { return nil }
        // Without a mapping, the text before the change finds the anchor again.
        return ViewportAnchor(offset: found.offset, sourceOffset: mapping.map { $0.toSource(found.offset) },
                              text: mapping == nil ? (storage.string as NSString).copy() as! NSString : "",
                              revision: characterRevision,
                              distanceFromTop: found.distance,
                              viewportLength: content.offset(from: viewport.location, to: viewport.endLocation))
    }

    /// Scrolls so the anchor fragment keeps its distance from the top of the
    /// visible area, laying out only the text around it and the viewport.
    ///
    /// TextKit estimates the height of text it has not laid out, so the anchor
    /// may now sit at another height in the document, and keeping the scroll
    /// origin would move the visible text. Laying out text above the anchor
    /// also moves it, so what the next display lays out there (the viewport's
    /// overdraw) is laid out before the anchor is measured; decorations only
    /// read the viewport's layout (`decorationWindow`). Nothing scrolls during
    /// later layout passes: that leaves `characterIndexForInsertion(at:)`
    /// answering the document end. With no anchor, the origin is restored as
    /// it was.
    private func restoreViewport(_ anchor: ViewportAnchor?, mapping: ViewportMapping?, savedOrigin: NSPoint?, savedTopInset: CGFloat) {
        guard let scrollView = enclosingScrollView, var origin = savedOrigin else { return }
        let layout = textLayoutManager
        origin.y += savedTopInset - scrollView.contentInsets.top
        if let anchor, let layout, let content = layout.textContentManager, let storage = textStorage, storage.length > 0 {
            let offset = min(max(0, anchorOffset(anchor, mapping: mapping, in: storage.string as NSString)), storage.length - 1)
            let documentStart = content.documentRange.location
            let margin = Self.anchorLayoutMargin + 2 * anchor.viewportLength
            if let location = content.location(documentStart, offsetBy: offset),
               let from = content.location(documentStart, offsetBy: max(0, offset - margin)),
               let to = content.location(documentStart, offsetBy: min(storage.length, offset + anchor.viewportLength + margin)),
               let range = NSTextRange(location: from, end: to) {
                layout.ensureLayout(for: range)
                if let fragment = layout.textLayoutFragment(for: location) {
                    let anchorY = fragment.layoutFragmentFrame.minY + textContainerOrigin.y
                    origin.y = anchorY - anchor.distanceFromTop - scrollView.contentInsets.top
                }
            }
        }
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layout?.textViewportLayoutController.layoutViewport()
    }

    /// Code units laid out before the anchor (and after the viewport), besides
    /// twice the viewport's length, when restoring it: more than the
    /// viewport's overdraw, whose layout would otherwise move it.
    static let anchorLayoutMargin = 4096

    /// The anchor's offset in `text`: through the mapping when given;
    /// otherwise unchanged when only text after it changed, and moved by the
    /// change in length when only text before it did.
    private func anchorOffset(_ anchor: ViewportAnchor, mapping: ViewportMapping?, in text: NSString) -> Int {
        if let mapping, let source = anchor.sourceOffset { return mapping.fromSource(source) }
        guard characterRevision != anchor.revision,
              let change = MarkdownEditing.codeUnitDifference(from: anchor.text, to: text) else { return anchor.offset }
        if anchor.offset <= change.range.location { return anchor.offset }
        if anchor.offset >= NSMaxRange(change.range) {
            return anchor.offset + (text.length - anchor.text.length)
        }
        return anchor.offset
    }
}
#endif
