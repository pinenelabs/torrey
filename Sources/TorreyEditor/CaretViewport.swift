import CoreGraphics

/// Compute the smallest change to an anchor correction that still keeps the
/// insertion line visible. Both rectangles use the scroll view's coordinates.
enum CaretViewport {
    static func scrollDelta(for line: CGRect, in visible: CGRect, preserving anchorDelta: CGFloat = 0) -> CGFloat {
        let lower = line.maxY - visible.maxY
        let upper = line.minY - visible.minY
        // If the viewport cannot fit the whole line, favor its bottom while typing.
        if lower > upper { return lower > 0 ? lower : upper }
        return min(upper, max(lower, anchorDelta))
    }
}
