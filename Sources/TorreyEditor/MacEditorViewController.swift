//
//  MacEditorViewController.swift
//  TorreyEditor
//
//  macOS native editor using NSTextView with TextKit 2
//

#if os(macOS)
import Torrey
import AppKit
import QuartzCore
import SwiftUI

/// How the editor shows images in Render mode (see `MacEditorViewController.imagePresentation`).
public enum ImagePresentation: Equatable, Sendable {
    /// Images the host allows show as photos (`imagesEnabled` on).
    case inline
    /// Image Markdown shows as written (`imagesEnabled` off).
    case source
    /// Each image `.inline` would draw as a photo (the same host authorization, so with no
    /// authorization callback this is `.inline`) shows instead as one text-line-tall
    /// attachment: a small square thumbnail of the image and a short label
    /// (`compactImageLabel`, or `defaultCompactLabel(for:)`). The thumbnail comes from the
    /// host's image provider, downsampled once and cached; while the provider has no image
    /// for the reference, a photo glyph takes its place at the same size, and bumping
    /// `imageRevision` swaps one for the other without touching the text. Editing,
    /// selection, the clipboard and Undo are exactly `.inline`'s: the attachment is one
    /// object in the text, and the selection highlight shows through its transparent
    /// ground. For hosts that show the images elsewhere, such as a header carousel, and
    /// still want each photo's place visible in the text.
    case compact

    /// The label `.compact` shows when the host gives none: the alt text, trimmed, when it
    /// has any; otherwise the destination's last path component without its extension
    /// (percent escapes decoded for a standard reference).
    public static func defaultCompactLabel(for reference: MarkdownImageReference) -> String {
        let alt = reference.altText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alt.isEmpty { return alt }
        var destination = reference.destination
        if reference.syntax == .standard { destination = destination.removingPercentEncoding ?? destination }
        let name = (destination as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }
}

/// NSViewController hosting an NSTextView for Markdown editing on macOS
public final class MacEditorViewController: NSViewController, NSMenuItemValidation {

    isolated deinit {
        if let linkHoverScrollObserver { NotificationCenter.default.removeObserver(linkHoverScrollObserver) }
        cancelDebouncedHighlight()
        restoreViewStateTask?.cancel()
        elementCachePurgeTask?.cancel()
        tableWidthRenderTask?.cancel()
        cancelListsRendering()
        cancelHighlightStyling()
    }

    /// Host capability, deliberately independent of persistent editor settings.
    /// Off preserves image Markdown literally and never calls image/file handlers.
    public var imagesEnabled = false {
        didSet {
            guard oldValue != imagesEnabled else { return }
            // Images off are `.source`, whatever drew them before.
            if !imagesEnabled { compactsImages = false }
            textView?.imagesEnabled = imagesEnabled
            if #available(macOS 27, *) {
                (paragraphReorderHost as? ParagraphReorderHostingView)?.floatingPhotoDrag.cancel(immediately: true)
            }
            textView?.cancelPhotoInteraction()
            photoDragSnapshot = nil
            photoMenuSession = UUID()
            endFileDrop()
            refreshImages()
            scheduleParagraphReorderRefresh()
        }
    }

    /// `.inline` and `.source` are `imagesEnabled` on and off; `.compact` is `imagesEnabled`
    /// on with each photo drawn as a one-line attachment.
    public var imagePresentation: ImagePresentation {
        get { imagesEnabled ? (compactsImages ? .compact : .inline) : .source }
        set {
            // A composition in progress commits under the presentation it began with.
            if isViewLoaded, newValue != imagePresentation { settleComposition() }
            let enable = newValue == .inline || newValue == .compact
            let compact = newValue == .compact
            let compactChanged = compact != compactsImages
            // Set before `imagesEnabled`, whose change renders with it.
            compactsImages = compact
            if imagesEnabled != enable {
                imagesEnabled = enable
            } else if compactChanged {
                refreshImages()
                scheduleParagraphReorderRefresh()
            }
        }
    }
    /// `.compact`: the photos `.inline` would draw are drawn as one-line attachments.
    var compactsImages = false
    /// The label `.compact` shows for an image; nil, or a nil or empty answer, shows
    /// `ImagePresentation.defaultCompactLabel(for:)`. Read when the text renders; call
    /// `refreshImages()` when the answers change.
    public var compactImageLabel: ((MarkdownImageReference) -> String?)? {
        didSet { renderProviderRevision = nil }
    }
    /// The rendered selection the last time it changed with the text showing the last render.
    var lastRenderedSelection = NSRange(location: 0, length: 0)

    /// The host authorizes destinations and supplies decoded local images. No remote fetches.
    /// The provider is asked for every image on each render, on the main thread, so it
    /// answers from memory: the same image object while a picture is unchanged, and a new
    /// object when it changes (`.compact` keeps one thumbnail per image object).
    public var imageProvider: ((String) -> NSImage?)? {
        didSet { renderProviderRevision = nil }
    }
    public var imageDestinationAllowed: ((String) -> Bool)? {
        didSet { renderProviderRevision = nil }
    }
    public var onImagePreview: ((String) -> Void)?
    /// Optional reference-aware image callbacks; when nil, fall back to the string callbacks above.
    public var imageReferenceProvider: ((MarkdownImageReference) -> NSImage?)? {
        didSet { renderProviderRevision = nil }
    }
    public var imageReferenceAllowed: ((MarkdownImageReference) -> Bool)? {
        didSet { renderProviderRevision = nil }
    }
    public var onImageReferencePreview: ((MarkdownImageReference) -> Void)?
    /// Called first when a click in Render mode lands on a rendered link (a standard link,
    /// wikilink or autolink), with the link and the click's event (read its modifier keys).
    /// Return true to consume the click or false to open the URL. With a handler
    /// installed, clicks without a matching source span are consumed without opening.
    /// With no handler, the editor opens the URL directly.
    public var onOpenLink: ((MarkdownEditorLink, NSEvent?) -> Bool)?
    /// Reports the rendered link under the pointer in Render mode, and nil when the pointer
    /// leaves it (or scrolling or layout moves it away). Never while a mouse button is down.
    public var onHoverLink: ((MarkdownEditorLinkHover?) -> Void)? {
        didSet { updateLinkHoverTracking() }
    }
    /// ⌘K and the "Edit Link…" context-menu item edit the link at the selection in a popover,
    /// and ⌥-click on a rendered link places the caret instead of following it. Off by default.
    public var allowsLinkEditing = false {
        didSet { if oldValue != allowsLinkEditing { updateLinkEditingHooks() } }
    }
    var hoveredLink: MarkdownEditorLinkHover?
    /// `sourceRevision` when `hoveredLink` was read.
    var hoveredRevision = -1
    /// Each link the last Render-mode render placed: its source and rendered ranges.
    var renderedLinks: [MarkdownRenderer.RenderedLink] = []
    var linkHoverRefreshPending = false
    var linkHoverScrollObserver: NSObjectProtocol?
    var linkEditorPopover: NSPopover?
    /// Native paragraph/image reordering is opt-in; older systems keep the editor.
    public var allowsParagraphReordering = false {
        didSet { updateTextContainerInset(); scheduleParagraphReorderRefresh() }
    }
    var paragraphReorderHost: AnyObject?
    var paragraphReorderDocument: ParagraphReorderDocument?
    var paragraphReorderMode: EditorMode?
    var paragraphReorderAttributes: NSAttributedString?
    var paragraphReorderWidth: CGFloat = 0
    var paragraphReorderRefreshPending = false

    /// Floats a small bar of Subtitle, Heading, Checklist and Code Block buttons just above a
    /// range selection in Text, Highlight and Render. Off by default.
    public var showsSelectionFormatBar = false {
        didSet {
            guard oldValue != showsSelectionFormatBar else { return }
            if !showsSelectionFormatBar { selectionFormatBar?.isHidden = true }
            scheduleSelectionFormatBarUpdate()
        }
    }
    /// The bar above the selection, made the first time it shows.
    var selectionFormatBar: MacSelectionFormatBar?
    /// Whether an update of the bar is queued (`scheduleSelectionFormatBarUpdate()`).
    var selectionFormatBarUpdatePending = false
    /// Test seam: the bar shows only in the key window. Windows hosted by `swift test` need
    /// not become key, so tests turn this off.
    var selectionFormatBarRequiresKeyWindow = true

    public var allowsPhotoReordering = false
    /// Opt-in for hosts importing photos as standalone Markdown blocks.
    public var photoDropsAtBlockBoundaries = false
    public var onFileDrop: ((NSPasteboard) -> Bool)?
    /// The editor refused an edit, with a message for the user. The host must not set the
    /// editor's text synchronously from inside this callback.
    public var onEditRejected: ((String) -> Void)?
    let editorUndoManagers = NSHashTable<UndoManager>.weakObjects()

    private var isMovingTextView = false

    /// Runs `body`, in which the host moves this editor's text view to another superview in
    /// the same window (into or out of a header container, say), and keeps the editor's Undo
    /// across the move. Leaving a window otherwise discards it (`discardEditorUndo()`); so
    /// does this when the text view was in a window and is not back in that same window once
    /// `body` returns (the Undo it keeps belongs to that window).
    public func movingTextView(_ body: () -> Void) {
        let wasMoving = isMovingTextView
        let window = isViewLoaded ? textView.window : nil
        isMovingTextView = true
        defer {
            isMovingTextView = wasMoving
            // Out of a window it was in, or into another one. A text view in no window
            // before had nothing to leave, as without this call.
            if !wasMoving, isViewLoaded, let window, textView.window !== window { discardEditorUndo() }
        }
        body()
    }

    /// Remove only this editor's history, leaving the host's Undo intact.
    public func discardEditorUndo() {
        caretFollowGeneration &+= 1
        if let manager = textView?.undoManager { editorUndoManagers.add(manager) }
        for manager in editorUndoManagers.allObjects {
            manager.removeAllActions(withTarget: self)
            if let textView { manager.removeAllActions(withTarget: textView) }
        }
        editorUndoManagers.removeAllObjects()
    }

    public func finishEditingSession() {
        (paragraphReorderHost as? NSView)?.removeFromSuperview()
        paragraphReorderHost = nil
        allowsParagraphReordering = false
        selectionFormatBar?.removeFromSuperview()
        selectionFormatBar = nil
        showsSelectionFormatBar = false
        textView?.cancelFrontmatterTransition()
        textView?.cancelPhotoInteraction()
        discardEditorUndo()
        cancelDebouncedHighlight()
        teardownFindSession()
        restoreViewStateTask?.cancel()
        cancelListsRendering()
        cancelHighlightStyling()
        elementCachePurgeTask?.cancel()
        tableWidthRenderTask?.cancel()
        tableWidthRenderTask = nil
        onTextChange = nil
        photoDragSnapshot = nil
        photoMenuSession = UUID()
        endFileDrop()
        onImagePreview = nil
        onImageReferencePreview = nil
        compactImageLabel = nil
        onFileDrop = nil
        onEditRejected = nil
        closeLinkEditor()
        onOpenLink = nil
        onHoverLink = nil
        onFindStateChange = nil
    }
    public var recognizesFrontmatter = true {
        didSet {
            guard oldValue != recognizesFrontmatter else { return }
            renderer.recognizesFrontmatter = recognizesFrontmatter
            proseTail = nil
            if isViewLoaded { applyMode() }
        }
    }
    var footnoteNavigation = FootnoteNavigation()

    /// Enables footnotes in Render and marker styling in Highlight. Lists stays literal.
    public var recognizesFootnotes = false {
        didSet {
            guard oldValue != recognizesFootnotes else { return }
            tokenizer.recognizesFootnotes = recognizesFootnotes
            renderer.recognizesFootnotes = recognizesFootnotes && mode == .render
            proseTail = nil
            footnoteNavigation = FootnoteNavigation()
            if isViewLoaded { applyMode() }
        }
    }

    /// Opt-in recognition for `[[target]]` and `[[target|alias]]` wikilinks.
    public var recognizesWikiLinks = false {
        didSet {
            guard oldValue != recognizesWikiLinks else { return }
            tokenizer.recognizesWikiLinks = recognizesWikiLinks
            renderer.recognizesWikiLinks = recognizesWikiLinks
            updateLinkTextAttributes()
            guard isViewLoaded else { return }
            if mode.usesRenderedText {
                refreshLinks()
            } else {
                applyMode()
                updateTableContext()
            }
        }
    }
    /// Opt-in recognition for `![[filename]]`, `![[filename|width]]`, and `![[filename|alt]]` Obsidian embeds.
    public var recognizesObsidianEmbeds = false {
        didSet {
            guard oldValue != recognizesObsidianEmbeds else { return }
            tokenizer.recognizesObsidianEmbeds = recognizesObsidianEmbeds
            renderer.recognizesObsidianEmbeds = recognizesObsidianEmbeds
            guard isViewLoaded else { return }
            if mode.usesRenderedText {
                refreshImages()
            } else {
                applyMode()
            }
            scheduleParagraphReorderRefresh()
        }
    }
    /// Only the SwiftUI host can vouch for this set of callbacks. Replacing
    /// a callback directly restores the conservative full-render path.
    struct RenderProviderRevision: Equatable {
        let links: Int
        let images: Int
        let hasResolver: Bool
    }
    var renderProviderRevision: RenderProviderRevision?
    var allowsRenderSplicing: Bool {
        (!compactsImages && linkResolver == nil) || renderProviderRevision != nil
    }

    /// Optional resolver for standard Markdown links and opt-in wikilinks.
    public var linkResolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)? {
        didSet {
            renderProviderRevision = nil
            renderer.linkResolver = linkResolver
            proseTail = nil
            updateLinkTextAttributes()
        }
    }
    private var animatesNextFrontmatterChange = true

    /// Presentation of a recognized metadata header in Render mode.
    public var frontmatterPresentation: FrontmatterPresentation = .source {
        willSet {
            guard newValue != frontmatterPresentation, mode == .render, isViewLoaded else { return }
            // Flush against the same rendered storage and map that began the
            // composition. AppKit can clear the mark before its commit callback;
            // settle it as the input system commits, then flush anything left.
            settleComposition()
            commitTextComposition()
        }
        didSet {
            guard frontmatterPresentation != oldValue, mode == .render, isViewLoaded else { return }
            proseTail = nil
            let shouldAnimate = animatesNextFrontmatterChange
                && !isBatchEditing
                && !isApplyingSettings
                && recognizesFrontmatter
                && ((oldValue == .expanded && frontmatterPresentation == .collapsed)
                    || (oldValue == .collapsed && frontmatterPresentation == .expanded))
            if shouldAnimate,
               let source = originalTextBeforeRender,
               let prefix = MarkdownFrontmatter.prefixRange(in: source) {
                textView.performFrontmatterDisclosureTransition(
                    expanding: frontmatterPresentation == .expanded,
                    prefixLength: prefix.length
                ) {
                    updateRenderSyntaxVisibility()
                }
            } else {
                textView?.cancelFrontmatterTransition()
                updateRenderSyntaxVisibility()
            }
            refreshFindAfterModeOrPresentationChange()
        }
    }

    /// Updates `frontmatterPresentation` with explicit control over slide animation.
    public func setFrontmatterPresentation(_ newValue: FrontmatterPresentation, animated: Bool) {
        let previous = animatesNextFrontmatterChange
        animatesNextFrontmatterChange = animated
        defer { animatesNextFrontmatterChange = previous }
        frontmatterPresentation = newValue
    }
    public var isEditable = true {
        didSet {
            textView?.isEditable = isEditable
            if let textView {
                textView.updateTrackingAreas()
                textView.window?.invalidateCursorRects(for: textView)
            }
            scheduleParagraphReorderRefresh()
            if !isEditable {
                textView?.cancelPhotoInteraction()
                textView?.cancelCheckboxInteraction()
                closeLinkEditor()
            }
            updateFindBarEditableState()
            scheduleSelectionFormatBarUpdate()
        }
    }
    var compositionSnapshot: (source: String, visible: String)?
    /// Commits marked text as the input system commits it (its string over its range,
    /// through the composition path), then tells the input context it is done.
    func settleComposition() {
        guard textView.hasMarkedText() else { return }
        let marked = textView.markedRange()
        let string = textView.attributedSubstring(forProposedRange: marked, actualRange: nil)?.string ?? ""
        textView.insertText(string, replacementRange: marked)
        textView.inputContext?.discardMarkedText()
    }

    /// The rendered selection a composition began on: what it replaces.
    var compositionSelection: NSRange?
    /// The user's selection when the composition began (restored when it is refused).
    var compositionUserSelection: NSRange?
    /// `compositionSelection` in the source, and the source revision, when the composition began.
    var compositionSource: (range: NSRange, revision: Int)?
    /// The images the last render drew as a marker or an attachment: opaque tokens.
    var renderedImageSources: [NSRange] = []
    /// The storage's edit revisions when the composition began (`MacEditorTextView.compositionEditRevision`).
    var compositionStartRevisions: (storage: Int, composition: Int)?
    var renderedImages: [MarkdownRenderer.RenderedImage] = []
    var imageLayoutWidth: CGFloat = 0
    /// `compactFragmentWidth` when the last render drew `.compact` photos.
    var compactLayoutWidth: CGFloat = 0
    /// The column the widest `.compact` photo needs to show its whole label (indents included),
    /// and whether any is narrower than that: a resize matters only to those.
    var compactWidthNeeded: CGFloat = 0
    var compactClamped = false
    /// Whether the column's width changed enough to redraw some `.compact` photo.
    private var compactWidthChangeMatters: Bool {
        let width = compactFragmentWidth
        return abs(width - compactLayoutWidth) > 1 && (compactClamped || width < compactWidthNeeded)
    }
    /// The width a line of text has: the text column less the line fragment padding.
    var compactFragmentWidth: CGFloat {
        scrollView.contentSize.width - 2 * textView.textContainerInset.width - 2 * (textView.textContainer?.lineFragmentPadding ?? 0)
    }

    var photoDragSnapshot: (source: String, rendered: NSRange, reference: NSRange, locations: [Int])?


    var pendingLinkRefresh = false
    var pendingImageRefresh = false

    private func updateLinkTextAttributes() {
        textView?.stylesLinksPerRun = recognizesWikiLinks || linkResolver != nil
    }

    var currentRenderAppearance: NSAppearance {
        (isViewLoaded ? view.appearance : nil) ?? NSAppearance.currentDrawing()
    }

    public func refreshLinks() {
        guard isViewLoaded else { return }
        linkResolutionDidChange()
        if textView.hasMarkedText() || textView.isChangingTextComposition
            || compositionSnapshot != nil || (mode.usesRenderedText && textView.isChangingListComposition) {
            pendingLinkRefresh = true
            return
        }
        pendingLinkRefresh = false
        if mode.usesRenderedText {
            let selection = sourceRange(fromRendered: textView.selectedRange())
            let edges = photoEdges(of: textView.selectedRange())
            let selectedRows = textView.selectedListRows
            let primaryRow = textView.selectedListRow
            expansionSelection = selection
            isBatchEditing = true
            let map = mode == .lists ? renderLists(source: text, selection: selection.location) : reRender(source: text)
            restoreRenderedSelection(selection, edges: edges, map: map)
            if mode == .lists, !selectedRows.isEmpty {
                textView.setListSelection(selectedRows, primary: primaryRow)
            }
            isBatchEditing = false
        } else if mode == .highlight {
            performHighlighting(immediate: true, fullDocument: true)
        }
    }

    // MARK: - Properties

    /// Size a full-height editor for a host that owns vertical scrolling.
    public func heightInScrollingContainer(width: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        if let scroll = scrollView as? MacEditorScrollView {
            scroll.scrollsWithParent = true
            scroll.hasVerticalScroller = false
        }
        if view.frame.width != width { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        view.layoutSubtreeIfNeeded()
        guard let layout = textView.textLayoutManager else { return 44 }
        layout.ensureLayout(for: layout.documentRange)
        return max(44, ceil(layout.usageBoundsForTextContainer.maxY + 2 * textView.textContainerInset.height))
    }

    var scrollView: NSScrollView!
    private var footerDocument: EditorFooterDocumentView?

    /// Adds a scrolling accessory below the text without adding characters to its storage.
    public func setDocumentFooter(_ content: AnyView?) {
        loadViewIfNeeded()
        guard content != nil || footerDocument != nil else { return }
        if let content, let footerDocument {
            footerDocument.update(content)
        } else {
            let origin = scrollView.contentView.bounds.origin
            let hadFocus = textView.window?.firstResponder === textView
            footerDocument?.footer.removeFromParent()
            footerDocument = content.map { EditorFooterDocumentView(content: $0, textView: textView) }
            if let footerDocument { addChild(footerDocument.footer) }
            if mode != .lists {
                installDocumentView()
                footerDocument?.layoutFooter()
                scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(
                    CGRect(origin: origin, size: scrollView.contentView.bounds.size)).origin)
                if hadFocus { textView.window?.makeFirstResponder(textView) }
            }
        }
    }
    var textView: MacListsTextView!
    /// Source-coordinate editing bridge shared with the native Lists table.
    public var listsEditor: MacListsTextView { textView }
    var activeEditorResponder: NSResponder { mode == .lists ? textView.listsTable : textView }
    private var documentHeight: CGFloat { scrollView.documentView?.frame.height ?? 0 }
    /// Vibrant backdrop shown through the window's transparent titlebar/
    /// toolbar strip. See `ChromeBackdropView` and `updateTranslucentChromeLayout()`.
    private var chromeBackdrop: ChromeBackdropView!
    private(set) var mode: EditorMode = .text {
        // Lists draws no table decorations, so it keeps tables' original display.
        didSet { renderer.laysOutTableGrids = mode != .lists }
    }
    /// Invalidates queued caret follows after edits, Undo, or presentation replacement.
    var caretFollowGeneration: UInt64 = 0
    let tokenizer = HighlightTokenizer()
    let styler = HighlightStyler()
    let renderer = MarkdownRenderer()
    let findController = FindController()
    var findPasteboardName: NSPasteboard.Name = .find
    var findBarView: MacFindBarView?
    public internal(set) var findState = FindState()
    public var onFindStateChange: ((FindState) -> Void)?
    var findRevealBlockRange: NSRange?
    var findDebounceTask: Task<Void, Never>?
    var findSearchCount = 0
    var isUpdatingFindSelection = false
    var isApplyingFindReplace = false
    private var highlightTask: Task<Void, Never>?
    private var highlightGeneration = 0
    private var isUsingTrailingCodeTypingAttributes = false

    func cancelDebouncedHighlight() {
        highlightGeneration &+= 1
        highlightTask?.cancel()
        highlightTask = nil
    }

    @concurrent private static func tokenizeInBackground(
        _ text: String,
        recognizesWikiLinks: Bool,
        recognizesObsidianEmbeds: Bool,
        recognizesFootnotes: Bool,
        recognizesFrontmatter: Bool
    ) async -> [Token] {
        HighlightTokenizer(
            recognizesWikiLinks: recognizesWikiLinks,
            recognizesObsidianEmbeds: recognizesObsidianEmbeds,
            recognizesFootnotes: recognizesFootnotes
        ).tokens(in: text, recognizesFrontmatter: recognizesFrontmatter)
    }
    /// A focus request can arrive while SwiftUI is still installing this
    /// controller. Keep it pending until the NSTextView has a window.
    private var shouldFocusEditorWhenVisible = false
    private(set) var pendingViewState: EditorViewState?
    private var restoreViewStateTask: Task<Void, Never>?
    /// From `focusNewDocument(caretAt:mode:)`: the source location whose
    /// Lists row is edited whenever this editor shows Lists, and the source
    /// revision it applies to, taken when the request is applied (a host may
    /// hand over the new document's text after asking). The first edit makes
    /// it stale for good, so it never reopens a row once the user has written
    /// anything.
    var pendingNewDocumentListsCaret: (location: Int, revision: Int?)?
    /// True while the deferred view-state task applies its mode, selection
    /// and responder, which the Lists row editing must follow, not precede.
    private(set) var isApplyingViewState = false

    /// Store original text when entering Render mode
    var originalTextBeforeRender: String? {
        didSet {
            listsSourceRevision &+= 1
            proseTail = nil
            cachedRenderFences = nil
        }
    }

    var cachedRenderFences: (bodyStart: Int, blocks: [FencedCodeBlock])?
    var renderFenceIndexBuildCount = 0

    /// Store cursor position before entering Render mode
    private var cursorPositionBeforeRender: NSRange?

    /// Task items from the last render (for checkbox tap detection)
    var renderTaskItems: [MarkdownRenderer.TaskItem] = [] {
        didSet {
            if let textView {
                textView.updateTrackingAreas()
                textView.window?.invalidateCursorRects(for: textView)
            }
        }
    }

    /// Position map from the last render (for translating rendered positions to
    /// source positions). In Lists and Render the presentation holds it, so a splice can
    /// change it in place.
    var currentPositionMap: PositionMap? {
        get {
            if mode == .lists, let listsPresentation { return listsPresentation.map }
            if mode == .render, let renderPresentation { return renderPresentation.map }
            return storedPositionMap
        }
        set { storedPositionMap = newValue }
    }
    private var storedPositionMap: PositionMap?
    /// Lists display state from the last full render, kept current by row splices.
    var listsPresentation: MacListsPresentation?
    /// The row style of the last full Lists render, shared by row splices.
    var listsRowStyle: MacListsRenderer.RowStyle?
    /// Lists changes applied without a full render (re-rendering one or two
    /// rows, or a selection that renders nothing), and full Lists renders.
    var listsSpliceCount = 0
    var listsFullRenderCount = 0
    /// Compare every Lists splice with a full render (`TORREY_LISTS_VERIFY_SPLICE=1`).
    let verifiesListsSplices = ProcessInfo.processInfo.environment["TORREY_LISTS_VERIFY_SPLICE"] == "1"
    /// Off renders every Lists change in full, as before splicing (for comparisons).
    var listsSplicesEnabled = true
    /// Tests only: on restores the whole-document paths that Text, Highlight
    /// and Render used before they were made linear (storage swaps by
    /// `setAttributedString`, edits found by diffing whole sources, layout of
    /// the whole document after each restyle), so oracles can compare them.
    var legacyFullPaths = false {
        didSet {
            textView?.legacyFullLayout = legacyFullPaths
            styler.defersAttributeFixing = !legacyFullPaths
        }
    }

    // MARK: Text and Highlight splices

    /// The tokens and splice facts the storage's Text or Highlight styling
    /// was made from (by a full pass, then window splices), while it
    /// describes the storage (`highlightPresentationIsCurrent`).
    var highlightPresentation: HighlightPresentation?
    /// What the presentation's styling depended on when it was made.
    var highlightPresentationKey: HighlightStylingKey?
    /// `storageEditRevision` right after the presentation last matched the
    /// storage: any later storage edit not made by a splice or a full pass
    /// (a composition, the debounced pass, an input rule's direct edit)
    /// changes the revision, and the next change takes a full pass.
    var highlightPresentationRevision = 0
    /// Off restyles every Text and Highlight change in full, as before
    /// splicing (for comparisons).
    var highlightSplicesEnabled = true
    /// Lets splices add or remove line breaks and blank lines
    /// (`HighlightPresentation.allowsLineStructureChanges`).
    var highlightLineStructureSplices = true
    /// Text and Highlight changes applied by a window splice, and those the
    /// presentation declined, by reason (tests and timings).
    var highlightSpliceCount = 0
    var highlightDeclines: [MarkdownSpliceDecline: Int] = [:]

    /// Text and Highlight documents at least this long (UTF-16 code units)
    /// never wait for a full pass after a declined change: the window around
    /// it is restyled on its own (`HighlightProvisionalState`), and a full
    /// pass made off the main actor once changes stop is installed where it
    /// differs. Shorter documents restyle in full, as before.
    var highlightProvisionalThreshold = 100_000
    /// How long a provisional Text or Highlight state waits for changes to stop before styling in full.
    var highlightStyleDebounce: Duration = .milliseconds(300)
    /// The large document's provisional state, while a declined change waits for its full pass.
    var highlightProvisional: HighlightProvisionalState?
    var highlightProvisionalKey: HighlightStylingKey?
    /// `storageEditRevision` right after the provisional state last matched the storage.
    var highlightProvisionalStorageRevision = 0
    /// Changes with every provisional change, so a full pass of an older state is never installed.
    var highlightStyleRevision = 0
    /// The scheduled or running full pass that replaces the provisional state.
    var highlightStyleTask: Task<Void, Never>?
    var highlightStyleTaskID = 0
    /// Provisional changes, full passes installed over them, and full passes
    /// dropped because the state changed while they ran (tests and timings).
    var highlightProvisionalCount = 0
    var highlightInstallCount = 0
    var highlightDroppedStyleCount = 0
    /// How long the main actor spent installing the last full pass, and how many code units it replaced.
    var lastHighlightInstallDuration: Duration = .zero
    var lastHighlightInstallLength = 0
    /// After a Text or Highlight splice of a document of at least
    /// `highlightProvisionalThreshold` code units that TextKit took longer
    /// than `elementCachePurgeTrigger` to process, the storage's text
    /// elements are purged (`purgeTextElementCache`) once changes stop for
    /// this long; nil never purges.
    var elementCachePurgeDelay: Duration? = .seconds(1)
    var elementCachePurgeTrigger: Duration = .milliseconds(20)
    var elementCachePurgeTask: Task<Void, Never>?
    /// Purges made when changes stopped (tests and timings).
    var elementCachePurgeCount = 0

    /// Lists documents at least this long (UTF-16 code units) never wait for
    /// a full render: they show a provisional state at once (see
    /// `MacListsPresentation.provisional`), and a full render made off the main
    /// actor replaces it. Shorter documents render in full as they change,
    /// at about 0.6 µs per code unit: ~60 ms at this length (release build, Apple silicon).
    var listsProvisionalThreshold = 100_000
    /// How long a provisional Lists state waits for changes to stop before rendering in full.
    var listsRenderDebounce: Duration = .milliseconds(300)
    /// The scheduled or running full render that replaces a provisional Lists state.
    var listsRenderTask: Task<Void, Never>?
    var listsRenderTaskID = 0
    /// Changes whenever the source does, so a full render of an older source is never shown.
    var listsSourceRevision = 0
    /// The pending render of plain rows that scrolled into view.
    var listsVisibleRowsTask: Task<Void, Never>?
    /// Provisional Lists states built whole, full renders installed over them,
    /// and full renders dropped because the source changed while they ran.
    var listsProvisionalCount = 0
    var listsInstallCount = 0
    var listsDroppedRenderCount = 0
    /// How long the main actor spent installing the last full render, and
    /// rendering the last plain rows that scrolled into view.
    var lastListsInstallDuration: Duration = .zero
    var lastListsVisibleRenderDuration: Duration = .zero
    /// Called on the main actor as a full Lists render starts off it (tests).
    var onListsFullRenderStart: (() -> Void)?
    var lastListsRenderedText = ""
    // MARK: Render splices

    /// Render mode's full render state (position map, task items,
    /// decorations, raw block, splice facts), built by every full render and
    /// kept equal to one by window splices while it describes the storage
    /// (`renderPresentationIsCurrent`). Nil outside Render and with splices off.
    var renderPresentation: RenderPresentation?
    /// What the presentation's rendering depended on besides the source and raw block.
    var renderPresentationKey: RenderStylingKey?
    /// `storageEditRevision` right after the presentation last matched the
    /// storage: any later storage edit not made by a splice or a full render
    /// (a composition, a photo drop gap, an outside edit) changes it, and the
    /// next change renders in full.
    var renderPresentationRevision = 0
    /// `listsSourceRevision` when `originalTextBeforeRender` last became the
    /// presentation's source.
    var renderPresentationSourceRevision = 0
    /// Off renders every Render change in full, as before splicing (for comparisons).
    var renderSplicesEnabled = true
    /// Lets Render splices add or remove line breaks and blank lines
    /// (`RenderPresentation.allowsLineStructureChanges`).
    var renderLineStructureSplices = true
    /// Render changes and raw-block moves applied by window splices, those the
    /// presentation declined, by reason, and full Render renders (tests and timings).
    var renderSpliceCount = 0
    var renderRawBlockSpliceCount = 0
    var renderDeclines: [RenderSpliceDecline: Int] = [:]
    var renderRawBlockDeclines: [RenderSpliceDecline: Int] = [:]
    /// Splices a full render disagreed with (`TORREY_RENDER_VERIFY_SPLICE=1`).
    var renderVerifyMismatchCount = 0
    /// How long the last Render splice's storage edits took (timings).
    var lastRenderSpliceStorageDuration: Duration = .zero
    /// Compare every Render splice with a full render (`TORREY_RENDER_VERIFY_SPLICE=1`).
    let verifiesRenderSplices = ProcessInfo.processInfo.environment["TORREY_RENDER_VERIFY_SPLICE"] == "1"

    /// The text Render or Lists last showed, which `textDidChange` compares
    /// the storage with to find an edit made outside our paths: a full
    /// render's text, plus the storage edits Render splices made since,
    /// applied when it is read (instead of copying the storage's text after
    /// every splice).
    var lastRenderedText: String {
        get {
            if !lastRenderedTextEdits.isEmpty { applyLastRenderedTextEdits() }
            return lastRenderedTextBase
        }
        set {
            lastRenderedTextBase = newValue
            lastRenderedTextEdits = []
        }
    }
    private var lastRenderedTextBase = ""
    private var lastRenderedTextEdits: [(range: NSRange, replacement: String)] = []

    /// Records a storage edit a Render splice made, for `lastRenderedText`.
    func recordRenderedTextEdit(_ range: NSRange, replacement: String) {
        lastRenderedTextEdits.append((range, replacement))
        // Bounded: one copy of the text per this many splices.
        if lastRenderedTextEdits.count >= 64 { applyLastRenderedTextEdits() }
    }

    private func applyLastRenderedTextEdits() {
        let text = NSMutableString(string: lastRenderedTextBase)
        for edit in lastRenderedTextEdits { text.replaceCharacters(in: edit.range, with: edit.replacement) }
        lastRenderedTextBase = String(text)
        lastRenderedTextEdits = []
    }

    var proseTail: RenderProseTail?

    /// Source range of the block currently open for editing in Render mode.
    var activeEditingBlockRange: NSRange?

    /// Active block that is currently shown as raw Markdown. This is nil when
    /// syntax is hidden, even though `activeEditingBlockRange` still tracks
    /// the cursor.
    var rawEditingBlockRange: NSRange?
    var inlineTyping = RenderInlineTyping()
    /// The styles chosen at a caret in Text and Highlight, and the `sourceRevision` that
    /// choosing them made. The same text at another revision was typed.
    var emptyStylePair = (pair: EmptyStylePair(), revision: 0)
    /// The heading block a Backspace at its visible start revealed
    /// (`revealHeadingMarker`): its source start, and the source it was last
    /// shown with. `reRender` alone decides whether it still shows raw (see
    /// `revealedBlock(touching:in:)`); the mode changing or the text being
    /// replaced ends it.
    var headingReveal: (blockStart: Int, source: String)?
    /// Whether the active block shows its syntax: always with
    /// `showSyntaxForActiveBlock`, or while a heading's marker is revealed.
    var showsActiveBlockSyntax: Bool { showSyntaxForActiveBlock || headingReveal != nil }
    var headingSourceStarts: [Int: Int] = [:]

    /// Hidden closing fences share a display position with the end of their code,
    /// and a grid table cell's hidden padding with the end of its content (a
    /// space just typed there is invisible until the next character). Retain a
    /// typed caret's source position until the user moves the selection;
    /// `inGridTable` marks the second kind, whose Backspace also uses it.
    var renderedCodeCaret: (source: Int, rendered: Int, inGridTable: Bool)?

    /// Where the editing block starts in rendered (cleaned) text.
    var editingBlockRenderedStart: Int = 0

    /// Cached tokens from the last highlight pass, used for click-to-toggle checkboxes.
    var currentHighlightTokens: [Token] = []

    /// Click gesture for toggling checkboxes by clicking in Highlight mode.
    var highlightCheckboxClick: NSClickGestureRecognizer?

    /// When true, `textDidChange` and `textViewDidChangeSelection` are no-ops.
    /// Set around programmatic edits in `shouldChangeTextIn` so the delegate
    /// doesn't fight with manual cursor placement and scroll preservation.
    var isBatchEditing = false

    /// Callback invoked when text changes (the source changed). The host must not set the
    /// editor's text synchronously from inside this callback.
    public var onTextChange: ((String) -> Void)?

    /// Callback invoked when the GFM table (if any) enclosing the cursor changes.
    /// Nil outside a table or while in Render mode (v1 scopes table ops to Text/Highlight).
    public var onTableContextChange: ((TableContext?) -> Void)?

    /// Callback invoked whenever the caret/selection changes, reporting its
    /// SOURCE-coordinate line/column (see `reportCaretPosition()`).
    public var onCaretPositionChange: ((CaretPosition) -> Void)?
    /// Called whenever the selection changes, with the selection in source UTF-16 coordinates.
    public var onSourceSelectionChange: ((NSRange) -> Void)?

    /// Last table context handed to `onTableContextChange`, to suppress redundant callbacks.
    var lastPublishedTableContext: TableContext?

    /// Callback invoked when the user scrolls, reporting normalized scroll fraction (0–1)
    public var onScrollChange: ((CGFloat) -> Void)?

    /// Guards against feedback loops during programmatic scroll sync
    private var isScrollSyncing = false

    private var isApplyingSettings = false
    private var appliedSettings: EditorSettings.Values?

    /// Apply the same preferences in every host without editing source or losing
    /// the source-coordinate selection when Flow changes the display mapping.
    public func applyEditorSettings(_ settings: EditorSettings) {
        applyEditorSettings(settings.values)
    }

    public func applyEditorSettings(_ values: EditorSettings.Values) {
        guard values != appliedSettings else { return }
        loadViewIfNeeded()
        guard !textView.hasMarkedText(), !textView.isChangingTextComposition else { return }
        let selection = sourceRange(fromRendered: textView.selectedRange())
        let edges = photoEdges(of: textView.selectedRange())
        if mode == .render { expansionSelection = selection }
        let wasBatchEditing = isBatchEditing
        isBatchEditing = true
        isApplyingSettings = true
        fontFamily = values.fontFamily
        monospaceFontFamily = values.monospaceFontFamily
        fontSize = CGFloat(values.fontSize)
        markdownTheme = values.markdownTheme
        let spacing = MarkdownSpacing(fontSize: fontSize, line: CGFloat(values.lineSpacing),
                                      paragraph: CGFloat(values.paragraphSpacing), header: CGFloat(values.headerSpacing))
        lineSpacing = spacing.line
        paragraphSpacing = spacing.paragraph
        collapseHeaderSpacingAfterBlankLine = values.collapseHeaderSpacingAfterBlankLine
        headerSpacing = spacing.header
        headerSizes = values.headerSizes
        highlightHeaderSizes = values.highlightHeaderSizes
        flowParagraphsInRender = values.flowParagraphsInRender
        spellCheckEnabled = values.spellCheckEnabled
        autoCorrectionEnabled = values.autoCorrectionEnabled
        showLineNumbers = values.showLineNumbers
        showStatusBar = values.showStatusBar
        view.appearance = values.theme == .system ? nil : NSAppearance(named: values.theme == .dark ? .darkAqua : .aqua)
        isApplyingSettings = false
        textView.performWithoutScrolling(mapping: viewportMapping()) {
            applyMode()
            if mode == .render {
                restoreRenderedSelection(selection, edges: edges) { renderedPosition(fromSource: $0) }
            } else {
                let start = mode.usesRenderedText ? renderedPosition(fromSource: selection.location) : selection.location
                let end = mode.usesRenderedText ? renderedPosition(fromSource: NSMaxRange(selection)) : NSMaxRange(selection)
                textView.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
            }
        }
        isBatchEditing = wasBatchEditing
        appliedSettings = values
        reportCaretPosition()
    }

    // MARK: - Settings

    /// Font size in points
    public var fontSize: CGFloat = 16 {
        didSet {
            guard fontSize != oldValue else { return }
            updateFontSize()
        }
    }

    /// Font family
    public var fontFamily: FontFamily = .sfMono {
        didSet {
            guard fontFamily != oldValue else { return }
            styler.fontFamily = fontFamily
            renderer.fontFamily = fontFamily
            applyMode()
        }
    }

    /// Monospace font family used for frontmatter
    public var monospaceFontFamily: FontFamily? = nil {
        didSet {
            if let family = monospaceFontFamily, !family.isMonospaced {
                monospaceFontFamily = .sfMono
                return
            }
            guard monospaceFontFamily != oldValue else { return }
            styler.monospaceFontFamily = monospaceFontFamily
            renderer.monospaceFontFamily = monospaceFontFamily
            applyMode()
        }
    }

    /// Markdown theme
    public var markdownTheme: MarkdownTheme = .torrey {
        didSet {
            guard markdownTheme != oldValue else { return }
            let s = markdownTheme.style
            styler.style = s
            renderer.style = s
            textView?.markdownStyle = s
            applyMode()
        }
    }

    private func updateFontSize() {
        styler.baseFontSize = fontSize
        renderer.baseFontSize = fontSize
        // textView is nil when settings arrive before viewDidLoad
        textView?.decorationBaseFontSize = fontSize
        applyMode()
    }

    /// An explicit host preference overrides the mode's default indentation.
    private var preferredTabWidth: Int?
    public var tabWidth: Int {
        get { preferredTabWidth ?? (mode == .render ? MarkdownEditing.renderIndentWidth : 4) }
        set { preferredTabWidth = newValue }
    }

    /// Line spacing in points
    public var paragraphSpacing: CGFloat = 2 {
        didSet {
            guard paragraphSpacing != oldValue else { return }
            styler.paragraphSpacing = paragraphSpacing
            renderer.paragraphSpacing = paragraphSpacing
            applyMode()
        }
    }

    public var lineSpacing: CGFloat = 4 {
        didSet {
            guard lineSpacing != oldValue else { return }
            styler.lineSpacing = lineSpacing
            styler.paragraphSpacing = paragraphSpacing
            renderer.lineSpacing = lineSpacing
            renderer.paragraphSpacing = paragraphSpacing
            applyMode()
        }
    }

    /// Suppress the extra heading gap when the preceding source line is blank.
    public var collapseHeaderSpacingAfterBlankLine = true {
        didSet {
            guard collapseHeaderSpacingAfterBlankLine != oldValue else { return }
            styler.collapseHeaderSpacingAfterBlankLine = collapseHeaderSpacingAfterBlankLine
            renderer.collapseHeaderSpacingAfterBlankLine = collapseHeaderSpacingAfterBlankLine
            applyMode()
        }
    }

    /// Extra visual spacing above headings, excluding the document's first paragraph.
    public var headerSpacing: CGFloat = 0 {
        didSet {
            guard headerSpacing != oldValue else { return }
            styler.headerSpacing = headerSpacing
            renderer.headerSpacing = headerSpacing
            applyMode()
        }
    }

    /// Whether Render mode uses larger font sizes for headings
    public var headerSizes: Bool = true {
        didSet {
            guard headerSizes != oldValue else { return }
            renderer.headerSizes = headerSizes
            if mode.usesRenderedText { applyMode() }
        }
    }

    /// Whether Highlight mode uses larger headings without changing source geometry.
    public var highlightHeaderSizes: Bool = false {
        didSet {
            guard highlightHeaderSizes != oldValue else { return }
            if mode == .highlight { applyMode() }
        }
    }

    /// Whether Render mode joins soft line breaks into flowing paragraphs
    public var flowParagraphsInRender: Bool = true {
        didSet {
            guard flowParagraphsInRender != oldValue else { return }
            renderer.flowParagraphs = flowParagraphsInRender
            if mode.usesRenderedText { applyMode() }
        }
    }

    /// Whether continuous spell checking (red underlines) is enabled
    public var spellCheckEnabled: Bool = true {
        didSet {
            guard spellCheckEnabled != oldValue else { return }
            textView?.isContinuousSpellCheckingEnabled = spellCheckEnabled
        }
    }

    /// Whether automatic spelling correction is enabled
    public var autoCorrectionEnabled: Bool = false {
        didSet {
            guard autoCorrectionEnabled != oldValue else { return }
            textView?.isAutomaticSpellingCorrectionEnabled = autoCorrectionEnabled
        }
    }

    /// Whether the line number gutter is visible
    public var showLineNumbers: Bool = false {
        didSet {
            guard showLineNumbers != oldValue else { return }
            textView?.showLineNumbers = showLineNumbers && mode != .lists
            updateTextContainerInset()
        }
    }

    /// Whether the active block reveals raw Markdown syntax in Render mode.
    public var showSyntaxForActiveBlock: Bool = true {
        didSet {
            guard showSyntaxForActiveBlock != oldValue else { return }
            inlineTyping = .init()
            updateRenderSyntaxVisibility()
        }
    }

    /// Whether the host's status row (word/character count, caret position)
    /// is visible. Drives `statusBarInsetHeight` — when this is false the
    /// scroll view's bottom content inset must go to zero, or the document
    /// is left with a dead band of blank space where the row used to be.
    public var showStatusBar: Bool = true {
        didSet {
            guard showStatusBar != oldValue else { return }
            // Settings can arrive before the view loads (e.g. during
            // makeNSViewController, before AppKit has forced loadView()).
            // `viewDidLayout()` calls `updateTranslucentChromeLayout()`
            // itself once the view does load, picking up this value then —
            // calling it early would force-load the view out of order.
            guard isViewLoaded else { return }
            updateTranslucentChromeLayout()
        }
    }

    /// Recompute textContainerInset based on current state (line numbers).
    func updateTextContainerInset() {
        guard let textView else { return }
        let lineNumberInset: CGFloat = showLineNumbers && mode != .lists ? MacEditorTextView.gutterWidth : 0
        let dragInset: CGFloat
        if #available(macOS 27, *), allowsParagraphReordering, mode != .lists { dragInset = 8 + ParagraphDragRow.horizontalMargin }
        else { dragInset = 0 }
        textView.textContainerInset = NSSize(width: 16 + lineNumberInset + dragInset,
                                            height: 12 + (mode == .lists ? textView.listRowPadding : 0))
    }

    /// The current text content
    public var text: String {
        get { originalTextBeforeRender ?? storageText }
        set {
            // Code units, not canonical equivalence: a host that rewrites `é` as `e` + U+0301
            // must see its bytes adopted, or the next edit would write the old ones back.
            guard !MarkdownEditing.sameText(text, newValue) else { return }
            inlineTyping = .init()
            headingReveal = nil
            footnoteNavigation = FootnoteNavigation()
            // A composition begun on the old text names nothing in the new one, and the new
            // text renders with the current link and image settings.
            compositionSnapshot = nil
            compositionStartRevisions = nil
            compositionSelection = nil
            compositionUserSelection = nil
            compositionSource = nil
            pendingLinkRefresh = false
            pendingImageRefresh = false
            noteSourceChange()
            textView?.cancelPhotoInteraction()
            textView?.setListSelection(IndexSet(integer: 0), primary: 0)
            photoSelection = nil
            photoDragSnapshot = nil
            // A full-content swap (a host swapping documents in place)
            // replaces `string` in place on the same NSTextView — unlike
            // opening a document in a fresh view controller, which starts
            // with an empty gutter pool. Clear stale
            // label views and force TextKit 2 to lay out the new content
            // before the next gutter reposition reads its geometry; see
            // MacEditorTextView.ensureLayoutForGutterRefresh().
            //
            // The whole update — clearing the pool, swapping the string,
            // laying out, repositioning the gutter, and painting — is
            // forced through synchronously and wrapped in one CATransaction
            // so it commits as a single atomic frame. Under very rapid
            // consecutive swaps (e.g. holding an arrow key in a host's
            // document list), leaving any part of this deferred let a second
            // swap's pool mutation land mid-way through the first swap's
            // still-pending layout/display pass, composited together as
            // overlapping glyphs from two different documents.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            discardEditorUndo()
            textView?.clearLineNumbers()
            // This swap is a different DOCUMENT, not an edit to whatever
            // Render mode currently has stashed — a stale
            // `originalTextBeforeRender` here belongs to the OLD document.
            // Left in place, `applyRenderMode()` below reads `source =
            // originalTextBeforeRender ?? textView.string` and — since the
            // stash always wins when non-nil — would re-render the OLD
            // document's source instead of `newValue`, silently discarding
            // the switch: the host's selection, window title and word count
            // update, but the editor stays stuck on the previous document. Clearing
            // it here forces the `?? textView.string` fallback, which is
            // correct because `textView.string` is set to `newValue` on the
            // very next line.
            originalTextBeforeRender = nil
            expansionSelection = nil
            textView?.string = newValue
            rememberStorageText(newValue)
            textView?.ensureLayoutForGutterRefresh()
            applyMode()
            textView?.layoutSubtreeIfNeeded()
            textView?.displayIfNeeded()
            notifyNativeTextChanged()
            CATransaction.commit()
            refreshFindAfterSourceChange()
        }
    }

    /// The text storage's characters as a String, kept while they are
    /// unchanged: repeated reads (SwiftUI's `controller.text != text`, undo
    /// checks) then return one String, and equal Strings that share storage
    /// compare in O(1). `characterRevision` changes with every character
    /// edit, whatever makes it (typing, composition, undo, input rules).
    var storageText: String {
        guard let textView else { return "" }
        // Our own edit is under way: the storage shows (or is about to) this.
        if !legacyFullPaths, let source = storageTextDuringEdit { return source }
        // Composing text changes the storage on every keystroke and publishes
        // nothing until it commits (natively): skip converting it each time.
        guard !legacyFullPaths, let storage = textView.textStorage, !textView.hasMarkedText(), !textView.isChangingTextComposition,
              !storage.editedMask.contains(.editedCharacters) else { return textView.string }
        let revision = textView.characterRevision
        if let cached = storageTextCache, cached.revision == revision { return cached.text }
        // Native, so the String handed on compares and hashes without NSString.
        let text = textView.string.contiguousUTF8()
        storageTextCache = (text, revision)
        return text
    }
    private var storageTextCache: (text: String, revision: Int)?
    /// While set, an edit of ours is under way that leaves the storage's
    /// characters equal to it (`editingStorage(toShow:_:)`).
    private var storageTextDuringEdit: String?

    /// Runs `body`, an edit of ours leaving the storage's characters equal to
    /// `source`, then records `source` as `storageText`. Reads of the text
    /// while it runs (the caret report of the selection fix that
    /// `NSTextStorage` posts while it processes the edit) return `source`
    /// instead of converting the whole storage (~35 ms at 2 MB).
    func editingStorage(toShow source: String, _ body: () -> Void) {
        let previous = storageTextDuringEdit
        storageTextDuringEdit = source
        body()
        storageTextDuringEdit = previous
        rememberStorageText(source)
    }

    /// Records `text`, which the storage's characters equal, as `storageText`,
    /// so the String passed to `onTextChange` is the one later reads return.
    /// Sources are native Strings (see `String.replacingUTF16Range`); a
    /// bridged one is converted once.
    func rememberStorageText(_ text: String) {
        guard !legacyFullPaths, let textView, let storage = textView.textStorage,
              !storage.editedMask.contains(.editedCharacters) else { return }
        storageTextCache = (text.contiguousUTF8(), textView.characterRevision)
    }

    // MARK: - Lifecycle

    public override func loadView() {
        let containerView = NSView()
        containerView.autoresizingMask = [.width, .height]

        let editorScrollView = MacEditorScrollView()
        editorScrollView.onFindBarVisibilityChange = { [weak self] visible in self?.findBarVisibilityChanged(visible) }
        scrollView = editorScrollView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autoresizingMask = [.width, .height]

        textView = MacListsTextView(usingTextLayoutManager: true)
        textView.markdownStyle = styler.style
        textView.legacyFullLayout = legacyFullPaths
        textView.setAccessibilityIdentifier("editorTextView")
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.onPerformFindPanelAction = { [weak self] sender in
            self?.handleFindPanelAction(sender) ?? false
        }
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = spellCheckEnabled
        textView.isAutomaticSpellingCorrectionEnabled = autoCorrectionEnabled
        textView.delegate = self
        textView.onParagraphReorderLayout = { [weak self] in
            self?.scheduleParagraphReorderRefresh()
            self?.footerDocument?.layoutFooter()
            if self?.onHoverLink != nil { self?.scheduleLinkHoverRefresh() }
            // A shown bar follows its text through a restyle or reflow.
            if self?.selectionFormatBar?.isHidden == false { self?.scheduleSelectionFormatBarUpdate() }
        }
        textView.onParagraphReorderHover = { [weak self] point in
            if #available(macOS 27, *), let host = self?.paragraphReorderHost as? ParagraphReorderHostingView {
                host.presentation.hovered = host.presentation.rows.first { $0.frame.contains(point) }?.sourceIndex
            }
        }
        textView.onLeaveWindow = { [weak self] in
            guard let self, !self.isMovingTextView else { return }
            self.discardEditorUndo()
        }
        textView.onMousePressChange = { [weak self] pressed in self?.selectionFormatBarMousePressChanged(pressed) }
        textView.onFirstResponderChange = { [weak self] in self?.scheduleSelectionFormatBarUpdate() }
        textView.allowsBulkTextChange = { [weak self] in
            guard let self else { return false }
            guard self.isEditable else { return false }
            guard !self.mode.usesRenderedText else {
                self.onEditRejected?("Replace All and text transformations require Text or Highlight mode. Your entry has not changed.")
                return false
            }
            return true
        }
        textView.checkboxAtPoint = { [weak self] point in
            self?.taskItem(atRenderPoint: point)?.originalRange
        }
        textView.checkboxCursorRects = { [weak self] in
            guard let self, self.mode == .render,
                  let layout = self.textView.textLayoutManager,
                  let content = layout.textContentManager,
                  let viewport = layout.textViewportLayoutController.viewportRange else { return [] }
            let visible = NSRange(location: content.offset(from: content.documentRange.location, to: viewport.location),
                                  length: content.offset(from: viewport.location, to: viewport.endLocation))
            return self.checkboxHitRegions(in: visible).map {
                $0.rect.insetBy(dx: -Self.checkboxClickPadding, dy: -Self.checkboxClickPadding)
            }
        }
        textView.onCheckboxClick = { [weak self] point in _ = self?.toggleRenderCheckbox(at: point) }
        textView.photoAtPoint = { [weak self] point in
            // A one-line photo takes ordinary clicks and drags (`compactPhotoAtPoint`), never a photo drag.
            guard let self, self.imagesEnabled, !self.compactsImages, self.mode == .render,
                  self.hasImagePreviewHandler || self.allowsPhotoReordering else { return nil }
            return self.renderedImages.first { image in
                self.textView.boundingRect(for: image.range)?.contains(point) == true
            }?.range
        }
        textView.compactPhotoAtPoint = { [weak self] point in
            guard let self, self.imagesEnabled, self.compactsImages, self.mode == .render,
                  !self.textView.hasMarkedText(), let storage = self.textView.textStorage else { return nil }
            // From the current render, and only where the text still holds that attachment.
            return self.renderedImages.first { image in
                NSMaxRange(image.range) <= storage.length
                    && (storage.string as NSString).character(at: image.range.location) == 0xFFFC
                    && storage.attribute(.attachment, at: image.range.location, effectiveRange: nil) is CompactImageAttachment
                    && self.textView.boundingRect(for: image.range)?.contains(point) == true
            }.map { (range: $0.range, reference: $0.reference.sourceRange) }
        }
        textView.compactPhotoEdge = { [weak self] reference, after in
            guard let self else { return 0 }
            // Drawn: its edge. Shown as Markdown (a raw block): the reference's own edge,
            // never inside it.
            if let image = self.renderedImages.first(where: { $0.reference.sourceRange == reference }) {
                return after ? NSMaxRange(image.range) : image.range.location
            }
            return self.renderedPosition(fromSource: after ? NSMaxRange(reference) : reference.location)
        }
        textView.onCompactPhotoDoubleClick = { [weak self] range in
            guard let self, self.compactsImages, self.mode == .render,
                  let image = self.renderedImages.first(where: { $0.range == range }) else { return }
            if let onImageReferencePreview = self.onImageReferencePreview {
                onImageReferencePreview(image.reference)
            } else {
                self.onImagePreview?(image.reference.destination)
            }
        }
        textView.photoContextMenuItem = { [weak self] in self?.photoDeleteMenuItem(at: $0) }
        updateLinkEditingHooks()
        updateLinkHoverTracking()
        textView.onPhotoPointerDown = { [weak self] in self?.beginPhotoInteraction($0) }
        textView.onPhotoClick = { [weak self] in self?.previewPhoto($0) }
        textView.onPhotoDrag = { [weak self] in self?.updatePhotoDrag(at: $0, commit: $1) }
        textView.onPhotoCancel = { [weak self] in self?.photoDragSnapshot = nil }
        textView.onPhotoVerticalMovement = { [weak self] in self?.finishPhotoVerticalMovement(backward: $0, previous: $1, extending: $2) }
        textView.onPhotoCommand = { [weak self] in
            guard let self else { return false }
            if self.deleteEmptyCodeBlock($0) || self.revealHeadingMarker($0) { return true }
            if self.handlePhotoCommand($0) {
                if self.textView.selectedRange().length == 0 {
                    self.clampCollapsedCaretOutOfRenderedListPrefix()
                }
                return true
            }
            return self.handleRenderedListCommand($0)
        }
        textView.onClampCollapsedCaret = { [weak self] in
            self?.clampCollapsedCaretOutOfRenderedListPrefix()
        }
        textView.onFileDropTarget = { [weak self] in self?.updateFileDrop(at: $0, commit: $1) ?? false }
        textView.onFileDropEnded = { [weak self] in self?.endFileDrop() }
        textView.imagesEnabled = imagesEnabled
        textView.onFileDrop = { [weak self] board in
            guard let self, self.imagesEnabled else { return false }
            defer { self.endFileDrop() }
            return self.onFileDrop?(board) ?? false
        }
        textView.onBeginTextComposition = { [weak self] replaced in
            guard let self, self.mode != .lists, self.compositionSnapshot == nil else { return }
            self.caretFollowGeneration &+= 1
            self.compositionSnapshot = (self.text, self.textView.string.contiguousUTF8())
            self.compositionSelection = replaced
            self.compositionUserSelection = self.textView.selectedRange()
            self.compositionSource = self.mode.usesRenderedText
                ? (self.wholeNoteSourceRange(replaced) ?? self.sourceRange(fromRendered: replaced), self.sourceRevision)
                : (replaced, self.sourceRevision)
            self.compositionStartRevisions = (self.textView.storageEditRevision, self.textView.compositionEditRevision)
        }
        textView.onCommitTextComposition = { [weak self] in self?.commitTextComposition() }
        tagClick.delegate = self
        textView.addGestureRecognizer(tagClick)
        textView.onWrappedTableClick = { [weak self] layout, cell in self?.placeCaret(inWrappedTable: layout, cell: cell) }
        textView.sourceForSelection = { [weak self] range in
            guard let self, let selection = self.clipboardSourceRange(range) else { return nil }
            return (self.text as NSString).substring(with: selection)
        }
        textView.pasteListItem = { [weak self] pasted in
            guard let self, isEditable, !textView.hasMarkedText(), textView.selectedRanges.count == 1,
                  let change = InputRules.listPasteEdit(pasted, in: text, selection: sourceRange(fromRendered: textView.selectedRange()),
                                                       recognizesFrontmatter: recognizesFrontmatter) else { return false }
            let caret = NSRange(location: change.range.location + change.replacement.utf16.count, length: 0)
            _ = applyFormattingChange(change, selection: caret, name: "Paste")
            return true
        }
        textView.replaceMarkdownSelection = { [weak self] markdown in
            self?.replaceMarkdownSelection(with: markdown) ?? false
        }
        configureListsInteraction()

        // Typography
        textView.font = monoFont(ofSize: fontSize, family: fontFamily)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .labelColor
        updateLinkTextAttributes()

        // Text container insets (breathing room)
        textView.textContainerInset = NSSize(width: 16, height: 12)
        textView.textContainer?.lineFragmentPadding = 0

        // Line wrap (always on) with live reflow: the text view's width must
        // follow the scroll view's content area (autoresizingMask), the
        // container tracks the text view, and the view grows vertically only.
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scrollView.hasHorizontalScroller = false

        scrollView.documentView = textView
        containerView.addSubview(scrollView)
        scrollView.frame = containerView.bounds

        // Content insets are computed and applied ourselves in
        // updateTranslucentChromeLayout() (top from the window's real
        // chrome height via safeAreaInsets, bottom from the SwiftUI status
        // row's approximate height, which AppKit has no visibility into).
        // Leaving automatic adjustment on risks it overwriting our bottom
        // inset on a later layout pass.
        scrollView.automaticallyAdjustsContentInsets = false

        // Added AFTER scrollView so it draws on top, matching
        // MacEditorTextView's own "later subview wins z-order" pattern for
        // the copy-button decoration. See ChromeBackdropView's doc comment
        // for why this is safe for click/scroll passthrough.
        chromeBackdrop = ChromeBackdropView()
        chromeBackdrop.material = .headerView
        chromeBackdrop.blendingMode = .withinWindow
        chromeBackdrop.state = .active
        containerView.addSubview(chromeBackdrop)

        self.view = containerView
    }

    public override func viewDidLayout() {
        if imagesEnabled, mode == .render, hasImageAuthorization, isViewLoaded,
           compactsImages ? compactWidthChangeMatters
            : abs(max(80, scrollView.contentSize.width - 2 * textView.textContainerInset.width) - imageLayoutWidth) > 1 {
            refreshImages()
        } else if mode == .render, isViewLoaded,
                  textView.tableLayouts.contains(where: { $0.changesLayout(atAvailableWidth: availableTableWidth) }) {
            // Only a width that switches some table between grid, wrapped and
            // fallback display, or relays out a wrapped table, needs a new
            // render; any other resize just reflows.
            refreshTablesForWidthChange()
        }
        super.viewDidLayout()
        scrollView.frame = view.bounds
        // Keep the blank area below short documents inside the drag destination.
        let height = scrollView.contentSize.height
        if textView.minSize.height != height { textView.minSize.height = height }
        if textView.frame.height < height { textView.setFrameSize(NSSize(width: textView.frame.width, height: height)) }
        footerDocument?.layoutFooter()
        updateTranslucentChromeLayout()
        if selectionFormatBar?.isHidden == false { scheduleSelectionFormatBarUpdate() }
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        updateTranslucentChromeLayout()
        fulfillEditorFocusRequestIfPossible()
        applyPendingViewStateIfPossible()
    }

    /// Captures source positions so Render mode can recreate its editing block.
    public func captureViewState() -> EditorViewState? {
        if let pendingViewState { return pendingViewState }
        guard isViewLoaded, let textView, let scrollView else { return nil }
        let selection = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        var state = EditorViewState(mode: mode, selectionLocation: selection.location,
                               selectionLength: selection.length,
                               scrollOffset: scrollView.contentView.bounds.minY + scrollView.contentInsets.top,
                               showSyntaxForActiveBlock: showSyntaxForActiveBlock)
        // TextKit estimates heights outside its viewport. Anchor to visible text
        // so a fresh layout (or a changed display width) keeps the same passage.
        if mode == .lists {
            let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
            let row = max(0, textView.listsTable.row(at: NSPoint(x: 20, y: top)))
            let document = listDocument(for: text)
            if document.rows.indices.contains(row) {
                state.viewportSourceLocation = document.rows[row].contentRange.location
                state.viewportLineOffset = top - textView.listsTable.rect(ofRow: row).minY
            }
            return state
        }
        if state.scrollOffset > 0, let layout = textView.textLayoutManager,
           let content = layout.textContentManager {
            let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
            layout.enumerateTextLayoutFragments(from: layout.textViewportLayoutController.viewportRange?.location, options: []) { fragment in
                let rect = fragment.layoutFragmentFrame.offsetBy(dx: self.textView.textContainerOrigin.x, dy: self.textView.textContainerOrigin.y)
                guard rect.maxY > top else { return true }
                let index = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
                state.viewportSourceLocation = mode.usesRenderedText
                    ? sourceRange(fromRendered: NSRange(location: index, length: 0)).location : index
                state.viewportLineOffset = top - rect.minY
                return false
            }
        }
        return state
    }

    private func viewportFragmentRect(at index: Int) -> CGRect? {
        if mode == .lists {
            let row = textView.listRows.lastIndex(atOrBefore: index) { $0.range.location } ?? 0
            return textView.listsTable.rect(ofRow: row)
        }
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: index),
              let fragment = layout.textLayoutFragment(for: location) else { return nil }
        return fragment.layoutFragmentFrame.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }

    public func restoreViewState(_ state: EditorViewState) {
        pendingNewDocumentListsCaret = nil
        pendingViewState = state
        applyPendingViewStateIfPossible()
    }

    /// Focuses a newly created document with the caret at `sourceLocation`
    /// (source coordinates) in `mode`. Fulfilled like `restoreViewState(_:)`:
    /// deferred until the view has a window, so it may be called while the
    /// host is still installing this controller. In Lists mode it also
    /// begins editing the caret's row, as `beginEditingListRow(_:)` does,
    /// so typing goes straight into it. That happens once this request has
    /// been applied and the editor shows Lists, whichever comes last, and
    /// again on any later return to Lists until the source is first edited.
    /// So a host that applies the mode before or after this request, or
    /// passes through another mode while settling, gets the same result, and
    /// a later `setMode(.lists)` while in Lists is a no-op that leaves the
    /// row editing. Other modes behave exactly as `restoreViewState(_:)`
    /// with this caret.
    public func focusNewDocument(caretAt sourceLocation: Int, mode: EditorMode) {
        pendingViewState = EditorViewState(mode: mode, selectionLocation: sourceLocation, selectionLength: 0,
                                           scrollOffset: 0, showSyntaxForActiveBlock: showSyntaxForActiveBlock)
        // Only for a Lists request: a document asked for in another mode keeps
        // that mode's behaviour exactly, even if the user switches to Lists.
        pendingNewDocumentListsCaret = mode == .lists ? (sourceLocation, nil) : nil
        applyPendingViewStateIfPossible()
    }

    private func applyPendingViewStateIfPossible() {
        guard pendingViewState != nil, isViewLoaded, view.window != nil else { return }
        restoreViewStateTask?.cancel()
        restoreViewStateTask = Task { @MainActor [weak self] in
            // Let SwiftUI finish applying mode, typography, and window geometry.
            await Task.yield()
            guard !Task.isCancelled, let self, let state = self.pendingViewState,
                  let window = self.view.window else { return }
            self.pendingViewState = nil
            // The new document's source is in place now; its first edit retires the request.
            if let caret = self.pendingNewDocumentListsCaret, caret.revision == nil {
                self.pendingNewDocumentListsCaret = (caret.location, self.sourceRevision)
            }
            self.isApplyingViewState = true
            self.shouldFocusEditorWhenVisible = false
            self.showSyntaxForActiveBlock = state.showSyntaxForActiveBlock
            self.setMode(state.mode)
            let source = self.text
            let selection = state.selection(inUTF16Count: (source as NSString).length)
            self.isBatchEditing = true
            self.textView.performWithoutScrolling {
                if self.mode.usesRenderedText {
                    self.activeEditingBlockRange = currentEditingBlock(in: source, at: selection.location)
                    self.expansionSelection = selection
                    // A large document's Lists state already shows `source`; it only moves the raw row.
                    if self.mode == .lists, self.listsRendersProvisionally(source) {
                        if !self.spliceListsRawRow() { self.renderLists(source: source, selection: selection.location) }
                    } else {
                        self.reRender(source: source)
                    }
                    let start = self.renderedPosition(fromSource: selection.location)
                    let end = self.renderedPosition(fromSource: NSMaxRange(selection))
                    self.textView.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
                } else {
                    self.textView.setSelectedRange(selection)
                }
            }
            self.isBatchEditing = false
            window.makeFirstResponder(self.activeEditorResponder)
            self.view.layoutSubtreeIfNeeded()
            self.updateTranslucentChromeLayout()
            self.textView.ensureLayoutForGutterRefresh()
            let insets = self.scrollView.contentInsets
            var proposedOffset = state.scrollOffset
            if let sourceLocation = state.viewportSourceLocation,
               let lineOffset = state.viewportLineOffset, lineOffset.isFinite {
                let location = min(max(0, sourceLocation), (source as NSString).length)
                let index = self.mode.usesRenderedText ? self.renderedPosition(fromSource: location) : location
                self.textView.scrollRangeToVisible(NSRange(location: index, length: 0))
                self.view.layoutSubtreeIfNeeded()
                if let rect = self.viewportFragmentRect(at: index) {
                    proposedOffset = rect.minY + lineOffset
                }
            }
            let maximum = max(0, self.documentHeight - self.scrollView.contentView.bounds.height + insets.top + insets.bottom)
            let offset = proposedOffset.isFinite ? min(max(0, proposedOffset), maximum) : 0
            self.scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset - insets.top))
            self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
            self.reportCaretPosition()
            self.isApplyingViewState = false
            self.beginPendingNewDocumentListsEditing()
        }
    }

    /// Transfers keyboard focus from host UI to the editor.
    /// Safe to call before the view is onscreen; viewDidAppear completes it.
    public func requestEditorFocus() {
        shouldFocusEditorWhenVisible = true
        fulfillEditorFocusRequestIfPossible()
    }

    private func fulfillEditorFocusRequestIfPossible() {
        guard shouldFocusEditorWhenVisible,
              isViewLoaded,
              let window = view.window else { return }
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        window.makeFirstResponder(activeEditorResponder)
        // The document begins above zero in the clip view when its content
        // extends beneath the toolbar. Place both the first line and caret
        // below that toolbar after focus and the initial layout have settled.
        view.layoutSubtreeIfNeeded()
        updateTranslucentChromeLayout()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        shouldFocusEditorWhenVisible = false
    }

    /// Reserves scroll-view content insets for the window's transparent
    /// titlebar/toolbar (top) and the host's status row (bottom), so text
    /// rests below both chrome strips at scroll-top but can still scroll up
    /// underneath them — and repositions the vibrant backdrop that makes
    /// the (now-transparent) titlebar/toolbar actually show that scrolled
    /// text through a real blur rather than the bare window background.
    ///
    /// SwiftUI can clear the represented view's safe-area insets when the
    /// editor ignores that safe area. Measure its actual overlap with the
    /// window's content layout rect as well, including during initial layout.
    private func updateTranslucentChromeLayout() {
        let toolbarOverlap = view.window.map { window in
            max(0, view.convert(view.bounds, to: nil).maxY - window.contentLayoutRect.maxY)
        } ?? 0
        let topInset = (scrollView as? MacEditorScrollView)?.scrollsWithParent == true ? 0 : max(view.safeAreaInsets.top, toolbarOverlap)
        let oldInsets = scrollView.contentInsets
        if oldInsets.top != topInset || oldInsets.bottom != statusBarInsetHeight {
            var origin = scrollView.contentView.bounds.origin
            origin.y += oldInsets.top - topInset
            scrollView.contentInsets = NSEdgeInsets(
                top: topInset, left: 0, bottom: statusBarInsetHeight, right: 0
            )
            // Keep the same text below the toolbar as its height settles;
            // a document at the top stays at the newly inset top.
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        chromeBackdrop.frame = NSRect(
            x: 0,
            y: max(0, view.bounds.height - topInset),
            width: view.bounds.width,
            height: topInset
        )
        // No window chrome overlap yet (e.g. view not attached, or a
        // fullScreen/state transition momentarily reporting 0) — hide
        // rather than show a zero-height sliver.
        chromeBackdrop.isHidden = topInset <= 0
    }

    /// Approximates the rendered height of the host's status row
    /// (`.caption` text + 4pt vertical padding on each edge). Unlike the
    /// titlebar/toolbar, that row is SwiftUI overlay content, not window
    /// chrome, so AppKit's `safeAreaInsets` has no visibility into it —
    /// this has to be approximated independently. Deliberately generous
    /// (padding + a safety margin): an inset that's slightly too large just
    /// leaves a little more blank space above the row at scroll-top; one
    /// that's too small would let scrolled text show through *and*
    /// overlap the status text, which would actually hurt legibility.
    private var statusBarInsetHeight: CGFloat {
        // Hidden status bar reclaims its space entirely — no reserved inset,
        // or the document would be left with a dead band of blank space
        // where the row used to be.
        guard showStatusBar else { return 0 }
        let font = NSFont.preferredFont(forTextStyle: .caption1, options: [:])
        let textHeight = ceil(font.ascender - font.descender + font.leading)
        return textHeight + 8 /* .padding(.vertical, 4) × 2 */ + 6 /* safety margin */
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        // Sync settings to styler and renderer before first layout
        styler.baseFontSize = fontSize
        styler.fontFamily = fontFamily
        styler.monospaceFontFamily = monospaceFontFamily
        styler.lineSpacing = lineSpacing
        styler.paragraphSpacing = paragraphSpacing
        renderer.baseFontSize = fontSize
        renderer.fontFamily = fontFamily
        renderer.monospaceFontFamily = monospaceFontFamily
        renderer.lineSpacing = lineSpacing
        renderer.paragraphSpacing = paragraphSpacing
        renderer.headerSizes = headerSizes
        renderer.flowParagraphs = flowParagraphsInRender
        textView.decorationBaseFontSize = fontSize
        applyMode()

        // Observe scroll changes for viewport-scoped re-highlighting
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewDidScroll(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.contentView.postsBoundsChangedNotifications = true

        // The selection format bar shows only in the key window.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(selectionFormatBarWindowKeyDidChange(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(selectionFormatBarLiveScrollDidEnd(_:)),
            name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    @objc private func scrollViewDidScroll(_ notification: Notification) {
        // A shown bar follows its text now; the queued update also brings back a bar whose
        // selection scrolls into view, once TextKit has laid out the new viewport.
        if selectionFormatBar?.isHidden == false { updateSelectionFormatBar() }
        scheduleSelectionFormatBarUpdate()
        if mode == .lists { scheduleVisibleListsRows() }
        if DebugSettings.shared.scrollLogging {
            let origin = scrollView.contentView.bounds.origin
            DebugSettings.shared.log("scrollViewDidScroll scrollY=\(origin.y)")
        }

        // Report scroll fraction for sync (unless we're the ones driving the scroll)
        if !isScrollSyncing {
            let maxOffset = max(1, documentHeight - scrollView.documentVisibleRect.height)
            let fraction = scrollView.contentView.bounds.origin.y / maxOffset
            onScrollChange?(min(max(fraction, 0), 1))
        }

        guard DebugSettings.shared.scrollReHighlight else { return }
        guard mode == .highlight, let visible = visibleCharacterRange() else { return }

        // Skip re-highlighting while scroll suppression is active or a debounced
        // highlight is already pending — avoids duplicate highlight passes and
        // the feedback loop: highlight → deferred scroll → re-highlight → scroll
        guard !textView.suppressScrollToVisible,
              highlightTask == nil else { return }

        // If the visible range has drifted outside the last-styled buffer, re-highlight
        if let styled = lastStyledRange {
            let intersection = NSIntersectionRange(visible, styled)
            if intersection.length < visible.length {
                if DebugSettings.shared.scrollLogging {
                    DebugSettings.shared.log("scrollViewDidScroll → re-highlighting (visible outside styled buffer)")
                }
                performHighlighting()
            }
        }
    }

    /// Programmatically scroll to a normalized fraction (0–1) of the document.
    public func scrollToFraction(_ fraction: CGFloat) {
        isScrollSyncing = true
        let maxOffset = max(0, documentHeight - scrollView.documentVisibleRect.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: fraction * maxOffset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isScrollSyncing = false
    }

    // MARK: - Mode Management

    private var restoreGrammarChecking = false

    public func setMode(_ newMode: EditorMode) {
        guard mode != newMode else { return }
        inlineTyping = .init()
        headingReveal = nil
        let previousMode = mode
        closeLinkEditor()
        reportingCaretOnce { switchMode(from: previousMode, to: newMode) }
        if onHoverLink != nil { scheduleLinkHoverRefresh() }
        notifyNativeTextChanged()
        refreshFindAfterModeOrPresentationChange()
        if (previousMode == .lists || newMode == .lists), findBarView?.containsFirstResponder != true {
            view.window?.makeFirstResponder(activeEditorResponder)
        }
        // After the responder change above, which would otherwise take focus
        // back from the row's inline editor.
        beginPendingNewDocumentListsEditing()
        scheduleSelectionFormatBarUpdate()
    }

    private func switchMode(from previousMode: EditorMode, to newMode: EditorMode) {
        caretFollowGeneration &+= 1
        textView.cancelPhotoInteraction()
        textView.setListSelection(IndexSet(integer: textView.selectedListRow), primary: textView.selectedListRow)
        photoSelection = nil
        if textView.hasMarkedText() { textView.unmarkText() }

        let savedCursor = sourceRange(fromRendered: textView.selectedRange())
        let followCaret = previousMode != .lists && newMode != .lists && textView.hasVisibleInsertionPoint

        if newMode.usesRenderedText {
            cursorPositionBeforeRender = savedCursor
            // The caret is restored collapsed at its start below.
            expansionSelection = NSRange(location: savedCursor.location, length: 0)
        }

        // A large document keeps the text at the top of the viewport across
        // the switch (see `performWithoutScrolling`); Lists shows another view.
        if previousMode != .lists, newMode != .lists, textView.anchorsViewport {
            textView.performWithoutScrolling(mapping: viewportMapping()) { showMode(newMode, leaving: previousMode) }
        } else {
            showMode(newMode, leaving: previousMode)
        }

        // Restore cursor position
        if mode.usesRenderedText {
            // Translate source cursor position to rendered coordinates
            if let map = currentPositionMap {
                let renderedLoc = map.renderedPosition(fromSource: savedCursor.location)
                let textLength = (textView.string as NSString).length
                setMappedCaret(NSRange(location: min(renderedLoc, textLength), length: 0), source: savedCursor.location)
            }
        } else {
            let cursorToRestore: NSRange
            if previousMode.usesRenderedText {
                cursorToRestore = savedCursor
                cursorPositionBeforeRender = nil
            } else {
                cursorToRestore = savedCursor
            }

            let textLength = (textView.string as NSString).length
            let loc = min(cursorToRestore.location, textLength)
            let len = min(cursorToRestore.length, textLength - loc)
            textView.setSelectedRange(NSRange(location: loc, length: len))
        }
        // Rewrapping between the anchored top line and the insertion can
        // move an active caret out of view. Leave a reader's scroll alone.
        if followCaret && !textView.hasVisibleInsertionPoint {
            scrollCaretIntoViewAfterEdit(followImmediately: true)
        }
    }

    /// Leaves `previousMode` (restoring the source after Render or Lists) and
    /// shows the text in `newMode`.
    private func showMode(_ newMode: EditorMode, leaving previousMode: EditorMode) {
        // If leaving Render mode, restore original text and clean up
        if previousMode.usesRenderedText, let originalText = originalTextBeforeRender {
            originalTextBeforeRender = nil
            renderPresentation = nil
            renderTaskItems = []
            currentPositionMap = nil
            cancelListsRendering()
            listsPresentation = nil
            listsRowStyle = nil
            // Replace text content via textStorage to preserve undo stack
            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            if legacyFullPaths {
                textView.textStorage?.replaceCharacters(in: fullRange, with: originalText)
            } else if let storage = textView.textStorage {
                // Deleting the rendered runs, then inserting the source, keeps
                // the swap linear. `applyMode` restyles every character next.
                storage.beginEditing()
                MacListsRenderer.replace(fullRange, of: storage, with: NSAttributedString(string: originalText))
                storage.endEditing()
                rememberStorageText(originalText)
            }
        }

        // Grammar checking can draw proofreading animations even on the
        // hidden display. The inline field keeps its own spelling checks.
        if newMode == .lists {
            restoreGrammarChecking = textView.isGrammarCheckingEnabled
            textView.isGrammarCheckingEnabled = false
        } else if restoreGrammarChecking {
            textView.isGrammarCheckingEnabled = true
            restoreGrammarChecking = false
        }
        mode = newMode
        textView.listsEditing = false
        textView.listsEnabled = newMode == .lists
        installDocumentView()
        updateTextContainerInset()
        applyMode()
    }

    /// Maps the text shown now to the text shown after a change, through
    /// source coordinates: `toSource` reads the presentation before the
    /// change, `fromSource` the one after it.
    func viewportMapping() -> MacEditorTextView.ViewportMapping {
        MacEditorTextView.ViewportMapping(
            toSource: { [unowned self] in mode.usesRenderedText ? sourcePosition(fromRendered: $0) : $0 },
            fromSource: { [unowned self] in mode.usesRenderedText ? renderedPosition(fromSource: $0) : $0 })
    }

    /// Text-storage mutations bypass NSTextView's change notification. Notify
    /// AppKit listeners (paragraph reorder layout, accessibility) without re-entering edits.
    func notifyNativeTextChanged() {
        scheduleParagraphReorderRefresh()
        let wasBatchEditing = isBatchEditing
        isBatchEditing = true
        textView?.didChangeText()
        isBatchEditing = wasBatchEditing
    }

    func applyMode() {
        if mode != .render { renderPresentation = nil }
        trailingTagInput?.removeFromSuperview()
        guard textView != nil, !isApplyingSettings else { return }
        textView.setAccessibilityCustomActions(recognizesFootnotes && mode == .render ? [
            NSAccessibilityCustomAction(name: "Go to Footnote or Reference") { [weak self] in
                guard let self else { return false }
                return self.navigateFootnote(at: self.sourceRange(fromRendered: self.textView.selectedRange()).location, acceptsTrailingCaret: true)
            },
            NSAccessibilityCustomAction(name: "Return from Footnote") { [weak self] in
                guard let self else { return false }; self.returnFromFootnote(); return true
            }
        ] : [])


        reportingCaretOnce {
            textView.cancelCheckboxInteraction()
            removeHighlightCheckboxClick()
            textView.clearDecorations()
            // A full pass (or another mode) supersedes any Text or Highlight
            // state; Text and Highlight build a new one from their pass.
            cancelDebouncedHighlight()
            cancelHighlightStyling()
            elementCachePurgeTask?.cancel()
            elementCachePurgeTask = nil
            highlightProvisional = nil
            highlightPresentation = nil
            if !mode.usesRenderedText {
                activeEditingBlockRange = nil
                rawEditingBlockRange = nil
            }
            switch mode {
            case .text:
                applyTextMode()
            case .highlight:
                applyHighlightMode()
            case .render, .lists:
                applyRenderMode()
            }
        }
    }

    /// Moves the text view in place for the mode, keeping the editor's Undo: it may leave a
    /// host's container (a header) or go into the view for Lists, within this window.
    private func installDocumentView() {
        movingTextView { installDocumentViewNow() }
    }

    private func installDocumentViewNow() {
        if mode == .lists {
            let table = textView.listsTable
            scrollView.documentView = table
            // The source bridge stays in the responder hierarchy for its undo
            // manager. Only the native table is visible or accessible.
            view.addSubview(textView, positioned: .below, relativeTo: scrollView)
            textView.isHidden = true
            textView.setAccessibilityElement(false)
            table.frame.size.width = scrollView.contentSize.width
            table.autoresizingMask = [.width]
            table.refreshRows()
        } else if scrollView.documentView !== (footerDocument as NSView? ?? textView) {
            textView.isHidden = false
            textView.setAccessibilityElement(true)
            if let footerDocument {
                footerDocument.addSubview(textView, positioned: .below, relativeTo: footerDocument.footer.view)
                scrollView.documentView = footerDocument
            } else {
                scrollView.documentView = textView
            }
            textView.frame.size.width = scrollView.contentSize.width
            footerDocument?.layoutFooter()
        }
    }

    /// Reports the caret's current SOURCE-coordinate line/column (and
    /// selected Character count, if any) to `onCaretPositionChange`.
    ///
    /// In Render mode the text view displays *stripped* Markdown, so a
    /// rendered position doesn't correspond to the user's actual file —
    /// `sourceRange(fromRendered:)` (the same helper that drives editing)
    /// maps it back through the PositionMap / active raw block first. In
    /// Text and Highlight modes that mapping is the identity (the text view
    /// already shows the source), so this stays correct there too.
    ///
    /// Inside `reportingCaretOnce(_:)` it waits for the batch to finish.
    func reportCaretPosition() {
        guard let textView, caretReportDeferrals == 0 else { return }
        let sourceSelection = sourceRange(fromRendered: textView.selectedRange())
        onSourceSelectionChange?(sourceSelection)
        if mode == .lists {
            textView.selectedListRow = listDocument(for: text).row(atSourceLocation: sourceSelection.location) ?? 0
            textView.syncListInlineEditor()
        }
        let source = text
        if mode == .render, let tail = proseTail, sourceSelection.location >= tail.sourceStart {
            onCaretPositionChange?(tail.caretPosition(at: sourceSelection))
        } else if mode == .lists, let lineStarts = listsPresentation.flatMap({ ($0.source as NSString) === (source as NSString) ? $0.lineStarts : nil }) {
            onCaretPositionChange?(CaretPositionCalculator.position(
                in: source, location: sourceSelection.location, length: sourceSelection.length, lineStarts: lineStarts))
        } else {
            onCaretPositionChange?(CaretPositionCalculator.lineScanningPosition(
                in: source, location: sourceSelection.location, length: sourceSelection.length
            ))
        }
        refreshFindAfterSelectionChange()
    }

    /// Nesting depth of `reportingCaretOnce(_:)`.
    var caretReportDeferrals = 0

    /// Runs a batch whose intermediate selection changes (re-render storage
    /// swaps, programmatic `setSelectedRange`) would each report the caret,
    /// then reports the final position once. Every report reads only the
    /// current selection, source, and rows, so the last one is unchanged.
    func reportingCaretOnce(_ body: () -> Void) {
        caretReportDeferrals += 1
        body()
        caretReportDeferrals -= 1
        reportCaretPosition()
    }

    private func applyTextMode() {
        textView.isEditable = isEditable

        let baseAttrs = textBaseAttributes()
        let paragraphStyle = baseAttrs[.paragraphStyle] as! NSParagraphStyle

        let textStorage = textView.textStorage!
        let fullRange = NSRange(location: 0, length: textStorage.length)
        var presentation: HighlightPresentation?
        if fullRange.length > 0 {
            // Reconcile the Text presentation without invalidating unchanged
            // paragraphs. Resetting every attribute discards TextKit's viewport
            // anchor on each keystroke, shifting an already-visible caret as
            // preceding fragment heights are re-estimated.
            let styled = NSTextStorage(string: storageText, attributes: baseAttrs)
            let tokens = tokenizeForFullPass(storageText, keeping: &presentation)
            styler.applyLayout(tokens, to: styled, baseParagraphStyle: paragraphStyle)
            var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
            styled.enumerateAttributes(in: fullRange) { desired, desiredRange, _ in
                textStorage.enumerateAttributes(in: desiredRange) { existing, range, _ in
                    if !NSDictionary(dictionary: existing).isEqual(NSDictionary(dictionary: desired)) {
                        updates.append((range, desired))
                    }
                }
            }
            textStorage.beginEditing()
            for (range, attributes) in updates {
                textStorage.setAttributes(attributes, range: range)
            }
            textStorage.endEditing()
        } else {
            _ = tokenizeForFullPass("", keeping: &presentation)
        }

        // Ensure newly-typed text (including newlines) inherits the correct paragraph style
        isUsingTrailingCodeTypingAttributes = false
        textView.typingAttributes = baseAttrs
        adoptHighlightPresentation(presentation)
    }

    /// Keeps TextKit 2's extra line fragment (empty trailing EOF line) sized to
    /// the code font when a fenced code block owns it, matching populated code lines.
    /// Call before editing `textStorage` when possible so TextKit 2 builds the extra
    /// line fragment cleanly with base paragraph spacing (no `paragraphSpacingBefore`).
    func syncTrailingCodeBlockTypingAttributes(panels: [CodeBlockPanel]? = nil, length: Int? = nil, invalidateTrailingLayout: Bool = false) {
        guard isViewLoaded, mode == .render || mode == .highlight, let storage = textView.textStorage else { return }
        let activePanels = panels ?? textView.codeBlockPanels
        let textLength = length ?? storage.length
        let endsInEmptyCodeLine = activePanels.contains { $0.endsWithEmptyLine && NSMaxRange($0.range) == textLength }
        guard endsInEmptyCodeLine || isUsingTrailingCodeTypingAttributes else { return }

        let desiredFont = endsInEmptyCodeLine
            ? styler.codeFont
            : monoFont(ofSize: fontSize, family: fontFamily)
        let desiredParagraphStyle = NSMutableParagraphStyle()
        desiredParagraphStyle.lineSpacing = lineSpacing
        desiredParagraphStyle.paragraphSpacing = paragraphSpacing

        let currentFont = textView.typingAttributes[.font] as? NSFont
        let currentStyle = textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        isUsingTrailingCodeTypingAttributes = endsInEmptyCodeLine
        guard currentFont != desiredFont || currentStyle != desiredParagraphStyle else { return }

        var attrs = textView.typingAttributes
        attrs[.font] = desiredFont
        attrs[.paragraphStyle] = desiredParagraphStyle
        textView.typingAttributes = attrs
        if invalidateTrailingLayout, let tlm = textView.textLayoutManager, let cm = tlm.textContentManager {
            let ns = storage.string as NSString
            let startOffset = ns.length > 0 ? ns.paragraphRange(for: NSRange(location: ns.length - 1, length: 0)).location : 0
            if let start = cm.location(cm.documentRange.location, offsetBy: startOffset),
               let range = NSTextRange(location: start, end: cm.documentRange.endLocation) {
                tlm.invalidateLayout(for: range)
            }
        }
    }

    /// Text mode's attributes for every character, before layout.
    func textBaseAttributes() -> [NSAttributedString.Key: Any] {
        MacHighlightFullStyle.textBaseAttributes(fontSize: fontSize, fontFamily: fontFamily,
                                                lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, textColor: styler.style.textColor)
    }

    /// The full Text or Highlight pass's tokens for `source`. When splices
    /// are on, the one parse also gives the presentation that later splices
    /// keep current (`presentation`).
    private func tokenizeForFullPass(_ source: String, keeping presentation: inout HighlightPresentation?) -> [Token] {
        guard highlightSplicesEnabled, !legacyFullPaths else {
            return tokenizer.tokens(in: source, recognizesFrontmatter: recognizesFrontmatter)
        }
        let built = HighlightPresentation.tokenizing(source, with: tokenizer, recognizesFrontmatter: recognizesFrontmatter)
        presentation = built.presentation
        return built.tokens
    }

    // MARK: - Cursor Line Tracking

    /// Returns the line range containing the given character position
    /// Track the last range that was styled, so we know when scrolling drifts outside it
    var lastStyledRange: NSRange?

    /// Debounced Highlight passes applied on the main actor, and how long the
    /// last one's styling took there (performance tests).
    private(set) var debouncedHighlightCount = 0
    private(set) var lastDebouncedHighlightDuration: Duration = .zero
    /// Whether a debounced Highlight pass is scheduled but not yet applied (performance tests).
    var isDebouncedHighlightPending: Bool { highlightTask != nil }

    private func applyHighlightMode() {
        textView.isEditable = isEditable

        // Ensure newly-typed text inherits the correct paragraph style
        isUsingTrailingCodeTypingAttributes = false
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = paragraphSpacing
        textView.typingAttributes = [
            .font: monoFont(ofSize: fontSize, family: fontFamily),
            .foregroundColor: styler.style.textColor,
            .paragraphStyle: paragraphStyle
        ]

        // Enable click-to-toggle checkboxes in Highlight mode
        setupHighlightCheckboxClick()

        // Full-document styling on mode entry (one-time cost)
        performHighlighting(immediate: true, fullDocument: true)
    }

    /// Compute the visible character range using NSScrollView's visible rect
    private func visibleCharacterRange() -> NSRange? {
        let visibleRect = scrollView.documentVisibleRect
        guard visibleRect.height > 0 else { return nil }
        let startIndex = textView.characterIndexForInsertion(at: NSPoint(x: visibleRect.minX, y: visibleRect.minY))
        let endIndex = textView.characterIndexForInsertion(at: NSPoint(x: visibleRect.maxX, y: visibleRect.maxY))
        guard endIndex >= startIndex else { return nil }
        return NSRange(location: startIndex, length: endIndex - startIndex)
    }

    func performHighlighting(immediate: Bool = false, fullDocument: Bool = false) {
        guard mode == .highlight else { return }

        // The native source tokenizes faster than the bridged storage string.
        let text = storageText
        let visibleRange = fullDocument ? nil : visibleCharacterRange()

        cancelDebouncedHighlight()

        if immediate {
            if DebugSettings.shared.scrollLogging {
                let origin = scrollView.contentView.bounds.origin
                DebugSettings.shared.log("performHighlighting(immediate) BEGIN scrollY=\(origin.y)")
            }

            var presentation: HighlightPresentation?
            textView.performWithoutScrolling {
                let textStorage = textView.textStorage!
                let tokens = visibleRange == nil
                    ? tokenizeForFullPass(text, keeping: &presentation)
                    : tokenizer.tokens(in: text, recognizesFrontmatter: recognizesFrontmatter)
                styler.apply(tokens, to: textStorage, largerHeadings: highlightHeaderSizes, visibleRange: visibleRange)
                textView.codeBlockPanels = tokens.codeBlockPanels(in: text)
                syncTrailingCodeBlockTypingAttributes(invalidateTrailingLayout: true)
                currentHighlightTokens = tokens
            }
            adoptHighlightPresentation(presentation)

            if DebugSettings.shared.scrollLogging {
                let actual = scrollView.contentView.bounds.origin
                DebugSettings.shared.log("performHighlighting(immediate) END scrollY=\(actual.y)")
            }

            if let visibleRange {
                let textLength = (text as NSString).length
                lastStyledRange = NSRange(
                    location: max(0, visibleRange.location - 5000),
                    length: min(textLength, visibleRange.length + 10000)
                )
            } else {
                lastStyledRange = nil
            }
        } else {
            let generation = highlightGeneration
            let recognizesFrontmatter = self.recognizesFrontmatter
            let recognizesWikiLinks = self.recognizesWikiLinks
            let recognizesObsidianEmbeds = self.recognizesObsidianEmbeds
            let recognizesFootnotes = self.recognizesFootnotes
            let revision = textView.characterRevision
            let textLength = (text as NSString).length
            highlightTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self,
                      self.highlightGeneration == generation else { return }
                guard self.mode == .highlight else {
                    self.highlightTask = nil
                    return
                }
                guard self.textView.characterRevision == revision else {
                    self.highlightTask = nil
                    self.performHighlighting(immediate: false)
                    return
                }
                let tokens = await Self.tokenizeInBackground(
                    text,
                    recognizesWikiLinks: recognizesWikiLinks,
                    recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                    recognizesFootnotes: recognizesFootnotes,
                    recognizesFrontmatter: recognizesFrontmatter
                )
                guard !Task.isCancelled, self.highlightGeneration == generation else { return }
                self.highlightTask = nil
                guard self.mode == .highlight else { return }
                guard self.textView.characterRevision == revision else {
                    self.performHighlighting(immediate: false)
                    return
                }
                let applyStart = ContinuousClock.now
                defer {
                    self.lastDebouncedHighlightDuration = ContinuousClock.now - applyStart
                    self.debouncedHighlightCount += 1
                }

                // Capture fresh visible range at execution time (not dispatch time)
                let freshVisibleRange = self.visibleCharacterRange()

                if DebugSettings.shared.scrollLogging {
                    let origin = self.scrollView.contentView.bounds.origin
                    DebugSettings.shared.log("debounced-highlight BEGIN scrollY=\(origin.y)")
                }

                let cursorLocation = self.textView.selectedRange().location

                self.textView.performWithoutScrolling {
                    let textStorage = self.textView.textStorage!
                    self.styler.apply(tokens, to: textStorage, largerHeadings: self.highlightHeaderSizes, visibleRange: freshVisibleRange, preserveGeometry: true, skipGeometryAttributes: true, editLocation: cursorLocation)
                    self.textView.codeBlockPanels = tokens.codeBlockPanels(in: text)
                    self.syncTrailingCodeBlockTypingAttributes(invalidateTrailingLayout: true)
                    self.currentHighlightTokens = tokens
                }

                if DebugSettings.shared.scrollLogging {
                    let actual = self.scrollView.contentView.bounds.origin
                    DebugSettings.shared.log("debounced-highlight END scrollY=\(actual.y)")
                }

                if let freshVisibleRange {
                    self.lastStyledRange = NSRange(
                        location: max(0, freshVisibleRange.location - 5000),
                        length: min(textLength, freshVisibleRange.length + 10000)
                    )
                }
            }
        }
    }

    private func applyRenderMode() {
        textView.isEditable = isEditable && (mode != .lists || textView.listsEditing)
        textView.showLineNumbers = showLineNumbers && mode != .lists

        // Use stashed source if available (re-render from settings change),
        // otherwise snapshot the current text view content.
        let source = originalTextBeforeRender ?? storageText
        originalTextBeforeRender = source

        // Compute initial editing block from current cursor position
        let cursorPos = textView.selectedRange().location
        let sourceCursorPos = currentPositionMap?.sourcePosition(fromRendered: cursorPos) ?? cursorPos
        activeEditingBlockRange = currentEditingBlock(in: source, at: sourceCursorPos)

        if mode == .lists {
            if isUsingTrailingCodeTypingAttributes {
                isUsingTrailingCodeTypingAttributes = false
                var attrs = textView.typingAttributes
                attrs[.font] = monoFont(ofSize: fontSize, family: fontFamily)
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.lineSpacing = lineSpacing
                paragraphStyle.paragraphSpacing = paragraphSpacing
                attrs[.paragraphStyle] = paragraphStyle
                textView.typingAttributes = attrs
            }
            renderLists(source: source, selection: sourceCursorPos)
        } else {
            reRender(source: source)
        }
    }


    // MARK: - Extension State

    var photoMenuSession = UUID()
    var fileDropSnapshot: (source: String, locations: [Int])?
    var fileDropInsertionLocation: Int?
    var photoSelection: (anchor: Int, head: Int, range: NSRange)?
    /// Rows parsed from the most recent source passed to `listDocument(for:)`.
    var cachedListDocument: MarkdownListDocument?
    /// The pending re-render for a width change during live resize.
    var tableWidthRenderTask: Task<Void, Never>?
    /// When the last width-change re-render ran; nil before the first.
    var lastTableWidthRender: ContinuousClock.Instant?
    /// Full Render-mode renders so far (tests count width-change coalescing with it).
    var renderCount = 0
    /// Whether the find bar is shown: Render then shows every wrapped table
    /// as text (the fallback display), so Find searches and reveals its cells.
    var isFindBarShown = false
    /// The selection, in source coordinates, that decides which tables stay
    /// expanded. Kept current by `textViewDidChangeSelection` and set to the
    /// selection about to be restored by every path that re-renders and then
    /// selects (edits, `refreshImages`, settings, mode switches, view-state
    /// restoration, caret placement), so a render never collapses the table
    /// the selection is in, and the selection maps back to the same source.
    var expansionSelection: NSRange?
    /// The `.compact` thumbnails made so far (see `CompactThumbnailCache`).
    let compactThumbnails = CompactThumbnailCache()
    lazy var tagClick = NSClickGestureRecognizer(target: self, action: #selector(clickTagRow(_:)))
    weak var trailingTagInput: TrailingTagInput?
    /// Names the source (`text`) as undo history knows it, so a step applies
    /// only to the exact source it was registered against without keeping
    /// that source. Each change gets a new value: a registered undo step, and
    /// each change made outside history (a native text view edit, a batch
    /// edit, a new document). Applying a step restores the value the restored
    /// source had, so earlier steps apply again. Values are never reused.
    var sourceRevision = 0 {
        didSet {
            guard sourceRevision != oldValue else { return }
            linkSourceDidChange()
            // A press on a one-line photo names the photo by its place in the source it began in.
            if isViewLoaded { textView.cancelCompactPhotoPress() }
        }
    }
    var lastSourceRevision = 0
}

// MARK: - Caret Position

extension CaretPositionCalculator {
    /// The same result as `position(in:location:length:)`, without walking
    /// Characters from the start of a multi-megabyte document.
    ///
    /// Line breaks are counted over UTF-16 code units up to the caret. An LF
    /// is its own Character unless it follows a CR (one `"\r\n"` Character),
    /// so it always lies on a Character boundary and the counted LFs before
    /// the caret are exactly the `"\n"` Characters before it. The Character
    /// walk for the column and selection then runs on the caret's line through
    /// the line holding the selection's end: both ends of that slice are
    /// Character boundaries, so its graphemes match the document's.
    static func lineScanningPosition(in text: String, location: Int, length: Int = 0) -> CaretPosition {
        let ns = text as NSString
        guard location >= 0 else { return position(in: text, location: location, length: length) }
        guard location <= ns.length else { return lineScanningPosition(in: text, location: ns.length, length: 0) }
        var line = 1, lineStart = 0, previous: unichar = 0
        var buffer = [unichar](repeating: 0, count: 4096)
        var offset = 0
        while offset < location {
            let count = min(buffer.count, location - offset)
            ns.getCharacters(&buffer, range: NSRange(location: offset, length: count))
            for index in 0..<count {
                let unit = buffer[index]
                if unit == 0x0A && previous != 0x0D { line += 1; lineStart = offset + index + 1 }
                previous = unit
            }
            offset += count
        }
        let end = location + max(0, length)
        var sliceEnd = ns.length
        if end < ns.length {
            let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: end, length: ns.length - end))
            if newline.location != NSNotFound { sliceEnd = NSMaxRange(newline) }
        }
        let slice = ns.substring(with: NSRange(location: lineStart, length: sliceEnd - lineStart))
        let local = position(in: slice, location: location - lineStart, length: length)
        return CaretPosition(line: line + local.line - 1, column: local.column, selectedCount: local.selectedCount)
    }
}
#endif
