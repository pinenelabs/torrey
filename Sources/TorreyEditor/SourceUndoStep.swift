import Foundation
import Torrey

/// One step of source undo history: the edit (or sorted disjoint edits for a
/// batch operation like Replace All) that turns the source as it is after a
/// change back into the source before it. Only the changed spans are kept, so
/// history costs memory in proportion to what was edited rather than to the
/// document (two whole sources per step grew the heap by ~2 MiB per keystroke
/// at 2 MB).
public struct SourceUndoStep: Equatable, Sendable {
    /// One contiguous span within a step, in UTF-16 coordinates of the source
    /// the step applies to.
    struct Patch: Equatable, Sendable {
        /// Where the edit starts (UTF-16).
        let location: Int
        /// The text at `location` in the source the step applies to.
        let expected: String
        /// The text the step puts in its place.
        let restored: String

        /// The range this patch replaces, in the source the step applies to.
        var range: NSRange { NSRange(location: location, length: expected.utf16.count) }
    }

    /// Sorted ascending, disjoint patches (always non-empty).
    let patches: [Patch]
    /// The UTF-16 length of the source the step applies to.
    let length: Int

    /// Where the first (and typically only) edit starts (UTF-16).
    var location: Int { patches[0].location }
    /// The expected text of the first patch.
    var expected: String { patches[0].expected }
    /// The restored text of the first patch.
    var restored: String { patches[0].restored }

    /// The range the first patch replaces, in the source the step applies to.
    var range: NSRange { patches[0].range }

    /// Whether this step is a single contiguous edit (eligible for incremental splices).
    var isSinglePatch: Bool { patches.count == 1 }

    /// The step's single edit, as `applyFormattingSource` and `applyListsSource`
    /// take it. `nil` for multi-patch steps (e.g., Replace All), which apply via
    /// a bounding diff.
    var edit: (range: NSRange, replacement: String)? {
        guard patches.count == 1 else { return nil }
        return (patches[0].range, patches[0].restored)
    }

    /// The step that undoes this one, applying to the source this one restores.
    public var inverse: SourceUndoStep {
        var delta = 0
        var reversed: [Patch] = []
        reversed.reserveCapacity(patches.count)
        for patch in patches {
            reversed.append(Patch(location: patch.location + delta,
                                  expected: patch.restored,
                                  restored: patch.expected))
            delta += patch.restored.utf16.count - patch.expected.utf16.count
        }
        return SourceUndoStep(patches: reversed, length: length + delta)
    }

    init(location: Int, expected: String, restored: String, length: Int) {
        self.patches = [Patch(location: location, expected: expected, restored: restored)]
        self.length = length
    }

    init(patches: [Patch], length: Int) {
        precondition(!patches.isEmpty, "SourceUndoStep requires at least one patch")
        self.patches = patches
        self.length = length
    }

    /// The step reverting the change that replaced `edit.range` of `previous`
    /// with `edit.replacement`. Nil only when the code units are unchanged.
    /// The step is the one `init(reverting:to:)` gives for the two sources,
    /// found by reading `previous` only around the edit.
    init?(reverting edit: (range: NSRange, replacement: String), in previous: String) {
        let old = previous as NSString
        guard edit.range.location >= 0, edit.range.length >= 0, NSMaxRange(edit.range) <= old.length,
              let change = Self.codeUnitDifference(applying: edit, to: old) else { return nil }
        self.init(change, in: old)
    }

    /// The step reverting a batch of sorted, disjoint edits applied simultaneously
    /// to `previous` (in `previous`'s pre-edit UTF-16 coordinates). Nil when no
    /// code units change or edits are invalid/overlapping.
    public init?(reverting edits: [(range: NSRange, replacement: String)], in previous: String) {
        guard !edits.isEmpty else { return nil }
        if edits.count == 1 {
            self.init(reverting: edits[0], in: previous)
            return
        }
        let old = previous as NSString
        var cumulativeDelta = 0
        var previousEnd = 0
        var built: [Patch] = []
        built.reserveCapacity(edits.count)

        for edit in edits {
            guard edit.range.location >= previousEnd,
                  edit.range.length >= 0,
                  NSMaxRange(edit.range) <= old.length else { return nil }
            let removed = old.substring(with: edit.range)
            let removedNS = removed as NSString
            let insertedNS = edit.replacement as NSString
            if let trimmed = Self.trimmedDifference(from: removedNS, to: insertedNS) {
                let postLocation = edit.range.location + trimmed.offset + cumulativeDelta
                built.append(Patch(
                    location: postLocation,
                    expected: Self.ownedCopy(trimmed.inserted),
                    restored: Self.ownedCopy(trimmed.removed)
                ))
            }
            cumulativeDelta += insertedNS.length - edit.range.length
            previousEnd = NSMaxRange(edit.range)
        }
        guard !built.isEmpty else { return nil }
        self.init(patches: built, length: old.length + cumulativeDelta)
    }

    /// The step reverting `previous` to `current`, found by comparing their
    /// code units once. Nil only when the code units are unchanged.
    public init?(reverting previous: String, to current: String) {
        let old = previous as NSString
        guard let change = MarkdownEditing.codeUnitDifference(from: old, to: current as NSString) else { return nil }
        self.init((change.range, change.replacement), in: old)
    }

    /// The step reverting `change`, the code units that differ between `old`
    /// and the source after it. Even canonically equivalent changes need a
    /// step: earlier steps address the exact code units and offsets before it.
    private init(_ change: (range: NSRange, replacement: String), in old: NSString) {
        let removed = old.substring(with: change.range)
        self.init(location: change.range.location, expected: Self.ownedCopy(change.replacement), restored: Self.ownedCopy(removed),
                  length: old.length - change.range.length + (change.replacement as NSString).length)
    }

    /// Trims common UTF-16 prefix and suffix between `removed` and `inserted`
    /// while keeping surrogate pairs whole. Returns nil if the code units match.
    private static func trimmedDifference(from removed: NSString, to inserted: NSString) -> (offset: Int, removed: String, inserted: String)? {
        let oldLen = removed.length
        let newLen = inserted.length
        let shorter = min(oldLen, newLen)
        var prefix = 0
        while prefix < shorter, removed.character(at: prefix) == inserted.character(at: prefix) { prefix += 1 }
        if prefix == shorter && oldLen == newLen { return nil }
        var suffix = 0
        while suffix < shorter - prefix,
              removed.character(at: oldLen - suffix - 1) == inserted.character(at: newLen - suffix - 1) {
            suffix += 1
        }
        if prefix > 0, UTF16.isLeadSurrogate(removed.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(removed.character(at: oldLen - suffix)) { suffix -= 1 }
        let removedSlice = removed.substring(with: NSRange(location: prefix, length: oldLen - suffix - prefix))
        let insertedSlice = inserted.substring(with: NSRange(location: prefix, length: newLen - suffix - prefix))
        return (prefix, removedSlice, insertedSlice)
    }

    /// `MarkdownEditing.codeUnitDifference(from: old, to: new)`, where `new`
    /// is `old` with `edit` applied, reading `old` from the edit outwards only
    /// as far as the two differ: the common prefix runs at least to the edit
    /// and the common suffix at least over what follows it.
    private static func codeUnitDifference(applying edit: (range: NSRange, replacement: String),
                                           to old: NSString) -> (range: NSRange, replacement: String)? {
        let inserted = edit.replacement as NSString
        let location = edit.range.location, removedLength = edit.range.length
        let oldLength = old.length, newLength = oldLength - removedLength + inserted.length
        func new(_ index: Int) -> unichar {
            if index < location { return old.character(at: index) }
            if index < location + inserted.length { return inserted.character(at: index - location) }
            return old.character(at: index - inserted.length + removedLength)
        }
        let shorter = min(oldLength, newLength)
        var prefix = min(location, shorter)
        while prefix < shorter, old.character(at: prefix) == new(prefix) { prefix += 1 }
        if prefix == shorter && oldLength == newLength { return nil }
        var suffix = min(oldLength - NSMaxRange(edit.range), shorter - prefix)
        while suffix < shorter - prefix, old.character(at: oldLength - suffix - 1) == new(newLength - suffix - 1) { suffix += 1 }
        // Keep surrogate pairs whole on both sides of the change.
        if prefix > 0, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(old.character(at: oldLength - suffix)) { suffix -= 1 }
        var units = (prefix..<(newLength - suffix)).map(new)
        let replacement = NSString(characters: &units, length: units.count) as String
        return (NSRange(location: prefix, length: oldLength - suffix - prefix), replacement)
    }

    /// `text` in storage of its own: an NSString substring may keep its whole
    /// source alive. Native when it can be; a lone surrogate (an edit may
    /// split a pair, as NSString's do), which a native string would replace,
    /// keeps it UTF-16.
    private static func ownedCopy(_ text: String) -> String {
        // Read through NSString: a bridged String's own views repair lone surrogates.
        let string = text as NSString
        var units = [unichar](repeating: 0, count: string.length)
        string.getCharacters(&units, range: NSRange(location: 0, length: units.count))
        return hasLoneSurrogate(units) ? NSString(characters: units, length: units.count) as String : text.contiguousUTF8()
    }

    private static func hasLoneSurrogate(_ units: [unichar]) -> Bool {
        var pendingLead = false
        for unit in units {
            if pendingLead {
                pendingLead = false
                if UTF16.isTrailSurrogate(unit) { continue }
                return true
            }
            if UTF16.isLeadSurrogate(unit) { pendingLead = true } else if UTF16.isTrailSurrogate(unit) { return true }
        }
        return pendingLead
    }

    private static func hasLoneSurrogate(_ text: String) -> Bool {
        let string = text as NSString
        var units = [unichar](repeating: 0, count: string.length)
        string.getCharacters(&units, range: NSRange(location: 0, length: units.count))
        return hasLoneSurrogate(units)
    }

    /// Whether `source` is the text this step applies to, as far as the step
    /// can tell without keeping that text: its length, and the code units at
    /// every patch's range. (A source revision, checked by the caller, covers
    /// edits elsewhere.)
    func applies(to source: String) -> Bool {
        let text = source as NSString
        guard text.length == length else { return false }
        var previousEnd = 0
        for patch in patches {
            let r = patch.range
            guard r.location >= previousEnd, NSMaxRange(r) <= text.length else { return false }
            guard MarkdownEditing.sameUnits(text.substring(with: r) as NSString, patch.expected as NSString) else {
                return false
            }
            previousEnd = NSMaxRange(r)
        }
        return true
    }

    /// The source this step restores from `source`, or nil when `source` is
    /// not the text it applies to. The caller must check its document
    /// revision too, since only the changed ranges and length are verified.
    public func restoring(_ source: String) -> String? {
        guard applies(to: source) else { return nil }
        let isNative = source.utf8.withContiguousStorageIfAvailable { _ in true } ?? false
        if patches.count == 1 {
            // Edit a native source natively (see `String.replacingUTF16Range`).
            // A source bridged from NSString may hold a lone surrogate, as may
            // `restored`; a native string cannot, so NSString's edit keeps them.
            guard isNative, !Self.hasLoneSurrogate(restored) else {
                return (source as NSString).replacingCharacters(in: range, with: restored)
            }
            return source.replacingUTF16Range(range, with: restored)
        }
        if isNative, !patches.contains(where: { Self.hasLoneSurrogate($0.restored) }),
           let rebuilt = Self.applyNativePatches(patches, to: source) {
            return rebuilt
        }
        let ns = source as NSString
        let rebuilt = NSMutableString()
        var cursor = 0
        for patch in patches {
            if patch.location > cursor {
                rebuilt.append(ns.substring(with: NSRange(location: cursor, length: patch.location - cursor)))
            }
            rebuilt.append(patch.restored)
            cursor = NSMaxRange(patch.range)
        }
        if cursor < ns.length {
            rebuilt.append(ns.substring(from: cursor))
        }
        return rebuilt as String
    }

    /// Applies sorted disjoint patches to a native UTF-8 `String` in one O(n + k) forward pass.
    /// Returns nil if any patch boundary splits a UTF-16 surrogate pair (caller falls back to NSString).
    private static func applyNativePatches(_ patches: [Patch], to source: String) -> String? {
        let utf16 = source.utf16
        let totalDelta = patches.reduce(0) { $0 + $1.restored.utf8.count - $1.expected.utf8.count }
        var result = String()
        result.reserveCapacity(max(0, source.utf8.count + totalDelta))
        var cursorUTF16 = 0
        var cursorIndex = utf16.startIndex
        for patch in patches {
            let patchStart = utf16.index(cursorIndex, offsetBy: patch.location - cursorUTF16)
            let patchEnd = utf16.index(patchStart, offsetBy: patch.expected.utf16.count)
            guard patchStart.samePosition(in: source.unicodeScalars) != nil,
                  patchEnd.samePosition(in: source.unicodeScalars) != nil else {
                return nil
            }
            if cursorIndex < patchStart {
                result.append(contentsOf: source[cursorIndex..<patchStart])
            }
            result.append(patch.restored)
            cursorIndex = patchEnd
            cursorUTF16 = NSMaxRange(patch.range)
        }
        if cursorIndex < utf16.endIndex {
            result.append(contentsOf: source[cursorIndex..<utf16.endIndex])
        }
        return result
    }
}
