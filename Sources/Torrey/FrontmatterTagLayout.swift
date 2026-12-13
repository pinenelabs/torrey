#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Text-container rectangles for the backgrounds of rendered frontmatter tags.
@MainActor
public enum FrontmatterTagLayout {
    nonisolated static func horizontalPadding(for fontSize: CGFloat) -> CGFloat {
        min(12, max(5, fontSize * 0.5))
    }

    /// Returns a capsule for each visible text segment. Wrapped tags paint on
    /// each occupied line, keeping the surrounding document clear.
    public static func frames(for tags: [NSRange], in layout: NSTextLayoutManager,
                              visibleRange: NSRange?, ensureLayout: Bool, fontSize: CGFloat) -> [CGRect] {
        segments(for: tags, in: layout, visibleRange: visibleRange, ensureLayout: ensureLayout,
                 fontSize: fontSize).map(\.frame)
    }

    /// Returns the insertion offset inside the tapped capsule, including its padding.
    public static func insertionOffset(at point: CGPoint, proposed: Int, tags: [NSRange],
                                       in layout: NSTextLayoutManager, fontSize: CGFloat) -> Int? {
        guard !tags.isEmpty else { return nil }
        let segments = segments(for: tags, in: layout, visibleRange: nil, ensureLayout: false, fontSize: fontSize)
        guard let label = segments.first(where: { $0.frame.contains(point) })?.tag else { return nil }
        return min(max(proposed, label.location), NSMaxRange(label))
    }

    /// A tap in the free space after the final visual row opens a small native
    /// input beside the last capsule. Inline comments keep their editing area.
    public static func trailingInputFrame(at point: CGPoint, tags: [NSRange], in layout: NSTextLayoutManager,
                                          text: NSString, fontSize: CGFloat) -> CGRect? {
        guard case .newTag(let frame) = hit(at: point, tags: tags, in: layout, text: text, fontSize: fontSize) else { return nil }
        return frame
    }

    /// The visible label or trailing input area under a single click or tap.
    public enum Hit {
        case label(NSRange)
        case newTag(CGRect)
    }

    /// Hit-tests wrapped labels, capsule padding, and the trailing space in text-container coordinates.
    public static func hit(at point: CGPoint, tags: [NSRange], in layout: NSTextLayoutManager,
                           text: NSString, fontSize: CGFloat) -> Hit? {
        guard let last = tags.last, NSMaxRange(last) <= text.length,
              let container = layout.textContainer, let content = layout.textContentManager else { return nil }
        let chips = segments(for: tags, in: layout, visibleRange: nil, ensureLayout: false, fontSize: fontSize)
        if let chip = chips.first(where: { $0.frame.contains(point) }) {
            return chip.tag.length > 0 ? .label(chip.tag) : nil
        }
        guard let final = chips.filter({ $0.tag == last }).max(by: { $0.frame.maxY < $1.frame.maxY })?.frame,
              point.y >= final.minY, point.y < final.maxY else { return nil }
        let right = chips.lazy.map(\.frame).filter { $0.minY <= final.midY && final.midY < $0.maxY }.map(\.maxX).max() ?? final.maxX
        var end = container.size.width - container.lineFragmentPadding
        let tail = NSMaxRange(last)
        let line = text.lineRange(for: last)
        let comment = text.range(of: "#", options: .literal, range: NSRange(location: tail, length: NSMaxRange(line) - tail))
        if comment.location != NSNotFound,
           let start = content.location(content.documentRange.location, offsetBy: comment.location),
           let finish = content.location(start, offsetBy: 1), let range = NSTextRange(location: start, end: finish) {
            layout.enumerateTextSegments(in: range, type: .standard, options: [.rangeNotRequired]) { _, rect, _, _ in
                if rect.minY <= final.midY && final.midY < rect.maxY { end = min(end, rect.minX) }
                return true
            }
        }
        guard point.x > right, point.x < end else { return nil }
        let left = right + min(4, (end - right) / 4)
        return .newTag(CGRect(x: left, y: final.minY, width: min(max(26, 2 * fontSize), end - left), height: final.height))
    }

    private static func segments(for tags: [NSRange], in layout: NSTextLayoutManager,
                                 visibleRange: NSRange?, ensureLayout: Bool, fontSize: CGFloat)
        -> [(frame: CGRect, tag: NSRange)] {
        guard let first = tags.first, let last = tags.last,
              let content = layout.textContentManager, let container = layout.textContainer else { return [] }
        if let visibleRange, NSMaxRange(visibleRange) <= first.location || visibleRange.location > NSMaxRange(last) {
            return []
        }
        let padding = horizontalPadding(for: fontSize)
        let minimumGap = padding / 2
        let columnStart = container.lineFragmentPadding
        let columnEnd = container.size.width - container.lineFragmentPadding
        var lines: [CGFloat: [(frame: CGRect, tag: NSRange)]] = [:]
        for tag in tags {
            // The hidden closing bracket, quote or reserved space supplies
            // layout for an empty label while its editable range stays empty.
            let ink = NSRange(location: tag.location, length: max(1, tag.length))
            let range = visibleRange.map { NSIntersectionRange(ink, $0) } ?? ink
            guard range.length > 0,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end) else { continue }
            if ensureLayout { layout.ensureLayout(for: textRange) }
            layout.enumerateTextSegments(in: textRange, type: .standard, options: [.rangeNotRequired]) { _, glyphs, _, _ in
                if !glyphs.isEmpty { lines[glyphs.minY, default: []].append((glyphs, tag)) }
                return true
            }
        }
        var frames: [(frame: CGRect, tag: NSRange)] = []
        for y in lines.keys.sorted() {
            // Visual order can differ from source order in bidirectional text.
            // Share the available room while leaving a clear gap between pills.
            let row = lines[y, default: []].sorted { $0.frame.minX < $1.frame.minX }
            for (i, segment) in row.enumerated() {
                let glyphs = segment.frame
                let before = i > 0 ? max(0, glyphs.minX - row[i - 1].frame.maxX - minimumGap) / 2 : padding
                let after = i + 1 < row.count ? max(0, row[i + 1].frame.minX - glyphs.maxX - minimumGap) / 2 : padding
                let left = max(columnStart, glyphs.minX - min(padding, before))
                let right = min(columnEnd, glyphs.maxX + min(padding, after))
                if right > left {
                    frames.append((CGRect(x: left, y: y, width: right - left, height: glyphs.height), segment.tag))
                }
            }
        }
        return frames
    }
}
