import Foundation
@MainActor public struct EditorActions {
    public var returnFromFootnote: @MainActor () -> Void = {}
    public var followFootnote: @MainActor () -> Void = {}
    public var showFind: @MainActor () -> Void = {}
    public var showFindAndReplace: @MainActor () -> Void = {}
    public var findNext: @MainActor () -> Void = {}
    public var findPrevious: @MainActor () -> Void = {}
    public var useSelectionForFind: @MainActor () -> Void = {}
    /// Whether a Render typing style has been turned on at the insertion point.
    public var isTypingStyleActive: @MainActor (String) -> Bool = { _ in false }
    /// The formats of the current line or selection.
    public var activeFormats: @MainActor () -> ActiveFormats = { ActiveFormats() }
    /// Returns keyboard focus to the document, where typing goes on after the Mac Format menu.
    public var focusEditor: @MainActor () -> Void = {}
    public var toggleBold: @MainActor () -> Void
    public var toggleItalic: @MainActor () -> Void
    public var indent: @MainActor () -> Void
    public var outdent: @MainActor () -> Void
    /// Checks or unchecks the task on the current line, or makes the line a task. In Render, and
    /// for a selection, the Mac editor turns the task markers on or off instead.
    public var toggleCheckbox: @MainActor () -> Void
    /// Makes the selected lines tasks, or takes their task markers off. The same as
    /// `toggleCheckbox` unless the host sets it.
    public var toggleChecklist: @MainActor () -> Void
    public var insertLink: @MainActor () -> Void
    public var toggleHeading: @MainActor (Int) -> Void
    public var toggleStrikethrough: @MainActor () -> Void
    public var toggleInlineCode: @MainActor () -> Void
    public var insertCodeBlock: @MainActor () -> Void
    public var toggleBlockquote: @MainActor () -> Void
    public var toggleBlockquoteLines: @MainActor () -> Void
    public var toggleUnorderedList: @MainActor () -> Void
    public var toggleOrderedList: @MainActor () -> Void
    /// Move the cursor to a source-coordinate offset and scroll it visible
    /// (mapped through the PositionMap in Render mode). Used by the outline.
    public var goToSourceLocation: @MainActor (Int) -> Void
    // MARK: Table row/column operations (Text/Highlight modes only)
    public var insertTableRowAbove: @MainActor () -> Void
    public var insertTableRowBelow: @MainActor () -> Void
    public var deleteTableRow: @MainActor () -> Void
    public var insertTableColumnBefore: @MainActor () -> Void
    public var insertTableColumnAfter: @MainActor () -> Void
    public var deleteTableColumn: @MainActor () -> Void

    public init(toggleBold: @escaping @MainActor () -> Void, toggleItalic: @escaping @MainActor () -> Void, indent: @escaping @MainActor () -> Void, outdent: @escaping @MainActor () -> Void, toggleCheckbox: @escaping @MainActor () -> Void, insertLink: @escaping @MainActor () -> Void, toggleHeading: @escaping @MainActor (Int) -> Void, toggleStrikethrough: @escaping @MainActor () -> Void, toggleInlineCode: @escaping @MainActor () -> Void, insertCodeBlock: @escaping @MainActor () -> Void, toggleBlockquote: @escaping @MainActor () -> Void, toggleBlockquoteLines: @escaping @MainActor () -> Void, toggleUnorderedList: @escaping @MainActor () -> Void, toggleOrderedList: @escaping @MainActor () -> Void, goToSourceLocation: @escaping @MainActor (Int) -> Void, insertTableRowAbove: @escaping @MainActor () -> Void, insertTableRowBelow: @escaping @MainActor () -> Void, deleteTableRow: @escaping @MainActor () -> Void, insertTableColumnBefore: @escaping @MainActor () -> Void, insertTableColumnAfter: @escaping @MainActor () -> Void, deleteTableColumn: @escaping @MainActor () -> Void) {
        self.toggleBold = toggleBold
        self.toggleItalic = toggleItalic
        self.indent = indent
        self.outdent = outdent
        self.toggleCheckbox = toggleCheckbox
        toggleChecklist = toggleCheckbox
        self.insertLink = insertLink
        self.toggleHeading = toggleHeading
        self.toggleStrikethrough = toggleStrikethrough
        self.toggleInlineCode = toggleInlineCode
        self.insertCodeBlock = insertCodeBlock
        self.toggleBlockquote = toggleBlockquote
        self.toggleBlockquoteLines = toggleBlockquoteLines
        self.toggleUnorderedList = toggleUnorderedList
        self.toggleOrderedList = toggleOrderedList
        self.goToSourceLocation = goToSourceLocation
        self.insertTableRowAbove = insertTableRowAbove
        self.insertTableRowBelow = insertTableRowBelow
        self.deleteTableRow = deleteTableRow
        self.insertTableColumnBefore = insertTableColumnBefore
        self.insertTableColumnAfter = insertTableColumnAfter
        self.deleteTableColumn = deleteTableColumn
    }
}
