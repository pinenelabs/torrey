//
//  MacEditorScrollView.swift
//  TorreyEditor
//
//  The editor's scroll view: reports when its find bar (NSTextFinder's
//  bar container) is shown or hidden, so Render mode can show wrapped
//  tables as searchable text while Find is open.
//

#if os(macOS)
import AppKit

final class MacEditorScrollView: NSScrollView {
    /// Called after the find bar is shown or hidden, with the new state.
    var onFindBarVisibilityChange: ((Bool) -> Void)?

    var scrollsWithParent = false

    override func scrollWheel(with event: NSEvent) {
        if scrollsWithParent, let parent = superview?.enclosingScrollView {
            parent.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override var isFindBarVisible: Bool {
        get { super.isFindBarVisible }
        set {
            let changed = newValue != super.isFindBarVisible
            super.isFindBarVisible = newValue
            if changed { onFindBarVisibilityChange?(newValue) }
        }
    }
}
#endif
