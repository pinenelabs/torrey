import TorreySyntax

/// Extracts a plain-text title from the first line of Markdown source.
public enum MarkdownFirstLine {
    public static func text(in source: String) -> String {
        TorreySyntax.MarkdownFirstLine.text(in: source)
    }
}
