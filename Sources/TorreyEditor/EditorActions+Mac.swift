#if os(macOS)
import AppKit
public extension EditorActions {
    init(controller: MacEditorViewController) {
        self = EditorActions(
                toggleBold: { [weak controller] in controller?.toggleMarkdownWrapper("**") },
                toggleItalic: { [weak controller] in controller?.toggleMarkdownWrapper("*") },
                indent: { [weak controller] in controller?.indentLines() },
                outdent: { [weak controller] in controller?.outdentLines() },
                toggleCheckbox: { [weak controller] in controller?.toggleCheckboxOnCurrentLine() },
                insertLink: { [weak controller] in controller?.insertLink() },
                toggleHeading: { [weak controller] level in controller?.toggleHeading(level: level) },
                toggleStrikethrough: { [weak controller] in controller?.toggleMarkdownWrapper("~~") },
                toggleInlineCode: { [weak controller] in controller?.toggleMarkdownWrapper("`") },
                insertCodeBlock: { [weak controller] in controller?.insertCodeBlock() },
                toggleBlockquote: { [weak controller] in controller?.toggleBlockquote() },
                toggleBlockquoteLines: { [weak controller] in controller?.toggleBlockquoteLines() },
                toggleUnorderedList: { [weak controller] in controller?.toggleUnorderedList() },
                toggleOrderedList: { [weak controller] in controller?.toggleOrderedList() },
                goToSourceLocation: { [weak controller] location in controller?.goToSourceLocation(location) },
                insertTableRowAbove: { [weak controller] in controller?.insertTableRowAbove() },
                insertTableRowBelow: { [weak controller] in controller?.insertTableRowBelow() },
                deleteTableRow: { [weak controller] in controller?.deleteTableRow() },
                insertTableColumnBefore: { [weak controller] in controller?.insertTableColumnBefore() },
                insertTableColumnAfter: { [weak controller] in controller?.insertTableColumnAfter() },
                deleteTableColumn: { [weak controller] in controller?.deleteTableColumn() }
            )
        isTypingStyleActive = { [weak controller] marker in controller?.inlineTyping.contains(marker) == true }
        toggleChecklist = { [weak controller] in controller?.toggleChecklist() }
        activeFormats = { [weak controller] in controller?.activeFormats ?? ActiveFormats() }
        focusEditor = { [weak controller] in
            guard let controller else { return }
            controller.view.window?.makeFirstResponder(controller.activeEditorResponder)
        }
        returnFromFootnote = { [weak controller] in controller?.returnFromFootnote() }
        followFootnote = { [weak controller] in controller?.followFootnote() }
        showFind = { [weak controller] in controller?.setShowFind(true, replace: false) }
        showFindAndReplace = { [weak controller] in controller?.setShowFind(true, replace: true) }
        findNext = { [weak controller] in controller?.findNext() }
        findPrevious = { [weak controller] in controller?.findPrevious() }
        useSelectionForFind = { [weak controller] in controller?.useSelectionForFind() }
    }
}
#endif
