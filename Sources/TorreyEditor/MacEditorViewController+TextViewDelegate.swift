//
//  MacEditorViewController+TextViewDelegate.swift
//  TorreyEditor
//
//  NSTextViewDelegate and NSGestureRecognizerDelegate handling.
//

#if os(macOS)
import AppKit
import Torrey

// MARK: - NSTextViewDelegate

extension MacEditorViewController: NSTextViewDelegate {
    public func textView(_ view: NSTextView, willCheckTextIn range: NSRange, options: [NSSpellChecker.OptionKey: Any] = [:],
                         types checkingTypes: UnsafeMutablePointer<NSTextCheckingTypes>) -> [NSSpellChecker.OptionKey: Any] {
        if mode == .lists, view === textView { checkingTypes.pointee = 0 }
        return options
    }


    public func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        applyTextInput(textView, range: affectedCharRange, replacementString: replacementString)
    }

    /// A space completing a heading marker typed at a line's visible start
    /// sets the line's heading level (`MarkdownEditing.settingHeadingLevel`).
    func typedHeadingMarkerChange(_ display: NSRange, sourceLocation: NSRange, in source: String,
                                  startingAt bodyStart: Int) -> MarkdownEditing.Change? {
        guard display.length == 0, sourceLocation.length == 0, textView.selectedRanges.count == 1 else { return nil }
        let shown = textView.string as NSString
        guard display.location <= shown.length else { return nil }
        let lineStart = shown.lineRange(for: NSRange(location: display.location, length: 0)).location
        guard display.location - lineStart <= 9,
              MarkdownEditing.isTypedHeadingMarker(shown.substring(with: NSRange(location: lineStart, length: display.location - lineStart)))
        else { return nil }
        return MarkdownEditing.settingHeadingLevel(in: source, typingSpaceAt: sourceLocation.location,
                                                   syntaxHidden: rawEditingBlockRange == nil, startingAt: bodyStart)
    }

    /// Start of the Markdown body in `source` when frontmatter is hidden in Render mode.
    private func renderBodyStart(in source: String) -> Int {
        mode == .render && recognizesFrontmatter && frontmatterPresentation != .source
            ? MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0 : 0
    }

    /// Places a collapsed caret at `location` and scrolls it into view.
    private func selectAndScroll(to location: Int) {
        let range = NSRange(location: location, length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
    }

    /// Resolves whether the visible line at `renderedLocation` has right-to-left base
    /// writing direction (honoring an explicit paragraph attribute, else Unicode UAX #9
    /// first strong directional character).
    private func isLineRightToLeft(at renderedLocation: Int, in visible: NSString) -> Bool {
        guard visible.length > 0 else { return false }
        let clamped = min(max(0, renderedLocation), visible.length)
        var lineStart = 0, contentsEnd = 0
        visible.getLineStart(&lineStart, end: nil, contentsEnd: &contentsEnd,
                             for: NSRange(location: clamped, length: 0))
        if lineStart < visible.length,
           let style = textView.textStorage?.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle {
            if style.baseWritingDirection == .rightToLeft { return true }
            if style.baseWritingDirection == .leftToRight { return false }
        }
        guard contentsEnd > lineStart else { return false }
        let line = visible.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        for scalar in line.unicodeScalars {
            let v = scalar.value
            // Strong RTL (Hebrew, Arabic, Syriac, Thaana, NKo, RTL marks, supplementary RTL blocks)
            if (0x0590...0x05FF).contains(v)
                || (0x0600...0x06FF).contains(v)
                || (0x0700...0x08FF).contains(v)
                || (0xFB1D...0xFDFF).contains(v)
                || (0xFE70...0xFEFF).contains(v)
                || (0x10800...0x10FFF).contains(v)
                || (0x1E800...0x1EFFF).contains(v)
                || v == 0x200F || v == 0x202B || v == 0x202E || v == 0x2067 {
                return true
            }
            // Explicit LTR marks or alphabetic/ideographic strong LTR characters
            if v == 0x200E || v == 0x202A || v == 0x202D || v == 0x2066
                || scalar.properties.isAlphabetic || scalar.properties.isIdeographic {
                return false
            }
        }
        return false
    }

    /// CommonMark 4.1 thematic break (`---`, `***`, `___` with 0–3 leading spaces and
    /// optional internal spaces/tabs).
    private static func isThematicBreakLine(_ line: String) -> Bool {
        var leadingSpaces = 0
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == " " {
            leadingSpaces += 1
            idx = line.index(after: idx)
        }
        guard leadingSpaces <= 3, idx < line.endIndex else { return false }
        let marker = line[idx]
        guard marker == "-" || marker == "*" || marker == "_" else { return false }
        var count = 0
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == marker { count += 1 }
            else if ch != " " && ch != "\t" { return false }
            idx = line.index(after: idx)
        }
        return count >= 3
    }

    /// True if `text` contains a pipe character not escaped by an odd number of backslashes.
    private static func containsUnescapedPipe(_ text: String) -> Bool {
        var backslashes = 0
        for ch in text {
            if ch == "\\" {
                backslashes += 1
            } else if ch == "|", backslashes.isMultiple(of: 2) {
                return true
            } else {
                backslashes = 0
            }
        }
        return false
    }

    /// Computes a source edit that inserts typed/composed text or Return on its own line
    /// above or below a rendered horizontal rule, keeping the rule intact.
    private static func horizontalRuleInsertionChange(
        beforeRule: Bool,
        ruleLine: NSRange,
        replacement: String,
        in nsSource: NSString
    ) -> (range: NSRange, replacement: String, cursor: Int) {
        if beforeRule {
            let text = replacement == "\n" ? "\n" : replacement + "\n"
            let cursor = ruleLine.location + (replacement == "\n" ? 0 : replacement.utf16.count)
            return (NSRange(location: ruleLine.location, length: 0), text, cursor)
        }
        let ruleEndsWithBreak = NSMaxRange(ruleLine) > ruleLine.location
            && [10, 13].contains(nsSource.character(at: NSMaxRange(ruleLine) - 1))
        let insertAt = NSMaxRange(ruleLine)
        let range = NSRange(location: insertAt, length: 0)
        if replacement == "\n" {
            return (range, "\n", insertAt + (ruleEndsWithBreak ? 0 : 1))
        }
        if ruleEndsWithBreak {
            return (range, replacement + "\n", insertAt + replacement.utf16.count)
        }
        return (range, "\n" + replacement, insertAt + 1 + replacement.utf16.count)
    }

    /// True when the Markdown block prefix `sourceLineStart ..< sourceLineStart + prefixLength`
    /// is actually hidden/transformed in the current rendered text (not inside a raw block,
    /// HTML comment, visible frontmatter, or literal code).
    private func isSourcePrefixHiddenInRender(at sourceLineStart: Int, prefixLength: Int, in source: String) -> Bool {
        guard mode == .render, prefixLength > 0, let textView, let storage = textView.textStorage else { return false }
        if let raw = rawEditingBlockRange, NSLocationInRange(sourceLineStart, raw) { return false }
        let nsSource = source as NSString
        guard sourceLineStart >= 0, sourceLineStart + prefixLength <= nsSource.length else { return false }

        let renderedStart = renderedPosition(fromSource: sourceLineStart)
        let renderedEnd = renderedPosition(fromSource: sourceLineStart + prefixLength)
        let visible = textView.string as NSString
        guard renderedStart >= 0, renderedEnd >= renderedStart, renderedEnd <= visible.length else { return false }

        let sourcePrefix = nsSource.substring(with: NSRange(location: sourceLineStart, length: prefixLength))
        let renderedPrefix = visible.substring(with: NSRange(location: renderedStart, length: renderedEnd - renderedStart))
        if renderedPrefix != sourcePrefix { return true }

        // List continuations and tab-delimited ordered markers (`1.\tItem`) keep identical
        // UTF-16 characters in rendered text, but carry `headIndent > 0` from `RenderedListLayout`.
        if (sourcePrefix.allSatisfy({ $0 == " " }) || InputRules.fullListPrefixLength(sourcePrefix) > 0),
           renderedStart < storage.length,
           let style = storage.attribute(.paragraphStyle, at: renderedStart, effectiveRange: nil) as? NSParagraphStyle,
           style.headIndent > 0 {
            return true
        }
        return false
    }

    /// Expands a collapsed break deletion across the next line's hidden block prefix only
    /// when that prefix is actually hidden in the current Render presentation.
    private func expandingHiddenBreakDeletion(
        _ range: NSRange,
        in source: String,
        bodyStart: Int
    ) -> NSRange? {
        guard let expanded = MarkdownEditing.expandingDeletedBreakBeforeHiddenPrefix(
            deleting: range, in: source, startingAt: bodyStart
        ) else { return nil }
        let nsSource = source as NSString
        var nextLineStart = 0
        nsSource.getLineStart(nil, end: &nextLineStart, contentsEnd: nil,
                              for: NSRange(location: range.location, length: 0))
        let prefixLength = NSMaxRange(expanded) - nextLineStart
        guard prefixLength > 0,
              isSourcePrefixHiddenInRender(at: nextLineStart, prefixLength: prefixLength, in: source) else {
            return nil
        }
        return expanded
    }

    /// End of the line immediately before `lineStart` (stepping over `\n`, `\r`, or `\r\n`).
    private static func previousLineEnd(before lineStart: Int, in visible: NSString) -> Int {
        var prevEnd = lineStart - 1
        if prevEnd > 0, visible.character(at: prevEnd) == 10, visible.character(at: prevEnd - 1) == 13 {
            prevEnd -= 1
        }
        return prevEnd
    }

    /// Backspace or forward Delete at a collapsed caret on a code line of an
    /// empty fenced block removes the whole block in Render mode. Handled as
    /// the command, since AppKit asks no edit at either end of the text.
    func deleteEmptyCodeBlock(_ command: String) -> Bool {
        guard command == "deleteBackward:" || command == "deleteForward:", mode == .render, isEditable,
              let textView, !textView.hasMarkedText(), textView.selectedRanges.count == 1,
              textView.selectedRange().length == 0 else { return false }
        let source = text
        let bodyStart = renderBodyStart(in: source)
        guard let removal = MarkdownEditing.deletingEmptyCodeBlock(
                in: source, caret: sourcePosition(fromRendered: textView.selectedRange().location),
                fencesShown: rawEditingBlockRange != nil, startingAt: bodyStart),
              removal.range.location >= hiddenFrontmatterLength,
              applyFormattingChange(removal, selection: removal.selectionAfter ?? NSRange(location: removal.range.location, length: 0),
                                    name: "Delete Code Block") else { return false }
        scrollCaretIntoViewAfterEdit()
        return true
    }

    /// Backspace at the visible start of a Render-mode heading with its syntax
    /// hidden reveals the marker without editing the source: the heading's
    /// block shows raw, as with `showSyntaxForActiveBlock`, with the caret
    /// after the hashes. In a revealed marker, deleting the last `#` takes the
    /// white space after it too (`MarkdownEditing.deletingLastHeadingHash`).
    func revealHeadingMarker(_ command: String) -> Bool {
        guard command == "deleteBackward:", mode == .render, isEditable, !showSyntaxForActiveBlock,
              let textView, !textView.hasMarkedText(), textView.selectedRanges.count == 1,
              case let display = textView.selectedRange(), display.length == 0 else { return false }
        if headingReveal != nil {
            guard let change = MarkdownEditing.deletingLastHeadingHash(in: text, caret: sourcePosition(fromRendered: display.location))
            else { return false }
            return applyFormattingChange(change, selection: NSRange(location: change.range.location, length: 0), name: "Heading")
        }
        // Only a heading whose marker is hidden: not one in a block Find shows raw.
        guard let lineStart = headingSourceStarts[display.location],
              rawEditingBlockRange.map({ !NSLocationInRange(lineStart, $0) }) ?? true,
              let caret = MarkdownEditing.headingMarkerEnd(in: text, lineStart: lineStart) else { return false }
        // One block shows raw at a time: the heading's replaces Find's.
        findRevealBlockRange = nil
        headingReveal = (lineStart, text)
        placeRenderCaret(at: caret)
        textView.scrollRangeToVisible(textView.selectedRange())
        refreshFindHighlightsAfterRawBlockChange()
        return true
    }

    /// Rendered prefix geometry for a syntax-hidden list item, task item, or list
    /// continuation line.
    struct RenderedListPrefix {
        let lineStart: Int
        let contentStart: Int
        let isContinuation: Bool
        let leadingSpaces: Int
    }

    /// If `renderedLocation` sits on a rendered (syntax-hidden) list, task, or
    /// list continuation line, returns the rendered line start and the rendered
    /// start of its editable text.
    func renderedListPrefixRange(at renderedLocation: Int) -> RenderedListPrefix? {
        guard mode == .render, !showSyntaxForActiveBlock, let textView, !textView.hasMarkedText(),
              currentPositionMap != nil else { return nil }
        let visible = textView.string as NSString
        guard visible.length > 0, renderedLocation >= 0, renderedLocation <= visible.length else { return nil }
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        visible.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                             for: NSRange(location: renderedLocation, length: 0))

        let source = text
        let nsSource = source as NSString
        let sourceLineStart = min(sourcePosition(fromRendered: lineStart), nsSource.length)
        if let raw = rawEditingBlockRange, NSLocationInRange(sourceLineStart, raw) { return nil }
        let bodyStart = renderBodyStart(in: source)
        guard sourceLineStart >= bodyStart,
              !MarkdownEditing.isInsideFence(source, at: sourceLineStart, startingAt: bodyStart) else { return nil }

        var srcStart = 0, srcEnd = 0, srcContentsEnd = 0
        nsSource.getLineStart(&srcStart, end: &srcEnd, contentsEnd: &srcContentsEnd,
                              for: NSRange(location: sourceLineStart, length: 0))
        guard srcStart == sourceLineStart else { return nil }
        let sourceLine = nsSource.substring(with: NSRange(location: srcStart, length: srcContentsEnd - srcStart))
        let prefixLength = InputRules.fullListPrefixLength(sourceLine)
        if prefixLength > 0,
           isSourcePrefixHiddenInRender(at: srcStart, prefixLength: prefixLength, in: source) {
            let contentStart = min(renderedPosition(fromSource: srcStart + prefixLength), contentsEnd)
            guard contentStart > lineStart else { return nil }
            return RenderedListPrefix(lineStart: lineStart, contentStart: contentStart,
                                      isContinuation: false, leadingSpaces: 0)
        }

        // Indented continuation line directly under a rendered list item (leading spaces kerned to textIndent).
        let leadingSpaces = sourceLine.prefix(while: { $0 == " " }).count
        if leadingSpaces > 0, leadingSpaces < sourceLine.utf16.count,
           !sourceLine.dropFirst(leadingSpaces).hasPrefix(">"),
           lineStart < visible.length,
           let style = textView.textStorage?.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle,
           style.headIndent > 0 {
            let contentStart = min(lineStart + leadingSpaces, contentsEnd)
            if contentStart > lineStart {
                return RenderedListPrefix(lineStart: lineStart, contentStart: contentStart,
                                          isContinuation: true, leadingSpaces: leadingSpaces)
            }
        }
        return nil
    }

    /// If `renderedLocation` sits on a rendered (syntax-hidden) horizontal rule
    /// line (`─` with `.renderedHorizontalRule`), returns its rendered line start
    /// and its single caret stop (`lineStart + 1`).
    func renderedHorizontalRuleLine(at renderedLocation: Int) -> (lineStart: Int, caretStop: Int, sourceLineRange: NSRange)? {
        guard mode == .render, !showSyntaxForActiveBlock, let textView, !textView.hasMarkedText(),
              currentPositionMap != nil, let storage = textView.textStorage else { return nil }
        let visible = textView.string as NSString
        guard visible.length > 0, renderedLocation >= 0, renderedLocation <= visible.length else { return nil }
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        visible.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                             for: NSRange(location: renderedLocation, length: 0))
        guard contentsEnd == lineStart + 1, lineStart < storage.length,
              !storage.renderedHorizontalRules(in: NSRange(location: lineStart, length: 1)).isEmpty else {
            return nil
        }
        let source = text
        let nsSource = source as NSString
        let sourceStart = min(sourcePosition(fromRendered: lineStart), nsSource.length)
        if let raw = rawEditingBlockRange, NSLocationInRange(sourceStart, raw) { return nil }
        let sourceLineRange = nsSource.lineRange(for: NSRange(location: sourceStart, length: 0))
        return (lineStart, lineStart + 1, sourceLineRange)
    }

    /// Snaps a collapsed caret out of a rendered list/continuation prefix onto the
    /// start of editable text, or onto the single stop of a rendered horizontal rule.
    func clampCollapsedCaretOutOfRenderedListPrefix() {
        guard mode == .render, !showSyntaxForActiveBlock, let textView, !textView.hasMarkedText(),
              textView.selectedRanges.count == 1 else { return }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return }
        if let prefix = renderedListPrefixRange(at: selection.location),
           selection.location >= prefix.lineStart,
           selection.location < prefix.contentStart {
            selectAndScroll(to: prefix.contentStart)
            return
        }
        if let hr = renderedHorizontalRuleLine(at: selection.location),
           selection.location == hr.lineStart {
            selectAndScroll(to: hr.caretStop)
        }
    }

    /// Removes a rendered horizontal rule line cleanly (including its trailing line
    /// break, or preceding line break at EOF).
    private func deleteHorizontalRuleLine(_ hr: (lineStart: Int, caretStop: Int, sourceLineRange: NSRange)) -> Bool {
        let source = text
        let nsSource = source as NSString
        var deleteRange = hr.sourceLineRange
        guard deleteRange.location >= hiddenFrontmatterLength else { return false }
        // At EOF with no trailing newline, remove the preceding newline if any.
        if NSMaxRange(deleteRange) == nsSource.length, deleteRange.location > hiddenFrontmatterLength {
            var prev = deleteRange.location - 1
            if prev > hiddenFrontmatterLength, nsSource.character(at: prev) == 10, nsSource.character(at: prev - 1) == 13 {
                prev -= 1
            }
            if [10, 13].contains(nsSource.character(at: deleteRange.location - 1)) {
                deleteRange = NSRange(location: prev, length: NSMaxRange(deleteRange) - prev)
            }
        }
        let change = MarkdownEditing.Change(range: deleteRange, replacement: "")
        let nextSel = NSRange(location: deleteRange.location, length: 0)
        guard applyFormattingChange(change, selection: nextSel, name: "Delete Rule") else { return false }
        scrollCaretIntoViewAfterEdit()
        return true
    }

    /// Handles Backspace, Forward Delete, and horizontal caret navigation across
    /// rendered (syntax-hidden) list, continuation, blockquote, and horizontal rule lines.
    func handleRenderedListCommand(_ command: String) -> Bool {
        guard mode == .render, !showSyntaxForActiveBlock, let textView, !textView.hasMarkedText(),
              textView.selectedRanges.count == 1 else { return false }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return false }
        let visible = textView.string as NSString

        switch command {
        case "deleteBackward:":
            return handleRenderedDeleteBackward(at: selection, visible: visible)
        case "deleteForward:":
            return handleRenderedDeleteForward(at: selection, visible: visible)
        case "moveBackward:":
            return handleRenderedMoveBackward(at: selection, visible: visible)
        case "moveForward:":
            return handleRenderedMoveForward(at: selection, visible: visible)
        case "moveWordBackward:":
            return handleRenderedMoveWordBackward(at: selection, visible: visible)
        case "moveLeft:":
            return isLineRightToLeft(at: selection.location, in: visible)
                ? handleRenderedMoveForward(at: selection, visible: visible)
                : handleRenderedMoveBackward(at: selection, visible: visible)
        case "moveRight:":
            return isLineRightToLeft(at: selection.location, in: visible)
                ? handleRenderedMoveBackward(at: selection, visible: visible)
                : handleRenderedMoveForward(at: selection, visible: visible)
        case "moveWordLeft:":
            return isLineRightToLeft(at: selection.location, in: visible)
                ? false
                : handleRenderedMoveWordBackward(at: selection, visible: visible)
        case "moveWordRight:":
            return isLineRightToLeft(at: selection.location, in: visible)
                ? handleRenderedMoveWordBackward(at: selection, visible: visible)
                : false
        default:
            return false
        }
    }

    private func handleRenderedDeleteBackward(at selection: NSRange, visible: NSString) -> Bool {
        guard isEditable else { return false }
        let source = text
        let bodyStart = renderBodyStart(in: source)

        // Horizontal rule: delete the entire divider from either stop.
        if let hr = renderedHorizontalRuleLine(at: selection.location) {
            return deleteHorizontalRuleLine(hr)
        }

        // List, task, or continuation line prefix: dedent until root, then strip marker.
        if let prefix = renderedListPrefixRange(at: selection.location),
           selection.location <= prefix.contentStart {
            let sourceLineStart = sourcePosition(fromRendered: prefix.lineStart)
            guard sourceLineStart >= hiddenFrontmatterLength else { return false }
            if prefix.isContinuation {
                let change = MarkdownEditing.Change(
                    range: NSRange(location: sourceLineStart, length: prefix.leadingSpaces),
                    replacement: ""
                )
                guard applyFormattingChange(change, selection: NSRange(location: sourceLineStart, length: 0),
                                            name: "Outdent") else { return false }
                scrollCaretIntoViewAfterEdit()
                return true
            }
            guard let result = InputRules.handleListPrefixBackspace(in: source, lineStart: sourceLineStart, tabWidth: tabWidth)
            else { return false }
            let caretAfter = result.action.replaceRange.location + result.action.cursorOffset
            let change: MarkdownEditing.Change
            if result.removedOrderedMarker {
                change = InputRules.applyingListMarkerRemovalWithRenumbering(
                    in: source, range: result.action.replaceRange, caret: caretAfter
                )
            } else if result.removedMarker {
                change = MarkdownEditing.Change(
                    range: result.action.replaceRange, replacement: result.action.replacement,
                    selectionAfter: NSRange(location: caretAfter, length: 0)
                )
            } else {
                change = InputRules.applyingListEditWithRenumbering(
                    in: source, range: result.action.replaceRange,
                    replacement: result.action.replacement, caret: caretAfter
                )
            }
            let nextSel = change.selectionAfter ?? NSRange(location: caretAfter, length: 0)
            guard applyFormattingChange(change, selection: nextSel,
                                        name: result.removedMarker ? "Remove List" : "Outdent") else { return false }
            scrollCaretIntoViewAfterEdit()
            return true
        }

        // Line-start Backspace: blockquote un-nesting or horizontal rule directly above.
        var renderedLineStart = 0, renderedContentsEnd = 0
        visible.getLineStart(&renderedLineStart, end: nil, contentsEnd: &renderedContentsEnd,
                             for: NSRange(location: selection.location, length: 0))
        if selection.location == renderedLineStart {
            let nsSource = source as NSString
            let mapped = min(sourcePosition(fromRendered: renderedLineStart), nsSource.length)
            let sourceLineStart = nsSource.lineRange(for: NSRange(location: mapped, length: 0)).location
            let sourceLineEnd = nsSource.lineRange(for: NSRange(location: sourceLineStart, length: 0))
            let sourceLine = nsSource.substring(with: sourceLineEnd)
            let quotePrefixLen = sourceLine.prefix(while: { $0 == ">" || $0 == " " || $0 == "\t" }).utf16.count
            if mapped <= sourceLineStart + quotePrefixLen,
               sourceLineStart >= hiddenFrontmatterLength,
               rawEditingBlockRange.map({ !NSLocationInRange(sourceLineStart, $0) }) ?? true,
               let quoteAction = InputRules.handleBlockquoteBackspace(in: source, lineStart: sourceLineStart, startingAt: bodyStart),
               isSourcePrefixHiddenInRender(at: sourceLineStart, prefixLength: quoteAction.replaceRange.length, in: source) {
                let change = MarkdownEditing.Change(range: quoteAction.replaceRange, replacement: quoteAction.replacement)
                let nextSel = NSRange(location: quoteAction.replaceRange.location + quoteAction.cursorOffset, length: 0)
                guard applyFormattingChange(change, selection: nextSel, name: "Remove Blockquote") else { return false }
                scrollCaretIntoViewAfterEdit()
                return true
            }
            // Non-empty line directly below a horizontal rule: remove the rule cleanly instead of fusing `---Below`.
            if renderedLineStart > 0, renderedContentsEnd > renderedLineStart {
                let prevEnd = Self.previousLineEnd(before: renderedLineStart, in: visible)
                if let prevHR = renderedHorizontalRuleLine(at: prevEnd) {
                    return deleteHorizontalRuleLine(prevHR)
                }
            }
        }
        return false
    }

    private func handleRenderedDeleteForward(at selection: NSRange, visible: NSString) -> Bool {
        guard isEditable else { return false }
        let source = text
        let bodyStart = renderBodyStart(in: source)

        // Forward Delete on a horizontal rule (at either stop) deletes the rule cleanly.
        if let hr = renderedHorizontalRuleLine(at: selection.location),
           selection.location == hr.lineStart || selection.location == hr.caretStop {
            return deleteHorizontalRuleLine(hr)
        }

        // Forward Delete at the end of a line before a hidden block marker, rule, or code fence.
        guard selection.location < visible.length else { return false }
        let ch = visible.character(at: selection.location)
        guard ch == 10 || ch == 13 else { return false }
        var nextLineStart = selection.location + 1
        if ch == 13, nextLineStart < visible.length, visible.character(at: nextLineStart) == 10 {
            nextLineStart += 1
        }

        // Guard hidden code fence boundaries.
        let sourceLineBreak = sourceRange(fromRendered: NSRange(location: selection.location, length: nextLineStart - selection.location))
        if MarkdownEditing.wouldBreakHiddenCodeFence(deleting: sourceLineBreak, in: source,
                                                     rawBlock: rawEditingBlockRange, startingAt: bodyStart) {
            return true
        }

        // Non-empty line before a horizontal rule: delete the rule cleanly instead of fusing `Intro---`.
        let renderedLineStart = visible.lineRange(for: NSRange(location: selection.location, length: 0)).location
        if selection.location > renderedLineStart,
           let nextHR = renderedHorizontalRuleLine(at: nextLineStart) {
            return deleteHorizontalRuleLine(nextHR)
        }

        // Non-empty line before a list, task, heading, blockquote, or list continuation: strip incoming hidden prefix on merge.
        let sourceCaret = sourcePosition(fromRendered: selection.location)
        if rawEditingBlockRange.map({ !NSLocationInRange(sourceCaret, $0) }) ?? true,
           let merge = MarkdownEditing.forwardDeleteAcrossHiddenBlockPrefix(at: sourceCaret, in: source, startingAt: bodyStart),
           merge.range.location >= hiddenFrontmatterLength {
            let nsSource = source as NSString
            var nextSourceLineStart = 0
            nsSource.getLineStart(nil, end: &nextSourceLineStart, contentsEnd: nil,
                                  for: NSRange(location: sourceCaret, length: 0))
            let prefixLength = NSMaxRange(merge.range) - nextSourceLineStart
            guard isSourcePrefixHiddenInRender(at: nextSourceLineStart, prefixLength: prefixLength, in: source) else {
                return false
            }
            let nextSel = merge.selectionAfter ?? NSRange(location: merge.range.location, length: 0)
            guard applyFormattingChange(merge, selection: nextSel, name: "Delete") else { return false }
            scrollCaretIntoViewAfterEdit()
            return true
        }
        return false
    }

    private func handleRenderedMoveBackward(at selection: NSRange, visible: NSString) -> Bool {
        if let hr = renderedHorizontalRuleLine(at: selection.location),
           selection.location <= hr.caretStop {
            let target = hr.lineStart > 0 ? Self.previousLineEnd(before: hr.lineStart, in: visible) : hr.caretStop
            selectAndScroll(to: target)
            return true
        }
        guard let prefix = renderedListPrefixRange(at: selection.location),
              selection.location <= prefix.contentStart else { return false }
        let target = prefix.lineStart > 0 ? Self.previousLineEnd(before: prefix.lineStart, in: visible) : prefix.contentStart
        selectAndScroll(to: target)
        return true
    }

    /// For Option-Left / moveWordBackward at a hidden list prefix or horizontal rule:
    /// positions the caret at the end of the previous line and returns `false` so AppKit's
    /// native word navigation steps to the start of the previous word.
    private func handleRenderedMoveWordBackward(at selection: NSRange, visible: NSString) -> Bool {
        if let hr = renderedHorizontalRuleLine(at: selection.location),
           selection.location <= hr.caretStop {
            guard hr.lineStart > 0 else {
                selectAndScroll(to: hr.caretStop)
                return true
            }
            textView.setSelectedRange(NSRange(location: Self.previousLineEnd(before: hr.lineStart, in: visible), length: 0))
            return false
        }
        guard let prefix = renderedListPrefixRange(at: selection.location),
              selection.location <= prefix.contentStart else { return false }
        guard prefix.lineStart > 0 else {
            selectAndScroll(to: prefix.contentStart)
            return true
        }
        textView.setSelectedRange(NSRange(location: Self.previousLineEnd(before: prefix.lineStart, in: visible), length: 0))
        return false
    }

    private func handleRenderedMoveForward(at selection: NSRange, visible: NSString) -> Bool {
        if let prefix = renderedListPrefixRange(at: selection.location),
           selection.location < prefix.contentStart {
            selectAndScroll(to: prefix.contentStart)
            return true
        }
        if let hr = renderedHorizontalRuleLine(at: selection.location),
           selection.location == hr.lineStart {
            selectAndScroll(to: hr.caretStop)
            return true
        }
        guard selection.location < visible.length else { return false }
        let ch = visible.character(at: selection.location)
        guard ch == 10 || ch == 13 else { return false }
        var nextLineStart = selection.location + 1
        if ch == 13, nextLineStart < visible.length, visible.character(at: nextLineStart) == 10 {
            nextLineStart += 1
        }
        if let nextPrefix = renderedListPrefixRange(at: nextLineStart) {
            selectAndScroll(to: nextPrefix.contentStart)
            return true
        }
        if let nextHR = renderedHorizontalRuleLine(at: nextLineStart) {
            selectAndScroll(to: nextHR.caretStop)
            return true
        }
        return false
    }

    /// Outdents the current list/task item on Shift-Tab (`insertBacktab:`).
    private func outdentListWithShiftTab() -> Bool {
        guard isEditable, mode != .lists, let textView, !textView.hasMarkedText(),
              textView.selectedRanges.count == 1, textView.selectedRange().length == 0 else { return false }
        let source = text
        let bodyStart = renderBodyStart(in: source)
        let sourceCaret = mode.usesRenderedText
            ? sourceRange(fromRendered: textView.selectedRange()).location
            : textView.selectedRange().location

        let ns = source as NSString
        guard sourceCaret >= 0, sourceCaret <= ns.length else { return false }
        var lineStart = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: sourceCaret, length: 0))
        let lineContent = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        guard lineStart >= bodyStart,
              !MarkdownEditing.isInsideFence(source, at: lineStart, startingAt: bodyStart),
              InputRules.fullListPrefixLength(lineContent) > 0 else { return false }

        guard let action = InputRules.handleShiftTab(in: source, range: NSRange(location: sourceCaret, length: 0),
                                                     tabWidth: tabWidth, startingAt: bodyStart) else {
            // Already at root level on a list item: consume Shift-Tab so focus stays in the editor.
            return true
        }
        let nextCaret = max(lineStart, sourceCaret - action.deleteRange.length)
        let change = InputRules.applyingListEditWithRenumbering(
            in: source, range: action.deleteRange, replacement: action.replacement, caret: nextCaret
        )
        let selectionAfter = change.selectionAfter ?? NSRange(location: nextCaret, length: 0)
        if applyFormattingChange(change, selection: selectionAfter, name: "Outdent") {
            scrollCaretIntoViewAfterEdit()
        }
        return true
    }

    private func applyTextInput(_ textView: NSTextView, range affectedCharRange: NSRange,
                                replacementString: String?, softBreak: Bool = false) -> Bool {
        guard isEditable else { return false }
        guard let replacementString else { return true }
        if mode == .render, !textView.hasMarkedText(), guardCollapsedTable(against: self.sourceRange(fromRendered: affectedCharRange)) {
            return false
        }
        if mode.usesRenderedText && replacementString.contains("\u{fffc}") {
            onEditRejected?("This edit contains a rendered attachment. Switch to Text mode to edit the Markdown source.")
            return false
        }
        if self.textView.isChangingTextComposition || (mode == .lists && self.textView.isChangingListComposition) { return true }

        // Source snapshots make Undo independent of the presentation mode. Let
        // native marked-text composition finish before recording its source edit.
        if !mode.usesRenderedText, replacementString == "\t", let context = computeTableContext() {
            navigateTableCell(context: context, forward: true)
            return false
        }
        if mode.usesRenderedText || !textView.hasMarkedText() {
            // Let IME composition proceed normally; we'll handle the committed text
            guard !textView.hasMarkedText() else { return true }

            if editTag(replacing: affectedCharRange, with: replacementString) { return false }
            var source = self.text

            let previousSource = source
            let nsSource = source as NSString

            // Translate rendered edit range to source coordinates
            let wholeNote = wholeNoteSourceRange(affectedCharRange)
            let sourceRange = wholeNote
                ?? self.sourceRange(fromRendered: affectedCharRange, insertingLineBreak: replacementString == "\n")

            // Clamp to valid source bounds
            let clampedLocation = min(sourceRange.location, nsSource.length)
            let clampedLength = min(sourceRange.length, nsSource.length - clampedLocation)
            var clampedRange = NSRange(location: clampedLocation, length: clampedLength)
            // Fence completion and Return share the same Markdown boundary as rendering.
            // Ordinary keystrokes never need to look up the end of the header here.
            lazy var bodyStart = renderBodyStart(in: source)

            // A grid table keeps its structure (see `GridTableEditPolicy`).
            var gridEdit: MarkdownEditing.Change?
            if mode == .render, case let grids = gridTableSourceRanges, !grids.isEmpty {
                let caret = textView.selectedRange()
                var deletion: GridTableEditPolicy.Deletion?
                if replacementString.isEmpty, affectedCharRange.length > 0, caret.length == 0, textView.selectedRanges.count == 1 {
                    if NSMaxRange(affectedCharRange) == caret.location { deletion = .backward }
                    else if affectedCharRange.location == caret.location { deletion = .forward }
                }
                // Backspace after a just-typed, still-hidden trailing space deletes that space.
                if deletion == .backward, let typed = renderedCodeCaret, typed.inGridTable,
                   typed.rendered == caret.location, typed.source > 0, typed.source <= nsSource.length {
                    clampedRange = nsSource.rangeOfComposedCharacterSequence(at: typed.source - 1)
                }
                gridEdit = GridTableEditPolicy.edit(replacing: clampedRange, with: replacementString, deletion: deletion,
                                                    in: source, gridTables: grids,
                                                    recognizesWikiLinks: recognizesWikiLinks,
                                                    recognizesFrontmatter: recognizesFrontmatter)
                if let move = gridEdit, move.range.length == 0, move.replacement.isEmpty {
                    // Structure the user cannot see stays: only the caret moves.
                    let caret = move.selectionAfter?.location ?? move.range.location
                    let target = min(max(0, renderedPosition(fromSource: caret)), textView.string.utf16.count)
                    textView.setSelectedRange(NSRange(location: target, length: 0))
                    // The selection change cleared any remembered caret; this one may share its display position.
                    if sourcePosition(fromRendered: target) != caret { renderedCodeCaret = (caret, target, true) }
                    textView.scrollRangeToVisible(textView.selectedRange())
                    reportCaretPosition()
                    return false
                }
            }

            if mode == .render, replacementString.isEmpty,
               textView.selectedRange().length == 0,
               MarkdownEditing.wouldBreakHiddenCodeFence(deleting: clampedRange, in: source,
                                                         rawBlock: rawEditingBlockRange, startingAt: bodyStart) {
                return false
            }

            // Apply InputRules against source for list/blockquote continuation, indent, outdent
            var editRange = clampedRange
            var editReplacement = replacementString
            var cursorOverride: Int?  // When set, overrides the default cursor calculation
            var editName = "Edit Text"
            let extraLinkRanges = mode == .render ? renderedLinks.map(\.sourceRange) : []
            let syntaxHiddenAtEdit = mode == .render
                && (rawEditingBlockRange.map { !NSLocationInRange(editRange.location, $0) } ?? true)

            if let gridEdit {
                editRange = gridEdit.range
                editReplacement = gridEdit.replacement
                cursorOverride = gridEdit.selectionAfter?.location
                if replacementString.isEmpty, editRange.length > 0, editReplacement.isEmpty,
                   syntaxHiddenAtEdit,
                   let expanded = MarkdownEditing.expandingEmptyInlineWrapperDeletion(
                       deleting: editRange, in: source,
                       recognizesWikiLinks: recognizesWikiLinks,
                       extraLinkRanges: extraLinkRanges,
                       startingAt: bodyStart),
                   !Self.containsUnescapedPipe(nsSource.substring(with: expanded)) {
                    editRange = expanded
                    cursorOverride = expanded.location
                }
                if replacementString == "\n" { editName = "Edit Table" }
            } else if mode == .render, !showSyntaxForActiveBlock, affectedCharRange.length == 0,
                      !replacementString.isEmpty,
                      let hr = renderedHorizontalRuleLine(at: affectedCharRange.location) {
                // Keep a rendered horizontal rule intact: insert typed text or Return on its own line above or below.
                let inserted = Self.horizontalRuleInsertionChange(
                    beforeRule: affectedCharRange.location == hr.lineStart,
                    ruleLine: hr.sourceLineRange,
                    replacement: replacementString,
                    in: nsSource
                )
                editRange = inserted.range
                editReplacement = inserted.replacement
                cursorOverride = inserted.cursor
            } else if replacementString.isEmpty, let deletion = photoDeletionRange(affectedCharRange, source: source) {
                editRange = deletion
            } else if let photoEdit = photoBoundaryEdit(range: affectedCharRange, replacement: replacementString, source: source) {
                editRange = photoEdit.range
                editReplacement = photoEdit.replacement
                cursorOverride = photoEdit.cursor
            } else if mode == .render, inlineTyping.isActive,
                      let styled = inlineTyping.change(in: source, displayRange: affectedCharRange,
                        sourceRange: clampedRange, replacement: replacementString,
                        needsBodySeparator: needsFrontmatterBodySeparator(at: clampedRange.location),
                        showingSyntax: rawEditingBlockRange != nil) {
                editRange = styled.range
                editReplacement = styled.replacement
                cursorOverride = styled.selectionAfter?.location
            } else if mode == .render, replacementString == "`", let fence = MarkdownEditing.completingCodeFence(
                in: source, selection: clampedRange, replacement: replacementString, startingAt: bodyStart
            ) {
                editRange = fence.range
                editReplacement = fence.replacement
                cursorOverride = fence.selectionAfter?.location
                editName = "Insert Code Block"
            } else if mode == .render, replacementString == " ", let heading = typedHeadingMarkerChange(
                affectedCharRange, sourceLocation: clampedRange, in: source, startingAt: bodyStart
            ) {
                editRange = heading.range
                editReplacement = heading.replacement
                cursorOverride = heading.selectionAfter?.location
                editName = "Heading"
            } else if mode == .render, replacementString == "`", let wrap = MarkdownEditing.wrappingLineInCodeFence(
                in: source, selection: clampedRange, replacement: replacementString, startingAt: bodyStart
            ) {
                editRange = wrap.range
                editReplacement = wrap.replacement
                cursorOverride = wrap.selectionAfter?.location
                editName = "Insert Code Block"
            } else if replacementString == "\t" {
                // Tab key → indent list item in source (and renumber ordered lists)
                if let action = InputRules.handleTab(in: source, range: NSRange(location: clampedRange.location, length: 0),
                                                     tabWidth: tabWidth, startingAt: bodyStart) {
                    let caretAfter = action.replaceRange.location + action.cursorOffset
                    let change = InputRules.applyingListEditWithRenumbering(
                        in: source, range: action.replaceRange, replacement: action.replacement, caret: caretAfter
                    )
                    editRange = change.range
                    editReplacement = change.replacement
                    cursorOverride = change.selectionAfter?.location ?? caretAfter
                    editName = "Indent"
                }
            } else if replacementString.isEmpty, clampedRange.length >= 1,
                      textView.selectedRange().length == 0,
                      NSMaxRange(affectedCharRange) == textView.selectedRange().location {
                // A rendered bullet may map one deleted display character to
                // the entire Markdown marker. Test the source caret boundary,
                // while leaving ordinary content deletion at its original range.
                let caret = self.sourceRange(fromRendered: textView.selectedRange()).location
                let backspace = NSRange(location: max(0, caret - 1), length: caret > 0 ? 1 : 0)
                if let action = InputRules.handleBackspace(in: source, range: backspace, tabWidth: tabWidth, startingAt: bodyStart) {
                    let caretAfter = action.replaceRange.location + action.cursorOffset
                    let change = InputRules.applyingListEditWithRenumbering(
                        in: source, range: action.replaceRange, replacement: action.replacement, caret: caretAfter
                    )
                    editRange = change.range
                    editReplacement = change.replacement
                    cursorOverride = change.selectionAfter?.location ?? caretAfter
                    editName = "Outdent"
                } else if syntaxHiddenAtEdit,
                          let expanded = expandingHiddenBreakDeletion(editRange, in: source, bodyStart: bodyStart)
                              ?? MarkdownEditing.expandingEmptyInlineWrapperDeletion(
                                  deleting: editRange, in: source,
                                  recognizesWikiLinks: recognizesWikiLinks,
                                  extraLinkRanges: extraLinkRanges,
                                  startingAt: bodyStart) {
                    editRange = expanded
                }
            } else if replacementString.isEmpty, syntaxHiddenAtEdit,
                      editRange.length > 0,
                      let expanded = (textView.selectedRange().length == 0
                          ? expandingHiddenBreakDeletion(editRange, in: source, bodyStart: bodyStart)
                          : nil)
                          ?? MarkdownEditing.expandingEmptyInlineWrapperDeletion(
                              deleting: editRange, in: source,
                              recognizesWikiLinks: recognizesWikiLinks,
                              extraLinkRanges: extraLinkRanges,
                              startingAt: bodyStart) {
                editRange = expanded
            } else if replacementString == "\n", wholeNote == nil {
                let sourcePos = NSRange(location: clampedRange.location, length: 0)
                if mode == .render, !softBreak,
                   let exit = MarkdownEditing.exitingCodeFence(in: source, selection: clampedRange, startingAt: bodyStart) {
                    editRange = exit.range
                    editReplacement = exit.replacement
                    cursorOverride = exit.selectionAfter?.location
                    editName = "Exit Code Block"
                } else if mode != .lists, let action = InputRules.listReturnEdit(
                    source: source, selection: clampedRange, kind: softBreak ? .softBreak : .paragraph,
                    moveItemAtMarker: true, startingAt: clampedRange.location >= bodyStart ? bodyStart : 0
                ) {
                    editRange = action.replaceRange
                    editReplacement = action.replacement
                    cursorOverride = action.selectionAfter.location
                } else if let action = InputRules.handleBlockquoteReturn(in: source, range: sourcePos) {
                    switch action {
                    case .continueQuote(let prefix):
                        editReplacement = "\n" + prefix
                    case .exitQuote(let lineRange):
                        editRange = lineRange
                        editReplacement = ""
                    }
                } else if let action = InputRules.handleTaskReturn(in: source, range: sourcePos) {
                    switch action {
                    case .continueTask(let prefix):
                        editReplacement = "\n" + prefix
                    case .exitTask(let lineRange):
                        editRange = lineRange
                        editReplacement = ""
                    }
                } else if let (lineContent, lineRange) = getCurrentLine(at: clampedRange.location, in: source) {
                    if let listMarker = detectListMarker(lineContent) {
                        if isEmptyListItem(lineContent) {
                            editRange = lineRange
                            editReplacement = ""
                        } else {
                            editReplacement = "\n" + getNextMarker(from: listMarker)
                        }
                    }
                }
            } else if clampedRange.length > 0,
                      let link = InputRules.linkifyPaste(
                        selection: nsSource.substring(with: clampedRange),
                        pasted: replacementString
                      ) {
                // Paste URL over selection → [selection](url)
                editReplacement = link
            }

            // A deletion never leaves a fenced block without a code line.
            if mode == .render, editReplacement.isEmpty,
               let kept = MarkdownEditing.keepingCodeBlockLine(deleting: editRange, in: source, startingAt: bodyStart) {
                guard kept.length > 0 else { return false }
                editRange = kept
                cursorOverride = kept.location
            }
            // Input rules may widen a deletion, e.g. to a photo's preceding
            // newline. The collapsed header owns its entire closing line.
            if editRange.location < hiddenFrontmatterLength {
                editRange = clampedRange
                editReplacement = replacementString
                cursorOverride = nil
            }
            if !editReplacement.isEmpty, needsFrontmatterBodySeparator(at: editRange.location) {
                editReplacement = "\n" + editReplacement
                cursorOverride = cursorOverride.map { $0 + 1 }
            }
            if let kept = keepingPhotoLines(editRange, editReplacement, in: source) {
                cursorOverride = cursorOverride.map { $0 + kept.leading }
                    ?? (editRange.location + kept.leading + editReplacement.utf16.count)
                editReplacement = kept.replacement
            }

            var undoSelection = clampedRange
            if mode == .render {
                let selection = cursorOverride.map { NSRange(location: $0, length: 0) }
                let change = MarkdownEditing.Change(range: editRange, replacement: editReplacement, selectionAfter: selection)
                if let protected = protectingClosingFence(change, at: affectedCharRange.location, in: source) {
                    guard protected.range.length > 0 || !protected.replacement.isEmpty else { return false }
                    editReplacement = protected.replacement
                    cursorOverride = protected.selectionAfter?.location
                    undoSelection = self.sourceRange(fromRendered: textView.selectedRange())
                }
            }

            if legacyFullPaths {
                source = nsSource.replacingCharacters(in: editRange, with: editReplacement)
            } else if mode == .lists {
                source = source.replacingListsRange(editRange, with: editReplacement)
            } else {
                source = source.replacingUTF16Range(editRange, with: editReplacement)
            }
            let sourceCursorPos = cursorOverride ?? (editRange.location + (editReplacement as NSString).length)
            let followImmediately = mode == .render && self.textView.hasVisibleInsertionPoint
            if mode == .lists {
                // `applyFormattingSource`'s Lists path, with the edit itself, so
                // one row can take it without comparing whole sources.
                photoSelection = nil
                applyListsSource(source, selection: sourceCursorPos, edit: (editRange, editReplacement))
            } else {
                applyFormattingSource(source, selection: NSRange(location: sourceCursorPos, length: 0),
                                      edit: (editRange, editReplacement))
            }

            if mode == .lists {
                registerListsUndo(previousSource, replacing: source, edit: (editRange, editReplacement),
                                  selection: clampedRange.location, name: "Edit Row")
            }
            else {
                registerFormattingUndo(previousSource, replacing: source, edit: (editRange, editReplacement),
                                       selection: undoSelection, name: editName)
            }
            // All modes apply source snapshots and return false here, bypassing
            // AppKit's edit follow. Highlight/Render may still suppress scrolling.
            scrollCaretIntoViewAfterEdit(followImmediately: followImmediately)
            return false
        }

        let text = textView.string

        // Paste URL over selection → [selection](url)
        if affectedCharRange.length > 0,
           let link = InputRules.linkifyPaste(
               selection: (text as NSString).substring(with: affectedCharRange),
               pasted: replacementString
           ) {
            isBatchEditing = true
            textView.undoManager?.beginUndoGrouping()
            textView.undoManager?.setActionName("Insert Link")
            textView.textStorage?.replaceCharacters(in: affectedCharRange, with: link)
            let cursorPos = affectedCharRange.location + (link as NSString).length
            textView.setSelectedRange(NSRange(location: cursorPos, length: 0))
            textView.undoManager?.endUndoGrouping()
            isBatchEditing = false
            finishBatchEdit()
            return false
        }

        // Handle Tab key for table cell navigation, then list indentation
        if replacementString == "\t" {
            if let context = computeTableContext() {
                navigateTableCell(context: context, forward: true)
                return false
            }
            if let action = InputRules.handleTab(in: text, range: affectedCharRange, tabWidth: tabWidth) {
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.undoManager?.setActionName("Indent")
                textView.textStorage?.replaceCharacters(in: action.replaceRange, with: action.replacement)
                let cursorPos = action.replaceRange.location + action.cursorOffset
                textView.setSelectedRange(NSRange(location: cursorPos, length: 0))
                renumberListAfterEdit(around: cursorPos)
                textView.undoManager?.endUndoGrouping()
                isBatchEditing = false
                finishBatchEdit()
                return false
            }
        }

        // Handle Backspace for list outdent
        if replacementString.isEmpty, affectedCharRange.length >= 1,
           textView.selectedRange().length == 0,
           NSMaxRange(affectedCharRange) == textView.selectedRange().location {
            if let action = InputRules.handleBackspace(in: text, range: affectedCharRange, tabWidth: tabWidth) {
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.undoManager?.setActionName("Outdent")
                textView.textStorage?.replaceCharacters(in: action.replaceRange, with: action.replacement)
                let cursorPos = action.replaceRange.location + action.cursorOffset
                textView.setSelectedRange(NSRange(location: cursorPos, length: 0))
                renumberListAfterEdit(around: cursorPos)
                textView.undoManager?.endUndoGrouping()
                isBatchEditing = false
                finishBatchEdit()
                return false
            }
        }

        // Only handle Return key for list/blockquote auto-continuation
        guard replacementString == "\n" else { return true }

        if mode != .lists, let action = InputRules.listReturnEdit(
            source: text, selection: affectedCharRange, kind: .paragraph, moveItemAtMarker: true
        ) {
            // This fallback handles Return while text is marked. Accept the
            // composition before formatting, which requires unmarked text.
            // Its commit may move the caret, so retain the command's selection.
            textView.unmarkText()
            textView.setSelectedRange(affectedCharRange)
            applyFormattingChange(.init(range: action.replaceRange, replacement: action.replacement),
                                  selection: action.selectionAfter, name: "Edit Text")
            scrollCaretIntoViewAfterEdit()
            return false
        }

        // Handle blockquote continuation/exit
        if let action = InputRules.handleBlockquoteReturn(in: text, range: affectedCharRange) {
            switch action {
            case .continueQuote(let prefix):
                let insertion = "\n" + prefix
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.textStorage?.replaceCharacters(in: affectedCharRange, with: insertion)
                textView.undoManager?.endUndoGrouping()
                textView.setSelectedRange(NSRange(location: affectedCharRange.location + (insertion as NSString).length, length: 0))
                isBatchEditing = false
                finishBatchEdit()
                return false

            case .exitQuote(let lineRange):
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.textStorage?.replaceCharacters(in: lineRange, with: "")
                textView.undoManager?.endUndoGrouping()
                textView.setSelectedRange(NSRange(location: lineRange.location, length: 0))
                isBatchEditing = false
                finishBatchEdit()
                return false
            }
        }

        // Get current line for list continuation
        let cursorLocation = affectedCharRange.location
        guard let (lineContent, lineRange) = getCurrentLine(at: cursorLocation, in: text) else {
            return true
        }

        // Handle task list continuation/exit (before regular list detection)
        if let action = InputRules.handleTaskReturn(in: text, range: affectedCharRange) {
            switch action {
            case .continueTask(let prefix):
                let insertion = "\n" + prefix
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.textStorage?.replaceCharacters(in: affectedCharRange, with: insertion)
                textView.undoManager?.endUndoGrouping()
                textView.setSelectedRange(NSRange(location: affectedCharRange.location + (insertion as NSString).length, length: 0))
                isBatchEditing = false
                finishBatchEdit()
                return false

            case .exitTask(let taskLineRange):
                isBatchEditing = true
                textView.undoManager?.beginUndoGrouping()
                textView.textStorage?.replaceCharacters(in: taskLineRange, with: "")
                textView.undoManager?.endUndoGrouping()
                textView.setSelectedRange(NSRange(location: taskLineRange.location, length: 0))
                isBatchEditing = false
                finishBatchEdit()
                return false
            }
        }

        guard let listMarker = detectListMarker(lineContent) else {
            return true
        }

        // Check if this is an empty list item (double Return to exit list)
        if isEmptyListItem(lineContent) {
            isBatchEditing = true
            textView.undoManager?.beginUndoGrouping()
            textView.textStorage?.replaceCharacters(in: lineRange, with: "")
            textView.undoManager?.endUndoGrouping()
            textView.setSelectedRange(NSRange(location: lineRange.location, length: 0))
            isBatchEditing = false
            finishBatchEdit()
            return false
        }

        // Continue the list with next marker
        let nextMarker = getNextMarker(from: listMarker)
        let insertionText = "\n" + nextMarker

        isBatchEditing = true
        textView.undoManager?.beginUndoGrouping()
        textView.textStorage?.replaceCharacters(in: affectedCharRange, with: insertionText)
        textView.undoManager?.endUndoGrouping()
        let newCursorPosition = affectedCharRange.location + (insertionText as NSString).length
        textView.setSelectedRange(NSRange(location: newCursorPosition, length: 0))
        isBatchEditing = false
        finishBatchEdit()
        return false
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        scheduleSelectionFormatBarUpdate()
        if mode == .render && textView.hasMarkedText() { return }
        if mode == .render, !isBatchEditing, textView.textStorage?.length == (renderPresentation?.displayLength ?? (lastRenderedText as NSString).length) {
            lastRenderedSelection = textView.selectedRange()
        }
        if mode == .lists && (textView.isChangingListComposition || textView.hasMarkedText()) { return }
        if !isBatchEditing { renderedCodeCaret = nil }
        // Reported unconditionally (even during a batch edit's programmatic
        // `setSelectedRange`) so the status bar's caret position stays live
        // through every re-render, checkbox toggle, and formatting shortcut
        // — not just plain user-driven cursor moves.
        reportCaretPosition()

        guard !isBatchEditing, !textView.isChangingTextComposition, compositionSnapshot == nil else { return }

        inlineTyping.selectionChanged(to: textView.selectedRange())
        if DebugSettings.shared.scrollLogging {
            let origin = scrollView.contentView.bounds.origin
            let sel = textView.selectedRange()
            DebugSettings.shared.log("selectionChanged sel=\(sel.location) scrollY=\(origin.y)")
        }

        if mode == .render, currentPositionMap != nil {
            expansionSelection = sourceRange(fromRendered: textView.selectedRange())
        }

        // Only a single caret changes the active Render-mode block. Replacing
        // the displayed text during range selection invalidates AppKit's drag
        // anchor and collapses the range (including a drag ending in a margin).
        // Keep the layout stable until the user returns to an insertion point.
        if textView.selectedRanges.count == 1, textView.selectedRange().length == 0,
           mode.usesRenderedText, (mode != .lists || textView.listsEditing),
           let source = originalTextBeforeRender,
           currentPositionMap != nil {
            let sourceCursor = sourceRange(fromRendered: textView.selectedRange()).location
            let newBlockRange = currentEditingBlock(in: source, at: sourceCursor)

            let blockChanged = newBlockRange != activeEditingBlockRange
            if blockChanged { activeEditingBlockRange = newBlockRange }
            // A new raw block, a reveal the caret left, or a table to expand or collapse, needs a render.
            if (blockChanged && (showSyntaxForActiveBlock || mode == .lists)) || revealIsStale(source: source)
                || tableExpansionIsStale() {
                isBatchEditing = true
                if mode != .lists { showRenderSource(source, change: .rawBlock, sourceRevision: listsSourceRevision) }
                else if !spliceListsRawRow() { renderLists(source: source, selection: sourceCursor, renderingAfter: listsRenderDebounce) }

                let newRenderedCursor = renderedPosition(fromSource: sourceCursor)
                let textLength = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(
                    location: min(newRenderedCursor, textLength),
                    length: 0
                ))
                isBatchEditing = false
            }
        } else if textView.selectedRanges.count == 1, mode == .render,
                  let source = originalTextBeforeRender, revealIsStale(source: source), let selection = expansionSelection {
            // A range selected entirely outside the revealed heading (Find's
            // match, say) hides its marker again, keeping the range.
            isBatchEditing = true
            reRender(source: source)
            let length = (textView.string as NSString).length
            let start = min(renderedPosition(fromSource: selection.location), length)
            let end = min(max(start, renderedPosition(fromSource: NSMaxRange(selection))), length)
            textView.setSelectedRange(NSRange(location: start, length: end - start))
            isBatchEditing = false
        }

        updateTableContext()
    }

    /// Whether a revealed heading marker shows although the selection lies entirely outside its block.
    private func revealIsStale(source: String) -> Bool {
        guard headingReveal != nil else { return false }
        return expansionSelection.map { revealedBlock(touching: $0, in: source) == nil } ?? true
    }

    /// A visible change's source edit. A diff of visible text can place a change anywhere
    /// along a run of repeated text (two identical image markers, say); when the placements
    /// edit the source differently, `hint` (the range the input actually replaced) decides,
    /// and without one the edit is ambiguous: nil.
    private func unambiguousSourceEdit(_ change: MarkdownEditing.Change, from visible: NSString, to shown: NSString,
                                       source: String, hint: NSRange?) -> (range: NSRange, replacement: String)? {
        let first = (range: sourceRange(fromRendered: change.range), replacement: change.replacement)
        guard let other = Self.suffixFirstDifference(from: visible, to: shown), other.range != change.range else { return first }
        let second = (range: sourceRange(fromRendered: other.range), replacement: other.replacement)
        let ns = source as NSString
        guard NSMaxRange(first.range) <= ns.length, NSMaxRange(second.range) <= ns.length else { return nil }
        if MarkdownEditing.sameText(ns.replacingCharacters(in: first.range, with: first.replacement),
                                    ns.replacingCharacters(in: second.range, with: second.replacement)) { return first }
        // Only a choice between opaque tokens (images) is ambiguous; elsewhere the
        // prefix-first placement stands, as it always has.
        func images(_ range: NSRange) -> [NSRange] {
            renderedImageSources.filter { NSIntersectionRange($0, range).length > 0 || (range.length == 0 && NSLocationInRange(range.location, $0)) }
        }
        if images(first.range) == images(second.range) { return first }
        if hint == change.range { return first }
        if hint == other.range { return second }
        return nil
    }

    /// What replaced `range` of `before` to give `after`, when everything outside it is unchanged.
    private static func replacement(of range: NSRange, from before: NSString, to after: NSString) -> String? {
        let inserted = after.length - before.length + range.length
        guard range.location >= 0, NSMaxRange(range) <= before.length, inserted >= 0,
              MarkdownEditing.sameUnits(before.substring(to: range.location) as NSString, after.substring(to: range.location) as NSString),
              MarkdownEditing.sameUnits(before.substring(from: NSMaxRange(range)) as NSString,
                                        after.substring(from: range.location + inserted) as NSString) else { return nil }
        return after.substring(with: NSRange(location: range.location, length: inserted))
    }

    /// The change from `before` to `after` keeping the longest common suffix first
    /// (`MarkdownEditing.difference` keeps the prefix first), at composed-character boundaries.
    private static func suffixFirstDifference(from before: NSString, to after: NSString) -> MarkdownEditing.Change? {
        let b = before.length, a = after.length
        var suffix = 0
        while suffix < b, suffix < a, before.character(at: b - 1 - suffix) == after.character(at: a - 1 - suffix) { suffix += 1 }
        var prefix = 0
        while prefix < b - suffix, prefix < a - suffix, before.character(at: prefix) == after.character(at: prefix) { prefix += 1 }
        guard prefix < b - suffix || prefix < a - suffix else { return nil }
        var start = prefix, end = b - suffix
        if start < b { start = before.rangeOfComposedCharacterSequence(at: start).location }
        if end > 0, end < b { end = NSMaxRange(before.rangeOfComposedCharacterSequence(at: end - 1)) }
        end = max(start, end)
        let replacementLength = end - start + (a - b)
        guard replacementLength >= 0, start + replacementLength <= a else { return nil }
        return MarkdownEditing.Change(range: NSRange(location: start, length: end - start),
                                      replacement: after.substring(with: NSRange(location: start, length: replacementLength)))
    }

    /// Puts back the rendering of `source` after an input that could not be placed.
    private func refuseAmbiguousEdit(restoring source: String, selection: NSRange?) {
        onEditRejected?("This edit could not be placed exactly next to identical images. Your entry has not changed.")
        restoreDisplay(source, renderedSelection: selection)
    }

    func commitTextComposition() {
        defer {
            if pendingLinkRefresh, !textView.hasMarkedText(), !textView.isChangingTextComposition, compositionSnapshot == nil {
                refreshLinks()
            }
            if pendingImageRefresh, !textView.hasMarkedText(), !textView.isChangingTextComposition, compositionSnapshot == nil {
                refreshImages()
            }
        }
        guard mode != .lists, let snapshot = compositionSnapshot else { return }
        compositionSnapshot = nil
        let start = compositionStartRevisions
        compositionStartRevisions = nil
        let hint = compositionSelection
        let captured = compositionSource
        let userSelection = compositionUserSelection ?? hint
        compositionSelection = nil
        compositionSource = nil
        compositionUserSelection = nil
        guard var change = MarkdownEditing.difference(from: snapshot.visible, to: textView.string,
                                                      preservingCodeUnits: !legacyFullPaths) else { return }
        var range = sourceRange(fromRendered: change.range)
        // The input system's own replacement range: when the source is unchanged since the
        // composition began and the text shows exactly that range replaced, it is the edit.
        // The source changed under the composition: its captured range no longer names the
        // text it replaced, and no other mapping is trusted in its place.
        if let captured, captured.revision != sourceRevision {
            if mode.usesRenderedText { refuseAmbiguousEdit(restoring: text, selection: nil) }
            return
        }
        if mode.usesRenderedText, let hint, let captured,
           let committed = Self.replacement(of: hint, from: snapshot.visible as NSString, to: textView.string as NSString) {
            change = MarkdownEditing.Change(range: hint, replacement: committed)
            range = captured.range
        } else if mode.usesRenderedText {
            guard let edit = unambiguousSourceEdit(change, from: snapshot.visible as NSString, to: textView.string as NSString,
                                                   source: snapshot.source, hint: hint) else {
                refuseAmbiguousEdit(restoring: snapshot.source, selection: userSelection)
                return
            }
            if edit.range != range {
                range = edit.range
                change = MarkdownEditing.Change(range: hint ?? change.range, replacement: edit.replacement)
            }
        }
        guard NSMaxRange(range) <= snapshot.source.utf16.count else { return }
        if mode == .render, !showSyntaxForActiveBlock, !textView.frontmatterTagRanges.isEmpty {
            do {
                if let edit = try MarkdownFrontmatter.editTag(in: snapshot.source, labels: textView.frontmatterTagRanges,
                    selection: userSelection ?? range, replacing: range, with: change.replacement) {
                    let after = snapshot.source.replacingUTF16Range(edit.range, with: edit.replacement)
                    applyFormattingSource(after, selection: NSRange(location: edit.caret, length: 0))
                    registerFormattingUndo(snapshot.source, replacing: after, edit: (edit.range, edit.replacement),
                                           selection: userSelection ?? range, name: "Edit Tag")
                    scrollCaretIntoViewAfterEdit()
                    return
                }
            } catch {
                refuseAmbiguousEdit(restoring: snapshot.source, selection: userSelection)
                return
            }
        }
        var photoEdit = photoBoundaryEdit(range: change.range, replacement: change.replacement, source: snapshot.source)
        if photoEdit == nil, let kept = keepingPhotoLines(range, change.replacement, in: snapshot.source) {
            photoEdit = (range, kept.replacement, range.location + kept.leading + change.replacement.utf16.count)
        }
        if mode == .render, !showSyntaxForActiveBlock, photoEdit == nil,
           range.length == 0, !change.replacement.isEmpty {
            let nsVisible = snapshot.visible as NSString
            let nsSnapshot = snapshot.source as NSString
            let bodyStart = renderBodyStart(in: snapshot.source)
            if change.range.location <= nsVisible.length,
               range.location >= bodyStart,
               !MarkdownEditing.isInsideFence(snapshot.source, at: range.location, startingAt: bodyStart) {
                var visStart = 0, visContentsEnd = 0
                nsVisible.getLineStart(&visStart, end: nil, contentsEnd: &visContentsEnd,
                                       for: NSRange(location: change.range.location, length: 0))
                let srcLineRange = nsSnapshot.lineRange(for: NSRange(location: range.location, length: 0))
                var srcContentsEnd = 0
                nsSnapshot.getLineStart(nil, end: nil, contentsEnd: &srcContentsEnd,
                                        for: NSRange(location: srcLineRange.location, length: 0))
                let srcLine = nsSnapshot.substring(with: NSRange(location: srcLineRange.location, length: srcContentsEnd - srcLineRange.location))
                if visContentsEnd == visStart + 1,
                   visStart < nsVisible.length,
                   nsVisible.character(at: visStart) == 0x2500,
                   rawEditingBlockRange.map({ !NSLocationInRange(srcLineRange.location, $0) }) ?? true,
                   Self.isThematicBreakLine(srcLine) {
                    photoEdit = Self.horizontalRuleInsertionChange(
                        beforeRule: change.range.location == visStart,
                        ruleLine: srcLineRange,
                        replacement: change.replacement,
                        in: nsSnapshot
                    )
                }
            }
        }
        if mode == .render, photoEdit == nil, inlineTyping.isActive,
           let styled = inlineTyping.change(in: snapshot.source, displayRange: change.range, sourceRange: range,
                replacement: change.replacement, needsBodySeparator: needsFrontmatterBodySeparator(at: range.location),
                showingSyntax: rawEditingBlockRange != nil), let selection = styled.selectionAfter {
            let separator = needsFrontmatterBodySeparator(at: styled.range.location) ? "\n" : ""
            let protected = protectingClosingFence(styled, at: change.range.location, in: snapshot.source)
            let edit = (styled.range, separator + (protected?.replacement ?? styled.replacement))
            let after = snapshot.source.replacingUTF16Range(edit.0, with: edit.1)
            let caret = protected?.selectionAfter?.location ?? (selection.location + separator.utf16.count)
            applyFormattingSource(after, selection: NSRange(location: caret, length: 0),
                                  edit: edit)
            registerFormattingUndo(snapshot.source, replacing: after, edit: edit, selection: userSelection ?? range, name: "Edit Text")
            scrollCaretIntoViewAfterEdit()
            return
        }
        let editRange = photoEdit?.range ?? range
        var replacement = photoEdit?.replacement ?? change.replacement
        if !replacement.isEmpty, needsFrontmatterBodySeparator(at: editRange.location) { replacement = "\n" + replacement }
        let committed = MarkdownEditing.Change(range: editRange, replacement: replacement)
        let protected = protectingClosingFence(committed, at: change.range.location, in: snapshot.source)
        if let protected {
            guard protected.range.length > 0 || !protected.replacement.isEmpty else {
                restoreDisplay(snapshot.source, renderedSelection: userSelection)
                return
            }
            replacement = protected.replacement
        }
        let after = snapshot.source.replacingUTF16Range(editRange, with: replacement)
        // Text and Highlight: when only the composition edited the storage
        // since it began, the styling outside its change is still what it
        // was then, so the change can splice like a keystroke.
        let composed = start.flatMap { start -> ComposedChange? in
            guard !mode.usesRenderedText, photoEdit == nil,
                  textView.storageEditRevision &- start.storage == textView.compositionEditRevision &- start.composition else { return nil }
            return ComposedChange(previous: snapshot.source, revision: start.storage)
        }
        let renderComposed = start.flatMap { start -> RenderComposedChange? in
            guard mode == .render, photoEdit == nil, replacement == change.replacement,
                  textView.storageEditRevision &- start.storage == textView.compositionEditRevision &- start.composition else { return nil }
            return RenderComposedChange(display: change.range, replacementLength: replacement.utf16.count, revision: start.storage)
        }
        let caret = protected?.selectionAfter?.location ?? photoEdit?.cursor ?? (editRange.location + replacement.utf16.count)
        applyFormattingSource(after, selection: NSRange(location: caret, length: 0),
                              edit: composed == nil && renderComposed == nil ? nil : (range, replacement),
                              composed: composed, renderComposed: renderComposed)
        registerFormattingUndo(snapshot.source, replacing: after,
                               edit: (editRange, replacement),
                               selection: range, name: "Edit Text")
        scrollCaretIntoViewAfterEdit()
    }

    public func textDidChange(_ notification: Notification) {
        if !isBatchEditing { caretFollowGeneration &+= 1 }
        // During batch edits, shouldChangeTextIn handles everything via finishBatchEdit().
        guard !isBatchEditing, !textView.isChangingTextComposition, compositionSnapshot == nil else { return }

        if mode == .lists {
            commitListComposition()
            return
        }
        if mode == .render {
            guard !textView.hasMarkedText(), let change = MarkdownEditing.difference(from: lastRenderedText, to: textView.string,
                                                                                   preservingCodeUnits: !legacyFullPaths) else { return }
            let before = text
            guard let edit = unambiguousSourceEdit(change, from: lastRenderedText as NSString, to: textView.string as NSString,
                                                   source: before, hint: nil) else {
                refuseAmbiguousEdit(restoring: before, selection: nil)
                return
            }
            let range = edit.range
            var replacement = edit.replacement
            guard NSMaxRange(range) <= before.utf16.count else { return }
            let native = MarkdownEditing.Change(range: range, replacement: replacement)
            let protected = protectingClosingFence(native, at: change.range.location, in: before)
            if let protected {
                guard protected.range.length > 0 || !protected.replacement.isEmpty else {
                    restoreDisplay(before)
                    return
                }
                replacement = protected.replacement
            }
            var caret = protected?.selectionAfter?.location ?? (range.location + replacement.utf16.count)
            if !replacement.isEmpty, needsFrontmatterBodySeparator(at: range.location) {
                replacement = "\n" + replacement
                caret += 1
            }
            let after = before.replacingUTF16Range(range, with: replacement)
            applyFormattingSource(after, selection: NSRange(location: caret, length: 0))
            registerFormattingUndo(before, replacing: after, edit: (range, replacement), selection: range, name: "Edit Text")
            scrollCaretIntoViewAfterEdit()
            return
        }
        adoptHighlightPresentation(nil)
        // A native edit the text view made itself, outside undo history.
        noteSourceChange()
        onTextChange?(text)

        if DebugSettings.shared.scrollLogging {
            let origin = scrollView.contentView.bounds.origin
            DebugSettings.shared.log("textDidChange scrollY=\(origin.y)")
        }

        if mode == .highlight && DebugSettings.shared.debouncedHighlighting {
            performHighlighting()
        } else if mode == .text && DebugSettings.shared.textModeLayout {
            // No performWithoutScrolling here — applyLayout only changes paragraph
            // styles (indentation), which doesn't cause visible scroll jumps.
            // Wrapping in performWithoutScrolling would block NSTextView's normal
            // post-edit scrollRangeToVisible, freezing the viewport.
            let tokens = tokenizer.tokens(in: storageText, recognizesFrontmatter: recognizesFrontmatter)
            styler.applyLayout(tokens, to: textView.textStorage!)
        }
        scrollCaretIntoViewAfterEdit()
        refreshFindAfterSourceChange()
    }

    /// Route line-break commands through source editing, and Shift-Tab through
    /// table navigation. Other commands retain AppKit's default behavior.
    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if isEditable, commandSelector == #selector(NSResponder.insertTab(_:)),
           editTag(replacing: textView.selectedRange(), with: "\t") { return true }
        // AppKit's standard binding can deliver Shift+Return as insertNewline:.
        // Normalize that physical key here while preserving ordinary Return.
        let event = NSApp.currentEvent
        let shiftedReturn = commandSelector == #selector(NSResponder.insertNewline(_:))
            && event?.type == .keyDown && event?.keyCode == 36
            && event?.windowNumber == textView.window?.windowNumber
            && event?.modifierFlags.intersection([.shift, .control, .option, .command]) == .shift
        if (commandSelector == #selector(NSResponder.insertLineBreak(_:)) || shiftedReturn), mode != .lists {
            guard isEditable, !textView.hasMarkedText(), !self.textView.isChangingTextComposition else { return false }
            _ = applyTextInput(textView, range: textView.selectedRange(), replacementString: "\n", softBreak: true)
            return true
        }
        guard commandSelector == #selector(NSResponder.insertBacktab(_:)) else { return false }
        if let context = computeTableContext() {
            navigateTableCell(context: context, forward: false)
            return true
        }
        return outdentListWithShiftTab()
    }

    /// Follows the footnote at the caret without changing selection or source.
    @objc public func followFootnote() {
        guard recognizesFootnotes, mode == .render, !textView.hasMarkedText() else { return }
        let source = sourceRange(fromRendered: textView.selectedRange()).location
        _ = navigateFootnote(at: source, acceptsTrailingCaret: true)
    }

    @objc public func returnFromFootnote() {
        guard recognizesFootnotes, mode == .render, !textView.hasMarkedText(), let target = footnoteNavigation.returnDestination(in: text) else { return }
        showFootnoteTarget(target)
    }

    private func showFootnoteTarget(_ target: NSRange) {
        guard let textView else { return }
        let location = currentPositionMap?.renderedPosition(fromSource: target.location) ?? target.location
        let range = NSRange(location: location, length: 1)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
        let line = MarkdownFootnotes.announcement(at: target, in: text)
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: line, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    @discardableResult
    func navigateFootnote(at source: Int, acceptsTrailingCaret: Bool = false) -> Bool {
        guard recognizesFootnotes, mode == .render, !textView.hasMarkedText(),
              let target = footnoteNavigation.destination(at: source, in: text, acceptsTrailingCaret: acceptsTrailingCaret) else { return false }
        showFootnoteTarget(target)
        return true
    }

    public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        handleLinkClick(link, at: charIndex) { NSWorkspace.shared.open($0) }
    }

    func handleLinkClick(_ link: Any, at charIndex: Int, open: (URL) -> Void) -> Bool {
        guard mode.usesRenderedText else { return false }
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else {
            return onOpenLink != nil
        }
        if url.scheme == "torrey-footnote" {
            let source = currentPositionMap?.sourcePosition(fromRendered: charIndex) ?? charIndex
            _ = navigateFootnote(at: source)
            return true
        }

        if let onOpenLink {
            // A rendered URL can lack a corresponding source span. Never bypass
            // the host's decision by opening it when we cannot form the payload.
            guard let payload = editorLink(atRendered: charIndex, url: url) else { return true }
            if onOpenLink(payload, NSApp.currentEvent) { return true }
        }
        open(url)
        return true
    }
}

// MARK: - NSGestureRecognizerDelegate

extension MacEditorViewController: NSGestureRecognizerDelegate {

    public func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard recognizer === tagClick else { return true }
        guard event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else { return false }
        let point = textView.convert(event.locationInWindow, from: nil)
        return tagHit(at: point) != nil
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        // Highlight-mode checkbox click — only consume if on a task token
        if gestureRecognizer === highlightCheckboxClick {
            guard mode == .highlight else { return false }
            let point = gestureRecognizer.location(in: textView)
            let index = textView.characterIndexForInsertion(at: point)
            return currentHighlightTokens.contains {
                ($0.kind == .taskChecked || $0.kind == .taskUnchecked) && NSLocationInRange(index, $0.range)
            }
        }
        return true
    }
}
#endif
