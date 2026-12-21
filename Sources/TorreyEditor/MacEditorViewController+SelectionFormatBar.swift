//
//  MacEditorViewController+SelectionFormatBar.swift
//  TorreyEditor
//
//  Shows, places and hides the floating format bar above a selection
//  (`showsSelectionFormatBar`), and applies its actions.
//

#if os(macOS)
import AppKit

extension MacEditorViewController {

    // MARK: - Selection Format Bar

    /// Queues one `updateSelectionFormatBar()`. Returns at once while the bar is off, or
    /// hidden with a collapsed selection, so typing costs nothing.
    func scheduleSelectionFormatBarUpdate() {
        guard showsSelectionFormatBar, isViewLoaded, let textView else { return }
        let isShown = selectionFormatBar.map { !$0.isHidden } ?? false
        guard isShown || textView.selectedRange().length > 0, !selectionFormatBarUpdatePending else { return }
        selectionFormatBarUpdatePending = true
        // Run-loop ordering: the update must run after NSTextView's mouse-tracking loop has
        // returned and after the layout pass the selection change triggers, so that it reads
        // the final selection and the viewport TextKit has laid out for it. A main-actor Task
        // gives no such ordering relative to AppKit's tracking loop and layout.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectionFormatBarUpdatePending = false
            self.updateSelectionFormatBar()
        }
    }

    /// Shows the bar just above the selection when the editor can format it, keeping it the
    /// topmost view; otherwise hides it at once.
    func updateSelectionFormatBar() {
        guard let rects = selectionFormatBarSelectionRects(), let visible = selectionFormatBarVisibleArea() else {
            selectionFormatBar?.isHidden = true
            return
        }
        let bar = selectionFormatBar ?? makeSelectionFormatBar()
        guard let frame = MacSelectionFormatBar.placement(barSize: bar.frame.size, selection: rects.selection,
                                                          anchor: rects.firstWord, visible: visible) else {
            bar.isHidden = true
            return
        }
        // Above everything in the container, including views added after the bar was.
        if view.subviews.last !== bar { view.addSubview(bar, positioned: .above, relativeTo: nil) }
        bar.frame = frame
        guard bar.isHidden else { return }
        bar.isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            bar.alphaValue = 1
        } else {
            bar.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                bar.animator().alphaValue = 1
            }
        }
    }

    private func makeSelectionFormatBar() -> MacSelectionFormatBar {
        let bar = MacSelectionFormatBar()
        bar.isHidden = true
        bar.scrollTarget = scrollView
        bar.onAction = { [weak self] action in self?.performSelectionFormatAction(action) }
        view.addSubview(bar)
        selectionFormatBar = bar
        return bar
    }

    /// The selected text TextKit has laid out in its viewport, and its first word if it has
    /// one, in `view` coordinates, while the bar may show; nil otherwise. Only that text is
    /// measured, never the rest of the selection or anything outside the viewport, so a
    /// Select All of a long document costs no more than a screen of text.
    func selectionFormatBarSelectionRects() -> (selection: NSRect, firstWord: NSRect?)? {
        guard showsSelectionFormatBar, isViewLoaded, let textView, let window = view.window,
              window.isKeyWindow || !selectionFormatBarRequiresKeyWindow,
              window.firstResponder === textView, isEditable, mode != .lists,
              !textView.hasMarkedText(), !textView.isTrackingPointer,
              textView.selectedRanges.count == 1 else { return nil }
        // Display coordinates: the text view's own string, so no source mapping.
        let selection = textView.selectedRange()
        guard selection.length > 0, let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange,
              let start = content.location(content.documentRange.location, offsetBy: selection.location),
              let end = content.location(start, offsetBy: selection.length),
              let selected = NSTextRange(location: start, end: end),
              let shown = selected.intersection(viewport), !shown.isEmpty else { return nil }
        var union = NSRect.null
        layout.enumerateTextSegments(in: shown, type: .selection, options: [.rangeNotRequired]) { _, frame, _, _ in
            if frame.height > 0 { union = union.union(frame) }
            return true
        }
        guard !union.isNull else { return nil }
        let origin = textView.textContainerOrigin
        func inView(_ frame: NSRect) -> NSRect { textView.convert(frame.offsetBy(dx: origin.x, dy: origin.y), to: view) }
        return (inView(union), selectionFormatBarFirstWordFrame(in: shown, layout: layout).map(inView))
    }

    /// The first line of the first word in `shown` with a visible frame, in text container
    /// coordinates; nil when none of its first 64 words has one. Of a word the selection starts
    /// inside, only the selected part counts. `.byWords` skips punctuation, so Markdown markers
    /// are never the word, and list numbers and a task's `x` are passed over unmeasured
    /// (`MacSelectionFormatBar.isInListMarker`). Only words inside `shown`, in the viewport,
    /// are measured.
    private func selectionFormatBarFirstWordFrame(in shown: NSTextRange, layout: NSTextLayoutManager) -> NSRect? {
        // The storage's own string, which `textView.string` would copy whole.
        guard let content = layout.textContentManager, let string = textView.textStorage?.mutableString else { return nil }
        let documentStart = content.documentRange.location
        let range = NSRange(location: content.offset(from: documentStart, to: shown.location),
                            length: content.offset(from: shown.location, to: shown.endLocation))
        var frame: NSRect?, tried = 0
        string.enumerateSubstrings(in: range, options: [.byWords, .substringNotRequired]) { _, found, _, stop in
            let word = NSIntersectionRange(found, range)
            if word.length > 0, !MacSelectionFormatBar.isInListMarker(word, in: string),
               let start = content.location(documentStart, offsetBy: word.location),
               let end = content.location(start, offsetBy: word.length), let selected = NSTextRange(location: start, end: end) {
                // Only the first segment: a word wrapped across lines counts by its first line.
                layout.enumerateTextSegments(in: selected, type: .selection, options: [.rangeNotRequired]) { _, segment, _, _ in
                    if segment.width > 0, segment.height > 0 { frame = segment }
                    return false
                }
            }
            tried += 1
            if frame != nil || tried == 64 { stop.pointee = true }
        }
        return frame
    }

    /// Where text shows, in `view` coordinates: the clip view, less the toolbar overlap and
    /// the status-bar inset (`contentInsets`), and less the find bar where it covers it.
    func selectionFormatBarVisibleArea() -> NSRect? {
        let insets = scrollView.contentInsets
        let frame = scrollView.convert(scrollView.bounds, to: view)
        let inset = NSRect(x: frame.minX + insets.left, y: frame.minY + insets.bottom,
                           width: frame.width - insets.left - insets.right,
                           height: frame.height - insets.top - insets.bottom)
        // `view` is unflipped: the top inset comes off maxY. The clip view normally spans the
        // insets (text scrolls under the toolbar); intersecting also covers one that does not.
        let clip = scrollView.contentView
        var visible = clip.convert(clip.bounds, to: view).intersection(inset)
        if scrollView.isFindBarVisible, let findBar = scrollView.findBarView, !findBar.isHidden, findBar.window != nil {
            let band = findBar.convert(findBar.bounds, to: view)
            if band.intersects(visible) {
                // Keep the larger part of the text area beside the bar.
                let below = band.minY - visible.minY, above = visible.maxY - band.maxY
                visible = below >= above
                    ? NSRect(x: visible.minX, y: visible.minY, width: visible.width, height: below)
                    : NSRect(x: visible.minX, y: band.maxY, width: visible.width, height: above)
            }
        }
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        return visible
    }

    /// Applies a bar action exactly as the Format popover's button does. The bar stays up:
    /// the selection usually survives, so the action can be toggled again.
    func performSelectionFormatAction(_ action: MacSelectionFormatBar.Action) {
        switch action {
        case .subtitle: toggleHeading(level: 2)
        case .heading: toggleHeading(level: 3)
        case .checklist: toggleCheckboxOnCurrentLine()
        case .codeBlock: insertCodeBlock()
        }
        scheduleSelectionFormatBarUpdate()
    }

    /// A press in the text view hides the bar at once: a drag posts no selection change until
    /// it ends, so the bar would otherwise sit stale over the old selection. Its release
    /// brings the bar back over the new selection.
    func selectionFormatBarMousePressChanged(_ pressed: Bool) {
        if pressed {
            selectionFormatBar?.isHidden = true
        } else {
            scheduleSelectionFormatBarUpdate()
        }
    }

    /// The bar shows only in the key window.
    @objc func selectionFormatBarWindowKeyDidChange(_ notification: Notification) {
        guard showsSelectionFormatBar, isViewLoaded, let window = view.window,
              (notification.object as? NSWindow) === window else { return }
        scheduleSelectionFormatBarUpdate()
    }

    /// Dragging an overlay scroller holds the mouse down over the text, so the bar hides
    /// while it scrolls (`isTrackingPointer`). Releasing the scroller changes no selection,
    /// so the end of the live scroll brings the bar back.
    @objc func selectionFormatBarLiveScrollDidEnd(_ notification: Notification) {
        scheduleSelectionFormatBarUpdate()
    }
}
#endif
