//
//  MarkdownSpliceRules.swift
//  Torrey
//
//  Tokenizer facts the fact-check reparse cannot see (rules R1–R7).
//

import Foundation

/// The rules an edit must pass before its window is re-tokenized alone.
///
/// The swift-markdown facts (code spans, HTML, block literals, images) are
/// checked by reparsing (`MarkdownSpliceFacts.checkedLiterals`). These rules
/// cover what the regex tokenizer sees beyond a window and the reparse cannot:
/// fence pairing (R1), links whose `[^\]]+` / `[^\)]+` cross any number of
/// lines and link reference definitions (R2), headings whose `\s+` reaches
/// the next segment (R3), frontmatter (R5), and the default limits on line
/// structure (R6, R7; lifted by `allowsLineStructureChanges`). R4 (no window
/// token reaches the window's final line break) is checked after tokenizing.
nonisolated enum MarkdownSpliceRules {
    /// What the rules read about one edit.
    struct Edit {
        let old: NSString
        let new: NSString
        /// The replaced range of `old`.
        let range: NSRange
        let replacement: NSString
        let oldWindow: NSRange
        let newWindow: NSRange
        /// Lifts R6 and R7 (edits that change line structure).
        let allowsLineStructureChanges: Bool

        var removed: NSString { old.substring(with: range) as NSString }
        /// The lines the edit touches in `old`, including the line at its end.
        var oldLines: NSRange { MarkdownSegments.lines(touching: range, in: old) }
        /// The lines the replacement touches in `new`, including the line at its end.
        var newLines: NSRange { MarkdownSegments.lines(touching: NSRange(location: range.location, length: replacement.length), in: new) }
    }

    /// Checks R1, R2, R3, R5, R6 and R7 (`facts` describe `old`).
    static func check(_ edit: Edit, facts: MarkdownSpliceFacts) throws(MarkdownSpliceDecline) {
        let removed = edit.removed
        // R6: line structure and characters a window cannot hold.
        for text in [removed, edit.replacement] {
            for index in 0..<text.length {
                let unit = text.character(at: index)
                if MarkdownSegments.isLineBreak(unit) {
                    guard edit.allowsLineStructureChanges else { throw .lineBreak }
                } else if unit < 0x20 && unit != 0x09 {
                    throw .controlCharacter
                } else if unit == 0xFFFC {
                    throw .objectReplacement
                }
            }
        }
        let oldLines = edit.oldLines, newLines = edit.newLines
        let oldText = edit.old.substring(with: oldLines) as NSString
        let newText = edit.new.substring(with: newLines) as NSString

        // R7: no line becomes blank or stops being blank.
        if !edit.allowsLineStructureChanges {
            let oldLine = MarkdownSegments.line(containing: edit.range.location, in: edit.old)
            let newLine = MarkdownSegments.line(containing: edit.range.location, in: edit.new)
            guard MarkdownSegments.isBlank(oldLine, in: edit.old) == MarkdownSegments.isBlank(newLine, in: edit.new) else {
                throw .blankLineChange
            }
        }

        // R1: no fence run on a touched line (fences pair across the document).
        for text in [oldText, newText] where contains("```", in: text) || contains("~~~", in: text) { throw .fence }

        // R2: links and link reference definitions.
        for text in [removed, edit.replacement] where contains("[", in: text) || contains("]", in: text) { throw .bracket }
        for text in [oldText, newText] where contains("]:", in: text) { throw .linkDefinition }
        for pair in ["](", "[]", "()", "![", "[[", "]]"] where count(pair, in: oldText) != count(pair, in: newText) { throw .linkStructure }
        try parensStayLocal(edit)

        // R3: no heading's `\s+` may reach across the window's edges.
        for (window, source) in [(edit.oldWindow, edit.old), (edit.newWindow, edit.new)] {
            if let last = lastContentLine(in: window, of: source), isEmptyHeading(last, in: source) { throw .emptyHeading }
        }
        try checkHeadingClosingSequences(edit.newWindow, in: edit.new)

        // R5: frontmatter. No touched line may become or stop being a delimiter.
        if facts.opensWithDelimiter {
            let delimiters: Set<String> = ["---", "...", "+++"]
            let oldTrimmed = trimmedLines(oldText), newTrimmed = trimmedLines(newText)
            if oldTrimmed != newTrimmed, oldTrimmed.contains(where: delimiters.contains) || newTrimmed.contains(where: delimiters.contains) {
                throw .frontmatter
            }
        }
        for (window, source) in [(edit.oldWindow, edit.old), (edit.newWindow, edit.new)] where window.location == 0 {
            if MarkdownSpliceFacts.opensWithDelimiter(source) { throw .frontmatter }
        }
    }

    /// Each line's contents trimmed of `.whitespaces`, as frontmatter detection reads them.
    private static func trimmedLines(_ text: NSString) -> [String] {
        var lines: [String] = []
        var location = 0
        repeat {
            let line = MarkdownSegments.line(containing: location, in: text)
            lines.append(text.substring(with: line.contents).trimmingCharacters(in: .whitespaces))
            guard line.end > location else { break }
            location = line.end
        } while location < text.length
        return lines
    }

    // MARK: - R2: parentheses

    /// A `)` inserted or removed can end a link's destination: it must not
    /// end or extend a link that reaches outside the window.
    private static func parensStayLocal(_ edit: Edit) throws(MarkdownSpliceDecline) {
        let removedParens = count(")", in: edit.removed), insertedParens = count(")", in: edit.replacement)
        guard removedParens + insertedParens > 0 else { return }
        guard removedParens + insertedParens == 1 else { throw .parenthesis }
        // The destination a `)` at the edit would end starts at the nearest
        // `](` before it, unless a `)` comes first.
        guard let opening = pendingDestination(before: edit.range.location, in: edit.old) else { return }
        guard opening >= edit.oldWindow.location,
              linkTextStaysInWindow(closingBracket: opening - 1, window: edit.oldWindow, in: edit.old) else { throw .parenthesis }
        guard removedParens == 1 else { return }
        // Without this `)`, the destination runs to the next one, which must stay in the window.
        let start = edit.range.location + edit.replacement.length
        let end = NSMaxRange(edit.newWindow)
        let next = edit.new.range(of: ")", options: .literal, range: NSRange(location: start, length: max(0, end - start)))
        guard next.location != NSNotFound else { throw .parenthesis }
    }

    /// The location of the `(` of the nearest `](` before `location` with no
    /// `)` between them, nil when a `)` or the document start comes first, and
    /// -1 (before any window) when 64K code units hold neither.
    private static func pendingDestination(before location: Int, in source: NSString) -> Int? {
        var index = location - 1
        let limit = max(0, location - 65_536)
        while index >= limit {
            let unit = source.character(at: index)
            if unit == 0x29 { return nil }
            if unit == 0x28, index > 0, source.character(at: index - 1) == 0x5D { return index }
            index -= 1
        }
        return limit == 0 ? nil : -1
    }

    /// Whether every `[` that could open the link text ending at `bracket`
    /// lies in the window: a `]` earlier in the window closes any `[` before it.
    private static func linkTextStaysInWindow(closingBracket bracket: Int, window: NSRange, in source: NSString) -> Bool {
        var index = bracket - 1
        while index >= window.location {
            if source.character(at: index) == 0x5D { return true }
            index -= 1
        }
        let limit = max(0, window.location - 65_536)
        while index >= limit {
            let unit = source.character(at: index)
            if unit == 0x5D { return true }
            if unit == 0x5B { return false }
            index -= 1
        }
        return limit == 0
    }

    // MARK: - R3: headings

    /// A heading line's closing sequence `(?:\s+#+\s*)?$` can reach a bare
    /// `#` run on the next non-blank line, across any blank lines: decline
    /// when a heading ends the window and a bare run starts the next segment,
    /// or a bare run starts the window and a heading ends the segment before.
    private static func checkHeadingClosingSequences(_ window: NSRange, in source: NSString) throws(MarkdownSpliceDecline) {
        if let last = lastContentLine(in: window, of: source), isHeading(last, in: source),
           let next = try contentLine(after: NSMaxRange(window), in: source), isBareHashRun(next, in: source) {
            throw .headingClosingSequence
        }
        if let first = firstContentLine(in: window, of: source), isBareHashRun(first, in: source),
           let previous = try contentLine(before: window.location, in: source),
           isHeading(previous, in: source) || isEmptyHeading(previous, in: source) {
            throw .headingClosingSequence
        }
    }

    /// Whether `line` is `#` to `######` followed only by `\s` white space.
    static func isEmptyHeading(_ line: MarkdownSegments.Line, in source: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd, source.character(at: index) == 0x23 { index += 1 }
        let hashes = index - line.start
        guard (1...6).contains(hashes) else { return false }
        while index < line.contentsEnd {
            guard MarkdownSegments.isRegexWhitespace(source.character(at: index)) else { return false }
            index += 1
        }
        return true
    }

    /// Whether `line` opens an ATX heading: `#` to `######` and a `\s` character.
    private static func isHeading(_ line: MarkdownSegments.Line, in source: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd, source.character(at: index) == 0x23 { index += 1 }
        let hashes = index - line.start
        return (1...6).contains(hashes) && index < line.contentsEnd && MarkdownSegments.isRegexWhitespace(source.character(at: index))
    }

    /// Whether `line` is white space, one or more `#`, then white space.
    private static func isBareHashRun(_ line: MarkdownSegments.Line, in source: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd, MarkdownSegments.isRegexWhitespace(source.character(at: index)) { index += 1 }
        let hashStart = index
        while index < line.contentsEnd, source.character(at: index) == 0x23 { index += 1 }
        guard index > hashStart else { return false }
        while index < line.contentsEnd {
            guard MarkdownSegments.isRegexWhitespace(source.character(at: index)) else { return false }
            index += 1
        }
        return true
    }

    /// Whether `line` holds anything besides `\s` white space.
    private static func hasContent(_ line: MarkdownSegments.Line, in source: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd {
            if !MarkdownSegments.isRegexWhitespace(source.character(at: index)) { return true }
            index += 1
        }
        return false
    }

    /// The last line of `window` holding more than `\s` white space.
    static func lastContentLine(in window: NSRange, of source: NSString) -> MarkdownSegments.Line? {
        guard window.length > 0 else { return nil }
        var line = MarkdownSegments.line(containing: NSMaxRange(window) - 1, in: source)
        while !hasContent(line, in: source) {
            guard line.start > window.location else { return nil }
            line = MarkdownSegments.line(containing: line.start - 1, in: source)
        }
        return line
    }

    /// The first line of `window` holding more than `\s` white space.
    private static func firstContentLine(in window: NSRange, of source: NSString) -> MarkdownSegments.Line? {
        var location = window.location
        while location < NSMaxRange(window) {
            let line = MarkdownSegments.line(containing: location, in: source)
            if hasContent(line, in: source) { return line }
            guard line.end > location else { return nil }
            location = line.end
        }
        return nil
    }

    /// The first line at or after `location` (a line start) holding more than
    /// white space. Declines past 64K code units of white space.
    private static func contentLine(after location: Int, in source: NSString) throws(MarkdownSpliceDecline) -> MarkdownSegments.Line? {
        var start = location
        while start < source.length {
            guard start - location <= MarkdownSegments.maximumWindowLength else { throw .headingClosingSequence }
            let line = MarkdownSegments.line(containing: start, in: source)
            if hasContent(line, in: source) { return line }
            guard line.end > start else { return nil }
            start = line.end
        }
        return nil
    }

    /// The last line ending at or before `location` (a line start) holding
    /// more than white space. Declines past 64K code units of white space.
    private static func contentLine(before location: Int, in source: NSString) throws(MarkdownSpliceDecline) -> MarkdownSegments.Line? {
        var end = location
        while end > 0 {
            guard location - end <= MarkdownSegments.maximumWindowLength else { throw .headingClosingSequence }
            let line = MarkdownSegments.line(containing: end - 1, in: source)
            if hasContent(line, in: source) { return line }
            end = line.start
        }
        return nil
    }

    // MARK: - Counting

    static func contains(_ needle: String, in text: NSString) -> Bool {
        text.range(of: needle, options: .literal).location != NSNotFound
    }

    static func count(_ needle: String, in text: NSString) -> Int {
        MarkdownSpliceFacts.count(needle, in: text, range: NSRange(location: 0, length: text.length))
    }
}
