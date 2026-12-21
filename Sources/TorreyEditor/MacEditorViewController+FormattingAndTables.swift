//
//  MacEditorViewController+FormattingAndTables.swift
//  TorreyEditor
//
//  Formatting shortcuts, undo integration, block formatting, list continuation, and table editing.
//

#if os(macOS)
import AppKit
import Torrey

extension MacEditorViewController {

    // MARK: - Formatting Shortcuts

    /// Human-readable undo action name for a Markdown wrapper.
    private static func undoActionName(forWrapper wrapper: String) -> String {
        switch wrapper {
        case "**": return "Bold"
        case "*": return "Italic"
        case "~~": return "Strikethrough"
        case "`": return "Inline Code"
        default: return "Format"
        }
    }

    /// Programmatic formatting edits the Markdown source and owns one undo item.
    /// Text-storage mutations alone do not register an NSTextView undo operation.
    @discardableResult
    func applyFormattingChange(_ change: MarkdownEditing.Change, selection: NSRange, name: String) -> Bool {
        guard isEditable, let textView, !textView.hasMarkedText() else { return false }

        let before = text
        var change = change
        var selection = selection
        if !change.replacement.isEmpty, needsFrontmatterBodySeparator(at: change.range.location) {
            change = .init(range: change.range, replacement: "\n" + change.replacement)
            selection.location += 1
        }
        guard change.range.location >= 0, NSMaxRange(change.range) <= before.utf16.count else { return false }
        let previousSelection = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let after = legacyFullPaths ? (before as NSString).replacingCharacters(in: change.range, with: change.replacement)
            : before.replacingUTF16Range(change.range, with: change.replacement)
        if change.range.location < hiddenFrontmatterLength {
            // Line-based formatting can reach the closing delimiter when the
            // body is empty. Whole-document reorderings may keep the prefix.
            guard before.utf16.prefix(hiddenFrontmatterLength).elementsEqual(after.utf16.prefix(hiddenFrontmatterLength)) else { return false }
        }
        guard !MarkdownEditing.sameText(before, after) else { return false }
        inlineTyping = .init()
        textView.breakUndoCoalescing()
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        applyFormattingSource(after, selection: selection, edit: (change.range, change.replacement))
        registerFormattingUndo(before, replacing: after, edit: (change.range, change.replacement), selection: previousSelection, name: name)
        undo?.endUndoGrouping()
        return true
    }

    /// Registers undo of the change from `previous` to `current`, the source
    /// now. `edit`, when known, is that change (in `previous`'s coordinates),
    /// saving a comparison of whole sources. Every change of code units is
    /// recorded, including normalization that moves earlier undo offsets.
    /// Only the change is kept (`SourceUndoStep`), not the sources.
    func registerFormattingUndo(_ previous: String, replacing current: String,
                                        edit: (range: NSRange, replacement: String)? = nil, selection: NSRange, name: String) {
        if legacyFullPaths {
            registerLegacyFormattingUndo(previous, replacing: current, selection: selection, name: name)
            return
        }
        let step = edit.map { SourceUndoStep(reverting: $0, in: previous) } ?? SourceUndoStep(reverting: previous, to: current)
        guard let step else { return }
        registerFormattingUndo(step, selection: selection, name: name)
    }

    /// Registers `step`, which reverts the source as it is now; undoing it
    /// restores `selection` and registers the step's inverse as the redo.
    /// `revisions`: the `sourceRevision` of the source the step applies to
    /// and of the one it restores; by default a new one for the source now
    /// and the current one for the source before the change.
    func registerFormattingUndo(_ step: SourceUndoStep, selection: NSRange, name: String,
                                        revisions: (current: Int, restored: Int)? = nil) {
        guard let undo = textView.undoManager else { return }
        let needsGroup = undo.groupingLevel == 0
        if needsGroup { undo.beginUndoGrouping() }
        defer { if needsGroup { undo.endUndoGrouping() } }
        editorUndoManagers.add(undo)
        let revisions = revisions ?? newSourceRevision()
        undo.registerUndo(withTarget: self) { target in
            // A provider reload must never allow an old edit to replace newer
            // text: the source must be the one the step was registered against.
            guard target.sourceRevision == revisions.current, let previous = step.restoring(target.text) else { return }
            let currentSelection = target.mode.usesRenderedText
                ? target.sourceRange(fromRendered: target.textView.selectedRange()) : target.textView.selectedRange()
            // Undoing a large paste can remove the entire visible viewport.
            // Only follow a caret that was on screen before the change.
            let follow = selection.length == 0 && target.mode != .lists && target.textView.hasVisibleInsertionPoint
            target.inlineTyping = .init()
            target.applyFormattingSource(previous, selection: selection, edit: step.edit)
            if follow { target.scrollCaretIntoViewAfterEdit(followImmediately: true) }
            // The source is again exactly the one `restored` named.
            target.sourceRevision = revisions.restored
            target.registerFormattingUndo(step.inverse, selection: currentSelection, name: name,
                                          revisions: (revisions.restored, revisions.current))
        }
        undo.setActionName(name)
    }

    /// The whole-source undo that `legacyFullPaths` keeps, so oracles compare
    /// `SourceUndoStep` history with an independent implementation.
    private func registerLegacyFormattingUndo(_ previous: String, replacing current: String, selection: NSRange, name: String) {
        guard !MarkdownEditing.sameText(previous, current), let undo = textView.undoManager else { return }
        let needsGroup = undo.groupingLevel == 0
        if needsGroup { undo.beginUndoGrouping() }
        defer { if needsGroup { undo.endUndoGrouping() } }
        editorUndoManagers.add(undo)
        undo.registerUndo(withTarget: self) { target in
            // A provider reload must never allow an old edit to replace newer text.
            guard MarkdownEditing.sameText(target.text, current) else { return }
            let currentSelection = target.mode.usesRenderedText
                ? target.sourceRange(fromRendered: target.textView.selectedRange()) : target.textView.selectedRange()
            target.inlineTyping = .init()
            target.applyFormattingSource(previous, selection: selection)
            target.registerLegacyFormattingUndo(current, replacing: previous, selection: currentSelection, name: name)
        }
        undo.setActionName(name)
    }


    /// Records a change of the source made outside undo history.
    func noteSourceChange() {
        lastSourceRevision &+= 1
        sourceRevision = lastSourceRevision
    }

    /// Records a change of the source that a step being registered reverts:
    /// the new revision, and the one before the change.
    func newSourceRevision() -> (current: Int, restored: Int) {
        let restored = sourceRevision
        noteSourceChange()
        return (sourceRevision, restored)
    }

    /// All map edits and decoration ranges precede this local replacement.
    /// A foreign storage mutation (including IME) invalidates that guarantee.
    private func replaceProseTail(_ source: String, editRange: NSRange, selection: NSRange) -> Bool {
        guard mode == .render, var tail = proseTail, tail.storageRevision == textView.storageEditRevision,
              tail.appearance == currentRenderAppearance.name, !showsActiveBlockSyntax, !textView.hasMarkedText(),
              editRange.location >= tail.sourceStart, selection.location >= tail.sourceStart,
              let storage = textView.textStorage else { return false }
        let ns = source as NSString
        guard ns.length > tail.sourceStart, ns.length - tail.sourceStart <= RenderProseTail.limit else { return false }
        let suffix = ns.substring(from: tail.sourceStart)
        guard suffix.first != "\n", RenderProseTail.isProse(suffix) else { return false }

        let local = renderer.render(suffix)
        guard local.sourceTokens.isEmpty, local.lineCrossings.isEmpty,
              local.attributedString.length == ns.length - tail.sourceStart else { return false }

        // The tail keeps every map edit intact but supersedes the splice facts.
        if let presentation = renderPresentation {
            currentPositionMap = presentation.map
            renderPresentation = nil
        }
        let fences = cachedRenderFences
        originalTextBeforeRender = source
        cachedRenderFences = fences // Neither the old nor new tail can contain a fence.
        tail.passage = suffix
        expansionSelection = selection
        activeEditingBlockRange = tail.editingBlock(at: selection.location)
        guard !tableExpansionIsStale() else { return false }

        let rendered = local.attributedString
        trailingTagInput?.removeFromSuperview()
        // Preserve laid-out text before the edit whenever its runs still
        // match. Typing on a new source line may change an earlier soft break.
        let prefixLength = editRange.location - tail.sourceStart
        let localPrefix = NSRange(location: 0, length: prefixLength)
        let oldPrefix = NSRange(location: tail.displayStart, length: prefixLength)
        let kept = prefixLength <= rendered.length && NSMaxRange(oldPrefix) <= storage.length
            && rendered.attributedSubstring(from: localPrefix).isEqual(to: storage.attributedSubstring(from: oldPrefix))
            ? prefixLength : 0
        let range = NSRange(location: tail.displayStart + kept, length: storage.length - tail.displayStart - kept)
        let replacement = rendered.attributedSubstring(from: NSRange(location: kept, length: rendered.length - kept))
        textView.cancelCheckboxInteraction()
        textView.cancelPhotoInteraction()
        renderedCodeCaret = nil
        proseTail = tail
        storage.replaceCharacters(in: range, with: replacement)
        lastRenderedText = textView.string
        tail.storageRevision = textView.storageEditRevision
        proseTail = tail
        if onHoverLink != nil { scheduleLinkHoverRefresh() }
        return true
    }

    /// Shows `source` with `selection` (source coordinates). `edit`, when
    /// known, is the change from the current source, so Text and Highlight
    /// apply it to the storage without comparing whole sources.
    func applyFormattingSource(_ source: String, selection: NSRange, edit: (range: NSRange, replacement: String)? = nil,
                                       composed: ComposedChange? = nil, renderComposed: RenderComposedChange? = nil) {
        caretFollowGeneration &+= 1
        photoSelection = nil
        if mode == .lists {
            applyListsSource(source, selection: selection.location, edit: edit)
            return
        }
        isBatchEditing = true
        if mode.usesRenderedText {
            let revision = listsSourceRevision
            let replacedTail = edit.map { replaceProseTail(source, editRange: $0.range, selection: selection) } ?? false
            if !replacedTail {
                originalTextBeforeRender = source
                activeEditingBlockRange = currentEditingBlock(in: source, at: selection.location)
                expansionSelection = selection
                showRenderSource(source, change: edit.map { .edit($0.range, $0.replacement) } ?? .difference,
                                 sourceRevision: revision, composed: renderComposed, notifyChange: false)
            }
        } else if legacyFullPaths {
            if let delta = MarkdownEditing.difference(from: textView.string, to: source) {
                textView.textStorage?.replaceCharacters(in: delta.range, with: delta.replacement)
            }
            applyMode()
        } else if let composed, let edit, restyleIncrementally(edit, source: source, composed: composed) {
            // A committed composition, already in the storage, restyled as
            // its change against the source it began from.
            rememberStorageText(source)
        } else if let storage = textView.textStorage {
            let shown = storage.string as NSString
            let source16 = source as NSString
            // The edit must turn the storage into `source` (a composition's is
            // already in it); otherwise find the change by code units (undo,
            // redo, a committed composition).
            let change: (range: NSRange, replacement: String)?
            if composed == nil, let edit, NSMaxRange(edit.range) <= shown.length,
               shown.length - edit.range.length + (edit.replacement as NSString).length == source16.length {
                change = edit
            } else {
                change = Self.listsDifference(from: shown, to: source16)
            }
            // A window splice, or a provisional restyle for a large document;
            // otherwise `applyMode` restyles every character.
            if !restyleIncrementally(change, source: source) {
                editingStorage(toShow: source) {
                    if let change { storage.replaceCharacters(in: change.range, with: change.replacement) }
                }
                applyMode()
            }
        }
        let length = textView.textStorage?.length ?? 0
        let start = min(max(0, mode.usesRenderedText ? renderedPosition(fromSource: selection.location) : selection.location), length)
        let end = min(max(start, mode.usesRenderedText ? renderedPosition(fromSource: NSMaxRange(selection)) : NSMaxRange(selection)), length)
        // A tap at the last code character prefers the code side. Undo and
        // Redo can explicitly restore the opposite side of that same stop.
        if mode == .render, selection.length == 0, hiddenClosingFence(at: start)?.upperBound == selection.location {
            renderedCodeCaret = (selection.location, start, false)
        } else if mode == .render, rawEditingBlockRange == nil, selection.length == 0,
           selection.location >= hiddenFrontmatterLength,
           currentPositionMap?.sourcePosition(fromRendered: start) != selection.location {
            if isInGridTable(selection.location) {
                renderedCodeCaret = (selection.location, start, true)
            } else if MarkdownEditing.isInsideFence(source, at: selection.location) {
                renderedCodeCaret = (selection.location, start, false)
            }
        }
        textView.setSelectedRange(NSRange(location: start, length: end - start))
        notifyNativeTextChanged()
        isBatchEditing = false
        onTextChange?(source)
        reportCaretPosition()
        updateTableContext()
        refreshFindAfterSourceChange()
    }

    /// Toggle an inline wrapper while retaining its selected content.
    public func toggleMarkdownWrapper(_ wrapper: String) {
        guard let textView, isEditable, !textView.hasMarkedText() else { return }
        if mode == .lists, !textView.listsEditing {
            let document = listDocument(for: text)
            let rows = textView.selectedListRows
            let remove = rows.allSatisfy {
                document.rows.indices.contains($0)
                    && MarkdownListDocument.isWrapped((text as NSString).substring(with: document.rows[$0].contentRange), in: wrapper)
            }
            if let change = document.changingRows(rows, transform: { $0.wrapperEdit(in: $1, wrapper: wrapper, removing: remove) }) {
                changeListRows(change, name: Self.undoActionName(forWrapper: wrapper))
            }
            return
        }
        let selection = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        if mode == .render {
            if textView.selectedRange().length == 0 {
                inlineTyping.toggle(wrapper, atRenderedCaret: textView.selectedRange().location)
            } else if let change = MarkdownEditing.formattingInlineSelection(wrapper, in: text, selection: selection) {
                applyFormattingChange(change, selection: change.selectionAfter ?? selection, name: Self.undoActionName(forWrapper: wrapper))
            }
            return
        }
        let action = InputRules.toggleWrapper(wrapper, in: text, selection: selection)
        applyFormattingChange(.init(range: action.replaceRange, replacement: action.replacement),
                              selection: action.selectionAfter, name: Self.undoActionName(forWrapper: wrapper))
    }

    /// Insert a Markdown link. With selection: `[selection]()` (cursor inside parens).
    /// Without selection: `[]()` (cursor inside brackets).
    public func insertLink() {
        guard !mode.usesRenderedText, let textView, !textView.hasMarkedText() else { return }
        let selected = textView.selectedRange()
        let content = (text as NSString).substring(with: selected)
        let replacement = "[\(content)]()"
        let cursor = selected.location + (selected.length > 0 ? content.utf16.count + 3 : 1)
        applyFormattingChange(.init(range: selected, replacement: replacement),
                              selection: NSRange(location: cursor, length: 0), name: "Insert Link")
    }

    func formatRenderParagraphs(_ format: MarkdownEditing.ParagraphFormat, name: String) {
        guard isEditable, let textView, !textView.hasMarkedText() else { return }
        let selection = sourceRange(fromRendered: textView.selectedRange())
        let change = MarkdownEditing.formattingParagraphs(format, in: text, selection: selection,
            needsBodySeparator: needsFrontmatterBodySeparator(at: selection.location))
        if applyFormattingChange(change, selection: change.selectionAfter ?? selection, name: name),
           selection.length == 0 {
            scrollCaretIntoViewAfterEdit(followImmediately: true)
        }
    }

    /// Indent all lines intersecting the current selection by `tabWidth` spaces.
    public func indentLines() {
        if mode == .render { return formatRenderParagraphs(.indent(width: tabWidth), name: "Indent") }
        transformSelectedLines(name: "Indent") { lines in
            lines.map { String(repeating: " ", count: self.tabWidth) + $0 }
        }
    }

    /// Outdent all selected lines by up to `tabWidth` spaces.
    public func outdentLines() {
        if mode == .render { return formatRenderParagraphs(.outdent(width: tabWidth), name: "Outdent") }
        transformSelectedLines(name: "Outdent") { lines in
            lines.map { String($0.dropFirst(min($0.prefix(while: { $0 == " " }).count, self.tabWidth))) }
        }
    }

    private func transformSelectedLines(name: String, transform: ([String]) -> [String]) {
        guard mode != .lists, isEditable, let textView, !textView.hasMarkedText() else { return }
        let selected = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let range = MarkdownEditing.selectedLineRange(in: text, selection: selected)
        let parts = MarkdownEditing.lineParts((text as NSString).substring(with: range))
        let replacement = zip(transform(parts.map(\.body)), parts).map { $0 + $1.ending }.joined()
        let change = MarkdownEditing.Change(range: range, replacement: replacement)
        applyFormattingChange(change,
                              selection: MarkdownEditing.selectionAfterLinePrefix(change, in: text, selection: selected),
                              name: name)
    }

    // MARK: - Block-Level Formatting

    /// Toggle or change a heading prefix on each selected line.
    public func toggleHeading(level: Int) {
        if mode == .lists, let type = MarkdownListDocument.ListType.heading(level: level) {
            setListTypes(textView.selectedListRows, to: type)
            return
        }
        guard mode != .lists, isEditable, let textView, !textView.hasMarkedText(), (1...6).contains(level) else { return }
        let selected = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let prefix = String(repeating: "#", count: level) + " "
        if mode == .render { return formatRenderParagraphs(.prefix(prefix), name: "Heading") }
        let change = MarkdownEditing.togglingLinePrefix(prefix, in: text, selection: selected)
        applyFormattingChange(change,
                              selection: MarkdownEditing.selectionAfterLinePrefix(change, in: text, selection: selected),
                              name: "Heading")
    }

    /// Toggle a blockquote prefix on each selected line.
    public func toggleBlockquote() {
        if mode == .render { return formatRenderParagraphs(.prefix("> "), name: "Blockquote") }
        guard mode != .lists, isEditable, let textView, !textView.hasMarkedText() else { return }
        let selected = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let change = MarkdownEditing.togglingLinePrefix("> ", in: text, selection: selected)
        applyFormattingChange(change,
                              selection: MarkdownEditing.selectionAfterLinePrefix(change, in: text, selection: selected),
                              name: "Blockquote")
    }

    /// Toggle a blockquote prefix on all lines intersecting the selection.
    public func toggleBlockquoteLines() {
        if mode == .render { return formatRenderParagraphs(.prefix("> "), name: "Blockquote") }
        transformSelectedLines(name: "Blockquote") { lines in
            let allQuoted = lines.filter { !$0.isEmpty }.allSatisfy { $0.hasPrefix("> ") }
            return lines.map { line in
                allQuoted ? (line.hasPrefix("> ") ? String(line.dropFirst(2)) : line) : "> " + line
            }
        }
    }

    /// Toggle list formatting on every line touched by the selection.
    func toggleListPrefix(_ prefix: String, name: String) {
        if mode == .render { return formatRenderParagraphs(.prefix(prefix), name: name) }
        if mode == .lists {
            setListTypes(textView.selectedListRows, to: prefix == "- " ? .bulleted : .numbered)
            return
        }
        guard mode != .lists, isEditable, let textView, !textView.hasMarkedText() else { return }
        let selected = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let change = MarkdownEditing.togglingLinePrefix(prefix, in: text, selection: selected)
        let selection = MarkdownEditing.selectionAfterLinePrefix(change, in: text, selection: selected)
        applyFormattingChange(change, selection: selection, name: name)
    }

    public func toggleUnorderedList() { toggleListPrefix("- ", name: "Bulleted List") }
    public func toggleOrderedList() { toggleListPrefix("1. ", name: "Numbered List") }

    /// Insert a fenced code block or wrap the selection in one.
    public func insertCodeBlock() {
        if mode == .render { return formatRenderParagraphs(.codeBlock, name: "Insert Code Block") }
        guard mode != .lists, isEditable, let textView, !textView.hasMarkedText() else { return }
        let selected = mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
        let change = MarkdownEditing.fencedBlock(in: text, selection: selected)
        applyFormattingChange(change, selection: change.selectionAfter ?? selected, name: "Insert Code Block")
    }

    // MARK: - List Auto-Continuation Helpers

    static let listMarkerRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([\\-\\*\\+]|\\d+[.)])(\\s+)", options: []
    )
    private static let emptyListItemRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*([\\-\\*\\+]|\\d+[.)])\\s*$", options: []
    )

    // MARK: - Checkbox Detection Regex

    static let checkboxCheckedLineRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*[\\-\\*\\+] \\[[xX]\\]", options: []
    )
    static let checkboxUncheckedLineRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*[\\-\\*\\+] \\[ \\]", options: []
    )

    struct ListMarker {
        let indentation: String
        let marker: String
        let markerType: MarkerType

        enum MarkerType {
            case unordered
            case ordered
        }
    }

    func getCurrentLine(at location: Int, in text: String) -> (content: String, range: NSRange)? {
        guard location >= 0 && location <= (text as NSString).length else { return nil }

        let nsText = text as NSString
        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0

        nsText.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))

        let lineRange = NSRange(location: lineStart, length: contentsEnd - lineStart)
        let lineContent = nsText.substring(with: lineRange)

        return (content: lineContent, range: lineRange)
    }

    func detectListMarker(_ line: String) -> ListMarker? {
        let range = NSRange(location: 0, length: (line as NSString).length)
        guard let match = Self.listMarkerRegex.firstMatch(in: line, options: [], range: range) else {
            return nil
        }

        let indentation = (line as NSString).substring(with: match.range(at: 1))
        let marker = (line as NSString).substring(with: match.range(at: 2))

        let markerType: ListMarker.MarkerType
        if marker == "-" || marker == "*" || marker == "+" {
            markerType = .unordered
        } else {
            markerType = .ordered
        }

        return ListMarker(indentation: indentation, marker: marker, markerType: markerType)
    }

    func isEmptyListItem(_ line: String) -> Bool {
        let range = NSRange(location: 0, length: (line as NSString).length)
        return Self.emptyListItemRegex.firstMatch(in: line, options: [], range: range) != nil
    }

    func getNextMarker(from listMarker: ListMarker) -> String {
        switch listMarker.markerType {
        case .unordered:
            return listMarker.indentation + listMarker.marker + " "
        case .ordered:
            let delimiter = listMarker.marker.last ?? "."
            let numberString = listMarker.marker.dropLast()
            if let number = Int(numberString) {
                return listMarker.indentation + "\(number + 1)\(delimiter) "
            } else {
                return listMarker.indentation + listMarker.marker + " "
            }
        }
    }

    func renumberListAfterEdit(around location: Int) {
        let currentText = textView.string
        guard let renumber = InputRules.renumberListBlock(in: currentText, around: location) else { return }
        let cursorInBlock = textView.selectedRange().location - renumber.range.location
        textView.textStorage?.replaceCharacters(in: renumber.range, with: renumber.replacement)
        let newCursorPos = renumber.range.location + min(cursorInBlock, (renumber.replacement as NSString).length)
        textView.setSelectedRange(NSRange(location: max(0, newCursorPos), length: 0))
    }

    // MARK: - Table Editing

    /// Recomputes the table context under the cursor and invokes
    /// `onTableContextChange` only when it actually changed. Scoped to
    /// Text/Highlight modes (Render mode always publishes nil) and fast-paths
    /// lines without a "|" to avoid tokenizing on every selection change.
    func updateTableContext() {
        let newContext = computeTableContext()
        guard newContext != lastPublishedTableContext else { return }
        lastPublishedTableContext = newContext
        onTableContextChange?(newContext)
    }

    func computeTableContext() -> TableContext? {
        guard !mode.usesRenderedText, let textView else { return nil }
        let source = textView.string
        let ns = source as NSString
        guard ns.length > 0 else { return nil }
        let location = min(textView.selectedRange().location, ns.length)

        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        guard ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart)).contains("|") else {
            return nil
        }

        return MarkdownTableSource.tableContext(in: source, at: location,
                                                recognizesWikiLinks: recognizesWikiLinks,
                                                recognizesFrontmatter: recognizesFrontmatter)
    }

    public func insertTableRowAbove() {
        guard let context = computeTableContext() else { return }
        performTableEdit(.insertRowBefore(context.cursorRow), actionName: "Insert Row", context: context)
    }

    public func insertTableRowBelow() {
        guard let context = computeTableContext() else { return }
        performTableEdit(.insertRowAfter(context.cursorRow), actionName: "Insert Row", context: context)
    }

    public func deleteTableRow() {
        guard let context = computeTableContext(), context.canDeleteRow else { return }
        performTableEdit(.deleteRow(context.cursorRow), actionName: "Delete Row", context: context)
    }

    public func insertTableColumnBefore() {
        guard let context = computeTableContext() else { return }
        performTableEdit(.insertColumnBefore(context.cursorColumn), actionName: "Insert Column", context: context)
    }

    public func insertTableColumnAfter() {
        guard let context = computeTableContext() else { return }
        performTableEdit(.insertColumnAfter(context.cursorColumn), actionName: "Insert Column", context: context)
    }

    public func deleteTableColumn() {
        guard let context = computeTableContext(), context.canDeleteColumn else { return }
        performTableEdit(.deleteColumn(context.cursorColumn), actionName: "Delete Column", context: context)
    }

    /// Applies a structural table edit. Replaces only the table's source
    /// range via `applyFormattingChange` so structural edits participate in
    /// `SourceUndoStep` history without breaking earlier undo revisions.
    private func performTableEdit(_ edit: MarkdownTableEdit, actionName: String, context: TableContext) {
        guard !mode.usesRenderedText, isEditable, let textView else { return }
        guard !textView.hasMarkedText() else { return }   // IME safety

        let oldSource = textView.string
        guard let result = MarkdownTableSource.applying(edit, toTableAt: context.sourceRange.location, in: oldSource,
                                                        recognizesWikiLinks: recognizesWikiLinks,
                                                        recognizesFrontmatter: recognizesFrontmatter) else {
            return
        }

        let oldRange = context.sourceRange
        let oldNS = oldSource as NSString
        let newNS = result.source as NSString
        let suffixLength = oldNS.length - (oldRange.location + oldRange.length)
        let newTableEnd = newNS.length - suffixLength
        let newTableRange = NSRange(location: oldRange.location, length: max(0, newTableEnd - oldRange.location))
        let replacementSlice = newNS.substring(with: newTableRange)
        let targetSelection = NSRange(location: min(result.cursorLocation, newNS.length), length: 0)

        if applyFormattingChange(.init(range: oldRange, replacement: replacementSlice),
                                 selection: targetSelection, name: actionName) {
            scrollCaretIntoViewAfterEdit()
        } else if MarkdownEditing.sameText(oldSource, result.source) {
            textView.setSelectedRange(targetSelection)
            updateTableContext()
        }
    }

    // MARK: - Table Cell Navigation (Tab / Shift-Tab)

    /// Moves the selection to the next (or previous) table cell, selecting
    /// its full content so typing replaces it. Forward navigation off the
    /// last cell of the last data row inserts a new row below (reusing the
    /// same `performTableEdit` path as the menu's "Insert Row Below", so it
    /// gets the same undo naming) and lands in its first cell. Backward
    /// navigation off the very first cell (header row, column 0) is
    /// swallowed — no selection change, no fallthrough to list outdent.
    func navigateTableCell(context: TableContext, forward: Bool) {
        let current = (row: context.cursorRow, column: context.cursorColumn)
        if let next = MarkdownTableSource.nextCellCoordinate(from: current, context: context, forward: forward) {
            selectTableCell(row: next.row, column: next.column, context: context)
        } else if forward {
            performTableEdit(.insertRowAfter(context.cursorRow), actionName: "Insert Row", context: context)
        }
        // Backward at the first cell: intentionally a no-op.
    }

    /// Selects a table cell's full source content. When the cell has no
    /// literal source span yet (a ragged data row short of pipes for this
    /// column), falls back to a caret at the table's start — the same
    /// fallback `MarkdownTableSource.applying(_:toTableAt:in:)` uses when a
    /// post-edit target cell can't be resolved.
    private func selectTableCell(row: Int, column: Int, context: TableContext) {
        guard let textView else { return }
        let source = textView.string
        let length = textView.textStorage?.length ?? 0
        if let range = MarkdownTableSource.cellRange(in: source, tableAt: context.sourceRange.location, row: row, column: column,
                                                     recognizesWikiLinks: recognizesWikiLinks,
                                                     recognizesFrontmatter: recognizesFrontmatter) {
            let clampedLocation = min(range.location, length)
            let clampedLength = min(range.length, max(0, length - clampedLocation))
            textView.setSelectedRange(NSRange(location: clampedLocation, length: clampedLength))
        } else {
            textView.setSelectedRange(NSRange(location: min(context.sourceRange.location, length), length: 0))
        }
        updateTableContext()
    }

    // MARK: - Batch Edit Finalization

    /// Called after a programmatic edit (isBatchEditing was true) to update cursor
    /// tracking, notify SwiftUI of the text change, and re-apply styling.
    func finishBatchEdit() {
        caretFollowGeneration &+= 1
        if mode == .text || mode == .highlight { adoptHighlightPresentation(nil) }
        // An edit outside undo history (an IME-time rule, a table edit).
        noteSourceChange()
        onTextChange?(text)

        if mode == .highlight {
            performHighlighting()
        } else if mode == .text {
            // No performWithoutScrolling — applyLayout only sets paragraph styles
            // (indentation). Suppressing here would block NSTextView's normal
            // scrollRangeToVisible after batch edits like list continuation.
            let tokens = tokenizer.tokens(in: storageText, recognizesFrontmatter: recognizesFrontmatter)
            styler.applyLayout(tokens, to: textView.textStorage!)
        }
        scrollCaretIntoViewAfterEdit()
        refreshFindAfterSourceChange()
    }

    /// Follow each completed source edit, normally after styling suppression ends.
    func scrollCaretIntoViewAfterEdit(followImmediately: Bool = false) {
        guard let textView else { return }
        // A Render pass can replace an estimated document height with its
        // measured height, leaving the old scroll origin many screens above
        // the caret. A burst can supersede every queued follow before it runs.
        // Keep typing visible now and recheck after AppKit's compensating scrolls.
        if followImmediately, textView.suppressScrollToVisible,
           DebugSettings.shared.customScrollRangeToVisible, textView.selectedRange().length == 0 {
            textView.revealInsertionPoint(in: textView.selectedRange())
        }
        // Keep the existing deferred row follow in Lists mode.
        guard textView.suppressScrollToVisible || mode == .lists else {
            textView.scrollRangeToVisible(textView.selectedRange())
            return
        }
        let generation = caretFollowGeneration
        let editingMode = mode
        // Defer one main-queue turn because performWithoutScrolling queues its
        // suppression release there to absorb AppKit's compensating scrolls.
        // A synchronous follow would be swallowed; generation/identity checks
        // prevent this queued work from following an undone or replaced edit.
        DispatchQueue.main.async { [weak self, weak textView] in
            guard let self, let textView, self.isViewLoaded,
                  self.textView === textView, textView.window != nil,
                  self.mode == editingMode, self.caretFollowGeneration == generation else { return }
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }
}
#endif
