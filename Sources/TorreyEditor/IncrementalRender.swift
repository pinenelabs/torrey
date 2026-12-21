import Foundation
import Torrey

/// The map and decorations for an editor showing the default image markers.
/// Build from a full render. Rebuild when styling, appearance or presentation
/// changes, and whenever an edit can't be confined to a single window.
public struct IncrementalRender {
    private var presentation: RenderPresentation

    public var positionMap: PositionMap { presentation.map }
    public var headingSourceStarts: [Int: Int] { presentation.headingSourceStarts }
    public var taskItems: [MarkdownRenderer.TaskItem] { presentation.taskItems }
    public var tableLayouts: [MarkdownRenderer.TableLayout] { presentation.tableLayouts }
    public var blockquoteBars: [MarkdownRenderer.BlockquoteBar] { presentation.blockquoteBars }
    public var codeBlockRanges: [NSRange] { presentation.codeBlockRanges }
    public var codeBlockPanels: [CodeBlockPanel] { presentation.codeBlockPanels }

    /// Use the source, editing range and renderer that produced `result`.
    public init(source: String, result: MarkdownRenderer.RenderResult, editingBlockRange: NSRange?, renderer: MarkdownRenderer) {
        presentation = RenderPresentation(source: source, result: result, rawBlock: editingBlockRange,
                                          blockImages: false, renderer: renderer)
        presentation.allowsLineStructureChanges = true
    }

    /// Returns a replacement in the editor's *current* storage, which may
    /// already contain committed native input. The entire difference from
    /// the previous display must fit in the window we are about to refresh.
    /// A nil result leaves this value unchanged and calls for a full render.
    public mutating func edit(to source: String, editingBlockRange: NSRange?, renderer: MarkdownRenderer,
                              previousDisplay: String, currentDisplay: String)
        -> (range: NSRange, text: NSAttributedString, editsCodeBlock: Bool)? {
        edit(to: source, editingBlockRange: editingBlockRange, renderer: renderer,
             previousDisplay: previousDisplay, currentDisplay: currentDisplay, nativeEdit: nil)
    }

    /// Update after native input with the original UTF-16 display and source
    /// ranges and the replacement text. Each hint must reproduce the corresponding
    /// string exactly. Missing or stale hints fall back to the computed difference.
    /// A nil result leaves this value unchanged and calls for a full render.
    public mutating func edit(to source: String, editingBlockRange: NSRange?, renderer: MarkdownRenderer,
                              previousDisplay: String, currentDisplay: String,
                              nativeEdit: (display: NSRange, source: NSRange, replacement: String)?)
        -> (range: NSRange, text: NSAttributedString, editsCodeBlock: Bool)? {
        guard presentation.isAuthoritative, renderer.linkResolver == nil,
              presentation.displayLength == (previousDisplay as NSString).length,
              let delta = MarkdownEditing.codeUnitDifference(from: presentation.source as NSString, to: source as NSString)
        else { return nil }
        let proposed = nativeEdit.map { MarkdownEditing.Change(range: $0.source, replacement: $0.replacement) }
        let change = MarkdownEditing.verified(proposed, for: delta, from: presentation.source, to: source) ?? delta
        let difference = MarkdownEditing.codeUnitDifference(from: previousDisplay as NSString, to: currentDisplay as NSString)
        let input = nativeEdit.map { MarkdownEditing.Change(range: $0.display, replacement: $0.replacement) }
        let native = difference.map { MarkdownEditing.verified(input, for: $0, from: previousDisplay, to: currentDisplay) ?? $0 }
        return splice(change, to: source, editingBlockRange: editingBlockRange, renderer: renderer,
                      displayChange: native, displayLength: currentDisplay.utf16.count)
    }

    /// Apply a verified native edit directly to the presentation it came
    /// from. The edit owns the resulting source and display, so neither
    /// difference needs to be discovered again.
    public mutating func edit(_ edit: NativeTextEdit.Mapped, editingBlockRange: NSRange?, renderer: MarkdownRenderer)
        -> (range: NSRange, text: NSAttributedString, editsCodeBlock: Bool)? {
        guard presentation.isAuthoritative, renderer.linkResolver == nil,
              presentation.displayLength == edit.input.previousLength,
              MarkdownEditing.sameText(presentation.source, edit.previous) else { return nil }
        return splice(edit.change, to: edit.source, editingBlockRange: editingBlockRange, renderer: renderer,
                      displayChange: edit.input.change, displayLength: edit.input.display.utf16.count)
    }

    private mutating func splice(_ change: MarkdownEditing.Change, to source: String, editingBlockRange: NSRange?,
                                 renderer: MarkdownRenderer, displayChange: MarkdownEditing.Change?, displayLength: Int)
        -> (range: NSRange, text: NSAttributedString, editsCodeBlock: Bool)? {
        var next = presentation
        guard let splice = try? next.edit(change.range, replacement: change.replacement, newSource: source,
                                          rawBlock: editingBlockRange, renderer: renderer),
              splice.storageEdits.count == 1, let edit = splice.storageEdits.first else { return nil }

        var range = edit.range
        if let native = displayChange {
            guard native.range.location >= range.location, NSMaxRange(native.range) <= NSMaxRange(range) else { return nil }
            range.length += native.replacement.utf16.count - native.range.length
        }
        guard NSMaxRange(range) <= displayLength else { return nil }
        presentation = next
        return (range, edit.replacement, splice.editsCodeBlock)
    }
}
