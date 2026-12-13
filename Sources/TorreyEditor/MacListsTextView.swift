#if os(macOS)
import AppKit

/// Retains the editor's source mapping and undo stack while Lists uses a native table.
public final class MacListsTextView: MacEditorTextView, NSMenuDelegate {
    /// Bulk AppKit operations otherwise collapse rendered ranges into replacement
    /// text containing stripped Markdown and attachment characters.
    var allowsBulkTextChange: (() -> Bool)?
    var onLeaveWindow: (() -> Void)?
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, window !== newWindow { onLeaveWindow?() }
        super.viewWillMove(toWindow: newWindow)
    }
    public override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        if affectedRanges.count > 1, replacementStrings != nil, allowsBulkTextChange?() == false { return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    public override func uppercaseWord(_ sender: Any?) {
        guard allowsBulkTextChange?() != false else { return }
        super.uppercaseWord(sender)
    }
    public override func lowercaseWord(_ sender: Any?) {
        guard allowsBulkTextChange?() != false else { return }
        super.lowercaseWord(sender)
    }
    public override func capitalizeWord(_ sender: Any?) {
        guard allowsBulkTextChange?() != false else { return }
        super.capitalizeWord(sender)
    }

    public struct ListRow {
        let range: NSRange
        let label: String
        let isChecked: Bool?
        var marker: String? = nil
        var headingLevel: Int? = nil
        var listType: MarkdownListDocument.ListType {
            if let headingLevel, let type = MarkdownListDocument.ListType.heading(level: headingLevel) { return type }
            if let isChecked { return isChecked ? .completed : .toDo }
            guard let marker else { return .paragraph }
            return marker == "•" ? .bulleted : .numbered
        }
    }
    public var listsEnabled = false {
        didSet {
            guard listsEnabled != oldValue else { return }
            if !listsEnabled {
                listsTable.rowReorder.cancelImmediately()
                activeRowMenu?.cancelTracking()
                activeRowMenu = nil
                contextMenuRow = nil
                hideInlineEditor()
            }
            needsLayout = true
        }
    }
    public var listsEditing = false
    public var listRowHeight: CGFloat = 28 { didSet { needsLayout = true } }
    public var listRowLineHeight: CGFloat = 16
    public var listRowPadding: CGFloat { max(0, (listRowHeight - listRowLineHeight) / 2) }
    private(set) var isChangingListComposition = false
    public var onCommitListComposition: (() -> Void)?
    var onEndListComposition: (() -> Void)?
    public var selectedListRow = 0 {
        didSet {
            if !selectedListRows.contains(selectedListRow) { selectedListRows = IndexSet(integer: selectedListRow) }
            if listsEnabled { listsTable.synchronizeSelection() }
        }
    }
    public private(set) var selectedListRows = IndexSet(integer: 0)
    public func setListSelection(_ rows: IndexSet, primary: Int) {
        selectedListRows = rows
        selectedListRow = primary
    }
    func actionRows(for index: Int) -> IndexSet {
        guard listRows.indices.contains(index) else { return [] }
        return selectedListRows.contains(index) ? selectedListRows : IndexSet(integer: index)
    }
    private(set) var contextMenuRow: Int? {
        didSet { updateContextMenuHighlight() }
    }
    public var listRows: [ListRow] = [] { didSet { revision += 1; if listsEnabled { listsTable.refreshRows() } } }
    public var onSelectListRows: ((IndexSet, Int) -> Void)?
    public var onMoveListRows: ((IndexSet, Int) -> Void)?
    public var onSetListTypes: ((IndexSet, MarkdownListDocument.ListType) -> Void)?
    public var onSelectListRow: ((Int, Int?) -> Void)?
    public var onEditListRowEnd: ((Int) -> Void)?
    public var onFinishListEditing: (() -> Void)?
    public var onMoveListRow: ((Int, Int) -> Void)?
    public var onToggleListRow: ((Int) -> Void)?
    public var onSetListCheckbox: ((Int, Bool) -> Void)?
    public var onResetListRow: ((Int) -> Void)?
    public var onSetListType: ((Int, MarkdownListDocument.ListType) -> Void)?

    private(set) var revision = 0
    lazy var listsTable = MacListsTableView(owner: self)
    private var inlineEditor: MacListsInlineEditor?
    private var inlineRange: NSRange?
    private weak var activeRowMenu: NSMenu?

    public override func hasMarkedText() -> Bool { super.hasMarkedText() || (inlineEditor?.editor.hasMarkedText() ?? false) }

    public func syncListInlineEditor() {
        guard listsEnabled, listsEditing, listRows.indices.contains(selectedListRow), let storage = textStorage else {
            hideInlineEditor()
            return
        }
        let range = listRows[selectedListRow].range
        guard NSMaxRange(range) <= storage.length else { return }
        if inlineEditor == nil {
            let inline = MacListsInlineEditor(frame: .zero)
            inline.editor.pasteListItem = { [weak self] in self?.pasteListItem?($0) == true }
            inline.editor.onReplace = { [weak self] selection, replacement in
                guard let self, let range = self.inlineRange else { return }
                let parentRange = NSRange(location: range.location + selection.location, length: selection.length)
                _ = self.delegate?.textView?(self, shouldChangeTextIn: parentRange, replacementString: replacement)
            }
            inline.editor.onSelection = { [weak self] selection in
                guard let self, let range = self.inlineRange else { return }
                self.setSelectedRange(NSRange(location: range.location + selection.location, length: selection.length))
            }
            inline.editor.onCommitComposition = { [weak self] text in
                guard let self, let range = self.inlineRange, let storage = self.textStorage,
                      NSMaxRange(range) <= storage.length else { return }
                if !((storage.string as NSString).substring(with: range) as NSString).isEqual(to: text) {
                    self.isChangingListComposition = true
                    storage.replaceCharacters(in: range, with: text)
                    self.isChangingListComposition = false
                    self.onCommitListComposition?()
                }
                self.onEndListComposition?()
            }
            inline.editor.onFinish = { [weak self] in self?.onFinishListEditing?() }
            inline.editor.onPerformFindPanelAction = { [weak self] sender in
                self?.onPerformFindPanelAction?(sender) ?? false
            }
            inline.editor.rowMenu = { [weak self] in
                guard let self else { return nil }
                return self.menuForListRow(self.selectedListRow)
            }
            inlineEditor = inline
        }
        inlineRange = range
        listsTable.synchronizeSelection()
        inlineEditor?.isHidden = false
        inlineEditor?.editor.isContinuousSpellCheckingEnabled = isContinuousSpellCheckingEnabled
        inlineEditor?.editor.isAutomaticSpellingCorrectionEnabled = isAutomaticSpellingCorrectionEnabled
        listsTable.layoutSubtreeIfNeeded()
        layoutListInlineEditor()
        let selection = selectedRange()
        let location = min(max(0, selection.location - range.location), range.length)
        inlineEditor?.update(storage.attributedSubstring(from: range),
                             selection: NSRange(location: location, length: min(selection.length, range.length - location)),
                             height: listsTable.singleLineRowHeight, lineHeight: listRowLineHeight,
                             verticalPadding: listsTable.verticalPadding,
                             wraps: listsTable.lineLimit(forRow: selectedListRow) > 1, color: backgroundColor)
        updateContextMenuHighlight()
    }

    public func focusListInlineEditor() {
        syncListInlineEditor()
        if let inlineEditor, !inlineEditor.isHidden { window?.makeFirstResponder(inlineEditor.editor) }
    }

    private func hideInlineEditor() {
        if let inlineEditor, window?.firstResponder === inlineEditor.editor { window?.makeFirstResponder(listsTable) }
        inlineEditor?.isHidden = true
        inlineEditor?.removeFromSuperview()
        inlineRange = nil
        listsTable.refreshVisibleRows()
    }

    public func layoutListInlineEditor() {
        guard let inlineEditor, !inlineEditor.isHidden, selectedListRow < listsTable.numberOfRows else { return }
        // Keep the field inside its visible native cell so AppKit exposes the
        // normal accessibility hierarchy. Park it on the table while offscreen;
        // cell configuration detaches it before reuse for a different source row.
        let rowFrame = listsTable.rect(ofRow: selectedListRow)
        let cell = listsTable.cell(at: selectedListRow, makeIfNecessary: rowFrame.intersects(listsTable.visibleRect))
        let parent: NSView = cell ?? listsTable
        if inlineEditor.superview !== parent {
            parent.addSubview(inlineEditor)
        }
        let frame = cell?.bounds ?? listsTable.frameOfCell(atColumn: 0, row: selectedListRow)
        inlineEditor.frame = MacListsTableCell.textFrame(in: frame, horizontalPadding: listsTable.activeRowStyle.horizontalPadding)
    }

    public override func scrollRangeToVisible(_ range: NSRange) {
        guard listsEnabled else { super.scrollRangeToVisible(range); return }
        let row = listRows.lastIndex(atOrBefore: range.location) { $0.range.location } ?? 0
        listsTable.scrollRowToVisible(row)
    }

    public func menuForListRow(_ index: Int) -> NSMenu? {
        guard listsEnabled, listRows.indices.contains(index) else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let actions: [(String, Selector)] = [
            ("Edit", #selector(editRow(_:))),
            ("Move to Top", #selector(moveRowToTop(_:))),
            ("Complete", #selector(completeRow(_:))),
            ("To Do", #selector(makeRowToDo(_:))),
            ("Reset", #selector(resetRow(_:)))
        ]
        for (title, action) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = !hasMarkedText() && (title != "Move to Top" || index > 0)
            menu.addItem(item)
        }
        return menu
    }

    private struct ListTypeAction {
        let type: MarkdownListDocument.ListType
        let revision: Int
        let rows: IndexSet
    }

    public func listTypeMenu(for index: Int) -> NSMenu? {
        guard listsEnabled, listRows.indices.contains(index) else { return nil }
        let selected = actionRows(for: index)
        let menu = NSMenu(title: selected.count > 1 ? "Row Type (\(selected.count) Rows)" : "Row Type")
        menu.delegate = self
        menu.autoenablesItems = false
        for type in MarkdownListDocument.ListType.allCases {
            let item = NSMenuItem(title: type.title, action: #selector(setListType(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.representedObject = ListTypeAction(type: type, revision: revision, rows: selected)
            item.image = NSImage(systemSymbolName: type.symbol, accessibilityDescription: nil)
            let matching = selected.filter { listRows.indices.contains($0) && listRows[$0].listType == type }.count
            item.state = matching == selected.count ? .on : matching > 0 ? .mixed : .off
            item.isEnabled = !hasMarkedText()
            menu.addItem(item)
        }
        return menu
    }

    @objc private func setListType(_ sender: NSMenuItem) {
        guard listsEnabled, !hasMarkedText(), let action = sender.representedObject as? ListTypeAction,
              action.revision == revision else { return }
        guard action.rows == actionRows(for: sender.tag) else { return }
        if action.rows.count > 1 { onSetListTypes?(action.rows, action.type) }
        else { onSetListType?(sender.tag, action.type) }
    }

    public func menuWillOpen(_ menu: NSMenu) {
        guard listsEnabled, let index = menu.items.first?.tag, listRows.indices.contains(index) else { return }
        activeRowMenu = menu
        contextMenuRow = index
    }

    public func menuDidClose(_ menu: NSMenu) {
        guard activeRowMenu === menu else { return }
        activeRowMenu = nil
        contextMenuRow = nil
    }

    private func updateContextMenuHighlight() {
        listsTable.refreshEmphasis()
        // Let the whole row's temporary highlight show through an active edit
        // field without changing focus, text selection, or its scroll position.
        let drawsBackground = contextMenuRow != selectedListRow
        inlineEditor?.drawsBackground = drawsBackground
        inlineEditor?.editor.drawsBackground = drawsBackground
    }

    @objc private func editRow(_ sender: NSMenuItem) { onEditListRowEnd?(sender.tag) }
    @objc private func moveRowToTop(_ sender: NSMenuItem) {
        let rows = actionRows(for: sender.tag)
        if rows.count > 1 { onMoveListRows?(rows, 0) }
        else { onMoveListRow?(sender.tag, 0) }
        scrollRangeToVisible(selectedRange())
    }
    @objc private func completeRow(_ sender: NSMenuItem) { onSetListCheckbox?(sender.tag, true) }
    @objc private func makeRowToDo(_ sender: NSMenuItem) { onSetListCheckbox?(sender.tag, false) }
    @objc private func resetRow(_ sender: NSMenuItem) { onResetListRow?(sender.tag) }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard listsEnabled else { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange); return }
        isChangingListComposition = true
        defer { isChangingListComposition = false }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    public override func unmarkText() {
        super.unmarkText()
        if listsEnabled && !isChangingListComposition { onCommitListComposition?() }
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasChanging = isChangingListComposition
        let committing = listsEnabled && hasMarkedText()
        if committing { isChangingListComposition = true }
        super.insertText(string, replacementRange: replacementRange)
        isChangingListComposition = wasChanging
        if committing && !wasChanging { onCommitListComposition?() }
    }

    public override func keyDown(with event: NSEvent) {
        guard listsEnabled else { super.keyDown(with: event); return }
        if event.keyCode == 53 { onFinishListEditing?(); return }
        if !listsEditing && !event.modifierFlags.contains(.command) {
            switch event.keyCode {
            case 36, 76: onEditListRowEnd?(selectedListRow); return
            case 125: onSelectListRow?(min(listRows.count - 1, selectedListRow + 1), nil); return
            case 126: onSelectListRow?(max(0, selectedListRow - 1), nil); return
            case 49: onToggleListRow?(selectedListRow); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

}
#endif
