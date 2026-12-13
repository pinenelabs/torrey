#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import TorreySyntax

/// How Render presents a recognized YAML or TOML metadata block.
public enum FrontmatterPresentation: Sendable {
    /// Preserve the renderer's plain, dimmed source presentation.
    case source
    /// Distinguish metadata fields and draw rules along the delimiter lines.
    case expanded
    /// Show the Markdown body beginning immediately after the closing delimiter line.
    case collapsed
}

extension MarkdownFrontmatter {
    /// The source prefix occupied by metadata, including the closing line's terminator if present.
    public static func prefixRange(in source: String) -> NSRange? {
        guard let block = range(in: source) else { return nil }
        return (source as NSString).lineRange(for: block)
    }

    /// The delimiter under a caret, including a caret just after its last character.
    /// A focused delimiter can show its literal text while the other stays a rule.
    public static func editingDelimiter(in source: String, at position: Int, prefix: NSRange?) -> NSRange? {
        guard let prefix, position >= prefix.location, position <= NSMaxRange(prefix) else { return nil }
        return delimiterRanges(in: source as NSString, block: prefix).first {
            position >= $0.location && position <= NSMaxRange($0)
        }
    }

    /// Literal metadata text under a caret. Editors can show punctuation on this
    /// line without reparsing all the values during selection changes.
    public static func editingLine(in source: String, at position: Int, prefix: NSRange?) -> NSRange? {
        guard let prefix, position >= prefix.location, position <= NSMaxRange(prefix) else { return nil }
        let text = source as NSString
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
        guard start < NSMaxRange(prefix), contentsEnd > start else { return nil }
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// The recognized block can include its final line break. Neither rule covers a terminator.
    static func delimiterRanges(in source: NSString, block: NSRange) -> [NSRange] {
        guard block.length > 0, block.location >= 0, NSMaxRange(block) <= source.length else { return [] }
        return [block.location, NSMaxRange(block) - 1].map { offset in
            var start = 0, contentsEnd = 0
            source.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            return NSRange(location: start, length: contentsEnd - start)
        }
    }

    /// The part of a raw editing block that belongs to the visible Markdown body.
    public static func bodyEditingBlock(_ block: NSRange?, after prefix: NSRange?) -> NSRange? {
        guard let block, let prefix else { return block }
        let start = max(block.location, NSMaxRange(prefix))
        let end = NSMaxRange(block)
        guard start < end else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// A first body insertion at an unterminated closing delimiter needs a separating newline.
    public static func needsBodySeparator(in source: String, after prefix: NSRange?) -> Bool {
        guard let prefix, NSMaxRange(prefix) == (source as NSString).length else { return false }
        return source.last?.isNewline == false
    }
}

extension MarkdownImageParser.ParsedSource {
    /// Parse only the body, then report every answer in document coordinates. Markdown-like
    /// text in a YAML scalar (for example an unclosed code fence) cannot consume body syntax.
    public convenience init(_ source: String, skipping prefix: NSRange) {
        let start = NSMaxRange(prefix)
        let body = MarkdownImageParser.ParsedSource((source as NSString).substring(from: start))
        func shifted(_ range: NSRange) -> NSRange {
            NSRange(location: start + range.location, length: range.length)
        }
        // Both embed settings: a caller recognizing `![[…]]` asks for embeds and photo
        // blocks of the body alone.
        var references: [Bool: [MarkdownImageReference]] = [:], photoBlocks: [Bool: [NSRange]] = [:]
        for embeds in [false, true] {
            references[embeds] = body.references(recognizesFrontmatter: false, recognizesObsidianEmbeds: embeds).map { $0.shifted(by: start) }
            photoBlocks[embeds] = body.photoBlocks(recognizesFrontmatter: false, recognizesObsidianEmbeds: embeds).map(shifted)
        }
        self.init(source, literalRanges: body.literalRanges().map(shifted),
                  blockLiteralRanges: body.literalRanges(includeInline: false).map(shifted),
                  referencesByEmbeds: references, photoBlocksByEmbeds: photoBlocks, bodyStart: start, bodyParse: body)
    }
}

/// Applies attributes only. Every delimiter, comment, quoted value, indentation and line break
/// stays in the text storage, so the same UTF-16 positions are editable and selectable.
enum FrontmatterStyling {
    // A mapping key, optionally following a sequence marker. The colon must be an
    // actual YAML separator (a colon inside a quoted key or a URL is literal).
    private static let yamlKey = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:-[ \t]+)?((?:"(?:[^"\\]|\\.)*"|'(?:[^']|'')*')[ \t]*|[\p{L}\p{N}_][\p{L}\p{N} _.\-/]*):(?=[ \t]|$)"#
    )
    private static let tomlKey = try! NSRegularExpression(
        pattern: #"^[ \t]*((?:"(?:[^"\\]|\\.)*"|'[^']*'|[A-Za-z0-9_\-]+)(?:[ \t]*\.[ \t]*(?:"(?:[^"\\]|\\.)*"|'[^']*'|[A-Za-z0-9_\-]+))*)(?=[ \t]*=)"#
    )

    static func apply(to text: NSMutableAttributedString, range: NSRange, keyFont: PlatformFont) {
        let source = text.string
        let ns = source as NSString
        let end = NSMaxRange(range)
        var offset = NSMaxRange(ns.lineRange(for: NSRange(location: range.location, length: 0)))
        let isTOML = ns.substring(with: NSRange(location: range.location, length: offset - range.location))
            .trimmingCharacters(in: .whitespacesAndNewlines) == "+++"
        var scalarIndent: Int?
        let keyAttributes: [NSAttributedString.Key: Any] = [.font: keyFont, .foregroundColor: PlatformColor.label]
        while offset < end {
            var lineEnd = 0, contentsEnd = 0
            ns.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            guard contentsEnd < end else { break } // Only metadata fields receive key/value styling.
            let line = NSRange(location: offset, length: contentsEnd - offset)
            if line.length > 0 {
                text.addAttribute(.foregroundColor, value: PlatformColor.secondaryLabel, range: line)
                let lineText = ns.substring(with: line)
                let key = isTOML ? tomlKeyRange(in: lineText) : yamlKeyRange(in: lineText, scalarIndent: &scalarIndent)
                if let key {
                    text.addAttributes(keyAttributes, range: NSRange(location: offset + key.location, length: key.length))
                }
            }
            offset = lineEnd
        }
    }

    private static func tomlKeyRange(in line: String) -> NSRange? {
        let whole = NSRange(location: 0, length: line.utf16.count)
        if let match = tomlKey.firstMatch(in: line, range: whole) { return match.range(at: 1) }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]") ? whole : nil
    }

    /// A YAML block scalar keeps all its indented continuation lines literal. Blank lines
    /// do not close it. The next nonblank line at the owner’s indent can start a new key.
    private static func yamlKeyRange(in line: String, scalarIndent: inout Int?) -> NSRange? {
        let ns = line as NSString
        let indent = line.prefix { $0 == " " || $0 == "\t" }.utf16.count
        guard indent < ns.length else { return nil }
        if let owner = scalarIndent, indent > owner { return nil }
        scalarIndent = nil

        if let match = yamlKey.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
            let key = match.range(at: 1)
            if opensScalar(ns.substring(from: NSMaxRange(match.range))) { scalarIndent = key.location }
            return key
        }
        // A block scalar may itself be a sequence item, e.g. `- >-`.
        let content = ns.substring(from: indent)
        if content.hasPrefix("- "), opensScalar(String(content.dropFirst())) { scalarIndent = indent }
        return nil
    }

    private static func opensScalar(_ value: String) -> Bool {
        let text = value.drop(while: { $0.isWhitespace })
        guard text.first == "|" || text.first == ">" else { return false }
        let rest = text.dropFirst().drop(while: { "+-123456789".contains($0) })
        if rest.isEmpty { return true }
        guard rest.first?.isWhitespace == true else { return false }
        let comment = rest.drop(while: { $0.isWhitespace })
        return comment.isEmpty || comment.first == "#"
    }
}
