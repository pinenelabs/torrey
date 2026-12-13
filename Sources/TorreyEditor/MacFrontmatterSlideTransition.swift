#if os(macOS)
import AppKit
import QuartzCore

/// Transient, hit-transparent viewport overlay that animates frontmatter
/// sliding into and out of place while `MacEditorTextView` holds the committed
/// target `NSTextStorage` state underneath.
final class FrontmatterTransitionOverlayView: NSView {
    let frontmatterView: FrontmatterSliceView
    let bodyView: FrontmatterSliceView?
    let backgroundFill: NSColor
    let collapsedFrontmatterY: CGFloat
    let expandedFrontmatterY: CGFloat

    init(
        frame: NSRect,
        backgroundFill: NSColor,
        appearance: NSAppearance?,
        frontmatterView: FrontmatterSliceView,
        bodyView: FrontmatterSliceView?,
        collapsedFrontmatterY: CGFloat,
        expandedFrontmatterY: CGFloat
    ) {
        self.frontmatterView = frontmatterView
        self.bodyView = bodyView
        self.backgroundFill = backgroundFill
        self.collapsedFrontmatterY = collapsedFrontmatterY
        self.expandedFrontmatterY = expandedFrontmatterY
        super.init(frame: frame)
        self.appearance = appearance
        wantsLayer = true
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if let bodyView {
            addSubview(bodyView)
        }
        addSubview(frontmatterView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        backgroundFill.setFill()
        dirtyRect.fill()
    }

    /// Current progress in `[0, 1]` where `0` is collapsed and `1` is expanded,
    /// sampled from the Core Animation presentation layer for mid-flight reversal.
    func currentExpandedFraction() -> CGFloat {
        let span = expandedFrontmatterY - collapsedFrontmatterY
        guard span > 0.5 else { return 1 }
        let currentY = frontmatterView.layer?.presentation()?.frame.minY ?? frontmatterView.frame.minY
        return min(1, max(0, (currentY - collapsedFrontmatterY) / span))
    }
}

final class FrontmatterSliceView: NSView {
    let image: NSImage

    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }
}

struct FrontmatterTransitionMetrics: Equatable {
    let frontmatterBottom: CGFloat
    let bodyGlyphTop: CGFloat
    let contentHeight: CGFloat
}

/// Shared expand/collapse slice and animation geometry for frontmatter
/// disclosure slides.
struct FrontmatterSlideGeometry: Equatable {
    let overlayFrame: NSRect
    let expandedSplitY: CGFloat
    let collapsedSplitY: CGFloat
    let frontmatterCaptureRect: NSRect
    let bodyCaptureRect: NSRect?
    let collapsedFrontmatterY: CGFloat
    let expandedFrontmatterY: CGFloat
    let collapsedBodyY: CGFloat
    let expandedBodyY: CGFloat

    static func pixelAligned(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let safeScale = max(1, scale)
        return (value * safeScale).rounded() / safeScale
    }

    static func expandedSplitY(
        expanded: FrontmatterTransitionMetrics,
        collapsedTopLimit: CGFloat,
        contentBottom: CGFloat,
        scale: CGFloat
    ) -> CGFloat {
        let headroom = max(
            0,
            min(10, collapsedTopLimit, expanded.bodyGlyphTop - expanded.frontmatterBottom)
        )
        return min(contentBottom, pixelAligned(expanded.bodyGlyphTop - headroom, scale: scale))
    }

    init?(
        expanding: Bool,
        collapsed: FrontmatterTransitionMetrics,
        expanded: FrontmatterTransitionMetrics,
        expandedSplitY: CGFloat,
        clipBounds: NSRect,
        topContentInset: CGFloat,
        visibleTopInTextView: CGFloat,
        textViewWidth: CGFloat,
        postUpdateContentBottom: CGFloat,
        hasBodyContent: Bool,
        scale: CGFloat
    ) {
        let visibleTopInClip = clipBounds.minY + topContentInset
        let visibleHeight = clipBounds.maxY - visibleTopInClip
        let shiftY = expanded.bodyGlyphTop - collapsed.bodyGlyphTop

        guard shiftY > 2,
              visibleHeight > 8,
              expandedSplitY > 1 else {
            return nil
        }
        if expanding, visibleTopInTextView >= expanded.bodyGlyphTop {
            return nil
        }

        let actualHeadroom = expanded.bodyGlyphTop - expandedSplitY
        let collapsedSplitY = max(0, Self.pixelAligned(collapsed.bodyGlyphTop - actualHeadroom, scale: scale))

        let bodyOriginY = expanding ? expandedSplitY : collapsedSplitY
        let bodyCaptureRect: NSRect?
        if hasBodyContent && postUpdateContentBottom > bodyOriginY + 1 {
            let captureHeight = min(
                postUpdateContentBottom - bodyOriginY,
                visibleHeight + shiftY + max(0, visibleTopInTextView)
            )
            bodyCaptureRect = captureHeight > 1
                ? NSRect(x: 0, y: bodyOriginY, width: textViewWidth, height: Self.pixelAligned(captureHeight, scale: scale))
                : nil
        } else {
            bodyCaptureRect = nil
        }

        self.overlayFrame = NSRect(x: clipBounds.minX, y: visibleTopInClip, width: clipBounds.width, height: visibleHeight)
        self.expandedSplitY = expandedSplitY
        self.collapsedSplitY = collapsedSplitY
        self.frontmatterCaptureRect = NSRect(x: 0, y: 0, width: textViewWidth, height: expandedSplitY)
        self.bodyCaptureRect = bodyCaptureRect
        self.collapsedFrontmatterY = -shiftY - visibleTopInTextView
        self.expandedFrontmatterY = -visibleTopInTextView
        self.collapsedBodyY = collapsedSplitY - visibleTopInTextView
        self.expandedBodyY = expandedSplitY - visibleTopInTextView
    }
}

extension MacEditorTextView {
    /// Whether a frontmatter expand/collapse slide animation is currently in flight.
    public var isAnimatingFrontmatterTransition: Bool {
        frontmatterTransitionOverlay != nil
    }

    /// Immediately removes any in-flight frontmatter slide overlay, revealing
    /// the live committed `NSTextView` underneath.
    @discardableResult
    public func cancelFrontmatterTransition() -> CGFloat? {
        let previousFraction = frontmatterTransitionOverlay?.currentExpandedFraction()
        frontmatterTransitionGeneration &+= 1
        clearFrontmatterTransitionOverlay()
        return previousFraction
    }

    private func clearFrontmatterTransitionOverlay() {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        frontmatterTransitionOverlay?.removeFromSuperview()
        frontmatterTransitionOverlay = nil
    }

    @objc private func frontmatterTransitionBoundsDidChange(_ notification: Notification) {
        cancelFrontmatterTransition()
    }

    /// Commits `update` synchronously, then smoothly slides the frontmatter
    /// block and document body into or out of place when visible on screen.
    public func performFrontmatterDisclosureTransition(
        expanding: Bool,
        prefixLength: Int,
        allowsAnimation: Bool = true,
        _ update: () -> Void
    ) {
        let inFlightFraction = cancelFrontmatterTransition()

        guard allowsAnimation,
              prefixLength > 0,
              window != nil,
              !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let scrollView = enclosingScrollView,
              let docView = scrollView.documentView,
              isDescendant(of: docView),
              bounds.width > 20,
              scrollView.contentView.bounds.height > 20 else {
            update()
            return
        }

        let scale = max(1, window?.backingScaleFactor ?? 2)
        let clip = scrollView.contentView

        let collapsedMetrics: FrontmatterTransitionMetrics
        let expandedMetrics: FrontmatterTransitionMetrics
        let expandedSplitY: CGFloat
        let preCollapseFrontmatter: NSImage?
        let postUpdateContentBottom: CGFloat
        let hasBodyContent: Bool

        if expanding {
            let preCollapsed = frontmatterTransitionMetrics(expandedPrefixLength: nil)
            update()
            guard let preCollapsed,
                  let postExpanded = frontmatterTransitionMetrics(expandedPrefixLength: prefixLength) else {
                return
            }
            collapsedMetrics = preCollapsed
            expandedMetrics = postExpanded
            postUpdateContentBottom = max(bounds.height, expandedMetrics.contentHeight)
            expandedSplitY = FrontmatterSlideGeometry.expandedSplitY(
                expanded: expandedMetrics,
                collapsedTopLimit: collapsedMetrics.bodyGlyphTop,
                contentBottom: postUpdateContentBottom,
                scale: scale
            )
            preCollapseFrontmatter = nil
            hasBodyContent = prefixLength < (textStorage?.length ?? 0)
        } else {
            let visibleTopBefore = convert(
                NSPoint(x: 0, y: clip.bounds.minY + scrollView.contentInsets.top),
                from: clip
            ).y
            guard let preExpanded = frontmatterTransitionMetrics(expandedPrefixLength: prefixLength),
                  visibleTopBefore < preExpanded.bodyGlyphTop else {
                update()
                return
            }

            let contentBottomBefore = max(bounds.height, preExpanded.contentHeight)
            expandedSplitY = FrontmatterSlideGeometry.expandedSplitY(
                expanded: preExpanded,
                collapsedTopLimit: textContainerOrigin.y,
                contentBottom: contentBottomBefore,
                scale: scale
            )
            let captured = expandedSplitY > 1
                ? snapshotSlice(in: NSRect(x: 0, y: 0, width: bounds.width, height: expandedSplitY))
                : nil

            update()

            guard let captured,
                  let postCollapsed = frontmatterTransitionMetrics(expandedPrefixLength: nil) else {
                return
            }
            expandedMetrics = preExpanded
            collapsedMetrics = postCollapsed
            preCollapseFrontmatter = captured
            postUpdateContentBottom = max(bounds.height, collapsedMetrics.contentHeight)
            hasBodyContent = (textStorage?.length ?? 0) > 0
        }

        let visibleTopInClip = clip.bounds.minY + scrollView.contentInsets.top
        let visibleTopInTextView = convert(NSPoint(x: 0, y: visibleTopInClip), from: clip).y
        guard let geometry = FrontmatterSlideGeometry(
            expanding: expanding,
            collapsed: collapsedMetrics,
            expanded: expandedMetrics,
            expandedSplitY: expandedSplitY,
            clipBounds: clip.bounds,
            topContentInset: scrollView.contentInsets.top,
            visibleTopInTextView: visibleTopInTextView,
            textViewWidth: bounds.width,
            postUpdateContentBottom: postUpdateContentBottom,
            hasBodyContent: hasBodyContent,
            scale: scale
        ) else {
            return
        }

        let frontmatterImage: NSImage
        if let preCollapseFrontmatter {
            frontmatterImage = preCollapseFrontmatter
        } else if let captured = snapshotSlice(in: geometry.frontmatterCaptureRect) {
            frontmatterImage = captured
        } else {
            return
        }

        let bodyImage = geometry.bodyCaptureRect.flatMap { snapshotSlice(in: $0) }
        runSlideAnimation(
            in: clip,
            geometry: geometry,
            frontmatterImage: frontmatterImage,
            bodyImage: bodyImage,
            expanding: expanding,
            initialFraction: inFlightFraction
        )
    }

    private func frontmatterTransitionMetrics(
        expandedPrefixLength: Int?
    ) -> FrontmatterTransitionMetrics? {
        guard let layout = textLayoutManager,
              let content = layout.textContentManager else {
            return nil
        }

        let viewportHeight = enclosingScrollView?.contentView.bounds.height ?? 400
        let probeHeight = max(viewportHeight + 240, 400)
        layout.ensureLayout(for: NSRect(x: 0, y: 0, width: bounds.width, height: probeHeight))
        // For short notes whose entire content fits near the top, ensure layout across
        // the visible probe range and size the frame to cover laid-out fragments so
        // `cacheDisplay(in:to:)` never clips at a stale pre-expand `bounds.height`.
        if (textStorage?.length ?? 0) < 8_000 {
            layout.ensureLayout(for: content.documentRange)
        }
        layout.textViewportLayoutController.layoutViewport()
        layoutSubtreeIfNeeded()

        let originY = textContainerOrigin.y
        let storageLength = textStorage?.length ?? 0
        let docStart = content.documentRange.location

        var maxFragmentY: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: docStart, options: []) { fragment in
            maxFragmentY = max(maxFragmentY, fragment.layoutFragmentFrame.maxY)
            return fragment.layoutFragmentFrame.minY <= probeHeight + 240
        }
        let contentHeight = max(bounds.height, maxFragmentY + 2 * originY)
        if bounds.height < contentHeight {
            setFrameSize(NSSize(width: bounds.width, height: contentHeight))
        }

        if let prefixLength = expandedPrefixLength {
            if prefixLength < storageLength,
               let bodyLocation = content.location(docStart, offsetBy: prefixLength),
               let bodyRange = NSTextRange(location: bodyLocation, end: bodyLocation) {
                layout.ensureLayout(for: bodyRange)
                if let fragment = layout.textLayoutFragment(for: bodyLocation) {
                    let lineTop = fragment.textLineFragments.first?.typographicBounds.minY ?? 0
                    let bodyGlyphTop = fragment.layoutFragmentFrame.minY + lineTop + originY
                    let frontmatterBottom: CGFloat
                    if let lastRule = frontmatterRuleRanges.last,
                       let ruleBounds = boundingRect(for: lastRule) {
                        frontmatterBottom = min(bodyGlyphTop, ruleBounds.midY + 2)
                    } else {
                        frontmatterBottom = min(bodyGlyphTop, fragment.layoutFragmentFrame.minY + originY)
                    }
                    return FrontmatterTransitionMetrics(
                        frontmatterBottom: frontmatterBottom,
                        bodyGlyphTop: bodyGlyphTop,
                        contentHeight: max(contentHeight, bodyGlyphTop + 32)
                    )
                }
            }

            var lastFragment: NSTextLayoutFragment?
            layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: [.reverse]) { fragment in
                lastFragment = fragment
                return false
            }
            let bottom = (lastFragment?.layoutFragmentFrame.maxY ?? 0) + originY + 4
            if bounds.height < bottom {
                setFrameSize(NSSize(width: bounds.width, height: bottom))
            }
            return FrontmatterTransitionMetrics(
                frontmatterBottom: bottom,
                bodyGlyphTop: bottom,
                contentHeight: max(contentHeight, bottom)
            )
        } else {
            if storageLength > 0,
               let firstRange = NSTextRange(location: docStart, end: docStart) {
                layout.ensureLayout(for: firstRange)
                if let fragment = layout.textLayoutFragment(for: docStart) {
                    let lineTop = fragment.textLineFragments.first?.typographicBounds.minY ?? 0
                    let bodyGlyphTop = fragment.layoutFragmentFrame.minY + lineTop + originY
                    return FrontmatterTransitionMetrics(
                        frontmatterBottom: originY,
                        bodyGlyphTop: bodyGlyphTop,
                        contentHeight: max(contentHeight, bodyGlyphTop + 32)
                    )
                }
            }
            return FrontmatterTransitionMetrics(
                frontmatterBottom: originY,
                bodyGlyphTop: originY,
                contentHeight: max(contentHeight, 2 * originY)
            )
        }
    }

    func snapshotSlice(in rect: NSRect) -> NSImage? {
        guard rect.width > 1, rect.height > 1 else { return nil }
        if bounds.height < rect.maxY {
            setFrameSize(NSSize(width: bounds.width, height: rect.maxY))
        }
        textLayoutManager?.ensureLayout(for: rect)
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        layoutSubtreeIfNeeded()
        guard let bitmap = bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        cacheDisplay(in: rect, to: bitmap)
        let image = NSImage(size: rect.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func runSlideAnimation(
        in clipView: NSClipView,
        geometry: FrontmatterSlideGeometry,
        frontmatterImage: NSImage,
        bodyImage: NSImage?,
        expanding: Bool,
        initialFraction: CGFloat?
    ) {
        let startFraction = min(1, max(0, initialFraction ?? (expanding ? 0 : 1)))
        let endFraction: CGFloat = expanding ? 1 : 0
        let travelFraction = abs(endFraction - startFraction)
        guard travelFraction > 0.01 else { return }

        let collapsedFrontmatterY = geometry.collapsedFrontmatterY
        let expandedFrontmatterY = geometry.expandedFrontmatterY
        let collapsedBodyY = geometry.collapsedBodyY
        let expandedBodyY = geometry.expandedBodyY

        let startFrontmatterY = collapsedFrontmatterY + (expandedFrontmatterY - collapsedFrontmatterY) * startFraction
        let targetFrontmatterY = expanding ? expandedFrontmatterY : collapsedFrontmatterY

        let frontmatterSlice = FrontmatterSliceView(
            frame: NSRect(x: 0, y: startFrontmatterY, width: frontmatterImage.size.width, height: frontmatterImage.size.height),
            image: frontmatterImage
        )
        frontmatterSlice.alphaValue = startFraction

        let bodySlice: FrontmatterSliceView?
        let targetBodyY = expanding ? expandedBodyY : collapsedBodyY
        if let bodyImage {
            let startBodyY = collapsedBodyY + (expandedBodyY - collapsedBodyY) * startFraction
            bodySlice = FrontmatterSliceView(
                frame: NSRect(x: 0, y: startBodyY, width: bodyImage.size.width, height: bodyImage.size.height),
                image: bodyImage
            )
        } else {
            bodySlice = nil
        }

        let overlay = FrontmatterTransitionOverlayView(
            frame: geometry.overlayFrame,
            backgroundFill: drawsBackground ? backgroundColor : .textBackgroundColor,
            appearance: effectiveAppearance,
            frontmatterView: frontmatterSlice,
            bodyView: bodySlice,
            collapsedFrontmatterY: collapsedFrontmatterY,
            expandedFrontmatterY: expandedFrontmatterY
        )

        frontmatterTransitionGeneration &+= 1
        let generation = frontmatterTransitionGeneration
        frontmatterTransitionOverlay = overlay
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(frontmatterTransitionBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(frontmatterTransitionBoundsDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: clipView
        )
        clipView.addSubview(overlay, positioned: .above, relativeTo: self)
        overlay.displayIfNeeded()

        let baseDuration = expanding ? 0.28 : 0.23
        let duration = max(0.12, baseDuration * Double(travelFraction))
        let curve = expanding
            ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            : CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1.0)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = curve
            context.allowsImplicitAnimation = true
            frontmatterSlice.animator().frame.origin.y = targetFrontmatterY
            frontmatterSlice.animator().alphaValue = endFraction
            bodySlice?.animator().frame.origin.y = targetBodyY
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.frontmatterTransitionGeneration == generation else { return }
                self.clearFrontmatterTransitionOverlay()
            }
        }
    }
}
#endif
