import Foundation
import Torrey
import TorreySyntax

/// The inline text of a selection, split where emphasis has to stop: at the end of a line
/// and at the edge of a table cell. Fences and their code, frontmatter, rules and table
/// separators are left out, because a delimiter there would break the structure.
struct InlineSelection {
    /// The selected lines, whole.
    let range: NSRange
    private let source: NSString
    private let segments: [InlineSegment]
    private let tokenizer = InlineTokenizer()

    init(_ source: String, selection: NSRange) {
        let text = source as NSString
        self.source = text
        range = MarkdownEditing.selectedLineRange(in: source, selection: selection)
        let bodyStart = MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0
        var blocks = MarkdownEditing.codeRanges(in: source, lines: range)[...]
        var segments: [InlineSegment] = []
        var start = range.location
        for part in MarkdownEditing.lineParts(text.substring(with: range)) {
            let lineStart = start
            start += part.body.utf16.count + part.ending.utf16.count
            while let block = blocks.first, NSMaxRange(block) <= lineStart { blocks.removeFirst() }
            guard lineStart >= bodyStart, !Self.isStructural(part.body) else { continue }
            for content in Self.contents(of: part.body) {
                let content = NSRange(location: lineStart + content.location, length: content.length)
                if let block = blocks.first, NSLocationInRange(content.location, block) { continue }
                let selected = Self.trimmed(NSIntersectionRange(selection, content), in: text)
                guard selected.length > 0 else { continue }
                segments.append(InlineSegment(text: text.substring(with: content), start: content.location,
                    selection: NSRange(location: selected.location - content.location, length: selected.length),
                    tokenizer: tokenizer))
            }
        }
        self.segments = segments
    }

    /// Whether everything selected has the style, so choosing it again removes it.
    func isOn(_ marker: String) -> Bool {
        guard !segments.isEmpty else { return false }
        if marker == "`" { return segments.allSatisfy { $0.codeSpan != nil } }
        guard let style = InlineStyles(marker: marker) else { return false }
        let selected = segments.map { $0.hasStyle(style) }.filter { $0 != nil }
        return !selected.isEmpty && selected.allSatisfy { $0 == true }
    }

    /// Gives the style to everything selected, or takes it away when all of it has it.
    func toggling(_ marker: String) -> MarkdownEditing.Change? {
        let on = !isOn(marker)
        var replacement = "", kept: NSRange?, position = range.location, changed = false
        for segment in segments {
            let edit: InlineSegment.Edit
            if marker == "`" {
                edit = segment.settingCode(on)
            } else if let style = InlineStyles(marker: marker) {
                edit = segment.setting(style, on, tokenizer: tokenizer)
            } else {
                edit = segment.togglingWrapper(marker)
            }
            if opensFence(edit.text, at: segment.start) { return nil }
            changed = changed || edit.text != segment.text
            replacement += source.substring(with: NSRange(location: position, length: segment.start - position))
            let selected = NSRange(location: range.location + replacement.utf16.count + edit.selection.location,
                                   length: edit.selection.length)
            kept = kept.map { NSUnionRange($0, selected) } ?? selected
            replacement += edit.text
            position = segment.start + segment.text.utf16.count
        }
        guard changed, let kept else { return nil }
        replacement += source.substring(with: NSRange(location: position, length: NSMaxRange(range) - position))
        return .init(range: range, replacement: replacement, selectionAfter: kept)
    }

    /// Whether a segment's new text would start a fenced block, which captures the lines after it.
    /// Return uses the same rule. The text can follow a list or quote marker, but not another cell.
    private func opensFence(_ text: String, at start: Int) -> Bool {
        guard text.contains("```") || text.contains("~~~") else { return false }
        let line = source.lineRange(for: NSRange(location: start, length: 0)).location
        let before = source.substring(with: NSRange(location: line, length: start - line))
        return !before.contains("|") && [text, before + text].contains { MarkdownEditing.isInsideFence($0, at: $0.utf16.count) }
    }

    /// Rules, setext underlines and table separators.
    private static func isStructural(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        return marks.count >= 3 && marks.allSatisfy { "-*_=|:".contains($0) }
    }

    /// The parts of a line that hold inline text: what follows its paragraph markers, or
    /// each cell of a table row.
    private static func contents(of line: String) -> [NSRange] {
        let length = line.utf16.count
        var start = line.utf16.prefix { $0 == 0x20 || $0 == 0x09 }.count
        let text = line as NSString
        if start < length, text.character(at: start) == 0x7C {
            return MarkdownTableSource.cellSpans(in: line).map(\.content)
        }
        while start < length, let marker = MarkdownEditing.paragraphMarker.firstMatch(
            in: line, options: .withTransparentBounds, range: NSRange(location: start, length: length - start)
        ), marker.range.length > 0 {
            let isHeading = text.character(at: start) == 0x23
            start = NSMaxRange(marker.range)
            if isHeading { return [NSRange(location: start, length: length - start)] }
        }
        // A rule or table separator can also be in a list or quote.
        guard !isStructural(text.substring(from: start)) else { return [] }
        return [NSRange(location: start, length: length - start)]
    }

    private static func trimmed(_ range: NSRange, in text: NSString) -> NSRange {
        var range = range
        while range.length > 0, InlineSegment.isSpace(text.character(at: range.location)) { range.location += 1; range.length -= 1 }
        while range.length > 0, InlineSegment.isSpace(text.character(at: NSMaxRange(range) - 1)) { range.length -= 1 }
        return range
    }
}

/// Bold, italic and strikethrough. Inline code is literal, so it is handled on its own.
struct InlineStyles: OptionSet, Hashable {
    let rawValue: Int
    static let bold = InlineStyles(rawValue: 1), italic = InlineStyles(rawValue: 2), strikethrough = InlineStyles(rawValue: 4)
    static let emphasis: InlineStyles = [.bold, .italic]

    init(rawValue: Int) { self.rawValue = rawValue }

    init?(marker: String) {
        switch marker {
        case "**": self = .bold
        case "*": self = .italic
        case "~~": self = .strikethrough
        default: return nil
        }
    }

    /// The plain delimiter of one style.
    var marker: String { self == .bold ? "**" : self == .italic ? "*" : "~~" }
}

/// Builds its regular expressions once, and only for text that may hold inline syntax.
private final class InlineTokenizer {
    private lazy var tokenizer = HighlightTokenizer()

    func tokens(in text: String) -> [Token] {
        Self.mayHoldSyntax(text) ? tokenizer.tokens(in: text) : []
    }

    /// Whether the text has a star, underscore, tilde, backtick or opening bracket.
    static func mayHoldSyntax(_ text: String) -> Bool {
        text.utf16.contains { $0 == 0x2A || $0 == 0x5F || $0 == 0x7E || $0 == 0x60 || $0 == 0x5B }
    }
}

/// One line's inline text, or one table cell's, and the part of it that is selected.
private struct InlineSegment {
    typealias Edit = (text: String, selection: NSRange)

    let text: String
    let start: Int
    let selection: NSRange
    private let content: InlineContent
    /// The selected content, without delimiters or white space at its ends.
    private let target: Range<Int>?

    init(text: String, start: Int, selection: NSRange, tokenizer: InlineTokenizer) {
        self.text = text
        self.start = start
        self.selection = selection
        content = InlineContent(text, tokens: tokenizer.tokens(in: text))
        target = content.trimmed(content.indices(in: selection))
    }

    static func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0xA0 }

    /// Whether all of the visible target has the style. Nil when only delimiters are selected.
    func hasStyle(_ style: InlineStyles) -> Bool? {
        guard let target else { return nil }
        let printed = target.filter { !Self.isSpace(content.units[$0]) }
        let visible = printed.filter { !content.isLinkSyntax[$0] }
        return (visible.isEmpty ? printed : visible).allSatisfy { content.styles[$0].contains(style) }
    }

    // MARK: Bold, italic and strikethrough

    /// Writes the change so that it reads back as exactly the intended styles. Delimiters can
    /// be ambiguous (`***a* b**`), so each way of writing it is checked with the tokenizer
    /// that Render uses. When none works, the text stays as it is.
    func setting(_ style: InlineStyles, _ on: Bool, tokenizer: InlineTokenizer) -> Edit {
        guard let target, hasStyle(style) != on else { return (text, selection) }
        let changed = content.wholeAtoms(target)
        // Nothing here to be ambiguous with. Most lines of a long selection are like this.
        if on, !InlineTokenizer.mayHoldSyntax(text), let edit = content.inserting(style, on, for: changed) {
            return (edit, NSRange(location: target.lowerBound + style.marker.utf16.count, length: target.count))
        }
        var wanted = content.styles
        for index in changed { if on { wanted[index].insert(style) } else { wanted[index].remove(style) } }

        func accepted(_ candidate: String) -> Edit? {
            let read = InlineContent(candidate, tokens: tokenizer.tokens(in: candidate))
            guard read.units == content.units, read.units.indices.allSatisfy({
                Self.isSpace(read.units[$0]) || read.styles[$0] == wanted[$0]
            }) else { return nil }
            let first = read.positions[target.lowerBound], last = read.positions[target.upperBound - 1]
            return (candidate, NSRange(location: first, length: last + 1 - first))
        }
        // Of the plain ways, the shortest: turning a style off can join two spans that turning
        // it on had to part. Underscores are only for what stars cannot express.
        let rewritten = InlineContent.Notation.allCases.lazy.map { notation in
            [false, true].compactMap { accepted(content.rewriting(wanted, around: changed, notation, separatingWords: $0)) }
        }
        let plain = [content.inserting(style, on, for: changed).flatMap(accepted)].compactMap { $0 } + rewritten[0]
        let choices = plain.isEmpty ? rewritten.dropFirst().first { !$0.isEmpty } ?? [] : plain
        return choices.min { $0.text.utf16.count < $1.text.utf16.count } ?? (text, selection)
    }

    /// A host's own delimiter, such as `==`, which the tokenizer does not know.
    func togglingWrapper(_ wrapper: String) -> Edit {
        let line = text as NSString, size = wrapper.utf16.count
        var range = selection
        let selected = line.substring(with: range)
        // On the first or last of several lines, the selection can hold only one of the pair.
        if selected.hasSuffix(wrapper), !selected.hasPrefix(wrapper), range.location >= size,
           line.substring(with: NSRange(location: range.location - size, length: size)) == wrapper {
            range = NSRange(location: range.location - size, length: range.length + size)
        } else if selected.hasPrefix(wrapper), !selected.hasSuffix(wrapper), NSMaxRange(range) + size <= line.length,
                  line.substring(with: NSRange(location: NSMaxRange(range), length: size)) == wrapper {
            range.length += size
        }
        let action = InputRules.toggleWrapper(wrapper, in: text, selection: range)
        return (line.replacingCharacters(in: action.replaceRange, with: action.replacement), action.selectionAfter)
    }

    // MARK: Inline code

    /// The code span the selection is in, with its literal content.
    var codeSpan: (span: NSRange, body: NSRange)? {
        let line = text as NSString
        for span in content.codeSpans where NSIntersectionRange(span, selection) == selection {
            let width = SyntaxStripper.inlineCodeDelimiterWidth(line.substring(with: span))
            let body = NSRange(location: span.location + width, length: span.length - 2 * width)
            if NSIntersectionRange(body, selection).length > 0 { return (span, body) }
        }
        return nil
    }

    func settingCode(_ on: Bool) -> Edit {
        let line = text as NSString
        if let (span, body) = codeSpan {
            let selected = NSIntersectionRange(body, selection)
            guard !on else { return (text, selected) }
            return (line.replacingCharacters(in: span, with: line.substring(with: body)),
                    NSRange(location: selected.location - (body.location - span.location), length: selected.length))
        }
        guard on else { return (text, selection) }
        // The selection may itself hold backticks: the delimiters have to be longer.
        let literal = line.substring(with: selection)
        let opening = RenderInlineTyping.codeOpening(for: literal[...])
        return (line.replacingCharacters(in: selection, with: opening + literal + String(opening.reversed())),
                NSRange(location: selection.location + opening.utf16.count, length: selection.length))
    }
}

/// Inline text without its emphasis delimiters, and the styles of each UTF-16 unit.
private struct InlineContent {
    /// How `rewriting` writes emphasis. A star works anywhere but is ambiguous beside another
    /// star; an underscore is not, but works only at the edge of a word.
    enum Notation: CaseIterable { case stars, underscoresInside, underscoresOutside }

    private struct Span {
        /// Units of the content.
        let content: Range<Int>
        let styles: InlineStyles
        let range: NSRange
        let width: Int
    }

    let source: NSString
    private(set) var units: [unichar] = []
    /// Where each unit is in the source.
    private(set) var positions: [Int] = []
    private(set) var styles: [InlineStyles] = []
    /// A link's brackets and destination, which Render hides.
    private(set) var isLinkSyntax: [Bool] = []
    private(set) var codeSpans: [NSRange] = []
    private var isDelimiter: [Bool]
    private var spans: [Span] = []
    /// Content that delimiters may surround but not enter.
    private var atoms: [Range<Int>] = []
    private var links: [(whole: Range<Int>, label: Range<Int>)] = []

    init(_ text: String, tokens: [Token]) {
        source = text as NSString
        let length = source.length
        isDelimiter = Array(repeating: false, count: length)
        var found: [(range: NSRange, styles: InlineStyles, width: Int)] = []
        for token in tokens {
            switch token.kind {
            case .bold: found.append((token.range, .bold, 2))
            case .italic: found.append((token.range, .italic, 1))
            case .boldItalic: found.append((token.range, .emphasis, 3))
            case .strikethrough: found.append((token.range, .strikethrough, 2))
            case .codeInline: codeSpans.append(token.range)
            default: break
            }
        }
        for (range, _, width) in found {
            for offset in 0..<width {
                isDelimiter[range.location + offset] = true
                isDelimiter[NSMaxRange(range) - 1 - offset] = true
            }
        }
        var sourceStyles = Array(repeating: InlineStyles(), count: length)
        for (range, styles, _) in found {
            for index in range.location..<NSMaxRange(range) { sourceStyles[index].formUnion(styles) }
        }
        for index in 0..<length where !isDelimiter[index] {
            units.append(source.character(at: index))
            positions.append(index)
            styles.append(sourceStyles[index])
        }
        isLinkSyntax = Array(repeating: false, count: units.count)
        spans = found.map { Span(content: indices(in: $0.range), styles: $0.styles, range: $0.range, width: $0.width) }
        for token in tokens {
            switch token.kind {
            case .codeInline, .image: atoms.append(indices(in: token.range))
            case .link:
                let whole = indices(in: token.range)
                let close = source.range(of: "](", options: .literal, range: token.range)
                guard close.location != NSNotFound, !whole.isEmpty else { continue }
                let label = indices(in: NSRange(location: token.range.location + 1, length: close.location - token.range.location - 1))
                links.append((whole, label))
                for index in whole where !label.contains(index) { isLinkSyntax[index] = true }
            default: break
            }
        }
    }

    /// The units whose source is in `range`.
    func indices(in range: NSRange) -> Range<Int> {
        func first(from location: Int) -> Int {
            var low = 0, high = positions.count
            while low < high {
                let middle = (low + high) / 2
                if positions[middle] < location { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = first(from: range.location)
        return start..<max(start, first(from: NSMaxRange(range)))
    }

    func trimmed(_ range: Range<Int>) -> Range<Int>? {
        var range = range
        while let first = range.first, InlineSegment.isSpace(units[first]) { range = range.dropFirst() }
        while let last = range.last, InlineSegment.isSpace(units[last]) { range = range.dropLast() }
        return range.isEmpty ? nil : range
    }

    /// Extends a range over the code, images and links that it only partly covers.
    func wholeAtoms(_ range: Range<Int>) -> Range<Int> {
        var range = range
        for atom in atoms where atom.overlaps(range) { range = Self.union(range, atom) }
        for link in links where link.whole.overlaps(range) && !(link.label.lowerBound <= range.lowerBound && range.upperBound <= link.label.upperBound) {
            range = Self.union(range, link.whole)
        }
        return range
    }

    private static func union(_ a: Range<Int>, _ b: Range<Int>) -> Range<Int> {
        min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound)
    }

    /// `range` and every span that overlaps it or is apart from it only by spaces.
    private func connected(_ range: Range<Int>, to spans: [Span]) -> Range<Int> {
        var joined = range, isFirst = true
        for next in (spans.map(\.content) + [range]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if isFirst { joined = next; isFirst = false; continue }
            var end = joined.upperBound
            while end < next.lowerBound, InlineSegment.isSpace(units[end]) { end += 1 }
            if end >= next.lowerBound {
                joined = Self.union(joined, next)
            } else if joined.lowerBound <= range.lowerBound, range.upperBound <= joined.upperBound {
                return joined
            } else {
                joined = next
            }
        }
        return joined
    }

    /// The smallest edit: the style's own delimiters come off, and one new pair goes on.
    /// Nil when the style has to stay on part of a span.
    func inserting(_ style: InlineStyles, _ on: Bool, for range: Range<Int>) -> String? {
        let styled = spans.filter { $0.styles.contains(style) }
        let range = on ? connected(range, to: styled) : range
        let removed = styled.filter { $0.content.overlaps(range) }
        guard let first = range.first, let last = range.last,
              removed.allSatisfy({ range.lowerBound <= $0.content.lowerBound && $0.content.upperBound <= range.upperBound }) else { return nil }
        let marker = style.marker, size = marker.utf16.count
        var dropped: Set<Int> = []
        for span in removed {
            for offset in 0..<size { dropped.formUnion([span.range.location + offset, NSMaxRange(span.range) - 1 - offset]) }
        }
        // Outside the delimiters of spans that are entirely in the range.
        var start = positions[first], end = positions[last] + 1
        for span in spans where range.lowerBound <= span.content.lowerBound && span.content.upperBound <= range.upperBound {
            start = min(start, span.range.location)
            end = max(end, NSMaxRange(span.range))
        }
        var result: [unichar] = []
        for index in 0...source.length {
            if on, index == start || index == end { result += Array(marker.utf16) }
            if index < source.length, !dropped.contains(index) { result.append(source.character(at: index)) }
        }
        return String(decoding: result, as: UTF16.self)
    }

    /// Writes the delimiters of `range` and the spans it touches again from the wanted styles.
    /// With `separatingWords`, bold and italic also end at a space where the other changes.
    func rewriting(_ wanted: [InlineStyles], around range: Range<Int>, _ notation: Notation, separatingWords: Bool) -> String {
        let range = connected(range, to: spans)
        var styles = wanted
        var index = range.lowerBound
        while index < range.upperBound {
            guard InlineSegment.isSpace(units[index]) else { index += 1; continue }
            var end = index
            while end < range.upperBound, InlineSegment.isSpace(units[end]) { end += 1 }
            let before = index > range.lowerBound ? styles[index - 1] : [], after = end < range.upperBound ? wanted[end] : []
            var shared = before.intersection(after)
            if separatingWords, before.intersection(.emphasis) != after.intersection(.emphasis) { shared.subtract(.emphasis) }
            for space in index..<end { styles[space] = shared }
            index = end
        }

        var result: [unichar] = [], open: [(style: InlineStyles, marker: [unichar])] = []
        func end(of style: InlineStyles, from index: Int) -> Int {
            (index..<range.upperBound).first { !styles[$0].contains(style) } ?? range.upperBound
        }
        for index in range.lowerBound...range.upperBound {
            let next = index < range.upperBound ? styles[index] : []
            if let first = open.firstIndex(where: { !next.contains($0.style) }) {
                for item in open[first...].reversed() { result += item.marker }
                open.removeSubrange(first...)
            }
            let opening = [InlineStyles.bold, .italic, .strikethrough]
                .filter { style in next.contains(style) && !open.contains { $0.style == style } }
                .map { (style: $0, end: end(of: $0, from: index)) }
            // The longest goes outside. Equal ones keep the order above.
            for (style, end) in opening.enumerated().sorted(by: { ($1.element.end, $0.offset) < ($0.element.end, $1.offset) }).map(\.element) {
                let marker: String
                if style == .strikethrough {
                    marker = "~~"
                } else {
                    let isInside = open.contains { InlineStyles.emphasis.contains($0.style) }
                    let isWhole = next.isSuperset(of: .emphasis) && opening.filter { InlineStyles.emphasis.contains($0.style) && $0.end == end }.count == 2
                    let underscore = switch notation {
                    case .stars: false
                    case .underscoresInside: isInside && !isWhole
                    case .underscoresOutside: !isInside || isWhole
                    }
                    marker = String(repeating: underscore ? "_" : "*", count: style == .bold ? 2 : 1)
                }
                open.append((style, Array(marker.utf16)))
                result += Array(marker.utf16)
            }
            if index < range.upperBound { result.append(units[index]) }
        }

        // Delimiters beside the range belong to its spans, so they go with it.
        var start = range.isEmpty ? 0 : positions[range.lowerBound], end = range.isEmpty ? 0 : positions[range.upperBound - 1] + 1
        while start > 0, isDelimiter[start - 1] { start -= 1 }
        while end < source.length, isDelimiter[end] { end += 1 }
        return source.replacingCharacters(in: NSRange(location: start, length: end - start), with: String(decoding: result, as: UTF16.self))
    }
}
