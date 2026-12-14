import Foundation

/// A formatting choice at a Render insertion point. No source is written until
/// text arrives. Only the span typed since the last toggle belongs to this run.
/// Its display caret can map *past* the closing delimiter on the next key.
public struct RenderInlineTyping {
    private var markers: Set<String> = []
    private var displayCaret = 0
    private var sourceStart: Int?
    private var typed = ""

    public init() {}

    public var isActive: Bool { !markers.isEmpty }

    public func contains(_ marker: String) -> Bool { markers.contains(marker) }

    public mutating func selectionChanged(to selection: NSRange) {
        if selection.length != 0 || selection.location != displayCaret { self = Self() }
    }

    /// Code is literal Markdown. Bold, italic and strike can be combined.
    public mutating func toggle(_ marker: String, atRenderedCaret caret: Int) {
        selectionChanged(to: NSRange(location: caret, length: 0))
        if markers.remove(marker) == nil {
            if marker == "`" { markers.removeAll() } else { markers.remove("`") }
            markers.insert(marker)
        }
        displayCaret = caret
        sourceStart = nil
        typed = ""
    }

    /// Handles insertions, backspace, and keyboard replacements ending at the
    /// current caret. A change elsewhere (or a paragraph break) ends the run.
    /// Call once per committed edit, never for an intermediate IME marked string.
    public mutating func change(in source: String, displayRange: NSRange, sourceRange: NSRange,
                                replacement: String, needsBodySeparator: Bool = false,
                                showingSyntax: Bool = false) -> MarkdownEditing.Change? {
        guard isActive else { return nil }
        guard NSMaxRange(displayRange) == displayCaret,
              displayRange.length <= typed.utf16.count,
              replacement.rangeOfCharacter(from: .newlines) == nil, replacement != "\t" else {
            self = Self()
            return nil
        }
        let start = sourceStart ?? sourceRange.location
        let old = wrapped(typed)
        let previous = NSRange(location: start, length: old.utf16.count)
        let ns = source as NSString
        guard NSMaxRange(previous) <= ns.length, sourceRange.location >= start,
              sourceRange.location <= NSMaxRange(previous),
              MarkdownEditing.sameText(ns.substring(with: previous), old) else {
            self = Self()
            return nil
        }

        typed = (typed as NSString).substring(to: typed.utf16.count - displayRange.length) + replacement
        let new = wrapped(typed)
        sourceStart = start + (needsBodySeparator && !new.isEmpty ? 1 : 0)
        displayCaret = showingSyntax ? displayCaret + new.utf16.count - old.utf16.count
                                       : displayRange.location + replacement.utf16.count
        // Keep undo and incremental rendering local, even for a long styled run.
        let delta = MarkdownEditing.codeUnitDifference(from: old as NSString, to: new as NSString)
        return .init(range: NSRange(location: start + (delta?.range.location ?? 0), length: delta?.range.length ?? 0),
                     replacement: delta?.replacement ?? "",
                     selectionAfter: NSRange(location: start + new.utf16.count, length: 0))
    }

    private func wrapped(_ text: String) -> String {
        // Emphasis delimiters adjacent to whitespace are literal. Keep outside
        // spaces in the source, then move the closer when another word arrives.
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return text }
        let body = text[first...last]
        var opening = ["~~", "**", "*"].filter(markers.contains).joined()
        if markers.contains("`") {
            opening = Self.codeOpening(for: body)
        }
        return String(text[..<first]) + opening + body + String(opening.reversed()) + text[text.index(after: last)...]
    }

    /// Keep the typing and selection commands on the same delimiter rules.
    static func codeOpening(for body: Substring) -> String {
        // Count ASCII backticks even when a combining mark follows one.
        let longest = body.utf8.split(whereSeparator: { $0 != 0x60 }).map(\.count).max() ?? 0
        let delimiter = String(repeating: "`", count: longest + 1)
        // Reversing the opening puts a matching space before the closing run.
        return body.utf8.first == 0x60 || body.utf8.last == 0x60 ? delimiter + " " : delimiter
    }
}
