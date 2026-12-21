import Foundation
import Torrey

/// One native edit, verified against the display before and after input.
/// Keep this value only for the duration of the edit. Undo retains just
/// the changed span, never these document snapshots.
public struct NativeTextEdit {
    public let change: MarkdownEditing.Change
    public let display: String
    let previousLength: Int

    public init?(from previous: String, to display: String, proposed: MarkdownEditing.Change?) {
        guard let change = MarkdownEditing.nativeDifference(from: previous, to: display, proposed: proposed) else {
            return nil
        }
        self.change = change
        self.display = display
        previousLength = previous.utf16.count
    }

    /// A source edit constructed from the verified input. The host maps the
    /// range because the two sides of a hidden delimiter can share a caret.
    public struct Mapped {
        public let input: NativeTextEdit
        public let source: String
        let previous: String
        let change: MarkdownEditing.Change

        fileprivate init(input: NativeTextEdit, previous: String, change: MarkdownEditing.Change) {
            self.input = input
            self.previous = previous
            self.change = change
            source = previous.replacingUTF16Range(change.range, with: change.replacement)
        }

        /// A transformation or an earlier marked-text edit may have changed
        /// the source independently. In that case recompute from both texts.
        public func undoStep(from original: String, to current: String) -> SourceUndoStep? {
            guard MarkdownEditing.sameText(previous, original), MarkdownEditing.sameText(source, current) else { return nil }
            return SourceUndoStep(reverting: (change.range, change.replacement), in: previous)
        }
    }

    /// A host may need a separator before the first character after frontmatter.
    /// Returns nil for out-of-bounds ranges or endpoints inside a UTF-16 surrogate pair.
    public func replacing(_ range: NSRange, in source: String, prefix: String = "") -> Mapped? {
        let length = source.utf16.count
        guard range.location >= 0, range.location <= length, range.length >= 0,
              range.length <= length - range.location,
              !MarkdownEditing.splitsSurrogatePair(at: range.location, in: source as NSString),
              !MarkdownEditing.splitsSurrogatePair(at: NSMaxRange(range), in: source as NSString) else { return nil }
        return Mapped(input: self, previous: source,
                      change: .init(range: range, replacement: prefix + change.replacement))
    }
}
