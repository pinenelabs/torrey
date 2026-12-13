#if os(macOS)
import AppKit

/// A TextKit 2 editor confined to one Lists row. A one-line row scrolls
/// sideways; a row that may wrap shows its whole text wrapped and scrolls
/// vertically once the text outgrows the row's line limit.
public final class MacListsInlineEditor: NSScrollView {
    public let editor = ListsInlineTextView(usingTextLayoutManager: true)
    /// Whether the field wraps within its row instead of scrolling sideways.
    public private(set) var wraps = false
    private var verticalPadding: CGFloat = 0

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        borderType = .noBorder
        drawsBackground = true
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        editor.delegate = editor
        editor.isRichText = false
        editor.isEditable = true
        editor.isSelectable = true
        editor.allowsUndo = false // The document's source-based undo owns edits.
        editor.isHorizontallyResizable = true
        editor.isVerticallyResizable = false
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.setAccessibilityIdentifier("listRowEditor")
        editor.setAccessibilityLabel("Edit list row")
        documentView = editor
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `text` for editing. `height` is a one-line row's height; a
    /// wrapping field instead fills its frame, which the owner sizes to the row.
    public func update(_ text: NSAttributedString, selection: NSRange, height: CGFloat, lineHeight: CGFloat,
                       verticalPadding: CGFloat, wraps: Bool, color: NSColor) {
        guard !editor.hasMarkedText(), !editor.isChangingComposition else { return }
        editor.isSynchronizing = true
        defer { editor.isSynchronizing = false }
        if wraps != self.wraps { setWraps(wraps) }
        self.verticalPadding = verticalPadding
        let value = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        value.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
        backgroundColor = color
        editor.backgroundColor = color
        editor.defaultParagraphStyle = paragraph
        editor.textContainerInset = NSSize(width: 0, height: wraps ? 0 : max(0, (height - lineHeight) / 2))
        if !editor.attributedString().isEqual(to: value) { editor.textStorage?.setAttributedString(value) }
        var typing = value.length > 0 ? value.attributes(at: 0, effectiveRange: nil) : editor.typingAttributes
        typing[.paragraphStyle] = paragraph
        editor.typingAttributes = typing
        if wraps {
            tile()
        } else {
            editor.minSize = NSSize(width: bounds.width, height: height)
            editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)
            editor.setFrameSize(NSSize(width: max(bounds.width, ceil(value.size().width) + 8), height: height))
        }
        let start = min(selection.location, value.length)
        editor.setSelectedRange(NSRange(location: start, length: min(selection.length, value.length - start)))
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    public override func tile() {
        super.tile()
        guard wraps else { return }
        // Scroll only the text lines, so text past the limit never peeks into
        // the row's padding; the field still covers the padding for clicks.
        contentView.frame = bounds.insetBy(dx: 0, dy: min(verticalPadding, bounds.height / 2))
        fitWrappedEditor()
    }

    public override func mouseDown(with event: NSEvent) {
        if wraps { editor.mouseDown(with: event) } else { super.mouseDown(with: event) }
    }

    private func setWraps(_ wraps: Bool) {
        self.wraps = wraps
        editor.isHorizontallyResizable = !wraps
        editor.isVerticallyResizable = wraps
        editor.textContainer?.widthTracksTextView = wraps
        editor.textContainer?.containerSize = NSSize(width: wraps ? max(1, contentSize.width) : CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude)
        contentView.scroll(to: .zero)
        tile()
    }

    /// Matches the row's width and grows to the wrapped text, so text past the
    /// row's line limit scrolls inside the field.
    private func fitWrappedEditor() {
        let visible = contentView.bounds.size
        let width = max(1, visible.width)
        editor.minSize = NSSize(width: width, height: visible.height)
        editor.maxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        if editor.frame.width != width { editor.setFrameSize(NSSize(width: width, height: editor.frame.height)) }
        var used: CGFloat = 0
        if let layout = editor.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            used = layout.usageBoundsForTextContainer.height
        }
        editor.setFrameSize(NSSize(width: width, height: max(visible.height, ceil(used))))
    }
}

public final class ListsInlineTextView: NSTextView, NSTextViewDelegate {
    public var rowMenu: (() -> NSMenu?)?
    public override func menu(for event: NSEvent) -> NSMenu? { rowMenu?() ?? super.menu(for: event) }
    var pasteListItem: ((String) -> Bool)?

    public override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        let markdown = board.data(forType: .init("net.daringfireball.markdown")).flatMap { String(data: $0, encoding: .utf8) }
        if let text = markdown ?? board.string(forType: .string), pasteListItem?(text) == true { return }
        super.paste(sender)
    }

    public var onReplace: ((NSRange, String) -> Void)?
    public var onSelection: ((NSRange) -> Void)?
    public var onCommitComposition: ((String) -> Void)?
    public var onFinish: (() -> Void)?
    public var onPerformFindPanelAction: ((Any?) -> Bool)?
    public var isSynchronizing = false
    private(set) var isChangingComposition = false

    public override func performFindPanelAction(_ sender: Any?) {
        if onPerformFindPanelAction?(sender) == true { return }
        super.performFindPanelAction(sender)
    }

    public func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !isSynchronizing else { return false }
        guard !hasMarkedText(), !isChangingComposition else { return true }
        if let replacementString { onReplace?(affectedCharRange, replacementString) }
        return false
    }
    public func textViewDidChangeSelection(_ notification: Notification) {
        if !isSynchronizing && !isChangingComposition && !hasMarkedText() { onSelection?(selectedRange()) }
    }
    public func textDidChange(_ notification: Notification) {
        if !isSynchronizing && !isChangingComposition && !hasMarkedText() { onCommitComposition?(string) }
    }
    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        isChangingComposition = true
        defer { isChangingComposition = false }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }
    public override func unmarkText() {
        super.unmarkText()
        if !isChangingComposition { onCommitComposition?(string) }
    }
    public override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasChanging = isChangingComposition
        let committing = hasMarkedText()
        if committing { isChangingComposition = true }
        super.insertText(string, replacementRange: replacementRange)
        isChangingComposition = wasChanging
        if committing && !wasChanging { onCommitComposition?(self.string) }
    }
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?() } else { super.keyDown(with: event) }
    }
}
#endif
