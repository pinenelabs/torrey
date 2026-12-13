//
//  MacEditorTextView+PhotoDrag.swift
//  TorreyEditor
//
//  Photo drag-and-drop gaps, lift/insertion animations, compact photo press
//  selection/autoscroll, file-drop detection, and Markdown pasteboard helpers
//  for MacEditorTextView.
//

#if os(macOS)
import Torrey
import AppKit

extension MacEditorTextView {

    // MARK: - Photo Drop Gaps

    // Presentation-only spacing: preserve character indexes and restore the original
    // paragraph attributes before any source edit. No placeholder newlines enter Undo.
    struct PhotoDropGap {
        var source: Int
        var rendered: Int
        var marker: NSRect
        var paragraph: NSRange?
        var original: NSAttributedString?
        var after: Bool
        var initialPointerY: CGFloat
        var topInset: CGFloat?
        var height: CGFloat = 0
        var animationFrom: CGFloat = 0
        var animationTo: CGFloat = 0
    }

    var photoDropGapHeight: CGFloat { photoDropGapSource.flatMap { photoDropGaps[$0]?.height } ?? 0 }
    static let photoDropTargetHeight: CGFloat = 24

    // Retain the activation point as the paragraph moves away from the pointer.
    func isInsidePhotoDropGap(_ y: CGFloat) -> Bool {
        guard let source = photoDropGapSource, let gap = photoDropGaps[source], let marker = photoDropIndicator else { return false }
        return y >= min(marker.minY, gap.initialPointerY) - 4 && y <= max(marker.maxY, gap.initialPointerY) + 4
    }

    func showPhotoDropGap(source: Int, rendered: Int, marker: NSRect, pointerY: CGFloat) {
        if photoDropGapSource == source {
            if photoDropGaps[source]?.animationTo == 0 { animatePhotoDropGaps(activeSource: source) }
            refreshPhotoDropGapMarker()
            return
        }
        let ns = string as NSString
        let range = ns.length > 0 ? ns.paragraphRange(for: NSRange(location: min(rendered, ns.length - 1), length: 0)) : nil
        // The origin already has its own collapse animation; don't overlay it.
        if let range, let liftedPhotoRange, NSIntersectionRange(range, liftedPhotoRange).length > 0 { return }
        if photoDropGaps[source] == nil {
            // Capture the baseline without any active overlays, including when two
            // destinations share a paragraph (before the last line and at EOF).
            textStorage?.beginEditing()
            restorePhotoDropGapAttributes()
            photoDropGaps[source] = PhotoDropGap(source: source, rendered: rendered, marker: marker,
                paragraph: rendered == 0 ? nil : range,
                original: range.flatMap { textStorage?.attributedSubstring(from: $0) },
                after: rendered == ns.length, initialPointerY: pointerY,
                topInset: rendered == 0 ? textContainerInset.height : nil)
            applyPhotoDropGapAttributes()
            textStorage?.endEditing()
        } else {
            photoDropGaps[source]?.initialPointerY = pointerY
        }
        photoDropGapSource = source
        animatePhotoDropGaps(activeSource: source)
    }

    private func refreshPhotoDropGapMarker() {
        guard let source = photoDropGapSource, let gap = photoDropGaps[source] else { return }
        var rect = gap.marker
        if let caret = insertionRect(at: gap.rendered) {
            if gap.after {
                let endsInReturn = string.utf16.last == 10 || string.utf16.last == 13
                rect.origin.y = endsInReturn ? caret.minY - gap.height : caret.maxY
            } else {
                rect.origin.y = caret.minY - gap.height
            }
        }
        // The indicator stays full-size while paragraph spacing animates around it.
        rect.size.height = Self.photoDropTargetHeight
        photoDropIndicator = rect
    }

    private func restorePhotoDropGapAttributes() {
        for gap in photoDropGaps.values {
            if let inset = gap.topInset { textContainerInset.height = inset }
            guard let range = gap.paragraph, let original = gap.original,
                  let storage = textStorage, NSMaxRange(range) <= storage.length,
                  (storage.string as NSString).substring(with: range) == original.string else { continue }
            original.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: original.length)) { value, local, _ in
                let target = NSRange(location: range.location + local.location, length: local.length)
                if let value { storage.addAttribute(.paragraphStyle, value: value, range: target) }
                else { storage.removeAttribute(.paragraphStyle, range: target) }
            }
        }
    }

    private func applyPhotoDropGapAttributes() {
        for gap in photoDropGaps.values where gap.height > 0 {
            if let inset = gap.topInset { textContainerInset.height = inset + gap.height }
            guard let range = gap.paragraph, let original = gap.original,
                  let storage = textStorage, NSMaxRange(range) <= storage.length,
                  (storage.string as NSString).substring(with: range) == original.string else { continue }
            // Compose overlays on the restored styles so shared paragraphs retain
            // both before/after contributions, independent of dictionary order.
            let current = storage.attributedSubstring(from: range)
            current.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: current.length)) { value, local, _ in
                let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                if gap.after { style.paragraphSpacing += gap.height }
                else { style.paragraphSpacingBefore += gap.height }
                storage.addAttribute(.paragraphStyle, value: style,
                    range: NSRange(location: range.location + local.location, length: local.length))
            }
        }
    }

    private func animatePhotoDropGaps(activeSource: Int?) {
        dropGapTimer?.invalidate(); dropGapTimer = nil
        for source in Array(photoDropGaps.keys) {
            let height = photoDropGaps[source]?.height ?? 0
            photoDropGaps[source]?.animationFrom = height
            photoDropGaps[source]?.animationTo = source == activeSource ? Self.photoDropTargetHeight : 0
        }
        dropGapAnimationStarted = ProcessInfo.processInfo.systemUptime
        guard shouldAnimatePhotoGap else { advancePhotoDropGapAnimation(fraction: 1); return }
        refreshPhotoDropGapMarker()
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tickPhotoDropGap), userInfo: nil, repeats: true)
        dropGapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func tickPhotoDropGap() {
        guard let started = dropGapAnimationStarted else { return }
        advancePhotoDropGapAnimation(fraction: (ProcessInfo.processInfo.systemUptime - started) / 0.18)
    }

    func advancePhotoDropGapAnimation(fraction: CGFloat) {
        guard dropGapAnimationStarted != nil else { return }
        let t = max(0, min(1, fraction))
        let eased = t * t * (3 - 2 * t)
        performWithoutScrolling {
            textStorage?.beginEditing()
            restorePhotoDropGapAttributes()
            for source in Array(photoDropGaps.keys) {
                guard var gap = photoDropGaps[source] else { continue }
                gap.height = gap.animationFrom + (gap.animationTo - gap.animationFrom) * eased
                photoDropGaps[source] = gap
            }
            if t == 1 { photoDropGaps = photoDropGaps.filter { $0.value.height > 0 } }
            applyPhotoDropGapAttributes()
            textStorage?.endEditing()
        }
        if t == 1 {
            dropGapTimer?.invalidate(); dropGapTimer = nil; dropGapAnimationStarted = nil
            if photoDropGaps.isEmpty { photoDropGapSource = nil; photoDropIndicator = nil }
        }
        refreshPhotoDropGapMarker()
    }

    func clearPhotoDropGap(animated: Bool = false) {
        if animated, !photoDropGaps.isEmpty, shouldAnimatePhotoGap {
            // Repeated outside-hover events must not restart the closing animation.
            if photoDropGaps.values.contains(where: { $0.animationTo != 0 }) { animatePhotoDropGaps(activeSource: nil) }
            return
        }
        dropGapTimer?.invalidate(); dropGapTimer = nil; dropGapAnimationStarted = nil
        // With no gap there is nothing to restore, and no reason for the
        // whole-document layout pass that suppressing scrolling makes.
        if !photoDropGaps.isEmpty {
            performWithoutScrolling {
                textStorage?.beginEditing()
                restorePhotoDropGapAttributes()
                textStorage?.endEditing()
            }
        }
        photoDropGaps.removeAll(); photoDropGapSource = nil; photoDropIndicator = nil
    }

    // MARK: - Photo Drag Preview & Collapse Animation

    var photoDragPreviewFrame: NSRect? { photoDragPreview?.frame }

    /// Visual only: collapse the photo paragraph without changing source or rendered indexes.
    func showPhotoDragPreview(_ range: NSRange, at point: NSPoint) {
        guard let content = window?.contentView, let host = content.superview else { return }
        if photoDragPreview == nil {
            guard range.location < string.utf16.count,
                  let attachment = textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                  let image = attachment.image else { return }
            let preview = PhotoDragPreviewView()
            preview.image = image
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.wantsLayer = true
            preview.layer?.zPosition = 1001
            preview.layer?.cornerRadius = 6
            preview.layer?.masksToBounds = true
            preview.alphaValue = 0.9
            let scale = min(1, 144 / max(1, image.size.width), 112 / max(1, image.size.height))
            preview.setFrameSize(NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale)))
            host.addSubview(preview, positioned: .above, relativeTo: nil)
            photoDragPreview = preview
            photoDragAnchor = photoPointer?.anchor ?? NSPoint(x: 0.5, y: 0.5)
            liftedPhotoRange = range
            if let storage = textStorage {
                let paragraph = (string as NSString).paragraphRange(for: range)
                collapsedPhotoParagraph = (paragraph, storage.attributedSubstring(from: paragraph))
                photoGapProgress = 0
                startPhotoGapAnimation(to: 1)
            }
        }
        guard let preview = photoDragPreview else { return }
        let cursor = convert(point, to: host)
        // The preview is smaller than the inline photo, so preserve the relative
        // grab point. Store it before the origin collapses or the view scrolls.
        preview.setFrameOrigin(NSPoint(
            x: cursor.x - photoDragAnchor.x * preview.frame.width,
            y: cursor.y - (host.isFlipped ? photoDragAnchor.y : 1 - photoDragAnchor.y) * preview.frame.height))
        needsDisplay = true
    }

    private var shouldAnimatePhotoGap: Bool {
        photoGapAnimationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func applyPhotoGapProgress(_ progress: CGFloat) {
        guard let saved = collapsedPhotoParagraph, let storage = textStorage,
              NSMaxRange(saved.range) <= storage.length,
              (storage.string as NSString).substring(with: saved.range) == saved.text.string else { return }
        photoGapProgress = progress
        let scale = max(0.0001, 1 - progress)
        let attrs = saved.text.attributes(at: 0, effectiveRange: nil)
        let style = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.paragraphSpacingBefore *= scale
        style.paragraphSpacing *= scale
        style.lineSpacing *= scale
        style.minimumLineHeight = max(0.01, style.minimumLineHeight * scale)
        if style.maximumLineHeight > 0 { style.maximumLineHeight *= scale }
        if progress == 1 { style.maximumLineHeight = 0.01 }
        let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: 14)
        let scaledFont = NSFont(descriptor: font.fontDescriptor, size: max(0.01, font.pointSize * scale)) ?? font
        let displayed = NSMutableAttributedString(attributedString: saved.text)
        displayed.addAttributes([.font: scaledFont, .foregroundColor: NSColor.clear, .paragraphStyle: style], range: NSRange(location: 0, length: displayed.length))
        saved.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: saved.text.length)) { value, range, _ in
            guard let original = value as? NSTextAttachment else { return }
            let attachment = NSTextAttachment()
            attachment.bounds = NSRect(x: 0, y: 0, width: original.bounds.width, height: max(0.01, original.bounds.height * scale))
            // Keep the lifted origin empty; reveal the newly placed image as its gap opens.
            if animatingInsertedPhoto, let image = original.image {
                let fullSize = original.bounds.size
                let visibleSize = attachment.bounds.size
                // Reveal from the top instead of squeezing the photo as its gap opens.
                attachment.image = NSImage(size: visibleSize, flipped: false) { _ in
                    image.draw(in: NSRect(x: 0, y: visibleSize.height - fullSize.height,
                        width: fullSize.width, height: fullSize.height), from: .zero,
                        operation: .sourceOver, fraction: 1)
                    return true
                }
            }
            else {
                // AppKit collapses an attachment with no image immediately, even
                // when bounds still specify its full height. A transparent image
                // preserves that geometry while the origin gap eases closed.
                attachment.image = NSImage(size: attachment.bounds.size, flipped: false) { _ in true }
            }
            displayed.addAttribute(.attachment, value: attachment, range: range)
        }
        performWithoutScrolling { storage.replaceCharacters(in: saved.range, with: displayed) }
    }

    func restorePhotoParagraph() {
        photoGapTimer?.invalidate(); photoGapTimer = nil; photoGapAnimation = nil
        let saved = collapsedPhotoParagraph
        collapsedPhotoParagraph = nil
        animatingInsertedPhoto = false
        if let saved, let storage = textStorage, NSMaxRange(saved.range) <= storage.length,
           (storage.string as NSString).substring(with: saved.range) == saved.text.string {
            performWithoutScrolling { storage.replaceCharacters(in: saved.range, with: saved.text) }
        }
        photoGapProgress = 0
    }

    private func startPhotoGapAnimation(to target: CGFloat) {
        photoGapTimer?.invalidate(); photoGapTimer = nil
        guard shouldAnimatePhotoGap else {
            applyPhotoGapProgress(target)
            if target == 0 { restorePhotoParagraph() }
            return
        }
        photoGapAnimation = (photoGapProgress, target, ProcessInfo.processInfo.systemUptime)
        // Hide the origin image immediately, then ease its paragraph height.
        applyPhotoGapProgress(photoGapProgress)
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tickPhotoGapAnimation), userInfo: nil, repeats: true)
        photoGapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func tickPhotoGapAnimation() {
        guard let animation = photoGapAnimation else { return }
        // Give the vacated image area more time to close as the photo lifts.
        let duration = animation.to == 1 ? 0.36 : 0.18
        advancePhotoGapAnimation(fraction: (ProcessInfo.processInfo.systemUptime - animation.started) / duration)
    }

    /// Deterministic interpolation also lets tests inspect intermediate layout and source mapping.
    func advancePhotoGapAnimation(fraction: CGFloat) {
        guard let animation = photoGapAnimation else { return }
        let t = min(1, max(0, fraction))
        let eased = t * t * (3 - 2 * t)
        applyPhotoGapProgress(animation.from + (animation.to - animation.from) * eased)
        if photoDragPreview != nil, let point = photoDragPoint { onPhotoDrag?(point, false) }
        if t == 1 {
            photoGapTimer?.invalidate(); photoGapTimer = nil; photoGapAnimation = nil
            if animation.to == 0 { restorePhotoParagraph() }
        }
    }

    func animatePhotoInsertion(_ range: NSRange) {
        guard shouldAnimatePhotoGap, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        restorePhotoParagraph()
        let paragraph = (string as NSString).paragraphRange(for: range)
        collapsedPhotoParagraph = (paragraph, storage.attributedSubstring(from: paragraph))
        animatingInsertedPhoto = true
        photoGapProgress = 1
        startPhotoGapAnimation(to: 0)
    }

    func clearPhotoDragPresentation(animated: Bool = false) {
        clearPhotoDropGap(animated: animated)
        photoDragPreview?.removeFromSuperview()
        photoDragPreview = nil
        photoDragPoint = nil
        if animated, collapsedPhotoParagraph != nil { startPhotoGapAnimation(to: 0) }
        else { restorePhotoParagraph() }
        liftedPhotoRange = nil
        photoDropIndicator = nil
        needsDisplay = true
    }

    func cancelPhotoInteraction(animated: Bool = false) {
        photoPointer = nil
        clearPhotoDragPresentation(animated: animated)
        onPhotoCancel?()
    }

    // MARK: - Compact Photo Press

    /// A press that began on a `.compact` photo, tracked across `mouseDragged` and `mouseUp`
    /// as the checkbox and photo pointers are: where it began, its click count, the photo's
    /// reference (source range) and its nearer edge, and whether it became a drag. The
    /// anchor is held by the photo, in source terms, and placed in the current rendered text
    /// on every update, so a render in between (a block shown raw) cannot leave it stale.
    struct CompactPhotoPress {
        let start: NSPoint
        let clicks: Int
        let reference: NSRange
        let anchorAfter: Bool
        var dragging = false
        var windowPoint: NSPoint
    }

    func cancelCompactPhotoPress() {
        compactPress = nil
        compactPressTimer?.invalidate()
        compactPressTimer = nil
    }

    func beginCompactPhotoPress(_ event: NSEvent, at point: NSPoint, photo: (range: NSRange, reference: NSRange)) {
        window?.makeFirstResponder(self)
        cancelCompactPhotoPress()
        let after = boundingRect(for: photo.range).map { point.x >= $0.midX } ?? false
        compactPress = CompactPhotoPress(start: point, clicks: event.clickCount, reference: photo.reference,
                                         anchorAfter: after, windowPoint: event.locationInWindow)
    }

    func dragCompactPhotoPress(_ event: NSEvent) {
        guard var press = compactPress else { return }
        press.windowPoint = event.locationInWindow
        let point = convert(event.locationInWindow, from: nil)
        if !press.dragging, hypot(point.x - press.start.x, point.y - press.start.y) < 4 { compactPress = press; return }
        press.dragging = true
        compactPress = press
        _ = autoscroll(with: event)
        extendCompactPhotoSelection()
        // Held outside the visible text, the selection keeps scrolling and growing.
        if !visibleRect.contains(convert(press.windowPoint, from: nil)) {
            if compactPressTimer == nil {
                let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(compactPressTimerFired),
                                  userInfo: nil, repeats: true)
                RunLoop.main.add(timer, forMode: .common)
                compactPressTimer = timer
            }
        } else {
            compactPressTimer?.invalidate()
            compactPressTimer = nil
        }
    }

    @objc private func compactPressTimerFired() {
        // The release went elsewhere (the app lost the mouse mid-drag): the press is over.
        guard NSEvent.pressedMouseButtons & 1 != 0 else { cancelCompactPhotoPress(); return }
        compactPhotoAutoscrollTick()
    }

    /// One step of a drag held outside the visible text: scroll toward the pointer, then
    /// extend the selection to where the pointer now is in the text.
    func compactPhotoAutoscrollTick() {
        guard let press = compactPress, press.dragging else { cancelCompactPhotoPress(); return }
        let point = convert(press.windowPoint, from: nil)
        let visible = visibleRect
        guard !visible.contains(point) else { compactPressTimer?.invalidate(); compactPressTimer = nil; return }
        let target = NSRect(x: min(max(point.x, bounds.minX), bounds.maxX - 1),
                            y: min(max(point.y, bounds.minY), bounds.maxY - 1), width: 1, height: 1)
        scrollToVisible(target)
        extendCompactPhotoSelection()
    }

    /// Selects from the photo's nearer edge, placed in the current text, to the pointer.
    private func extendCompactPhotoSelection() {
        guard let press = compactPress else { return }
        let anchor = compactPhotoEdge?(press.reference, press.anchorAfter) ?? 0
        // Outside the visible text the head is the visible edge nearest the pointer: text
        // beyond it may not be laid out yet, and the timer scrolls it into view step by step.
        let visible = visibleRect
        let pointer = convert(press.windowPoint, from: nil)
        let point = NSPoint(x: min(max(pointer.x, visible.minX), visible.maxX - 1),
                            y: min(max(pointer.y, visible.minY), visible.maxY - 1))
        let head = characterIndexForInsertion(at: point)
        let length = (string as NSString).length
        let low = min(max(0, min(anchor, head)), length), high = min(max(0, max(anchor, head)), length)
        setSelectedRange(NSRange(location: low, length: high - low))
    }

    func endCompactPhotoPress() {
        guard let press = compactPress else { return }
        cancelCompactPhotoPress()
        guard !press.dragging else { return }
        // Found again from the current render: only that same photo is selected.
        guard let photo = compactPhotoAtPoint?(press.start), photo.reference == press.reference else { return }
        switch press.clicks {
        case 1:
            setSelectedRange(photo.range)
        case 2:
            setSelectedRange(photo.range)
            onCompactPhotoDoubleClick?(photo.range)
        default:
            setSelectedRange(selectionRange(forProposedRange: photo.range, granularity: .selectByParagraph))
        }
    }

    // MARK: - Markdown Pasteboard & File Drops

    private static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    func copyMarkdown(to pasteboard: NSPasteboard, cutting: Bool) -> Bool {
        guard let source = sourceForSelection?(selectedRange()) else { return false }
        guard !cutting || isEditable else { return false }
        let item = NSPasteboardItem()
        item.setString(source, forType: .string)
        item.setData(Data(source.utf8), forType: Self.markdownType)
        pasteboard.clearContents()
        if pasteboard.writeObjects([item]), cutting {
            _ = replaceMarkdownSelection?("")
        }
        return true
    }

    func pasteMarkdown(from pasteboard: NSPasteboard) -> Bool {
        let markdown = pasteboard.data(forType: Self.markdownType).flatMap { String(data: $0, encoding: .utf8) }
        if let text = markdown ?? pasteboard.string(forType: .string), pasteListItem?(text) == true { return true }
        guard let markdown else { return false }
        return replaceMarkdownSelection?(markdown) == true
    }

    func isFileDrop(_ sender: any NSDraggingInfo) -> Bool {
        let types = sender.draggingPasteboard.types ?? []
        return types.contains(.fileURL) || NSFilePromiseReceiver.readableDraggedTypes.contains { types.contains(NSPasteboard.PasteboardType($0)) }
    }

    func updateFileDrag(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEditable else { onFileDropEnded?(); return [] }
        if let event = NSApp.currentEvent { autoscroll(with: event) }
        let point = convert(sender.draggingLocation, from: nil)
        return onFileDropTarget?(point, false) == true ? .copy : []
    }
}

/// The preview must never intercept the drag or become a second drop target.
private final class PhotoDragPreviewView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
