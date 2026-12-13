#if os(macOS)
//
//  LegacyMarkdownBlock.swift
//  TorreyEditorTests
//
//  Block boundary detection for inline Render-mode editing.
//

import Foundation
import Torrey

/// Block boundary detection for inline Render-mode editing.
enum LegacyMarkdownBlock {
    /// Finds the source range of the Markdown block containing `position`.
    ///
    /// A "block" is a contiguous sequence of lines that form a single block-level
    /// element: paragraph, heading, list, code block, blockquote, table, or
    /// horizontal rule. Blank lines are separators and return `nil`.
    ///
    /// - Parameters:
    ///   - source: The full Markdown source string.
    ///   - position: A character offset within the source.
    /// - Returns: The `NSRange` of the block in source coordinates, or `nil` if
    ///   the cursor is on a blank line.
    static func editingBlock(in source: String, at position: Int) -> NSRange? {
        let ns = source as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let pos = min(max(position, 0), length)

        // A fenced code block is one block wherever the cursor is in it, even
        // on a blank or heading-like line, with the same extent as its
        // `.codeBlock` token: a fence that never closes runs to the end of
        // the document, its empty last line included.
        for block in FencedCodeBlock.blocks(in: ns) {
            guard block.range.location <= pos else { break }
            guard pos <= NSMaxRange(block.range) else { continue }
            let end = block.closingLine.map { NSMaxRange(ns.lineRange(for: $0)) } ?? length
            return NSRange(location: block.range.location, length: end - block.range.location)
        }

        // Compute all line ranges
        var lines: [(range: NSRange, content: String)] = []
        var loc = 0
        while loc < length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                            for: NSRange(location: loc, length: 0))
            let range = NSRange(location: start, length: end - start)
            let content = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
            lines.append((range: range, content: content))
            loc = end
            if end == start { break } // safety
        }

        guard !lines.isEmpty else { return nil }

        // Find which line the cursor is on
        var cursorLineIndex = lines.count - 1
        for (i, line) in lines.enumerated() {
            if pos < line.range.location + line.range.length || i == lines.count - 1 {
                cursorLineIndex = i
                break
            }
        }

        let cursorLine = lines[cursorLineIndex].content

        // Blank line → no editing block
        if cursorLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        // Classify the cursor line and expand to find block boundaries
        let kind = classifyLine(cursorLine)

        switch kind {
        case .heading, .horizontalRule, .codeFence:
            // Single-line blocks. A fence line outside every fenced block (an
            // indented one, which opens none here) still bounds its neighbors.
            return lines[cursorLineIndex].range

        case .blockquote:
            return expandBlock(from: cursorLineIndex, in: lines) { classifyLine($0) == .blockquote }

        case .listItem:
            return expandBlock(from: cursorLineIndex, in: lines) {
                let k = classifyLine($0)
                return k == .listItem || k == .continuation
            }

        case .tableRow:
            return expandBlock(from: cursorLineIndex, in: lines) { classifyLine($0) == .tableRow }

        case .paragraph, .continuation:
            return expandBlock(from: cursorLineIndex, in: lines) {
                let k = classifyLine($0)
                return k == .paragraph || k == .continuation
            }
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
        if let regex = try? NSRegularExpression(pattern: "^[ \\t]*([-*+]|\\d+[.)]) "),
           regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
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

    /// Expand from `startIndex` up and down while `predicate` matches the line content.
    private static func expandBlock(
        from startIndex: Int,
        in lines: [(range: NSRange, content: String)],
        while predicate: (String) -> Bool
    ) -> NSRange {
        var top = startIndex
        var bottom = startIndex

        // Expand upward
        while top > 0 {
            let candidate = lines[top - 1].content
            if candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            if !predicate(candidate) { break }
            top -= 1
        }

        // Expand downward
        while bottom < lines.count - 1 {
            let candidate = lines[bottom + 1].content
            if candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            if !predicate(candidate) { break }
            bottom += 1
        }

        let start = lines[top].range.location
        let endLine = lines[bottom].range
        let end = endLine.location + endLine.length
        return NSRange(location: start, length: end - start)
    }
}
#endif
