//
//  MacEditorViewController+Find.swift
//  TorreyEditor
//
//  Cross-mode Find & Replace orchestration for macOS (Text, Highlight, Render, Lists).
//

#if os(macOS)
import AppKit
import Torrey

extension MacEditorViewController {

    private static let largeDocumentFindDebounceThreshold = 100_000
    private static let findDebounceDelay: Duration = .milliseconds(150)

    // MARK: - Public Find & Replace API

    /// Shows or hides the native Find bar. Pass `replace: true` to expand the Replace row.
    public func setShowFind(_ show: Bool, replace: Bool = false) {
        loadViewIfNeeded()
        if show {
            let bar = ensureFindBarView()
            let wasVisible = findState.isVisible
            if findState.query.isEmpty,
               let pasteboardQuery = NSPasteboard(name: findPasteboardName).string(forType: .string),
               !pasteboardQuery.isEmpty {
                findState.query = pasteboardQuery
            }
            findState.isVisible = true
            findState.isReplaceVisible = replace && isEditable

            scrollView.findBarView = bar
            scrollView.findBarPosition = .aboveContent
            bar.apply(state: findState, isEditable: isEditable)
            if !scrollView.isFindBarVisible {
                scrollView.isFindBarVisible = true
            }
            scrollView.findBarViewDidChangeHeight()

            if !findState.query.isEmpty {
                runFindSearch(anchorToSelection: !wasVisible, revealMatch: false, announceResult: false)
            } else {
                findController.invalidate()
                syncFindStateAndHighlights()
            }

            if replace && isEditable && !findState.query.isEmpty {
                bar.focusReplaceField(selectAll: true)
            } else {
                bar.focusFindField(selectAll: true)
            }
        } else {
            closeFindBar()
        }
    }

    /// Runs an immediate Find search with `query` and optional `options`.
    public func performFind(query: String, options: FindOptions? = nil) {
        loadViewIfNeeded()
        findDebounceTask?.cancel()
        findDebounceTask = nil
        findState.query = query
        if let options { findState.options = options }
        if !query.isEmpty {
            writeFindPasteboard(query)
        }
        runFindSearch(anchorToSelection: true, revealMatch: !query.isEmpty, announceResult: false)
    }

    /// Navigates to the next match (wrapping around). Works even if the Find bar is closed
    /// when a query or system Find pasteboard string is available.
    public func findNext() {
        loadViewIfNeeded()
        navigateFind(forward: true)
    }

    /// Navigates to the previous match (wrapping around).
    public func findPrevious() {
        loadViewIfNeeded()
        navigateFind(forward: false)
    }

    /// Copies the current source selection into the Find query and system Find pasteboard (`⌘E`).
    public func useSelectionForFind() {
        loadViewIfNeeded()
        let selectedSource = currentFindSourceSelection()
        guard selectedSource.length > 0 else { return }
        let ns = text as NSString
        guard NSMaxRange(selectedSource) <= ns.length else { return }
        let selectedText = ns.substring(with: selectedSource)
        guard !selectedText.isEmpty else { return }

        findState.query = selectedText
        writeFindPasteboard(selectedText)
        if findState.isVisible {
            runFindSearch(anchorToSelection: false, revealMatch: false, announceResult: false)
            if let idx = findController.matchIndex(forSelection: selectedSource) {
                findController.selectMatch(at: idx)
            }
            syncFindStateAndHighlights()
        } else {
            findBarView?.apply(state: findState, isEditable: isEditable)
            onFindStateChange?(findState)
        }
    }

    /// Replaces the currently active match with literal `replacement`.
    /// When `advance` is true (`Replace & Find`), advances to the next match strictly
    /// outside the inserted text so expanding replacements (`"a"` → `"aa"`) never loop.
    @discardableResult
    public func replaceCurrentMatch(with replacement: String, advance: Bool = false) -> Bool {
        loadViewIfNeeded()
        findState.replacement = replacement
        guard isEditable, !textView.hasMarkedText() else { return false }

        // Ensure matches are current if query was typed via debounce.
        if findDebounceTask != nil {
            findDebounceTask?.cancel()
            findDebounceTask = nil
            runFindSearch(anchorToSelection: true, revealMatch: false, announceResult: false)
        }

        guard let match = findController.activeMatchRange else { return false }
        let searchRange = currentFindSearchRange(in: text)
        guard match.location >= searchRange.location,
              NSMaxRange(match) <= NSMaxRange(searchRange) else { return false }

        guard let plan = FindReplacePlanner.plan(
            in: text,
            matches: [match],
            replacement: replacement,
            recognizesWikiLinks: recognizesWikiLinks,
            recognizesFrontmatter: recognizesFrontmatter
        ) else { return false }

        guard applyFindReplacePlan(plan, actionName: "Replace") else { return false }

        // Re-scan once on the updated source.
        let updated = text
        findSearchCount += 1
        findController.search(
            for: findState.query,
            in: updated,
            options: findState.options,
            searchRange: currentFindSearchRange(in: updated)
        )

        if advance {
            if let nextIdx = findController.firstMatchIndex(atOrAfter: NSMaxRange(plan.insertedRange), excluding: plan.insertedRange) {
                findController.selectMatch(at: nextIdx)
                revealActiveMatch(keepFindFocus: findState.isVisible)
                syncFindStateAndHighlights()
                findBarView?.announce("Replaced. \(nextIdx + 1) of \(findController.matches.count)")
            } else {
                findController.selectMatch(at: nil)
                clearFindRevealIfNeeded(preservingSelection: plan.selectionAfter)
                applySourceSelectionWithoutFocus(plan.selectionAfter)
                syncFindStateAndHighlights()
                findBarView?.announce("Replaced. No more matches")
            }
        } else {
            findController.selectMatch(at: nil)
            clearFindRevealIfNeeded(preservingSelection: plan.selectionAfter)
            applySourceSelectionWithoutFocus(plan.selectionAfter)
            syncFindStateAndHighlights()
            let remaining = findController.matches.count
            findBarView?.announce(remaining == 0 ? "Replaced. No more matches" : "Replaced. \(remaining) remaining")
        }
        return true
    }

    /// Replaces all current matches in one atomic, undoable, table-safe pass.
    @discardableResult
    public func replaceAllMatches(with replacement: String) -> Bool {
        loadViewIfNeeded()
        findState.replacement = replacement
        guard isEditable, !textView.hasMarkedText() else { return false }

        if findDebounceTask != nil {
            findDebounceTask?.cancel()
            findDebounceTask = nil
            runFindSearch(anchorToSelection: true, revealMatch: false, announceResult: false)
        }

        let targets = findController.matches
        guard !targets.isEmpty else { return false }
        let replacedCount = targets.count

        guard let plan = FindReplacePlanner.plan(
            in: text,
            matches: targets,
            replacement: replacement,
            recognizesWikiLinks: recognizesWikiLinks,
            recognizesFrontmatter: recognizesFrontmatter
        ) else { return false }

        guard applyFindReplacePlan(plan, actionName: "Replace All") else { return false }

        let updated = text
        findSearchCount += 1
        findController.search(
            for: findState.query,
            in: updated,
            options: findState.options,
            searchRange: currentFindSearchRange(in: updated)
        )
        findController.selectMatch(at: nil)
        clearFindRevealIfNeeded(preservingSelection: plan.selectionAfter)
        applySourceSelectionWithoutFocus(plan.selectionAfter)
        syncFindStateAndHighlights()

        let noun = replacedCount == 1 ? "occurrence" : "occurrences"
        findBarView?.announce("Replaced \(replacedCount) \(noun)")
        return true
    }

    // MARK: - AppKit NSTextFinder.Action Bridge

    /// Handles standard `performFindPanelAction(_:)` menu/responder-chain tags across all 4 modes.
    func handleFindPanelAction(_ sender: Any?) -> Bool {
        let rawTag: Int
        if let item = sender as? NSMenuItem {
            rawTag = item.tag
        } else if let control = sender as? NSControl {
            rawTag = control.tag
        } else {
            return false
        }
        guard let action = NSTextFinder.Action(rawValue: rawTag) else { return false }

        switch action {
        case .showFindInterface:
            setShowFind(true, replace: false)
            return true
        case .showReplaceInterface:
            setShowFind(true, replace: true)
            return true
        case .hideFindInterface:
            setShowFind(false)
            return true
        case .nextMatch:
            findNext()
            return true
        case .previousMatch:
            findPrevious()
            return true
        case .setSearchString:
            useSelectionForFind()
            return true
        case .replace:
            _ = replaceCurrentMatch(with: findState.replacement, advance: false)
            return true
        case .replaceAndFind:
            _ = replaceCurrentMatch(with: findState.replacement, advance: true)
            return true
        case .replaceAll:
            _ = replaceAllMatches(with: findState.replacement)
            return true
        case .selectAll, .selectAllInSelection:
            selectAllFindMatches()
            return true
        default:
            return false
        }
    }

    private func selectAllFindMatches() {
        var query = findState.query
        if query.isEmpty, let pasteboard = NSPasteboard(name: findPasteboardName).string(forType: .string), !pasteboard.isEmpty {
            query = pasteboard
            findState.query = query
        }
        guard !query.isEmpty else { return }

        let source = text
        findSearchCount += 1
        findController.search(
            for: query,
            in: source,
            options: findState.options,
            searchRange: currentFindSearchRange(in: source)
        )
        guard !findController.matches.isEmpty else {
            syncFindStateAndHighlights()
            return
        }

        isUpdatingFindSelection = true
        defer { isUpdatingFindSelection = false }

        if mode == .lists {
            let doc = listDocument(for: source)
            var rows = IndexSet()
            for match in findController.matches {
                if let row = doc.row(atSourceLocation: match.location) {
                    rows.insert(row)
                }
            }
            if let first = rows.first {
                textView.setListSelection(rows, primary: first)
                textView.listsTable.scrollRowToVisible(first)
            }
        } else {
            let ranges: [NSValue] = findController.matches.compactMap { match in
                let display = mode.usesRenderedText ? displayRange(fromSource: match) : clampedDisplayRange(match)
                return NSValue(range: display)
            }
            if !ranges.isEmpty {
                textView.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: false)
            }
        }
        syncFindStateAndHighlights()
    }

    // MARK: - Lifecycle Hooks (Zero Cost When Closed)

    func refreshFindAfterSourceChange() {
        guard findState.isVisible, !isApplyingFindReplace else { return }
        guard !findState.query.isEmpty else {
            findController.invalidate()
            syncFindStateAndHighlights()
            return
        }
        scheduleOrRunFindSearch(anchorToSelection: false, revealMatch: false)
    }

    func refreshFindAfterSelectionChange() {
        guard findState.isVisible, !isUpdatingFindSelection, !isApplyingFindReplace else { return }
        guard !findController.matches.isEmpty else { return }
        let selection = currentFindSourceSelection()
        let matchedIndex = findController.matchIndex(forSelection: selection)
        if matchedIndex != findController.activeMatchIndex {
            findController.selectMatch(at: matchedIndex)
            syncFindStateAndHighlights()
        }
    }

    func refreshFindAfterModeOrPresentationChange() {
        guard findState.isVisible else { return }
        if mode != .render {
            findRevealBlockRange = nil
        }
        if !findState.query.isEmpty {
            runFindSearch(anchorToSelection: true, revealMatch: false, announceResult: false)
        } else {
            syncFindStateAndHighlights()
        }
    }

    func updateFindBarEditableState() {
        guard findState.isVisible else { return }
        if !isEditable {
            findState.isReplaceVisible = false
        }
        syncFindStateAndHighlights()
    }

    /// Moves the shown Find highlights after a render changed which block
    /// shows raw without a search (a heading marker's reveal starting or ending).
    func refreshFindHighlightsAfterRawBlockChange() {
        guard findState.isVisible else { return }
        syncFindStateAndHighlights()
    }

    func teardownFindSession() {
        findDebounceTask?.cancel()
        findDebounceTask = nil
        findRevealBlockRange = nil
    }

    // MARK: - Internal Bar Setup & Search Helpers

    private func ensureFindBarView() -> MacFindBarView {
        if let existing = findBarView { return existing }
        let bar = MacFindBarView(frame: NSRect(x: 0, y: 0, width: max(480, scrollView.bounds.width), height: MacFindBarView.findOnlyHeight))
        bar.onQueryChange = { [weak self] query in
            guard let self else { return }
            self.findState.query = query
            if !query.isEmpty { self.writeFindPasteboard(query) }
            self.scheduleOrRunFindSearch(anchorToSelection: true, revealMatch: !query.isEmpty)
        }
        bar.onReplacementChange = { [weak self] replacement in
            guard let self else { return }
            self.findState.replacement = replacement
            self.onFindStateChange?(self.findState)
        }
        bar.onToggleReplaceVisible = { [weak self] showReplace in
            guard let self else { return }
            self.findState.isReplaceVisible = showReplace && self.isEditable
            self.syncFindStateAndHighlights()
            if self.findState.isReplaceVisible {
                self.findBarView?.focusReplaceField(selectAll: true)
            } else {
                self.findBarView?.focusFindField(selectAll: false)
            }
        }
        bar.onToggleCaseSensitive = { [weak self] enabled in
            guard let self else { return }
            self.findState.options.caseSensitive = enabled
            self.runFindSearch(anchorToSelection: true, revealMatch: !self.findState.query.isEmpty, announceResult: false)
        }
        bar.onToggleWholeWord = { [weak self] enabled in
            guard let self else { return }
            self.findState.options.wholeWord = enabled
            self.runFindSearch(anchorToSelection: true, revealMatch: !self.findState.query.isEmpty, announceResult: false)
        }
        bar.onFindNext = { [weak self] in self?.findNext() }
        bar.onFindPrevious = { [weak self] in self?.findPrevious() }
        bar.onReplace = { [weak self] in
            guard let self else { return }
            _ = self.replaceCurrentMatch(with: self.findState.replacement, advance: false)
        }
        bar.onReplaceAndFind = { [weak self] in
            guard let self else { return }
            _ = self.replaceCurrentMatch(with: self.findState.replacement, advance: true)
        }
        bar.onReplaceAll = { [weak self] in
            guard let self else { return }
            _ = self.replaceAllMatches(with: self.findState.replacement)
        }
        bar.onClose = { [weak self] in self?.setShowFind(false) }
        bar.onHeightChange = { [weak self] in self?.scrollView.findBarViewDidChangeHeight() }
        findBarView = bar
        return bar
    }

    private func closeFindBar() {
        findDebounceTask?.cancel()
        findDebounceTask = nil

        let savedSelection = currentFindSourceSelection()
        findState.isVisible = false
        findState.isReplaceVisible = false

        clearFindRevealIfNeeded(preservingSelection: savedSelection)
        textView.findHighlightRanges = ([], nil)
        if mode == .lists { textView.listsTable.refreshVisibleRows() }

        if scrollView.isFindBarVisible {
            scrollView.isFindBarVisible = false
        }
        findBarView?.apply(state: findState, isEditable: isEditable)
        onFindStateChange?(findState)

        if let window = view.window {
            window.makeFirstResponder(activeEditorResponder)
        }
    }

    private func scheduleOrRunFindSearch(anchorToSelection: Bool, revealMatch: Bool) {
        findDebounceTask?.cancel()
        findDebounceTask = nil
        if text.utf8.count > Self.largeDocumentFindDebounceThreshold {
            findDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: Self.findDebounceDelay)
                guard let self, !Task.isCancelled, self.findState.isVisible else { return }
                self.findDebounceTask = nil
                self.runFindSearch(anchorToSelection: anchorToSelection, revealMatch: revealMatch, announceResult: false)
            }
        } else {
            runFindSearch(anchorToSelection: anchorToSelection, revealMatch: revealMatch, announceResult: false)
        }
    }

    private func runFindSearch(anchorToSelection: Bool, revealMatch: Bool, announceResult: Bool) {
        let source = text
        let query = findState.query
        guard !query.isEmpty else {
            findController.invalidate()
            clearFindRevealIfNeeded(preservingSelection: currentFindSourceSelection())
            syncFindStateAndHighlights()
            return
        }

        findSearchCount += 1
        findController.search(
            for: query,
            in: source,
            options: findState.options,
            searchRange: currentFindSearchRange(in: source)
        )

        if findController.matches.isEmpty {
            clearFindRevealIfNeeded(preservingSelection: currentFindSourceSelection())
            syncFindStateAndHighlights()
            if announceResult { findBarView?.announce("No results") }
            return
        }

        let currentSel = currentFindSourceSelection()
        if let exact = findController.matchIndex(forSelection: currentSel) {
            findController.selectMatch(at: exact)
        } else if anchorToSelection {
            let anchor = findController.firstMatchIndex(atOrAfter: currentSel.location) ?? 0
            findController.selectMatch(at: anchor)
        } else {
            findController.selectMatch(at: nil)
        }

        if revealMatch, findController.activeMatchIndex != nil {
            revealActiveMatch(keepFindFocus: findState.isVisible)
        }
        syncFindStateAndHighlights()

        if announceResult, let idx = findController.activeMatchIndex {
            findBarView?.announce("\(idx + 1) of \(findController.matches.count)")
        }
    }

    private func navigateFind(forward: Bool) {
        if findDebounceTask != nil {
            findDebounceTask?.cancel()
            findDebounceTask = nil
        }

        var query = findState.query
        if query.isEmpty, let pasteboard = NSPasteboard(name: findPasteboardName).string(forType: .string), !pasteboard.isEmpty {
            query = pasteboard
            findState.query = query
        }
        guard !query.isEmpty else { return }

        let source = text
        // Re-search if closed (stale) or if query/options changed.
        if !findState.isVisible || findController.query != query || findController.options != findState.options {
            findSearchCount += 1
            findController.search(
                for: query,
                in: source,
                options: findState.options,
                searchRange: currentFindSearchRange(in: source)
            )
            findController.selectMatch(at: nil)
        }

        guard !findController.matches.isEmpty else {
            syncFindStateAndHighlights()
            findBarView?.announce("No results")
            return
        }

        var wrapped = false
        let currentSel = currentFindSourceSelection()
        if let active = findController.activeMatchIndex,
           findController.matches.indices.contains(active) {
            wrapped = forward ? findController.next() : findController.previous()
        } else if forward {
            let target = findController.firstMatchIndex(atOrAfter: NSMaxRange(currentSel)) ?? 0
            wrapped = findController.matches[target].location < NSMaxRange(currentSel)
            findController.selectMatch(at: target)
        } else {
            let target = findController.previousMatchIndex(before: currentSel.location) ?? (findController.matches.count - 1)
            wrapped = findController.matches[target].location >= currentSel.location
            findController.selectMatch(at: target)
        }

        revealActiveMatch(keepFindFocus: findState.isVisible)
        syncFindStateAndHighlights()

        if let idx = findController.activeMatchIndex {
            let total = findController.matches.count
            if wrapped {
                let edge = forward ? "first" : "last"
                findBarView?.announce("Wrapped to \(edge) match, \(idx + 1) of \(total)")
            } else {
                findBarView?.announce("\(idx + 1) of \(total)")
            }
        }
    }

    private func revealActiveMatch(keepFindFocus: Bool) {
        guard let match = findController.activeMatchRange else { return }
        let source = text
        isUpdatingFindSelection = true
        defer { isUpdatingFindSelection = false }

        if mode == .lists {
            let doc = listDocument(for: source)
            let row = doc.row(atSourceLocation: match.location) ?? 0
            selectListsSource(at: match.location, editing: false, focusEditor: !keepFindFocus)
            textView.listsTable.scrollRowToVisible(row)
            return
        }

        if mode == .render {
            ensureRenderVisibility(for: match, in: source)
            let clamped = displayRange(fromSource: match)
            textView.setSelectedRange(clamped)
            textView.scrollRangeToVisible(clamped)
            reportCaretPosition()
            return
        }

        // Text & Highlight modes (1:1 source coordinates)
        let maxLen = textView.string.utf16.count
        let start = min(max(0, match.location), maxLen)
        let end = min(max(start, NSMaxRange(match)), maxLen)
        let clamped = NSRange(location: start, length: end - start)
        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
        reportCaretPosition()
    }

    /// Reveals the enclosing raw Markdown block in Render mode only when `match`
    /// overlaps hidden/stripped syntax (`**`, link URLs, images, etc.).
    private func ensureRenderVisibility(for match: NSRange, in source: String) {
        guard mode == .render, !showSyntaxForActiveBlock else {
            findRevealBlockRange = nil
            return
        }

        if let existing = findRevealBlockRange {
            let stillInside = match.location >= existing.location && NSMaxRange(match) <= NSMaxRange(existing)
            if !stillInside {
                // Moved out of the previously revealed block — restore formatted view first.
                findRevealBlockRange = nil
                isBatchEditing = true
                expansionSelection = match
                activeEditingBlockRange = currentEditingBlock(in: source, at: match.location)
                reRender(source: source, notifyChange: false)
                isBatchEditing = false
            }
        }

        if findRevealBlockRange == nil, currentPositionMap?.intersectsHiddenSyntax(match) == true {
            let block = revealBlockRange(for: match, in: source)
            findRevealBlockRange = block
            headingReveal = nil  // One block shows raw at a time.
            isBatchEditing = true
            expansionSelection = match
            activeEditingBlockRange = block
            reRender(source: source, notifyChange: false)
            isBatchEditing = false
        }
    }

    private func revealBlockRange(for match: NSRange, in source: String) -> NSRange {
        if let block = currentEditingBlock(in: source, at: match.location),
           match.location >= block.location && NSMaxRange(match) <= NSMaxRange(block) {
            return block
        }
        let ns = source as NSString
        return ns.lineRange(for: match)
    }

    private func clearFindRevealIfNeeded(preservingSelection selection: NSRange) {
        guard mode == .render, findRevealBlockRange != nil else {
            findRevealBlockRange = nil
            return
        }
        findRevealBlockRange = nil
        let source = text
        isBatchEditing = true
        expansionSelection = selection
        activeEditingBlockRange = currentEditingBlock(in: source, at: selection.location)
        reRender(source: source, notifyChange: false)
        textView.setSelectedRange(displayRange(fromSource: selection))
        isBatchEditing = false
    }

    private func applySourceSelectionWithoutFocus(_ selection: NSRange) {
        isUpdatingFindSelection = true
        defer { isUpdatingFindSelection = false }
        if mode == .lists {
            selectListsSource(at: selection.location, editing: false, focusEditor: false)
            return
        }
        let clamped = mode.usesRenderedText ? displayRange(fromSource: selection) : clampedDisplayRange(selection)
        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
        reportCaretPosition()
    }

    private func displayRange(fromSource sourceRange: NSRange) -> NSRange {
        let maxLen = textView.string.utf16.count
        let start = min(max(0, renderedPosition(fromSource: sourceRange.location)), maxLen)
        let end = min(max(start, renderedPosition(fromSource: NSMaxRange(sourceRange))), maxLen)
        return NSRange(location: start, length: end - start)
    }

    private func clampedDisplayRange(_ range: NSRange) -> NSRange {
        let maxLen = textView.string.utf16.count
        let start = min(max(0, range.location), maxLen)
        let end = min(max(start, NSMaxRange(range)), maxLen)
        return NSRange(location: start, length: end - start)
    }

    private func applyFindReplacePlan(_ plan: FindReplacePlan, actionName: String) -> Bool {
        let before = text
        let after = plan.result
        guard !MarkdownEditing.sameText(before, after) else { return false }

        let previousSelection = currentFindSourceSelection()
        let singleEdit: (range: NSRange, replacement: String)? = plan.edits.count == 1
            ? (plan.edits[0].range, plan.edits[0].replacement)
            : nil

        isApplyingFindReplace = true
        defer { isApplyingFindReplace = false }

        textView.breakUndoCoalescing()
        let undo = textView.undoManager
        undo?.beginUndoGrouping()

        if mode == .lists {
            applyListsSource(after, selection: plan.selectionAfter.location, edit: singleEdit)
        } else {
            applyFormattingSource(after, selection: plan.selectionAfter, edit: singleEdit)
        }

        if legacyFullPaths {
            registerFormattingUndo(before, replacing: after, selection: previousSelection, name: actionName)
        } else if let step = SourceUndoStep(reverting: plan.edits.map { ($0.range, $0.replacement) }, in: before) {
            registerFormattingUndo(step, selection: previousSelection, name: actionName)
        }

        undo?.endUndoGrouping()
        return true
    }

    private func currentFindSearchRange(in source: String) -> NSRange {
        let total = (source as NSString).length
        let hidden = (mode == .render) ? min(hiddenFrontmatterLength, total) : 0
        return NSRange(location: hidden, length: max(0, total - hidden))
    }

    private func currentFindSourceSelection() -> NSRange {
        guard let textView else { return NSRange(location: 0, length: 0) }
        if mode == .lists, !textView.listsEditing {
            let doc = listDocument(for: text)
            if doc.rows.indices.contains(textView.selectedListRow) {
                return NSRange(location: doc.rows[textView.selectedListRow].range.location, length: 0)
            }
        }
        return mode.usesRenderedText ? sourceRange(fromRendered: textView.selectedRange()) : textView.selectedRange()
    }

    private func syncFindStateAndHighlights() {
        let isComposing = textView?.hasMarkedText() == true
        let activeIdx = findController.activeMatchIndex
        findState.matchCount = findController.matches.count
        findState.currentMatchIndex = activeIdx
        findState.canReplace = isEditable && !isComposing && activeIdx != nil
        findState.canReplaceAll = isEditable && !isComposing && !findController.matches.isEmpty

        if findState.isVisible && !findController.matches.isEmpty {
            let displayAll: [NSRange]
            let displayCurrent: NSRange?
            if mode.usesRenderedText {
                displayAll = findController.matches.compactMap { match in
                    let r = displayRange(fromSource: match)
                    return r.length > 0 ? r : nil
                }
                if let current = findController.activeMatchRange {
                    let r = displayRange(fromSource: current)
                    displayCurrent = r.length > 0 ? r : nil
                } else {
                    displayCurrent = nil
                }
            } else {
                displayAll = findController.matches.compactMap { match in
                    let r = clampedDisplayRange(match)
                    return r.length > 0 ? r : nil
                }
                if let current = findController.activeMatchRange {
                    let r = clampedDisplayRange(current)
                    displayCurrent = r.length > 0 ? r : nil
                } else {
                    displayCurrent = nil
                }
            }
            textView.findHighlightRanges = (displayAll, displayCurrent)
        } else {
            textView.findHighlightRanges = ([], nil)
        }

        if mode == .lists {
            textView.listsTable.refreshVisibleRows()
        }

        findBarView?.apply(state: findState, isEditable: isEditable)
        onFindStateChange?(findState)
    }

    private func writeFindPasteboard(_ value: String) {
        let board = NSPasteboard(name: findPasteboardName)
        board.clearContents()
        board.setString(value, forType: .string)
    }
}
#endif
