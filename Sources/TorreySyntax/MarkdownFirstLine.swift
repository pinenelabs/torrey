import Foundation
import Markdown

/// Plain text from the first source line, without Markdown's structural markers.
public enum MarkdownFirstLine {
    /// Keeps authored text, code contents, and link/image labels; discards syntax.
    /// A blank line, thematic break, or opening code fence yields an empty title.
    public static func text(in source: String) -> String {
        var line = String(source.prefix { !$0.isNewline })
        if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        line = line.trimmingCharacters(in: .whitespaces)
        // The parser leaves task markers literal in some blockquote/list
        // combinations. Remove only an unescaped marker at a list item's start.
        line = line.replacingOccurrences(
            of: #"^((?:>[ \t]*)*(?:[-+*]|\d+[.)])[ \t]+)\[[ xX]\](?:[ \t]+|$)"#,
            with: "$1",
            options: .regularExpression
        )
        let document = Document(parsing: line, options: [.disableSmartOpts])
        return text(in: document).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func text(in markup: any Markup) -> String {
        if let text = markup as? Text { return text.string }
        if let code = markup as? InlineCode { return code.code }
        if let code = markup as? CodeBlock { return code.code }
        if markup is SoftBreak || markup is LineBreak { return " " }
        // Traverse containers rather than using their rendered representation:
        // list numbers, checkboxes, quote markers, tags, and image icons are not titles.
        return markup.children.map { text(in: $0) }.joined()
    }
}
