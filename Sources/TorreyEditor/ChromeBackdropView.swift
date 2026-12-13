//
//  ChromeBackdropView.swift
//  TorreyEditor
//
//  A decorative, click-and-scroll-transparent NSVisualEffectView used by
//  MacEditorViewController to back the transparent titlebar/toolbar strip
//  with genuine vibrancy (the window's own `titlebarAppearsTransparent`
//  only removes opaque paint — it does not add a blur — so this view is
//  what actually shows scrolled document text blended through the chrome).
//

#if os(macOS)
import AppKit

/// `NSVisualEffectView` that never intercepts mouse or scroll events.
///
/// This view geometrically overlaps the top of the text view (so its
/// `.withinWindow` blending has scrolled document content behind it to
/// sample), but it is purely decorative: overriding `hitTest` to always
/// return `nil` means AppKit's hit-testing skips straight past it to
/// whatever is actually behind it in the same superview (the scroll view),
/// so clicking or scrolling text that happens to be positioned under the
/// chrome still works normally.
public final class ChromeBackdropView: NSVisualEffectView {
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
