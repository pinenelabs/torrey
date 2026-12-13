#if os(macOS)
import AppKit
import SwiftUI

/// Keeps the editor at the document origin so TextKit selection, scroll anchors and
/// drag geometry use the same coordinates with or without an accessory.
@MainActor
final class EditorFooterDocumentView: NSView {
    override var isFlipped: Bool { true }
    let footer: NSHostingController<AnyView>
    private let textView: NSTextView
    private var measuredWidth: CGFloat?
    private var footerHeight: CGFloat = 0

    init(content: AnyView, textView: NSTextView) {
        self.textView = textView
        footer = NSHostingController(rootView: content)
        super.init(frame: textView.frame)
        autoresizingMask = [.width]
        addSubview(footer.view)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ content: AnyView) {
        footer.rootView = content
        measuredWidth = nil
        layoutFooter()
    }

    func layoutFooter() {
        guard textView.superview === self, let layout = textView.textLayoutManager else { return }
        let inset = textView.textContainerOrigin.x
        let width = max(1, textView.bounds.width - 2 * inset)
        if measuredWidth != width {
            measuredWidth = width
            footerHeight = ceil(footer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        let y = ceil(textView.textContainerOrigin.y + layout.usageBoundsForTextContainer.maxY) + 12
        let rect = CGRect(x: inset, y: y, width: width, height: footerHeight)
        if footer.view.frame != rect { footer.view.frame = rect }
        let height = max(textView.frame.maxY, rect.maxY + 8)
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
    }
}
#endif
