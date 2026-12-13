#if os(macOS)
import AppKit
import CoreText

/// Row geometry for Lists mode that `DebugSettings` tunes. `standard` is the
/// look Lists had before these settings existed.
public struct MacListsRowStyle: Equatable, Sendable {
    /// Lines a non-heading row may wrap to before truncating; headings keep one.
    public var bodyLineLimit = 1
    /// Vertical gap between rows.
    public var rowSpacing: CGFloat = 0
    /// Space above and below a row's text; nil keeps the font-derived padding.
    public var verticalPadding: CGFloat?
    /// Leading and trailing inset of the row's controls and text.
    public var horizontalPadding: CGFloat = 0

    public init(bodyLineLimit: Int = 1, rowSpacing: CGFloat = 0, verticalPadding: CGFloat? = nil,
                horizontalPadding: CGFloat = 0) {
        self.bodyLineLimit = bodyLineLimit
        self.rowSpacing = rowSpacing
        self.verticalPadding = verticalPadding
        self.horizontalPadding = horizontalPadding
    }

    public static let standard = MacListsRowStyle()

    /// The style `DebugSettings` currently selects.
    public static var debugPanel: MacListsRowStyle {
        let settings = DebugSettings.shared
        return MacListsRowStyle(bodyLineLimit: settings.listsBodyLineLimit,
                                rowSpacing: CGFloat(settings.listsRowSpacing),
                                verticalPadding: settings.listsVerticalPadding.map { CGFloat($0) },
                                horizontalPadding: CGFloat(settings.listsHorizontalPadding))
    }
}

/// Counts the lines a Lists row body wraps to, using the same TextKit 2 line
/// breaking as the row's text view. Results are cached per row content, so
/// unchanged rows cost a lookup on every refresh.
@MainActor
final class MacListsRowMeasurer {
    private struct Key: Hashable {
        let text: NSAttributedString
        static func == (lhs: Key, rhs: Key) -> Bool { lhs.text.isEqual(to: rhs.text) }
        func hash(into hasher: inout Hasher) { hasher.combine((text.string as NSString).hash) }
    }

    private struct Entry {
        /// One-line width; text at least this narrow never wraps.
        let naturalWidth: CGFloat
        var width: CGFloat = -1
        var lines = 1
    }

    private let content = NSTextContentStorage()
    private let layout = NSTextLayoutManager()
    private let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
    private var cache: [Key: Entry] = [:]

    init() {
        container.lineFragmentPadding = 0
        layout.textContainer = container
        content.addTextLayoutManager(layout)
    }

    /// Unlimited line count for `text` wrapped by word at `width`. The cache
    /// keeps `text`, so callers must not mutate it afterwards.
    func lineCount(of text: NSAttributedString, width: CGFloat) -> Int {
        let key = Key(text: text)
        var entry = cache[key] ?? Entry(naturalWidth: CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)))
        // A sub-point margin keeps CoreText and TextKit rounding from disagreeing.
        if entry.naturalWidth <= width - 0.5 {
            entry.width = width
            entry.lines = 1
        } else if entry.width != width {
            entry.width = width
            entry.lines = wrappedLineCount(of: text, width: width)
        }
        cache[key] = entry
        return entry.lines
    }

    /// Drops every cached result once the cache outgrows `limit` entries.
    func trimCache(to limit: Int) {
        if cache.count > limit { cache.removeAll(keepingCapacity: true) }
    }

    private func wrappedLineCount(of text: NSAttributedString, width: CGFloat) -> Int {
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        content.performEditingTransaction { content.textStorage?.setAttributedString(text) }
        layout.ensureLayout(for: layout.documentRange)
        var lines = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
            lines += fragment.textLineFragments.count
            return true
        }
        return max(1, lines)
    }
}
#endif
