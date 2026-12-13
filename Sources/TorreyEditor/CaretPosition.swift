//
//  CaretPosition.swift
//  TorreyEditor
//
//  Pure line/column computation for the status bar's caret indicator.
//

import Foundation

/// A 1-based line/column position within a document, counted in Characters
/// (extended grapheme clusters) rather than UTF-16 code units — so a single
/// emoji or a combining-mark sequence advances the column by exactly one,
/// matching how a person actually counts characters.
public struct CaretPosition: Equatable {
    public init(line: Int, column: Int, selectedCount: Int?) { self.line = line; self.column = column; self.selectedCount = selectedCount }
    /// 1-based line number.
    public let line: Int
    /// 1-based column number (in Characters) within that line.
    public let column: Int
    /// Number of Characters selected, when the selection is non-empty.
    /// `nil` for a zero-length caret.
    public let selectedCount: Int?
}

/// Computes `CaretPosition` from a UTF-16 offset (the coordinate space of
/// `NSRange`/`NSString`, which is what both `UITextView.selectedRange` and
/// `NSTextView.selectedRange()` report) without ever scanning past the
/// caret. Kept free of any text-view/platform dependency so it can be unit
/// tested directly.
public enum CaretPositionCalculator {

    /// Computes the 1-based (line, column) of a UTF-16 `location` within
    /// `text`, plus an optional Character count for a selection of `length`
    /// UTF-16 units starting there.
    ///
    /// `text` is assumed to use LF-only line breaks — callers are expected
    /// to normalize CRLF/CR to LF, so `\n` is the only line terminator this
    /// needs to recognize.
    ///
    /// Cost: a single forward scan from the start of `text` up to the
    /// caret (and, for a non-empty selection, on to its end), counting
    /// newlines and Characters as it goes — bounded by the caret's offset,
    /// never by the full document. Safe to call on every cursor move,
    /// including arrow-key repeat, on multi-megabyte documents.
    public static func position(in text: String, location: Int, length: Int = 0) -> CaretPosition {
        guard let caretIndex = characterIndex(in: text, utf16Offset: location) else {
            // Offset beyond the string (e.g. a selection left over from a
            // document that just got shorter) — clamp to the end.
            return position(in: text, location: text.utf16.count, length: 0)
        }

        var line = 1
        var lineStart = text.startIndex
        var i = text.startIndex
        while i < caretIndex {
            if text[i] == "\n" {
                line += 1
                lineStart = text.index(after: i)
            }
            i = text.index(after: i)
        }
        let column = text.distance(from: lineStart, to: caretIndex) + 1

        var selectedCount: Int?
        if length > 0, let endIndex = characterIndex(in: text, utf16Offset: location + length) {
            let count = text.distance(from: caretIndex, to: endIndex)
            selectedCount = count > 0 ? count : nil
        }

        return CaretPosition(line: line, column: column, selectedCount: selectedCount)
    }

    /// The same result as `position(in:location:length:)`, finding the caret's
    /// line by binary search in `lineStarts`: 0, then the offset after every LF
    /// that does not follow a CR (an LF after a CR is part of one `"\r\n"`
    /// Character, never a `"\n"`). Only the caret's line through the line
    /// holding the selection's end is walked as Characters; both ends of that
    /// slice are Character boundaries, so its graphemes match the document's.
    static func position(in text: String, location: Int, length: Int = 0, lineStarts: [Int]) -> CaretPosition {
        let ns = text as NSString
        guard location >= 0, !lineStarts.isEmpty else { return position(in: text, location: location, length: length) }
        guard location <= ns.length else { return position(in: text, location: ns.length, length: 0, lineStarts: lineStarts) }
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= location { low = middle + 1 } else { high = middle }
        }
        let lineIndex = max(0, low - 1)
        let lineStart = lineStarts[lineIndex]
        let end = location + max(0, length)
        var sliceEnd = ns.length
        if end < ns.length {
            let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: end, length: ns.length - end))
            if newline.location != NSNotFound { sliceEnd = NSMaxRange(newline) }
        }
        let slice = ns.substring(with: NSRange(location: lineStart, length: sliceEnd - lineStart))
        let local = position(in: slice, location: location - lineStart, length: length)
        return CaretPosition(line: lineIndex + local.line, column: local.column, selectedCount: local.selectedCount)
    }

    /// Converts a UTF-16 offset into a `String.Index`, snapping forward to
    /// the next Character boundary if it lands inside a multi-unit
    /// grapheme cluster. Text-view selections should always already be on a
    /// boundary; this just avoids ever trapping if one somehow isn't.
    /// Returns `nil` when the offset is beyond the string's bounds.
    private static func characterIndex(in text: String, utf16Offset: Int) -> String.Index? {
        let utf16View = text.utf16
        guard let utf16Index = utf16View.index(
            utf16View.startIndex, offsetBy: utf16Offset, limitedBy: utf16View.endIndex
        ) else { return nil }
        if let snapped = utf16Index.samePosition(in: text) { return snapped }
        var idx = utf16Index
        while idx < utf16View.endIndex {
            idx = utf16View.index(after: idx)
            if let snapped = idx.samePosition(in: text) { return snapped }
        }
        return text.endIndex
    }
}
