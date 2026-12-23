import Foundation
import Torrey
import TorreySyntax

extension MarkdownEditing {
    /// Four leading spaces start an indented code block in Markdown and
    /// expose inline delimiters. Use a two-space step for Render paragraphs.
    public static let renderIndentWidth = 2

    /// Paragraph commands in Render always target complete source lines. The
    /// returned source selection tracks the original content, even with a caret.
    public enum ParagraphFormat {
        case prefix(String)
        case indent(width: Int)
        case outdent(width: Int)
        case codeBlock
    }

    public static func formattingParagraphs(_ format: ParagraphFormat, in source: String,
                                            selection: NSRange, needsBodySeparator: Bool = false) -> Change {
        // A folded header can end at EOF without a newline. Format an empty
        // body, letting the editor insert its separator as part of the edit.
        if needsBodySeparator {
            let body = formattingParagraphs(format, in: "", selection: NSRange(location: 0, length: 0))
            return Change(range: selection, replacement: body.replacement, selectionAfter: body.selectionAfter.map {
                NSRange(location: selection.location + $0.location, length: $0.length)
            })
        }
        let range = selectedLineRange(in: source, selection: selection)
        let parts = lineParts((source as NSString).substring(with: range))
        let lines: [String]
        switch format {
        case .prefix(let prefix):
            // Titles, quotes and list styles replace one another. Stacking
            // their prefixes would expose the old syntax in the rendered line.
            let bodies = paragraphLines(parts, at: range, in: source, choosing: prefix)
            let taking = bodies.filter { $0.takes(prefix) }
            // The blank lines around code are not paragraphs to start.
            if taking.count < bodies.count, taking.allSatisfy({ $0.kind.isEmpty && $0.content.allSatisfy(\.isWhitespace) }) {
                lines = parts.map(\.body)
                break
            }
            let (isBlank, remove) = paragraphState(of: taking, for: prefix)
            var number = 0, blanks = isBlank[...]
            lines = bodies.map { body in
                guard body.takes(prefix) else { return body.indent + body.marker + body.content }
                if blanks.removeFirst(), remove || prefix != "> " { return body.indent + body.content }
                number += 1
                let marker: String
                if remove { marker = "" }
                else if prefix == "1. " { marker = "\(number). " }
                else if body.kind == prefix { marker = body.marker } // Preserve checked items in a mixed selection.
                else { marker = prefix }
                return body.indent + marker + body.content
            }
        case .indent(let width):
            let indent = String(repeating: " ", count: max(0, width))
            lines = parts.map { indent + $0.body }
        case .outdent(let width):
            lines = parts.map { part in
                let count = part.body.first == "\t" ? 1 : min(max(0, width), part.body.prefix { $0 == " " }.count)
                return String(part.body.dropFirst(count))
            }
        case .codeBlock:
            return togglingCodeBlock(in: source, selection: selection)
        }
        let replacement = zip(lines, parts).map { $0 + $1.ending }.joined()
        let edit = Change(range: range, replacement: replacement)
        return Change(range: range, replacement: replacement,
                      selectionAfter: selectionAfterLinePrefix(edit, in: source, selection: selection))
    }

    /// Which selected lines are blank ones between paragraphs, and whether all the others
    /// already have `prefix`, so that choosing it removes it. Blank lines keep no marker of
    /// their own, except in a quote, where one joins the paragraphs around it.
    static func paragraphState(of lines: [ParagraphLine], for prefix: String) -> (isBlank: [Bool], removes: Bool) {
        let isBlank = lines.map {
            $0.content.allSatisfy(\.isWhitespace) && ($0.kind.isEmpty || ($0.kind == "> " && prefix != "> "))
        }
        // Alone, an empty line still takes a marker to start a paragraph with.
        guard isBlank.contains(false) else { return (isBlank.map { _ in false }, lines.allSatisfy { $0.kind == prefix }) }
        return (isBlank, zip(lines, isBlank).allSatisfy { $1 || $0.kind == prefix })
    }

    /// A line's indentation, its paragraph marker, that marker's canonical prefix
    /// (as in `ParagraphFormat.prefix`, or empty) and the content after it.
    struct ParagraphLine {
        struct Formats: OptionSet {
            let rawValue: Int
            static let heading = Formats(rawValue: 1), list = Formats(rawValue: 2), quote = Formats(rawValue: 4)
            static let all: Formats = [.heading, .list, .quote]
        }

        var indent = ""
        var kind = ""
        var content: String
        var marker = ""
        /// The formats that can change the line. Code takes fewer than other text.
        var formats = Formats.all

        func takes(_ prefix: String) -> Bool {
            switch prefix.first {
            case nil: formats == .all
            case "#": formats.contains(.heading)
            case ">": formats.contains(.quote)
            default: formats.contains(.list)
            }
        }
    }

    /// The selected lines, which are at `range`, for tinting a format or for choosing `prefix`.
    ///
    /// Every line of a fenced block is literal, also in a list or quote: a `#` or `>` that starts
    /// its text is not a marker. Headings and lists leave the block alone. A quote goes before its
    /// whole lines, and comes off a block whose outermost container is a quote. The fences would
    /// come apart otherwise, so the whole block has to be selected for that.
    static func paragraphLines(_ parts: [(body: String, ending: String)], at range: NSRange, in source: String,
                               choosing prefix: String = "") -> [ParagraphLine] {
        let text = source as NSString
        let lines = parts.map { paragraphParts(of: $0.body, choosing: prefix) }
        // Without a marker there is none to mistake.
        if prefix.isEmpty, lines.allSatisfy(\.kind.isEmpty) { return lines }
        var blocks = codeRanges(in: source, lines: range)[...]
        // The empty last line of an unfinished block is still in it.
        let bodyStart = MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0
        let endsInFence = NSMaxRange(range) == text.length && blocks.last.map(NSMaxRange) == text.length
            && isInsideFence(source, at: text.length, startingAt: bodyStart)
        var result: [ParagraphLine] = [], start = range.location
        for (part, line) in zip(parts, lines) {
            while let block = blocks.first, NSMaxRange(text.lineRange(for: block)) <= start, blocks.count > 1 || !endsInFence {
                blocks.removeFirst()
            }
            var line = line
            if let block = blocks.first, text.lineRange(for: block).location <= start {
                if !isQuoted(block, in: text) { line = ParagraphLine(content: part.body) }
                line.formats = NSUnionRange(range, text.lineRange(for: block)) == range ? .quote : []
            }
            result.append(line)
            start += part.body.utf16.count + part.ending.utf16.count
        }
        return result
    }

    /// Fenced code that touches `lines`, also in lists and quotes. Only nested fences need the
    /// parser, which is slow in a long document.
    static func codeRanges(in source: String, lines: NSRange) -> [NSRange] {
        let text = source as NSString
        let start = MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0
        var blocks = codeBlocks(in: text, startingAt: start).map(\.range)
        if hasNestedFence(in: text, from: start, to: NSMaxRange(lines), outside: blocks) {
            // With a line after it, only a block that is not in a list or quote can reach the end.
            let body = text.substring(from: start) + "\nx", ns = body as NSString
            blocks = MarkdownImageParser.literalRanges(in: body, includeInline: false)
                .filter { $0.length > 0 && [0x60, 0x7E].contains(ns.character(at: $0.location)) }
                .map { withoutLineAfter($0, in: ns) }
                .map { NSRange(location: $0.location + start, length: min($0.length, ns.length - 2 - $0.location)) }
        }
        return blocks.filter { $0.location <= NSMaxRange(lines) && lines.location <= NSMaxRange($0) }
    }

    /// Whether a line outside `blocks` has a fence after spaces or the markers of a list or quote.
    private static func hasNestedFence(in text: NSString, from start: Int, to end: Int, outside blocks: [NSRange]) -> Bool {
        for fence in ["```", "~~~"] {
            var blocks = blocks[...], position = start
            while position < end {
                let found = text.range(of: fence, options: .literal, range: NSRange(location: position, length: end - position))
                guard found.location != NSNotFound else { break }
                let line = text.lineRange(for: found)
                position = NSMaxRange(line)
                while let block = blocks.first, NSMaxRange(block) <= found.location { blocks.removeFirst() }
                if let block = blocks.first, NSLocationInRange(found.location, block) {
                    position = max(position, NSMaxRange(block))
                } else if found.location > line.location,
                          text.substring(with: NSRange(location: line.location, length: found.location - line.location))
                              .allSatisfy({ " \t>-+*.)".contains($0) || $0.isNumber }) {
                    return true
                }
            }
        }
        return false
    }

    /// The parser ends a block with its closing fence, or, when the list or quote around it ends
    /// first, with the line after it. That line can be empty, and then the range ends at its start.
    private static func withoutLineAfter(_ block: NSRange, in text: NSString) -> NSRange {
        let first = text.lineRange(for: NSRange(location: block.location, length: 0))
        let last = text.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
        guard last.location > first.location, NSMaxRange(last) < text.length else { return block }
        let container = text.substring(with: NSRange(location: first.location, length: block.location - first.location))
        let line = text.substring(with: last)
        let isInside: Bool
        if isQuoted(block, in: text) {
            isInside = line.first { $0 != " " } == ">"
        } else {
            let indent = container.prefix(while: \.isWhitespace).count
            let marker = container.dropFirst(indent).prefix { !$0.isWhitespace }.count
            isInside = marker == 0 || columns(of: line) > indent + marker
        }
        let fence = text.substring(with: first).dropFirst(container.count).prefix { $0 == "`" || $0 == "~" }
        let closing = line.drop { " \t>".contains($0) }
        if isInside, closing.hasPrefix(fence), closing.allSatisfy({ $0 == fence.first || $0.isWhitespace }) { return block }
        return NSRange(location: block.location, length: last.location - block.location)
    }

    /// Whether the outermost container of code is a quote, so that each of its lines starts with a marker.
    private static func isQuoted(_ code: NSRange, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: code.location, length: 0)).location
        return text.substring(with: NSRange(location: line, length: code.location - line)).first { $0 != " " } == ">"
    }

    /// Four columns in, as in indented code, a `#` or `>` is text and a heading or quote would not be
    /// drawn. A quote goes before the indentation there. List markers count at any depth: Indent
    /// writes four spaces in Text and Highlight.
    private static func paragraphParts(of line: String, choosing prefix: String) -> ParagraphLine {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let body = String(line.dropFirst(indent.count))
        let match = paragraphMarker.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count))
        let length = match?.range.length ?? 0
        let marker = String(body.prefix(length)), content = String(body.dropFirst(length))
        let kind: String
        if marker.first?.isNumber == true { kind = "1. " }
        else if marker.first == "#" { kind = String(marker.prefix { $0 == "#" }) + " " }
        else if marker.first == ">" { kind = "> " }
        else if marker.contains("[") { kind = "- [ ] " }
        else { kind = marker.isEmpty ? "" : "- " }
        if columns(of: indent) >= 4 {
            if prefix == "> " { return ParagraphLine(content: line, formats: .quote) }
            let isList = !["#", ">", nil].contains(marker.first)
            return isList ? ParagraphLine(indent: indent, kind: kind, content: content, marker: marker, formats: [.list, .quote])
                : ParagraphLine(indent: indent, content: body, formats: [.list, .quote])
        }
        // Another marker in place of the quote's would join the spaces of the code after it.
        return ParagraphLine(indent: indent, kind: kind, content: content, marker: marker,
                             formats: kind == "> " && columns(of: content) >= 4 ? .quote : .all)
    }

    /// The width of the white space that text starts with.
    private static func columns(of text: String) -> Int {
        var column = 0
        for character in text {
            if character == "\t" { column += 4 - column % 4 } else if character == " " { column += 1 } else { break }
        }
        return column
    }

    /// Turns an inline style on for everything selected, or off when all of it has the style.
    /// Each line and table cell gets its own delimiters: Markdown emphasis cannot cross a
    /// paragraph boundary. List and heading markers and edge white space stay outside them.
    /// Nil when nothing in the selection can take the style, as in a code block, and when the
    /// change would open a fence or the selection splits a character.
    public static func formattingInlineSelection(_ marker: String, in source: String,
                                                 selection: NSRange) -> Change? {
        guard selection.length > 0, isWholeCharacters(selection, in: source) else { return nil }
        return InlineSelection(source, selection: selection).toggling(marker)
    }

    /// Whether a range is in the text and neither end is inside a surrogate pair.
    static func isWholeCharacters(_ range: NSRange, in source: String) -> Bool {
        let text = source as NSString
        guard range.location >= 0, range.length >= 0, range.location <= text.length, range.length <= text.length - range.location else { return false }
        return [range.location, NSMaxRange(range)].allSatisfy {
            $0 == 0 || $0 == text.length || !(UTF16.isTrailSurrogate(text.character(at: $0)) && UTF16.isLeadSurrogate(text.character(at: $0 - 1)))
        }
    }

    static let paragraphMarker = try! NSRegularExpression(
        pattern: #"^(?:#{1,6}[ \t]+|>[ \t]?|(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\](?:[ \t]+|$))?)"#
    )
}
