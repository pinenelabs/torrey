//
//  NativeStringEditing.swift
//  Torrey
//
//  Source edits that keep a String native.
//

import Foundation

extension String {
    /// This string with the UTF-16 `range` replaced by `replacement`, as
    /// `NSString.replacingCharacters(in:with:)` gives it, but as a native
    /// Swift string (contiguous UTF-8).
    ///
    /// A String bridged from a text view (`NSTextView.string`) and every
    /// string built from it with `NSString.replacingCharacters` stays an
    /// NSString underneath: each `==`, `hash` or `utf8.count` then walks it
    /// one UTF-16 unit at a time (milliseconds to tens of milliseconds at
    /// 2 MB, and SwiftUI compares the document text many times per
    /// keystroke). Here the first edit of a bridged string converts it once;
    /// later edits copy native storage.
    ///
    /// A range that splits a surrogate pair, which a native string cannot
    /// represent, gets NSString's result (and NSString's exception when out
    /// of bounds).
    public func replacingUTF16Range(_ range: NSRange, with replacement: String) -> String {
        let units = utf16
        guard range.location >= 0, range.length >= 0,
              let lower = units.index(units.startIndex, offsetBy: range.location, limitedBy: units.endIndex),
              let upper = units.index(lower, offsetBy: range.length, limitedBy: units.endIndex),
              lower.samePosition(in: unicodeScalars) != nil,
              upper.samePosition(in: unicodeScalars) != nil else {
            return (self as NSString).replacingCharacters(in: range, with: replacement)
        }
        // Scalar-aligned indices: the splice may fall inside a Character
        // (a combining mark), exactly as NSString's does.
        var result = self
        result.replaceSubrange(lower..<upper, with: replacement)
        return result
    }

    /// This string with its contents in contiguous UTF-8: itself when it
    /// already is, otherwise one O(n) copy (~26 ms for a bridged 2 MB string).
    public func contiguousUTF8() -> String {
        var copy = self
        copy.makeContiguousUTF8()
        return copy
    }
}
