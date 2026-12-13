//
//  MarkdownBlock.swift
//  Torrey
//
//  Block boundary detection for inline Render-mode editing.
//

import Foundation

/// Block boundary detection for inline Render-mode editing.
public enum MarkdownBlock {
    /// How adjacent source lines are grouped for active syntax.
    public enum EditingScope {
        /// Groups lines that form a Markdown block.
        case block
        /// Uses the cursor's source line. Fenced code and tables edit as whole blocks.
        case line
    }

    /// Finds the source range of the Markdown block containing `position`.
    ///
    /// A "block" is a contiguous sequence of lines that form a single block-level
    /// element: paragraph, heading, list, code block, blockquote, table, or
    /// horizontal rule. Blank lines are separators and return `nil`.
    ///
    /// - Parameters:
    ///   - source: The full Markdown source string.
    ///   - position: A character offset within the source.
    ///   - fencedBlocks: An index computed by `FencedCodeBlock.blocks(in:)` for
    ///     this source revision. Omit to compute it for this call.
    ///   - scope: Whether ordinary text reveals the block or a single source line.
    /// - Returns: The `NSRange` of the block in source coordinates, or `nil` if
    ///   the cursor is on a blank line.
    ///
    /// Only the cursor's block is read: the cursor line, then its neighbours
    /// until a blank line or a line of another kind. Fenced blocks use the
    /// supplied index, which callers must invalidate whenever source changes.
    public static func editingBlock(in source: String, at position: Int, fencedBlocks: [FencedCodeBlock]? = nil,
                                    scope: EditingScope = .block) -> NSRange? {
        let ns = source as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let pos = min(max(position, 0), length)

        // A fenced code block is one block wherever the cursor is in it, even
        // on a blank or heading-like line, with the same extent as its
        // `.codeBlock` token: a fence that never closes runs to the end of
        // the document, its empty last line included.
        for block in fencedBlocks ?? FencedCodeBlock.blocks(in: ns) {
            guard block.range.location <= pos else { break }
            guard pos <= NSMaxRange(block.range) else { continue }
            let end = block.closingLine.map { NSMaxRange(ns.lineRange(for: $0)) } ?? length
            return NSRange(location: block.range.location, length: end - block.range.location)
        }

        // A caret after the final line break is on an empty line of its own.
        if scope == .line, pos == length, source.last?.isNewline == true { return nil }

        // The line containing the cursor; the last line at the very end.
        let cursorLine = Line(containing: pos < length ? max(0, pos) : length - 1, in: ns)

        // Blank line → no editing block
        if cursorLine.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        // Classify the cursor line and expand to find block boundaries
        let kind = classifyLine(cursorLine.content)
        if scope == .line, kind != .tableRow { return cursorLine.range }

        switch kind {
        case .heading, .horizontalRule, .codeFence:
            // Single-line blocks. A fence line outside every fenced block (an
            // indented one, which opens none here) still bounds its neighbors.
            return cursorLine.range

        case .blockquote:
            return expandBlock(from: cursorLine, in: ns) { classifyLine($0) == .blockquote }

        case .listItem:
            return expandBlock(from: cursorLine, in: ns) {
                let k = classifyLine($0)
                return k == .listItem || k == .continuation
            }

        case .tableRow:
            let candidate = expandBlock(from: cursorLine, in: ns) { classifyLine($0) == .tableRow }
            guard scope == .line else { return candidate }
            // Pipes occur in prose too. Only group the header, delimiter, and rows of a table.
            guard let separator = MarkdownTableLine.delimiterPattern.firstMatch(in: source, range: candidate),
                  separator.range.location > candidate.location else { return cursorLine.range }
            let header = Line(containing: separator.range.location - 1, in: ns)
            guard cursorLine.range.location >= header.range.location else { return cursorLine.range }
            return NSRange(location: header.range.location, length: NSMaxRange(candidate) - header.range.location)

        case .paragraph, .continuation:
            return expandBlock(from: cursorLine, in: ns) {
                let k = classifyLine($0)
                return k == .paragraph || k == .continuation
            }
        }
    }

    /// One line: its range with the terminator, and its contents without.
    private struct Line {
        let range: NSRange
        let content: String

        init(containing location: Int, in text: NSString) {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                              for: NSRange(location: location, length: 0))
            range = NSRange(location: start, length: end - start)
            content = text.substring(with: NSRange(location: start, length: contentsEnd - start))
        }
    }

    // MARK: - Line Classification

    private enum LineKind {
        case heading
        case horizontalRule
        case codeFence
        case blockquote
        case listItem
        case tableRow
        case paragraph
        case continuation
    }

    private static let listItemPattern = try! NSRegularExpression(pattern: "^[ \\t]*([-*+]|\\d+[.)])[ \\t]")

    private static func classifyLine(_ line: String) -> LineKind {
        let trimmed = line.trimmingCharacters(in: .init(charactersIn: " \t"))

        // Heading: starts with 1-6 # followed by space (or just #s at end of line)
        if let first = trimmed.first, first == "#" {
            let hashes = trimmed.prefix(while: { $0 == "#" })
            if hashes.count <= 6 {
                let rest = trimmed.dropFirst(hashes.count)
                if rest.isEmpty || rest.first == " " || rest.first == "\t" {
                    return .heading
                }
            }
        }

        // Horizontal rule: 3+ of same char (-, *, _) with optional spaces
        if trimmed.count >= 3 {
            let hrChars: [Character] = ["-", "*", "_"]
            for ch in hrChars {
                let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
                if stripped.count >= 3 && stripped.allSatisfy({ $0 == ch }) {
                    // Distinguish from list markers: "- - -" is HR, "- item" is list
                    // HR requires only the repeating char and spaces
                    return .horizontalRule
                }
            }
        }

        // Code fence: 3+ backticks or tildes
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            return .codeFence
        }

        // Blockquote: starts with >
        if trimmed.hasPrefix(">") {
            return .blockquote
        }

        // List item: unordered (-, *, +) or ordered (1., 1))
        if listItemPattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
            return .listItem
        }

        // Table row: contains | and doesn't look like other constructs
        if trimmed.contains("|") && (trimmed.hasPrefix("|") || trimmed.contains(" | ")) {
            return .tableRow
        }

        // Indented continuation (4+ spaces or tab) when following a list/blockquote
        if line.hasPrefix("    ") || line.hasPrefix("\t") {
            return .continuation
        }

        return .paragraph
    }

    // MARK: - Block Expansion Helpers

    /// Expand from `line` up and down while `predicate` matches the line content.
    private static func expandBlock(
        from line: Line,
        in text: NSString,
        while predicate: (String) -> Bool
    ) -> NSRange {
        var top = line.range
        var bottom = line.range

        // Expand upward
        while top.location > 0 {
            let candidate = Line(containing: top.location - 1, in: text)
            if candidate.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            if !predicate(candidate.content) { break }
            top = candidate.range
        }

        // Expand downward
        while NSMaxRange(bottom) < text.length {
            let candidate = Line(containing: NSMaxRange(bottom), in: text)
            if candidate.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            if !predicate(candidate.content) { break }
            bottom = candidate.range
        }

        return NSRange(location: top.location, length: NSMaxRange(bottom) - top.location)
    }
}
