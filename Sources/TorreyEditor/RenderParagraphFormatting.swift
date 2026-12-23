import Foundation
import Torrey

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
            let bodies = parts.map { paragraphParts(of: $0.body) }
            let (isBlank, remove) = paragraphState(of: bodies, for: prefix)
            var number = 0
            lines = zip(bodies, isBlank).map { body, isBlank in
                if isBlank, remove || prefix != "> " { return body.indent + body.content }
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
    static func paragraphState(of lines: [(indent: String, kind: String, content: String, marker: String)],
                               for prefix: String) -> (isBlank: [Bool], removes: Bool) {
        let isBlank = lines.map {
            $0.content.allSatisfy(\.isWhitespace) && ($0.kind.isEmpty || ($0.kind == "> " && prefix != "> "))
        }
        // Alone, an empty line still takes a marker to start a paragraph with.
        guard isBlank.contains(false) else { return (isBlank.map { _ in false }, lines.allSatisfy { $0.kind == prefix }) }
        return (isBlank, zip(lines, isBlank).allSatisfy { $1 || $0.kind == prefix })
    }

    /// A line's indentation, its paragraph marker, that marker's canonical prefix
    /// (as in `ParagraphFormat.prefix`, or empty) and the content after it.
    static func paragraphParts(of line: String) -> (indent: String, kind: String, content: String, marker: String) {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let body = String(line.dropFirst(indent.count))
        let match = paragraphMarker.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count))
        let length = match?.range.length ?? 0
        let marker = String(body.prefix(length))
        let kind: String
        if marker.first?.isNumber == true { kind = "1. " }
        else if marker.first == "#" { kind = String(marker.prefix { $0 == "#" }) + " " }
        else if marker.first == ">" { kind = "> " }
        else if marker.contains("[") { kind = "- [ ] " }
        else { kind = marker.isEmpty ? "" : "- " }
        return (indent: indent, kind: kind, content: String(body.dropFirst(length)), marker: marker)
    }

    /// Turns an inline style on for everything selected, or off when all of it has the style.
    /// Each line and table cell gets its own delimiters: Markdown emphasis cannot cross a
    /// paragraph boundary. List and heading markers and edge white space stay outside them.
    /// Nil when nothing in the selection can take the style, as in a code block.
    public static func formattingInlineSelection(_ marker: String, in source: String,
                                                 selection: NSRange) -> Change? {
        guard selection.length > 0 else { return nil }
        return InlineSelection(source, selection: selection).toggling(marker)
    }

    static let paragraphMarker = try! NSRegularExpression(
        pattern: #"^(?:#{1,6}[ \t]+|>[ \t]?|(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\](?:[ \t]+|$))?)"#
    )
}
