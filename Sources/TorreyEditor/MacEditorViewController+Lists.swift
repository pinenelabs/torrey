//
//  MacEditorViewController+Lists.swift
//  TorreyEditor
//
//  Lists mode rendering, row splices, and provisional large-document state.
//

#if os(macOS)
import AppKit
import Torrey

extension MacEditorViewController {

    // MARK: - Lists mode


    /// The Lists rows for `source`, parsed at most once per source revision.
    ///
    /// The cache is keyed on the source text itself, so undo, the `text`
    /// setter, and every other replacement miss it without any invalidation.
    /// NSString's literal comparison is an identity check when a Lists action
    /// passes one string along, and otherwise compares code units, which a
    /// length change settles at once. `String.==` would also accept text
    /// that is only canonically equivalent, whose row ranges differ.
    func listDocument(for source: String) -> MarkdownListDocument {
        if let cached = cachedListDocument {
            let cachedSource = cached.source as NSString
            if cachedSource === (source as NSString) || cachedSource.isEqual(to: source) { return cached }
        }
        let document = MarkdownListDocument(source)
        cachedListDocument = document
        return document
    }


    func configureListsInteraction() {
        textView.onSelectListRows = { [weak self] rows, primary in self?.selectListRows(rows, primary: primary) }
        textView.onMoveListRows = { [weak self] rows, destination in self?.moveListRows(rows, to: destination) }
        textView.onSetListTypes = { [weak self] rows, type in self?.setListTypes(rows, to: type) }
        textView.onSelectListRow = { [weak self] row, insertion in self?.selectListRow(row, renderedInsertion: insertion) }
        textView.onEditListRowEnd = { [weak self] row in self?.beginEditingListRow(row) }
        textView.onFinishListEditing = { [weak self] in
            guard let self else { return }
            self.selectListRow(self.textView.selectedListRow, renderedInsertion: nil)
        }
        textView.onMoveListRow = { [weak self] row, destination in self?.moveListRow(row, to: destination) }
        textView.onToggleListRow = { [weak self] row in self?.toggleListCheckbox(row) }
        textView.onSetListCheckbox = { [weak self] row, checked in self?.setListCheckbox(row, checked: checked) }
        textView.onResetListRow = { [weak self] row in self?.resetListRow(row) }
        textView.onSetListType = { [weak self] row, type in self?.setListType(row, to: type) }
        textView.onCommitListComposition = { [weak self] in self?.commitListComposition() }
        textView.onEndListComposition = { [weak self] in
            guard let self, !self.textView.hasMarkedText(), !self.textView.isChangingListComposition else { return }
            if self.pendingLinkRefresh { self.refreshLinks() }
            if self.pendingImageRefresh { self.refreshImages() }
        }
    }

    public func selectListRow(_ index: Int, renderedInsertion: Int?) {
        guard mode == .lists, !textView.hasMarkedText() else { return }
        let document = listDocument(for: text)
        let index = min(max(0, index), max(0, document.rows.count - 1))
        let range = document.rows.isEmpty ? NSRange(location: (text as NSString).length, length: 0)
            : (renderedInsertion == nil ? document.rows[index].range : document.rows[index].contentRange)
        let sourceInsertion = renderedInsertion.map { sourcePosition(fromRendered: $0) } ?? range.location
        selectListsSource(at: min(max(range.location, sourceInsertion), NSMaxRange(range)), editing: renderedInsertion != nil)
    }

    public func selectListRows(_ rows: IndexSet, primary: Int) {
        guard mode == .lists, !textView.hasMarkedText(), !rows.isEmpty,
              rows.allSatisfy({ textView.listRows.indices.contains($0) }), rows.contains(primary) else { return }
        selectListRow(primary, renderedInsertion: nil)
        textView.setListSelection(rows, primary: primary)
    }

    public func beginEditingListRow(_ index: Int) {
        guard mode == .lists, !textView.hasMarkedText() else { return }
        let document = listDocument(for: text)
        let end = document.rows.indices.contains(index) ? NSMaxRange(document.rows[index].contentRange) : (text as NSString).length
        selectListsSource(at: end, editing: true)
    }

    /// Begins editing the Lists row `focusNewDocument(caretAt:mode:)` asked
    /// for, once this editor is in Lists and still holds the source that
    /// request was made against.
    func beginPendingNewDocumentListsEditing() {
        // A view state still to be applied would move the selection and the
        // responder afterwards; its task calls this again when it is done.
        guard mode == .lists, let pending = pendingNewDocumentListsCaret, view.window != nil,
              pendingViewState == nil, !isApplyingViewState else { return }
        // Kept, not consumed, while the source is untouched: a host still
        // settling its mode may leave Lists and return, and each return must
        // land in the row again. The first edit retires it for good.
        guard let revision = pending.revision else { return }
        guard revision == sourceRevision else { pendingNewDocumentListsCaret = nil; return }
        guard !textView.hasMarkedText() else { return }
        let location = min(max(0, pending.location), (text as NSString).length)
        selectListsSource(at: location, editing: true)
    }

    func selectListsSource(at location: Int, editing: Bool, focusEditor: Bool = true) {
        reportingCaretOnce {
            let source = text
            textView.listsEditing = editing
            textView.isEditable = isEditable && editing
            activeEditingBlockRange = currentEditingBlock(in: source, at: location)
            isBatchEditing = true
            if !spliceListsRawRow() { renderLists(source: source, selection: location, renderingAfter: listsRenderDebounce) }
            let selectedRow = listDocument(for: source).row(atSourceLocation: location) ?? 0
            textView.setListSelection(IndexSet(integer: selectedRow), primary: selectedRow)
            let insertion = editing ? renderedPosition(fromSource: location) : textView.listRows[textView.selectedListRow].range.location
            textView.setSelectedRange(NSRange(location: min(insertion, (textView.string as NSString).length), length: 0))
            isBatchEditing = false
            if focusEditor { textView.window?.makeFirstResponder(activeEditorResponder) }
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        if editing && focusEditor { textView.focusListInlineEditor() }
    }

    public func moveListRow(_ index: Int, to destination: Int) {
        guard mode == .lists, !textView.hasMarkedText(),
              let change = listDocument(for: text).movingRow(at: index, to: destination) else { return }
        let before = text
        let selection = sourceRange(fromRendered: textView.selectedRange()).location
        textView.listsEditing = false
        applyListsSource(change.text, selection: change.selection)
        registerListsUndo(before, replacing: change.text, selection: selection, name: "Move Row")
    }

    public func moveListRows(_ rows: IndexSet, to destination: Int) {
        guard mode == .lists, isEditable, !textView.hasMarkedText(),
              let change = listDocument(for: text).movingRows(at: rows, to: destination) else { return }
        changeListRows(change, name: "Move Rows")
    }

    public func setListTypes(_ rows: IndexSet, to type: MarkdownListDocument.ListType) {
        guard mode == .lists, isEditable, !textView.hasMarkedText(),
              let change = listDocument(for: text).settingListType(in: rows, to: type) else { return }
        changeListRows(change, name: "Change Row Type")
    }

    func changeListRows(_ change: MarkdownListDocument.RowsChange, name: String) {
        let before = text
        let selection = sourceRange(fromRendered: textView.selectedRange()).location
        let rows = textView.selectedListRows
        textView.listsEditing = false
        applyListsSource(change.text, selection: change.selection)
        if let first = change.selectedRows.first { textView.setListSelection(change.selectedRows, primary: first) }
        registerListsUndo(before, replacing: change.text, selection: selection, name: name, rows: rows)
    }

    public func toggleListCheckbox(_ index: Int) {
        guard mode == .lists, !textView.hasMarkedText(),
              let updated = listDocument(for: text).togglingCheckbox(in: index) else { return }
        let before = text
        let selection = sourceRange(fromRendered: textView.selectedRange()).location
        let row = listDocument(for: text).rows[index]
        let toggle = row.checkbox.map { (range: $0, replacement: row.isChecked ? " " : "x") }
        // While editing, the toggled row becomes the raw row: typing moves there too.
        let typing = textView.listsEditing && textView.window?.firstResponder is ListsInlineTextView
        applyListsSource(updated, selection: row.range.location, edit: toggle)
        if typing { textView.focusListInlineEditor() }
        registerListsUndo(before, replacing: updated, edit: toggle, selection: selection, name: "Toggle Checkbox")
    }

    public func setListCheckbox(_ index: Int, checked: Bool) {
        if mode == .lists, isEditable, !textView.hasMarkedText(), textView.actionRows(for: index).count > 1 {
            if let change = listDocument(for: text).changingRows(textView.actionRows(for: index), transform: {
                $0.checkboxEdit(in: $1, checked: checked)
            }) { changeListRows(change, name: checked ? "Complete Rows" : "To Do") }
            return
        }
        guard mode == .lists, !textView.hasMarkedText(),
              let change = listDocument(for: text).settingCheckbox(in: index, checked: checked) else { return }
        changeListRow(change, name: checked ? "Complete Row" : "To Do")
    }

    public func resetListRow(_ index: Int) {
        if mode == .lists, isEditable, !textView.hasMarkedText(), textView.actionRows(for: index).count > 1 {
            if let change = listDocument(for: text).changingRows(textView.actionRows(for: index), transform: {
                $0.resetEdit(at: $1, recognizesWikiLinks: recognizesWikiLinks, recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            }) { changeListRows(change, name: "Reset Rows") }
            return
        }
        guard mode == .lists, !textView.hasMarkedText(),
              let change = listDocument(for: text).resettingRow(
                  at: index,
                  recognizesWikiLinks: recognizesWikiLinks,
                  recognizesObsidianEmbeds: recognizesObsidianEmbeds
              ) else { return }
        changeListRow(change, name: "Reset Row")
    }

    public func setListType(_ index: Int, to type: MarkdownListDocument.ListType) {
        if textView.actionRows(for: index).count > 1 {
            setListTypes(textView.actionRows(for: index), to: type)
            return
        }
        guard mode == .lists, !textView.hasMarkedText(),
              let change = listDocument(for: text).settingListType(in: index, to: type) else { return }
        changeListRow(change, name: "Change Row Type")
    }

    private func changeListRow(_ change: (text: String, selection: Int), name: String) {
        let before = text
        let selection = sourceRange(fromRendered: textView.selectedRange()).location
        textView.listsEditing = false
        applyListsSource(change.text, selection: change.selection)
        registerListsUndo(before, replacing: change.text, selection: selection, name: name)
    }

    /// Shows `source` with the caret at `selection`. `edit`, when known, is the
    /// change from the current source; `compositionRowLength` is the raw row's
    /// display length when the hidden storage already shows a committed composition.
    func applyListsSource(_ source: String, selection: Int, edit: (range: NSRange, replacement: String)? = nil,
                                  compositionRowLength: Int? = nil) {
        reportingCaretOnce {
            isBatchEditing = true
            if mode == .lists, spliceListsSource(source, selection: selection, edit: edit, compositionRowLength: compositionRowLength) {
                textView.isEditable = isEditable && textView.listsEditing
            } else if mode == .lists, spliceListsSourceProvisionally(source, selection: selection, edit: edit,
                                                                     compositionRowLength: compositionRowLength) {
                textView.isEditable = isEditable && textView.listsEditing
            } else if mode.usesRenderedText {
                originalTextBeforeRender = source
                activeEditingBlockRange = currentEditingBlock(in: source, at: selection)
                reRender(source: source)
                textView.isEditable = isEditable && (mode != .lists || textView.listsEditing)
            } else {
                textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: (textView.string as NSString).length), with: source)
                applyMode()
            }
            let document = listDocument(for: source)
            let row = document.row(atSourceLocation: selection) ?? 0
            // A hidden prefix (list marker, checkbox, heading delimiter) maps to
            // the preceding display newline. Use the row's visible start when
            // selecting it, or when the selection lies in that prefix while
            // editing (a checkbox toggle), rather than that boundary.
            let inHiddenPrefix = document.rows.indices.contains(row) && selection < document.rows[row].contentRange.location
            let insertion = mode == .lists && (!textView.listsEditing || inHiddenPrefix)
                ? textView.listRows[row].range.location : renderedPosition(fromSource: selection)
            let position = min(max(0, insertion), (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: position, length: 0))
            textView.setListSelection(IndexSet(integer: row), primary: row)
            isBatchEditing = false
            onTextChange?(source)
            refreshFindAfterSourceChange()
        }
    }

    func commitListComposition() {
        defer {
            if pendingLinkRefresh, !textView.hasMarkedText(), !textView.isChangingListComposition {
                refreshLinks()
            }
            if pendingImageRefresh, !textView.hasMarkedText(), !textView.isChangingListComposition {
                refreshImages()
            }
        }
        guard mode == .lists, !textView.hasMarkedText(), !textView.isChangingListComposition else { return }
        if let composition = rawRowComposition() {
            guard let change = composition.change else { return }
            let range = sourceRange(fromRendered: NSRange(location: change.start, length: change.removed))
            let previous = text
            guard NSMaxRange(range) <= (previous as NSString).length else { return }
            let updated = previous.replacingListsRange(range, with: change.inserted)
            applyListsSource(updated, selection: range.location + change.inserted.utf16.count,
                             edit: (range, change.inserted), compositionRowLength: composition.rowLength)
            registerListsUndo(previous, replacing: updated, edit: (range, change.inserted), selection: range.location, name: "Edit Row")
            return
        }
        guard let change = MarkdownEditing.difference(from: lastListsRenderedText, to: textView.string,
                                                      preservingCodeUnits: !legacyFullPaths && listsSplicesEnabled) else { return }
        let inserted = change.replacement
        let range = sourceRange(fromRendered: change.range)
        let previous = text
        guard NSMaxRange(range) <= (previous as NSString).length else { return }
        let updated = previous.replacingListsRange(range, with: inserted)
        applyListsSource(updated, selection: range.location + inserted.utf16.count)
        registerListsUndo(previous, replacing: updated, edit: (range, inserted), selection: range.location, name: "Edit Row")
    }

    /// Registers undo of the Lists change from `previous` to `current`, the
    /// source now, keeping only the change (`SourceUndoStep`). `edit`, when
    /// known, is that change (in `previous`'s coordinates), saving a
    /// comparison of whole sources. Every change of code units is recorded.
    func registerListsUndo(_ previous: String, replacing current: String, edit: (range: NSRange, replacement: String)? = nil,
                                   selection: Int, name: String, rows: IndexSet? = nil) {
        // The editors that oracles compare against keep whole-source history.
        if legacyFullPaths || !listsSplicesEnabled {
            registerLegacyListsUndo(previous, replacing: current, selection: selection, name: name, rows: rows)
            return
        }
        let step = edit.map { SourceUndoStep(reverting: $0, in: previous) } ?? SourceUndoStep(reverting: previous, to: current)
        guard let step else { return }
        registerListsUndo(step, selection: selection, name: name, rows: rows)
    }

    /// Registers `step`, which reverts the source as it is now; undoing it
    /// restores `selection` (and `rows`, when given) and registers the step's
    /// inverse as the redo. `revisions`: as `registerFormattingUndo(_:selection:name:revisions:)` takes them.
    private func registerListsUndo(_ step: SourceUndoStep, selection: Int, name: String, rows: IndexSet?,
                                   revisions: (current: Int, restored: Int)? = nil) {
        guard let undo = textView.undoManager else { return }
        editorUndoManagers.add(undo)
        let revisions = revisions ?? newSourceRevision()
        undo.registerUndo(withTarget: self) { target in
            // An external reload must never let an old undo overwrite newer
            // text: the source must be the one the step was registered against.
            guard target.sourceRevision == revisions.current, let previous = step.restoring(target.text) else { return }
            let currentSelection = target.sourceRange(fromRendered: target.textView.selectedRange()).location
            let currentRows = target.textView.selectedListRows
            target.applyListsSource(previous, selection: selection, edit: target.mode == .lists ? step.edit : nil)
            // The source is again exactly the one `restored` named.
            target.sourceRevision = revisions.restored
            if let rows, let first = rows.first {
                let primary = rows.contains(target.textView.selectedListRow) ? target.textView.selectedListRow : first
                target.textView.setListSelection(rows, primary: primary)
            }
            target.registerListsUndo(step.inverse, selection: currentSelection, name: name, rows: rows == nil ? nil : currentRows,
                                     revisions: (revisions.restored, revisions.current))
        }
        undo.setActionName(name)
    }

    /// The whole-source Lists undo that `legacyFullPaths` and full Lists
    /// renders keep, so oracles compare `SourceUndoStep` history with an
    /// independent implementation. `differ`, when known, is whether
    /// `previous` and `current` differ, saving a comparison of whole sources.
    private func registerLegacyListsUndo(_ previous: String, replacing current: String, selection: Int, name: String,
                                         rows: IndexSet? = nil, differ: Bool? = nil, revisions: (current: Int, restored: Int)? = nil) {
        guard differ ?? Self.differ(previous, current), let undo = textView.undoManager else { return }
        editorUndoManagers.add(undo)
        let revisions = revisions ?? newSourceRevision()
        undo.registerUndo(withTarget: self) { target in
            // An external reload must never let an old undo overwrite newer text.
            guard !Self.differ(target.text, current) else { return }
            let currentSelection = target.sourceRange(fromRendered: target.textView.selectedRange()).location
            let currentRows = target.textView.selectedListRows
            // The change from the source as it is, which is only canonically equal to `current`.
            let change = target.mode == .lists ? Self.listsDifference(from: target.text as NSString, to: previous as NSString) : nil
            target.applyListsSource(previous, selection: selection, edit: change)
            // The source is again exactly the one `restored` named.
            target.sourceRevision = revisions.restored
            if let rows, let first = rows.first {
                let primary = rows.contains(target.textView.selectedListRow) ? target.textView.selectedListRow : first
                target.textView.setListSelection(rows, primary: primary)
            }
            target.registerLegacyListsUndo(current, replacing: previous, selection: currentSelection, name: name,
                                           rows: rows == nil ? nil : currentRows, differ: true,
                                           revisions: (revisions.restored, revisions.current))
        }
        undo.setActionName(name)
    }

    // MARK: - Lists row splices

    private func listsRendering() -> MacListsPresentation.Rendering? {
        guard let listsRowStyle else { return nil }
        renderer.recognizesFootnotes = recognizesFootnotes && mode == .render
        renderer.appearance = isViewLoaded ? view.appearance : nil
        // reRender's image presentation as Lists mode resolves it.
        let images: MarkdownRenderer.ImageRendering = imagesEnabled ? .marker : .source
        return .init(renderer: renderer, style: listsRowStyle, imageRendering: { _ in images })
    }

    /// Whether the presentation describes the current source and hidden storage
    /// (`storageDelta` more display code units than it expects, while a
    /// committed composition is not yet applied), so a splice may change it.
    /// Splices change it in place, so callers read it rather than keep a copy.
    private func listsPresentationIsCurrent(storageDelta: Int = 0) -> Bool {
        guard listsSplicesEnabled, mode == .lists, let presentation = listsPresentation, presentation.isAuthoritative,
              let source = originalTextBeforeRender, (presentation.source as NSString) === (source as NSString),
              textView.textStorage?.length == presentation.displayLength + storageDelta else { return false }
        return true
    }

    /// The row a full render would show raw: the active block's row while editing.
    /// `.some(nil)` for none; nil when the active block is not a row.
    private func listsRawRow(in document: MarkdownListDocument) -> Int?? {
        guard textView.listsEditing, let block = activeEditingBlockRange else { return .some(nil) }
        guard let row = document.row(atSourceLocation: block.location), document.rows[row].range == block else { return nil }
        return .some(row)
    }

    /// Applies a source change confined to one row by re-rendering that row (and
    /// moving the raw row with the selection), as a full render would show it.
    /// Returns false when only a full render can, which then rebuilds every
    /// piece of state this may have cleared.
    private func spliceListsSource(_ source: String, selection: Int, edit: (range: NSRange, replacement: String)?,
                                   compositionRowLength: Int?) -> Bool {
        let rawLength = listsPresentation?.rawRow.flatMap { listsPresentation?.rows[$0].range.length }
        let storageDelta = compositionRowLength.map { $0 - (rawLength ?? $0) } ?? 0
        guard listsPresentationIsCurrent(storageDelta: storageDelta), let rendering = listsRendering(),
              let previous = originalTextBeforeRender,
              let change = edit ?? Self.listsDifference(from: previous as NSString, to: source as NSString) else { return false }
        if compositionRowLength != nil {
            guard rawLength != nil,
                  listsPresentation?.document.row(atSourceLocation: change.range.location) == listsPresentation?.rawRow else { return false }
        }
        // Keep the presentation's storage unshared while it changes in place.
        guard var presentation = listsPresentation.take() else { return false }
        cachedListDocument = nil
        guard let spliced = presentation.edit(change.range, replacement: change.replacement, newSource: source,
                                              using: rendering, storageRowLength: compositionRowLength) else {
            // A decline leaves the state as it was, for a provisional splice to change.
            if presentation.isAuthoritative {
                listsPresentation = presentation
                cachedListDocument = presentation.document
            }
            return false
        }
        var edits = [spliced.storage]
        // The selection decides the raw row, read from the spliced rows.
        cachedListDocument = presentation.document
        let block = currentEditingBlock(in: source, at: selection)
        let previousBlock = activeEditingBlockRange
        activeEditingBlockRange = block
        guard let raw = listsRawRow(in: presentation.document) else { activeEditingBlockRange = previousBlock; return false }
        if raw != presentation.rawRow {
            if let moved = presentation.setRawRow(raw, using: rendering) {
                edits += moved
            } else if listsRendersProvisionally(source), presentation.isAuthoritative,
                      let moved = presentation.setRawRowProvisionally(raw, using: rendering) {
                // A large document shows a row that cannot render alone plain.
                edits += moved
            } else {
                return false
            }
        }
        originalTextBeforeRender = source
        commitListsSplice(presentation, edits: edits, sourceChanged: true)
        return true
    }

    /// Moves the raw row to the active block's row (none unless editing) by
    /// re-rendering the old and new raw rows; with no move, renders nothing.
    /// Returns false when only a full render can.
    func spliceListsRawRow() -> Bool {
        guard listsPresentationIsCurrent(), let rendering = listsRendering(),
              var presentation = listsPresentation.take() else { return false }
        guard let raw = listsRawRow(in: presentation.document) else { return false }
        guard raw != presentation.rawRow else {
            // Nothing to render: the state already matches a full render.
            commitListsSplice(presentation, edits: [])
            return true
        }
        cachedListDocument = nil
        if let edits = presentation.setRawRow(raw, using: rendering) {
            commitListsSplice(presentation, edits: edits)
            return true
        }
        // A large document shows a row that cannot render alone plain, until a full render.
        guard listsRendersProvisionally(presentation.source), presentation.isAuthoritative,
              let edits = presentation.setRawRowProvisionally(raw, using: rendering) else { return false }
        commitListsSplice(presentation, edits: edits)
        // A render already scheduled installs, then moves the raw row the same way.
        if listsRenderTask?.isCancelled ?? true { scheduleListsRender(after: listsRenderDebounce) }
        return true
    }

    /// Installs a spliced presentation: its storage edits, rows, raw block, and
    /// everything else `reRender` sets for Lists mode.
    /// `sourceChanged` reschedules the full render a provisional state waits for.
    private func commitListsSplice(_ presentation: MacListsPresentation, edits: [MacListsPresentation.StorageEdit],
                                   sourceChanged: Bool = false) {
        textView.cancelPhotoInteraction()
        listsPresentation = presentation
        cachedListDocument = presentation.document
        if !edits.isEmpty, let storage = textView.textStorage {
            // The hidden text view is not laid out in Lists mode, so its
            // storage changes in place without suppressing scrolling.
            storage.beginEditing()
            for edit in edits { MacListsRenderer.replace(edit.range, of: storage, with: edit.replacement) }
            storage.endEditing()
        }
        notifyNativeTextChanged()
        if !edits.isEmpty {
            let display = textView.string
            lastRenderedText = display
            lastListsRenderedText = display
        }
        if let raw = presentation.rawRow {
            let row = presentation.document.rows[raw]
            rawEditingBlockRange = row.contentRange
            editingBlockRenderedStart = presentation.map.renderedPosition(fromSource: row.contentRange.location)
        } else {
            rawEditingBlockRange = nil
            editingBlockRenderedStart = 0
        }
        textView.listRows = presentation.rows
        listsSpliceCount += 1
        if presentation.isProvisional {
            if sourceChanged { scheduleListsRender(after: listsRenderDebounce) }
            scheduleVisibleListsRows()
            if verifiesListsSplices, let issue = listsProvisionalInconsistency() {
                assertionFailure("Provisional Lists state is inconsistent: \(issue)")
            }
        } else if verifiesListsSplices, let mismatch = listsSpliceMismatch() {
            assertionFailure("Lists splice differs from a full render: \(mismatch)")
            reRender(source: presentation.source)
        }
    }

    /// The first difference between the current Lists state and a full render
    /// of the current source with the same raw block, or nil.
    func listsSpliceMismatch() -> String? {
        guard mode == .lists, let presentation = listsPresentation, let source = originalTextBeforeRender,
              let rendering = listsRendering() else { return nil }
        guard (presentation.source as NSString).isEqual(to: source) else { return "presentation source" }
        let document = MarkdownListDocument(source)
        let rawBlock = textView.listsEditing ? activeEditingBlockRange : nil
        let (expected, display) = MacListsPresentation.render(source: source, document: document, rawBlock: rawBlock, using: rendering)
        if let storage = textView.textStorage,
           let difference = MacListsPresentation.difference(presentation, storage, from: expected, display.attributedString) {
            return difference
        }
        let expectedRaw = expected.rawRow.map { expected.document.rows[$0] }
        if rawEditingBlockRange != expectedRaw?.contentRange { return "rawEditingBlockRange" }
        if editingBlockRenderedStart != (expectedRaw.map { expected.map.renderedPosition(fromSource: $0.contentRange.location) } ?? 0) {
            return "editingBlockRenderedStart"
        }
        if cachedListDocument?.rows != document.rows { return "cached list document" }
        let rows = textView.listRows
        if rows.count != expected.rows.count
            || !zip(rows, expected.rows).allSatisfy({ $0.range == $1.range && $0.label == $1.label && $0.isChecked == $1.isChecked
                && $0.marker == $1.marker && $0.headingLevel == $1.headingLevel }) { return "list rows" }
        if lastListsRenderedText != display.attributedString.string { return "last rendered text" }
        return nil
    }

    /// `a != b` (canonical equivalence), comparing Characters only on the lines
    /// where the code units differ: `String` equality would otherwise walk
    /// every Character of two multi-megabyte NSString-backed sources. Outside
    /// those lines both strings hold the same code units, and a line break ends
    /// every grapheme cluster and normalization run, so the lines decide.
    static func differ(_ a: String, _ b: String) -> Bool {
        let x = a as NSString, y = b as NSString
        if x === y { return false }
        guard let change = listsDifference(from: x, to: y) else { return false }
        let prefix = change.range.location, suffix = x.length - NSMaxRange(change.range)
        let start = prefix > 0 ? x.lineRange(for: NSRange(location: prefix - 1, length: 0)).location : 0
        func distanceFromEnd(_ text: NSString) -> Int {
            let end = text.length - suffix
            guard end < text.length else { return 0 }
            return text.length - NSMaxRange(text.lineRange(for: NSRange(location: end, length: 0)))
        }
        let fromEnd = min(distanceFromEnd(x), distanceFromEnd(y))
        return x.substring(with: NSRange(location: start, length: x.length - fromEnd - start))
            != y.substring(with: NSRange(location: start, length: y.length - fromEnd - start))
    }


    /// Whether `count` code units of `a` from `aStart` equal those of `b` from `bStart`.
    static func sameUnits(_ a: NSString, from aStart: Int, _ b: NSString, from bStart: Int, count: Int) -> Bool {
        let chunk = 4096
        var x = [unichar](repeating: 0, count: chunk), y = [unichar](repeating: 0, count: chunk)
        var done = 0
        while done < count {
            let length = min(chunk, count - done)
            a.getCharacters(&x, range: NSRange(location: aStart + done, length: length))
            b.getCharacters(&y, range: NSRange(location: bStart + done, length: length))
            if memcmp(x, y, length * MemoryLayout<unichar>.size) != 0 { return false }
            done += length
        }
        return true
    }

    /// The single replacement turning `old` into `new`: their common UTF-16
    /// prefix and suffix, never splitting a surrogate pair. Nil when equal.
    static func listsDifference(from old: NSString, to new: NSString) -> (range: NSRange, replacement: String)? {
        MarkdownEditing.codeUnitDifference(from: old, to: new).map { ($0.range, $0.replacement) }
    }

    /// The committed composition as an edit of the raw row's display text, found
    /// by comparing only that row with its text before composing. `change` is
    /// nil when nothing changed; the result is nil when the change may lie
    /// outside the row, which the whole display's comparison then finds.
    private func rawRowComposition() -> (change: (start: Int, removed: Int, inserted: String)?, rowLength: Int)? {
        guard listsSplicesEnabled, let presentation = listsPresentation, presentation.isAuthoritative, let raw = presentation.rawRow,
              textView.listsEditing, let current = textView.textStorage?.mutableString else { return nil }
        let baseline = lastListsRenderedText as NSString
        let row = presentation.rows[raw].range
        let delta = current.length - baseline.length
        guard baseline.length == presentation.displayLength, row.length + delta >= 0 else { return nil }
        let edited = NSRange(location: row.location, length: row.length + delta)
        guard Self.sameUnits(current, from: 0, baseline, from: 0, count: row.location),
              Self.sameUnits(current, from: NSMaxRange(edited), baseline, from: NSMaxRange(row), count: baseline.length - NSMaxRange(row))
        else { return nil }
        let before = baseline.substring(with: row), after = current.substring(with: edited)
        // Row display text never holds line breaks; one here would let a
        // whole-text comparison pair Characters across rows differently.
        guard after.rangeOfCharacter(from: .newlines) == nil else { return nil }
        // Whole Characters, as the whole-text comparison pairs them: the row's
        // ends are line breaks, so its graphemes are the display's.
        guard let change = MarkdownEditing.difference(from: before, to: after, preservingCodeUnits: !legacyFullPaths) else {
            return (nil, edited.length)
        }
        return ((row.location + change.range.location, change.range.length, change.replacement), edited.length)
    }

    // MARK: - Lists provisional states (large documents)

    /// Whether Lists shows `source` provisionally rather than waiting for full renders.
    func listsRendersProvisionally(_ source: String) -> Bool {
        listsSplicesEnabled && (source as NSString).length >= listsProvisionalThreshold
    }

    /// Whether the Lists state is provisional, waiting for a full render (tests).
    var listsIsProvisional: Bool { mode == .lists && listsPresentation?.isProvisional == true }

    /// Whether the Lists state's text and map agree everywhere, as splices need (tests).
    var listsIsAuthoritative: Bool { mode == .lists && listsPresentation?.isAuthoritative == true }

    /// Lists mode's full render, or for a large document a provisional state
    /// (see `MacListsPresentation.provisional`) with a full render scheduled
    /// `renderingAfter` from now. `selection` is the source caret.
    @discardableResult
    func renderLists(source: String, selection: Int, renderingAfter delay: Duration = .zero) -> PositionMap {
        guard mode == .lists, listsRendersProvisionally(source) else { return reRender(source: source) }
        return renderListsProvisionally(source: source, selection: selection, renderingAfter: delay)
    }

    /// Shows `source` provisionally: the rows around the caret rendered, every
    /// other row plain until it scrolls into view, and a full render made off
    /// the main actor `delay` from now replacing it.
    @discardableResult
    private func renderListsProvisionally(source: String, selection: Int, renderingAfter delay: Duration) -> PositionMap {
        originalTextBeforeRender = source
        let style = MacListsRenderer.RowStyle(fontSize: fontSize, fontFamily: fontFamily)
        let images: MarkdownRenderer.ImageRendering = imagesEnabled ? .marker : .source
        let rendering = MacListsPresentation.Rendering(renderer: renderer, style: style, imageRendering: { _ in images })
        let document = listDocument(for: source)
        let rawBlock = textView.listsEditing ? activeEditingBlockRange : nil
        let rawRow = rawBlock.flatMap { block in
            document.row(atSourceLocation: block.location).flatMap { document.rows[$0].range == block ? $0 : nil }
        }
        let anchor = rawRow ?? document.row(atSourceLocation: selection) ?? 0
        let (presentation, display) = MacListsPresentation.provisional(
            source: source, document: document, rawRow: rawRow,
            window: max(0, anchor - 40)..<(anchor + 41), using: rendering)
        installListsPresentation(presentation, display: display, style: style)
        listsProvisionalCount += 1
        scheduleListsRender(after: delay)
        scheduleVisibleListsRows()
        return presentation.map
    }

    /// Applies a source change to a large document's Lists state without a
    /// full render: the rows the change reaches are re-parsed and shown
    /// provisionally, and a full render follows once changes stop. Returns
    /// false for documents that render in full instead.
    private func spliceListsSourceProvisionally(_ source: String, selection: Int, edit: (range: NSRange, replacement: String)?,
                                                compositionRowLength: Int?) -> Bool {
        guard mode == .lists, listsRendersProvisionally(source) else { return false }
        // A composition already in the hidden storage, or a state that no
        // longer describes it, is rebuilt instead.
        guard compositionRowLength == nil, listsPresentationIsCurrent(), let rendering = listsRendering(),
              let previous = originalTextBeforeRender, var presentation = listsPresentation.take() else {
            activeEditingBlockRange = currentEditingBlock(in: source, at: selection)
            renderListsProvisionally(source: source, selection: selection, renderingAfter: listsRenderDebounce)
            return true
        }
        cachedListDocument = nil
        var edits: [MacListsPresentation.StorageEdit] = []
        if let change = edit ?? Self.listsDifference(from: previous as NSString, to: source as NSString) {
            let window = listsRenderWindow(around: presentation.document.row(atSourceLocation: change.range.location) ?? 0)
            guard let spliced = presentation.spliceProvisionally(change.range, replacement: change.replacement, newSource: source,
                                                                 window: window, display: textView.textStorage, using: rendering) else {
                activeEditingBlockRange = currentEditingBlock(in: source, at: selection)
                renderListsProvisionally(source: source, selection: selection, renderingAfter: listsRenderDebounce)
                return true
            }
            edits += spliced
        }
        // The selection decides the raw row, read from the spliced rows.
        cachedListDocument = presentation.document
        activeEditingBlockRange = currentEditingBlock(in: source, at: selection)
        let raw = listsRawRow(in: presentation.document) ?? nil
        if raw != presentation.rawRow {
            guard let moved = presentation.setRawRow(raw, using: rendering)
                    ?? (presentation.isAuthoritative ? presentation.setRawRowProvisionally(raw, using: rendering) : nil) else {
                renderListsProvisionally(source: source, selection: selection, renderingAfter: listsRenderDebounce)
                return true
            }
            edits += moved
        }
        originalTextBeforeRender = source
        commitListsSplice(presentation, edits: edits, sourceChanged: true)
        return true
    }

    /// Shows a Lists state built whole: its display in the hidden storage, its
    /// rows and raw block, and everything else `reRender` sets for Lists.
    private func installListsPresentation(_ presentation: MacListsPresentation, display: NSAttributedString,
                                          style: MacListsRenderer.RowStyle) {
        textView.cancelPhotoInteraction()
        listsPresentation = presentation
        listsRowStyle = style
        cachedListDocument = presentation.document
        renderedImages = []
        textView.listRowHeight = MacListsRenderer.rowHeight(fontSize: fontSize)
        textView.listRowLineHeight = MacListsRenderer.lineHeight(fontSize: fontSize, fontFamily: fontFamily)
        updateTextContainerInset()
        // The hidden text view is not laid out in Lists mode, so its storage
        // changes in place without suppressing scrolling.
        if let storage = textView.textStorage {
            storage.beginEditing()
            MacListsRenderer.replace(NSRange(location: 0, length: storage.length), of: storage, with: display)
            storage.endEditing()
        }
        notifyNativeTextChanged()
        lastRenderedText = textView.string
        lastListsRenderedText = lastRenderedText
        renderTaskItems = []
        currentPositionMap = nil
        textView.codeBlockRanges = []
        textView.blockquoteBars = []
        textView.frontmatterTagRanges = []
        textView.frontmatterRuleRanges = []
        textView.tableLayouts = []
        textView.codeCopyBlocks = []
        if let raw = presentation.rawRow {
            let row = presentation.document.rows[raw]
            rawEditingBlockRange = row.contentRange
            editingBlockRenderedStart = presentation.map.renderedPosition(fromSource: row.contentRange.location)
        } else {
            rawEditingBlockRange = nil
            editingBlockRenderedStart = 0
        }
        textView.listRows = presentation.rows
    }

    /// The rows a provisional splice renders at once: those the table shows,
    /// or the `anchor` row's neighbourhood before it shows any, and twenty
    /// rows on each side.
    private func listsRenderWindow(around anchor: Int) -> Range<Int> {
        let table = textView.listsTable
        if scrollView.documentView === table, table.numberOfRows > 0 {
            let visible = table.rows(in: table.visibleRect)
            if visible.length > 0, visible.length < 400 { return max(0, visible.location - 20)..<(NSMaxRange(visible) + 20) }
        }
        return max(0, anchor - 40)..<(anchor + 41)
    }

    /// Schedules the full render that replaces a provisional Lists state, made
    /// off the main actor once `delay` passes without another change (each
    /// change schedules again). One full render runs at a time: a new one
    /// waits for any it cancels. A render of an older source is dropped.
    private func scheduleListsRender(after delay: Duration) {
        let previous = listsRenderTask
        previous?.cancel()
        listsRenderTaskID &+= 1
        let id = listsRenderTaskID
        listsRenderTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            await previous?.value
            if !Task.isCancelled { await self?.renderListsInFull() }
            if let self, self.listsRenderTaskID == id { self.listsRenderTask = nil }
        }
    }

    /// Stops any scheduled full Lists render and visible-row render.
    func cancelListsRendering() {
        // The running task stays referenced: the next one waits for it.
        listsRenderTask?.cancel()
        listsVisibleRowsTask?.cancel()
        listsVisibleRowsTask = nil
    }

    /// Everything a full render of the provisional Lists state reads, or nil when there is none.
    private func listsRenderRequest() -> MacListsFullRender.Request? {
        guard mode == .lists, let presentation = listsPresentation, presentation.isProvisional,
              // Equal, not identical: short strings bridge to a new object each time.
              let source = originalTextBeforeRender, (presentation.source as NSString).isEqual(to: source) else { return nil }
        return .init(source: source, document: presentation.document,
                     rawBlock: presentation.rawRow.map { presentation.document.rows[$0].range },
                     fontSize: fontSize, fontFamily: fontFamily, monospaceFontFamily: monospaceFontFamily,
                     monoCharWidth: styler.measureMonoCharWidth(),
                     style: renderer.style, lineSpacing: renderer.lineSpacing, paragraphSpacing: renderer.paragraphSpacing,
                     collapseHeaderSpacingAfterBlankLine: renderer.collapseHeaderSpacingAfterBlankLine, headerSpacing: renderer.headerSpacing, headerSizes: renderer.headerSizes, flowParagraphs: renderer.flowParagraphs,
                     recognizesFrontmatter: renderer.recognizesFrontmatter,
                     recognizesWikiLinks: renderer.recognizesWikiLinks,
                     recognizesObsidianEmbeds: renderer.recognizesObsidianEmbeds,
                     linkResolver: renderer.linkResolver,
                     imageRendering: imagesEnabled ? .marker : .source,
                     // What a render made here (`reRender`) would draw in, read on this thread.
                     appearance: .init(value: currentRenderAppearance), revision: listsSourceRevision)
    }

    /// Renders the provisional Lists state in full off the main actor and installs the result.
    private func renderListsInFull() async {
        guard let request = listsRenderRequest() else { return }
        onListsFullRenderStart?()
        let job = await MacListsFullRender.render(request)
        guard !Task.isCancelled, mode == .lists, request.revision == listsSourceRevision else {
            listsDroppedRenderCount += 1
            return
        }
        // The font manager converts the render's fonts here, on the main actor.
        let style = MacListsRenderer.RowStyle(fontSize: request.fontSize, fontFamily: request.fontFamily)
        style.prepare(job.fonts)
        job.style = style
        guard let result = await MacListsFullRender.present(job) else { return }
        guard !Task.isCancelled, mode == .lists, result.revision == listsSourceRevision,
              listsPresentation?.isProvisional == true else {
            listsDroppedRenderCount += 1
            return
        }
        // Never under an open composition: try again once it settles.
        guard !textView.hasMarkedText(), !textView.isChangingListComposition else {
            scheduleListsRender(after: listsRenderDebounce)
            return
        }
        installListsRender(result)
    }

    /// Replaces the provisional Lists state with a full render of the same
    /// source, keeping the selection, the editing row and the scroll position.
    private func installListsRender(_ result: MacListsFullRender.Result) {
        let start = ContinuousClock.now
        let selection = sourceRange(fromRendered: textView.selectedRange())
        let selectedRows = textView.selectedListRows, primary = textView.selectedListRow
        let caretRow = listsCaretRowStart()
        reportingCaretOnce {
            isBatchEditing = true
            preservingListsScrollAnchor {
                installListsPresentation(result.presentation, display: result.display, style: result.style)
                // A selection made while it rendered may have moved the raw row.
                if listsRawRow(in: result.presentation.document) != .some(result.presentation.rawRow), !spliceListsRawRow() {
                    renderListsProvisionally(source: result.presentation.source, selection: selection.location,
                                             renderingAfter: listsRenderDebounce)
                }
                textView.setListSelection(selectedRows, primary: primary)
                restoreListsSelection(selection, atStartOfRow: caretRow)
            }
            isBatchEditing = false
        }
        // The caret report selects the caret's row alone; a selection of rows
        // the caret is not in (after undoing a multi-row change) stays as it was.
        if textView.selectedListRows != selectedRows || textView.selectedListRow != primary {
            textView.setListSelection(selectedRows, primary: primary)
        }
        listsInstallCount += 1
        lastListsInstallDuration = ContinuousClock.now - start
    }

    /// The row whose start the hidden view's caret is at, where Lists puts
    /// the caret of a row it selects without editing (after undoing a
    /// multi-row change, not always the primary selected row).
    private func listsCaretRowStart() -> Int? {
        let caret = textView.selectedRange()
        let rows = textView.listRows
        guard caret.length == 0, let row = rows.lastIndex(atOrBefore: caret.location, location: { $0.range.location }),
              rows[row].range.location == caret.location else { return nil }
        return row
    }

    /// Selects `selection` (source coordinates) in the hidden view, or the
    /// start of row `row` (from `listsCaretRowStart`) when not editing.
    private func restoreListsSelection(_ selection: NSRange, atStartOfRow row: Int?) {
        let length = (textView.string as NSString).length
        if let row, !textView.listsEditing, textView.listRows.indices.contains(row) {
            textView.setSelectedRange(NSRange(location: min(textView.listRows[row].range.location, length), length: 0))
        } else {
            let start = min(max(0, renderedPosition(fromSource: selection.location)), length)
            let end = min(max(start, renderedPosition(fromSource: NSMaxRange(selection))), length)
            textView.setSelectedRange(NSRange(location: start, length: end - start))
        }
    }

    /// Keeps the first visible Lists row where it is while `body` changes row heights.
    private func preservingListsScrollAnchor(_ body: () -> Void) {
        let table = textView.listsTable
        guard scrollView.documentView === table, table.numberOfRows > 0 else { body(); return }
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        let row = table.row(at: NSPoint(x: 20, y: top))
        let offset = row >= 0 ? top - table.rect(ofRow: row).minY : 0
        body()
        guard row >= 0, row < table.numberOfRows, scrollView.documentView === table else { return }
        let target = table.rect(ofRow: row).minY + offset - scrollView.contentInsets.top
        guard abs(target - scrollView.contentView.bounds.minY) > 0.5 else { return }
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Renders the plain rows that scrolled into view, on the next turn: never
    /// inside an NSTableView delegate callback or layout pass, where changing
    /// the rows would be reentrant.
    func scheduleVisibleListsRows() {
        guard mode == .lists, listsVisibleRowsTask == nil, listsPresentation?.pendingRows.isEmpty == false else { return }
        listsVisibleRowsTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.listsVisibleRowsTask = nil
            self.renderVisibleListsRows()
        }
    }

    /// Renders the pending plain rows the table shows, and twenty on each side.
    private func renderVisibleListsRows() {
        let start = ContinuousClock.now
        defer { lastListsVisibleRenderDuration = ContinuousClock.now - start }
        let table = textView.listsTable
        guard mode == .lists, scrollView.documentView === table, !textView.hasMarkedText(), !textView.isChangingListComposition,
              listsPresentationIsCurrent(), let rendering = listsRendering(), let pending = listsPresentation?.pendingRows else { return }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        let window = max(0, visible.location - 20)..<(NSMaxRange(visible) + 20)
        guard pending.intersects(integersIn: window) else { return }
        // Read through the current state, before taking it.
        let selection = sourceRange(fromRendered: textView.selectedRange())
        let caretRow = listsCaretRowStart()
        guard var presentation = listsPresentation.take() else { return }
        cachedListDocument = nil
        let edits = presentation.renderPendingRows(in: window, using: rendering)
        guard presentation.isAuthoritative else {
            renderListsProvisionally(source: presentation.source, selection: selection.location, renderingAfter: listsRenderDebounce)
            return
        }
        // The caret's source position is unchanged: nothing to report.
        caretReportDeferrals += 1
        isBatchEditing = true
        preservingListsScrollAnchor {
            commitListsSplice(presentation, edits: edits)
            restoreListsSelection(selection, atStartOfRow: caretRow)
        }
        isBatchEditing = false
        caretReportDeferrals -= 1
        if textView.listsEditing { textView.syncListInlineEditor() }
    }

    /// Waits until no full Lists render or visible-row render is scheduled or running (tests).
    func settleListsRendering() async {
        while let task = listsRenderTask ?? listsVisibleRowsTask { await task.value }
    }

    /// The first way the current Lists state is not consistent for its source
    /// and hidden storage (see `MacListsPresentation.inconsistency`), or nil.
    func listsProvisionalInconsistency() -> String? {
        guard mode == .lists, let presentation = listsPresentation, let source = originalTextBeforeRender,
              let rendering = listsRendering(), let storage = textView.textStorage else { return nil }
        guard (presentation.source as NSString).isEqual(to: source) else { return "presentation source" }
        if let issue = MacListsPresentation.inconsistency(presentation, storage, using: rendering) { return issue }
        let raw = presentation.rawRow.map { presentation.document.rows[$0] }
        if rawEditingBlockRange != raw?.contentRange { return "rawEditingBlockRange" }
        if editingBlockRenderedStart != (raw.map { presentation.map.renderedPosition(fromSource: $0.contentRange.location) } ?? 0) {
            return "editingBlockRenderedStart"
        }
        if listsRawRow(in: presentation.document) != .some(presentation.rawRow) { return "raw row is not the editing row" }
        if cachedListDocument?.rows != presentation.document.rows { return "cached list document" }
        let rows = textView.listRows
        if rows.count != presentation.rows.count
            || !zip(rows, presentation.rows).allSatisfy({ $0.range == $1.range && $0.label == $1.label && $0.isChecked == $1.isChecked
                && $0.marker == $1.marker && $0.headingLevel == $1.headingLevel }) { return "list rows" }
        if lastListsRenderedText != storage.string { return "last rendered text" }
        return nil
    }
}
#endif
