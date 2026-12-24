#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A shared marker gutter and hanging text column for rendered list paragraphs.
/// The gutter is as wide in every list and at every indentation level, and each
/// marker is centered in it: checkboxes, bullets and numbers share one axis.
/// Prefix substitutions keep their UTF-16 lengths, preserving the source map.
nonisolated struct RenderedListLayout {
    let leadingLength: Int
    let separatorRange: NSRange
    /// Where the line starts: the marker's leading edge.
    let markerIndent: CGFloat
    let textIndent: CGFloat
    /// Extra advance on a continuation line's first leading space, so its literal
    /// indentation ends at `textIndent` even where a container cannot indent a first line.
    var leadingKern: CGFloat = 0

    private struct ListItem {
        let paragraph: NSRange
        let leadingLength: Int
        let separatorRange: NSRange
        let columns: Int
        let markerWidth: CGFloat
        /// Rendered ranges of this item's continuation lines: indented lines directly under it.
        var continuations: [(range: NSRange, leadingLength: Int)] = []
    }

    /// Space between a list marker (checkbox, bullet, or number) and the text column.
    static func markerGap(for bodyFont: PlatformFont, spaceWidth: CGFloat) -> CGFloat {
        max(spaceWidth * 1.5, bodyFont.pointSize * 0.85)
    }

    /// - Parameter gutterWidth: The gutter of the document `styled` is a window of, if wider than a checkbox.
    /// - Parameter record: Called with the widest marker, if one is wider than a checkbox.
    static func edits(tokens: [Token], in styled: NSAttributedString, editingRange: NSRange?,
                      bodyFont: PlatformFont, checkboxSize: CGFloat, gutterWidth: CGFloat? = nil,
                      record: (MarkdownRenderer.WideMarker?) -> Void = { _ in }) -> [MarkdownRenderer.OutputEdit] {
        let text = styled.string as NSString
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: bodyFont]).width
        var items: [ListItem] = []
        var widest: MarkdownRenderer.WideMarker?
        var widths: [NSAttributedString: CGFloat] = [:]
        for token in tokens where [.list, .taskChecked, .taskUnchecked].contains(token.kind) {
            guard token.range.length > 0, NSMaxRange(token.range) <= text.length else { continue }
            // A line separator (U+2028) wraps a line inside its paragraph.
            let paragraph = text.paragraphRange(for: token.range)
            guard paragraph.location == token.range.location else { continue }
            let prefix = text.substring(with: token.range)
            let leading = prefix.prefix { $0 == " " || $0 == "\t" }
            let trailing = prefix.reversed().prefix { $0 == " " || $0 == "\t" }
            let markerLength = token.range.length - leading.count - trailing.count
            guard markerLength > 0, !trailing.isEmpty else { continue }
            // Markdown tabs advance to the next four-column indentation stop.
            let columns = leading.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
            let marker = NSRange(location: token.range.location + leading.count, length: markerLength)
            var width = checkboxSize
            if token.kind == .list {
                let shown = styled.attributedSubstring(from: marker)
                width = widths[shown] ?? shown.size().width
                widths[shown] = width
            }
            if width > (widest?.width ?? checkboxSize) {
                widest = .init(location: paragraph.location, width: width)
            }
            // A raw line keeps its own prefix, but its marker still counts, so
            // moving the caret onto the widest one leaves the other items in place.
            guard editingRange.map({ NSIntersectionRange($0, token.range).length == 0 }) ?? true else { continue }
            items.append(ListItem(paragraph: paragraph, leadingLength: leading.count,
                              separatorRange: NSRange(location: token.range.length - trailing.count, length: trailing.count),
                              columns: columns, markerWidth: width))
        }
        record(widest)
        attachContinuations(to: &items, tokens: tokens, in: text, editingRange: editingRange)
        let gutter = max(gutterWidth ?? checkboxSize, widest?.width ?? checkboxSize)
        let gap = markerGap(for: bodyFont, spaceWidth: spaceWidth)
        return items.flatMap { item -> [MarkdownRenderer.OutputEdit] in
            let gutterStart = CGFloat(item.columns) * spaceWidth
            let layout = Self(leadingLength: item.leadingLength, separatorRange: item.separatorRange,
                              markerIndent: gutterStart + (gutter - item.markerWidth) / 2,
                              textIndent: gutterStart + gutter + gap)
            let continuations = item.continuations.map { line in
                MarkdownRenderer.OutputEdit.listLayout(
                    Self(leadingLength: line.leadingLength, separatorRange: NSRange(location: 0, length: 0),
                         markerIndent: line.leadingLength >= 2 ? 0 : max(0, layout.textIndent - CGFloat(line.leadingLength) * spaceWidth),
                         textIndent: layout.textIndent,
                         leadingKern: layout.textIndent - CGFloat(line.leadingLength) * spaceWidth), line.range)
            }
            return [.listLayout(layout, item.paragraph)] + continuations
        }
    }

    /// Assigns the indented lines directly under an item (no blank line between,
    /// each indented past the item's marker) to it, stopping at the first line that
    /// is not. Unindented lazy lines and paragraphs after a blank line are left
    /// alone: they belong to a separate row in Lists mode, so styling them would
    /// make a row's rendering depend on the rows around it.
    private static func attachContinuations(to items: inout [ListItem], tokens: [Token], in text: NSString,
                                            editingRange: NSRange?) {
        let blockKinds: Set<TokenKind> = [.h1, .h2, .h3, .h4, .h5, .h6, .codeBlock, .blockquote, .horizontalRule,
                                          .tableHeader, .tableSeparator, .tableRow, .frontmatter, .list,
                                          .taskChecked, .taskUnchecked]
        let blocks = tokens.filter { blockKinds.contains($0.kind) }.map(\.range)
        for index in items.indices {
            var location = NSMaxRange(items[index].paragraph)
            while location < text.length {
                let line = text.paragraphRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(line)
                let content = text.substring(with: line)
                let leading = content.prefix { $0 == " " || $0 == "\t" }
                let columns = leading.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
                guard columns > items[index].columns, !content.dropFirst(leading.count).allSatisfy(\.isNewline),
                      !blocks.contains(where: { NSLocationInRange(line.location, $0) }) else { break }
                if editingRange.map({ NSIntersectionRange($0, line).length > 0 }) ?? false { continue }
                // A tab's width depends on its position, so such a line keeps its own indentation.
                if leading.contains("\t") { continue }
                items[index].continuations.append((line, leading.count))
            }
        }
    }

    func apply(to string: NSMutableAttributedString, paragraph: NSRange) {
        // Indentation comes from paragraph geometry; the final separator is
        // a tab to the common text column, regardless of marker glyph width.
        if separatorRange.length == 0 {
            // A continuation keeps its source characters (they carry no map edit);
            // only the first leading space's advance moves its text to the column.
            // Kern is not applied to a lone space, which takes a first-line indent instead.
            if leadingLength >= 2 {
                string.addAttribute(.kern, value: leadingKern, range: NSRange(location: paragraph.location, length: 1))
            }
        } else if leadingLength > 0 {
            string.replaceCharacters(in: NSRange(location: paragraph.location, length: leadingLength),
                                     with: String(repeating: "\u{200B}", count: leadingLength))
        }
        if separatorRange.length > 0 {
            string.replaceCharacters(in: NSRange(location: paragraph.location + separatorRange.location,
                                                 length: separatorRange.length),
                                     with: String(repeating: "\u{200B}", count: separatorRange.length - 1) + "\t")
        }
        let existing = string.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
        let style = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.firstLineHeadIndent = markerIndent
        style.headIndent = textIndent
        style.tabStops = [NSTextTab(textAlignment: .left, location: textIndent, options: [:])]
        string.addAttribute(.paragraphStyle, value: style, range: paragraph)
    }
}
