//
//  MacEditorLinkInteraction.swift
//  TorreyEditor
//
//  Opt-in link interaction for hosts of `MacEditorViewController`: opening a
//  clicked link (`onOpenLink`), hover reports (`onHoverLink`), ⌥-click caret
//  placement and the Edit Link popover (`allowsLinkEditing`). Unset, none of it
//  runs and the editor behaves as before.
//

#if os(macOS)
import AppKit
import Torrey

/// A rendered link the pointer clicked or hovers, as `onOpenLink` and `onHoverLink` report it.
public struct MarkdownEditorLink: Equatable {
    /// The URL the rendered text carries: the link's destination, or what
    /// `linkResolver` resolved it to (for a wikilink, always the resolver's).
    public let url: URL
    /// The link as written in the source: its form, target, display text and source range.
    public let link: MarkdownLinkSpan
    /// Whether `linkResolver` reports the target as unresolved (a missing page, say).
    public let isUnresolved: Bool
    /// The link's range in the text view's text.
    public let renderedRange: NSRange

    /// The target as written, as `linkResolver` receives it.
    public var target: MarkdownLinkTarget { link.linkTarget }
}

/// The link under the pointer: where it is drawn, in `view`'s coordinates.
public struct MarkdownEditorLinkHover {
    public let link: MarkdownEditorLink
    /// The link's glyphs (all its lines), in `view`'s coordinates.
    public let rect: NSRect
    /// The editor's text view.
    public let view: NSView
}

extension MacEditorViewController {

    // MARK: - Finding links

    /// Link and table tokens of the source paragraph around `location` (between blank
    /// lines), in source coordinates. Enough to name a link the renderer already drew.
    private func linkTokens(aroundSource location: Int) -> [Token] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        func isBlank(_ line: NSRange) -> Bool {
            ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var start = ns.lineRange(for: NSRange(location: min(location, ns.length - 1), length: 0))
        var end = start
        while start.location > 0 {
            let previous = ns.lineRange(for: NSRange(location: start.location - 1, length: 0))
            if isBlank(previous) { break }
            start = previous
        }
        while NSMaxRange(end) < ns.length {
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            if isBlank(next) { break }
            end = next
        }
        let paragraph = NSUnionRange(start, end)
        return tokenizer.tokens(in: ns.substring(with: paragraph), recognizesFrontmatter: false).map {
            Token(range: NSRange(location: $0.range.location + paragraph.location, length: $0.range.length), kind: $0.kind,
                  prefixLength: $0.prefixLength, nestingLevel: $0.nestingLevel)
        }
    }

    /// The link drawn at rendered character `index` in Render mode, carrying `url`: the one
    /// the renderer placed there (adjacent links sharing a URL share an attribute run, not a span).
    func editorLink(atRendered index: Int, url: URL) -> MarkdownEditorLink? {
        guard mode.usesRenderedText,
              let rendered = renderedLinks.first(where: { NSLocationInRange(index, $0.renderedRange) }) else { return nil }
        let token = Token(range: rendered.sourceRange, kind: rendered.kind)
        guard let link = MarkdownLinkEditing.span(of: token, in: text as NSString,
                                                  tokens: linkTokens(aroundSource: rendered.sourceRange.location) + [token])
        else { return nil }
        let isUnresolved = linkResolver?(link.linkTarget)?.isUnresolved ?? false
        return MarkdownEditorLink(url: url, link: link, isUnresolved: isUnresolved, renderedRange: rendered.renderedRange)
    }

    /// The source changed (any edit, undo or replacement): an open popover's link may have
    /// moved, so it closes, and the hover report is read again.
    func linkSourceDidChange() {
        closeLinkEditor()
        if hoveredLink != nil { scheduleLinkHoverRefresh() }
    }

    /// Whether `target` was taken from the source as it is now, code unit for code unit.
    func isCurrent(_ target: LinkEditTarget) -> Bool {
        target.revision == sourceRevision && MarkdownLinkEditing.sameUnits(target.source, text)
    }

    // MARK: - Hover

    /// Installs or removes the text view's hover hook for `onHoverLink`.
    func updateLinkHoverTracking() {
        guard isViewLoaded else { return }
        if onHoverLink == nil {
            listsEditor.onLinkHoverPoint = nil
            hoveredLink = nil
            if let linkHoverScrollObserver { NotificationCenter.default.removeObserver(linkHoverScrollObserver) }
            linkHoverScrollObserver = nil
            return
        }
        if listsEditor.onLinkHoverPoint == nil {
            listsEditor.onLinkHoverPoint = { [weak self] point in self?.updateLinkHover(at: point) }
        }
        if linkHoverScrollObserver == nil, let clip = listsEditor.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            linkHoverScrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleLinkHoverRefresh() }
            }
        }
    }

    /// Re-reads the link under the pointer once the current layout pass is over.
    func scheduleLinkHoverRefresh() {
        guard onHoverLink != nil, !linkHoverRefreshPending else { return }
        linkHoverRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.linkHoverRefreshPending = false
            guard self.onHoverLink != nil, let window = self.listsEditor.window else { return }
            let point = self.listsEditor.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            self.updateLinkHover(at: self.listsEditor.isTrackingPointer ? nil : point)
        }
    }

    /// Reports the link at `point` (text view coordinates) when it differs from the last report.
    func updateLinkHover(at point: NSPoint?) {
        guard let onHoverLink else { return }
        var hover: MarkdownEditorLinkHover?
        if let point, mode == .render, listsEditor.window != nil, let hit = listsEditor.linkCharacter(at: point),
           let url = (hit.value as? URL) ?? (hit.value as? String).flatMap(URL.init(string:)) {
            if let current = hoveredLink, hoveredRevision == sourceRevision, NSLocationInRange(hit.index, current.link.renderedRange),
               current.link.url == url, listsEditor.boundingRect(for: current.link.renderedRange) == current.rect {
                return
            }
            if let link = editorLink(atRendered: hit.index, url: url), let rect = listsEditor.boundingRect(for: link.renderedRange) {
                hover = MarkdownEditorLinkHover(link: link, rect: rect, view: listsEditor)
            }
        }
        hoveredRevision = sourceRevision
        guard !Self.sameHover(hover, hoveredLink) else { return }
        hoveredLink = hover
        onHoverLink(hover)
    }

    /// Exact identity of two hover reports: ranges, URL, resolution, rect, and the link's
    /// target and text by code units (`Equatable` on strings accepts canonical equivalents).
    static func sameHover(_ a: MarkdownEditorLinkHover?, _ b: MarkdownEditorLinkHover?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let x = a.link, y = b.link
        return a.rect == b.rect && x.url == y.url && x.url.absoluteString.utf16.elementsEqual(y.url.absoluteString.utf16)
            && x.isUnresolved == y.isUnresolved && x.renderedRange == y.renderedRange && x.link.range == y.link.range
            && x.link.form == y.link.form && x.link.displayRange == y.link.displayRange
            && MarkdownEditing.sameText(x.link.target, y.link.target)
            && MarkdownEditing.sameText(x.link.text ?? "", y.link.text ?? "") && (x.link.text == nil) == (y.link.text == nil)
    }

    /// Link resolution changed (`refreshLinks`): the hover report is read again.
    func linkResolutionDidChange() {
        hoveredRevision = -1
        if hoveredLink != nil { scheduleLinkHoverRefresh() }
    }

    // MARK: - Editing hooks

    func updateLinkEditingHooks() {
        guard isViewLoaded else { return }
        guard allowsLinkEditing else {
            listsEditor.onOptionClick = nil
            listsEditor.onEditLinkShortcut = nil
            listsEditor.linkContextMenuItem = nil
            closeLinkEditor()
            return
        }
        listsEditor.onOptionClick = { [weak self] point in self?.placeCaretOnLink(at: point) ?? false }
        listsEditor.onEditLinkShortcut = { [weak self] in self?.editLink() ?? false }
        listsEditor.linkContextMenuItem = { [weak self] point in self?.editLinkMenuItem(at: point) }
    }

    /// ⌥-click on a rendered link: the caret goes to the clicked character; the link is not followed.
    func placeCaretOnLink(at point: NSPoint) -> Bool {
        guard mode == .render, listsEditor.linkCharacter(at: point) != nil else { return false }
        listsEditor.window?.makeFirstResponder(listsEditor)
        listsEditor.setSelectedRange(NSRange(location: listsEditor.characterIndexForInsertion(at: point), length: 0))
        return true
    }

    /// What the Edit Link item and popover act on: a link, or a selection to make one,
    /// in `source` (the text when it was chosen).
    struct LinkEditTarget {
        enum Kind { case existing(MarkdownLinkSpan), new(range: NSRange, inTable: Bool) }
        let kind: Kind
        let source: String
        /// `sourceRevision` when it was taken.
        let revision: Int
        var range: NSRange {
            switch kind {
            case .existing(let link): return link.range
            case .new(let range, _): return range
            }
        }
    }

    /// The link holding the selection (any form but an autolink), or a one-line selection
    /// of plain text to make a link of.
    func linkEditTarget(forSourceSelection selection: NSRange) -> LinkEditTarget? {
        let source = text
        let tokens = tokenizer.tokens(in: source, recognizesFrontmatter: recognizesFrontmatter)
        if tokens.contains(where: { [.footnoteReference, .footnoteDefinition].contains($0.kind) &&
            (NSIntersectionRange($0.range, selection).length > 0 || NSLocationInRange(selection.location, $0.range)) }) { return nil }
        if let link = MarkdownLinkEditing.link(containing: selection, in: source, tokens: tokens) {
            return link.form == .autolink ? nil : LinkEditTarget(kind: .existing(link), source: source, revision: sourceRevision)
        }
        let ns = source as NSString
        guard selection.length > 0, NSMaxRange(selection) <= ns.length else { return nil }
        let selected = ns.substring(with: selection)
        guard !selected.contains(where: \.isNewline), !selected.trimmingCharacters(in: .whitespaces).isEmpty,
              MarkdownLinkEditing.newLink(text: selected, target: "x", inTable: false) != nil else { return nil }
        // Plain text only: no token may begin or end inside the selection, nor any
        // link, image or code meet it.
        let blocked: Set<TokenKind> = [.link, .wikiLink, .autoLink, .image, .codeInline, .codeBlock, .frontmatter, .footnoteReference, .footnoteDefinition]
        for token in tokens where NSIntersectionRange(token.range, selection).length > 0 {
            if blocked.contains(token.kind) { return nil }
            let inside = { (location: Int) in location > selection.location && location < NSMaxRange(selection) }
            if inside(token.range.location) || inside(NSMaxRange(token.range)) { return nil }
        }
        let inTable = tokens.contains {
            ($0.kind == .tableRow || $0.kind == .tableHeader) && NSIntersectionRange($0.range, selection).length > 0
        }
        return LinkEditTarget(kind: .new(range: selection, inTable: inTable), source: source, revision: sourceRevision)
    }

    /// Opens the Edit Link popover for the link at the selection, or to make the selected
    /// text a link. False (nothing shown) when there is neither or the editor is read-only.
    @discardableResult
    public func editLink() -> Bool {
        guard isViewLoaded, allowsLinkEditing, isEditable, mode != .lists, !listsEditor.hasMarkedText() else { return false }
        let selection = mode.usesRenderedText ? sourceRange(fromRendered: listsEditor.selectedRange()) : listsEditor.selectedRange()
        guard let target = linkEditTarget(forSourceSelection: selection) else { return false }
        showLinkEditor(for: target)
        return true
    }

    private final class EditLinkMenuContext: NSObject {
        let target: LinkEditTarget
        init(_ target: LinkEditTarget) { self.target = target }
    }

    /// "Edit Link…" for the rendered link under `point`, when editing is allowed.
    func editLinkMenuItem(at point: NSPoint) -> NSMenuItem? {
        guard allowsLinkEditing, isEditable, mode == .render, let hit = listsEditor.linkCharacter(at: point),
              let url = (hit.value as? URL) ?? (hit.value as? String).flatMap(URL.init(string:)),
              let link = editorLink(atRendered: hit.index, url: url)?.link, link.form != .autolink else { return nil }
        let item = NSMenuItem(title: "Edit Link…", action: #selector(editLinkFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = EditLinkMenuContext(LinkEditTarget(kind: .existing(link), source: text, revision: sourceRevision))
        item.setAccessibilityLabel("Edit Link")
        return item
    }

    func validateEditLinkItem(_ item: NSMenuItem) -> Bool {
        guard let context = item.representedObject as? EditLinkMenuContext else { return false }
        return allowsLinkEditing && isEditable && mode == .render && !listsEditor.hasMarkedText() && isCurrent(context.target)
    }

    @objc func editLinkFromMenu(_ item: NSMenuItem) {
        guard validateEditLinkItem(item), let context = item.representedObject as? EditLinkMenuContext else { return }
        showLinkEditor(for: context.target)
    }

    // MARK: - Applying

    /// The Markdown `edit` writes for `target` and `displayText`: nil when it would not read
    /// back as that link where it goes (in its own paragraph, not just alone), or when
    /// nothing changes (`unchanged`).
    func linkReplacement(for edit: LinkEditTarget, target: String, displayText: String) -> (text: String?, unchanged: Bool) {
        let written: String?
        let form: MarkdownLinkSpan.Form
        switch edit.kind {
        case .existing(let link):
            if MarkdownLinkEditing.sameUnits(target.trimmingCharacters(in: .whitespaces), link.target),
               MarkdownLinkEditing.sameUnits(displayText, link.text ?? "") { return (nil, true) }
            written = MarkdownLinkEditing.replacement(for: link, target: target, text: displayText)
            form = link.form
        case .new(let range, let inTable):
            let selected = displayText.isEmpty ? (edit.source as NSString).substring(with: range) : displayText
            written = MarkdownLinkEditing.newLink(text: selected, target: target, inTable: inTable)
            form = .standard
        }
        guard let written, MarkdownLinkEditing.readsAsLink(written, form: form, over: edit.range, in: edit.source) else { return (nil, false) }
        return (written, false)
    }

    /// Rewrites `link` (read from `snapshot`, which must still be the text) with
    /// `target` and `displayText`, as one undoable edit. False when invalid, stale or refused.
    @discardableResult
    func applyLinkEdit(_ edit: LinkEditTarget, target: String, displayText: String) -> Bool {
        guard isEditable, isCurrent(edit) else { return false }
        let result = linkReplacement(for: edit, target: target, displayText: displayText)
        if result.unchanged { return true }
        guard let replacement = result.text else { return false }
        let range = edit.range
        return applyFormattingChange(.init(range: range, replacement: replacement),
                                     selection: NSRange(location: range.location + replacement.utf16.count, length: 0),
                                     name: { if case .new = edit.kind { return "Add Link" }; return "Edit Link" }())
    }

    /// Replaces the link with its display text as written, as one undoable edit.
    @discardableResult
    func removeLink(_ edit: LinkEditTarget) -> Bool {
        guard isEditable, isCurrent(edit), case .existing(let link) = edit.kind else { return false }
        let plain = MarkdownLinkEditing.removingLink(link, in: text)
        return applyFormattingChange(.init(range: link.range, replacement: plain),
                                     selection: NSRange(location: link.range.location + plain.utf16.count, length: 0), name: "Remove Link")
    }

    // MARK: - Popover

    func showLinkEditor(for target: LinkEditTarget) {
        closeLinkEditor()
        let editor = LinkEditorViewController(target: target)
        editor.validate = { [weak self, weak editor] in
            guard let self, let editor, self.isCurrent(target) else { return false }
            let result = self.linkReplacement(for: target, target: editor.targetValue, displayText: editor.textValue)
            return result.unchanged || result.text != nil
        }
        editor.onApply = { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.closeLinkEditor()
            self.applyLinkEdit(target, target: editor.targetValue, displayText: editor.textValue)
            self.listsEditor.window?.makeFirstResponder(self.listsEditor)
        }
        editor.onRemove = { [weak self] in
            guard let self else { return }
            self.closeLinkEditor()
            self.removeLink(target)
            self.listsEditor.window?.makeFirstResponder(self.listsEditor)
        }
        editor.onCancel = { [weak self] in
            guard let self else { return }
            self.closeLinkEditor()
            self.listsEditor.window?.makeFirstResponder(self.listsEditor)
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = editor
        linkEditorPopover = popover
        let start = mode.usesRenderedText ? renderedPosition(fromSource: target.range.location) : target.range.location
        let end = mode.usesRenderedText ? renderedPosition(fromSource: NSMaxRange(target.range)) : NSMaxRange(target.range)
        let anchor = listsEditor.boundingRect(for: NSRange(location: start, length: max(0, end - start)))
            ?? listsEditor.insertionRect(at: start) ?? NSRect(x: 0, y: 0, width: 1, height: 1)
        if listsEditor.window != nil {
            popover.show(relativeTo: anchor.isEmpty ? anchor.insetBy(dx: -1, dy: -1) : anchor, of: listsEditor, preferredEdge: .maxY)
        }
    }

    func closeLinkEditor() {
        guard let popover = linkEditorPopover else { return }
        linkEditorPopover = nil
        if popover.isShown { popover.performClose(nil) }
    }

    /// The open Edit Link popover's content, for tests and accessibility checks.
    var linkEditor: LinkEditorViewController? { linkEditorPopover?.contentViewController as? LinkEditorViewController }
}

/// The Edit Link popover: the link's target and its display text.
final class LinkEditorViewController: NSViewController, NSTextFieldDelegate {
    let target: MacEditorViewController.LinkEditTarget
    let targetField = NSTextField()
    let textField = NSTextField()
    let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    let removeButton = NSButton(title: "Remove Link", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    /// Says why Apply is off: what was typed would not read back as this link.
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    var validate: () -> Bool = { true }
    var onApply: () -> Void = {}
    var onRemove: () -> Void = {}
    var onCancel: () -> Void = {}

    var targetValue: String { targetField.stringValue }
    var textValue: String { textField.stringValue }

    init(target: MacEditorViewController.LinkEditTarget) {
        self.target = target
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let isWiki: Bool
        switch target.kind {
        case .existing(let link):
            isWiki = link.form == .wiki
            targetField.stringValue = link.target
            textField.stringValue = link.text ?? ""
            if isWiki { textField.placeholderString = (target.source as NSString).substring(with: link.displayRange) }
        case .new(let range, _):
            isWiki = false
            textField.stringValue = (target.source as NSString).substring(with: range)
            targetField.placeholderString = "https://"
        }
        let targetLabel = NSTextField(labelWithString: isWiki ? "Page:" : "Link:")
        let textLabel = NSTextField(labelWithString: isWiki ? "Alias:" : "Text:")
        for (field, label, name) in [(targetField, targetLabel, isWiki ? "Linked page" : "Link address"),
                                     (textField, textLabel, isWiki ? "Alias shown instead of the page name" : "Link text")] {
            field.delegate = self
            field.setAccessibilityLabel(name)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
            label.alignment = .right
            label.setAccessibilityElement(false)
            field.setAccessibilityTitleUIElement(label)
        }
        applyButton.keyEquivalent = "\r"
        applyButton.target = self; applyButton.action = #selector(apply)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self; cancelButton.action = #selector(cancel)
        removeButton.target = self; removeButton.action = #selector(remove)
        if case .new = target.kind { removeButton.isHidden = true }

        let grid = NSGridView(views: [[targetLabel, targetField], [textLabel, textField]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        let buttons = NSStackView(views: [removeButton, NSView(), cancelButton, applyButton])
        buttons.orientation = .horizontal
        messageLabel.textColor = .systemRed
        messageLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        messageLabel.isHidden = true
        messageLabel.preferredMaxLayoutWidth = 320
        let stack = NSStackView(views: [grid, messageLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        buttons.translatesAutoresizingMaskIntoConstraints = false
        stack.addConstraint(buttons.widthAnchor.constraint(equalTo: grid.widthAnchor))
        view = stack
        view.setAccessibilityLabel("Edit Link")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(targetField)
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    func controlTextDidChange(_ notification: Notification) {
        let valid = validate()
        applyButton.isEnabled = valid
        let typed = !targetField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        messageLabel.stringValue = valid || !typed ? "" : Self.invalidMessage(isWiki: isWiki)
        messageLabel.isHidden = messageLabel.stringValue.isEmpty
        messageLabel.setAccessibilityLabel(messageLabel.stringValue)
    }

    var isWiki: Bool {
        if case .existing(let link) = target.kind { return link.form == .wiki }
        return false
    }

    static func invalidMessage(isWiki: Bool) -> String {
        isWiki ? "Markdown can't write this page link as typed. A page name can't contain [ ] or |, end in \\, or be only a #."
               : "Markdown can't write this link as typed. Link text can't contain [ ] or a line break."
    }

    @objc func apply() { if validate() { onApply() } }
    @objc func remove() { onRemove() }
    @objc func cancel() { onCancel() }
}
#endif
