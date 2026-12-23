import Foundation
import Torrey

/// Source edits used by native editor adapters. Ranges are always UTF-16, while
/// `difference` stops at Character boundaries to preserve composed input.
public enum MarkdownEditing {
    /// Whether `a` and `b` hold the same UTF-16 code units. Swift's `==` treats canonically
    /// equivalent text (`é` and `e` + U+0301) as equal; source identity must not. Two native
    /// strings (which cannot hold a lone surrogate) compare their UTF-8 with `memcmp`;
    /// anything else compares UTF-16 through NSString, which never repairs a lone surrogate.
    public static func sameText(_ a: String, _ b: String) -> Bool {
        let fast = a.utf8.withContiguousStorageIfAvailable { x in
            b.utf8.withContiguousStorageIfAvailable { y -> Bool in
                guard x.count == y.count else { return false }
                guard x.count > 0, let p = x.baseAddress, let q = y.baseAddress, p != q else { return true }
                return memcmp(p, q, x.count) == 0
            }
        }
        if let fast, let result = fast { return result }
        return sameUnits(a as NSString, b as NSString)
    }

    /// Whether two NSStrings hold the same UTF-16 code units.
    public static func sameUnits(_ x: NSString, _ y: NSString) -> Bool {
        if x === y { return true }
        let length = x.length
        guard length == y.length else { return false }
        let chunk = 1024
        var left = [unichar](repeating: 0, count: chunk), right = [unichar](repeating: 0, count: chunk)
        var location = 0
        while location < length {
            let range = NSRange(location: location, length: min(chunk, length - location))
            x.getCharacters(&left, range: range)
            y.getCharacters(&right, range: range)
            if memcmp(left, right, range.length * MemoryLayout<unichar>.size) != 0 { return false }
            location = NSMaxRange(range)
        }
        return true
    }

    public struct Change: Equatable {
        public let range: NSRange
        public let replacement: String
        /// Optional selection in the resulting source, using UTF-16 offsets.
        /// When absent, callers may place the caret immediately after the replacement.
        public let selectionAfter: NSRange?

        public init(range: NSRange, replacement: String, selectionAfter: NSRange? = nil) {
            self.range = range
            self.replacement = replacement
            self.selectionAfter = selectionAfter
        }
    }

    /// Preserve the native input range when repeated characters admit
    /// several equivalent edits. The same display string can place a Return
    /// on opposite sides of a hidden Markdown delimiter. Autocorrection and
    /// composition may also replace more than the proposed input.
    /// Returns nil for identical UTF-16 text. Otherwise, an exact proposal
    /// takes precedence over the difference computed at Character boundaries.
    public static func nativeDifference(from before: String, to after: String, proposed: Change?) -> Change? {
        guard let difference = difference(from: before, to: after, preservingCodeUnits: true) else { return nil }
        return verified(proposed, for: difference, from: before, to: after) ?? difference
    }

    static func verified(_ proposed: Change?, for difference: Change, from before: String, to after: String) -> Change? {
        guard let proposed else { return nil }
        if proposed.range == difference.range, sameText(proposed.replacement, difference.replacement) { return proposed }
        let range = proposed.range
        let length = before.utf16.count
        guard range.location >= 0, range.location <= length, range.length >= 0, range.length <= length - range.location,
              length - range.length + proposed.replacement.utf16.count == after.utf16.count,
              !splitsSurrogatePair(at: range.location, in: before as NSString),
              !splitsSurrogatePair(at: NSMaxRange(range), in: before as NSString),
              sameText(before.replacingUTF16Range(range, with: proposed.replacement), after) else { return nil }
        return proposed
    }

    static func splitsSurrogatePair(at offset: Int, in text: NSString) -> Bool {
        offset > 0 && offset < text.length && UTF16.isTrailSurrogate(text.character(at: offset))
    }

    /// The change from `before` to `after` at Character boundaries. By default,
    /// canonically equal strings have no change.
    ///
    /// Characters are compared only on the lines where the UTF-16 code units
    /// differ: outside them both strings hold the same code units, and a line
    /// break ends every grapheme cluster and normalization run, so the result
    /// equals comparing the Characters of the whole strings (seconds for
    /// multi-megabyte NSString-backed sources).
    /// - Parameter preservingCodeUnits: Includes normalization-only changes,
    ///   while retaining Character boundaries, for exact source undo history.
    public static func difference(from before: String, to after: String, preservingCodeUnits: Bool = false) -> Change? {
        let old = before as NSString, new = after as NSString
        guard old !== new, let units = codeUnitDifference(from: old, to: new) else { return nil }
        let prefix = units.range.location, suffix = old.length - NSMaxRange(units.range)
        // The line holding the last unit of the common prefix starts a line in
        // both strings, and its terminator cannot pair with what follows.
        let start = prefix > 0 ? old.lineRange(for: NSRange(location: prefix - 1, length: 0)).location : 0
        func distanceFromEnd(_ text: NSString) -> Int {
            let end = text.length - suffix
            guard end < text.length else { return 0 }
            return text.length - NSMaxRange(text.lineRange(for: NSRange(location: end, length: 0)))
        }
        let fromEnd = min(distanceFromEnd(old), distanceFromEnd(new))
        guard let change = characterDifference(
            from: old.substring(with: NSRange(location: start, length: old.length - fromEnd - start)),
            to: new.substring(with: NSRange(location: start, length: new.length - fromEnd - start)),
            preservingCodeUnits: preservingCodeUnits) else { return nil }
        return Change(range: NSRange(location: start + change.range.location, length: change.range.length),
                      replacement: change.replacement)
    }

    /// The single replacement turning `old` into `new` by UTF-16 code units:
    /// their common prefix and suffix, never splitting a surrogate pair. Nil
    /// when the code units are equal. Linear, comparing 4K-unit chunks.
    public static func codeUnitDifference(from old: NSString, to new: NSString) -> Change? {
        let shorter = min(old.length, new.length)
        let chunk = 4096
        var a = [unichar](repeating: 0, count: chunk), b = [unichar](repeating: 0, count: chunk)
        var prefix = 0
        scan: while prefix < shorter {
            let count = min(chunk, shorter - prefix)
            old.getCharacters(&a, range: NSRange(location: prefix, length: count))
            new.getCharacters(&b, range: NSRange(location: prefix, length: count))
            if memcmp(a, b, count * MemoryLayout<unichar>.stride) != 0 {
                for index in 0..<count where a[index] != b[index] { prefix += index; break scan }
            }
            prefix += count
        }
        if prefix == shorter && old.length == new.length { return nil }
        var suffix = 0
        scan: while suffix < shorter - prefix {
            let count = min(chunk, shorter - prefix - suffix)
            old.getCharacters(&a, range: NSRange(location: old.length - suffix - count, length: count))
            new.getCharacters(&b, range: NSRange(location: new.length - suffix - count, length: count))
            if memcmp(a, b, count * MemoryLayout<unichar>.stride) != 0 {
                for index in (0..<count).reversed() where a[index] != b[index] { suffix += count - 1 - index; break scan }
            }
            suffix += count
        }
        // Keep surrogate pairs whole on both sides of the change.
        if prefix > 0, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        return Change(range: NSRange(location: prefix, length: old.length - suffix - prefix),
                      replacement: new.substring(with: NSRange(location: prefix, length: new.length - suffix - prefix)))
    }

    /// `difference` by comparing the Characters of the whole strings.
    private static func characterDifference(from before: String, to after: String, preservingCodeUnits: Bool) -> Change? {
        guard preservingCodeUnits ? !(before as NSString).isEqual(to: after) : before != after else { return nil }
        func same(_ a: Character, _ b: Character) -> Bool {
            preservingCodeUnits ? String(a).utf16.elementsEqual(String(b).utf16) : a == b
        }
        let old = Array(before), new = Array(after)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), same(old[prefix], new[prefix]) { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix,
              same(old[old.count - suffix - 1], new[new.count - suffix - 1]) { suffix += 1 }
        return Change(range: NSRange(location: String(old.prefix(prefix)).utf16.count,
            length: String(old[prefix..<(old.count - suffix)]).utf16.count),
            replacement: String(new[prefix..<(new.count - suffix)]))
    }

    /// Completes a typed third backtick on an otherwise empty line and places
    /// the caret inside the fenced block. Pasted text and existing code stay literal.
    public static func completingCodeFence(in text: String, selection: NSRange, replacement: String,
                                           startingAt bodyStart: Int = 0) -> Change? {
        let ns = text as NSString
        guard replacement == "`", selection.length == 0,
              selection.location >= max(0, bodyStart), selection.location <= ns.length else { return nil }
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: selection)
        guard selection.location == contentsEnd else { return nil }
        let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
        let indent = String(line.prefix(while: { $0 == " " }))
        guard indent.count <= 3, line == indent + "``", !isInsideFence(text, at: start, startingAt: bodyStart) else { return nil }
        let ending = ns.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
        let newline = ending.isEmpty ? (lineParts(text).first { !$0.ending.isEmpty }?.ending ?? "\n") : ending

        let insertion = "`" + newline + indent + newline + indent + "```"
        return Change(range: selection, replacement: insertion,
                      selectionAfter: NSRange(location: selection.location + 1 + newline.utf16.count + indent.utf16.count, length: 0))
    }

    /// Wraps the rest of a line in a fenced block when a typed third backtick
    /// follows two at its start, instead of turning that text into an info
    /// string. The result equals `fencedBlock` applied to the line without
    /// the two backticks; the caret lands at the start of the code.
    public static func wrappingLineInCodeFence(in text: String, selection: NSRange, replacement: String,
                                               startingAt bodyStart: Int = 0) -> Change? {
        let ns = text as NSString
        guard replacement == "`", selection.length == 0,
              selection.location >= max(0, bodyStart) + 2, selection.location <= ns.length else { return nil }
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: selection)
        // Only at column 0, where a fence opens a block (`FencedCodeBlock`):
        // an indented line may continue a list item and must stay in it.
        guard selection.location < contentsEnd, selection.location - start == 2,
              ns.substring(with: NSRange(location: start, length: 2)) == "``",
              ns.substring(with: NSRange(location: selection.location, length: contentsEnd - selection.location))
                .contains(where: { !$0.isWhitespace }),
              renderedFencedBlock(containingLineAt: start, in: ns, startingAt: bodyStart) == nil else { return nil }
        let ticks = NSRange(location: selection.location - 2, length: 2)
        let unwrapped = ns.replacingCharacters(in: ticks, with: "")
        let block = fencedBlock(in: unwrapped, selection: NSRange(location: ticks.location, length: 0))
        let opening = lineParts(block.replacement)[0]
        return Change(range: NSRange(location: block.range.location, length: block.range.length + ticks.length),
                      replacement: block.replacement,
                      selectionAfter: NSRange(location: block.range.location + opening.body.utf16.count
                                              + opening.ending.utf16.count, length: 0))
    }

    /// Leaves a fenced block from its empty final body line, preserving the
    /// code and inserting a new editable line immediately below the closing fence.
    public static func exitingCodeFence(in text: String, selection: NSRange, startingAt bodyStart: Int = 0) -> Change? {
        let ns = text as NSString
        guard selection.length == 0, selection.location >= 0, selection.location < ns.length else { return nil }
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: selection)
        guard selection.location <= contentsEnd, end < ns.length,
              ns.substring(with: NSRange(location: start, length: contentsEnd - start))
                .trimmingCharacters(in: .whitespaces).isEmpty,
              let opening = openingFenceLocation(in: text, at: start, startingAt: bodyStart) else { return nil }

        let openingLine = ns.substring(with: ns.lineRange(for: NSRange(location: opening, length: 0)))
            .drop(while: { $0 == " " })
        guard let marker = openingLine.first else { return nil }
        let openingCount = openingLine.prefix(while: { $0 == marker }).count
        var closingEnd = 0, closingContentsEnd = 0
        ns.getLineStart(nil, end: &closingEnd, contentsEnd: &closingContentsEnd,
                        for: NSRange(location: end, length: 0))
        let closingLine = ns.substring(with: NSRange(location: end, length: closingContentsEnd - end))
        let closingBody = closingLine.drop(while: { $0 == " " })
        let closingCount = closingBody.prefix(while: { $0 == marker }).count
        guard closingLine.count - closingBody.count <= 3, closingCount >= openingCount,
              closingBody.dropFirst(closingCount).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

        let newline = closingEnd > closingContentsEnd
            ? ns.substring(with: NSRange(location: closingContentsEnd, length: closingEnd - closingContentsEnd))
            : ns.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
        return Change(range: NSRange(location: closingContentsEnd, length: 0), replacement: newline,
                      selectionAfter: NSRange(location: closingContentsEnd + newline.utf16.count, length: 0))
    }

    /// Removes a closed fenced block whose code is empty or only white space,
    /// both fences included, when the caret (in source coordinates) sits on
    /// one of its code lines. With the fences shown, the start of the closing
    /// fence's line counts too; with them hidden, the end of that line does
    /// when the last code line's end maps there. A blank line the block
    /// leaves doubled is removed with it. Nil for every other caret.
    public static func deletingEmptyCodeBlock(in text: String, caret: Int, fencesShown: Bool,
                                              startingAt bodyStart: Int = 0) -> Change? {
        let ns = text as NSString
        guard caret >= max(0, bodyStart), caret <= ns.length, ns.length > 0 else { return nil }
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
        let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
        let onClosing: Bool
        if isBlank {
            onClosing = false
        } else if line.drop(while: { $0 == " " }).first.map({ $0 == "`" || $0 == "~" }) == true,
                  fencesShown ? caret == start : caret == contentsEnd {
            onClosing = true
        } else {
            return nil
        }
        guard let block = renderedFencedBlock(containingLineAt: start, in: ns, startingAt: bodyStart),
              case let opening = block.range.location, let closing = block.closingLine,
              onClosing ? start == closing.location : start >= block.content.location && start < closing.location,
              case let content = ns.substring(with: block.content),
              content.allSatisfy({ $0 == " " || $0 == "\t" || $0.isNewline }),
              // Hidden fences keep a lone empty line's terminator, so the
              // closing line's end is then the line below the block.
              fencesShown || !onClosing || content != "\n"
        else { return nil }

        func isBlankLine(at location: Int) -> Bool {
            var lineEnd = 0
            ns.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: location, length: 0))
            return ns.substring(with: NSRange(location: location, length: lineEnd - location))
                .allSatisfy { $0 == " " || $0 == "\t" }
        }
        var closingEnd = 0
        ns.getLineStart(nil, end: &closingEnd, contentsEnd: nil, for: NSRange(location: closing.location, length: 0))
        var range = NSRange(location: opening, length: closingEnd - opening)
        let previousLine = opening > 0 ? ns.lineRange(for: NSRange(location: opening - 1, length: 0)).location : nil
        let previousIsBlank = previousLine.map(isBlankLine(at:))
        if closingEnd < ns.length {
            // Text that followed one blank line keeps exactly one.
            if previousIsBlank ?? true, isBlankLine(at: closingEnd) {
                range.length = NSMaxRange(ns.lineRange(for: NSRange(location: closingEnd, length: 0))) - opening
            }
        } else if let previousLine, previousIsBlank == true, previousLine >= bodyStart {
            // At the end, the blank line that separated the block goes too.
            range = NSRange(location: previousLine, length: ns.length - previousLine)
        }
        return Change(range: range, replacement: "", selectionAfter: NSRange(location: range.location, length: 0))
    }

    /// For a deletion of `range` that would leave a closed fenced block with
    /// no code line at all (an invisible block once its fences are hidden),
    /// the range that keeps one empty code line instead. Nil when the
    /// deletion does not do that.
    public static func keepingCodeBlockLine(deleting range: NSRange, in text: String,
                                            startingAt bodyStart: Int = 0) -> NSRange? {
        let ns = text as NSString
        guard range.length > 0, range.location >= max(0, bodyStart), NSMaxRange(range) < ns.length else { return nil }
        // Only a range from a line start to a fence-like line can be a block's whole code.
        let previous = range.location > 0 ? ns.character(at: range.location - 1) : 0
        guard previous == 10 || previous == 13 else { return nil }
        var end = NSMaxRange(range)
        while end < ns.length, end - NSMaxRange(range) < 3, ns.character(at: end) == 32 { end += 1 }
        guard end < ns.length, [96, 126].contains(ns.character(at: end)),
              let block = renderedFencedBlock(containingLineAt: range.location, in: ns, startingAt: bodyStart),
              block.isClosed, block.content == range else { return nil }
        let content = ns.substring(with: range)
        let terminator = content.hasSuffix("\r\n") ? 2 : 1
        return NSRange(location: range.location, length: range.length - terminator)
    }

    /// The fenced block holding the line that starts at `lineStart`, by the
    /// renderer's own definition of a block (`FencedCodeBlock`), so an edit
    /// acts on the block the user sees. A fence line inside a longer fence
    /// is that block's code, not a block of its own.
    static func renderedFencedBlock(containingLineAt lineStart: Int, in text: NSString,
                                    startingAt bodyStart: Int = 0) -> FencedCodeBlock? {
        FencedCodeBlock.blocks(in: text, startingAt: max(0, bodyStart)).first {
            lineStart >= $0.range.location && (lineStart < NSMaxRange($0.range) || !$0.isClosed)
        }
    }

    /// Whether `prefix`, a displayed line's text before the caret, is a heading
    /// marker being typed at the line's visible start: up to three spaces and
    /// one to six `#`. Adapters check it before `settingHeadingLevel`.
    public static func isTypedHeadingMarker(_ prefix: String) -> Bool {
        prefix.range(of: #"^ {0,3}#{1,6}$"#, options: .regularExpression) != nil
    }

    /// The space typed at `location` after a heading marker at a line's
    /// visible start makes the line a heading of that marker's level, with
    /// one marker at the source line start: a marker the line already had
    /// goes, whether after the caret (`###|# Title`) or, with the syntax
    /// hidden, before it (`# ###|Title`), and hidden leading emphasis,
    /// strikethrough, code or link delimiters move behind the new marker
    /// (`**###|Bold**` → `### **Bold**`). The caret lands after the marker's
    /// space. Nil when ordinary typing already gives that line, and for any
    /// other line (lists, quotes, code).
    /// - Parameter syntaxHidden: The line's Markdown syntax is not displayed,
    ///   so a marker or delimiters before the typed hashes were invisible.
    ///   The caller has checked the displayed prefix (`isTypedHeadingMarker`).
    public static func settingHeadingLevel(in text: String, typingSpaceAt location: Int, syntaxHidden: Bool,
                                           startingAt bodyStart: Int = 0) -> Change? {
        let ns = text as NSString
        guard location >= max(0, bodyStart), location <= ns.length else { return nil }
        var start = 0, contentsEnd = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        guard start >= bodyStart, location - start <= 24 else { return nil }
        let before = ns.substring(with: NSRange(location: start, length: location - start)) as NSString
        let pattern = syntaxHidden ? #"^( {0,3})(#{1,6}[ \t]+)?([*_~`\[]*)(#{1,6})$"# : #"^( {0,3})()()(#{1,6})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length))
        else { return nil }
        let indent = before.substring(with: match.range(at: 1))
        let delimiters = before.substring(with: match.range(at: 3))
        let marker = before.substring(with: match.range(at: 4))
        let after = ns.substring(with: NSRange(location: location, length: contentsEnd - location))
        // A marker after the caret is the line's own only when nothing hidden
        // precedes the typed one; behind a hidden marker or delimiters it is
        // the title's visible text and stays.
        let existing = match.range(at: 2).length == 0 && delimiters.isEmpty
            ? after.range(of: #"^#{1,6}[ \t]+"#, options: .regularExpression) : nil
        guard match.range(at: 2).length > 0 || !delimiters.isEmpty || existing != nil,
              renderedFencedBlock(containingLineAt: start, in: ns, startingAt: bodyStart) == nil else { return nil }
        let rest = existing.map { String(after[$0.upperBound...]) } ?? after
        return Change(range: NSRange(location: start, length: contentsEnd - start),
                      replacement: indent + marker + " " + delimiters + rest,
                      selectionAfter: NSRange(location: start + indent.utf16.count + marker.utf16.count + 1, length: 0))
    }

    /// Where the caret goes when a heading's hidden marker is revealed: after
    /// the one to six hashes that start the line at `lineStart` (`##| Title`).
    /// Nil unless `lineStart` starts a line whose hashes white space follows
    /// (a heading map that no longer matches `text`).
    public static func headingMarkerEnd(in text: String, lineStart: Int) -> Int? {
        let ns = text as NSString
        guard lineStart >= 0, lineStart < ns.length,
              ns.lineRange(for: NSRange(location: lineStart, length: 0)).location == lineStart else { return nil }
        var end = lineStart
        while end < ns.length, end - lineStart <= 6, ns.character(at: end) == 35 { end += 1 }
        guard (1...6).contains(end - lineStart), end < ns.length, isHeadingSpace(ns.character(at: end)) else { return nil }
        return end
    }

    /// Backspace right after a lone `#` that starts a line and is followed by
    /// white space (`#| Title`) removes the marker and the white space, so
    /// deleting a revealed H1 marker leaves `Title`; the caret goes to the
    /// change's location. Nil for any other caret.
    public static func deletingLastHeadingHash(in text: String, caret: Int) -> Change? {
        guard caret >= 1, headingMarkerEnd(in: text, lineStart: caret - 1) == caret else { return nil }
        let ns = text as NSString
        var end = caret
        while end < ns.length, isHeadingSpace(ns.character(at: end)) { end += 1 }
        return Change(range: NSRange(location: caret - 1, length: end - caret + 1), replacement: "")
    }

    /// The white space a heading marker's hashes are followed by in the
    /// renderer (`HighlightTokenizer`'s `\h`): a tab or a space separator (Zs).
    private static func isHeadingSpace(_ unit: unichar) -> Bool {
        unit == 9 || Unicode.Scalar(unit)?.properties.generalCategory == .spaceSeparator
    }

    /// Whether the change from `old` to `new` lies strictly inside the line
    /// starting at `lineStart`: after its first character, before its line
    /// break, adding none. A revealed heading marker outlasts only such edits.
    public static func changeStaysInLine(from old: String, to new: String, lineStart: Int) -> Bool {
        let old = old as NSString
        guard let change = codeUnitDifference(from: old, to: new as NSString) else { return true }
        guard lineStart < old.length else { return false }
        var start = 0, end = 0, contentsEnd = 0
        old.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
        return start == lineStart && change.range.location > lineStart && NSMaxRange(change.range) <= contentsEnd
            && !change.replacement.contains(where: \.isNewline)
    }

    /// Compute a Return edit, preserving existing list-row splitting by default.
    /// - Parameter moveItemAtMarker: Text editors may opt in to moving a list
    ///   item down at or before its marker end. Apply `Change.selectionAfter`
    ///   to retain the caret's column. Lists adapters should keep the default.
    /// - Parameter bodyStart: The first body line when Render recognizes a metadata prefix.
    public static func returnChange(in text: String, selection: NSRange, moveItemAtMarker: Bool = false,
                                    startingAt bodyStart: Int = 0) -> Change {
        if isInsideFence(text, at: selection.location, startingAt: bodyStart) { return Change(range: selection, replacement: "\n") }
        if moveItemAtMarker, let edit = InputRules.listReturnEdit(source: text, selection: selection, kind: .paragraph, moveItemAtMarker: true, startingAt: bodyStart) {
            return Change(range: edit.replaceRange, replacement: edit.replacement, selectionAfter: edit.selectionAfter)
        }
        if let action = InputRules.handleTaskReturn(in: text, range: selection) {
            switch action {
            case .continueTask(let prefix): return Change(range: selection, replacement: "\n" + prefix)
            case .exitTask(let range): return Change(range: range, replacement: "")
            }
        }
        if let action = InputRules.handleBlockquoteReturn(in: text, range: selection) {
            switch action {
            case .continueQuote(let prefix): return Change(range: selection, replacement: "\n" + prefix)
            case .exitQuote(let range): return Change(range: range, replacement: "\n")
            }
        }
        let ns = text as NSString
        guard selection.location <= ns.length else { return Change(range: selection, replacement: "\n") }
        let lineRange = ns.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = ns.substring(with: lineRange) as NSString
        if let regex = try? NSRegularExpression(pattern: #"^([ \t]*)([-+*]|[0-9]+[.)])[ \t]+"#),
           let match = regex.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) {
            if line.substring(from: match.range.length).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Change(range: NSRange(location: lineRange.location, length: match.range.length), replacement: "")
            }
            var marker = line.substring(with: match.range(at: 2))
            if let last = marker.last, let value = Int(marker.dropLast()), value < Int.max { marker = "\(value + 1)\(last)" }
            return Change(range: selection, replacement: "\n" + line.substring(with: match.range(at: 1)) + marker + " ")
        }
        return Change(range: selection, replacement: "\n")
    }

    static func isInsideFence(_ text: String, at position: Int, startingAt bodyStart: Int = 0) -> Bool {
        openingFenceLocation(in: text, at: position, startingAt: bodyStart) != nil
    }

    static func openingFenceLocation(in text: String, at position: Int, startingAt bodyStart: Int = 0) -> Int? {
        let end = min(position, text.utf16.count)
        guard bodyStart >= 0, end >= bodyStart else { return nil }
        let ns = text as NSString
        var opening: (Character, Int, Int)?
        var offset = bodyStart
        while offset < end {
            var next = 0, contentsEnd = 0
            ns.getLineStart(nil, end: &next, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            defer { offset = next }
            // Only a possible fence needs a String or a grapheme walk. Keep
            // the original Character rules on candidate lines (including a
            // caret partway through the line or a combining mark on a tick).
            let stop = min(end, contentsEnd)
            var first = offset
            while first < stop, first - offset < 3, ns.character(at: first) == 32 { first += 1 }
            guard first < stop, [96, 126].contains(ns.character(at: first)) else { continue }
            let line = ns.substring(with: NSRange(location: first, length: stop - first))
            guard let marker = line.first, marker == "`" || marker == "~" else { continue }
            let count = line.prefix(while: { $0 == marker }).count
            guard count >= 3 else { continue }
            if let fence = opening {
                if marker == fence.0, count >= fence.1, line.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty { opening = nil }
            } else {
                // Like the renderer, reject a backtick fence whose info
                // string contains another backtick, including inline code.
                if marker == "`", line.dropFirst(count).utf8.contains(0x60) { continue }
                opening = (marker, count, offset)
            }
        }
        return opening?.2
    }

    /// Selection endpoints are exclusive: ending at the next line's start
    /// must not format that unselected line.
    static func selectedLineRange(in text: String, selection: NSRange) -> NSRange {
        let ns = text as NSString
        let first = ns.lineRange(for: NSRange(location: selection.location, length: 0))
        guard selection.length > 0 else { return first }
        let last = ns.lineRange(for: NSRange(location: NSMaxRange(selection) - 1, length: 0))
        return NSUnionRange(first, last)
    }

    /// Preserve every authored line terminator, including mixed LF/CRLF/CR.
    static func lineParts(_ text: String, preserving original: [(body: String, ending: String)] = [])
        -> [(body: String, ending: String)] {
        let ns = text as NSString
        if ns.length == 0 { return [("", "")] }
        var result: [(String, String)] = []
        var offset = 0
        while offset < ns.length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let body = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
            let ending = ns.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
            // A prefix edit can empty the line between a CR and an LF. Keep
            // both original lines for mapping even though they now form a CRLF.
            if ending == "\r\n", result.count + 1 < original.count,
               original[result.count].ending == "\r", original[result.count + 1].ending == "\n" {
                result.append((body, "\r"))
                result.append(("", "\n"))
            } else {
                result.append((body, ending))
            }
            offset = end
        }
        return result
    }

    /// Fences surround whole lines and exceed any backtick run in the selection.
    /// The fences take the place of the lines, so neighboring lines keep their
    /// separation: no blank line is added above or below.
    public static func fencedBlock(in text: String, selection: NSRange) -> Change {
        let ns = text as NSString
        let range = selectedLineRange(in: text, selection: selection)
        let content = ns.substring(with: range)
        var longest = 0, run = 0
        for character in content {
            if character == "`" { run += 1; longest = max(longest, run) } else { run = 0 }
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let newline = lineParts(text).first(where: { !$0.ending.isEmpty })?.ending ?? "\n"
        // The last line's own break goes after the block, so removing the fences brings it back.
        let ending = lineParts(content).last?.ending ?? ""
        let after = ending.isEmpty ? newline : ending
        return Change(range: range, replacement: fence + newline + content + (ending.isEmpty ? newline : "") + fence + after,
                      selectionAfter: NSRange(location: selection.location + fence.utf16.count + newline.utf16.count,
                                              length: selection.length))
    }

    public static func togglingLinePrefix(_ prefix: String, in text: String, selection: NSRange) -> Change {
        let ns = text as NSString
        let range = selectedLineRange(in: text, selection: selection)
        let content = ns.substring(with: range)
        let parts = lineParts(content)
        let lines = parts.map(\.body)
        let isHeading = prefix.first == "#"
        let isList = ["- ", "1. ", "- [ ] "].contains(prefix)
        let pattern = isHeading ? #"^(#{1,6})[ \t]+"# : #"^(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#
        let regex = (isHeading || isList) ? try? NSRegularExpression(pattern: pattern) : nil
        let remove = lines.allSatisfy { line in
            if !isHeading && !isList { return line.hasPrefix(prefix) }
            let body = line.drop(while: { $0 == " " || $0 == "\t" })
            if prefix == "1. " { return body.range(of: #"^[0-9]+[.)][ \t]+"#, options: .regularExpression) != nil }
            return body.hasPrefix(prefix)
        }
        let replacement = lines.enumerated().map { index, line in
            let indentation = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
            let body = String(line.dropFirst(indentation.count))
            if let regex {
                let ns = body as NSString
                let existing = regex.firstMatch(in: body, range: NSRange(location: 0, length: ns.length))?.range.length ?? 0
                let marker = remove ? "" : prefix == "1. " ? "\(index + 1). " : prefix
                return indentation + marker + ns.substring(from: existing)
            }
            return remove ? String(line.dropFirst(prefix.count)) : prefix + line
        }
        return Change(range: range, replacement: zip(replacement, parts).map { $0 + $1.ending }.joined())
    }

    /// Retains the selected content when prefixes change on whole lines. Each
    /// endpoint follows its own line, including partial selections and UTF-16 text.
    public static func selectionAfterLinePrefix(_ change: Change, in text: String, selection: NSRange) -> NSRange {
        let oldLines = lineParts((text as NSString).substring(with: change.range))
        var newLines = lineParts(change.replacement, preserving: oldLines)
        // Removing the last marker can leave an empty final line after a
        // terminator. lineParts omits that zero-length line.
        if newLines.count + 1 == oldLines.count, newLines.last?.ending.isEmpty == false {
            newLines.append(("", ""))
        }

        func mapped(_ position: Int) -> Int {
            if position < change.range.location { return position }
            if position >= NSMaxRange(change.range) {
                return position + change.replacement.utf16.count - change.range.length
            }
            // A caller-supplied change that also edits line breaks has no
            // one-to-one line mapping. Keep its interior endpoints in bounds.
            guard oldLines.count == newLines.count else {
                return change.range.location + change.replacement.utf16.count
            }
            var oldStart = change.range.location
            var newStart = change.range.location
            for (old, new) in zip(oldLines, newLines) {
                if position <= oldStart + old.body.utf16.count {
                    // Never place a caret between the two halves of a new CRLF.
                    if new.body.isEmpty, new.ending == "\n", newStart > 0 {
                        let local = newStart - change.range.location
                        let previous = local == 0 ? (text as NSString).character(at: newStart - 1)
                            : (change.replacement as NSString).character(at: local - 1)
                        if previous == 13 { return newStart + 1 }
                    }
                    let offset = position - oldStart
                    guard let delta = difference(from: old.body, to: new.body), offset >= delta.range.location else {
                        return newStart + offset
                    }
                    return newStart + delta.range.location + delta.replacement.utf16.count
                        + max(0, offset - NSMaxRange(delta.range))
                }
                oldStart += old.body.utf16.count + old.ending.utf16.count
                newStart += new.body.utf16.count + new.ending.utf16.count
            }
            return newStart
        }
        let start = mapped(selection.location)
        return NSRange(location: start, length: max(0, mapped(NSMaxRange(selection)) - start))
    }

    // MARK: - Render-Mode Hidden Syntax Guards

    /// True when deleting `range` (from a collapsed Backspace, Forward Delete, or
    /// word-delete such as ⌥⌫) would break a hidden fenced code block's opening or
    /// closing fence. Only protects fence lines that are currently hidden (not inside
    /// `rawBlock`).
    public static func wouldBreakHiddenCodeFence(
        deleting range: NSRange,
        in text: String,
        rawBlock: NSRange? = nil,
        startingAt bodyStart: Int = 0
    ) -> Bool {
        let ns = text as NSString
        guard range.length > 0, range.location >= max(0, bodyStart), NSMaxRange(range) <= ns.length else { return false }

        func lineIsEmpty(at location: Int) -> Bool {
            guard location >= 0, location < ns.length else { return true }
            var start = 0, contentsEnd = 0
            ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            return contentsEnd == start
        }
        func lineIsBlank(at location: Int) -> Bool {
            guard location >= 0, location < ns.length else { return true }
            var start = 0, contentsEnd = 0
            ns.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            return ns.substring(with: NSRange(location: start, length: contentsEnd - start))
                .allSatisfy { $0 == " " || $0 == "\t" }
        }
        func isHidden(_ lineRange: NSRange) -> Bool {
            rawBlock.map { NSIntersectionRange($0, lineRange).length == 0 } ?? true
        }

        let deleted = ns.substring(with: range)
        let isSingleBreak = deleted == "\n" || deleted == "\r\n" || deleted == "\r"
        let blocks = FencedCodeBlock.blocks(in: ns, startingAt: max(0, bodyStart))

        for block in blocks {
            let openingLine = ns.lineRange(for: NSRange(location: block.range.location, length: 0))
            let closingLine = block.closingLine.map { ns.lineRange(for: NSRange(location: $0.location, length: 0)) }

            if isSingleBreak {
                // Opening fence must stay at column 0: even spaces/tabs on the preceding line would break it.
                if isHidden(openingLine), NSMaxRange(range) == block.range.location {
                    if !lineIsEmpty(at: range.location) { return true }
                }
                if let closing = block.closingLine, let closingLine, isHidden(closingLine) {
                    if NSMaxRange(range) == closing.location {
                        if range.location >= block.content.location, !lineIsEmpty(at: range.location) {
                            return true
                        }
                    }
                    if range.location >= closing.location && NSMaxRange(range) == NSMaxRange(closingLine) {
                        if NSMaxRange(closingLine) < ns.length, !lineIsBlank(at: NSMaxRange(closingLine)) {
                            return true
                        }
                    }
                }
            } else {
                // Multi-character collapsed deletion (e.g. Option+Backspace after a code block):
                // never delete one hidden fence while leaving its partner orphaned.
                let touchesOpening = isHidden(openingLine) && NSIntersectionRange(range, openingLine).length > 0
                let touchesClosing = closingLine.map { isHidden($0) && NSIntersectionRange(range, $0).length > 0 } ?? false
                if touchesOpening != touchesClosing {
                    return true
                }
                if isHidden(openingLine), NSMaxRange(range) == block.range.location, !lineIsEmpty(at: range.location) {
                    return true
                }
            }
        }
        return false
    }

    /// Extracts the label range inside a Markdown link `[label](url)` or
    /// reference link `[label][ref]` / `[label][]` / `[label]`, handling nested
    /// parentheses in URLs.
    private static func linkLabelRange(in raw: String) -> NSRange? {
        let ns = raw as NSString
        guard ns.length >= 3, ns.character(at: 0) == 91 else { return nil } // '['
        var depth = 0
        var i = 0
        while i < ns.length {
            let ch = ns.character(at: i)
            if ch == 92 { i += 2; continue } // '\\'
            if ch == 91 { depth += 1 }       // '['
            else if ch == 93 {               // ']'
                depth -= 1
                if depth == 0 {
                    let length = i - 1
                    return length > 0 ? NSRange(location: 1, length: length) : nil
                }
            }
            i += 1
        }
        return nil
    }

    /// When deleting `range` in Render mode (syntax hidden) would empty an inline
    /// emphasis/code/strikethrough span, Markdown link, or wikilink, expands `range`
    /// to remove the enclosing delimiters so orphaned raw syntax never leaks.
    public static func expandingEmptyInlineWrapperDeletion(
        deleting range: NSRange,
        in text: String,
        recognizesWikiLinks: Bool = false,
        extraLinkRanges: [NSRange] = [],
        startingAt bodyStart: Int = 0
    ) -> NSRange? {
        let ns = text as NSString
        guard range.length > 0, range.location >= max(0, bodyStart), NSMaxRange(range) <= ns.length else { return nil }
        guard ns.substring(with: range).rangeOfCharacter(from: .newlines) == nil else { return nil }
        guard !isInsideFence(text, at: range.location, startingAt: bodyStart) else { return nil }

        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                        for: NSRange(location: range.location, length: 0))
        guard NSMaxRange(range) <= contentsEnd else { return nil }
        let lineContent = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        let nsLine = lineContent as NSString

        let tokenizer = HighlightTokenizer()
        tokenizer.recognizesWikiLinks = recognizesWikiLinks
        var tokens = tokenizer.tokens(in: lineContent)
        for linkRange in extraLinkRanges where linkRange.location >= lineStart && NSMaxRange(linkRange) <= contentsEnd {
            let localLink = NSRange(location: linkRange.location - lineStart, length: linkRange.length)
            if !tokens.contains(where: { $0.kind == .link && $0.range == localLink }) {
                tokens.append(Token(range: localLink, kind: .link))
            }
        }

        var local = NSRange(location: range.location - lineStart, length: range.length)
        var expanded = false

        func innerRange(of token: Token) -> NSRange? {
            guard NSMaxRange(token.range) <= nsLine.length else { return nil }
            let raw = nsLine.substring(with: token.range)
            switch token.kind {
            case .bold:
                guard token.range.length > 4 else { return nil }
                return NSRange(location: token.range.location + 2, length: token.range.length - 4)
            case .boldItalic:
                guard token.range.length > 6 else { return nil }
                return NSRange(location: token.range.location + 3, length: token.range.length - 6)
            case .italic:
                guard token.range.length > 2 else { return nil }
                return NSRange(location: token.range.location + 1, length: token.range.length - 2)
            case .strikethrough:
                guard token.range.length > 4 else { return nil }
                return NSRange(location: token.range.location + 2, length: token.range.length - 4)
            case .codeInline:
                let ticks = raw.prefix(while: { $0 == "`" }).count
                guard ticks > 0, token.range.length > ticks * 2 else { return nil }
                var inner = NSRange(location: token.range.location + ticks, length: token.range.length - ticks * 2)
                // CommonMark strips one leading and one trailing space from padded code spans (`` Q ``).
                let content = nsLine.substring(with: inner)
                if inner.length >= 3, content.hasPrefix(" "), content.hasSuffix(" "),
                   content.contains(where: { $0 != " " }) {
                    inner = NSRange(location: inner.location + 1, length: inner.length - 2)
                }
                return inner
            case .link:
                guard let label = linkLabelRange(in: raw) else { return nil }
                return NSRange(location: token.range.location + label.location, length: label.length)
            case .wikiLink:
                guard let wiki = MarkdownWikiLink.parse(token: raw as NSString) else { return nil }
                return NSRange(location: token.range.location + wiki.keptRange.location, length: wiki.keptRange.length)
            default:
                return nil
            }
        }

        var changed = true
        while changed {
            changed = false
            for token in tokens {
                guard let inner = innerRange(of: token) else { continue }
                let coversInner = local.location <= inner.location && NSMaxRange(local) >= NSMaxRange(inner)
                let staysInsideOrCrosses = NSIntersectionRange(local, token.range).length > 0
                if coversInner && staysInsideOrCrosses {
                    let union = NSUnionRange(local, token.range)
                    if union != local {
                        local = union
                        expanded = true
                        changed = true
                    }
                }
            }
        }

        guard expanded else { return nil }
        return NSRange(location: lineStart + local.location, length: local.length)
    }

    private static let hiddenHeadingPrefixRegex = try! NSRegularExpression(pattern: #"^ {0,3}#{1,6}[ \t]+"#)
    private static let hiddenBlockquotePrefixRegex = try! NSRegularExpression(pattern: #"^ {0,3}(?:>[ \t]*)+"#)

    /// True when the line at `lineStart` is a rendered list continuation line:
    /// space-indented (no leading tab), non-blank, not a block construct itself,
    /// and contiguously following a list/task item whose indentation is strictly shallower.
    private static func isListContinuationLine(at lineStart: Int, in ns: NSString, startingAt bodyStart: Int) -> Bool {
        guard lineStart > bodyStart, lineStart < ns.length else { return false }
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
        let line = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        let nsLine = line as NSString
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        guard leadingSpaces > 0, leadingSpaces < nsLine.length,
              line.dropFirst(leadingSpaces).first != "\t",
              !line.allSatisfy({ $0 == " " || $0 == "\t" }) else { return false }
        let lineBounds = NSRange(location: 0, length: nsLine.length)
        guard InputRules.fullListPrefixLength(line) == 0,
              hiddenHeadingPrefixRegex.firstMatch(in: line, range: lineBounds) == nil,
              hiddenBlockquotePrefixRegex.firstMatch(in: line, range: lineBounds) == nil,
              !MarkdownListDocument.isThematicBreak(line.trimmingCharacters(in: .whitespaces)) else { return false }

        // Walk upward over contiguous indented continuation lines (including tab-indented lines
        // that `RenderedListLayout.attachContinuations` skips over) to find an enclosing list/task item.
        var scan = lineStart
        var minIntermediateColumns = Int.max
        while scan > bodyStart {
            var prevStart = 0, prevContentsEnd = 0
            ns.getLineStart(&prevStart, end: nil, contentsEnd: &prevContentsEnd, for: NSRange(location: scan - 1, length: 0))
            guard prevStart >= bodyStart else { return false }
            let prev = ns.substring(with: NSRange(location: prevStart, length: prevContentsEnd - prevStart))
            if prev.allSatisfy({ $0 == " " || $0 == "\t" }) { return false }
            if InputRules.fullListPrefixLength(prev) > 0 {
                let itemLeading = prev.prefix { $0 == " " || $0 == "\t" }
                let itemColumns = itemLeading.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
                return leadingSpaces > itemColumns && minIntermediateColumns > itemColumns
            }
            let nsPrev = prev as NSString
            let prevLeading = prev.prefix { $0 == " " || $0 == "\t" }
            let prevColumns = prevLeading.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
            let prevBounds = NSRange(location: 0, length: nsPrev.length)
            guard prevColumns > 0,
                  hiddenHeadingPrefixRegex.firstMatch(in: prev, range: prevBounds) == nil,
                  hiddenBlockquotePrefixRegex.firstMatch(in: prev, range: prevBounds) == nil,
                  !MarkdownListDocument.isThematicBreak(prev.trimmingCharacters(in: .whitespaces)) else { return false }
            minIntermediateColumns = min(minIntermediateColumns, prevColumns)
            scan = prevStart
        }
        return false
    }

    private static func hiddenBlockPrefixLength(at lineStart: Int, in ns: NSString, startingAt bodyStart: Int) -> Int {
        guard lineStart >= bodyStart, lineStart < ns.length else { return 0 }
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
        let line = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        let nsLine = line as NSString
        let bounds = NSRange(location: 0, length: nsLine.length)

        let listLen = InputRules.fullListPrefixLength(line)
        if listLen > 0 { return listLen }
        if let heading = hiddenHeadingPrefixRegex.firstMatch(in: line, range: bounds) {
            return heading.range.length
        }
        if let quote = hiddenBlockquotePrefixRegex.firstMatch(in: line, range: bounds) {
            return quote.range.length
        }
        if isListContinuationLine(at: lineStart, in: ns, startingAt: bodyStart) {
            return line.prefix(while: { $0 == " " }).count
        }
        return 0
    }

    /// When a collapsed deletion in Render mode (syntax hidden) starts at the end of a
    /// non-blank line, crosses its line break (e.g. soft-break space in `> A\n> B`, or
    /// `⌥⌦` into `- [ ] baz` / `1. H x`), and ends at or inside the next line's hidden
    /// block prefix, extends the deletion to the end of that prefix so raw Markdown
    /// markers or hidden continuation indentation never leak inline.
    public static func expandingDeletedBreakBeforeHiddenPrefix(
        deleting range: NSRange,
        in text: String,
        startingAt bodyStart: Int = 0
    ) -> NSRange? {
        let ns = text as NSString
        let floor = max(0, bodyStart)
        guard range.length > 0, range.location >= floor, NSMaxRange(range) <= ns.length else { return nil }
        guard !isInsideFence(text, at: range.location, startingAt: floor) else { return nil }

        var prevStart = 0, prevEnd = 0, prevContentsEnd = 0
        ns.getLineStart(&prevStart, end: &prevEnd, contentsEnd: &prevContentsEnd,
                        for: NSRange(location: range.location, length: 0))
        // Must start at the line break of a non-blank line and cross into the next line.
        guard range.location == prevContentsEnd, prevEnd > prevContentsEnd,
              NSMaxRange(range) >= prevEnd, prevEnd < ns.length else { return nil }
        let prevLine = ns.substring(with: NSRange(location: prevStart, length: prevContentsEnd - prevStart))
        guard !prevLine.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        guard !isInsideFence(text, at: prevEnd, startingAt: floor) else { return nil }

        let prefixLength = hiddenBlockPrefixLength(at: prevEnd, in: ns, startingAt: floor)
        guard prefixLength > 0 else { return nil }
        let prefixEnd = prevEnd + prefixLength
        guard NSMaxRange(range) < prefixEnd else { return nil }
        return NSRange(location: range.location, length: prefixEnd - range.location)
    }

    /// For Forward Delete at the end of a non-blank line in Render mode (syntax hidden),
    /// if the next line starts with a hidden list, task, heading, blockquote, or list
    /// continuation prefix, removes both the line break and that prefix so raw Markdown
    /// markers or continuation indentation are not pulled inline onto the preceding text.
    public static func forwardDeleteAcrossHiddenBlockPrefix(
        at caret: Int,
        in text: String,
        startingAt bodyStart: Int = 0
    ) -> Change? {
        let ns = text as NSString
        let floor = max(0, bodyStart)
        guard caret >= floor, caret < ns.length else { return nil }
        guard !isInsideFence(text, at: caret, startingAt: floor) else { return nil }

        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        // Must be at the end of a non-blank line followed by another line.
        let currentLine = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        guard caret == contentsEnd, !currentLine.allSatisfy({ $0 == " " || $0 == "\t" }), lineEnd < ns.length else { return nil }
        guard !isInsideFence(text, at: lineEnd, startingAt: floor) else { return nil }

        let prefixLength = hiddenBlockPrefixLength(at: lineEnd, in: ns, startingAt: floor)
        guard prefixLength > 0 else { return nil }

        let deleteRange = NSRange(location: caret, length: (lineEnd - caret) + prefixLength)
        return Change(range: deleteRange, replacement: "", selectionAfter: NSRange(location: caret, length: 0))
    }
}
