import Foundation

/// Source-coordinate selection and viewport saved independently of rendered text.
public struct EditorViewState: Codable, Equatable, Hashable, Sendable {
    public init(mode: EditorMode, selectionLocation: Int, selectionLength: Int, scrollOffset: Double, showSyntaxForActiveBlock: Bool, viewportSourceLocation: Int? = nil, viewportLineOffset: Double? = nil) {
        self.mode = mode; self.selectionLocation = selectionLocation; self.selectionLength = selectionLength
        self.scrollOffset = scrollOffset; self.showSyntaxForActiveBlock = showSyntaxForActiveBlock
        self.viewportSourceLocation = viewportSourceLocation; self.viewportLineOffset = viewportLineOffset
    }
    public var mode: EditorMode
    public var selectionLocation: Int
    public var selectionLength: Int
    public var scrollOffset: Double
    public var showSyntaxForActiveBlock: Bool
    public var viewportSourceLocation: Int? = nil
    public var viewportLineOffset: Double? = nil

    public func selection(inUTF16Count count: Int) -> NSRange {
        let location = min(max(0, selectionLocation), count)
        return NSRange(location: location, length: min(max(0, selectionLength), count - location))
    }
}
