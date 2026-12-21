import Foundation
import Torrey

/// Locates decorations in TextKit's laid-out range, including overdraw.
/// Pass nil before the first layout to allow the whole document. Inputs
/// must be in renderer order. Returned slices retain the document indices.
public struct DecorationViewport {
    public let range: NSRange?

    public init(_ range: NSRange?) {
        self.range = range
    }

    /// Sorted, disjoint spans can be searched by either endpoint.
    private func slice<T>(_ items: ArraySlice<T>, span: (T) -> NSRange) -> ArraySlice<T> {
        guard let range else { return items }
        let first = boundary(in: items) { NSMaxRange(span($0)) <= range.location }
        let last = boundary(in: items[first...]) { span($0).location < NSMaxRange(range) }
        return items[first..<last]
    }

    private func boundary<T>(in items: ArraySlice<T>, before: (T) -> Bool) -> Int {
        var low = items.startIndex
        var high = items.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if before(items[mid]) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    public func panels(_ panels: [CodeBlockPanel]) -> ArraySlice<CodeBlockPanel> {
        // A final empty line can lie exactly at the viewport's end, at EOF.
        guard let range else { return panels[...] }
        let first = boundary(in: panels[...]) {
            $0.endsWithEmptyLine ? NSMaxRange($0.range) < range.location : NSMaxRange($0.range) <= range.location
        }
        let last = boundary(in: panels[first...]) { $0.range.location <= NSMaxRange(range) }
        return panels[first..<last]
    }

    public func copyBlocks(_ blocks: [CodeCopyBlock]) -> ArraySlice<CodeCopyBlock> {
        slice(blocks[...]) { $0.range }
    }

    public func tables(_ layouts: [MarkdownRenderer.TableLayout]) -> ArraySlice<MarkdownRenderer.TableLayout> {
        slice(layouts[...]) { $0.fullRange }
    }

    /// Quote bars are ordered by depth, then by location within each depth.
    /// Searching them as a single list loses nested bars at the viewport edge.
    public func bars(_ bars: [MarkdownRenderer.BlockquoteBar]) -> [MarkdownRenderer.BlockquoteBar] {
        guard range != nil else { return bars }
        var result: [MarkdownRenderer.BlockquoteBar] = []
        var remaining = bars[...]
        while let first = remaining.first {
            let end = boundary(in: remaining) { $0.nestingLevel == first.nestingLevel }
            result.append(contentsOf: slice(remaining[..<end]) { $0.range })
            remaining = remaining[end...]
        }
        return result
    }
}
