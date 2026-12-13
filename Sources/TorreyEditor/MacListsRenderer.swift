#if os(macOS)
import Torrey
import AppKit

/// One display paragraph per source block. Only the display is flattened;
/// the composed position map preserves the original Markdown and line breaks.
public enum MacListsRenderer {
    public static func rowHeight(fontSize: CGFloat) -> CGFloat { max(28, ceil(fontSize * 1.4) + 4) }
    public static func lineHeight(fontSize: CGFloat, fontFamily: FontFamily) -> CGFloat {
        let font = monoFont(ofSize: fontSize, family: fontFamily)
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// The code units `compact` shows as spaces: tab, LF, CR, and the Unicode line and paragraph separators.
    private static let lineBreaks = CharacterSet(charactersIn: "\t\n\r\u{2028}\u{2029}")

    /// The attributes every compact row shares: one paragraph style, and the
    /// font at the row size for text that has none. Fonts converted to the
    /// row size are kept, since rows share a handful of fonts.
    final class RowStyle {
        let fontSize: CGFloat
        let paragraph: NSParagraphStyle
        let fallbackFont: NSFont
        /// The display newline between two rows.
        let separator: NSAttributedString
        /// What a provisional plain row's text shows in: the row font and style, in the label color.
        let plainAttributes: [NSAttributedString.Key: Any]
        private var resizedFonts: [NSFont: NSFont] = [:]

        init(fontSize: CGFloat, fontFamily: FontFamily) {
            self.fontSize = fontSize
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = MacListsRenderer.lineHeight(fontSize: fontSize, fontFamily: fontFamily)
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            paragraph.paragraphSpacing = max(0, MacListsRenderer.rowHeight(fontSize: fontSize) - paragraph.minimumLineHeight)
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.firstLineHeadIndent = 32
            paragraph.headIndent = 32
            paragraph.tailIndent = -32
            paragraph.tabStops = []
            self.paragraph = paragraph
            fallbackFont = NSFontManager.shared.convert(monoFont(ofSize: fontSize, family: fontFamily), toSize: fontSize)
            separator = NSAttributedString(string: "\n", attributes: [.font: fallbackFont, .paragraphStyle: paragraph])
            plainAttributes = [.font: fallbackFont, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor]
        }

        func resized(_ font: NSFont) -> NSFont {
            if let cached = resizedFonts[font] { return cached }
            let converted = NSFontManager.shared.convert(font, toSize: fontSize)
            resizedFonts[font] = converted
            return converted
        }

        /// Converts `fonts` now, so `compact` can run elsewhere without the font manager.
        func prepare(_ fonts: some Sequence<NSFont>) {
            for font in fonts { _ = resized(font) }
        }
    }

    /// Replaces `range` of `text` with `replacement`. A long replacement
    /// deletes, then inserts: replacing many attribute runs with many others
    /// in one call costs time quadratic in the runs (seconds for a 2 MB Lists
    /// display), while deleting and inserting them is linear.
    static func replace(_ range: NSRange, of text: NSMutableAttributedString, with replacement: NSAttributedString) {
        guard range.length + replacement.length > 4096 else {
            text.replaceCharacters(in: range, with: replacement)
            return
        }
        text.deleteCharacters(in: range)
        text.insert(replacement, at: range.location)
    }

    /// The fonts `text` uses, which `compact` converts to the row size.
    static func fonts(in text: NSAttributedString) -> Set<NSFont> {
        var fonts = Set<NSFont>()
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, _, _ in
            if let font = font as? NSFont { fonts.insert(font) }
        }
        return fonts
    }

    /// Appends `range` of `source` to `text` as a plain row shows it: line
    /// breaks and tabs become spaces, as `compactRow` shows them.
    static func appendPlainText(of range: NSRange, in source: NSString, to text: NSMutableString) {
        let start = text.length
        text.append(source.substring(with: range))
        var searchStart = start
        while searchStart < text.length {
            let found = text.rangeOfCharacter(from: lineBreaks, options: .literal,
                                              range: NSRange(location: searchStart, length: text.length - searchStart))
            guard found.location != NSNotFound else { break }
            text.replaceCharacters(in: NSRange(location: found.location, length: 1), with: " ")
            searchStart = found.location + 1
        }
    }

    public static func compact(_ result: MarkdownRenderer.RenderResult, document: MarkdownListDocument,
                               fontSize: CGFloat, fontFamily: FontFamily) -> MarkdownRenderer.RenderResult {
        compact(result, document: document, style: RowStyle(fontSize: fontSize, fontFamily: fontFamily))
    }

    static func compact(_ result: MarkdownRenderer.RenderResult, document: MarkdownListDocument,
                        style: RowStyle) -> MarkdownRenderer.RenderResult {
        // Every display character gets its font at the row size (text without
        // a font uses the editor font), the row paragraph style, and no
        // attachment. Applying that per row keeps the work proportional to
        // each row.
        let length = result.attributedString.length
        let output = NSMutableAttributedString()
        var edits: [PositionMap.EditSpan] = []
        var previousEnd = 0
        for (index, row) in document.rows.enumerated() {
            let span = rowSpan(result.positionMap.renderedRange(fromSource: row.contentRange), after: previousEnd, length: length)
            edits.append(gapEdit(from: previousEnd, to: span.lowerBound, beforeRow: index))
            if index > 0 { output.append(style.separator) }
            output.append(compactRow(result.attributedString.attributedSubstring(from: NSRange(span)), style: style))
            previousEnd = span.upperBound
        }
        edits.append(finalEdit(from: previousEnd, length: length))
        return .init(attributedString: output, codeBlockRanges: [], blockquoteBars: [], tableLayouts: [], taskItems: [],
                     positionMap: result.positionMap.followed(by: PositionMap(edits: edits)))
    }

    /// The rendered text a row shows: its content's rendered range, kept after
    /// the previous row's span and inside the rendered text.
    static func rowSpan(_ range: NSRange, after previousEnd: Int, length: Int) -> Range<Int> {
        let start = min(max(previousEnd, range.location), length)
        let end = min(max(start, NSMaxRange(range)), length)
        return start..<end
    }

    /// The compact map's edit before row `index`: the rendered text between two
    /// rows' spans becomes one display newline (nothing before the first row).
    static func gapEdit(from previousEnd: Int, to start: Int, beforeRow index: Int) -> PositionMap.EditSpan {
        (previousEnd, start - previousEnd, index == 0 ? 0 : 1)
    }

    /// The compact map's last edit: rendered text after the last row's span shows nothing.
    static func finalEdit(from previousEnd: Int, length: Int) -> PositionMap.EditSpan {
        (previousEnd, length - previousEnd, 0)
    }

    /// One row's display text from its rendered span: line breaks and tabs
    /// become spaces, every font converts to the row size, and the row
    /// paragraph style replaces any other, and Render's list kerning is dropped. The length never changes, so raw
    /// row editing retains exact offsets into multi-line source.
    static func compactRow(_ text: NSAttributedString, style: RowStyle) -> NSMutableAttributedString {
        let line = NSMutableAttributedString(attributedString: text)
        let contents = line.string as NSString
        var searchStart = 0
        while searchStart < contents.length {
            let found = contents.rangeOfCharacter(from: lineBreaks, options: .literal,
                                                  range: NSRange(location: searchStart, length: contents.length - searchStart))
            guard found.location != NSNotFound else { break }
            line.replaceCharacters(in: NSRange(location: found.location, length: 1), with: " ")
            searchStart = found.location + 1
        }
        let lineRange = NSRange(location: 0, length: line.length)
        line.enumerateAttribute(.font, in: lineRange) { font, range, _ in
            line.addAttribute(.font, value: (font as? NSFont).map(style.resized) ?? style.fallbackFont, range: range)
        }
        line.addAttribute(.paragraphStyle, value: style.paragraph, range: lineRange)
        line.removeAttribute(.attachment, range: lineRange)
        // Render-mode list continuation indents do not apply to a one-line row.
        line.removeAttribute(.kern, range: lineRange)
        return line
    }
}
#endif
