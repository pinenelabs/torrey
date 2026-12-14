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
            let bodies = parts.map { part in
                let indent = String(part.body.prefix { $0 == " " || $0 == "\t" })
                let body = String(part.body.dropFirst(indent.count))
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
            let remove = bodies.allSatisfy { $0.kind == prefix }
            lines = bodies.enumerated().map { index, body in
                let marker: String
                if remove { marker = "" }
                else if prefix == "1. " { marker = "\(index + 1). " }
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
            return fencedBlock(in: source, selection: selection)
        }
        let replacement = zip(lines, parts).map { $0 + $1.ending }.joined()
        let edit = Change(range: range, replacement: replacement)
        return Change(range: range, replacement: replacement,
                      selectionAfter: selectionAfterLinePrefix(edit, in: source, selection: selection))
    }

    /// Apply inline syntax separately to the visible content on each source
    /// line. Markdown emphasis cannot span a paragraph boundary in Render.
    /// Leave list/heading markers and edge whitespace outside the delimiters.
    public static func formattingInlineSelection(_ marker: String, in source: String,
                                                 selection: NSRange) -> Change? {
        guard selection.length > 0 else { return nil }
        let range = selectedLineRange(in: source, selection: selection)
        let parts = lineParts((source as NSString).substring(with: range))
        var lineStart = range.location
        var replacement = ""
        var retained: NSRange?
        for part in parts {
            let line = part.body as NSString
            defer { lineStart += line.length + part.ending.utf16.count }
            let indent = part.body.prefix { $0 == " " || $0 == "\t" }.count
            let prefix = paragraphMarker.firstMatch(in: part.body, options: .withTransparentBounds,
                range: NSRange(location: indent, length: line.length - indent))?.range.length ?? 0
            let content = NSRange(location: lineStart + indent + prefix, length: line.length - indent - prefix)
            let intersection = NSIntersectionRange(selection, content)
            guard intersection.length > 0 else {
                replacement += part.body + part.ending
                continue
            }
            var local = NSRange(location: intersection.location - lineStart, length: intersection.length)
            let selected = line.substring(with: local)
            let trimmed = selected.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                replacement += part.body + part.ending
                continue
            }
            local = line.range(of: trimmed, options: .literal, range: local)
            // The source mapping excludes the opening syntax at the start
            // of the selection and the closing syntax at its end. A span on
            // the first or last of several lines can therefore own only one.
            if parts.count > 1 {
                let size = marker.utf16.count
                if trimmed.hasSuffix(marker), !trimmed.hasPrefix(marker), local.location >= size,
                   line.substring(with: NSRange(location: local.location - size, length: size)) == marker {
                    local.location -= size
                    local.length += size
                } else if trimmed.hasPrefix(marker), !trimmed.hasSuffix(marker), NSMaxRange(local) + size <= line.length,
                          line.substring(with: NSRange(location: NSMaxRange(local), length: size)) == marker {
                    local.length += size
                }
            }
            let action = inlineAction(marker, in: part.body, selection: local)
            let updated = line.replacingCharacters(in: action.replaceRange, with: action.replacement)
            // Use the same rule as Return, including up to three leading
            // spaces. Exposing a literal fence would capture subsequent lines.
            if marker == "`", isInsideFence(updated, at: updated.utf16.count) { return nil }
            var kept = action.selectionAfter
            kept.location += range.location + replacement.utf16.count
            retained = retained.map { NSUnionRange($0, kept) } ?? kept
            replacement += updated + part.ending
        }
        guard let retained else { return nil }
        return Change(range: range, replacement: replacement, selectionAfter: retained)
    }

    private static func inlineAction(_ marker: String, in text: String, selection: NSRange) -> InputRules.WrapperAction {
        if marker == "`", text.contains("`") {
            // The visible selection may itself consist of backticks. Match
            // the real enclosing span before interpreting any as delimiters.
            let line = text as NSString
            for token in HighlightTokenizer().tokens(in: text) where token.kind == .codeInline {
                let span = token.range
                guard NSIntersectionRange(span, selection) == selection else { continue }
                let width = SyntaxStripper.inlineCodeDelimiterWidth(line.substring(with: span))
                let body = NSRange(location: span.location + width, length: span.length - 2 * width)
                let selected = NSIntersectionRange(body, selection)
                guard selected.length > 0 else { continue }
                let literal = line.substring(with: body)
                return .init(replaceRange: span, replacement: literal,
                             selectionAfter: NSRange(location: selected.location - width, length: selected.length))
            }
            let literal = line.substring(with: selection)
            let opening = RenderInlineTyping.codeOpening(for: literal[...])
            return .init(replaceRange: selection, replacement: opening + literal + String(opening.reversed()),
                         selectionAfter: NSRange(location: selection.location + opening.utf16.count,
                                                 length: selection.length))
        }
        // A single star taken from **bold** would remove bold when the user
        // adds italic. Match the visible word even when the selection includes
        // one or both delimiters at a paragraph boundary.
        if marker == "*", text.contains("**") {
            let line = text as NSString
            for span in boldSpan.matches(in: text, range: NSRange(location: 0, length: line.length)) {
                let word = span.range(at: 1)
                guard NSIntersectionRange(span.range, selection) == selection,
                      NSIntersectionRange(word, selection) == word else { continue }
                return .init(replaceRange: word, replacement: "*" + line.substring(with: word) + "*",
                             selectionAfter: NSRange(location: word.location + 1, length: word.length))
            }
        }
        return InputRules.toggleWrapper(marker, in: text, selection: selection)
    }

    private static let boldSpan = try! NSRegularExpression(pattern: #"(?<!\*)\*\*([^*]+)\*\*(?!\*)"#)

    private static let paragraphMarker = try! NSRegularExpression(
        pattern: #"^(?:#{1,6}[ \t]+|>[ \t]?|(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\](?:[ \t]+|$))?)"#
    )
}
