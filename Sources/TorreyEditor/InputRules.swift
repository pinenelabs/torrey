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
            let bounds = NSRange(location: 0, length: body.utf16.count)
            if let task = taskReturnRegex.firstMatch(in: body, range: bounds) { return task.range.length }
            if isEmptyTaskLine(body) { return body.utf16.count }
            return listPrefixLength(body)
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
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              isListLine(lineContent) else { return nil }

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
        // Backspace arrives as replacement "" with range.length >= 1
        // Only intercept single-character deletes (no selection)
        guard range.length == 1 else { return nil }

        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              isListLine(lineContent) else { return nil }

        // The deletion starts one character before the caret. Comparing that
        // start would mistake deletion of the first content character for an
        // attempt to delete the list prefix.
        let cursorOffsetInLine = NSMaxRange(range) - lineRange.location
        let prefixLength = listPrefixLength(lineContent)

        // Only intercept when the pre-edit caret is within the prefix area
        guard cursorOffsetInLine <= prefixLength else { return nil }

        // Only outdent if there's leading whitespace to remove
        let leadingSpaces = lineContent.prefix(while: { $0 == " " }).count
        guard leadingSpaces > 0 else { return nil }

        let toRemove = min(leadingSpaces, tabWidth)
        let outdented = String(lineContent.dropFirst(toRemove))
        let newCursorOffset = max(0, cursorOffsetInLine - toRemove)
        return TabAction(replaceRange: lineRange, replacement: outdented, cursorOffset: newCursorOffset)
    }

    // MARK: - Shift-Tab Outdent

    /// Handle a Shift-Tab keypress at a list item's line start.
    ///
    /// - Returns: `(deleteRange, replacement)` where `deleteRange` is the leading
    ///   whitespace to remove and `replacement` is always `""`, or `nil` if not applicable.
    public static func handleShiftTab(
        in text: String,
        range: NSRange,
        tabWidth: Int
    ) -> (deleteRange: NSRange, replacement: String)? {
        guard let (lineContent, lineRange) = line(at: range.location, in: text),
              isListLine(lineContent) else { return nil }

        let leadingSpaces = lineContent.prefix(while: { $0 == " " }).count
        guard leadingSpaces > 0 else { return nil }

        let toRemove = min(leadingSpaces, tabWidth)
        return (deleteRange: NSRange(location: lineRange.location, length: toRemove), replacement: "")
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
    /// - caret only → insert an empty pair with the caret in the middle
    public static func toggleWrapper(_ wrapper: String, in text: String, selection: NSRange) -> WrapperAction {
        let ns = text as NSString
        let wrapLen = (wrapper as NSString).length

        guard selection.length > 0 else {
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
    /// Call with the text AFTER indent/outdent has been applied.
    /// - Returns: (blockRange, replacement) or nil if no changes needed
    public static func renumberListBlock(
        in text: String,
        around location: Int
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
        var countersByIndent: [Int: Int] = [:]
        var lastIndent = -1
        var anyChanged = false
        var newContents: [String] = []

        for i in startIdx...endIdx {
            let content = allLines[i].content
            let nsContent = content as NSString
            let range = NSRange(location: 0, length: nsContent.length)

            if let match = orderedRegex.firstMatch(in: content, range: range),
               match.numberOfRanges >= 6 {
                let indent = nsContent.substring(with: match.range(at: 1))
                let numberStr = nsContent.substring(with: match.range(at: 2))
                let delimiter = nsContent.substring(with: match.range(at: 3))
                let spacing = nsContent.substring(with: match.range(at: 4))
                let rest = nsContent.substring(with: match.range(at: 5))
                let indentCount = indent.count

                // Clear deeper counters when at same or shallower level
                if indentCount <= lastIndent {
                    for key in countersByIndent.keys where key > indentCount {
                        countersByIndent.removeValue(forKey: key)
                    }
                }
                lastIndent = indentCount

                let counter = (countersByIndent[indentCount] ?? 0) + 1
                countersByIndent[indentCount] = counter

                if counter != Int(numberStr) { anyChanged = true }
                newContents.append("\(indent)\(counter)\(delimiter) \(spacing)\(rest)")
            } else {
                // Unordered/task item — track indent but don't affect ordered counters
                let indentCount = content.prefix(while: { $0 == " " || $0 == "\t" }).count
                if indentCount <= lastIndent {
                    for key in countersByIndent.keys where key > indentCount {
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
        return (range: NSRange(location: blockStart, length: blockEnd - blockStart),
                replacement: newContents.joined(separator: "\n"))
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
