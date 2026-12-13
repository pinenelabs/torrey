//
//  MacEditorViewController+HighlightSplices.swift
//  TorreyEditor
//
//  Incremental Text/Highlight splices, provisional large-document passes, and cache purge.
//

#if os(macOS)
import AppKit
import Torrey

extension MacEditorViewController {

    // MARK: - Text and Highlight splices

    /// What a Text or Highlight full pass's styling depends on besides the
    /// source: a presentation styled under another key is not used.
    struct HighlightStylingKey: Equatable {
        let mode: EditorMode
        let fontSize: CGFloat
        let fontFamily: FontFamily
        let monospaceFontFamily: FontFamily?
        let theme: MarkdownTheme
        let lineSpacing: CGFloat
        let paragraphSpacing: CGFloat
        var collapseHeaderSpacingAfterBlankLine = true
        let headerSpacing: CGFloat
        let largerHeadings: Bool
        let recognizesFrontmatter: Bool
        let recognizesWikiLinks: Bool
        let recognizesObsidianEmbeds: Bool
        let recognizesFootnotes: Bool
        /// Colors given an alpha resolve in the current drawing appearance as they are made.
        let appearance: NSAppearance.Name
    }

    private func highlightStylingKey() -> HighlightStylingKey {
        HighlightStylingKey(mode: mode, fontSize: fontSize, fontFamily: fontFamily, monospaceFontFamily: monospaceFontFamily,
                            theme: markdownTheme, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing,
                            collapseHeaderSpacingAfterBlankLine: collapseHeaderSpacingAfterBlankLine, headerSpacing: headerSpacing, largerHeadings: mode == .highlight && highlightHeaderSizes,
                            recognizesFrontmatter: recognizesFrontmatter,
                            recognizesWikiLinks: recognizesWikiLinks,
                            recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                            recognizesFootnotes: recognizesFootnotes,
                            appearance: NSAppearance.currentDrawing().name)
    }

    private var highlightStyling: HighlightPresentation.Styling {
        mode == .text ? .text(baseAttributes: textBaseAttributes()) : .highlight(largerHeadings: highlightHeaderSizes)
    }

    /// Keeps the presentation a Text or Highlight full pass just built (nil
    /// when splices are off), as describing the storage now.
    func adoptHighlightPresentation(_ presentation: HighlightPresentation?) {
        cancelHighlightStyling()
        highlightProvisional = nil
        guard var presentation, let textView else {
            highlightPresentation = nil
            return
        }
        presentation.allowsLineStructureChanges = highlightLineStructureSplices
        highlightPresentation = presentation
        highlightPresentationKey = highlightStylingKey()
        highlightPresentationRevision = textView.storageEditRevision
    }

    /// A committed composition in Text or Highlight: the storage already
    /// shows the change, and showed `previous` when the composition began, at
    /// storage revision `revision`; only the composition edited it since.
    struct ComposedChange {
        let previous: String
        let revision: Int
    }

    /// Whether the presentation describes the storage exactly, styled under
    /// `key` (as of storage revision `revision`, by default the current one).
    private func highlightPresentationIsCurrent(_ key: HighlightStylingKey, at revision: Int? = nil) -> Bool {
        guard let presentation = highlightPresentation, presentation.isExact else { return false }
        guard highlightPresentationKey == key, highlightPresentationRevision == (revision ?? textView.storageEditRevision) else {
            highlightPresentation?.isExact = false
            return false
        }
        return true
    }

    /// Text and Highlight: applies `change` (nil when the storage already
    /// shows `source`) without a full pass when possible: by a window splice,
    /// or for a large document provisionally.
    /// `composed`: the storage already shows a committed composition's
    /// `change`. Returns false, having changed nothing, when a full pass must run.
    func restyleIncrementally(_ change: (range: NSRange, replacement: String)?, source: String,
                                      composed: ComposedChange? = nil) -> Bool {
        guard highlightSplicesEnabled, !legacyFullPaths, mode == .text || mode == .highlight, !textView.hasMarkedText(),
              composed == nil || change != nil else { return false }
        let key = highlightStylingKey()
        if highlightProvisional == nil {
            if let change {
                if spliceHighlight(change, source: source, key: key, composed: composed) { return true }
            } else if highlightPresentationIsCurrent(key) {
                // Nothing changed, and the styling is a full pass's already.
                rememberStorageText(source)
                return true
            }
        }
        guard let storage = textView.textStorage, storage.length >= highlightProvisionalThreshold else { return false }
        return restyleProvisionally(change, source: source, key: key, composed: composed)
    }

    /// Replaces the window around `change` with the window restyled (one
    /// storage edit carrying both), keeping the presentation exact. False
    /// when the presentation declines it (or none describes the storage);
    /// nothing has changed then.
    private func spliceHighlight(_ change: (range: NSRange, replacement: String), source: String, key: HighlightStylingKey,
                                 composed: ComposedChange?) -> Bool {
        guard highlightPresentation != nil else { return false }
        guard highlightPresentationIsCurrent(key, at: composed?.revision) else {
            highlightDeclines[.notExact, default: 0] += 1
            return false
        }
        // The shown tokens share the presentation's: let them change in place.
        if mode == .highlight { currentHighlightTokens = [] }
        let splice: HighlightPresentation.Splice
        do {
            splice = try highlightPresentation!.edit(change.range, replacement: change.replacement, newSource: source,
                                                     styling: highlightStyling, styler: styler, tokenizer: tokenizer)
        } catch {
            highlightDeclines[error, default: 0] += 1
            if mode == .highlight { currentHighlightTokens = highlightPresentation!.tokens }
            return false
        }
        // A pending debounced pass would apply stale tokens.
        cancelDebouncedHighlight()
        editingStorage(toShow: source) { replaceStorageWindow(splice, change: change, showingChange: composed != nil) }
        let presentation = highlightPresentation!
        if mode == .highlight {
            let panels = presentation.tokens.codeBlockPanels(in: source)
            if textView.codeBlockPanels != panels { textView.codeBlockPanels = panels }
            syncTrailingCodeBlockTypingAttributes(invalidateTrailingLayout: true)
            currentHighlightTokens = presentation.tokens
            lastStyledRange = nil
        }
        highlightPresentationRevision = textView.storageEditRevision
        highlightSpliceCount += 1
        return true
    }

    /// Replaces a splice's old window in the storage with its styled new one,
    /// keeping the viewport through Highlight's window replacement. Text
    /// applies only the character edit and differing window attributes, as
    /// its full pass does, without suppressing synchronous caret follow.
    /// `showingChange`: the storage already shows the splice's change (a
    /// committed composition), so its window there is the new one's length.
    private func replaceStorageWindow(_ splice: HighlightPresentation.Splice,
                                      change: (range: NSRange, replacement: String), showingChange: Bool = false) {
        guard let storage = textView.textStorage else { return }
        var replaced = splice.replacedRange
        let delta = showingChange ? 0 : splice.sourceDelta
        if showingChange { replaced.length += splice.sourceDelta }
        let start = ContinuousClock.now
        defer {
            // TextKit shifts every text element it cached after the edit:
            // once that is slow, purge them when changes stop.
            if storage.length >= highlightProvisionalThreshold,
               elementCachePurgeTask != nil || ContinuousClock.now - start > elementCachePurgeTrigger {
                scheduleElementCachePurge()
            }
        }
        if mode == .text {
            storage.beginEditing()
            if !showingChange { storage.replaceCharacters(in: change.range, with: change.replacement) }
            var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
            splice.replacement.enumerateAttributes(in: NSRange(location: 0, length: splice.replacement.length)) { desired, localRange, _ in
                let placed = NSRange(location: splice.window.location + localRange.location, length: localRange.length)
                storage.enumerateAttributes(in: placed) { existing, range, _ in
                    if !NSDictionary(dictionary: existing).isEqual(NSDictionary(dictionary: desired)) {
                        updates.append((range, desired))
                    }
                }
            }
            for (range, attributes) in updates { storage.setAttributes(attributes, range: range) }
            storage.endEditing()
            return
        }
        // The text after the window moves by the change in length; the text
        // before it stays (the anchor keeps its offset without a whole-text copy).
        let mapping = MacEditorTextView.ViewportMapping(toSource: { $0 },
                                                        fromSource: { $0 >= NSMaxRange(replaced) ? $0 + delta : $0 })
        textView.performWithoutScrolling(mapping: mapping) {
            storage.replaceCharacters(in: replaced, with: splice.replacement)
        }
    }

    /// Purges the storage's text elements once `elementCachePurgeDelay`
    /// passes without another splice (each reschedules).
    func scheduleElementCachePurge() {
        elementCachePurgeTask?.cancel()
        guard let delay = elementCachePurgeDelay else { return }
        elementCachePurgeTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.elementCachePurgeTask = nil
            // Main-actor tasks also run inside a mouse-tracking loop: never
            // rewrite the storage under a drag; try again once it ends.
            if self.textView.isTrackingPointer {
                self.scheduleElementCachePurge()
                return
            }
            if self.purgeTextElementCache() != nil { self.elementCachePurgeCount += 1 }
        }
    }

    // MARK: Provisional large documents

    /// Applies a change the splice declined to a large document at once: the
    /// window around it restyled on its own, everything else kept, and a full
    /// pass scheduled off the main actor. False (nothing changed) for a
    /// document whose font fallback depends on the fixing order (U+FE0E),
    /// which keeps the synchronous full pass.
    private func restyleProvisionally(_ change: (range: NSRange, replacement: String)?, source: String, key: HighlightStylingKey,
                                      composed: ComposedChange?) -> Bool {
        // The source the change applies to, and the storage revision a state must match.
        let shown = composed?.previous ?? storageText
        let revision = composed?.revision ?? textView.storageEditRevision
        let entering = highlightProvisional == nil || highlightProvisionalKey != key
        let outsideEdit = !entering && (highlightProvisionalStorageRevision != revision
                                        || highlightProvisional!.source.utf8.count != shown.utf8.count)
        // A composition's change applies only to a state current when it began.
        if composed != nil, entering ? !highlightPresentationIsCurrent(key, at: revision) : outsideEdit { return false }
        // U+FE0E's font fallback depends on the order the storage fixes
        // attributes in; such documents keep the synchronous full pass.
        if entering || outsideEdit, Self.containsTextVariationSelector(shown) { return false }
        if let change, Self.containsTextVariationSelector(change.replacement) { return false }
        if entering {
            if highlightPresentationIsCurrent(key, at: revision), let presentation = highlightPresentation.take() {
                highlightProvisional = HighlightProvisionalState(exact: presentation)
            } else {
                highlightProvisional = HighlightProvisionalState(source: shown, tokens: mode == .highlight ? currentHighlightTokens : [],
                                                                 codeBlockRanges: textView.codeBlockRanges,
                                                                 recognizesFrontmatter: recognizesFrontmatter,
                                                                 recognizesWikiLinks: recognizesWikiLinks,
                                                                 recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            }
            highlightProvisionalKey = key
        } else if outsideEdit {
            // Something else edited the storage (a composition, say).
            highlightProvisional!.markUnknown(source: shown)
        }
        highlightPresentation = nil
        if let change {
            if mode == .highlight { currentHighlightTokens = [] }
            let splice = highlightProvisional!.edit(change.range, replacement: change.replacement, newSource: source,
                                                   styling: highlightStyling, styler: styler, tokenizer: tokenizer)
            cancelDebouncedHighlight()
            editingStorage(toShow: source) { replaceStorageWindow(splice, change: change, showingChange: composed != nil) }
        }
        rememberStorageText(source)
        let provisional = highlightProvisional!
        if mode == .highlight {
            let panels = provisional.tokens.codeBlockPanels(in: source)
            if textView.codeBlockPanels != panels { textView.codeBlockPanels = panels }
            syncTrailingCodeBlockTypingAttributes(invalidateTrailingLayout: true)
            currentHighlightTokens = provisional.tokens
            lastStyledRange = nil
        }
        highlightProvisionalStorageRevision = textView.storageEditRevision
        highlightStyleRevision &+= 1
        highlightProvisionalCount += 1
        scheduleHighlightStyle(after: highlightStyleDebounce)
        return true
    }

    /// Replaces the storage's contents with themselves (delete, then insert),
    /// keeping the selection, the viewport and the Text, Highlight or Render state.
    /// TextKit then forgets the text elements it cached: once the whole
    /// document was laid out (a scroll-through), every length-changing edit
    /// shifts every cached element after it, ~55 ms near the
    /// top of 2 MB. Returns how long it took; nil when it did nothing
    /// (another mode, a composition, a document with U+FE0E, whose fixed
    /// fonts could differ, a pointer tracking a selection).
    @discardableResult
    func purgeTextElementCache() -> Duration? {
        let rendering = mode == .render
        guard mode == .text || mode == .highlight || rendering, let storage = textView.textStorage, storage.length > 0, !textView.hasMarkedText(),
              !textView.isChangingTextComposition, !textView.inLiveResize, !textView.hasLiveResizeScrollAnchor,
              !textView.isTrackingPointer,
              !Self.containsTextVariationSelector(rendering ? originalTextBeforeRender ?? "" : storageText) else { return nil }
        let start = ContinuousClock.now
        let presentationCurrent = !rendering && highlightPresentationIsCurrent(highlightStylingKey())
        let provisionalCurrent = !rendering && highlightProvisional != nil && highlightProvisionalStorageRevision == textView.storageEditRevision
        let renderCurrent = rendering && renderPresentationIsCurrent()
        let source = rendering ? "" : storageText
        let contents = NSAttributedString(attributedString: storage)
        let selection = textView.selectedRanges
        // The caret's source position is unchanged: nothing to report.
        caretReportDeferrals += 1
        defer { caretReportDeferrals -= 1 }
        isBatchEditing = true
        let purge = {
            self.textView.performWithoutScrolling(mapping: MacEditorTextView.ViewportMapping(toSource: { $0 }, fromSource: { $0 })) {
                storage.beginEditing()
                storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
                storage.insert(contents, at: 0)
                storage.endEditing()
            }
        }
        if rendering { purge() } else { editingStorage(toShow: source, purge) }
        textView.selectedRanges = selection
        isBatchEditing = false
        // The same characters and attributes: whatever described them still does.
        if presentationCurrent { highlightPresentationRevision = textView.storageEditRevision }
        if provisionalCurrent { highlightProvisionalStorageRevision = textView.storageEditRevision }
        if renderCurrent { renderPresentationRevision = textView.storageEditRevision }
        return ContinuousClock.now - start
    }

    /// Whether `text` holds U+FE0E (VARIATION SELECTOR-15): a scan of its
    /// UTF-8 bytes for EF B8 8E, without bridging (~0.1 ms at 2 MB).
    static func containsTextVariationSelector(_ text: String) -> Bool {
        let found = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            var index = 0
            while index + 2 < bytes.count {
                guard let hit = memchr(base + index, 0xEF, bytes.count - index - 2) else { return false }
                let offset = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                if bytes[offset + 1] == 0xB8, bytes[offset + 2] == 0x8E { return true }
                index = offset + 1
            }
            return false
        }
        return found ?? text.unicodeScalars.contains("\u{FE0E}")
    }

    /// Whether the Text or Highlight state is provisional, waiting for a full pass (tests).
    var highlightIsProvisional: Bool { highlightProvisional != nil }

    /// Schedules the full pass that replaces the provisional state, made off
    /// the main actor once `delay` passes without another change (each change
    /// schedules again). One runs at a time: a new one waits for any it
    /// cancels. A pass over an older state is dropped.
    private func scheduleHighlightStyle(after delay: Duration) {
        let previous = highlightStyleTask
        previous?.cancel()
        highlightStyleTaskID &+= 1
        let id = highlightStyleTaskID
        highlightStyleTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            await previous?.value
            if !Task.isCancelled { await self?.styleHighlightInFull() }
            if let self, self.highlightStyleTaskID == id { self.highlightStyleTask = nil }
        }
    }

    /// Stops any scheduled full pass (the running one stays referenced: the next waits for it).
    func cancelHighlightStyling() {
        highlightStyleTask?.cancel()
    }

    /// Everything a full pass over the provisional state reads, or nil when there is none.
    private func highlightStyleRequest() -> MacHighlightFullStyle.Request? {
        guard mode == .text || mode == .highlight, let state = highlightProvisional, highlightProvisionalKey == highlightStylingKey() else { return nil }
        return .init(state: state, textMode: mode == .text, fontSize: fontSize, fontFamily: fontFamily,
                     monospaceFontFamily: monospaceFontFamily,
                     monoCharWidth: styler.measureMonoCharWidth(),
                     style: styler.style, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, collapseHeaderSpacingAfterBlankLine: collapseHeaderSpacingAfterBlankLine, headerSpacing: headerSpacing,
                     largerHeadings: highlightHeaderSizes,
                     // What a pass made here would resolve colors in, read on this thread.
                     appearance: .init(value: NSAppearance.currentDrawing()), revision: highlightStyleRevision, recognizesFootnotes: recognizesFootnotes)
    }

    /// Styles the provisional state in full off the main actor and installs the result.
    private func styleHighlightInFull() async {
        guard let request = highlightStyleRequest() else { return }
        let result = await MacHighlightFullStyle.style(request)
        // Main-actor tasks also run inside a mouse-tracking loop: never
        // rewrite the storage under a drag. Wait for it to end, keeping the
        // pass (a new change cancels this task and schedules another).
        while textView.isTrackingPointer, !Task.isCancelled {
            try? await Task.sleep(for: highlightStyleDebounce)
        }
        guard !Task.isCancelled, result.revision == highlightStyleRevision, highlightProvisional != nil,
              highlightProvisionalKey == highlightStylingKey() else {
            highlightDroppedStyleCount += 1
            return
        }
        // Never under an open composition: try again once it settles.
        guard !textView.hasMarkedText(), !textView.isChangingTextComposition else {
            scheduleHighlightStyle(after: highlightStyleDebounce)
            return
        }
        // Something else edited the storage meanwhile: install everywhere, later.
        guard highlightProvisionalStorageRevision == textView.storageEditRevision else {
            highlightProvisional?.markUnknown(source: storageText)
            // The retry describes this storage revision, not the stale one
            // that just failed. Any further edit will invalidate it again.
            highlightProvisionalStorageRevision = textView.storageEditRevision
            highlightStyleRevision &+= 1
            highlightDroppedStyleCount += 1
            scheduleHighlightStyle(after: highlightStyleDebounce)
            return
        }
        installHighlightStyle(result)
    }

    /// Replaces the storage's attributes with the full pass's where they can
    /// differ (its whole paragraphs, `HighlightProvisionalState.installRanges`),
    /// by delete-then-insert of the same characters, keeping the selection
    /// and the viewport; then keeps the pass's exact presentation.
    private func installHighlightStyle(_ result: MacHighlightFullStyle.Result) {
        guard let storage = textView.textStorage, result.styled.length == storage.length else { return }
        let start = ContinuousClock.now
        let whole = NSRange(location: 0, length: storage.length)
        var ranges = result.installRanges ?? [whole]
        if ranges.reduce(0, { $0 + $1.length }) * 2 > whole.length { ranges = [whole] }
        let selection = textView.selectedRanges
        // The caret's source position is unchanged: nothing to report.
        caretReportDeferrals += 1
        defer { caretReportDeferrals -= 1 }
        isBatchEditing = true
        editingStorage(toShow: result.presentation.source) {
            textView.performWithoutScrolling(mapping: MacEditorTextView.ViewportMapping(toSource: { $0 }, fromSource: { $0 })) {
                storage.beginEditing()
                for range in ranges.reversed() where range.length > 0 {
                    MacListsRenderer.replace(range, of: storage,
                                             with: range == whole ? result.styled : result.styled.attributedSubstring(from: range))
                }
                storage.endEditing()
            }
        }
        textView.selectedRanges = selection
        isBatchEditing = false
        if mode == .highlight {
            currentHighlightTokens = result.tokens
            textView.codeBlockPanels = result.tokens.codeBlockPanels(in: result.presentation.source)
            syncTrailingCodeBlockTypingAttributes(invalidateTrailingLayout: true)
            lastStyledRange = nil
        }
        adoptHighlightPresentation(result.presentation)
        highlightInstallCount += 1
        lastHighlightInstallLength = ranges.reduce(0) { $0 + $1.length }
        lastHighlightInstallDuration = ContinuousClock.now - start
    }

    /// Waits until no full Text or Highlight pass is scheduled or running (tests).
    func settleHighlightStyling() async {
        while let task = highlightStyleTask { await task.value }
    }

    /// Whether a Text or Highlight presentation describes the storage exactly, so the next change may splice (tests).
    var highlightPresentationIsExact: Bool {
        mode != .render && mode != .lists && highlightPresentationIsCurrent(highlightStylingKey())
    }

    /// The first way the Text or Highlight presentation differs from a full
    /// tokenization of the source (so later splices would behave otherwise),
    /// or nil; nil also without a presentation (tests).
    func highlightPresentationMismatch() -> String? {
        guard let presentation = highlightPresentation else { return nil }
        let source = text
        guard (presentation.source as NSString).isEqual(to: source) else { return "presentation source" }
        let fresh = HighlightPresentation.tokenizing(
            source,
            with: HighlightTokenizer(recognizesWikiLinks: recognizesWikiLinks, recognizesObsidianEmbeds: recognizesObsidianEmbeds, recognizesFootnotes: recognizesFootnotes),
            recognizesFrontmatter: recognizesFrontmatter
        ).presentation
        func key(_ token: Token) -> [Int] {
            [token.range.location, token.range.length, token.prefixLength, token.nestingLevel, "\(token.kind)".hashValue]
        }
        if presentation.tokens.map(key) != fresh.tokens.map(key) {
            return "tokens (\(presentation.tokens.count) vs \(fresh.tokens.count))"
        }
        if presentation.codeBlockRanges != fresh.codeBlockRanges { return "code blocks" }
        if presentation.facts != fresh.facts { return "facts" }
        return nil
    }
}
#endif
