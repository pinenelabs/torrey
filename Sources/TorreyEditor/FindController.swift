//
//  FindController.swift
//  TorreyEditor
//

import Torrey
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Search matching options shared by macOS and iOS Find & Replace.
public nonisolated struct FindOptions: Equatable, Hashable, Sendable {
    public var caseSensitive: Bool
    public var wholeWord: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
    }
}

/// Snapshot of the Find & Replace UI/session state for host bindings and menus.
public nonisolated struct FindState: Equatable, Sendable {
    public var isVisible: Bool
    public var isReplaceVisible: Bool
    public var query: String
    public var replacement: String
    public var options: FindOptions
    public var matchCount: Int
    /// Zero-based index of the active match, or `nil` when no match is active/selected.
    public var currentMatchIndex: Int?
    public var canReplace: Bool
    public var canReplaceAll: Bool

    public init(
        isVisible: Bool = false,
        isReplaceVisible: Bool = false,
        query: String = "",
        replacement: String = "",
        options: FindOptions = FindOptions(),
        matchCount: Int = 0,
        currentMatchIndex: Int? = nil,
        canReplace: Bool = false,
        canReplaceAll: Bool = false
    ) {
        self.isVisible = isVisible
        self.isReplaceVisible = isReplaceVisible
        self.query = query
        self.replacement = replacement
        self.options = options
        self.matchCount = matchCount
        self.currentMatchIndex = currentMatchIndex
        self.canReplace = canReplace
        self.canReplaceAll = canReplaceAll
    }
}

/// Manages Unicode-safe literal search with match tracking, caret-anchored navigation,
/// and highlight colors shared across macOS and iOS editors.
public final class FindController {
    public init() {}

    // No isolated cleanup is needed. Avoid the iOS 26.0-26.2 task-local
    // runtime crash when UIKit/XCTest releases this object outside a task.
    // https://github.com/swiftlang/swift/issues/88036
    nonisolated deinit {}

    // MARK: - Public State

    /// All match ranges in the current search (UTF-16 full-document coordinates, sorted ascending, disjoint).
    public private(set) var matches: [NSRange] = []

    /// Index of the current match (0 when `matches` is empty).
    public private(set) var currentMatchIndex: Int = 0

    /// Whether `currentMatchIndex` points to an actively selected match.
    public private(set) var hasActiveMatch: Bool = false

    /// The active match index, or `nil` when there are no matches or selection left the match.
    public var activeMatchIndex: Int? {
        guard hasActiveMatch, matches.indices.contains(currentMatchIndex) else { return nil }
        return currentMatchIndex
    }

    /// The active match range, or `nil` when `activeMatchIndex` is `nil`.
    public var activeMatchRange: NSRange? {
        activeMatchIndex.map { matches[$0] }
    }

    /// The current match range, or nil if no matches.
    public var currentMatchRange: NSRange? {
        guard !matches.isEmpty else { return nil }
        return matches[currentMatchIndex]
    }

    /// Current query string.
    public var query: String { currentQuery }

    /// Current search options.
    public private(set) var options: FindOptions = FindOptions()

    // MARK: - Private State

    private var currentQuery: String = ""

    // MARK: - Highlight Colors

    /// Fill color for non-active Find matches.
    public static let findHighlightColor = appearanceColor(PlatformColor.systemYellow, alpha: 0.3)
    /// Fill color for the active Find match.
    public static let currentMatchColor = appearanceColor(PlatformColor.systemYellow, alpha: 0.8)

    /// Custom attribute key to identify find highlights for selective removal
    public static let findHighlightKey = NSAttributedString.Key("TorreyFindHighlight")

    // MARK: - Search

    /// Perform a Unicode-safe literal search for `query` in `text`.
    /// - Parameters:
    ///   - query: The literal search string.
    ///   - text: The full source text to search in.
    ///   - options: Case sensitivity and whole-word matching options.
    ///   - searchRange: Optional UTF-16 subrange (e.g., excluding collapsed frontmatter).
    ///     Returned ranges are always in full-document UTF-16 coordinates.
    public func search(
        for query: String,
        in text: String,
        options: FindOptions = FindOptions(),
        searchRange: NSRange? = nil
    ) {
        currentQuery = query
        self.options = options
        matches = []
        currentMatchIndex = 0
        hasActiveMatch = false

        guard !query.isEmpty else { return }

        let nsText = text as NSString
        let fullLength = nsText.length
        guard fullLength > 0 else { return }

        let bounds: NSRange
        if let searchRange {
            let start = max(0, min(searchRange.location, fullLength))
            let end = max(start, min(NSMaxRange(searchRange), fullLength))
            bounds = NSRange(location: start, length: end - start)
        } else {
            bounds = NSRange(location: 0, length: fullLength)
        }
        guard bounds.length > 0 else { return }

        let compareOptions: NSString.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        let wordConstraints = options.wholeWord ? Self.queryWordBoundaries(for: query) : (false, false)
        let boundsEnd = NSMaxRange(bounds)
        var remaining = bounds

        while remaining.location < boundsEnd && remaining.length > 0 {
            let found = nsText.range(of: query, options: compareOptions, range: remaining, locale: nil)
            if found.location == NSNotFound { break }

            let validBoundaries = Self.isOnGraphemeBoundaries(found, in: nsText)
            let validWord = !validBoundaries ? false : Self.matchesWordBoundaries(
                found,
                in: nsText,
                needStart: wordConstraints.0,
                needEnd: wordConstraints.1
            )

            let nextStart: Int
            if validBoundaries && validWord {
                matches.append(found)
                nextStart = found.location + max(found.length, 1)
            } else {
                // Advance past the opening composed character sequence so we never loop
                // or re-split the same grapheme cluster, without skipping the next cluster.
                let startSeq = nsText.rangeOfComposedCharacterSequence(at: found.location)
                nextStart = max(found.location + 1, NSMaxRange(startSeq))
            }

            if nextStart >= boundsEnd { break }
            remaining = NSRange(location: nextStart, length: boundsEnd - nextStart)
        }

        hasActiveMatch = !matches.isEmpty
    }

    // MARK: - Navigation

    /// Selects a specific match index, or clears the active match when `nil`.
    public func selectMatch(at index: Int?) {
        guard let index, matches.indices.contains(index) else {
            hasActiveMatch = false
            return
        }
        currentMatchIndex = index
        hasActiveMatch = true
    }

    /// Advance to the next match (wraps around).
    /// - Returns: `true` if navigation wrapped from the end back to the start.
    @discardableResult
    public func next() -> Bool {
        guard !matches.isEmpty else { return false }
        let wrapped = hasActiveMatch && currentMatchIndex == matches.count - 1
        currentMatchIndex = hasActiveMatch ? (currentMatchIndex + 1) % matches.count : 0
        hasActiveMatch = true
        return wrapped
    }

    /// Go to the previous match (wraps around).
    /// - Returns: `true` if navigation wrapped from the start back to the end.
    @discardableResult
    public func previous() -> Bool {
        guard !matches.isEmpty else { return false }
        let wrapped = hasActiveMatch && currentMatchIndex == 0
        currentMatchIndex = hasActiveMatch
            ? (currentMatchIndex - 1 + matches.count) % matches.count
            : matches.count - 1
        hasActiveMatch = true
        return wrapped
    }

    /// First match starting at or after `location` (wrapping around), optionally skipping
    /// any match overlapping `excludedRange` (prevents infinite loops when replacing `"a"` -> `"aa"`).
    public func firstMatchIndex(atOrAfter location: Int, excluding excludedRange: NSRange? = nil) -> Int? {
        guard !matches.isEmpty else { return nil }
        let startIdx = lowerBound(forLocation: location)

        func isExcluded(_ match: NSRange) -> Bool {
            guard let excludedRange, excludedRange.length > 0 else { return false }
            return NSIntersectionRange(match, excludedRange).length > 0
        }

        for idx in startIdx..<matches.count where !isExcluded(matches[idx]) {
            return idx
        }
        for idx in 0..<startIdx where !isExcluded(matches[idx]) {
            return idx
        }
        return nil
    }

    /// Last match starting strictly before `location` (wrapping around to the last match).
    public func previousMatchIndex(before location: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        let startIdx = lowerBound(forLocation: location)
        if startIdx > 0 { return startIdx - 1 }
        return matches.count - 1
    }

    /// Returns the index of the match matching `range` exactly (O(log m)), or `nil`.
    public func matchIndex(forSelection range: NSRange) -> Int? {
        guard range.length > 0, !matches.isEmpty else { return nil }
        let idx = lowerBound(forLocation: range.location)
        guard idx < matches.count, matches[idx] == range else { return nil }
        return idx
    }

    /// Binary search for the first match index with `matches[idx].location >= location`.
    private func lowerBound(forLocation location: Int) -> Int {
        var low = 0
        var high = matches.count
        while low < high {
            let mid = low + (high - low) / 2
            if matches[mid].location < location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    // MARK: - Invalidation

    /// Clear all matches and reset state (call when the document text changes)
    public func invalidate() {
        matches = []
        currentMatchIndex = 0
        hasActiveMatch = false
    }

    /// Re-run the current query and options against new text, preserving the nearest match position.
    public func reSearch(in text: String, searchRange: NSRange? = nil) {
        let previousMatch = currentMatchRange
        search(for: currentQuery, in: text, options: options, searchRange: searchRange)

        if let prev = previousMatch, !matches.isEmpty {
            let closest = matches.enumerated().min { a, b in
                abs(a.element.location - prev.location) < abs(b.element.location - prev.location)
            }
            currentMatchIndex = closest?.offset ?? 0
            hasActiveMatch = true
        }
    }

    // MARK: - Unicode Boundary Helpers

    private static func isOnGraphemeBoundaries(_ range: NSRange, in nsText: NSString) -> Bool {
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= nsText.length else { return false }
        let end = NSMaxRange(range)
        // Foundation's rangeOfComposedCharacterSequence treats \r and \n separately,
        // whereas Swift/Unicode grapheme clusters keep CRLF whole.
        if range.location > 0,
           nsText.character(at: range.location) == 0x0A,
           nsText.character(at: range.location - 1) == 0x0D {
            return false
        }
        if end < nsText.length,
           nsText.character(at: end - 1) == 0x0D,
           nsText.character(at: end) == 0x0A {
            return false
        }
        let startSeq = nsText.rangeOfComposedCharacterSequence(at: range.location)
        guard range.location == startSeq.location else { return false }
        let endSeq = nsText.rangeOfComposedCharacterSequence(at: end - 1)
        return end == NSMaxRange(endSeq)
    }

    private static func queryWordBoundaries(for query: String) -> (needStart: Bool, needEnd: Bool) {
        var firstStart: String.Index?
        var lastEnd: String.Index?
        query.enumerateSubstrings(in: query.startIndex..<query.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            if firstStart == nil { firstStart = range.lowerBound }
            lastEnd = range.upperBound
        }
        return (firstStart == query.startIndex, lastEnd == query.endIndex)
    }

    private static func isWhitespaceOrNewline(_ unit: unichar) -> Bool {
        switch unit {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }

    private static func matchesWordBoundaries(_ range: NSRange, in nsText: NSString, needStart: Bool, needEnd: Bool) -> Bool {
        if needStart && !isWordBoundary(at: range.location, isStart: true, in: nsText) {
            return false
        }
        if needEnd && !isWordBoundary(at: NSMaxRange(range), isStart: false, in: nsText) {
            return false
        }
        return true
    }

    private static func isWordBoundary(at offset: Int, isStart: Bool, in nsText: NSString) -> Bool {
        let total = nsText.length
        let maxSpan = 128
        var left = offset
        let leftFloor = max(0, offset - maxSpan)
        while left > leftFloor && !isWhitespaceOrNewline(nsText.character(at: left - 1)) {
            left -= 1
        }
        if left > 0 && left < total {
            left = nsText.rangeOfComposedCharacterSequence(at: left).location
        }

        var right = offset
        let rightCeiling = min(total, offset + maxSpan)
        while right < rightCeiling && !isWhitespaceOrNewline(nsText.character(at: right)) {
            right += 1
        }
        if right > 0 && right < total {
            let seq = nsText.rangeOfComposedCharacterSequence(at: right - 1)
            right = max(right, NSMaxRange(seq))
        }

        guard right > left else { return false }
        let window = nsText.substring(with: NSRange(location: left, length: right - left))
        let target = offset - left
        var matched = false
        window.enumerateSubstrings(in: window.startIndex..<window.endIndex, options: [.byWords, .substringNotRequired]) { _, wordRange, _, stop in
            let boundary = isStart
                ? window.utf16.distance(from: window.startIndex, to: wordRange.lowerBound)
                : window.utf16.distance(from: window.startIndex, to: wordRange.upperBound)
            if boundary == target {
                matched = true
                stop = true
            }
        }
        return matched
    }

    // MARK: - Highlight Attributes

    /// Apply find highlight background colors to all matches in the text storage.
    /// Uses a custom attribute key so highlights can be selectively removed without
    /// affecting other background colors (e.g., code block backgrounds).
    public func applyHighlights(to textStorage: NSTextStorage) {
        guard !matches.isEmpty else { return }

        textStorage.beginEditing()

        for (index, matchRange) in matches.enumerated() {
            guard matchRange.location + matchRange.length <= textStorage.length else { continue }

            let color = (index == currentMatchIndex) ? Self.currentMatchColor : Self.findHighlightColor
            textStorage.addAttributes([
                .backgroundColor: color,
                Self.findHighlightKey: true
            ], range: matchRange)
        }

        textStorage.endEditing()
    }

    /// Remove all find highlight attributes from the text storage
    public func clearHighlights(from textStorage: NSTextStorage) {
        let fullRange = NSRange(location: 0, length: textStorage.length)
        guard fullRange.length > 0 else { return }

        textStorage.beginEditing()
        textStorage.enumerateAttribute(Self.findHighlightKey, in: fullRange) { value, range, _ in
            if value != nil {
                textStorage.removeAttribute(.backgroundColor, range: range)
                textStorage.removeAttribute(Self.findHighlightKey, range: range)
            }
        }
        textStorage.endEditing()
    }
}
