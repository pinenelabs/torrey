//
//  MacEditorTextView.swift
//  TorreyEditor
//
//  NSTextView subclass that scrolls minimally to keep the cursor visible,
//  instead of centering it vertically (the default NSTextView behavior).
//  Also supports scroll suppression during attribute changes.
//

#if os(macOS)
import Torrey
import AppKit

public class MacEditorTextView: NSTextView {
    /// Optional paragraph-hover experiment for hosts that want block affordances.
    public var showsParagraphHover = false {
        didSet { updateTrackingAreas(); needsDisplay = true }
    }

    /// Called when a click lands on a wrapped table, with the table and the
    /// cell under the pointer (nil between cells); the editor expands it.
    var onWrappedTableClick: ((MarkdownRenderer.TableLayout, WrappedTableLayout.Cell?) -> Void)?

    /// Each scrollable wrapped table's horizontal offset, keyed by
    /// `WrappedTableLayout.scrollKeys(for:)` (header text and occurrence), so
    /// an offset stays with its table when tables are inserted or removed
    /// above it. Kept across renders while that table is still scrollable
    /// (clamped to its new range), dropped when it is not.
    var wrappedTableOffsets: [String: CGFloat] = [:]
    /// `WrappedTableLayout.scrollKeys(for: tableLayouts)`.
    var wrappedTableKeys: [String?] = []

    var onParagraphReorderLayout: (() -> Void)?
    var onParagraphReorderHover: ((NSPoint) -> Void)?
    var reorderSnapshotHighlightRect: NSRect?
    static let paragraphHoverCornerRadius: CGFloat = 5
    var isCapturingReorderSnapshot = false
    private var paragraphHoverTrackingArea: NSTrackingArea?
    private var checkboxTrackingAreas: [NSTrackingArea] = []

    // MARK: Links

    /// The pointer over the text (nil: it left, or a button is down), for the editor's
    /// link hover. Nil when no host asked for hover: then no tracking area exists for it.
    var onLinkHoverPoint: ((NSPoint?) -> Void)? {
        didSet { if (oldValue == nil) != (onLinkHoverPoint == nil) { updateTrackingAreas() } }
    }
    /// An ⌥-click at a point; true when the editor handled it (the click then does nothing else).
    var onOptionClick: ((NSPoint) -> Bool)?
    /// ⌘K while this view is first responder; true when handled.
    var onEditLinkShortcut: (() -> Bool)?
    var linkContextMenuItem: ((NSPoint) -> NSMenuItem?)?

    // MARK: Composition & Photo / Checkbox State

    /// A composition begins, replacing this range of the text (the input system's
    /// replacement range, or the selection when it gives none).
    var onBeginTextComposition: ((NSRange) -> Void)?
    var onCommitTextComposition: (() -> Void)?
    private(set) var isChangingTextComposition = false

    var onPhotoVerticalMovement: ((Bool, NSRange, Bool) -> Void)?
    var onPhotoCommand: ((String) -> Bool)?
    var onClampCollapsedCaret: (() -> Void)?
    var photoAtPoint: ((NSPoint) -> NSRange?)?
    var photoContextMenuItem: ((NSPoint) -> NSMenuItem?)?

    var checkboxAtPoint: ((NSPoint) -> NSRange?)?
    var checkboxCursorRects: (() -> [NSRect])? {
        didSet { updateTrackingAreas() }
    }
    var onCheckboxClick: ((NSPoint) -> Void)?
    private var checkboxPointer: (range: NSRange, origin: NSPoint, anchor: Int, dragging: Bool)?

    func cancelCheckboxInteraction() {
        checkboxPointer = nil
    }

    /// A one-line (`.compact`) photo under the point, from the current render: its rendered
    /// range and its reference's source range. Clicks treat it as text.
    var compactPhotoAtPoint: ((NSPoint) -> (range: NSRange, reference: NSRange)?)?
    /// Where an edge of the photo with this source reference is in the current rendered
    /// text (`after`: its trailing edge), whether it is drawn as a photo or shown as Markdown.
    var compactPhotoEdge: ((NSRange, Bool) -> Int)?
    /// A double-click on a one-line photo, which stays selected.
    var onCompactPhotoDoubleClick: ((NSRange) -> Void)?
    var onPhotoPointerDown: ((NSRange) -> Void)?
    var onPhotoClick: ((NSRange) -> Void)?
    var onPhotoDrag: ((NSPoint, Bool) -> Void)?
    var onPhotoCancel: (() -> Void)?
    var photoPointer: (range: NSRange, origin: NSPoint, anchor: NSPoint, dragging: Bool)?
    var photoDropIndicator: NSRect? { didSet { needsDisplay = true } }

    // Keep outgoing gaps until they finish closing. Retargeting starts from every
    // gap's current height, so fast reversals never restore a paragraph abruptly.
    var photoDropGaps: [Int: PhotoDropGap] = [:]
    var photoDropGapSource: Int?
    var dropGapTimer: Timer?
    var dropGapAnimationStarted: TimeInterval?

    var photoDragPreview: NSImageView?
    var photoDragAnchor = NSPoint(x: 0.5, y: 0.5)
    var collapsedPhotoParagraph: (range: NSRange, text: NSAttributedString)?
    var photoGapAnimationsEnabled = true
    var photoGapTimer: Timer?
    var photoGapAnimation: (from: CGFloat, to: CGFloat, started: TimeInterval)?
    var photoGapProgress: CGFloat = 0
    var photoDragPoint: NSPoint?
    var animatingInsertedPhoto = false
    var liftedPhotoRange: NSRange?

    var compactPress: CompactPhotoPress?
    var compactPressTimer: Timer?

    /// Whether `super.mouseDown(with:)`'s tracking loop (a click, a drag selection) is running.
    private var isTrackingMouse = false

    /// Called with true as a mouse press in this view begins, and with false once it ends.
    var onMousePressChange: ((Bool) -> Void)?
    /// Called after this view becomes or resigns first responder.
    var onFirstResponderChange: (() -> Void)?

    /// Whether the pointer is selecting or dragging in the text view (AppKit's
    /// mouse-tracking loop, a checkbox or photo drag), or a mouse button is
    /// down over it. Main-actor tasks also run inside the tracking loop;
    /// replacing the storage's contents then resets AppKit's drag anchor and
    /// collapses the selection, so deferred storage rewrites wait for this.
    var isTrackingPointer: Bool {
        if isTrackingMouse || checkboxPointer != nil || photoPointer != nil || compactPress != nil { return true }
        guard NSEvent.pressedMouseButtons != 0, let window, window.isVisible else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Disable in offscreen thumbnail views so diagnostics never enter cached images.
    public var allowsSpacingVisualization = true { didSet { needsDisplay = true } }
    private var observesSpacingVisualization = false

    var pasteListItem: ((String) -> Bool)?
    var replaceMarkdownSelection: ((String) -> Bool)?
    var sourceForSelection: ((NSRange) -> String?)?
    var imagesEnabled = false
    var onFileDrop: ((NSPasteboard) -> Bool)?
    var onFileDropTarget: ((NSPoint, Bool) -> Bool)?
    var onFileDropEnded: (() -> Void)?

    // MARK: - Scroll Suppression & Revisions State

    /// When true, `scrollRangeToVisible` and `adjustScroll` are no-ops.
    /// Only set during debounced highlight attribute application (never during
    /// normal text editing). The scroll position is saved before suppression
    /// starts and force-restored after attribute changes, so the viewport
    /// stays exactly where the user left it.
    public var suppressScrollToVisible = false

    /// Tests only: on keeps the whole-document layout that preceded
    /// viewport-anchored preservation and viewport-limited decorations.
    var legacyFullLayout = false

    var characterEdits = 0
    weak var observedStorage: NSTextStorage?
    var storageEdits = 0
    var compositionEdits = 0

    var liveResizeScrollAnchor: ScrollAnchor?
    var pendingLiveResizeScrollAnchor: ScrollAnchor?
    var scrollPreservationDepth = 0

    /// Documents at least this long (UTF-16 code units) use a viewport anchor
    /// throughout. Shorter documents also anchor mapped edits on the last screen.
    var viewportAnchoringThreshold = 100_000
    var anchoringDepth = 0

    // MARK: - Line Numbers & Decoration State

    /// Whether the line number gutter is visible.
    public var showLineNumbers: Bool = false {
        didSet { needsLayout = true }
    }

    /// Fixed width of the line number gutter.
    public static let gutterWidth: CGFloat = 36

    var lineNumberViews: [NSTextField] = []
    /// Every line start after a `\n`, kept while the characters are unchanged.
    var lineStartsCache: (revision: Int, starts: [Int])?

    /// Base font size driving decoration geometry. Must match the styler's
    /// `baseFontSize` (set by the controller) — reading `font?.pointSize`
    /// instead would drift from the text indents whenever the text view's
    /// reported font differs (e.g. a heading at position 0).
    public var decorationBaseFontSize: CGFloat = 16 {
        didSet { needsLayout = true }
    }

    /// AppKit's own link attributes, read from a fresh text view: a constant, never
    /// whatever this view last held.
    static let systemLinkTextAttributes = NSTextView().linkTextAttributes

    /// Theme for code panels, quote lines, and link presentation.
    public var markdownStyle: any MarkdownStyle = TorreyMarkdownStyle() {
        didSet {
            updateLinkTextAttributes()
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Whether links carry their own color and underline per run (wikilinks or a link
    /// resolver: an unresolved link's dotted underline), so only the cursor is shared.
    var stylesLinksPerRun = false {
        didSet { if stylesLinksPerRun != oldValue { updateLinkTextAttributes() } }
    }

    /// Quote bar ranges in rendered-text coordinates, with nesting levels for their x-offsets.
    public var blockquoteBars: [MarkdownRenderer.BlockquoteBar] = [] {
        didSet { needsLayout = true }
    }

    /// Rendered frontmatter delimiter lines to paint across the text column.
    public var frontmatterRuleRanges: [NSRange] = [] {
        didSet { needsDisplay = true }
    }

    /// Tag labels in rendered-text coordinates, ordered by source position.
    public var frontmatterTagRanges: [NSRange] = [] {
        didSet { needsDisplay = true }
    }

    var frontmatterTransitionOverlay: FrontmatterTransitionOverlayView?
    var frontmatterTransitionGeneration = 0

    /// Code block ranges to draw full-width backgrounds for.
    /// Ranges are in rendered-text coordinates (set by the Render/Highlight pipelines).
    /// Painted in `drawBackground(in:)` — see that override for why this can't
    /// be a subview like `blockquoteBarViews`.
    public var codeBlockRanges: [NSRange] {
        get { codeBlockPanels.map(\.range) }
        set { codeBlockPanels = newValue.map { CodeBlockPanel(range: $0) } }
    }

    /// The lines behind which each code block's background is painted. Render
    /// mode sets these directly, since a block's empty last line may own no
    /// displayed character (see `CodeBlockPanel`).
    public var codeBlockPanels: [CodeBlockPanel] = [] {
        didSet { needsDisplay = true }
    }

    /// Table layouts to draw grid decorations for.
    /// Ranges are in rendered-text coordinates (set by the Render pipeline).
    /// Painted in `drawBackground(in:)` — see that override for why this can't
    /// be a subview like `blockquoteBarViews`.
    public var tableLayouts: [MarkdownRenderer.TableLayout] = [] {
        didSet {
            reconcileWrappedTableOffsets()
            needsDisplay = true
        }
    }

    /// Slots for bars in the current layout window.
    var blockquoteBarViews: [NSView?] = []

    /// Render-mode code blocks that get a floating copy-to-clipboard button.
    /// Deliberately separate from `codeBlockRanges` — that array also drives
    /// the Highlight-mode panel background via `drawBackground(in:)`, but
    /// the copy button itself is Render-only: Highlight
    /// mode shows raw fences, where "copy" is ambiguous about what's copied.
    /// Only `reRender(source:)` in the Render-mode controller path ever sets
    /// this, so Highlight/Text mode naturally never populate it.
    public var codeCopyBlocks: [CodeCopyBlock] = [] {
        didSet { needsLayout = true }
    }

    /// Buttons still in the layout window, keyed by document block index.
    var codeCopyButtons: [Int: CodeCopyButton] = [:]
    var codeCopyTrackingAreas: [NSTrackingArea] = []

    /// Display-coordinate Find highlight ranges drawn behind glyphs in `drawBackground(in:)`
    /// without mutating `NSTextStorage`.
    var findHighlightRanges: (all: [NSRange], current: NSRange?) = ([], nil) {
        didSet {
            if oldValue.all != findHighlightRanges.all || oldValue.current != findHighlightRanges.current {
                needsDisplay = true
            }
        }
    }

    /// Optional handler bridging `performFindPanelAction(_:)` to `MacEditorViewController`.
    var onPerformFindPanelAction: ((Any?) -> Bool)?

    public override func performFindPanelAction(_ sender: Any?) {
        if onPerformFindPanelAction?(sender) == true { return }
        super.performFindPanelAction(sender)
    }

    // MARK: - Accessibility & Tracking Overrides

    public override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        if #available(macOS 27, *) {
            children += subviews.compactMap { view -> NSView? in
                guard view is ParagraphReorderHostingView, !view.isHidden else { return nil }
                return view
            }
        }
        if let input = subviews.first(where: { $0 is TrailingTagInput }),
           !children.contains(where: { ($0 as? NSView) === input }) {
            children.append(input)
        }
        return children + wrappedTableAccessibilityElements()
    }

    /// A predominantly horizontal scroll over a scrollable wrapped table
    /// scrolls that table; anything else (including the part of a scroll a
    /// table at its end cannot take) scrolls the document as usual.
    public override func scrollWheel(with event: NSEvent) {
        cancelFrontmatterTransition()
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if abs(dx) > abs(dy), dx != 0,
           let hit = wrappedTableHit(at: convert(event.locationInWindow, from: nil)), hit.layout.wrapped?.isScrollable == true {
            let delta = event.hasPreciseScrollingDeltas ? dx : dx * 10
            let old = horizontalOffset(forTableAt: hit.index)
            if setHorizontalOffset(old - delta, forTableAt: hit.index) != old { return }
        }
        super.scrollWheel(with: event)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in checkboxTrackingAreas { removeTrackingArea(area) }
        checkboxTrackingAreas.removeAll()
        if isEditable, !hasMarkedText() {
            for rect in checkboxCursorRects?() ?? [] {
                let visible = rect.intersection(visibleRect)
                guard !visible.isEmpty else { continue }
                let area = NSTrackingArea(rect: visible, options: [.cursorUpdate, .activeInKeyWindow],
                                          owner: self, userInfo: nil)
                addTrackingArea(area)
                checkboxTrackingAreas.append(area)
            }
        }
        if let area = paragraphHoverTrackingArea { removeTrackingArea(area) }
        paragraphHoverTrackingArea = nil
        guard showsParagraphHover || onLinkHoverPoint != nil else { return }
        let area = NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: ["paragraphHover": true])
        addTrackingArea(area)
        paragraphHoverTrackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onParagraphReorderHover?(convert(event.locationInWindow, from: nil))
        if showsParagraphHover { needsDisplay = true }
        if let onLinkHoverPoint { onLinkHoverPoint(isTrackingPointer ? nil : convert(event.locationInWindow, from: nil)) }
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if showsParagraphHover { needsDisplay = true }
        guard let button = event.trackingArea?.userInfo?["button"] as? CodeCopyButton else { return }
        button.setRevealed(true)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if showsParagraphHover { needsDisplay = true }
        if let area = event.trackingArea, area === paragraphHoverTrackingArea { onLinkHoverPoint?(nil) }
        guard let button = event.trackingArea?.userInfo?["button"] as? CodeCopyButton else { return }
        button.setRevealed(false)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onEditLinkShortcut, event.type == .keyDown, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "k", onEditLinkShortcut() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isEditable, !hasMarkedText(), visibleRect.contains(point), checkboxAtPoint?(point) != nil {
            // NSTextView's cursor updates can override registered cursor rectangles.
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard isEditable, !hasMarkedText() else { return }
        for rect in checkboxCursorRects?() ?? [] {
            let visible = rect.intersection(visibleRect)
            if !visible.isEmpty { addCursorRect(visible, cursor: .pointingHand) }
        }
    }

    // MARK: - Text Input & Keyboard Overrides

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() {
            onBeginTextComposition?(replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange)
        }
        isChangingTextComposition = true
        undoManager?.disableUndoRegistration()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        undoManager?.enableUndoRegistration()
        isChangingTextComposition = false
    }

    public override func unmarkText() {
        super.unmarkText()
        if !isChangingTextComposition { onCommitTextComposition?() }
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        guard hasMarkedText() else { super.insertText(string, replacementRange: replacementRange); return }
        isChangingTextComposition = true
        undoManager?.disableUndoRegistration()
        super.insertText(string, replacementRange: replacementRange)
        undoManager?.enableUndoRegistration()
        isChangingTextComposition = false
        onCommitTextComposition?()
    }

    public override func deleteBackward(_ sender: Any?) {
        if onPhotoCommand?("deleteBackward:") != true { super.deleteBackward(sender) }
    }

    public override func deleteForward(_ sender: Any?) {
        if onPhotoCommand?("deleteForward:") != true { super.deleteForward(sender) }
    }

    public override func moveLeft(_ sender: Any?) {
        if onPhotoCommand?("moveLeft:") != true {
            super.moveLeft(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveRight(_ sender: Any?) {
        if onPhotoCommand?("moveRight:") != true {
            super.moveRight(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveUp(_ sender: Any?) {
        if onPhotoCommand?("moveUp:") != true {
            let previous = selectedRange()
            super.moveUp(sender)
            onPhotoVerticalMovement?(true, previous, false)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveDown(_ sender: Any?) {
        if onPhotoCommand?("moveDown:") != true {
            let previous = selectedRange()
            super.moveDown(sender)
            onPhotoVerticalMovement?(false, previous, false)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveBackward(_ sender: Any?) {
        if onPhotoCommand?("moveBackward:") != true {
            super.moveBackward(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveForward(_ sender: Any?) {
        if onPhotoCommand?("moveForward:") != true {
            super.moveForward(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveLeftAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveLeftAndModifySelection:") != true { super.moveLeftAndModifySelection(sender) }
    }

    public override func moveRightAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveRightAndModifySelection:") != true { super.moveRightAndModifySelection(sender) }
    }

    public override func moveUpAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveUpAndModifySelection:") != true {
            let previous = selectedRange()
            super.moveUpAndModifySelection(sender)
            onPhotoVerticalMovement?(true, previous, true)
        }
    }

    public override func moveDownAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveDownAndModifySelection:") != true {
            let previous = selectedRange()
            super.moveDownAndModifySelection(sender)
            onPhotoVerticalMovement?(false, previous, true)
        }
    }

    public override func moveBackwardAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveBackwardAndModifySelection:") != true { super.moveBackwardAndModifySelection(sender) }
    }

    public override func moveForwardAndModifySelection(_ sender: Any?) {
        if onPhotoCommand?("moveForwardAndModifySelection:") != true { super.moveForwardAndModifySelection(sender) }
    }

    public override func moveToBeginningOfLine(_ sender: Any?) {
        super.moveToBeginningOfLine(sender)
        if selectedRange().length == 0 { onClampCollapsedCaret?() }
    }

    public override func moveToLeftEndOfLine(_ sender: Any?) {
        super.moveToLeftEndOfLine(sender)
        if selectedRange().length == 0 { onClampCollapsedCaret?() }
    }

    public override func moveToRightEndOfLine(_ sender: Any?) {
        super.moveToRightEndOfLine(sender)
        if selectedRange().length == 0 { onClampCollapsedCaret?() }
    }

    public override func moveToBeginningOfParagraph(_ sender: Any?) {
        super.moveToBeginningOfParagraph(sender)
        if selectedRange().length == 0 { onClampCollapsedCaret?() }
    }

    public override func moveToBeginningOfDocument(_ sender: Any?) {
        super.moveToBeginningOfDocument(sender)
        if selectedRange().length == 0 { onClampCollapsedCaret?() }
    }

    public override func moveWordLeft(_ sender: Any?) {
        if onPhotoCommand?("moveWordLeft:") != true {
            super.moveWordLeft(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveWordRight(_ sender: Any?) {
        if onPhotoCommand?("moveWordRight:") != true {
            super.moveWordRight(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func moveWordBackward(_ sender: Any?) {
        if onPhotoCommand?("moveWordBackward:") != true {
            super.moveWordBackward(sender)
            if selectedRange().length == 0 { onClampCollapsedCaret?() }
        }
    }

    public override func keyDown(with event: NSEvent) {
        cancelFrontmatterTransition()
        if photoPointer?.dragging == true {
            cancelPhotoInteraction(animated: event.keyCode == 53)
            if event.keyCode == 53 { return }
        }
        if photoDragPreview == nil && event.keyCode != 53 {
            clearPhotoDropGap()
            restorePhotoParagraph()
        }
        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        if compactPress != nil { cancelCompactPhotoPress(); return }
        if checkboxPointer != nil { cancelCheckboxInteraction(); return }
        guard photoPointer != nil else { super.cancelOperation(sender); return }
        cancelPhotoInteraction(animated: true)
    }

    // MARK: - Pointer, Menu & Responder Overrides

    public override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let link = linkCharacter(at: point),
           let url = (link.value as? URL) ?? (link.value as? String).flatMap(URL.init(string:)),
           url.scheme == "torrey-footnote" {
            let menu = NSMenu()
            for (title, action) in [("Cut", #selector(cut(_:))), ("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))), ("Select All", #selector(selectAll(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            return menu
        }
        let items = [linkContextMenuItem?(point), photoContextMenuItem?(point)].compactMap { $0 }
        let menu = super.menu(for: event)
        guard !items.isEmpty else { return menu }
        let result = menu ?? NSMenu()
        if !result.items.isEmpty { result.addItem(.separator()) }
        for item in items { result.addItem(item) }
        return result
    }

    public override func mouseDown(with event: NSEvent) {
        onMousePressChange?(true)
        cancelFrontmatterTransition()
        if showsParagraphHover { needsDisplay = true }
        if photoDragPreview == nil { restorePhotoParagraph() }
        let point = convert(event.locationInWindow, from: nil)
        cancelCheckboxInteraction()
        // A press whose release never arrived (the app lost the mouse mid-press) ends here.
        cancelCompactPhotoPress()
        if event.modifierFlags.intersection([.shift, .command, .option, .control]) == .option,
           let onOptionClick, onOptionClick(point) {
            return
        }
        // A click on a wrapped table puts the caret in it (the editor expands
        // it to text); Shift and the other modifiers keep native selection.
        if event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let onWrappedTableClick, let hit = wrappedTable(at: point) {
            window?.makeFirstResponder(self)
            onWrappedTableClick(hit.layout, hit.cell)
            return
        }
        if event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let range = checkboxAtPoint?(point) {
            window?.makeFirstResponder(self)
            checkboxPointer = (range, point, characterIndexForInsertion(at: point), false)
            return
        }
        // A one-line photo is text under the mouse: a drag selects text from its nearer edge,
        // a click selects it, a double-click also previews it, a triple-click selects its
        // paragraph (`CompactPhotoPress`). Shift and the other modifiers keep native selection.
        if event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let photo = compactPhotoAtPoint?(point) {
            beginCompactPhotoPress(event, at: point, photo: photo)
            return
        }
        guard event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let range = photoAtPoint?(point) else {
            // AppKit's mouse-tracking loop runs inside this call until the button is up.
            isTrackingMouse = true
            defer { isTrackingMouse = false }
            super.mouseDown(with: event)
            // The tracking loop took the mouse-up: `mouseUp(with:)` is not called.
            onMousePressChange?(false)
            if isEditable, event.clickCount == 1, selectedRange().length == 0,
               event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
                if !frontmatterTagRanges.isEmpty, let layout = textLayoutManager {
                    let local = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
                    if let offset = FrontmatterTagLayout.insertionOffset(
                        at: local, proposed: selectedRange().location, tags: frontmatterTagRanges,
                        in: layout, fontSize: decorationBaseFontSize
                    ), offset != selectedRange().location {
                        setSelectedRange(NSRange(location: offset, length: 0))
                    }
                }
                onClampCollapsedCaret?()
            }
            return
        }
        window?.makeFirstResponder(self)
        let rect = boundingRect(for: range)
        let anchor: NSPoint
        if let rect, rect.width > 0, rect.height > 0 {
            let vertical = (point.y - rect.minY) / rect.height
            anchor = NSPoint(x: min(1, max(0, (point.x - rect.minX) / rect.width)),
                             y: min(1, max(0, isFlipped ? vertical : 1 - vertical)))
        } else {
            anchor = NSPoint(x: 0.5, y: 0.5)
        }
        photoPointer = (range, point, anchor, false)
        onPhotoPointerDown?(range)
    }

    public override func rightMouseDown(with event: NSEvent) {
        cancelCompactPhotoPress()
        super.rightMouseDown(with: event)
    }

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFirstResponderChange?() }
        return became
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { cancelCompactPhotoPress(); invalidateEmptyTag(); onFirstResponderChange?() }
        return resigned
    }

    public override func mouseDragged(with event: NSEvent) {
        if compactPress != nil { dragCompactPhotoPress(event); return }
        if var pointer = checkboxPointer {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - pointer.origin.x, point.y - pointer.origin.y) >= 5 { pointer.dragging = true }
            checkboxPointer = pointer
            if pointer.dragging {
                _ = autoscroll(with: event)
                let end = characterIndexForInsertion(at: point)
                if end != pointer.anchor {
                    // A range selection keeps Render layout stable while dragging.
                    setSelectedRange(NSRange(location: min(pointer.anchor, end), length: abs(end - pointer.anchor)))
                }
            }
            return
        }
        guard var pointer = photoPointer else { super.mouseDragged(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - pointer.origin.x, point.y - pointer.origin.y) >= 5 { pointer.dragging = true }
        photoPointer = pointer
        if pointer.dragging {
            _ = autoscroll(with: event)
            photoDragPoint = point
            onPhotoDrag?(point, false)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        // The checkbox, photo and one-line photo presses end here, after their handling.
        defer { onMousePressChange?(false) }
        if compactPress != nil {
            compactPress?.windowPoint = event.locationInWindow
            endCompactPhotoPress()
            return
        }
        if let pointer = checkboxPointer {
            checkboxPointer = nil
            let point = convert(event.locationInWindow, from: nil)
            if !pointer.dragging, hypot(point.x - pointer.origin.x, point.y - pointer.origin.y) < 5,
               checkboxAtPoint?(point) == pointer.range {
                onCheckboxClick?(point)
            }
            return
        }
        guard let pointer = photoPointer else { super.mouseUp(with: event); return }
        photoPointer = nil
        if pointer.dragging { onPhotoDrag?(convert(event.locationInWindow, from: nil), true) }
        else if photoAtPoint?(convert(event.locationInWindow, from: nil)) == pointer.range { onPhotoClick?(pointer.range) }
        if photoDragPreview != nil { clearPhotoDragPresentation(animated: true) }
        onPhotoCancel?()
    }

    // MARK: - Pasteboard & Dragging Overrides

    public override func copy(_ sender: Any?) {
        if !copyMarkdown(to: .general, cutting: false) { super.copy(sender) }
    }

    public override func cut(_ sender: Any?) {
        if !copyMarkdown(to: .general, cutting: true) { super.cut(sender) }
    }

    public override func paste(_ sender: Any?) {
        if imagesEnabled, onFileDrop != nil, NSPasteboard.general.types?.contains(where: { [.fileURL, .png, .tiff].contains($0) }) == true {
            if isEditable { _ = onFileDrop?(NSPasteboard.general) }
            return
        }
        if !pasteMarkdown(from: .general) { super.paste(sender) }
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if imagesEnabled, isFileDrop(sender), onFileDrop != nil { return updateFileDrag(sender) }
        return super.draggingEntered(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if imagesEnabled, isFileDrop(sender), onFileDrop != nil { return updateFileDrag(sender) }
        return super.draggingUpdated(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onFileDropEnded?()
        super.draggingExited(sender)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        onFileDropEnded?()
        super.draggingEnded(sender)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if imagesEnabled, isFileDrop(sender), onFileDrop != nil {
            defer { onFileDropEnded?() }
            guard isEditable else { return false }
            let point = convert(sender.draggingLocation, from: nil)
            guard onFileDropTarget?(point, true) == true else { return false }
            return onFileDrop?(sender.draggingPasteboard) ?? false
        }
        return super.performDragOperation(sender)
    }

    // MARK: - View Lifecycle, Selection, Layout & Drawing Overrides

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, window !== newWindow {
            cancelFrontmatterTransition()
            cancelPhotoInteraction()
            cancelCheckboxInteraction()
            cancelCompactPhotoPress()
            onLinkHoverPoint?(nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !observesSpacingVisualization {
            observesSpacingVisualization = true
            NotificationCenter.default.addObserver(self, selector: #selector(spacingVisualizationChanged),
                name: .debugSpacingVisualizationDidChange, object: nil)
        }
    }

    @objc private func spacingVisualizationChanged() { needsDisplay = true }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public override func viewWillStartLiveResize() {
        cancelFrontmatterTransition()
        super.viewWillStartLiveResize()
        liveResizeScrollAnchor = captureScrollAnchor()
    }

    /// AppKit's TextKit 2 NSTextView ends a live resize (a window resize, or
    /// an NSSplitView divider drag beside the editor) by re-anchoring its scroll
    /// position: `viewDidEndLiveResize` → `_setFrameSize:forceScroll:` →
    /// `scrollToLocation:selectionAffinity:verticalOffset:`, which scrolls the
    /// clip view directly (bypassing `adjustScroll` and `scrollRangeToVisible`).
    /// That anchor ignores the scroll view's top content inset and clamps away
    /// the text container's top margin, so a document at its top — or a short
    /// note — ends up with its first lines under the transparent toolbar, and a
    /// scrolled document shifts by up to the inset. Re-apply the anchor taken
    /// below the inset when the resize started, against the reflowed layout.
    public override func viewDidEndLiveResize() {
        let anchor = liveResizeScrollAnchor
        liveResizeScrollAnchor = nil
        super.viewDidEndLiveResize()
        guard let anchor, scrollViewShowingSelf != nil else { return }
        // AppKit also leaves that anchored scroll pending and repeats it from
        // the next viewport layout (`textViewportLayoutControllerDidLayout:`).
        // Run that layout now, so the correction below is the last word.
        layoutSubtreeIfNeeded()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        restoreScrollAnchor(anchor)
        if scrollPreservationDepth > 0 { pendingLiveResizeScrollAnchor = anchor }
    }

    public override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let previous = selectedRanges
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if previous != ranges { invalidateEmptyTag() }
        // A wrapped table's selection tint covers its whole drawn rectangle,
        // which the text's own selection redraw does not.
        for layout in tableLayouts where layout.isWrapped {
            let touched = (previous + ranges).contains { NSIntersectionRange($0.rangeValue, layout.fullRange).length > 0 }
            if touched, let rect = wrappedTableRect(for: layout, window: decorationWindow()) { setNeedsDisplay(rect.insetBy(dx: -2, dy: -2)) }
        }
    }

    public override func layout() {
        super.layout()
        if allowsSpacingVisualization, DebugSettings.shared.visualizeSpacing { needsDisplay = true }
        onParagraphReorderLayout?()
        // The off-transition must clear the pool here, not just rely on
        // `repositionLineNumbers()`'s own internal guard — that guard is
        // only reached when this branch calls it, so toggling line numbers
        // off left the previous labels on screen (orphaned) until something
        // else happened to call `clearLineNumbers()`, while text reflowed
        // to the no-gutter inset underneath/through them.
        if showLineNumbers {
            repositionLineNumbers()
        } else {
            clearLineNumbers()
        }
        if DebugSettings.shared.decorationUpdates {
            repositionBlockquoteBars()
            repositionCodeCopyButtons()
        }
        // Code block backgrounds and table grids are painted in
        // `drawBackground(in:)`, not positioned as subviews here — see that
        // override for why (subviews always draw on top of text on macOS).
        // The copy button IS a subview (see `repositionCodeCopyButtons()`)
        // — it's a control that needs real hit-testing, and it lives in the
        // panel's padding where there's no text underneath it to hide.
    }

    /// Paints code block panels and table grids BEHIND the glyphs.
    ///
    /// AppKit draws an `NSView`'s own content first and its subviews on top —
    /// a subview can never render behind the text the text view itself draws.
    /// That's fine for blockquote bars: they're thin and sit in the left
    /// margin where there's no text, so drawing on top is invisible. It's
    /// fatal for a full-width, opaque code block panel: as a subview it was
    /// painted over the code text, hiding it completely.
    ///
    /// `drawBackground(in:)` is AppKit's designated hook for exactly this —
    /// it runs before glyph drawing for `rect`, so anything painted here
    /// lands behind the text. Do NOT revert this to a subview approach.
    ///
    /// Geometry comes from `boundingRect(for:)`, the same TextKit 2 helper
    /// `repositionBlockquoteBars()` uses (ensures layout for the range, reads
    /// fragment geometry via `enumerateTextSegments`). Every call recomputes
    /// from current layout — no cached rects — so panels never smear or lag
    /// while scrolling.
    public override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        NSColor.separatorColor.setFill()
        for line in horizontalRuleRects(in: rect) { line.fill() }
        drawFrontmatterTags(in: rect)
        if DebugSettings.shared.decorationUpdates {
            drawCodeBlockBackgrounds(in: rect)
            drawTableGrids(in: rect)
            drawParagraphHover(in: rect)
        }
        drawFindHighlights(in: rect)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if allowsSpacingVisualization, DebugSettings.shared.visualizeSpacing, let layout = textLayoutManager, let storage = textStorage {
            for region in TextSpacingVisualization.regions(layout: layout, storage: storage,
                origin: textContainerOrigin, width: max(0, bounds.width - 2 * textContainerOrigin.x), visibleRect: dirtyRect) {
                TextSpacingVisualization.color(for: region.kind).setFill()
                region.rect.fill()
            }
        }
        if let marker = photoDropIndicator {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: marker, xRadius: 4, yRadius: 4).fill()
            NSColor.controlAccentColor.setFill()
            let line = NSRect(x: marker.minX, y: marker.midY - 1.5, width: marker.width, height: 3)
            NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    // MARK: - Scrolling Overrides

    /// Block ALL adjustScroll during suppression. The debounced highlight path
    /// can trigger compensating scrolls of 300-400pt that undo the user's
    /// cursor-following scroll. Since we save/restore the scroll position in
    /// performWithoutScrolling, any adjustScroll during suppression is unwanted.
    public override func adjustScroll(_ newVisible: NSRect) -> NSRect {
        guard DebugSettings.shared.customAdjustScroll else {
            return super.adjustScroll(newVisible)
        }

        if suppressScrollToVisible {
            if DebugSettings.shared.scrollLogging {
                let delta = abs(newVisible.origin.y - visibleRect.origin.y)
                DebugSettings.shared.log("adjustScroll BLOCKED delta=\(delta) proposed=\(newVisible.origin.y)")
            }
            return visibleRect
        }
        return super.adjustScroll(newVisible)
    }

    public override func scrollRangeToVisible(_ range: NSRange) {
        // When debug flag is OFF, use NSTextView's default behavior
        guard DebugSettings.shared.customScrollRangeToVisible else {
            if suppressScrollToVisible {
                if DebugSettings.shared.scrollLogging {
                    DebugSettings.shared.log("scrollRangeToVisible BLOCKED (super) range=\(range)")
                }
                return
            }
            super.scrollRangeToVisible(range)
            return
        }

        if suppressScrollToVisible {
            if DebugSettings.shared.scrollLogging {
                DebugSettings.shared.log("scrollRangeToVisible BLOCKED range=\(range)")
            }
            return
        }

        revealInsertionPoint(in: range)
    }

    /// Read before a Render edit changes the document height. The last editable
    /// line can precede a closing fence, a trailing newline or more text.
    var hasVisibleInsertionPoint: Bool {
        let selection = selectedRange()
        guard selection.length == 0, let scrollView = scrollViewShowingSelf,
              let line = insertionRect(at: selection.location) else { return false }
        let clip = scrollView.contentView
        let caret = convert(line, to: clip)
        let insets = scrollView.contentInsets
        return caret.maxY > clip.bounds.minY + insets.top && caret.minY < clip.bounds.maxY - insets.bottom
    }

    /// An explicit edit can follow the caret while AppKit's automatic scrolls
    /// are still suppressed during a restyle.
    func revealInsertionPoint(in range: NSRange) {
        guard let scrollView = enclosingScrollView else { return }

        // Lay out the target paragraph first to keep an interior caret stable.
        // At the end, viewport layout can revise the estimated height of all
        // the preceding text, so measure the insertion point only afterwards.
        let atEnd = range.length == 0 && range.location == textStorage?.length
        for pass in 0..<2 {
            let interiorRect = atEnd ? nil : insertionRect(at: range.location)
            needsLayout = true
            layoutSubtreeIfNeeded()
            guard let lineRect = interiorRect ?? insertionRect(at: range.location) else { return }
            let clipBounds = scrollView.contentView.bounds
            let insets = scrollView.contentInsets
            let documentBounds = convert(bounds, to: scrollView.contentView)
            let padding: CGFloat = 20
            let caret = convert(lineRect, to: scrollView.contentView)
            var rect = caret.insetBy(dx: 0, dy: -padding)
            // Clamp only the padding at document edges, retaining the existing
            // margins. Never clip the line itself if its new frame is still pending.
            let paddedBottom = min(rect.maxY, max(documentBounds.maxY, caret.maxY))
            rect.origin.y = max(rect.minY, min(documentBounds.minY, caret.minY))
            // A document-start request includes its top margin. AppKit's native
            // offscreen handoff can move the first fragment's provisional origin
            // while a SwiftUI host is still laying out, hiding that margin under
            // the toolbar. The document boundary is already known; anchor it
            // directly below the content inset instead of relocating the viewport.
            if range.location == 0 { rect.origin.y = documentBounds.minY }
            rect.size.height = max(0, paddedBottom - rect.minY)
            let visibleRect = NSRect(x: clipBounds.minX, y: clipBounds.minY + insets.top,
                                     width: clipBounds.width,
                                     height: max(0, clipBounds.height - insets.top - insets.bottom))
            let minY = -insets.top
            let maxY = max(minY, frame.height - clipBounds.height + insets.bottom)
            if rect.minY >= visibleRect.minY && rect.maxY <= visibleRect.maxY {
                // A Render edit can shorten the last block. While adjustScroll
                // is suppressed the caret can fit but the clip still extends
                // past the new bottom. Let the clamp below bring it back.
                guard suppressScrollToVisible, clipBounds.minY > maxY + 0.5 else { return }
            } else if pass == 0 && range.location != 0 {
                super.scrollRangeToVisible(range)
                textLayoutManager?.textViewportLayoutController.layoutViewport()
                continue
            }
            var newOrigin = clipBounds.origin
            newOrigin.y += CaretViewport.scrollDelta(for: rect, in: visibleRect)
            newOrigin.y = min(max(minY, newOrigin.y), maxY)
            scrollView.contentView.scroll(to: newOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            return
        }
    }
}
#endif
