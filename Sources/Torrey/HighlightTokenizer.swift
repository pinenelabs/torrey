//
//  HighlightTokenizer.swift
//  Torrey
//

import TorreySyntax
import Foundation

/// Token types for Markdown syntax elements
nonisolated public enum TokenKind: Sendable {
    case h1, h2, h3, h4, h5, h6
    case bold, italic, boldItalic, strikethrough
    case codeInline, codeBlock
    case list, blockquote, link, wikiLink, autoLink, image
    case taskUnchecked, taskChecked
    case horizontalRule
    case tableHeader, tableSeparator, tableRow
    /// YAML (`---`) or TOML (`+++`) metadata block at the very start of the
    /// document, including its delimiter lines. No other tokens match inside.
    case frontmatter
    case footnoteReference, footnoteDefinition
}

/// Represents a Markdown syntax token with its range and type
nonisolated public struct Token: Sendable {
    public let range: NSRange
    public let kind: TokenKind
    /// Number of characters in the syntax prefix (e.g. "## " = 3) — used for concealment
    public internal(set) var prefixLength: Int = 0
    /// Nesting depth for blockquotes: 1 = `>`, 2 = `>>`, 3 = `>>>`, etc.
    public internal(set) var nestingLevel: Int = 1

    /// Creates a token in UTF-16 source coordinates.
    public init(range: NSRange, kind: TokenKind, prefixLength: Int = 0, nestingLevel: Int = 1) {
        self.range = range
        self.kind = kind
        self.prefixLength = prefixLength
        self.nestingLevel = nestingLevel
    }
}

extension Array where Element == Token {
    /// Ranges of `.codeBlock` tokens, in tokenizer emission order. Shared by
    /// both platforms' Highlight-mode decoration wiring (full-width code
    /// block background panels) so the derivation logic — and its
    /// correctness — lives in one testable place instead of being
    /// duplicated inline in each view controller.
    public var codeBlockRanges: [NSRange] {
        filter { $0.kind == .codeBlock }.map { $0.range }
    }

    /// The panels of `codeBlockRanges` in `text`, the raw Markdown these
    /// tokens came from (Highlight mode). Only a fence that never closes can
    /// end with a line terminator, and then at the end of the text: the empty
    /// line after it is the block's last line.
    public func codeBlockPanels(in text: String) -> [CodeBlockPanel] {
        let text = text as NSString
        return codeBlockRanges.map { range in
            let end = NSMaxRange(range)
            let endsWithEmptyLine = range.length > 0 && end == text.length
                && [0x0A, 0x0D].contains(text.character(at: end - 1))
            return CodeBlockPanel(range: range, endsWithEmptyLine: endsWithEmptyLine)
        }
    }
}

/// Lightweight tokenizer for extracting Markdown syntax tokens
nonisolated public final class HighlightTokenizer {

    // MARK: - Regular Expressions

    private let headingRegex: NSRegularExpression
    // In Render an empty title is already a formatted insertion point. Keep
    // the Highlight tokenizer's requirement for actual title text unchanged.
    var rendersParagraphMarkers = false
    private static let renderHeadingRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}(#{1,6})\h+(.*?)(?:\h+#+\h*)?$"#, options: .anchorsMatchLines
    )
    private static let renderQuoteRegex = try! NSRegularExpression(
        pattern: #"^ {0,3}((?:>[ \t]*)+)(.*)$"#, options: .anchorsMatchLines
    )
    private let boldItalicRegex: NSRegularExpression
    private let boldRegex: NSRegularExpression
    private let italicRegex: NSRegularExpression
    private let strikethroughRegex: NSRegularExpression
    private let codeInlineRegex: NSRegularExpression
    private let listRegex: NSRegularExpression
    private let blockquoteRegex: NSRegularExpression
    private let linkRegex: NSRegularExpression
    private let autoLinkRegex: NSRegularExpression
    private let angleBracketLinkRegex: NSRegularExpression
    private let taskUncheckedRegex: NSRegularExpression
    private let taskCheckedRegex: NSRegularExpression
    private let horizontalRuleRegex: NSRegularExpression

    // MARK: - Configuration

    /// Opt-in marker styling for footnote references and top-level definitions.
    public var recognizesFootnotes: Bool = false

    /// Opt-in recognition for `[[target]]` and `[[target|alias]]` wikilinks.
    public var recognizesWikiLinks: Bool = false

    /// Opt-in recognition for `![[filename]]`, `![[filename|width]]`, and `![[filename|alt]]` Obsidian embeds.
    public var recognizesObsidianEmbeds: Bool = false

    // MARK: - Initialization

    public init(recognizesWikiLinks: Bool = false, recognizesObsidianEmbeds: Bool = false, recognizesFootnotes: Bool = false) {
        self.recognizesFootnotes = recognizesFootnotes
        self.recognizesWikiLinks = recognizesWikiLinks
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        // Headings: # H1, ## H2, etc. (at start of line, optional closing # sequence)
        headingRegex = try! NSRegularExpression(pattern: "^(#{1,6})\\h+(.+?)(?:\\h+#+\\h*)?$", options: .anchorsMatchLines)

        // Bold+Italic: ***text*** or ___text___
        // Per CommonMark/GFM, underscore delimiters must not be inside a word —
        // opening _ must not be preceded by \w, closing _ must not be followed by \w.
        // Asterisks have no such restriction and can be used intra-word.
        boldItalicRegex = try! NSRegularExpression(pattern: "\\*\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*\\*|(?<!\\w)___(?=\\S)(.+?)(?<=\\S)___(?!\\w)", options: [])

        // Bold: **text** or __text__ (same word-boundary rule for underscores)
        boldRegex = try! NSRegularExpression(pattern: "\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*|(?<!\\w)__(?=\\S)(.+?)(?<=\\S)__(?!\\w)", options: [])

        // Italic: *text* or _text_ (but not ** or __)
        // Asterisks: not preceded/followed by * (avoids matching inside **)
        // Underscores: not preceded/followed by \w (CommonMark intra-word rule)
        italicRegex = try! NSRegularExpression(pattern: "(?<!\\*)\\*(?=[^\\s*])(.+?)(?<=[^\\s*])\\*(?!\\*)|(?<!\\w)_(?=[^\\s_])(.+?)(?<=[^\\s_])_(?!\\w)", options: [])

        // Strikethrough: ~~text~~ — negative lookbehind/lookahead prevents matching ~~~ tilde fences
        strikethroughRegex = try! NSRegularExpression(
            pattern: "(?<!~)~~(?!~)(?=\\S)(.+?)(?<=\\S)(?<!~)~~(?!~)",
            options: []
        )

        // Inline code: `code` or ``code with `backtick` `` — multi-backtick spans supported
        codeInlineRegex = try! NSRegularExpression(pattern: "(?<!`)(`+)(?!`)(.+?)(?<!`)\\1(?!`)", options: [])

        // Lists: - item or * item or + item or 1. item or 1) item (at start of line)
        // A marker ends on its own line; consuming line breaks puts the
        // source caret inside the replaced marker and maps it before the bullet.
        listRegex = try! NSRegularExpression(pattern: "^[ \\t]*([\\-\\*\\+]|\\d+[.)])[ \\t]+", options: .anchorsMatchLines)

        // Blockquote: one or more > markers (compact ">>", spaced "> >", or mixed)
        blockquoteRegex = try! NSRegularExpression(
            pattern: "^((?:>[ \\t]*)+)(.*)$",
            options: .anchorsMatchLines
        )

        // Links: [text](url) — (?<!!) prevents matching image syntax ![alt](url)
        linkRegex = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\]]+)\\]\\(([^\\)]+)\\)", options: [])

        // Auto-links: bare http/https/www URLs not already inside link/image syntax
        autoLinkRegex = try! NSRegularExpression(
            pattern: "(?:https?://|www\\.)[^\\s<>\"\\[\\]()'\\\\]+",
            options: []
        )

        // Angle-bracket autolinks: <https://url> or <user@example.com>
        angleBracketLinkRegex = try! NSRegularExpression(
            pattern: "<(https?://[^>\\s]+|[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)*)>",
            options: []
        )

        // Task lists: - [ ] unchecked or - [x] checked (at start of line), then
        // horizontal white space (`\h`: spaces and tabs, Unicode ones included)
        // or the end of the line. Like a list marker, a task marker ends on its
        // own line, so a bare `- [ ]` is a task without taking the line break.
        taskUncheckedRegex = try! NSRegularExpression(pattern: "^[ \\t]*[\\-\\*\\+] \\[ \\](?:\\h+|$)", options: .anchorsMatchLines)
        taskCheckedRegex = try! NSRegularExpression(pattern: "^[ \\t]*[\\-\\*\\+] \\[[xX]\\](?:\\h+|$)", options: .anchorsMatchLines)

        // Horizontal rules: ---, ***, ___, - - -, * * *, etc. (3+ characters with optional spaces)
        horizontalRuleRegex = try! NSRegularExpression(pattern: "^[ \\t]*([-*_])( ?\\1){2,}[ \\t]*$", options: .anchorsMatchLines)

    }

    // MARK: - Tokenization

    /// Extract tokens from the given text
    /// - Parameters:
    ///   - text: The full text to tokenize
    ///   - range: Optional range to limit tokenization (for performance)
    ///   - parsed: A parse of exactly `text` to reuse, so a caller that also
    ///     needs image references or literal ranges parses once. `nil` parses here.
    /// - Returns: Array of tokens found in the text
    public func tokens(in text: String, range: NSRange? = nil, recognizesFrontmatter: Bool = true,
                       recognizesWikiLinks: Bool? = nil, recognizesObsidianEmbeds: Bool? = nil,
                       parsed: MarkdownImageParser.ParsedSource? = nil) -> [Token] {
        var lineCrossings: [NSRange] = []
        return tokens(in: text, range: range, recognizesFrontmatter: recognizesFrontmatter,
                      recognizesWikiLinks: recognizesWikiLinks, recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                      parsed: parsed, lineCrossings: &lineCrossings)
    }

    /// `tokens(in:range:recognizesFrontmatter:parsed:)`, also collecting in
    /// `lineCrossings` every match that spans a line break, including matches
    /// a filter then rejects: only fenced code, headings, and links can.
    /// Every other pattern matches within one line, so text whose lines no
    /// such match touches tokenizes the same on its own.
    ///
    /// A rejected match consumes no text, so it never hides a later match of
    /// its pattern: the scan resumes past the excluded construct the match
    /// starts in (no pattern matches inside code, a literal, or frontmatter),
    /// or else just past the match's start (see `matches(of:in:range:excluding:noting:)`).
    public func tokens(in text: String, range: NSRange? = nil, recognizesFrontmatter: Bool = true,
                       recognizesWikiLinks: Bool? = nil, recognizesObsidianEmbeds: Bool? = nil,
                       parsed: MarkdownImageParser.ParsedSource? = nil,
                       lineCrossings: inout [NSRange], footnotes: MarkdownFootnotes? = nil) -> [Token] {
        guard !text.isEmpty else { return [] }
        let recognizesWikiLinks = recognizesWikiLinks ?? self.recognizesWikiLinks
        let recognizesObsidianEmbeds = recognizesObsidianEmbeds ?? self.recognizesObsidianEmbeds
        let nsText = text as NSString
        func noteLineCrossing(_ range: NSRange) {
            if nsText.rangeOfCharacter(from: .newlines, options: .literal, range: range).location != NSNotFound {
                lineCrossings.append(range)
            }
        }

        let searchRange = range ?? NSRange(location: 0, length: nsText.length)
        // Scans run on text ending where the range does, so a resumed scan
        // stops matching there just as the first one does.
        let scanned = NSMaxRange(searchRange) < nsText.length ? nsText.substring(to: NSMaxRange(searchRange)) : text
        func scan(_ regex: NSRegularExpression, _ kind: TokenKind, excluding exclusions: [Exclusion],
                  noting: (NSRange) -> Void = { _ in }) -> [Token] {
            matches(of: regex, in: scanned, range: searchRange, excluding: exclusions, noting: noting)
                .map { Token(range: $0.range, kind: kind) }
        }
        var tokens: [Token] = []

        // Frontmatter is anchored to the document start, so it is detected
        // against the full text even when tokenizing a subrange. Every other
        // pattern stays out of it (YAML lists, `---` thematic breaks,
        // `key: value` autolinks, etc.); the token itself is emitted at the end.
        let frontmatterToken = recognizesFrontmatter ? MarkdownFrontmatter.range(in: text).map { Token(range: $0, kind: .frontmatter) } : nil
        let parsed = parsed ?? MarkdownImageParser.ParsedSource(text)
        let literalRanges = parsed.literalRanges()
        let literals = RangeSearchIndex(literalRanges)
        let exactLiterals = Set(literalRanges)

        // What the final filter below drops, every scan already rejects:
        // matches in frontmatter, and matches starting inside a literal (code
        // or HTML) other than code spans and blocks the parse also found.
        let frontmatter = frontmatterToken.map { [Exclusion(RangeSearchIndex([$0.range]), excludesOverlap: true)] } ?? []
        let outside = [Exclusion(literals)] + frontmatter
        // Inline syntax cannot close inside a literal either: code spans and
        // HTML bind tighter than emphasis, links and autolinks (CommonMark).
        // In "a*b `c*d` e" the span keeps its `*` and nothing is emphasis; in
        // "[x `y](u)` z" the `]` is code and nothing is a link. These scans
        // also reject a match that runs into a literal and closes there.
        let inline = [Exclusion(literals, excludesClosingInside: true)] + frontmatter
        let inlineKeepingCode = [Exclusion(literals, excludesClosingInside: true, keeping: exactLiterals)] + frontmatter
        let inlineLinks = [Exclusion(literals, excludesClosingInside: true, closingGroups: [1])] + frontmatter

        // Code blocks first (highest priority — nothing else should match
        // inside them). Fences are found across the whole text even for a
        // subrange: an opening fence before the range, or the closing fence
        // after it, decides what the range holds, and an unclosed fence runs
        // to the end of the text (see `FencedCodeBlock`). The parse ends an
        // unclosed fence's literal before the text's final line terminator,
        // where its token ends after it, so that token is kept too.
        let codeLiterals = exactLiterals.union(Self.unclosedFenceTokenRanges(of: parsed.literalRanges(includeInline: false), in: nsText))
        let codeBlockTokens = fencedCodeBlocks(in: nsText, within: searchRange,
                                               excluding: [Exclusion(literals, keeping: codeLiterals)] + frontmatter,
                                               noting: noteLineCrossing)
        let codeBlockRanges = RangeSearchIndex(codeBlockTokens.map { $0.range })
        let codeBlocks = Exclusion(codeBlockRanges, excludesOverlap: true)
        tokens.append(contentsOf: codeBlockTokens)

        // Helper to filter out tokens that overlap with code blocks
        func excludingCodeBlocks(_ candidates: [Token]) -> [Token] {
            candidates.filter { !codeBlockRanges.intersects($0.range) }
        }

        // Images (extracted early so wikilinks and standard links can exclude them)
        let parsedImageRefs = parsed.references(recognizesFrontmatter: recognizesFrontmatter,
                                                recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            .filter { NSIntersectionRange($0.sourceRange, searchRange).length > 0 }
        let imageTokensList = parsedImageRefs.map { Token(range: $0.sourceRange, kind: .image) }
        let imageRanges = RangeSearchIndex(imageTokensList.map { $0.range })
        let images = Exclusion(imageRanges, excludesOverlap: true)
        let embedRangesList = recognizesObsidianEmbeds
            ? parsedImageRefs.filter { $0.syntax != .standard }.map(\.sourceRange)
            : []
        // Inline styling may wrap a whole embed (`*see ![[a.png]]*`) but cannot open
        // or close inside its filename (`![[photo_a_1.jpg]]` holds no emphasis).
        let embedExclusion = embedRangesList.isEmpty
            ? [] : [Exclusion(RangeSearchIndex(embedRangesList), excludesClosingInside: true)]

        // Opt-in wikilinks: scanned early so hidden target/delimiter spans can
        // keep emphasis and inline-code patterns from matching inside targets,
        // then emitted in link order below.
        let wikiLinkMatches = recognizesWikiLinks
            ? wikiLinks(in: scanned as NSString, range: searchRange, excluding: [codeBlocks, images] + inline)
            : []
        let wikiLinkTokensList = wikiLinkMatches.map { Token(range: $0.range, kind: .wikiLink) }
        let wikiLinksExclusion = wikiLinkMatches.isEmpty
            ? [] : [Exclusion(RangeSearchIndex(wikiLinkMatches.map(\.range)), excludesOverlap: true)]
        let wikiHiddenExclusion: [Exclusion] = {
            guard !wikiLinkMatches.isEmpty else { return [] }
            var hidden: [NSRange] = []
            hidden.reserveCapacity(wikiLinkMatches.count * 2)
            for match in wikiLinkMatches {
                let prefixLen = match.keptRange.location - match.range.location
                if prefixLen > 0 {
                    hidden.append(NSRange(location: match.range.location, length: prefixLen))
                }
                let suffixStart = NSMaxRange(match.keptRange)
                let suffixLen = NSMaxRange(match.range) - suffixStart
                if suffixLen > 0 {
                    hidden.append(NSRange(location: suffixStart, length: suffixLen))
                }
            }
            return [Exclusion(RangeSearchIndex(hidden), excludesClosingInside: true)]
        }()

        // Headings
        let headingMatches = matches(of: rendersParagraphMarkers ? Self.renderHeadingRegex : headingRegex, in: scanned, range: searchRange, excluding: [codeBlocks] + outside,
                                     noting: noteLineCrossing)
        tokens.append(contentsOf: headings(from: headingMatches, in: scanned))

        // Bold+Italic (extracted before bold/italic so overlaps can be filtered)
        let boldItalicTokens = scan(boldItalicRegex, .boldItalic, excluding: [codeBlocks] + embedExclusion + wikiHiddenExclusion + inline)
        tokens.append(contentsOf: boldItalicTokens)
        let boldItalics = Exclusion(RangeSearchIndex(boldItalicTokens.map { $0.range }), excludesOverlap: true)

        // Bold and italic (filtered against boldItalic)
        tokens.append(contentsOf: scan(boldRegex, .bold, excluding: [codeBlocks, boldItalics] + embedExclusion + wikiHiddenExclusion + inline))
        tokens.append(contentsOf: scan(italicRegex, .italic, excluding: [codeBlocks, boldItalics] + embedExclusion + wikiHiddenExclusion + inline))

        // Strikethrough
        tokens.append(contentsOf: scan(strikethroughRegex, .strikethrough, excluding: [codeBlocks] + embedExclusion + wikiHiddenExclusion + inline))

        // Inline code
        tokens.append(contentsOf: scan(codeInlineRegex, .codeInline, excluding: [codeBlocks] + embedExclusion + wikiHiddenExclusion + inlineKeepingCode))

        // Task lists (before generic lists so we can exclude overlaps)
        let taskUnchecked = scan(taskUncheckedRegex, .taskUnchecked, excluding: outside)
        let taskChecked = scan(taskCheckedRegex, .taskChecked, excluding: outside)
        let tasks = Exclusion(RangeSearchIndex((taskUnchecked + taskChecked).map { $0.range }), excludesOverlap: true)
        tokens.append(contentsOf: taskUnchecked)
        tokens.append(contentsOf: taskChecked)

        // Lists (skip lines that are task list items)
        tokens.append(contentsOf: scan(listRegex, .list, excluding: [tasks] + outside))

        // Blockquotes (custom extractor captures nesting level)
        let blockquoteMatches = matches(of: rendersParagraphMarkers ? Self.renderQuoteRegex : blockquoteRegex, in: scanned, range: searchRange, excluding: outside)
        tokens.append(contentsOf: blockquotes(from: blockquoteMatches, in: scanned))

        // Images and wikilinks
        tokens.append(contentsOf: imageTokensList)
        tokens.append(contentsOf: wikiLinkTokensList)

        // Links — filtered against code blocks, images, and wikilinks
        var linkTokensList = scan(linkRegex, .link, excluding: [codeBlocks, images] + wikiLinksExclusion + inlineLinks, noting: noteLineCrossing)
        // The pattern stops at a destination's first `)`. Where that may be early (a
        // parenthesis, a quoted title, a backslash escape or a `<…>` destination inside),
        // CommonMark's own span is the link.
        if linkTokensList.contains(where: { token in
            let destination = nsText.range(of: "](", options: .literal, range: token.range)
            guard destination.location != NSNotFound else { return false }
            let rest = NSRange(location: NSMaxRange(destination), length: NSMaxRange(token.range) - NSMaxRange(destination))
            return nsText.rangeOfCharacter(from: CharacterSet(charactersIn: "(\"'\\<"), options: .literal, range: rest).location != NSNotFound
        }) {
            let spans = Dictionary(parsed.links().filter { $0.kind == .inline }.map { ($0.range.location, $0.range) },
                                   uniquingKeysWith: { first, _ in first })
            linkTokensList = linkTokensList.map { token in
                guard let span = spans[token.range.location], NSMaxRange(span) > NSMaxRange(token.range),
                      NSMaxRange(span) <= nsText.length else { return token }
                noteLineCrossing(span)
                return Token(range: span, kind: .link)
            }
        }
        tokens.append(contentsOf: linkTokensList)
        let links = Exclusion(RangeSearchIndex(linkTokensList.map { $0.range }), excludesOverlap: true)

        // Angle-bracket autolinks: <url> and <email>, filtered against code blocks, links, images, and wikilinks
        let angleBracketTokens = scan(angleBracketLinkRegex, .autoLink, excluding: [codeBlocks, links, images] + wikiLinksExclusion + inline)
        tokens.append(contentsOf: angleBracketTokens)
        let angleBrackets = Exclusion(RangeSearchIndex(angleBracketTokens.map { $0.range }), excludesOverlap: true)

        // Auto-links: bare URLs, filtered against code blocks, links, images, wikilinks, and angle-bracket links
        tokens.append(contentsOf: scan(autoLinkRegex, .autoLink, excluding: [codeBlocks, links, images, angleBrackets] + wikiLinksExclusion + inline))

        // Horizontal rules
        tokens.append(contentsOf: scan(horizontalRuleRegex, .horizontalRule, excluding: [codeBlocks] + outside))

        // GFM tables (after horizontal rules so `---` separator rows don't double-match)
        tokens.append(contentsOf: excludingCodeBlocks(extractTables(from: text, in: searchRange)))

        // Frontmatter wins over everything it contains: drop any token that
        // intersects it, then emit the single frontmatter token itself.
        if let fm = frontmatterToken {
            tokens.removeAll { NSIntersectionRange($0.range, fm.range).length > 0 }
            if NSIntersectionRange(fm.range, searchRange).length > 0 {
                tokens.append(fm)
            }
        }

        // Footnotes own their markers even when CommonMark interprets them as
        // reference links. Resolution never changes Highlight marker styling.
        if recognizesFootnotes {
            let notes = footnotes ?? MarkdownFootnotes(text, parsed: parsed, recognizesFrontmatter: recognizesFrontmatter)
            let markerRanges = RangeSearchIndex(notes.markers.map(\.range))
            tokens.removeAll { [.link, .autoLink].contains($0.kind) && markerRanges.intersects($0.range) }
            tokens.append(contentsOf: notes.markers.filter { NSIntersectionRange($0.range, searchRange).length > 0 }.map {
                Token(range: $0.range, kind: $0.isDefinition ? .footnoteDefinition : .footnoteReference)
            })
        }
        // Image syntax is atomic: nested tokens must not strip its alt or destination.
        return tokens.filter { token in
            if literals.containsLocation(token.range.location) {
                switch token.kind {
                case .codeBlock: return codeLiterals.contains(token.range)
                case .codeInline: return exactLiterals.contains(token.range)
                default: return false
                }
            }
            return token.kind == .image || !imageRanges.contains(token.range)
        }
    }

    // MARK: - Private Helpers

    /// The matches of `regex` in `range` that every exclusion keeps, found as
    /// `matches(in:range:)` finds them, except that a rejected match consumes
    /// no text and so cannot hide a match overlapping it: the scan resumes
    /// where the rejecting exclusions say (`Exclusion.resumption(after:)`),
    /// or carries on when that is at or past the rejected match's end.
    /// `noting` sees every match, rejected ones included. `text` must end
    /// where `range` does.
    private func matches(of regex: NSRegularExpression, in text: String, range: NSRange, excluding exclusions: [Exclusion],
                         noting: (NSRange) -> Void = { _ in }) -> [NSTextCheckingResult] {
        var kept: [NSTextCheckingResult] = []
        var start = range.location
        // A resumed scan continues the first: look-behind sees the text
        // before it and `^` matches only at a line start, as they would had
        // the first scan carried on (at the end, the text's end stands in for
        // the range's).
        var options: NSRegularExpression.MatchingOptions = []
        while start < NSMaxRange(range) {
            var resumption: Int?
            regex.enumerateMatches(in: text, options: options, range: NSRange(location: start, length: NSMaxRange(range) - start)) { match, _, stop in
                guard let match else { return }
                noting(match.range)
                var resume: Int?
                for exclusion in exclusions {
                    if let location = exclusion.resumption(after: match) { resume = max(resume ?? location, location) }
                }
                guard let resume else {
                    kept.append(match)
                    return
                }
                if resume < NSMaxRange(match.range) {
                    resumption = resume
                    stop.pointee = true
                }
            }
            guard let resumption else { break }
            start = resumption
            options = [.withTransparentBounds, .withoutAnchoringBounds]
        }
        return kept
    }

    /// `.codeBlock` tokens for the fenced code blocks of `text` that
    /// intersect `range`, found as `matches(of:in:range:excluding:noting:)`
    /// finds a pattern's matches: a block an exclusion rejects consumes no
    /// text, and the scan resumes where the exclusions say. The scan covers
    /// `text` from its start, since a block can open before `range`, and is
    /// linear in the length of the text it covers.
    private func fencedCodeBlocks(in text: NSString, within range: NSRange, excluding exclusions: [Exclusion],
                                  noting: (NSRange) -> Void) -> [Token] {
        var scanner = LineScanner(text)
        var tokens: [Token] = []
        var lineStart = 0
        while lineStart < scanner.length, lineStart < NSMaxRange(range) {
            guard let block = FencedCodeBlock(openingAt: lineStart, scanner: &scanner) else {
                lineStart = scanner.line(at: lineStart).next
                continue
            }
            let end = NSMaxRange(block.range)
            let inRange = NSIntersectionRange(block.range, range).length > 0
            if inRange { noting(block.range) }
            var resume: Int?
            for exclusion in exclusions {
                if let location = exclusion.resumption(after: block.range) { resume = max(resume ?? location, location) }
            }
            if let resume {
                lineStart = scanner.lineStart(atOrAfter: min(resume, end))
            } else {
                if inRange { tokens.append(Token(range: block.range, kind: .codeBlock)) }
                lineStart = scanner.lineStart(atOrAfter: end)
            }
        }
        return tokens
    }

    /// The `.codeBlock` token range of each block literal that ends one line
    /// terminator before the end of `text`, which is how the parse ends a
    /// fence that never closes: the token runs on over that terminator.
    private static func unclosedFenceTokenRanges(of blockLiterals: [NSRange], in text: NSString) -> Set<NSRange> {
        var ranges = Set<NSRange>()
        for literal in blockLiterals {
            let end = NSMaxRange(literal)
            let terminator: Int
            switch text.length - end {
            case 1 where [0x0A, 0x0D].contains(text.character(at: end)): terminator = 1
            case 2 where text.character(at: end) == 0x0D && text.character(at: end + 1) == 0x0A: terminator = 2
            default: continue
            }
            ranges.insert(NSRange(location: literal.location, length: literal.length + terminator))
        }
        return ranges
    }

    /// Heading tokens for `headingRegex` matches in `text`.
    private func headings(from matches: [NSTextCheckingResult], in text: String) -> [Token] {
        var tokens: [Token] = []

        for match in matches {
            guard match.numberOfRanges >= 2 else { continue }
            let hashRange = match.range(at: 1)
            let hashCount = (text as NSString).substring(with: hashRange).count

            let kind: TokenKind
            switch hashCount {
            case 1: kind = .h1
            case 2: kind = .h2
            case 3: kind = .h3
            case 4: kind = .h4
            case 5: kind = .h5
            case 6: kind = .h6
            default: continue
            }

            // Prefix = everything before the content capture group (group 2)
            let contentRange = match.range(at: 2)
            let prefixLen = contentRange.location - hashRange.location
            // Keep any indentation outside the syntax removed by Render.
            let range = NSRange(location: hashRange.location, length: NSMaxRange(match.range) - hashRange.location)
            tokens.append(Token(range: range, kind: kind, prefixLength: prefixLen))
        }

        return tokens
    }

    /// Extract GFM table tokens (header, separator, and data rows) from `text`.
    ///
    /// A table is detected by finding lines that match the separator pattern
    /// (`| --- | --- |`), then walking up one line for the header and down
    /// for subsequent data rows. Each line becomes its own token so the
    /// styler can apply different colours per row type.
    private func extractTables(from text: String, in range: NSRange) -> [Token] {
        let ns = text as NSString
        var tokens: [Token] = []

        let separators = MarkdownTableLine.delimiterPattern.matches(in: text, options: [], range: range)
        var processedSepStarts = Set<Int>()

        for sep in separators {
            // Get the separator line's character boundaries (no newline in the token range)
            var sepLineStart = 0, sepLineEnd = 0, sepContentsEnd = 0
            ns.getLineStart(&sepLineStart, end: &sepLineEnd, contentsEnd: &sepContentsEnd,
                            for: NSRange(location: sep.range.location, length: 0))
            guard !processedSepStarts.contains(sepLineStart) else { continue }
            processedSepStarts.insert(sepLineStart)

            // Header: the line immediately before the separator (step back across the newline)
            if sepLineStart > 0 {
                var hStart = 0, hEnd = 0, hContentsEnd = 0
                ns.getLineStart(&hStart, end: &hEnd, contentsEnd: &hContentsEnd,
                                for: NSRange(location: sepLineStart - 1, length: 0))
                let headerLine = ns.substring(with: NSRange(location: hStart, length: hEnd - hStart))
                if headerLine.contains("|") {
                    tokens.append(Token(range: NSRange(location: hStart, length: hContentsEnd - hStart),
                                        kind: .tableHeader))
                }
            }

            // Separator token (content only, no trailing newline)
            tokens.append(Token(range: NSRange(location: sepLineStart, length: sepContentsEnd - sepLineStart),
                                kind: .tableSeparator))

            // Data rows: lines after the separator that still look like table rows
            var nextStart = sepLineEnd  // advance past the newline
            while nextStart < range.location + range.length {
                var rowStart = 0, rowEnd = 0, rowContentsEnd = 0
                ns.getLineStart(&rowStart, end: &rowEnd, contentsEnd: &rowContentsEnd,
                                for: NSRange(location: nextStart, length: 0))
                let rowLine = ns.substring(with: NSRange(location: rowStart, length: rowEnd - rowStart))
                guard rowLine.contains("|") else { break }
                tokens.append(Token(range: NSRange(location: rowStart, length: rowContentsEnd - rowStart),
                                    kind: .tableRow))
                guard rowEnd > nextStart else { break }  // safety: avoid infinite loop
                nextStart = rowEnd
            }
        }

        return tokens
    }

    /// Blockquote tokens for `blockquoteRegex` matches in `text`, capturing
    /// nesting level from the `>+` prefix chain.
    private func blockquotes(from matches: [NSTextCheckingResult], in text: String) -> [Token] {
        matches.compactMap { match -> Token? in
            guard match.numberOfRanges >= 2 else { return nil }
            let prefixStr = (text as NSString).substring(with: match.range(at: 1))
            let nestingLevel = prefixStr.filter { $0 == ">" }.count
            let prefixLength = match.range(at: 1).length
            let start = match.range(at: 1).location
            return Token(range: NSRange(location: start, length: NSMaxRange(match.range) - start), kind: .blockquote,
                         prefixLength: prefixLength, nestingLevel: nestingLevel)
        }
    }

    /// Valid single-line `[[...]]` wikilinks in `range` of `text` kept by `exclusions`.
    private func wikiLinks(in text: NSString, range: NSRange, excluding exclusions: [Exclusion]) -> [MarkdownWikiLink] {
        var kept: [MarkdownWikiLink] = []
        let endLimit = min(NSMaxRange(range), text.length)
        var cursor = max(0, range.location)
        while cursor + 4 < endLimit {
            let found = text.range(of: "[[", options: .literal, range: NSRange(location: cursor, length: endLimit - cursor))
            guard found.location != NSNotFound else { break }
            let open = found.location

            var skipTo: Int?
            for exclusion in exclusions {
                if let end = exclusion.ranges.end(containing: open) {
                    skipTo = max(skipTo ?? end, end)
                }
            }
            if let skipTo, skipTo > open {
                cursor = skipTo
                continue
            }

            switch MarkdownWikiLink.parseCandidate(in: text, at: open, limit: endLimit) {
            case .rejected(let next):
                cursor = max(open + 1, next)
            case .matched(let link):
                var resume: Int?
                for exclusion in exclusions {
                    if let location = exclusion.resumption(after: link.range) {
                        resume = max(resume ?? location, location)
                    }
                }
                if let resume {
                    cursor = max(resume, NSMaxRange(link.range))
                } else {
                    kept.append(link)
                    cursor = NSMaxRange(link.range)
                }
            }
        }
        return kept
    }
}

/// Ranges a pattern's matches must stay out of, and where its scan resumes
/// after a match that does not.
nonisolated private struct Exclusion {
    let ranges: RangeSearchIndex
    /// Whether a match running into a range from before it is rejected too,
    /// not only one starting inside it.
    let excludesOverlap: Bool
    /// Whether a match from before a range that closes inside it is rejected
    /// too: its last character, or the one after a group in `closingGroups`
    /// (a link text's `]`), lies in the range. One around a whole range is kept.
    let excludesClosingInside: Bool
    let closingGroups: [Int]
    /// Matches spanning exactly one of these are kept wherever they start
    /// (code spans and blocks the parse also found).
    let kept: Set<NSRange>

    init(_ ranges: RangeSearchIndex, excludesOverlap: Bool = false, excludesClosingInside: Bool = false,
         closingGroups: [Int] = [], keeping kept: Set<NSRange> = []) {
        self.ranges = ranges
        self.excludesOverlap = excludesOverlap
        self.excludesClosingInside = excludesClosingInside
        self.closingGroups = closingGroups
        self.kept = kept
    }

    /// Where a scan resumes after `match`, or nil when this keeps it: past
    /// the ranges containing its start, since nothing matches inside one,
    /// or else just past its start.
    func resumption(after match: NSTextCheckingResult) -> Int? {
        resumption(after: match.range, closer: { match.range(at: $0) })
    }

    /// `resumption(after:)` for a match with no groups but its whole `range`.
    func resumption(after range: NSRange) -> Int? {
        resumption(after: range, closer: { _ in NSRange(location: NSNotFound, length: 0) })
    }

    private func resumption(after range: NSRange, closer group: (Int) -> NSRange) -> Int? {
        if let end = ranges.end(containing: range.location) {
            return kept.contains(range) ? nil : end
        }
        if excludesOverlap && ranges.intersects(range) { return range.location + 1 }
        // Its start is in no range, so a range holding one of its closers starts after it.
        if excludesClosingInside, range.length > 0 {
            if ranges.containsLocation(NSMaxRange(range) - 1) { return range.location + 1 }
            for closingGroup in closingGroups {
                let text = group(closingGroup)
                if text.location != NSNotFound, ranges.containsLocation(NSMaxRange(text)) { return range.location + 1 }
            }
        }
        return nil
    }
}

// MARK: - Range Search

/// Overlap and containment queries against a fixed set of ranges in
/// O(log n) each, so filtering every token against every code block, link,
/// or literal range stays linear in the document. The ranges may arrive in
/// any order and may overlap: sorted by location, the ranges starting at or
/// before a point form a prefix, and a running maximum of their ends says
/// how far that prefix reaches.
nonisolated struct RangeSearchIndex {
    private let locations: [Int]
    /// Furthest end among the first `i + 1` ranges by location.
    private let reach: [Int]
    /// The same, counting only non-empty ranges (`Int.min` before the first).
    private let nonEmptyReach: [Int]

    init(_ ranges: [NSRange]) {
        let sorted = ranges.sorted { $0.location < $1.location }
        locations = sorted.map(\.location)
        var reach: [Int] = [], nonEmptyReach: [Int] = []
        reach.reserveCapacity(sorted.count)
        nonEmptyReach.reserveCapacity(sorted.count)
        var furthest = Int.min, furthestNonEmpty = Int.min
        for range in sorted {
            furthest = max(furthest, NSMaxRange(range))
            if range.length > 0 { furthestNonEmpty = max(furthestNonEmpty, NSMaxRange(range)) }
            reach.append(furthest)
            nonEmptyReach.append(furthestNonEmpty)
        }
        self.reach = reach
        self.nonEmptyReach = nonEmptyReach
    }

    /// Whether `NSIntersectionRange(range, r).length > 0` for some range `r`.
    func intersects(_ range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        let count = countOfLocations { $0 < NSMaxRange(range) }
        return count > 0 && nonEmptyReach[count - 1] > range.location
    }

    /// Whether `NSLocationInRange(location, r)` for some range `r`.
    func containsLocation(_ location: Int) -> Bool {
        let count = countOfLocations { $0 <= location }
        return count > 0 && reach[count - 1] > location
    }

    /// The furthest end among the ranges containing `location`, or nil when
    /// none does.
    func end(containing location: Int) -> Int? {
        let count = countOfLocations { $0 <= location }
        return count > 0 && reach[count - 1] > location ? reach[count - 1] : nil
    }

    /// Whether some range `r` spans all of `range`: `r.location <= range.location`
    /// and `NSMaxRange(r) >= NSMaxRange(range)`.
    func contains(_ range: NSRange) -> Bool {
        let count = countOfLocations { $0 <= range.location }
        return count > 0 && reach[count - 1] >= NSMaxRange(range)
    }

    /// The length of the prefix of `locations` satisfying `isBefore`, which
    /// must hold for a prefix of the sorted locations and fail for the rest.
    private func countOfLocations(where isBefore: (Int) -> Bool) -> Int {
        var low = 0, high = locations.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(locations[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

// MARK: - TokenKind Heading Helpers

extension TokenKind {
    /// Whether this token kind represents a heading (H1–H6).
    public var isHeading: Bool {
        switch self {
        case .h1, .h2, .h3, .h4, .h5, .h6: return true
        default: return false
        }
    }

    /// The heading level (1–6), or 0 for non-heading kinds.
    public var headingLevel: Int {
        switch self {
        case .h1: return 1
        case .h2: return 2
        case .h3: return 3
        case .h4: return 4
        case .h5: return 5
        case .h6: return 6
        default:  return 0
        }
    }
}

