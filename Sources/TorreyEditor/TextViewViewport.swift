#if os(iOS)
import UIKit

/// Keeps the insertion line visible across UIKit edits, keyboard changes
/// and display-mode transitions. Keep one instance per text view.
@MainActor
public final class TextViewViewport {
    /// An unchanged position at or above a native edit, in display coordinates.
    public struct Anchor {
        /// UTF-16 position to check against the actual replacement range.
        public let offset: Int
        fileprivate let y: CGFloat
        fileprivate let isInsertion: Bool
    }

    private var reflow: (selection: NSRange, offset: CGFloat, typing: Bool, until: ContinuousClock.Instant)?

    public init() {}

    /// Capture before calling UIKit. TextKit can change height estimates
    /// even before the text view delegate sees the edit.
    /// For one typed character, the position immediately before the key
    /// remains adjacent to the new caret even as distant estimates change.
    public func typingAnchor(in view: UITextView, atInsertion: Bool = false) -> Anchor? {
        reflow = nil
        guard view.isFirstResponder, !view.isTracking, !view.isDecelerating, view.markedTextRange == nil,
              view.bounds.minY > 0, let selection = view.selectedTextRange, selection.isEmpty else { return nil }
        let visible = view.bounds.inset(by: view.adjustedContentInset)
        let caret = view.caretRect(for: selection.start)
        guard caret.height > 0, visible.contains(CGPoint(x: visible.midX, y: caret.midY)) else { return nil }
        if atInsertion {
            return Anchor(offset: view.selectedRange.location, y: caret.minY - view.bounds.minY, isInsertion: true)
        }
        guard caret.minY - visible.minY > caret.height,
              let position = view.closestPosition(to: CGPoint(x: view.textContainerInset.left,
                                                              y: (visible.minY + caret.minY) / 2)) else { return nil }
        let index = view.offset(from: view.beginningOfDocument, to: position)
        guard index < view.selectedRange.location else { return nil }
        return Anchor(offset: index, y: view.caretRect(for: position).minY - view.bounds.minY, isInsertion: false)
    }

    /// Follow a committed insertion, correction or deletion. Supply an anchor
    /// only when the edit left its position unchanged.
    public func revealCaret(in view: UITextView, preserving anchor: Anchor? = nil) {
        guard view.isFirstResponder, !view.isTracking, !view.isDecelerating, view.markedTextRange == nil,
              let selection = view.selectedTextRange, selection.isEmpty else { return }
        // A forced view layout at the old scroll offset can measure an
        // unrelated part of a long document. Locate the new line first.
        let prepared = anchor?.isInsertion == true && prepareInsertion(in: view)
        if !prepared { view.layoutIfNeeded() }
        let caret = view.caretRect(for: selection.start)
        let visible = view.bounds.inset(by: view.adjustedContentInset)
        guard caret.height > 0, visible.height >= caret.height else { return }
        var correction: CGFloat = 0
        if let anchor, let position = view.position(from: view.beginningOfDocument, offset: anchor.offset) {
            correction = view.caretRect(for: position).minY - view.bounds.minY - anchor.y
        }
        let dy = CaretViewport.scrollDelta(for: caret, in: visible, preserving: correction)
        let offset = caret.minY - visible.minY - dy
        if anchor?.isInsertion == true {
            // TextKit can revise the entire viewport again on the first
            // layout after insertText returns, even with a visible caret.
            reflow = (view.selectedRange, offset, true, .now.advanced(by: .milliseconds(600)))
        }
        if prepared {
            // A wide viewport can cover many paragraphs. Move TextKit's
            // working range with the view instead of measuring those
            // paragraphs again at the old offset.
            let viewport = view.traitCollection.horizontalSizeClass == .regular
                ? view.textLayoutManager?.textViewportLayoutController : nil
            if view.selectedRange.location == view.textStorage.length {
                // The last line may already be below the old contentSize.
                // At a trailing paragraph break the caret is in the extra
                // line fragment. Locate it by text position before scrolling
                // so a second Return doesn't remeasure the preceding pages.
                let length = view.textStorage.length
                if let viewport, length > 0, view.textStorage.mutableString.character(at: length - 1) == 0x0A,
                   let content = view.textLayoutManager?.textContentManager {
                    _ = viewport.relocateViewport(to: content.documentRange.endLocation)
                }
                let target = caret.minY - view.adjustedContentInset.top - offset
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: target), animated: false)
                viewport?.layoutViewport()
            } else {
                viewport?.adjustViewport(byVerticalOffset: dy)
                _ = position(caret, in: view, at: offset)
            }
            view.layoutIfNeeded()
            let revised = view.caretRect(for: selection.start)
            let bounds = view.bounds.inset(by: view.adjustedContentInset)
            if abs(revised.minY - bounds.minY - offset) <= 1, revised.maxY <= bounds.maxY + 0.5 { return }
        } else if abs(dy) <= 0.5 { return }
        restore(in: view, offset: offset)
    }

    /// Ensure a small neighborhood around the new insertion before asking
    /// UIKit for its rect. Include both sides of a paragraph break. Laying
    /// out thousands of preceding characters here can move the line again.
    private func prepareInsertion(in view: UITextView) -> Bool {
        let location = view.selectedRange.location
        guard location <= view.textStorage.length, let manager = view.textLayoutManager,
              let content = manager.textContentManager else { return false }
        let origin = content.documentRange.location
        guard let start = content.location(origin, offsetBy: max(0, location - 256)),
              let end = content.location(origin, offsetBy: min(view.textStorage.length, location + 256)),
              let range = NSTextRange(location: start, end: end) else { return false }
        manager.ensureLayout(for: range)
        return true
    }

    /// Distance to the top of the viewport before reflow. A reader who
    /// scrolled away from the insertion line should stay where they are.
    public func visibleCaretOffset(in view: UITextView) -> CGFloat? {
        guard !view.isTracking, !view.isDecelerating, let selection = view.selectedTextRange, selection.isEmpty else { return nil }
        let visible = view.bounds.inset(by: view.adjustedContentInset)
        let rect = view.caretRect(for: selection.start)
        guard rect.height > 0, rect.midY >= visible.minY, rect.midY <= visible.maxY else { return nil }
        return rect.minY - visible.minY
    }

    /// Reveal an explicit navigation request once the host has a window
    /// and a usable size. A delayed first layout can ignore UIKit's scroll
    /// request. Correct it once without pinning the reader to the target.
    public func revealSelection(in view: UITextView) {
        reflow = nil
        view.scrollRangeToVisible(view.selectedRange)
        guard !view.isTracking, !view.isDecelerating, view.markedTextRange == nil,
              view.selectedRange.length == 0, visibleCaretOffset(in: view) == nil else { return }
        let visible = view.bounds.inset(by: view.adjustedContentInset)
        restore(in: view, offset: visible.height / 3)
    }

    /// Restore a visible caret after a change that can also reflow later,
    /// such as a keyboard transition or switching display modes.
    public func preserveCaret(in view: UITextView, at offset: CGFloat) {
        reflow = (view.selectedRange, offset, false, .now.advanced(by: .milliseconds(600)))
        restore(in: view, offset: offset)
    }

    /// Call after layout when scrolling is allowed. Never force another
    /// layout pass from here, or follow a drag or a different insertion.
    public func didLayout(_ view: UITextView) {
        guard let anchor = reflow else { return }
        guard !view.isTracking, !view.isDragging, !view.isDecelerating, view.markedTextRange == nil,
              !anchor.typing || view.isFirstResponder,
              view.selectedRange == anchor.selection, ContinuousClock.now < anchor.until else {
            reflow = nil
            return
        }
        guard let selection = view.selectedTextRange, selection.isEmpty else { return }
        let rect = view.caretRect(for: selection.start)
        let visible = view.bounds.inset(by: view.adjustedContentInset)
        let jumped = anchor.typing && abs(rect.minY - visible.minY - anchor.offset) > rect.height
        if jumped || rect.minY < visible.minY - 0.5 || rect.maxY > visible.maxY + 0.5 {
            _ = position(rect, in: view, at: anchor.offset)
        }
    }

    private func restore(in view: UITextView, offset: CGFloat) {
        guard let selection = view.selectedTextRange, selection.isEmpty else { return }
        // A distant viewport can revise estimates more than once.
        for _ in 0..<5 {
            view.layoutIfNeeded()
            guard position(view.caretRect(for: selection.start), in: view, at: offset) else { return }
        }
    }

    private func position(_ rect: CGRect, in view: UITextView, at offset: CGFloat) -> Bool {
        let inset = view.adjustedContentInset
        let height = view.bounds.height - inset.top - inset.bottom
        guard rect.height > 0, height >= rect.height else { return false }
        let target = rect.minY - inset.top - max(0, min(offset, height - rect.height))
        let y = max(-inset.top, min(target, view.contentSize.height - view.bounds.height + inset.bottom))
        guard abs(y - view.contentOffset.y) > 0.5 else { return false }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
        return true
    }
}
#endif
