//
//  PositionMap.swift
//  Torrey
//

import Foundation

/// Bidirectional mapping between source Markdown positions and rendered (stripped) positions.
/// Built from a list of edits (removals, insertions, or replacements). After construction it
/// changes only through `splice(stage:replacingEditsAt:with:shiftingLaterBy:)`.
nonisolated public struct PositionMap: Sendable {
    /// One edit as `init(edits:)` takes it.
    public typealias EditSpan = (sourceOffset: Int, sourceLength: Int, renderedLength: Int)


    /// A source-text edit: `sourceLength` chars at `sourceOffset` became `renderedLength` chars.
    /// - Removal:     sourceLength > renderedLength  (e.g., `**` deleted)
    /// - Insertion:   renderedLength > sourceLength   (e.g., `---` → 20 × `─`)
    /// - Replacement: both > 0, different lengths      (e.g., task checkbox)
    ///
    /// Besides the edit itself, each entry carries the running totals of every edit up to
    /// and including it, so a lookup is a pair of binary searches instead of a walk over all
    /// edits. The totals are running *maxima* of the span ends rather than the ends
    /// themselves: for well-formed (non-overlapping) edits the two are identical, and for
    /// overlapping input the maxima stay monotone, which is what lets a binary search find
    /// the same first matching edit the original linear walk found.
    private struct Edit {
        var sourceOffset: Int
        let sourceLength: Int
        let renderedLength: Int
        /// Sum of the `delta` of every earlier edit.
        var deltaBefore: Int
        /// Largest `sourceOffset + sourceLength` among this and earlier edits.
        var maxSourceEnd: Int
        /// Largest `renderedOffset` among this and earlier edits.
        var maxRenderedStart: Int
        /// Largest `renderedOffset + renderedLength` among this and earlier edits.
        var maxRenderedEnd: Int

        var delta: Int { renderedLength - sourceLength }
        var span: EditSpan { (sourceOffset, sourceLength, renderedLength) }
    }

    /// Edits ordered by `sourceOffset`; edits sharing an offset keep their input order.
    private var edits: [Edit]
    /// Sum of the `delta` of every edit.
    private var totalDelta: Int
    private var stages: [PositionMap]

    /// A collapsed metadata prefix outside the displayed editor's selection and clipboard scope.
    public let hiddenSourcePrefixLength: Int

    // MARK: - Initializers

    public init(edits: [(sourceOffset: Int, sourceLength: Int, renderedLength: Int)]) {
        self.init(edits: edits, hiddenSourcePrefixLength: 0)
    }

    init(edits: [EditSpan], hiddenSourcePrefixLength: Int) {
        self.hiddenSourcePrefixLength = hiddenSourcePrefixLength
        stages = []

        // `sorted(by:)` is not documented as stable, so tie-break on the input index to keep
        // edits that share an offset in input order. Edits arrive sorted in practice.
        let isSorted = zip(edits, edits.dropFirst()).allSatisfy { $0.sourceOffset <= $1.sourceOffset }
        let ordered = isSorted ? edits : edits.enumerated()
            .sorted { ($0.element.sourceOffset, $0.offset) < ($1.element.sourceOffset, $1.offset) }
            .map(\.element)

        var built: [Edit] = []
        built.reserveCapacity(ordered.count)
        var totals = RunningTotals()
        for e in ordered { built.append(totals.appending(e)) }
        self.edits = built
        totalDelta = totals.deltaBefore
    }

    /// The running sums and maxima an edit's entry carries, accumulated in edit order.
    private struct RunningTotals {
        var deltaBefore = 0
        var maxSourceEnd = Int.min
        var maxRenderedStart = Int.min
        var maxRenderedEnd = Int.min

        /// The entry for `e` following every edit accumulated so far; accumulates `e`.
        mutating func appending(_ e: EditSpan) -> Edit {
            let renderedOffset = e.sourceOffset + deltaBefore
            maxSourceEnd = max(maxSourceEnd, e.sourceOffset + e.sourceLength)
            maxRenderedStart = max(maxRenderedStart, renderedOffset)
            maxRenderedEnd = max(maxRenderedEnd, renderedOffset + e.renderedLength)
            let edit = Edit(sourceOffset: e.sourceOffset, sourceLength: e.sourceLength, renderedLength: e.renderedLength,
                            deltaBefore: deltaBefore, maxSourceEnd: maxSourceEnd,
                            maxRenderedStart: maxRenderedStart, maxRenderedEnd: maxRenderedEnd)
            deltaBefore += e.renderedLength - e.sourceLength
            return edit
        }

        /// The totals after `edit`, an entry these totals produced.
        init(after edit: Edit) {
            deltaBefore = edit.deltaBefore + edit.delta
            maxSourceEnd = edit.maxSourceEnd
            maxRenderedStart = edit.maxRenderedStart
            maxRenderedEnd = edit.maxRenderedEnd
        }

        init() {}
    }

    /// Convenience: build from pure removals (renderedLength = 0 for each).
    public init(removals: [(sourceOffset: Int, length: Int)]) {
        self.init(edits: removals.map {
            (sourceOffset: $0.sourceOffset, sourceLength: $0.length, renderedLength: 0)
        })
    }

    /// Composes a later display transformation without losing source affinity.
    public func followed(by next: PositionMap) -> PositionMap {
        PositionMap(stages: (stages.isEmpty ? [self] : stages) + (next.stages.isEmpty ? [next] : next.stages))
    }

    private init(stages: [PositionMap]) {
        self.stages = stages
        hiddenSourcePrefixLength = stages.first?.hiddenSourcePrefixLength ?? 0
        edits = []
        totalDelta = 0
    }

    // MARK: - Stages and splicing

    /// The number of stages: one for a map built from edits, more once composed with `followed(by:)`.
    public var stageCount: Int { stages.isEmpty ? 1 : stages.count }

    /// The number of edits in `stage`.
    public func editCount(inStage stage: Int) -> Int {
        guard !stages.isEmpty else {
            precondition(stage == 0, "stage out of range")
            return edits.count
        }
        return stages[stage].edits.count
    }

    /// The edits of `stage` at `indices`, in order.
    public func edits(inStage stage: Int, indices: Range<Int>) -> [EditSpan] {
        guard !stages.isEmpty else {
            precondition(stage == 0, "stage out of range")
            return edits[indices].map(\.span)
        }
        return stages[stage].edits(inStage: 0, indices: indices)
    }

    /// `renderedPosition(fromSource:)` of `stage` alone.
    public func renderedPosition(fromSource source: Int, inStage stage: Int) -> Int {
        guard !stages.isEmpty else {
            precondition(stage == 0, "stage out of range")
            return renderedPosition(fromSource: source)
        }
        return stages[stage].renderedPosition(fromSource: source)
    }

    /// The indices of `stage`'s edits whose `sourceOffset` lies in `offsets` (offsets
    /// ascend, so these are contiguous).
    public func editIndices(inStage stage: Int, sourceOffsets offsets: Range<Int>) -> Range<Int> {
        guard !stages.isEmpty else {
            precondition(stage == 0, "stage out of range")
            let lower = firstIndex(in: 0..<edits.count) { edits[$0].sourceOffset >= offsets.lowerBound }
            let upper = firstIndex(in: lower..<edits.count) { edits[$0].sourceOffset >= offsets.upperBound }
            return lower..<upper
        }
        return stages[stage].editIndices(inStage: 0, sourceOffsets: offsets)
    }

    /// Replaces `stage`'s edits at `indices` with `replacement` and adds `delta` to the
    /// `sourceOffset` of every later edit of that stage. Other stages are unchanged.
    ///
    /// Every answer afterwards equals that of rebuilding the stage with `init(edits:)`
    /// from the earlier edits, `replacement`, and the shifted later edits, in that order,
    /// which must ascend by `sourceOffset` (asserted). Costs O(log n) plus the replaced
    /// and later edits, updated in place when the storage is not shared.
    public mutating func splice(stage: Int, replacingEditsAt indices: Range<Int>, with replacement: [EditSpan],
                                shiftingLaterBy delta: Int) {
        guard !stages.isEmpty else {
            precondition(stage == 0, "stage out of range")
            spliceEdits(at: indices, with: replacement, shiftingLaterBy: delta)
            return
        }
        stages[stage].spliceEdits(at: indices, with: replacement, shiftingLaterBy: delta)
    }

    private mutating func spliceEdits(at indices: Range<Int>, with replacement: [EditSpan], shiftingLaterBy delta: Int) {
        precondition(indices.lowerBound >= 0 && indices.upperBound <= edits.count, "indices out of range")
        #if DEBUG
        let previous = indices.lowerBound > 0 ? edits[indices.lowerBound - 1].sourceOffset : Int.min
        let next = indices.upperBound < edits.count ? edits[indices.upperBound].sourceOffset + delta : Int.max
        let offsets = [previous] + replacement.map(\.sourceOffset) + [next]
        assert(zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 }, "spliced edits must ascend by sourceOffset")
        #endif
        var totals = indices.lowerBound == 0 ? RunningTotals() : RunningTotals(after: edits[indices.lowerBound - 1])
        let entries = replacement.map { totals.appending($0) }
        edits.replaceSubrange(indices, with: entries)
        // Later edits keep their spans; their offsets, sums and maxima follow.
        let start = indices.lowerBound + entries.count
        edits.withUnsafeMutableBufferPointer { buffer in
            for index in start..<buffer.count {
                var shifted = buffer[index].span
                shifted.sourceOffset += delta
                buffer[index] = totals.appending(shifted)
            }
        }
        totalDelta = totals.deltaBefore
    }

    // MARK: - Source → Rendered

    /// Source position -> rendered position.
    /// Positions inside an edit's source span clamp to the edit's rendered boundary.
    ///
    /// O(log n) in the number of edits (staged maps: per stage).
    public func renderedPosition(fromSource source: Int) -> Int {
        if !stages.isEmpty { return stages.reduce(source) { $1.renderedPosition(fromSource: $0) } }
        // Only edits starting at or before `source` can affect it (a pure insertion at
        // `source` itself counts, so it resolves downstream, after the inserted text).
        let reachable = firstIndex(in: 0..<edits.count) { edits[$0].sourceOffset > source }
        // The first of those whose source span contains `source`, if any.
        let containing = firstIndex(in: 0..<reachable) { edits[$0].maxSourceEnd > source }
        if containing < reachable {
            // Inside an edit's source span — clamp to boundary
            return edits[containing].sourceOffset + deltaBefore(containing)
        }
        return source + deltaBefore(reachable)
    }

    // MARK: - Rendered → Source

    /// Rendered position -> source position.
    /// - Parameter upstream: When true, positions that fall exactly at an edit boundary
    ///   resolve to before the edit (upstream). Default is false (downstream / after edit).
    ///
    /// O(log n) in the number of edits (staged maps: per stage).
    public func sourcePosition(fromRendered rendered: Int, upstream: Bool = false) -> Int {
        if !stages.isEmpty { return stages.reversed().reduce(rendered) { $1.sourcePosition(fromRendered: $0, upstream: upstream) } }
        // The hidden metadata belongs to the disclosure, even when the first
        // visible body line owns its opening Markdown syntax (upstream affinity).
        if upstream && rendered == 0 && hiddenSourcePrefixLength > 0 { return hiddenSourcePrefixLength }
        // Edits that start before `rendered` (upstream: strictly before) are the only ones
        // that can affect it; the first one starting at or after it ends the walk.
        let reachable = firstIndex(in: 0..<edits.count) {
            upstream ? edits[$0].maxRenderedStart >= rendered : edits[$0].maxRenderedStart > rendered
        }
        // The first of those whose rendered span contains `rendered`, if any.
        let containing = firstIndex(in: 0..<reachable) { edits[$0].maxRenderedEnd > rendered }
        if containing < reachable {
            // Inside an edit's rendered span — return source start
            return edits[containing].sourceOffset
        }
        return rendered - deltaBefore(reachable)
    }

    // MARK: - Lookup helpers

    /// Sum of the `delta` of the first `count` edits.
    private func deltaBefore(_ count: Int) -> Int {
        count < edits.count ? edits[count].deltaBefore : totalDelta
    }

    /// The first index in `range` for which `predicate` holds, or `range.upperBound` if none.
    /// `predicate` must be false for a prefix of `range` and true for the rest.
    private func firstIndex(in range: Range<Int>, where predicate: (Int) -> Bool) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    // MARK: - Range Conversions

    /// A tap after the last code character shares a display position with the
    /// end of the hidden closing fence. Insert before the fence's line break.
    /// A new block's single visible newline already ends its only code line,
    /// so the stop after it is outside the block.
    public func codeBlockInsertionPosition(fromRendered location: Int, in display: NSString,
                                           panels: [CodeBlockPanel]) -> Int? {
        let index = firstIndex(in: panels.indices) { NSMaxRange(panels[$0].range) >= location }
        guard index < panels.count else { return nil }
        let panel = panels[index]
        guard location > 0, panel.range.length > 0, NSMaxRange(panel.range) == location, location <= display.length,
              panel.endsWithEmptyLine || ![0x0A, 0x0D].contains(display.character(at: location - 1)) else { return nil }
        let inside = sourcePosition(fromRendered: location, upstream: true)
        return inside < sourcePosition(fromRendered: location) ? inside : nil
    }

    /// NSRange in rendered text -> NSRange in source text.
    /// Uses downstream affinity for start and upstream affinity for end.
    public func sourceRange(fromRendered range: NSRange) -> NSRange {
        let start = sourcePosition(fromRendered: range.location)
        let end = sourcePosition(fromRendered: range.location + range.length, upstream: range.length > 0)
        return NSRange(location: start, length: end - start)
    }

    // CRLF is one Swift Character. Inspect the final code unit to recognize
    // all three Markdown line endings without rewriting the clipboard text.
    package static func pasteEndsInLineBreak(_ text: String) -> Bool {
        guard let last = text.utf16.last else { return false }
        return last == 10 || last == 13
    }

    /// Maps a clipboard selection to source. A fully selected display line owns
    /// its hidden opening and closing syntax. A selected newline ends before
    /// the next line's prefix, even when both share a display position.
    public func clipboardSourceRange(for selection: NSRange, in display: NSString, pasting text: String = "") -> NSRange {
        clipboardSourceRange(for: selection, in: display, pasting: text, codeBlockPanels: [])
    }

    /// Include panels from the same render to keep a paste at the last code
    /// character on the content side of a hidden closing fence.
    public func clipboardSourceRange(for selection: NSRange, in display: NSString, pasting text: String = "",
                                     codeBlockPanels: [CodeBlockPanel]) -> NSRange {
        if selection.length == 0 {
            if let inside = codeBlockInsertionPosition(fromRendered: selection.location, in: display, panels: codeBlockPanels) {
                return NSRange(location: inside, length: 0)
            }
            // Insert complete rows before the next row's hidden Markdown prefix.
            let atLineStart = display.lineRange(for: selection).location == selection.location
            let upstream = atLineStart && Self.pasteEndsInLineBreak(text)
            return NSRange(location: sourcePosition(fromRendered: selection.location, upstream: upstream), length: 0)
        }
        let start = selection.location
        let end = NSMaxRange(selection)
        if start == 0 && end == display.length {
            // Select All also owns any source-only prefix or suffix.
            return NSRange(location: hiddenSourcePrefixLength, length: sourcePosition(fromRendered: end) - hiddenSourcePrefixLength)
        }
        var firstStart = 0, firstContentEnd = 0, lastStart = 0, lastContentEnd = 0
        display.getLineStart(&firstStart, end: nil, contentsEnd: &firstContentEnd,
                             for: NSRange(location: start, length: 1))
        display.getLineStart(&lastStart, end: nil, contentsEnd: &lastContentEnd,
                             for: NSRange(location: end - 1, length: 1))
        let ownsOpening = start == firstStart && end >= firstContentEnd
        let ownsClosing = start <= lastStart && end == lastContentEnd
        let lower = sourcePosition(fromRendered: start, upstream: ownsOpening)
        let upper = sourcePosition(fromRendered: end, upstream: !ownsClosing)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    /// NSRange in source text -> NSRange in rendered text.
    public func renderedRange(fromSource range: NSRange) -> NSRange {
        let start = renderedPosition(fromSource: range.location)
        let end = renderedPosition(fromSource: range.location + range.length)
        return NSRange(location: start, length: end - start)
    }

    /// True if `sourceRange` overlaps any stripped, replaced, or inserted syntax span
    /// (such as `**`, link destinations, image markers, task checkboxes, or a hidden
    /// frontmatter prefix), meaning rendered text does not show the range's source
    /// characters verbatim.
    ///
    /// O(log e) in the number of edits (per stage for staged maps).
    public func intersectsHiddenSyntax(_ sourceRange: NSRange) -> Bool {
        if !stages.isEmpty {
            var current = sourceRange
            for stage in stages {
                if stage.intersectsHiddenSyntax(current) { return true }
                current = stage.renderedRange(fromSource: current)
            }
            return false
        }
        let start = sourceRange.location
        let end = NSMaxRange(sourceRange)
        guard start >= 0, end >= start else { return false }
        if start < hiddenSourcePrefixLength { return true }
        guard !edits.isEmpty else { return false }
        if start == end {
            let reachable = firstIndex(in: 0..<edits.count) { edits[$0].sourceOffset >= start }
            let containing = firstIndex(in: 0..<reachable) { edits[$0].maxSourceEnd > start }
            var index = containing
            while index < reachable {
                let edit = edits[index]
                if edit.sourceOffset < start && edit.sourceOffset + edit.sourceLength > start {
                    return true
                }
                index += 1
            }
            return false
        }
        // Any edit starting strictly before `end` could overlap `[start, end)`.
        let reachable = firstIndex(in: 0..<edits.count) { edits[$0].sourceOffset >= end }
        let containing = firstIndex(in: 0..<reachable) { edits[$0].maxSourceEnd > start }
        var index = containing
        while index < reachable {
            let edit = edits[index]
            if edit.sourceOffset + edit.sourceLength > start && (edit.sourceLength > 0 || edit.renderedLength > 0) {
                return true
            }
            index += 1
        }
        return false
    }
}
