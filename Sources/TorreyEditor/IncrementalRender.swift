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
        guard presentation.isAuthoritative, renderer.linkResolver == nil,
              presentation.displayLength == (previousDisplay as NSString).length,
              let change = MarkdownEditing.codeUnitDifference(from: presentation.source as NSString, to: source as NSString)
        else { return nil }
        var next = presentation
        guard let splice = try? next.edit(change.range, replacement: change.replacement, newSource: source,
                                          rawBlock: editingBlockRange, renderer: renderer),
              splice.storageEdits.count == 1, let edit = splice.storageEdits.first else { return nil }

        var range = edit.range
        if let native = MarkdownEditing.codeUnitDifference(from: previousDisplay as NSString, to: currentDisplay as NSString) {
            guard native.range.location >= range.location, NSMaxRange(native.range) <= NSMaxRange(range) else { return nil }
            range.length += native.replacement.utf16.count - native.range.length
        }
        guard NSMaxRange(range) <= (currentDisplay as NSString).length else { return nil }
        presentation = next
        return (range, edit.replacement, splice.editsCodeBlock)
    }
}
