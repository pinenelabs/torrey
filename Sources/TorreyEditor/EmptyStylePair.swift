import Foundation

/// The empty delimiters that styles chosen at a caret put around it in Text and Highlight.
/// It remembers what it added, so choosing a style again takes away only that: the same
/// characters typed by an author look no different, and stay. Keep one per text view, use it
/// in place of `InputRules.toggleWrapper` when nothing is selected, and start a new one when
/// the text changes in any other way.
public struct EmptyStylePair {
    /// From the outside in.
    private var wrappers: [String] = []
    private var source = ""
    private var caret = 0

    public init() {}

    /// Whether the caret is inside a pair added for `wrapper`, which it is only in the text and
    /// at the place that the last `toggle` left. `caret` is a UTF-16 offset.
    public func contains(_ wrapper: String, in source: String, at caret: Int) -> Bool {
        wrappers.contains(wrapper) && isCurrent(in: source, at: caret)
    }

    /// The edit that adds a pair at the caret, or takes away the one it added.
    public mutating func toggle(_ wrapper: String, in source: String, at caret: Int) -> InputRules.WrapperAction {
        if !isCurrent(in: source, at: caret) { wrappers = [] }
        let action: InputRules.WrapperAction
        if let index = wrappers.firstIndex(of: wrapper) {
            let width = wrappers.joined().utf16.count
            wrappers.remove(at: index)
            let opening = wrappers.joined()
            action = .init(replaceRange: NSRange(location: caret - width, length: 2 * width),
                           replacement: opening + wrappers.reversed().joined(),
                           selectionAfter: NSRange(location: caret - width + opening.utf16.count, length: 0))
        } else {
            action = InputRules.toggleWrapper(wrapper, in: source, selection: NSRange(location: caret, length: 0))
            wrappers.append(wrapper)
        }
        self.source = (source as NSString).replacingCharacters(in: action.replaceRange, with: action.replacement)
        self.caret = action.selectionAfter.location
        return action
    }

    private func isCurrent(in source: String, at caret: Int) -> Bool {
        !wrappers.isEmpty && caret == self.caret && MarkdownEditing.sameText(source, self.source)
    }
}
