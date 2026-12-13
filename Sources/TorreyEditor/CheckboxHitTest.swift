//
//  CheckboxHitTest.swift
//  TorreyEditor
//
//  Pure geometric hit-testing for Render-mode checkbox glyphs, used by the
//  macOS (NSTextView) editor and available to an iOS host's UITextView editor.
//
//  Gating the checkbox-toggle gesture by converting a click/tap point to the
//  *nearest character index* (`characterIndexForInsertion` on macOS,
//  `closestPosition(to:)` on iOS) and checking whether that index fell
//  inside `TaskItem.checkboxRange` would conflate two different
//  questions: "where would a caret land if I clicked here?" (which always has
//  an answer, even for clicks in blank space, the leading indent, or well
//  past the end of a short line) versus "did this click actually land on the
//  checkbox glyph?" A click anywhere near a task line's vertical band could
//  resolve to a character index inside the checkbox's narrow range even
//  though the click point itself was nowhere near the glyph, silently
//  toggling the checkbox when the user only meant to place the caret.
//
//  This type uses a real geometric test instead: each editor resolves the checkbox glyph's actual on-screen rect via its
//  own TextKit 2 `boundingRect(for:)` helper (the same geometry the rest of
//  the decoration code already uses — code block panels, blockquote bars,
//  table grids) and hands the resolved rects in here. The hit test itself
//  has no TextKit/UIKit/AppKit dependency, so it can be unit-tested directly
//  without a live text view.
//

import Torrey
import CoreGraphics

/// A checkbox glyph's on-screen rect (in the text view's own coordinate
/// space), paired with the task item it toggles. Callers build these from
/// live layout geometry (`boundingRect(for: item.checkboxRange)`); this type
/// only carries the already-resolved rect.
public struct CheckboxHitRegion {
    public let item: MarkdownRenderer.TaskItem
    public let rect: CGRect

    public init(item: MarkdownRenderer.TaskItem, rect: CGRect) { self.item = item; self.rect = rect }
}

public enum CheckboxHitTester {
    /// Returns the task item whose checkbox glyph rect contains `point`,
    /// after expanding that rect symmetrically by `padding` in every
    /// direction. A point that falls elsewhere on the task's line — its
    /// ordinary text, its leading indentation, or blank trailing space past
    /// the end of a short line — does not match, even though all of those
    /// points resolve to *some* nearby character index. Only the glyph's
    /// actual geometry (plus the small, deliberate padding) counts.
    public static func hitTest(
        at point: CGPoint,
        regions: [CheckboxHitRegion],
        padding: CGFloat
    ) -> MarkdownRenderer.TaskItem? {
        for region in regions where region.rect.insetBy(dx: -padding, dy: -padding).contains(point) {
            return region.item
        }
        return nil
    }
}
