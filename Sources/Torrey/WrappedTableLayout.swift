//
//  WrappedTableLayout.swift
//  Torrey
//
//  The layout of a Render-mode table too wide for the available width:
//  a grid exactly as wide as that width whose cells wrap their text. The
//  renderer reserves the table's rectangle with one placeholder character;
//  the text view draws the table there with `draw(in:at:hairlineWidth:ruleColor:dirtyRect:)`.
//

import CoreText
import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A table laid out as a grid of wrapping cells (see `MarkdownRenderer.TableLayout.wrapped`).
///
/// Geometry is in table space: the origin is the table's top-left corner,
/// x grows right and y grows **down**. Made with CoreText only, so it may be
/// built off the main thread.
///
/// `@unchecked Sendable`: every stored attributed string is an immutable
/// copy no one else holds, and every `CTLine` is immutable; neither is
/// mutated after `init`, and CoreText objects are safe to read and draw from
/// any thread.
public struct WrappedTableLayout: @unchecked Sendable {
    /// One cell of the table.
    public struct Cell: @unchecked Sendable {
        /// The cell's row: 0 is the header, 1 the first data row.
        public let row: Int
        /// The cell's column, from 0.
        public let column: Int
        /// The cell's box, padding included, in table space: adjacent cells share edges.
        public let frame: CGRect
        /// The cell's text as Render shows it: inline styling applied, the
        /// header semibold, `\|` shown as `|`. Empty for an empty or missing cell.
        public let text: NSAttributedString
        /// The cell's trimmed content in the source; empty at the closing
        /// pipe for an empty cell, and `NSNotFound` for a cell a ragged row lacks.
        public let sourceRange: NSRange
        let lines: [Line]
    }

    /// One laid-out line of a cell's text.
    struct Line {
        let line: CTLine
        /// The line's baseline origin in table space (y down).
        let origin: CGPoint
        let ascent: CGFloat
        let descent: CGFloat
        /// The characters of the cell's text the line shows (trailing white space included).
        let range: NSRange
    }

    /// Each column's width, padding included, left to right; they sum to `size.width`.
    public let columnWidths: [CGFloat]
    /// Each row's height, padding included, header first; they sum to `size.height`.
    public let rowHeights: [CGFloat]
    /// Each column's alignment, from the delimiter row's colons.
    public let columnAlignments: [MarkdownRenderer.TableLayout.ColumnAlignment]
    /// Every cell, row by row; every row has `columnWidths.count` cells.
    public private(set) var cells: [Cell]

    /// Reuse the measured lines and cell text when a preceding edit moves
    /// this table. Missing cells in ragged rows have no source coordinate.
    func shiftingSource(by delta: Int) -> Self {
        guard delta != 0 else { return self }
        var moved = self
        moved.cells = cells.map { cell in
            guard cell.sourceRange.location != NSNotFound else { return cell }
            var range = cell.sourceRange
            range.location += delta
            return Cell(row: cell.row, column: cell.column, frame: cell.frame, text: cell.text,
                        sourceRange: range, lines: cell.lines)
        }
        return moved
    }
    /// The table's full content size. Its width is `availableWidth` when
    /// whole words fit that width; otherwise it is the columns' min-content
    /// widths, wider than `visibleWidth`, and the table scrolls horizontally.
    public let size: CGSize
    /// The width the table is shown at: `size.width`, or `availableWidth`
    /// when the content is wider (`isScrollable`). The placeholder line
    /// reserves `visibleWidth` × `size.height`.
    public var visibleWidth: CGFloat { min(size.width, availableWidth) }
    /// Whether the content is wider than `visibleWidth`: its columns stay at
    /// their min-content widths (no word breaks inside) and the viewer
    /// scrolls it horizontally, from offset 0 to `maximumHorizontalOffset`.
    public var isScrollable: Bool { size.width > availableWidth + 0.5 }
    /// The largest horizontal scroll offset: `size.width − visibleWidth`, 0 when not scrollable.
    public var maximumHorizontalOffset: CGFloat { isScrollable ? size.width - visibleWidth : 0 }
    /// The available width the table was laid out for (tab-location space).
    public let availableWidth: CGFloat
    /// Horizontal padding on each side of a cell's text.
    public let cellPadding: CGFloat
    /// Vertical padding above and below a cell's text.
    public let rowPadding: CGFloat
    /// The outer border's corner radius.
    public let cornerRadius: CGFloat = 6
    /// The header band's fill, resolved for the render's appearance; nil
    /// when the theme has no band.
    #if canImport(UIKit)
    public let headerTint: UIColor?
    #else
    public let headerTint: NSColor?
    #endif

    /// The x of each interior column rule, left to right, in table space.
    public var columnRuleOffsets: [CGFloat] {
        var x: CGFloat = 0
        return columnWidths.dropLast().map { x += $0; return x }
    }

    /// The y of each rule between two rows, top to bottom, in table space.
    public var rowRuleOffsets: [CGFloat] {
        var y: CGFloat = 0
        return rowHeights.dropLast().map { y += $0; return y }
    }

    /// The cell whose frame contains `point` (table space), if any.
    public func cell(at point: CGPoint) -> Cell? {
        cells.first { $0.frame.contains(point) }
    }

    /// The table's text for accessibility: its size, then each row's cells in order.
    public var accessibilityDescription: String {
        let columns = columnWidths.count
        var parts = ["Table, \(rowHeights.count) rows, \(columns) columns"]
        for row in 0..<rowHeights.count {
            let texts = cells.filter { $0.row == row }.map { $0.text.string.isEmpty ? "empty" : $0.text.string }
            parts.append((row == 0 ? "Header: " : "Row \(row): ") + texts.joined(separator: ", "))
        }
        return parts.joined(separator: ". ")
    }

    // MARK: - Layout

    /// Fraction of the available width beyond which a column's widest
    /// unbreakable word no longer raises its minimum width (one long URL
    /// must not starve the other columns).
    static let minimumContentCapRatio: CGFloat = 0.3
    /// The cap never falls below this many base font sizes (about 13
    /// monospaced characters), so on a narrow view an ordinary word is never
    /// treated as an over-long token and broken; URLs still are.
    static let minimumContentCapFloor: CGFloat = 8

    /// The widest a token may make its column's min-content width.
    static func minimumContentCap(availableWidth: CGFloat, cellPadding: CGFloat, baseFontSize: CGFloat) -> CGFloat {
        max(minimumContentCapFloor * baseFontSize, availableWidth * minimumContentCapRatio - 2 * cellPadding)
    }

    /// Lays out `rows` (header first; each row's cells' styled text and
    /// source ranges) for `availableWidth`.
    ///
    /// Column sizing is a simplified HTML automatic table layout. Each
    /// column's min-content width is its widest white-space-delimited token
    /// in any row, measured in that cell's own fonts, capped at
    /// `minimumContentCapRatio` of the available width (one long URL must not
    /// starve the rest) but never below `minimumContentCapFloor` font sizes. When the minimums fit, every column gets its
    /// minimum and the space left is shared in proportion to each column's
    /// max-content width less its minimum: the table fills the width. When
    /// they do not, every column stays at its minimum and the table is wider
    /// than the view (`isScrollable`). Either way lines break only between
    /// tokens; only a token wider than the cap breaks inside, preferably
    /// after `/`, `-`, `.`, `_`, `?`, `&`, `=` or `#`, else between characters.
    init(rows: [[(text: NSAttributedString, sourceRange: NSRange)]], columnCount: Int,
         alignments: [MarkdownRenderer.TableLayout.ColumnAlignment], availableWidth: CGFloat,
         baseFontSize: CGFloat, lineSpacing: CGFloat, bodyFont: CTFont, headerTint: PlatformColor?) {
        let padding = MarkdownRenderer.wrappedTableCellPaddingRatio * baseFontSize
        let rowPadding = MarkdownRenderer.tableRowPaddingRatio * baseFontSize
        self.availableWidth = availableWidth
        self.cellPadding = padding
        self.rowPadding = rowPadding
        self.headerTint = headerTint
        self.columnAlignments = (0..<columnCount).map { $0 < alignments.count ? alignments[$0] : .left }

        let grid: [[(text: NSAttributedString, sourceRange: NSRange)]] = rows.map { row in
            (0..<columnCount).map { $0 < row.count ? row[$0] : (NSAttributedString(), NSRange(location: NSNotFound, length: 0)) }
        }

        // Content widths (padding excluded).
        let contentAvailable = max(0, availableWidth - CGFloat(columnCount) * 2 * padding)
        let cap = Self.minimumContentCap(availableWidth: availableWidth, cellPadding: padding, baseFontSize: baseFontSize)
        var minimums = [CGFloat](repeating: 0, count: columnCount)
        var maximums = [CGFloat](repeating: 0, count: columnCount)
        for row in grid {
            for (column, cell) in row.enumerated() {
                maximums[column] = max(maximums[column], Self.lineWidth(of: cell.text))
                minimums[column] = max(minimums[column], min(cap, Self.widestWord(in: cell.text)))
            }
        }
        for column in 0..<columnCount { maximums[column] = max(maximums[column], minimums[column]) }
        let content = Self.distribute(available: contentAvailable, minimums: minimums, maximums: maximums)
        columnWidths = content.map { $0 + 2 * padding }

        let bodyLineHeight = CTFontGetAscent(bodyFont) + CTFontGetDescent(bodyFont) + CTFontGetLeading(bodyFont)
        var laidOut: [[(lines: [Line], height: CGFloat)]] = []
        var heights: [CGFloat] = []
        for row in grid {
            var rowCells: [(lines: [Line], height: CGFloat)] = []
            for (column, cell) in row.enumerated() {
                rowCells.append(Self.lines(of: cell.text, width: content[column], alignment: columnAlignments[column],
                                           lineSpacing: lineSpacing, minimumLineHeight: bodyLineHeight))
            }
            heights.append((rowCells.map(\.height).max() ?? bodyLineHeight) + 2 * rowPadding)
            laidOut.append(rowCells)
        }
        rowHeights = heights

        var cells: [Cell] = []
        var y: CGFloat = 0
        for (rowIndex, row) in grid.enumerated() {
            var x: CGFloat = 0
            for (column, cell) in row.enumerated() {
                let frame = CGRect(x: x, y: y, width: columnWidths[column], height: heights[rowIndex])
                let textOrigin = CGPoint(x: x + padding, y: y + rowPadding)
                let lines = laidOut[rowIndex][column].lines.map {
                    Line(line: $0.line, origin: CGPoint(x: $0.origin.x + textOrigin.x, y: $0.origin.y + textOrigin.y),
                         ascent: $0.ascent, descent: $0.descent, range: $0.range)
                }
                cells.append(Cell(row: rowIndex, column: column, frame: frame, text: cell.text,
                                  sourceRange: cell.sourceRange, lines: lines))
                x += columnWidths[column]
            }
            y += heights[rowIndex]
        }
        self.cells = cells
        size = CGSize(width: columnWidths.reduce(0, +), height: heights.reduce(0, +))
    }

    /// Content widths for columns with `minimums` and `maximums` sharing
    /// `available`: never below the minimums (when they overflow, the minimums).
    static func distribute(available: CGFloat, minimums: [CGFloat], maximums: [CGFloat]) -> [CGFloat] {
        let minimumTotal = minimums.reduce(0, +)
        let maximumTotal = maximums.reduce(0, +)
        let count = CGFloat(max(1, minimums.count))
        if maximumTotal <= available {
            // Every cell fits on one line: share the rest by max-content width.
            let extra = available - maximumTotal
            return maximums.map { $0 + (maximumTotal > 0 ? extra * $0 / maximumTotal : extra / count) }
        }
        if minimumTotal <= available {
            let flexible = maximumTotal - minimumTotal
            let extra = available - minimumTotal
            return zip(minimums, maximums).map { minimum, maximum in
                minimum + (flexible > 0 ? extra * (maximum - minimum) / flexible : extra / count)
            }
        }
        // Whole words do not fit: keep every minimum; the table scrolls.
        return minimums.map { max(1, $0) }
    }

    /// `text` on one line, rounded up to a whole point.
    static func lineWidth(of text: NSAttributedString) -> CGFloat {
        guard text.length > 0 else { return 0 }
        let line = CTLineCreateWithAttributedString(text as CFAttributedString)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line)))
    }

    /// The widest unbreakable unit of `text` (see `unbreakableUnits(in:)`), in its own fonts.
    static func widestWord(in text: NSAttributedString) -> CGFloat {
        unbreakableUnits(in: text.string as NSString).reduce(0) { widest, unit in
            max(widest, lineWidth(of: text.attributedSubstring(from: unit)))
        }
    }

    /// Whether a line may break after `unit` (white space other than no-break spaces).
    static func isBreakingSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x3000 || (0x2000...0x200A).contains(unit) && unit != 0x2007
    }

    /// Whether `unit` belongs to a script whose lines break without spaces:
    /// CJK ideographs (surrogates included), kana, CJK punctuation and
    /// fullwidth forms, Thai, Lao, Khmer and Myanmar. (Hangul uses spaces.)
    static func breaksWithoutSpaces(_ unit: unichar) -> Bool {
        switch unit {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF,       // Thai, Lao, Myanmar, Khmer
             0x2E80...0x2FDF, 0x3001...0x303F, 0x3040...0x30FF,       // CJK radicals, punctuation, kana
             0x31C0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,       // strokes, kana ext., ideographs
             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF,       // compatibility, forms, fullwidth
             0xD840...0xD87F:                                          // high surrogates of ideograph planes
            return true
        default:
            return false
        }
    }

    /// The units a line never breaks inside: runs between breaking white
    /// space, each further split at the system's line-break opportunities
    /// (`kCFStringTokenizerUnitLineBreak`) only where a character on either
    /// side breaks without spaces (`breaksWithoutSpaces`). Latin words,
    /// URLs and code stay whole; CJK text breaks between characters, Thai
    /// between words.
    static func unbreakableUnits(in text: NSString) -> [NSRange] {
        let length = text.length
        var runs: [NSRange] = []
        var runStart: Int?
        var needsTokenizer = false
        for index in 0...length {
            if index == length || isBreakingSpace(text.character(at: index)) {
                if let start = runStart { runs.append(NSRange(location: start, length: index - start)) }
                runStart = nil
            } else {
                if runStart == nil { runStart = index }
                if !needsTokenizer, breaksWithoutSpaces(text.character(at: index)) { needsTokenizer = true }
            }
        }
        guard needsTokenizer else { return runs }
        var units: [NSRange] = []
        for run in runs {
            guard (run.location..<NSMaxRange(run)).contains(where: { breaksWithoutSpaces(text.character(at: $0)) }) else {
                units.append(run)
                continue
            }
            let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: run.location, length: run.length),
                                                    kCFStringTokenizerUnitLineBreak, nil)
            var boundaries: [Int] = []
            while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
                let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if token.location > run.location { boundaries.append(token.location) }
            }
            var start = run.location
            for boundary in boundaries where boundary > start && boundary < NSMaxRange(run) {
                guard breaksWithoutSpaces(text.character(at: boundary - 1)) || breaksWithoutSpaces(text.character(at: boundary)) else { continue }
                units.append(NSRange(location: start, length: boundary - start))
                start = boundary
            }
            units.append(NSRange(location: start, length: NSMaxRange(run) - start))
        }
        return units
    }

    /// Characters after which an over-long unit prefers to break.
    private static let naturalBreakUnits: Set<unichar> = Set("/-._?&=#".utf16)

    /// The ranges of `text`'s lines at `width`: breaks only between
    /// unbreakable units (after the white space that follows one, or between
    /// adjacent CJK units), except inside a unit wider than `width` on a
    /// line of its own, which breaks at the last natural break point that
    /// fits, else after the last composed character that fits.
    ///
    /// Near-linear: each line measures only text that can fit on it
    /// (`CTTypesetterSuggestClusterBreak` bounds it first).
    static func lineRanges(of text: NSString, typesetter: CTTypesetter, width: CGFloat) -> [NSRange] {
        let length = text.length
        guard length > 0 else { return [] }
        let units = unbreakableUnits(in: text)
        func fits(_ start: Int, _ end: Int) -> Bool {
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            return lineWidth <= width + 0.01
        }
        var ranges: [NSRange] = []
        var lineStart = 0
        var next = 0  // the first unit ending after lineStart
        while lineStart < length {
            while next < units.count, NSMaxRange(units[next]) <= lineStart { next += 1 }
            guard next < units.count else {
                ranges.append(NSRange(location: lineStart, length: length - lineStart))
                break
            }
            // The most characters that fit from lineStart (trailing spaces may
            // overhang): no unit ending past this, plus one for rounding, fits.
            let firstCluster = NSMaxRange(text.rangeOfComposedCharacterSequence(at: lineStart))
            let limit = max(firstCluster, lineStart + CTTypesetterSuggestClusterBreak(typesetter, lineStart, Double(max(1, width))))
            var unit = next
            while unit < units.count, NSMaxRange(units[unit]) <= limit + 1, fits(lineStart, NSMaxRange(units[unit])) {
                unit += 1
            }
            if unit == units.count {
                ranges.append(NSRange(location: lineStart, length: length - lineStart))
                break
            }
            if unit > next {
                // Break before the unit that does not fit.
                ranges.append(NSRange(location: lineStart, length: units[unit].location - lineStart))
                lineStart = units[unit].location
                continue
            }
            // A unit wider than the line: break inside it, within what fits.
            let reach = min(limit, NSMaxRange(units[unit]))
            var end = reach
            var index = reach
            while index > lineStart + 1 {
                if naturalBreakUnits.contains(text.character(at: index - 1)) { end = index; break }
                index -= 1
            }
            // Never split a composed character sequence.
            if end < length { end = max(firstCluster, text.rangeOfComposedCharacterSequence(at: end).location) }
            ranges.append(NSRange(location: lineStart, length: end - lineStart))
            lineStart = end
        }
        return ranges
    }

    /// The key a viewer keeps a scrollable table's horizontal offset under,
    /// for each of `tableLayouts` (nil where not wrapped): the header row's
    /// text plus the table's occurrence among wrapped tables with that same
    /// header. It survives renders and edits elsewhere — tables inserted or
    /// removed above, text typed around it — and changes only when the
    /// header row's text (or an earlier table with the same header) does.
    public static func scrollKeys(for tableLayouts: [MarkdownRenderer.TableLayout]) -> [String?] {
        var occurrences: [String: Int] = [:]
        return tableLayouts.map { layout in
            guard let wrapped = layout.wrapped else { return nil }
            let header = wrapped.cells.filter { $0.row == 0 }.map(\.text.string).joined(separator: "\u{1F}")
            let occurrence = occurrences[header, default: 0]
            occurrences[header] = occurrence + 1
            return header + "\u{1E}\(occurrence)"
        }
    }

    /// `text` broken into lines `width` wide, origins relative to the text's top-left.
    private static func lines(of text: NSAttributedString, width: CGFloat,
                              alignment: MarkdownRenderer.TableLayout.ColumnAlignment,
                              lineSpacing: CGFloat, minimumLineHeight: CGFloat) -> (lines: [Line], height: CGFloat) {
        guard text.length > 0 else { return ([], minimumLineHeight) }
        let typesetting = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: typesetting.length)
        // Each run takes the context's fill, set from its own color at draw time,
        // so dynamic colors resolve in the drawing appearance.
        typesetting.addAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String),
                                 value: true, range: whole)
        // Underlines and strikethroughs are drawn per run (see `draw`).
        typesetting.removeAttribute(.underlineStyle, range: whole)
        typesetting.removeAttribute(.strikethroughStyle, range: whole)
        let typesetter = CTTypesetterCreateWithAttributedString(typesetting as CFAttributedString)
        var lines: [Line] = []
        var y: CGFloat = 0
        for range in lineRanges(of: text.string as NSString, typesetter: typesetter, width: width) {
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            let height = max(minimumLineHeight, ascent + descent + leading)
            if !lines.isEmpty { y += lineSpacing }
            let x: CGFloat
            switch alignment {
            case .left: x = 0
            case .center: x = max(0, (width - lineWidth) / 2)
            case .right: x = max(0, width - lineWidth)
            }
            // Centre the glyphs in the line's height (it may exceed their own).
            let baseline = y + (height - (ascent + descent)) / 2 + ascent
            lines.append(Line(line: line, origin: CGPoint(x: x, y: baseline), ascent: ascent, descent: descent, range: range))
            y += height
        }
        return (lines, y)
    }

    // MARK: - Drawing

    /// Draws the table — header band, wrapped cell text, hairline rules
    /// between rows and columns, rounded outer border — in the rectangle at
    /// `origin` (its top-left corner) that is `visibleWidth` wide (default:
    /// the layout's `visibleWidth`) and `size.height` tall, with the content
    /// scrolled left by `horizontalOffset` (clamped to 0 through
    /// `size.width − visibleWidth`): content x = `horizontalOffset` appears
    /// at `origin.x`. Everything is clipped to that rectangle, and the
    /// rounded border outlines it.
    ///
    /// To draw the whole content instead (for a content-sized view inside
    /// a scroll view), pass `horizontalOffset: 0` and `visibleWidth: size.width`.
    ///
    /// When `edgeFadeColor` is given (the background behind the table), an
    /// edge with more content beyond it fades into that color, hinting that
    /// the table scrolls.
    ///
    /// The context's user space must be **y-down** (origin top-left), as in
    /// a flipped `NSView`'s drawing (an `NSTextView`) or a `UIView`'s
    /// `draw(_:)`; `origin` and `dirtyRect` are in that space. Text colors
    /// are resolved now, in the calling thread's current appearance
    /// (`NSAppearance.currentDrawing()` / `UITraitCollection.current`), so
    /// call this while drawing the view. `hairlineWidth` is one device pixel
    /// (1 / the backing scale); rules are snapped to device pixels.
    /// `ruleColor` strokes the rules and border (the grid tables use the
    /// separator color). Cells outside `dirtyRect` or the visible rectangle are skipped.
    public func draw(in context: CGContext, at origin: CGPoint, hairlineWidth: CGFloat,
                     ruleColor: CGColor, dirtyRect: CGRect? = nil,
                     horizontalOffset: CGFloat = 0, visibleWidth: CGFloat? = nil, edgeFadeColor: CGColor? = nil) {
        let width = min(max(1, visibleWidth ?? self.visibleWidth), size.width)
        let offset = min(max(0, horizontalOffset), max(0, size.width - width))
        let box = CGRect(x: origin.x, y: origin.y, width: width, height: size.height)
        // Where content x = 0 lies.
        let content = CGPoint(x: origin.x - offset, y: origin.y)
        let scale = hairlineWidth > 0 ? 1 / hairlineWidth : 2
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale + hairlineWidth / 2 }
        let outline = CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        context.saveGState()
        context.addPath(outline)
        context.clip()

        if let headerTint, let headerHeight = rowHeights.first {
            context.setFillColor(Self.resolved(headerTint))
            context.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: headerHeight))
        }

        context.textMatrix = .identity
        for cell in cells {
            let frame = cell.frame.offsetBy(dx: content.x, dy: content.y)
            guard frame.intersects(box) else { continue }
            if let dirtyRect, !frame.intersects(dirtyRect) { continue }
            for line in cell.lines {
                draw(line, in: context, text: cell.text, at: CGPoint(x: content.x + line.origin.x, y: content.y + line.origin.y))
            }
        }

        context.setStrokeColor(ruleColor)
        context.setLineWidth(hairlineWidth)
        for y in rowRuleOffsets {
            let lineY = aligned(origin.y + y)
            context.move(to: CGPoint(x: box.minX, y: lineY))
            context.addLine(to: CGPoint(x: box.maxX, y: lineY))
        }
        for x in columnRuleOffsets where content.x + x > box.minX + 0.5 && content.x + x < box.maxX - 0.5 {
            let lineX = aligned(content.x + x)
            context.move(to: CGPoint(x: lineX, y: box.minY))
            context.addLine(to: CGPoint(x: lineX, y: box.maxY))
        }
        context.strokePath()

        if let edgeFadeColor, size.width > width + 0.5 {
            let fade = min(24, width / 4)
            let clear = edgeFadeColor.copy(alpha: 0) ?? edgeFadeColor
            let colors = [edgeFadeColor, clear] as CFArray
            if let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1]) {
                if offset > 0.5 {
                    context.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: 0), end: CGPoint(x: box.minX + fade, y: 0), options: [])
                }
                if offset < size.width - width - 0.5 {
                    context.drawLinearGradient(gradient, start: CGPoint(x: box.maxX, y: 0), end: CGPoint(x: box.maxX - fade, y: 0), options: [])
                }
            }
        }
        context.restoreGState()

        context.saveGState()
        context.setStrokeColor(ruleColor)
        context.setLineWidth(0.5)
        context.addPath(CGPath(roundedRect: box.insetBy(dx: 0.25, dy: 0.25), cornerWidth: cornerRadius,
                               cornerHeight: cornerRadius, transform: nil))
        context.strokePath()
        context.restoreGState()
    }

    /// Draws `line` with its baseline origin at `baseline` (y-down space):
    /// each run's background, glyphs in its own color, and strikethrough.
    private func draw(_ line: Line, in context: CGContext, text: NSAttributedString, at baseline: CGPoint) {
        guard let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] else { return }
        for run in runs {
            let range = CTRunGetStringRange(run)
            guard range.location >= 0, range.location < text.length else { continue }
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
            let x = baseline.x + CTLineGetOffsetForStringIndex(line.line, range.location, nil)
            if let background = attributes[.backgroundColor] as? PlatformColor {
                context.setFillColor(Self.resolved(background))
                context.fill(CGRect(x: x, y: baseline.y - ascent, width: width, height: ascent + descent))
            }
            let color = Self.resolved(attributes[.foregroundColor] as? PlatformColor ?? Self.labelColor)
            context.setFillColor(color)
            context.saveGState()
            context.translateBy(x: baseline.x, y: baseline.y)
            context.scaleBy(x: 1, y: -1)
            context.textPosition = .zero
            CTRunDraw(run, context, CFRange(location: 0, length: 0))
            context.restoreGState()
            let font = attributes[.font] as? PlatformFont
            let thickness = max(1, (font?.pointSize ?? 12) / 16)
            if let strike = attributes[.strikethroughStyle] as? Int, strike != 0 {
                let y = baseline.y - (font.map { $0.xHeight / 2 } ?? ascent / 3)
                context.setStrokeColor(color)
                context.setLineWidth(thickness)
                context.setLineDash(phase: 0, lengths: [])
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x + width, y: y))
                context.strokePath()
            }
            if let underline = attributes[.underlineStyle] as? Int, underline != 0 {
                let y = baseline.y + max(thickness, descent / 2)
                let dotted = NSUnderlineStyle(rawValue: underline).contains(.patternDot)
                context.setStrokeColor(color)
                context.setLineWidth(thickness)
                context.setLineDash(phase: 0, lengths: dotted ? [thickness, thickness * 2] : [])
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x + width, y: y))
                context.strokePath()
                if dotted { context.setLineDash(phase: 0, lengths: []) }
            }
        }
    }

    private static var labelColor: PlatformColor {
        #if canImport(UIKit)
        .label
        #else
        .labelColor
        #endif
    }

    /// `color` resolved in the current appearance.
    static func resolved(_ color: PlatformColor) -> CGColor {
        #if canImport(UIKit)
        color.resolvedColor(with: UITraitCollection.current).cgColor
        #else
        color.cgColor
        #endif
    }
}
