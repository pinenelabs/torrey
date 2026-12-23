//
//  InputRules.swift
//  TorreyEditor
//

import Foundation
import Torrey

/// Static helpers for advanced input behaviours in Markdown editing.
///
/// Call these from a text view delegate's `shouldChangeTextIn(_:replacementText:)`
/// method to handle Tab indent, Shift-Tab outdent, and blockquote
/// continuation / exit.
public enum InputRules {

    // MARK: - Pre-compiled Regex

    private static let listPrefixRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*([\\-\\*\\+]|\\d+[.)])\\s+"
    )
    private static let blockquotePrefixRegex = try! NSRegularExpression(
        pattern: "^((?:>[ \\t]*)+)"
    )
    private static let emptyBlockquoteRegex = try! NSRegularExpression(
        pattern: "^(?:>[ \\t]*)+\\s*$"
    )
    private static let taskLineRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*[\\-\\*\\+] \\[[xX ]\\]"
    )
    private static let emptyTaskLineRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*[\\-\\*\\+] \\[[xX ]\\]\\s*$"
    )
    private static let taskReturnRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([\\-\\*\\+]) \\[[xX ]\\]\\s+"
    )
    private static let orderedListRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)(\\d+)([.)]) (\\s*)(.*)"
    )

    private static let emptyListItem = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-*+]|[0-9]+[.)])[ \t]+(?:\[[ xX]\][ \t]*)?$"#
    )

    /// Replaces an empty item's marker when the clipboard already begins with a Markdown list.
    public static func listPasteEdit(_ pasted: String, in source: String, selection: NSRange,
                                     recognizesFrontmatter: Bool = true) -> MarkdownEditing.Change? {
        guard selection.length == 0,
              let first = line(at: 0, in: pasted), isListLine(first.content),
              !MarkdownListDocument.isThematicBreak(first.content.trimmingCharacters(in: .whitespaces)),
              let target = line(at: selection.location, in: source),
              emptyListItem.firstMatch(in: target.content, range: NSRange(location: 0, length: target.range.length)) != nil
        else { return nil }
        let bodyStart = recognizesFrontmatter ? MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0 : 0
        guard target.range.location >= bodyStart,
              !MarkdownEditing.isInsideFence(source, at: selection.location, startingAt: bodyStart) else { return nil }

        // An explicitly indented paste supplies its own nesting. Otherwise insert
        // the block at the empty item's depth, keeping relative indentation.
        let indent = target.content.prefix { $0 == " " || $0 == "\t" }
        var replacement = pasted
        if !indent.isEmpty, first.content.first != " ", first.content.first != "\t" {
            replacement = ""
            var atLineStart = true
            for character in pasted {
                if atLineStart && !character.isNewline { replacement += indent }
                replacement.append(character)
                atLineStart = character.isNewline
            }
        }
        return MarkdownEditing.Change(range: target.range, replacement: replacement)
    }

    // MARK: - List Return

    /// The Return command whose list-aware source edit should be computed.
    public enum ListReturnKind {
        /// Continue a list or exit an empty item, optionally moving an item down at its marker.
        case paragraph
        /// Insert a Markdown hard break with continuation indentation, without a new marker.
        case softBreak
    }

    /// A source-coordinate edit, including the caret after the mutation.
    /// Selections are removed before classifying the line at the insertion point.
    /// - Parameter moveItemAtMarker: Opt in to moving a nonempty item down for
    ///   paragraph Return at or before its marker end; soft breaks are unaffected.
    /// - Parameter bodyStart: First Markdown body line to consider for fence and list context.
    public static func listReturnEdit(source: String, selection: NSRange, kind: ListReturnKind,
                                      moveItemAtMarker: Bool = false, startingAt bodyStart: Int = 0) -> WrapperAction? {
        let ns = source as NSString
        guard selection.location >= 0, selection.length >= 0,
              selection.location <= ns.length, selection.length <= ns.length - selection.location else { return nil }

        if selection.length > 0 {
            let reduced = ns.replacingCharacters(in: selection, with: "")
            let caret = NSRange(location: selection.location, length: 0)
            let action: WrapperAction
            if let edit = listReturnEdit(source: reduced, selection: caret, kind: kind, moveItemAtMarker: moveItemAtMarker, startingAt: bodyStart) {
                action = edit
            } else {
                let edit = MarkdownEditing.returnChange(in: reduced, selection: caret, moveItemAtMarker: moveItemAtMarker, startingAt: bodyStart)
                action = WrapperAction(replaceRange: edit.range, replacement: edit.replacement,
                                       selectionAfter: NSRange(location: edit.range.location + edit.replacement.utf16.count, length: 0))
            }
            // Combine the deletion and the rule into one replacement/undo item.
            let start = min(selection.location, action.replaceRange.location)
            let end = max(selection.location, NSMaxRange(action.replaceRange))
            let span = (reduced as NSString).substring(with: NSRange(location: start, length: end - start)) as NSString
            let replacement = span.replacingCharacters(in: NSRange(location: action.replaceRange.location - start,
                                                                   length: action.replaceRange.length), with: action.replacement)
            return WrapperAction(replaceRange: NSRange(location: start, length: end - start + selection.length),
                                 replacement: replacement, selectionAfter: action.selectionAfter)
        }

        func edit(_ range: NSRange, _ replacement: String, caret: Int? = nil) -> WrapperAction {
            WrapperAction(replaceRange: range, replacement: replacement,
                          selectionAfter: NSRange(location: caret ?? (range.location + replacement.utf16.count), length: 0))
        }
        guard !MarkdownEditing.isInsideFence(source, at: selection.location, startingAt: bodyStart) else { return edit(selection, "\n") }
        guard let (content, range) = line(at: selection.location, in: source) else { return nil }

        func markerLength(_ body: String) -> Int {
            fullListPrefixLength(body)
        }
        let width = markerLength(content)
        if kind == .paragraph {
            guard width > 0 else { return nil }
            if (content as NSString).substring(from: width).trimmingCharacters(in: .whitespaces).isEmpty {
                return edit(range, "")
            }
            if moveItemAtMarker, selection.location <= range.location + width {
                return edit(NSRange(location: range.location, length: 0), "\n", caret: selection.location + 1)
            }
            if case .continueTask(let prefix) = handleTaskReturn(in: source, range: selection) {
                return edit(selection, "\n" + prefix)
            }
            let prefix = (content as NSString).substring(to: width)
            let indent = String(prefix.prefix(while: { $0 == " " || $0 == "\t" }))
            let marker = prefix.dropFirst(indent.count).trimmingCharacters(in: .whitespaces)
            if let last = marker.last, let number = Int(marker.dropLast()), number < Int.max {
                return edit(selection, "\n" + indent + "\(number + 1)\(last) ")
            }
            return edit(selection, "\n" + indent + marker + " ")
        }

        var enclosing = content
        var column = width
        if column == 0 {
            var previousStart = range.location
            while previousStart > bodyStart {
                guard let (above, aboveRange) = line(at: previousStart - 1, in: source),
                      !above.trimmingCharacters(in: .whitespaces).isEmpty else { break }
                let aboveWidth = markerLength(above)
                if aboveWidth > 0 {
                    if !MarkdownEditing.isInsideFence(source, at: aboveRange.location, startingAt: bodyStart) {
                        enclosing = above
                        column = aboveWidth
                    }
                    break
                }
                previousStart = aboveRange.location
            }
            let whitespace = content.prefix(while: { $0 == " " || $0 == "\t" }).utf16.count
            guard column > 0, whitespace >= column else { return edit(selection, "\n") }
            if content.trimmingCharacters(in: .whitespaces).isEmpty { return edit(range, "\n") }
        }
        let indent = String(enclosing.prefix(while: { $0 == " " || $0 == "\t" }))
        return edit(selection, "  \n" + indent + String(repeating: " ", count: column - indent.utf16.count))
    }

    // MARK: - Tab Indentation

    /// Result of a Tab keypress on a list line.
    public struct TabAction {
        public let replaceRange: NSRange   // Range in textStorage to replace
        public let replacement: String     // Replacement string
        public let cursorOffset: Int       // Where to place cursor after replacement (offset from replaceRange.location)

        public init(replaceRange: NSRange, replacement: String, cursorOffset: Int) { self.replaceRange = replaceRange; self.replacement = replacement; self.cursorOffset = cursorOffset }
    }

    /// Handle a Tab keypress on a list item line.
    ///
    /// On any list or task list line, Tab **always** indents the entire line
    /// by prepending `tabWidth` spaces (nesting the item deeper).
    /// The cursor stays at the same relative position within the line.
    ///
    /// - Returns: A `TabAction` describing the edit, or `nil` if Tab should pass through normally.
    public static func handleTab(
        in text: String,
        range: NSRange,
        tabWidth: Int
    ) -> TabAction? {
        handleTab(in: text, range: range, tabWidth: tabWidth, startingAt: 0)
    }

    public static func handleTab(
        in text: String,
        range: NSRange,
        tabWidth: Int,
        startingAt bodyStart: Int
    ) -> TabAction? {
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              lineRange.location >= bodyStart,
              !MarkdownEditing.isInsideFence(text, at: lineRange.location, startingAt: bodyStart),
              fullListPrefixLength(lineContent) > 0 else { return nil }

        let indent = String(repeating: " ", count: tabWidth)
        let indented = indent + lineContent
        let newCursorOffset = (range.location - lineRange.location) + tabWidth
        return TabAction(replaceRange: lineRange, replacement: indented, cursorOffset: newCursorOffset)
    }

    // MARK: - Backspace Outdent

    /// Handle a Backspace keypress on a list item line.
    ///
    /// When the cursor is anywhere within the prefix area (indentation + marker + space)
    /// and the line has leading indentation, Backspace **outdents** the entire line
    /// by removing up to `tabWidth` leading spaces. Once at root level (no indentation),
    /// returns `nil` so Backspace acts normally.
    ///
    /// - Returns: A `TabAction` describing the outdent edit, or `nil` for default behavior.
    public static func handleBackspace(
        in text: String,
        range: NSRange,
        tabWidth: Int
    ) -> TabAction? {
        handleBackspace(in: text, range: range, tabWidth: tabWidth, startingAt: 0)
    }

    public static func handleBackspace(
        in text: String,
        range: NSRange,
        tabWidth: Int,
        startingAt bodyStart: Int
    ) -> TabAction? {
        // Backspace arrives as replacement "" with range.length >= 1
        // Only intercept single-character deletes (no selection)
        guard range.length == 1 else { return nil }

        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              lineRange.location >= bodyStart,
              !MarkdownEditing.isInsideFence(text, at: lineRange.location, startingAt: bodyStart),
              isListLine(lineContent) else { return nil }

        // The deletion starts one character before the caret. Comparing that
        // start would mistake deletion of the first content character for an
        // attempt to delete the list prefix. In visible source (Text, Highlight,
        // or revealed Render blocks), match only the list marker (`- `, `1. `)
        // so Backspace inside `[x]` / `[ ]` edits the checkbox characters directly.
        let cursorOffsetInLine = NSMaxRange(range) - lineRange.location
        let prefixLength = listPrefixLength(lineContent)

        // Only intercept when the pre-edit caret is within the prefix area
        guard prefixLength > 0, cursorOffsetInLine <= prefixLength else { return nil }

        // Only outdent if there's leading whitespace to remove
        let toRemove = leadingIndentRemovalLength(in: lineContent, tabWidth: tabWidth)
        guard toRemove > 0 else { return nil }

        let outdented = String(lineContent.dropFirst(toRemove))
        let newCursorOffset = max(0, cursorOffsetInLine - toRemove)
        return TabAction(replaceRange: lineRange, replacement: outdented, cursorOffset: newCursorOffset)
    }

    /// Handle Backspace from anywhere inside a rendered list or task prefix:
    /// removes one indent stop while indented, and removes the list marker once
    /// at root level so the line becomes ordinary text.
    public static func handleListPrefixBackspace(
        in text: String,
        lineStart: Int,
        tabWidth: Int
    ) -> (action: TabAction, removedMarker: Bool, removedOrderedMarker: Bool)? {
        guard let (lineContent, lineRange) = line(at: lineStart, in: text) else { return nil }
        let prefixLength = fullListPrefixLength(lineContent)
        guard prefixLength > 0 else { return nil }

        let toRemove = leadingIndentRemovalLength(in: lineContent, tabWidth: tabWidth)
        if toRemove > 0 {
            let action = TabAction(
                replaceRange: NSRange(location: lineRange.location, length: toRemove),
                replacement: "",
                cursorOffset: prefixLength - toRemove
            )
            return (action, false, false)
        }

        let isOrdered = orderedListRegex.firstMatch(
            in: lineContent, range: NSRange(location: 0, length: (lineContent as NSString).length)
        ) != nil
        let action = TabAction(
            replaceRange: NSRange(location: lineRange.location, length: prefixLength),
            replacement: "",
            cursorOffset: 0
        )
        return (action, true, isOrdered)
    }

    /// Full prefix length of a list or task list line (indentation + marker +
    /// optional `[ ]`/`[x]` checkbox + trailing horizontal whitespace), or `0`
    /// if the line is not a list item (or is a thematic break such as `- - -`).
    public static func fullListPrefixLength(_ line: String) -> Int {
        guard !MarkdownListDocument.isThematicBreak(line.trimmingCharacters(in: .whitespaces)) else { return 0 }
        let bounds = NSRange(location: 0, length: (line as NSString).length)
        if let task = taskReturnRegex.firstMatch(in: line, range: bounds) { return task.range.length }
        if isEmptyTaskLine(line) { return bounds.length }
        return listPrefixLength(line)
    }

    private static func leadingIndentRemovalLength(in line: String, tabWidth: Int) -> Int {
        if line.first == "\t" { return 1 }
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        return min(leadingSpaces, max(1, tabWidth))
    }

    // MARK: - Shift-Tab Outdent

    /// Handle a Shift-Tab keypress on a list or task list line.
    ///
    /// - Returns: `(deleteRange, replacement)` where `deleteRange` is the leading
    ///   whitespace to remove and `replacement` is always `""`, or `nil` if not applicable.
    public static func handleShiftTab(
        in text: String,
        range: NSRange,
        tabWidth: Int
    ) -> (deleteRange: NSRange, replacement: String)? {
        handleShiftTab(in: text, range: range, tabWidth: tabWidth, startingAt: 0)
    }

    public static func handleShiftTab(
        in text: String,
        range: NSRange,
        tabWidth: Int,
        startingAt bodyStart: Int
    ) -> (deleteRange: NSRange, replacement: String)? {
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              lineRange.location >= bodyStart,
              !MarkdownEditing.isInsideFence(text, at: lineRange.location, startingAt: bodyStart),
              fullListPrefixLength(lineContent) > 0 else { return nil }

        let toRemove = leadingIndentRemovalLength(in: lineContent, tabWidth: tabWidth)
        guard toRemove > 0 else { return nil }

        return (deleteRange: NSRange(location: lineRange.location, length: toRemove), replacement: "")
    }

    /// Removes one blockquote `>` level (and an optional following space/tab)
    /// from the start of the line at `lineStart`. Returns `nil` if the line is
    /// not a blockquote or lies inside a fenced code block / frontmatter.
    public static func handleBlockquoteBackspace(
        in text: String,
        lineStart: Int,
        startingAt bodyStart: Int = 0
    ) -> TabAction? {
        guard let (lineContent, lineRange) = line(at: lineStart, in: text),
              lineRange.location >= bodyStart,
              !MarkdownEditing.isInsideFence(text, at: lineRange.location, startingAt: bodyStart) else { return nil }
        let ns = lineContent as NSString
        var idx = 0
        while idx < ns.length, idx < 3, ns.character(at: idx) == 32 { idx += 1 }
        guard idx < ns.length, ns.character(at: idx) == 62 else { return nil } // '>'
        var removeEnd = idx + 1
        if removeEnd < ns.length, ns.character(at: removeEnd) == 32 || ns.character(at: removeEnd) == 9 {
            removeEnd += 1
        }
        let action = TabAction(
            replaceRange: NSRange(location: lineRange.location, length: removeEnd),
            replacement: "",
            cursorOffset: 0
        )
        return action
    }

    /// Applies a list indent/outdent change to `source` and renumbers any
    /// enclosing ordered list block in a single atomic `MarkdownEditing.Change`.
    public static func applyingListEditWithRenumbering(
        in source: String,
        range: NSRange,
        replacement: String,
        caret: Int
    ) -> MarkdownEditing.Change {
        let nsSource = source as NSString
        guard range.location >= 0, NSMaxRange(range) <= nsSource.length else {
            return MarkdownEditing.Change(range: range, replacement: replacement,
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        let edited = nsSource.replacingCharacters(in: range, with: replacement)
        let nsEdited = edited as NSString
        let clampedCaret = max(0, min(caret, nsEdited.length))
        // Only renumber when the edited line itself is an ordered list item so
        // indenting/outdenting a bullet or task never rewrites unrelated numbers.
        var editedStart = 0, editedContentsEnd = 0
        nsEdited.getLineStart(&editedStart, end: nil, contentsEnd: &editedContentsEnd,
                              for: NSRange(location: clampedCaret, length: 0))
        let editedLine = nsEdited.substring(with: NSRange(location: editedStart, length: editedContentsEnd - editedStart))
        guard orderedListRegex.firstMatch(in: editedLine, range: NSRange(location: 0, length: (editedLine as NSString).length)) != nil,
              let renumber = renumberListBlock(in: edited, around: caret) else {
            return MarkdownEditing.Change(range: range, replacement: replacement,
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        let editedLineStart = editedStart
        let renumbered = nsEdited.replacingCharacters(in: renumber.range, with: renumber.replacement)
        let nsRenumbered = renumbered as NSString
        let offsetInLine = clampedCaret - editedLineStart

        // Count lines between `renumber.range.location` and `editedLineStart` using
        // `getLineStart` so LF, CRLF, and CR-only files all map accurately.
        var lineIndexBefore = 0
        var scanPos = renumber.range.location
        while scanPos < editedLineStart {
            var nextEnd = 0
            nsEdited.getLineStart(nil, end: &nextEnd, contentsEnd: nil, for: NSRange(location: scanPos, length: 0))
            if nextEnd <= scanPos { break }
            lineIndexBefore += 1
            scanPos = nextEnd
        }

        var linePos = renumber.range.location
        for _ in 0..<lineIndexBefore {
            var nextEnd = 0
            nsRenumbered.getLineStart(nil, end: &nextEnd, contentsEnd: nil,
                                      for: NSRange(location: min(linePos, nsRenumbered.length), length: 0))
            if nextEnd <= linePos { break }
            linePos = nextEnd
        }
        let newLineRange = nsRenumbered.lineRange(for: NSRange(location: min(linePos, nsRenumbered.length), length: 0))
        let newLineContent = nsRenumbered.substring(with: newLineRange)
        let oldLineRange = nsEdited.lineRange(for: NSRange(location: editedLineStart, length: 0))
        let oldLineContent = nsEdited.substring(with: oldLineRange)
        let lengthDelta = (newLineContent as NSString).length - (oldLineContent as NSString).length
        let newCaret = min(nsRenumbered.length, max(newLineRange.location, newLineRange.location + offsetInLine + lengthDelta))
        if let diff = MarkdownEditing.difference(from: source, to: renumbered) {
            return MarkdownEditing.Change(range: diff.range, replacement: diff.replacement,
                                          selectionAfter: NSRange(location: newCaret, length: 0))
        }
        return MarkdownEditing.Change(range: range, replacement: replacement,
                                      selectionAfter: NSRange(location: caret, length: 0))
    }

    /// Removes a root list marker and renumbers any ordered list block that
    /// immediately follows the un-listed line (restarting that split tail at 1).
    public static func applyingListMarkerRemovalWithRenumbering(
        in source: String,
        range: NSRange,
        caret: Int
    ) -> MarkdownEditing.Change {
        let nsSource = source as NSString
        guard range.location >= 0, NSMaxRange(range) <= nsSource.length else {
            return MarkdownEditing.Change(range: range, replacement: "",
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        let edited = nsSource.replacingCharacters(in: range, with: "")
        let nsEdited = edited as NSString
        let lineRange = nsEdited.lineRange(for: NSRange(location: min(caret, nsEdited.length), length: 0))
        let nextLineStart = NSMaxRange(lineRange)
        guard nextLineStart < nsEdited.length else {
            return MarkdownEditing.Change(range: range, replacement: "",
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        // Only renumber when the line directly after the un-listed item is itself an ordered item
        // (not a separate run sitting below an unrelated bullet or task).
        var nextContentsEnd = 0
        nsEdited.getLineStart(nil, end: nil, contentsEnd: &nextContentsEnd, for: NSRange(location: nextLineStart, length: 0))
        let nextLine = nsEdited.substring(with: NSRange(location: nextLineStart, length: nextContentsEnd - nextLineStart))
        guard orderedListRegex.firstMatch(in: nextLine, range: NSRange(location: 0, length: (nextLine as NSString).length)) != nil,
              let renumber = renumberListBlock(in: edited, around: nextLineStart, startAtOneForRoot: true) else {
            return MarkdownEditing.Change(range: range, replacement: "",
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        let renumbered = nsEdited.replacingCharacters(in: renumber.range, with: renumber.replacement)
        if let diff = MarkdownEditing.difference(from: source, to: renumbered) {
            return MarkdownEditing.Change(range: diff.range, replacement: diff.replacement,
                                          selectionAfter: NSRange(location: caret, length: 0))
        }
        return MarkdownEditing.Change(range: range, replacement: "",
                                      selectionAfter: NSRange(location: caret, length: 0))
    }

    // MARK: - Blockquote Continuation

    /// Handle a Return keypress inside a blockquote line.
    ///
    /// - Returns:
    ///   - `.continueQuote(prefix:)` — insert `prefix` after the newline to continue the quote.
    ///   - `.exitQuote(lineRange:)` — remove the empty `>` marker at `lineRange` to exit the quote.
    ///   - `nil` — current line is not a blockquote; caller should use default Return behaviour.
    public static func handleBlockquoteReturn(
        in text: String,
        range: NSRange
    ) -> BlockquoteAction? {
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              let prefix = blockquotePrefix(of: lineContent) else { return nil }

        if isEmptyBlockquoteLine(lineContent) {
            return .exitQuote(lineRange: lineRange)
        }
        return .continueQuote(prefix: prefix)
    }

    /// Actions returned by `handleBlockquoteReturn`.
    public enum BlockquoteAction {
        /// Insert a newline followed by `prefix` to continue the blockquote.
        case continueQuote(prefix: String)
        /// Remove the empty marker at `lineRange` and insert a plain newline instead.
        case exitQuote(lineRange: NSRange)
    }

    // MARK: - Task List Continuation

    /// Actions returned by `handleTaskReturn`.
    public enum TaskAction {
        /// Insert a newline followed by `prefix` (e.g. `"- [ ] "`) to continue the task list.
        case continueTask(prefix: String)
        /// Remove the empty task marker at `lineRange` to exit the task list.
        case exitTask(lineRange: NSRange)
    }

    /// Handle a Return keypress on a task list item.
    ///
    /// Task items are detected before regular list items so `- [ ] ` continues
    /// as `- [ ] ` rather than plain `- `.
    ///
    /// - Returns: A `TaskAction`, or `nil` if the current line is not a task item.
    public static func handleTaskReturn(in text: String, range: NSRange) -> TaskAction? {
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              isTaskLine(lineContent) else { return nil }

        if isEmptyTaskLine(lineContent) {
            return .exitTask(lineRange: lineRange)
        }

        let nsLine = lineContent as NSString
        guard let match = taskReturnRegex.firstMatch(in: lineContent, range: NSRange(location: 0, length: nsLine.length)),
              match.numberOfRanges >= 3 else { return nil }

        let indent = nsLine.substring(with: match.range(at: 1))
        let marker = nsLine.substring(with: match.range(at: 2))

        return .continueTask(prefix: indent + marker + " [ ] ")
    }

    // MARK: - Inline Wrapper Toggle

    /// Result of an inline wrapper toggle: replace `replaceRange` in the text
    /// with `replacement`, then select `selectionAfter` (post-edit coordinates).
    public struct WrapperAction {
        public let replaceRange: NSRange
        public let replacement: String
        public let selectionAfter: NSRange

        public init(replaceRange: NSRange, replacement: String, selectionAfter: NSRange) { self.replaceRange = replaceRange; self.replacement = replacement; self.selectionAfter = selectionAfter }
    }

    /// Toggle an inline Markdown wrapper (`**`, `*`, `~~`, `` ` ``) around
    /// `selection` in `text`:
    /// - selection includes the wrappers (`**bold**` selected) → unwrap
    /// - wrappers flank the selection (`bold` selected in `**bold**`) → unwrap
    /// - plain selection → wrap it, keeping the inner text selected
    /// - caret only → insert an empty pair with the caret in the middle, or remove the pair it is in
    public static func toggleWrapper(_ wrapper: String, in text: String, selection: NSRange) -> WrapperAction {
        let ns = text as NSString
        let wrapLen = (wrapper as NSString).length

        guard selection.length > 0 else {
            if isInsideEmptyPair(wrapper, in: ns, at: selection.location) {
                return WrapperAction(
                    replaceRange: NSRange(location: selection.location - wrapLen, length: 2 * wrapLen),
                    replacement: "",
                    selectionAfter: NSRange(location: selection.location - wrapLen, length: 0)
                )
            }
            return WrapperAction(
                replaceRange: selection,
                replacement: wrapper + wrapper,
                selectionAfter: NSRange(location: selection.location + wrapLen, length: 0)
            )
        }

        let selectedStr = ns.substring(with: selection)
        let nsSelected = selectedStr as NSString

        // Unwrap: selection includes the wrappers
        if nsSelected.length >= wrapLen * 2,
           nsSelected.substring(to: wrapLen) == wrapper,
           nsSelected.substring(from: nsSelected.length - wrapLen) == wrapper {
            let inner = nsSelected.substring(with: NSRange(location: wrapLen, length: nsSelected.length - wrapLen * 2))
            return WrapperAction(
                replaceRange: selection,
                replacement: inner,
                selectionAfter: NSRange(location: selection.location, length: (inner as NSString).length)
            )
        }

        // Unwrap: wrappers flank the selection
        let beforeStart = selection.location - wrapLen
        let afterEnd = selection.location + selection.length
        if beforeStart >= 0, afterEnd + wrapLen <= ns.length,
           ns.substring(with: NSRange(location: beforeStart, length: wrapLen)) == wrapper,
           ns.substring(with: NSRange(location: afterEnd, length: wrapLen)) == wrapper {
            return WrapperAction(
                replaceRange: NSRange(location: beforeStart, length: selection.length + wrapLen * 2),
                replacement: selectedStr,
                selectionAfter: NSRange(location: beforeStart, length: selection.length)
            )
        }

        // Unwrap: selection sits strictly inside a wrapped span (e.g. one word
        // of `**bolded text**` selected — critical in Render mode where the
        // markers are invisible). The whole enclosing span unwraps.
        if let span = enclosingWrapperSpan(wrapper, in: ns, around: selection) {
            let inner = ns.substring(with: NSRange(location: span.location + wrapLen, length: span.length - wrapLen * 2))
            return WrapperAction(
                replaceRange: span,
                replacement: inner,
                selectionAfter: NSRange(location: selection.location - wrapLen, length: selection.length)
            )
        }

        // Wrap
        return WrapperAction(
            replaceRange: selection,
            replacement: wrapper + selectedStr + wrapper,
            selectionAfter: NSRange(location: selection.location + wrapLen, length: selection.length)
        )
    }

    /// How many times `unit` is repeated right before and right after `range`.
    static func runs(of unit: unichar, around range: NSRange, in text: NSString) -> (before: Int, after: Int) {
        var before = 0, after = 0
        while range.location - before > 0, text.character(at: range.location - before - 1) == unit { before += 1 }
        while NSMaxRange(range) + after < text.length, text.character(at: NSMaxRange(range) + after) == unit { after += 1 }
        return (before, after)
    }

    /// Whether a run of `count` delimiter characters includes `wrapper`: three stars are
    /// bold and italic, two are only bold.
    static func delimiters(_ count: Int, include wrapper: String) -> Bool {
        switch wrapper {
        case "*": count == 1 || count == 3
        case "**": count == 2 || count == 3
        default: count == wrapper.utf16.count
        }
    }

    /// Whether the caret is between delimiters that the caret-only toggle inserted.
    static func isInsideEmptyPair(_ wrapper: String, in text: NSString, at location: Int) -> Bool {
        guard let unit = wrapper.utf16.first else { return false }
        let runs = runs(of: unit, around: NSRange(location: location, length: 0), in: text)
        return runs.before == runs.after && delimiters(runs.before, include: wrapper)
    }

    /// Finds a `wrapper…wrapper` span on the selection's line whose inner text
    /// fully contains the selection, or `nil`.
    private static func enclosingWrapperSpan(_ wrapper: String, in text: NSString, around selection: NSRange) -> NSRange? {
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: selection)
        guard selection.location + selection.length <= contentsEnd else { return nil }

        let lineRange = NSRange(location: lineStart, length: contentsEnd - lineStart)
        let line = text.substring(with: lineRange)
        let escaped = NSRegularExpression.escapedPattern(for: wrapper)
        guard let regex = try? NSRegularExpression(pattern: escaped + "(.+?)" + escaped) else { return nil }

        for match in regex.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            guard match.numberOfRanges >= 2 else { continue }
            let inner = NSRange(location: lineStart + match.range(at: 1).location,
                                length: match.range(at: 1).length)
            if selection.location >= inner.location,
               selection.location + selection.length <= inner.location + inner.length {
                return NSRange(location: lineStart + match.range.location, length: match.range.length)
            }
        }
        return nil
    }

    // MARK: - Paste URL Over Selection

    /// If `pasted` looks like a web URL and `selection` is a single line of
    /// text, returns the Markdown link that should replace the selection
    /// (`[selection](url)`), or `nil` to let the paste proceed normally.
    ///
    /// Scheme-less `www.` URLs get `https://` prepended in the link target so
    /// the resulting link opens externally instead of resolving as relative.
    public static func linkifyPaste(selection: String, pasted: String) -> String? {
        let url = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selection.isEmpty,
              !selection.contains("\n"),
              !url.isEmpty,
              !url.contains(where: \.isWhitespace),
              url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("www.")
        else { return nil }

        // Bracket characters in the selection would produce broken link syntax.
        guard !selection.contains("["), !selection.contains("]") else { return nil }

        let target = url.hasPrefix("www.") ? "https://" + url : url
        return "[\(selection)](\(target))"
    }

    // MARK: - List Renumbering

    /// After indent/outdent, renumber ordered list items in the contiguous block.
    /// Call with the text AFTER indent/outdent has been applied. Preserves a top-level
    /// run's existing starting number unless `startAtOneForRoot` is true; nested runs
    /// start at 1.
    /// - Returns: (blockRange, replacement) or nil if no changes needed
    public static func renumberListBlock(
        in text: String,
        around location: Int
    ) -> (range: NSRange, replacement: String)? {
        renumberListBlock(in: text, around: location, startAtOneForRoot: false)
    }

    public static func renumberListBlock(
        in text: String,
        around location: Int,
        startAtOneForRoot: Bool
    ) -> (range: NSRange, replacement: String)? {
        let ns = text as NSString
        guard !text.isEmpty else { return nil }
        let loc = max(0, min(location, ns.length > 0 ? ns.length - 1 : 0))

        // Collect all lines
        var allLines: [(content: String, start: Int, contentsEnd: Int)] = []
        var pos = 0
        while pos < ns.length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                            for: NSRange(location: pos, length: 0))
            let lineRange = NSRange(location: start, length: contentsEnd - start)
            allLines.append((ns.substring(with: lineRange), start, contentsEnd))
            if end <= pos { break }
            pos = end
        }

        // Find which line contains loc
        var currentIdx = allLines.count - 1
        for (i, l) in allLines.enumerated() {
            if loc >= l.start && loc <= l.contentsEnd {
                currentIdx = i
                break
            }
        }

        guard currentIdx < allLines.count, isListLine(allLines[currentIdx].content) else { return nil }

        // Find contiguous list block
        var startIdx = currentIdx
        while startIdx > 0 && isListLine(allLines[startIdx - 1].content) {
            startIdx -= 1
        }
        var endIdx = currentIdx
        while endIdx < allLines.count - 1 && isListLine(allLines[endIdx + 1].content) {
            endIdx += 1
        }

        // Renumber ordered list items
        let orderedRegex = orderedListRegex
        var minIndent = Int.max
        for i in startIdx...endIdx {
            let content = allLines[i].content
            if let match = orderedRegex.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)) {
                minIndent = min(minIndent, match.range(at: 1).length)
            }
        }
        var countersByIndent: [Int: Int] = [:]
        var lastIndent = -1
        var anyChanged = false
        var newContents: [String] = []

        for i in startIdx...endIdx {
            let content = allLines[i].content
            let nsContent = content as NSString
            let range = NSRange(location: 0, length: nsContent.length)

            if let match = orderedRegex.firstMatch(in: content, range: range),
               match.numberOfRanges >= 3 {
                let indent = nsContent.substring(with: match.range(at: 1))
                let numberStr = nsContent.substring(with: match.range(at: 2))
                let indentCount = indent.count

                // Clear deeper counters when at same or shallower level
                if indentCount <= lastIndent {
                    for key in countersByIndent.keys where key > indentCount {
                        countersByIndent.removeValue(forKey: key)
                    }
                }

                // Skip renumbering past CommonMark's 9-digit ordered-list limit to avoid overflow.
                guard numberStr.count <= 9, let parsed = Int(numberStr), parsed >= 0, parsed <= 999_999_999 else {
                    countersByIndent.removeValue(forKey: indentCount)
                    lastIndent = indentCount
                    newContents.append(content)
                    continue
                }
                if let existing = countersByIndent[indentCount], existing >= 999_999_999 {
                    countersByIndent.removeValue(forKey: indentCount)
                    lastIndent = indentCount
                    newContents.append(content)
                    continue
                }

                let counter: Int
                if let existing = countersByIndent[indentCount] {
                    counter = existing + 1
                } else if i == currentIdx, startAtOneForRoot {
                    counter = 1
                } else if i == currentIdx, lastIndent >= 0, indentCount > minIndent {
                    counter = 1
                } else {
                    counter = parsed
                }
                lastIndent = indentCount
                countersByIndent[indentCount] = counter

                if counter != parsed {
                    anyChanged = true
                    newContents.append(nsContent.replacingCharacters(in: match.range(at: 2), with: "\(counter)"))
                } else {
                    newContents.append(content)
                }
            } else {
                // Unordered/task item — ends ordered runs at the same or deeper indent.
                let indentCount = content.prefix(while: { $0 == " " || $0 == "\t" }).count
                if indentCount <= lastIndent {
                    for key in countersByIndent.keys where key >= indentCount {
                        countersByIndent.removeValue(forKey: key)
                    }
                }
                newContents.append(content)
                lastIndent = indentCount
            }
        }

        guard anyChanged else { return nil }

        let blockStart = allLines[startIdx].start
        let blockEnd = allLines[endIdx].contentsEnd
        var joined = ""
        for offset in 0..<newContents.count {
            if offset > 0 {
                let prevLineEnd = allLines[startIdx + offset - 1].contentsEnd
                let thisLineStart = allLines[startIdx + offset].start
                if thisLineStart > prevLineEnd {
                    joined += ns.substring(with: NSRange(location: prevLineEnd, length: thisLineStart - prevLineEnd))
                } else {
                    joined += "\n"
                }
            }
            joined += newContents[offset]
        }
        return (range: NSRange(location: blockStart, length: blockEnd - blockStart),
                replacement: joined)
    }

    // MARK: - Private Helpers

    private static func line(
        at location: Int,
        in text: String
    ) -> (content: String, range: NSRange)? {
        let ns = text as NSString
        guard location >= 0, location <= ns.length else { return nil }
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                        for: NSRange(location: location, length: 0))
        let lineRange = NSRange(location: start, length: contentsEnd - start)
        return (ns.substring(with: lineRange), lineRange)
    }

    private static func isListLine(_ line: String) -> Bool {
        listPrefixLength(line) > 0
    }

    /// Returns the length of the list prefix (indentation + marker + trailing space),
    /// or 0 if the line is not a list item.
    private static func listPrefixLength(_ line: String) -> Int {
        let range = NSRange(location: 0, length: (line as NSString).length)
        guard let match = listPrefixRegex.firstMatch(in: line, options: [], range: range) else { return 0 }
        return match.range.length
    }

    private static func blockquotePrefix(of line: String) -> String? {
        let range = NSRange(location: 0, length: (line as NSString).length)
        guard let match = blockquotePrefixRegex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges >= 2 else { return nil }
        return (line as NSString).substring(with: match.range(at: 1))
    }

    private static func isEmptyBlockquoteLine(_ line: String) -> Bool {
        let range = NSRange(location: 0, length: (line as NSString).length)
        return emptyBlockquoteRegex.firstMatch(in: line, options: [], range: range) != nil
    }

    private static func isTaskLine(_ line: String) -> Bool {
        return taskLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    private static func isEmptyTaskLine(_ line: String) -> Bool {
        return emptyTaskLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }
}
