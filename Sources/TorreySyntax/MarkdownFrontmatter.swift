import Foundation

/// Optional YAML/TOML frontmatter extension. Consumers rendering a Markdown body
/// whose metadata has already been removed can disable it throughout parsing.
public enum MarkdownFrontmatter {
    /// Opening delimiter through closing delimiter, excluding its final newline.
    public static func range(in source: String) -> NSRange? {
        guard let first = source.unicodeScalars.first,
              first == "-" || first == "+" || CharacterSet.whitespaces.contains(first) else { return nil }
        let ns = source as NSString
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: 0, length: 0))
        let opening = ns.substring(to: contentsEnd)
        let delimiter = opening.trimmingCharacters(in: .whitespaces)
        guard delimiter == "---" || delimiter == "+++" else { return nil }
        let indentation = opening.prefix { $0.isWhitespace }
        var offset = end
        while offset < ns.length {
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
            if line.prefix(while: { $0.isWhitespace }) == indentation,
               line.trimmingCharacters(in: .whitespaces) == delimiter {
                return NSRange(location: 0, length: contentsEnd)
            }
            offset = end
        }
        return nil
    }
}
