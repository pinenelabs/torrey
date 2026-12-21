//
//  MarkdownRenderer.swift
//  Torrey
//

import CoreText
import TorreySyntax
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Renders Markdown text with syntax stripped, using same styling as Highlight mode
///
/// Rendering may run on any thread. A renderer keeps state between and
/// during renders, so use each one from one thread at a time and give
/// concurrent renders their own; renderers share no mutable state and render
/// with no main-thread-only API. A `parsed` source may be shared across
/// threads. A `RenderResult` is the caller's once `render` returns: send it
/// to another thread rather than read it from two at once (its attributed
/// string holds fonts and attachments, which are not `Sendable`). On macOS,
/// set `appearance` to render off the main thread exactly as on it.
nonisolated public final class MarkdownRenderer {

    /// Creates a renderer with the default typography and theme.
    public init() {}

    /// A task list item mapping rendered checkbox position to original markdown range
    public struct TaskItem: Equatable, Sendable {
        public let checkboxRange: NSRange   // Range of ☐/☑ + surrounding chars in rendered text (tap target)
        public let originalRange: NSRange   // Range of the task prefix in original markdown (for toggling)
        public let isChecked: Bool

        /// Creates TaskItem metadata.
        public init(checkboxRange: NSRange, originalRange: NSRange, isChecked: Bool) {
            self.checkboxRange = checkboxRange
            self.originalRange = originalRange
            self.isChecked = isChecked
        }
    }

    /// A blockquote decoration bar with nesting level for multi-level rendering
    public struct BlockquoteBar: Sendable {
        public let range: NSRange
        public let nestingLevel: Int  // 1 = >, 2 = >>, 3 = >>>, etc.
    }

    /// Layout geometry for a GFM table (header + data rows).
    ///
    /// A table outside the raw editing block is laid out as an aligned
    /// **grid** when it fits `availableTableWidth`: each line is a tab before
    /// every cell, positioned by per-table paragraph tab stops, and the text
    /// view draws the box, header band and rules. Otherwise (too wide, the
    /// raw editing block, or a shape tab stops cannot show, such as a line
    /// without a leading pipe) it keeps the fallback display: inner pipes
    /// as dimmed separators, no tab stops.
    ///
    /// A table that could be a grid but is wider than `availableTableWidth`
    /// is **wrapped** instead (`wrapped` is set), unless one of
    /// `expandedTableRanges` reaches it (then it keeps the fallback display,
    /// so it can be edited as text). The whole table renders as one U+FFFC
    /// placeholder on its own line (`fullRange` and `headerRange` are that
    /// character; `rowRanges` is empty), whose line is exactly
    /// `wrapped.size.height` tall; the text view draws `wrapped` with its
    /// top-left corner at the placeholder's text segment top, x at offset 0,
    /// `wrapped.visibleWidth` wide. A wrapped table whose whole words do not
    /// fit is wider than that (`wrapped.isScrollable`): the text view keeps
    /// a horizontal offset for it and draws it scrolled (see `WrappedTableLayout.draw`).
    /// Every source offset of the table maps to the placeholder's start,
    /// except the table's end, which maps after it.
    ///
    /// Horizontal geometry is in tab-location space: 0 is the start of the
    /// line fragment, after the text container's `lineFragmentPadding`, so a
    /// view x is `textContainerOrigin.x + lineFragmentPadding + offset`
    /// (text segment frames from `enumerateTextSegments` already include the
    /// padding). A grid line has no indent, so its box starts at offset 0.
    public struct TableLayout: Sendable {
        /// How a grid column aligns its cells, from the delimiter row's colons.
        public enum ColumnAlignment: Sendable, Equatable {
            /// `:---` or `---` (no colons).
            case left
            /// `:---:`.
            case center
            /// `---:`.
            case right
        }

        /// The entire table in rendered text, header through last row.
        public let fullRange: NSRange
        /// The entire table in source text: the header line's start through
        /// the end of its last line's content (delimiter row included, no
        /// final line break).
        public let sourceRange: NSRange
        /// The header row in rendered text.
        public let headerRange: NSRange
        /// Each data row in rendered text; the delimiter row is not one (it renders as nothing).
        public let rowRanges: [NSRange]
        /// Whether the table is laid out as a grid. When false the remaining
        /// grid geometry is empty or zero and the table draws as before.
        public let isGrid: Bool
        /// Each grid column's alignment (the header follows it too); empty when not a grid.
        public let columnAlignments: [ColumnAlignment]
        /// The x offset of each interior column rule, left to right, in
        /// tab-location space; empty when not a grid.
        public let columnRuleOffsets: [CGFloat]
        /// The drawn table's width from its left edge (offset 0) in tab-location space (a wrapped table's `visibleWidth`); 0 when neither grid nor wrapped.
        public let tableWidth: CGFloat
        /// The width a grid of this table needs, whether or not it is one now:
        /// compare against a new available width with `changesLayout(atAvailableWidth:)`.
        /// Nil when the table cannot be a grid at any width (the raw editing
        /// block, or a shape the grid cannot show).
        public let requiredWidth: CGFloat?
        /// Space between a grid row's text and the rules above and below it:
        /// a row's cell spans its line's text bounds outset by this much.
        /// The rule between two rows sits where their cells meet. 0 when not a grid.
        public let rowVerticalPadding: CGFloat
        /// The header band's fill, or nil when `tableHeaderTintAlpha` is zero.
        /// Custom colors can remain adaptive to the drawing appearance.
        #if canImport(UIKit)
        public let headerTint: UIColor?
        #else
        public let headerTint: NSColor?
        #endif
        /// The wrapped grid this table is drawn as; nil unless wrapped (see above).
        public let wrapped: WrappedTableLayout?
        /// Whether the table renders as a wrapped grid placeholder.
        public var isWrapped: Bool { wrapped != nil }

        /// Whether rendering for `availableWidth` would switch this table
        /// between grid and wrapped or fallback display, or would lay out a
        /// wrapped table at a different width — the only width changes that
        /// need a new render. Nil means no limit.
        public func changesLayout(atAvailableWidth availableWidth: CGFloat?) -> Bool {
            guard let requiredWidth else { return false }
            let fits = MarkdownRenderer.tableFits(requiredWidth: requiredWidth, availableWidth: availableWidth)
            if let wrapped {
                guard !fits, let availableWidth else { return true }
                return abs(availableWidth - wrapped.availableWidth) > 0.5
            }
            return isGrid != fits
        }
    }

    public enum ImageRendering: Sendable {
        /// The existing linked image marker.
        case marker
        /// Preserve the authored image expression as visible text.
        case source
        /// One object-replacement character for a caller-provided attachment.
        case placeholder
    }

    public struct RenderedImage: Sendable {
        public let reference: MarkdownImageReference
        /// The image in the rendered text: its placeholder character for
        /// `.placeholder`, always within the text.
        public let range: NSRange
        public let rendering: ImageRendering
    }

    /// A link the renderer placed with a URL (standard, wikilink or autolink); a wikilink
    /// the resolver gave no URL is plain text and has no entry.
    public struct RenderedLink: Equatable, Sendable {
        /// The whole link in the source: CommonMark's span for a standard link (a
        /// destination with parentheses or a title included), the `[[…]]` or the autolink.
        public let sourceRange: NSRange
        /// Its text in the rendered string.
        public let renderedRange: NSRange
        /// `.link`, `.wikiLink` or `.autoLink`.
        public let kind: TokenKind
        /// The URL its `.link` attribute carries.
        public let url: URL
    }

    /// A marker wider than a checkbox sets the text column for its entire
    /// indentation level. Its rendered position lets a window detect removal.
    struct WideMarker: Sendable {
        let location: Int
        let width: CGFloat
    }

    /// Result of rendering Markdown text
    public struct RenderResult {
        var wideMarkers: [Int: WideMarker] = [:]
        public let attributedString: NSAttributedString
        public let codeBlockRanges: [NSRange]
        /// The lines each of `codeBlockRanges` paints its background behind,
        /// in the same order.
        public let codeBlockPanels: [CodeBlockPanel]
        public let blockquoteBars: [BlockquoteBar]
        /// Rendered delimiter ranges to paint as horizontal separators. Their source text
        /// remains in storage for selection, editing, copy, and accessibility.
        public let frontmatterRuleRanges: [NSRange]
        /// Tag labels in rendered coordinates. Hosts draw a rounded background behind each.
        public let frontmatterTagRanges: [NSRange]
        public let tableLayouts: [TableLayout]
        public let taskItems: [TaskItem]
        public let positionMap: PositionMap
        /// The images stripping placed, in source order; a placeholder image
        /// only with its placeholder in the text.
        public let images: [RenderedImage]
        /// The tokens of the source, in source coordinates (empty when not recorded).
        public let sourceTokens: [Token]
        /// Each source token in rendered coordinates after stripping, nil where
        /// stripping left it empty (empty when not recorded).
        public let renderedTokens: [Token?]
        /// Source line starts keyed by the first displayed position of each heading.
        /// A caret at that edge stays before the hashes when the heading becomes editable.
        public let headingSourceStarts: [Int: Int]
        /// The parse of the source that every image and literal query used.
        public let syntax: MarkdownImageParser.ParsedSource?
        /// Source ranges of tokenizer matches that span a line break, filtered or
        /// not (see `HighlightTokenizer.tokens(in:range:recognizesFrontmatter:parsed:lineCrossings:)`).
        public let lineCrossings: [NSRange]
        /// Every link placed in the text, in source order: one entry per link, even
        /// where adjacent links share a URL (and so one `.link` attribute run).
        public let links: [RenderedLink]

        /// Creates RenderResult metadata.
        public init(attributedString: NSAttributedString, codeBlockRanges: [NSRange], blockquoteBars: [BlockquoteBar], tableLayouts: [TableLayout], taskItems: [TaskItem], positionMap: PositionMap, images: [RenderedImage] = [],
                    sourceTokens: [Token] = [], renderedTokens: [Token?] = [], syntax: MarkdownImageParser.ParsedSource? = nil,
                    lineCrossings: [NSRange] = [], codeBlockPanels: [CodeBlockPanel]? = nil,
                    links: [RenderedLink] = [],
                    frontmatterRuleRanges: [NSRange] = [], frontmatterTagRanges: [NSRange] = []) {
            self.attributedString = attributedString
            self.codeBlockRanges = codeBlockRanges
            self.codeBlockPanels = codeBlockPanels ?? codeBlockRanges.map { CodeBlockPanel(range: $0) }
            self.blockquoteBars = blockquoteBars
            self.frontmatterRuleRanges = frontmatterRuleRanges
            self.frontmatterTagRanges = frontmatterTagRanges
            self.tableLayouts = tableLayouts
            self.taskItems = taskItems
            self.positionMap = positionMap
            self.images = images
            self.sourceTokens = sourceTokens
            self.renderedTokens = renderedTokens
            var headingStarts: [Int: Int] = [:]
            for (source, rendered) in zip(sourceTokens, renderedTokens) where source.kind.isHeading {
                if let rendered { headingStarts[rendered.range.location] = source.range.location }
            }
            self.headingSourceStarts = headingStarts
            self.syntax = syntax
            self.lineCrossings = lineCrossings
            self.links = links
        }
    }

    private let tokenizer: HighlightTokenizer = {
        let tokenizer = HighlightTokenizer()
        tokenizer.rendersParagraphMarkers = true
        return tokenizer
    }()
    private let styler = HighlightStyler()
    var effectiveCodeFontFamily: FontFamily { styler.effectiveCodeFontFamily }
    private let stripper = SyntaxStripper()
    private var checkboxImages: CheckboxImages?

    /// Base font size for body text. Set it before calling render().
    public var baseFontSize: CGFloat {
        get { styler.baseFontSize }
        set { styler.baseFontSize = newValue }
    }

    /// Pre-seeds the styler's cached monospace character width (measured on the main actor)
    /// so `@concurrent` background renders never call AppKit/UIKit text measurement off-main.
    public func setPrecomputedMonoCharWidth(_ width: CGFloat) {
        styler.setPrecomputedMonoCharWidth(width)
    }

    /// Line spacing in points. Passed through to the styler.
    public var lineSpacing: CGFloat {
        get { styler.lineSpacing }
        set { styler.lineSpacing = newValue }
    }

    /// Extra spacing below paragraphs.
    public var paragraphSpacing: CGFloat {
        get { styler.paragraphSpacing }
        set { styler.paragraphSpacing = newValue }
    }

    /// Omit the heading gap after a blank Markdown source line.
    public var collapseHeaderSpacingAfterBlankLine: Bool {
        get { styler.collapseHeaderSpacingAfterBlankLine }
        set { styler.collapseHeaderSpacingAfterBlankLine = newValue }
    }

    /// Extra spacing above headings, excluding document start.
    public var headerSpacing: CGFloat {
        get { styler.headerSpacing }
        set { styler.headerSpacing = newValue }
    }

    /// Font family. Passed through to the styler.
    public var fontFamily: FontFamily {
        get { styler.fontFamily }
        set { styler.fontFamily = newValue }
    }

    /// Monospace font family used for frontmatter. Passed through to the styler.
    public var monospaceFontFamily: FontFamily? {
        get { styler.monospaceFontFamily }
        set { styler.monospaceFontFamily = newValue }
    }

    /// Markdown theme. Passed through to the styler.
    public var style: any MarkdownStyle {
        get { styler.style }
        set { styler.style = newValue }
    }

    /// Whether to use varying font sizes for headings in Render mode.
    public var headerSizes: Bool = true

    /// Whether to join soft line breaks so paragraphs flow to the window width
    /// (CommonMark semantics). When `false`, every source line break survives
    /// into the rendered text, matching Text and Highlight modes. Skipping the
    /// join performs no substitution at all, so the `PositionMap`, token
    /// ranges, and decoration ranges stay valid either way.
    public var flowParagraphs: Bool = true

    /// Disable for body-only Markdown whose host already removed metadata.
    public var recognizesFrontmatter: Bool = true

    /// Previews can show footnotes without creating interactive links.
    public var linksFootnotes = true

    /// Enables native footnotes for hosts that opt in. Lists renderers leave this off.
    public var recognizesFootnotes = false {
        didSet { tokenizer.recognizesFootnotes = recognizesFootnotes }
    }

    /// Opt-in recognition for `[[target]]` and `[[target|alias]]` wikilinks.
    public var recognizesWikiLinks: Bool = false {
        didSet {
            tokenizer.recognizesWikiLinks = recognizesWikiLinks
            stripper.recognizesWikiLinks = recognizesWikiLinks
        }
    }

    /// Opt-in recognition for `![[filename]]`, `![[filename|width]]`, and `![[filename|alt]]` Obsidian embeds.
    public var recognizesObsidianEmbeds: Bool = false {
        didSet {
            tokenizer.recognizesObsidianEmbeds = recognizesObsidianEmbeds
            stripper.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        }
    }

    /// Optional resolver for standard Markdown links and opt-in wikilinks.
    public var linkResolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)?

    static let unresolvedUnderlineStyle = NSUnderlineStyle([.single, .patternDot]).rawValue

    /// Controls the display of metadata when `recognizesFrontmatter` is enabled.
    public var frontmatterPresentation: FrontmatterPresentation = .source

    /// The width tables may take, in tab-location space: the text
    /// container's width less twice its `lineFragmentPadding`. A table wider
    /// than this (less `tableWidthSlack`) keeps the fallback display instead
    /// of becoming a grid. Nil assumes every table fits.
    ///
    /// Set it before each render; when the width changes, render again only
    /// if some `TableLayout.changesLayout(atAvailableWidth:)` says so.
    public var availableTableWidth: CGFloat?

    /// Whether tables may be laid out as grids (see `TableLayout`). False
    /// keeps every table in the original display, delimiter row line
    /// included: Lists mode, which draws no table decorations, sets this.
    public var laysOutTableGrids: Bool = true

    /// Source ranges that keep a table from being wrapped: a table that
    /// would be wrapped (see `TableLayout`) and that one of these reaches
    /// keeps the fallback display, editable as text. A non-empty range
    /// reaches a table when they share a character; an empty range (a
    /// caret) when it lies anywhere from the table's first character
    /// through just after its last. Tables that fit (grids) are unaffected.
    ///
    /// Editors that hide the active block's syntax pass the caret's block
    /// (or selection) so a table expands while the caret is in it; pass
    /// the whole document to expand every wrapped table (while Find is shown).
    public var expandedTableRanges: [NSRange] = []

    #if os(macOS)
    /// The appearance `render` runs in, or `nil` for the calling thread's
    /// current drawing appearance (`NSAppearance.currentDrawing()`).
    ///
    /// A theme color given an alpha (a table header's tint, the dimmed `>` of
    /// a raw quote line) is resolved then, if it is a system color, into a
    /// fixed color for that appearance. Each thread has its own current
    /// appearance, so a render on another thread matches one on the main
    /// thread only when this is set to the appearance the main thread would
    /// use: `NSAppearance.currentDrawing()` read on the main thread.
    public var appearance: NSAppearance?
    #endif

    private let linkRegex = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\]]+)\\]\\(([^\\)]+)\\)")

    /// Optional link titles, removed in this order: `url "title"`, `url 'title'`, `url (title)`.
    /// Compiled once: an `NSRegularExpression` is immutable and safe to share across threads.
    private static let linkTitlePatterns = ["\\s+\"[^\"]*\"\\s*$", "\\s+'[^']*'\\s*$", "\\s+\\([^)]*\\)\\s*$"]
        .map { try! NSRegularExpression(pattern: $0) }

    /// Strip optional title and surrounding `<...>` from a link/image destination group: `url "title"` → `url`
    private func extractDestination(from urlGroup: String) -> String {
        // Remove optional quoted title: url "title", url 'title', url (title)
        var trimmed = urlGroup
        for pattern in Self.linkTitlePatterns {
            trimmed = pattern.stringByReplacingMatches(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length), withTemplate: "")
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        if (recognizesWikiLinks || linkResolver != nil),
           trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    /// An autolink's URL: the resolver's for what is written (without `<…>`), or, when it
    /// returns nil, the one the shown text names (an email gets `mailto:`, `www.` gets `https://`).
    private func autolinkResolution(written source: String, shown: String) -> MarkdownResolvedLink? {
        let written = source.hasPrefix("<") && source.hasSuffix(">") ? String(source.dropFirst().dropLast()) : source
        if let resolved = linkResolver?(.standard(destination: written)) { return resolved }
        let url: URL?
        if shown.contains("@") && !shown.contains("://") {
            url = URL(string: "mailto:\(shown)")
        } else if shown.hasPrefix("www.") {
            url = URL(string: "https://\(shown)")
        } else {
            url = URL(string: shown)
        }
        return url.map { MarkdownResolvedLink(url: $0) }
    }

    /// The URL a link token shows. A standard link's destination is CommonMark's
    /// (`parsedLinks`, keyed by location) where it parsed one there, else the pattern's.
    private func resolveLinkToken(_ token: Token, in nsMarkdown: NSString,
                                  parsedLinks: [Int: MarkdownLinkSyntax] = [:]) -> MarkdownResolvedLink? {
        let tokenText = nsMarkdown.substring(with: token.range)
        switch token.kind {
        case .link:
            let destination: String
            if let parsed = parsedLinks[token.range.location], parsed.kind == .inline {
                destination = parsed.destination
            } else {
                let tokenRange = NSRange(location: 0, length: (tokenText as NSString).length)
                guard let match = linkRegex.firstMatch(in: tokenText, range: tokenRange),
                      match.numberOfRanges >= 3 else { return nil }
                destination = extractDestination(from: (tokenText as NSString).substring(with: match.range(at: 2)))
            }
            // nil from the resolver means "not mine": the link keeps its own URL.
            if let linkResolver, let resolved = linkResolver(.standard(destination: destination)) {
                return resolved
            }
            return URL(string: destination).map { MarkdownResolvedLink(url: $0, isUnresolved: false) }
        case .wikiLink:
            guard let wiki = MarkdownWikiLink.parse(token: tokenText as NSString) else { return nil }
            return linkResolver?(wiki.linkTarget)
        default:
            return nil
        }
    }

    // MARK: - Rendering

    /// Render Markdown text with syntax stripped, using Highlight mode styling
    /// - Parameters:
    ///   - markdown: The Markdown text to render
    ///   - editingBlockRange: Source range of the block being actively edited. Tokens in
    ///     this range are not stripped, so the user sees and edits raw Markdown.
    ///   - parsed: A parse of exactly `markdown` (or answers rebased from one) to use for
    ///     every image and literal-range query. `nil` parses here, once.
    /// - Returns: Formatted NSAttributedString with same styling as Highlight mode but syntax hidden
    public func render(_ markdown: String, editingBlockRange: NSRange? = nil, blockImages: Bool = false, parsed: MarkdownImageParser.ParsedSource? = nil, imageRendering: (MarkdownImageReference) -> ImageRendering = { _ in .marker }) -> RenderResult {
        render(markdown, editingBlockRange: editingBlockRange, blockImages: blockImages, parsed: parsed,
               listWidths: [:], imageRendering: imageRendering)
    }

    func render(_ markdown: String, editingBlockRange: NSRange?, blockImages: Bool,
                parsed: MarkdownImageParser.ParsedSource?, listWidths: [Int: CGFloat],
                imageRendering: (MarkdownImageReference) -> ImageRendering) -> RenderResult {
        #if os(macOS)
        if let appearance {
            var result: RenderResult?
            appearance.performAsCurrentDrawingAppearance {
                result = renderInCurrentAppearance(markdown, editingBlockRange: editingBlockRange, blockImages: blockImages,
                                                   parsed: parsed, listWidths: listWidths, imageRendering: imageRendering)
            }
            return result!
        }
        #endif
        return renderInCurrentAppearance(markdown, editingBlockRange: editingBlockRange, blockImages: blockImages,
                                         parsed: parsed, listWidths: listWidths, imageRendering: imageRendering)
    }

    private func renderInCurrentAppearance(_ markdown: String, editingBlockRange: NSRange?, blockImages: Bool,
                                           parsed: MarkdownImageParser.ParsedSource?, listWidths: [Int: CGFloat],
                                           imageRendering: (MarkdownImageReference) -> ImageRendering) -> RenderResult {
        let nsMarkdown = markdown as NSString

        // One swift-markdown parse serves every image and literal-range query
        // below: a full parse costs more than all of those queries together.
        assert(parsed.map { ($0.source as NSString).length == nsMarkdown.length } ?? true, "parsed must describe markdown")
        let metadata = recognizesFrontmatter && frontmatterPresentation != .source ? MarkdownFrontmatter.range(in: markdown) : nil
        let prefix = metadata.map { nsMarkdown.lineRange(for: $0) }
        let parsed = prefix.map { MarkdownImageParser.ParsedSource(markdown, skipping: $0) } ?? parsed ?? MarkdownImageParser.ParsedSource(markdown)

        let footnotes = recognizesFootnotes ? MarkdownFootnotes(markdown, parsed: parsed, recognizesFrontmatter: recognizesFrontmatter) : nil
        let footnoteReplacements = footnotes?.replacements ?? [:]

        // Step 1: Tokenize the original Markdown (same as Highlight mode)
        var lineCrossings: [NSRange] = []
        let tokens = tokenizer.tokens(in: markdown, recognizesFrontmatter: recognizesFrontmatter, parsed: parsed, lineCrossings: &lineCrossings, footnotes: footnotes)

        let hiddenPrefix = frontmatterPresentation == .collapsed ? prefix : nil
        let editingBlockRange = MarkdownFrontmatter.bodyEditingBlock(editingBlockRange, after: hiddenPrefix)

        // Step 2b: Choose each image's presentation before stripping
        let originalImageTokens = tokens
            .filter { $0.kind == .image }
            .sorted { $0.range.location < $1.range.location }
        let references = Dictionary(uniqueKeysWithValues: parsed.references(
            recognizesFrontmatter: recognizesFrontmatter,
            recognizesObsidianEmbeds: recognizesObsidianEmbeds
        ).map { ($0.sourceRange, $0) })
        var presentations: [NSRange: ImageRendering] = [:]
        var imageReplacements: [NSRange: String] = [:]
        for token in originalImageTokens {
            guard let reference = references[token.range] else { continue }
            let presentation: ImageRendering = editingBlockRange.map { NSIntersectionRange($0, token.range).length > 0 } == true
                ? .source : imageRendering(reference)
            presentations[token.range] = presentation
            switch presentation {
            case .marker: break
            case .source: imageReplacements[token.range] = nsMarkdown.substring(with: token.range)
            case .placeholder: imageReplacements[token.range] = "\u{FFFC}"
            }
        }

        // Each link's resolution, once: a standard link from CommonMark's own span.
        let parsedLinks = tokens.contains(where: { $0.kind == .link })
            ? Dictionary(parsed.links().map { ($0.range.location, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        var resolutions: [Int: MarkdownResolvedLink] = [:]
        var plainWikiLinks = Set<Int>()
        // In source order, the order the resolver expects.
        for (index, token) in tokens.enumerated().sorted(by: { $0.element.range.location < $1.element.range.location })
        where token.kind == .link || token.kind == .wikiLink {
            if let resolved = resolveLinkToken(token, in: nsMarkdown, parsedLinks: parsedLinks) {
                resolutions[index] = resolved
            } else if token.kind == .wikiLink {
                // No URL: the wikilink reads as plain text, without link color or underline.
                plainWikiLinks.insert(index)
            }
        }

        // Steps 4–6, once per choice of tables to show in the fallback display.
        func layOut(fallbackTables: Set<Int>, wrappedTables: Set<Int> = []) -> Layout {
            // Step 4: Strip syntax characters and adjust token ranges
            var result = stripper.strip(markdown: markdown, tokens: tokens, editingBlockRange: editingBlockRange, imageReplacements: imageReplacements, recognizesFrontmatter: recognizesFrontmatter, parsed: parsed,
                                        tableStripping: SyntaxStripper.TableStripping(fallback: fallbackTables, wrapped: wrappedTables, laysOutGrids: laysOutTableGrids),
                                        hiddenPrefix: hiddenPrefix, footnoteReplacements: footnoteReplacements)

            // Display-only line breaks around photo attachments. Compose the map so
            // both sides of an inserted newline retain the same source boundary.
            if blockImages {
                let visible = result.cleanedText as NSString
                var breaks = Set<Int>()
                for (sourceRange, presentation) in presentations where presentation == .placeholder {
                    let range = result.positionMap.renderedRange(fromSource: sourceRange)
                    guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= visible.length else { continue }
                    if range.location > 0, ![10, 13].contains(visible.character(at: range.location - 1)) { breaks.insert(range.location) }
                    if NSMaxRange(range) < visible.length, ![10, 13].contains(visible.character(at: NSMaxRange(range))) { breaks.insert(NSMaxRange(range)) }
                }
                let displayMap = PositionMap(edits: breaks.sorted().map { (sourceOffset: $0, sourceLength: 0, renderedLength: 1) })
                let display = NSMutableString(string: result.cleanedText)
                for offset in breaks.sorted(by: >) { display.insert("\n", at: offset) }
                result = SyntaxStripper.Result(cleanedText: display as String,
                    adjustedTokens: result.adjustedTokens.map { token in
                        Token(range: displayMap.renderedRange(fromSource: token.range), kind: token.kind,
                              prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
                    }, positionMap: result.positionMap.followed(by: displayMap),
                    adjustedTokenSources: result.adjustedTokenSources, tables: result.tables)
            }

            // Each source token in rendered coordinates, nil where stripping placed
            // none. Steps 7–8 pair a placed token with its own source token (its
            // URL, image, or task state), so one stripping left out never shifts
            // the pairs after it.
            let renderedTokens = Self.aligned(result.adjustedTokens, sources: result.adjustedTokenSources, count: tokens.count)

            // Step 4b: Join soft line breaks (CommonMark: a single newline inside a
            // paragraph is a soft break). Hard-wrapped source prose flows to the
            // window width instead of rendering as a fixed-width column. Newline →
            // space is a same-length substitution, so the PositionMap, token
            // ranges, and decoration ranges are all unaffected.
            // With `flowParagraphs` off no substitution happens at all, so every
            // source line break survives and all ranges likewise stay valid.
            let flowedText = flowParagraphs
                ? joinSoftBreaks(
                    in: result.cleanedText,
                    source: markdown,
                    tokens: tokens,
                    positionMap: result.positionMap,
                    editingBlockRange: editingBlockRange,
                    preserveQuotePhotoLines: blockImages,
                    preservedLineRanges: presentations.compactMap { $0.value == .placeholder ? $0.key : nil }
                        + parsed.literalRanges(includeInline: false)
                )
                : result.cleanedText

            // Step 5: Build the output in a plain mutable attributed string. An
            // NSTextStorage fixes attributes (font fallback, uniform paragraph
            // styles) after every edit, but from 64K UTF-16 units on it does so
            // lazily: each read after an edit (step 8 reads twice per task) then
            // re-fixes a 64K window, making rendering O(tasks × 64K). Steps 6–8
            // keep the schedule a text storage uses below 64K at any length (see
            // `OutputEdit`): an edit's range is fixed right after the edit. One fix
            // and several differ only for a character followed by U+FE0E that its
            // font lacks, so past 64K such text may now take another fallback face.
            let output = NSMutableAttributedString(string: flowedText)

            // Rendered-coordinate range of the raw editing block (nil when not editing).
            // Content inside it is unstripped, so start/end map cleanly.
            let renderedEditingRange: NSRange? = editingBlockRange.map { block in
                let start = result.positionMap.renderedPosition(fromSource: block.location)
                let end = result.positionMap.renderedPosition(fromSource: block.location + block.length)
                return NSRange(location: start, length: max(0, end - start))
            }

            // Step 5b: A code block whose last line is empty keeps no character of
            // that line (its terminator follows the hidden closing fence), so the
            // block's styling and panel must reach the line after its range.
            var codeBlockPanels = Self.codeBlockPanels(result.adjustedTokens, rendered: output.string as NSString,
                                                       source: nsMarkdown, positionMap: result.positionMap)
            // A fence that never closes and has no code yet strips to nothing at
            // the end of the text; its panel is the empty last line there.
            let emptyOpenBlock = Self.emptyOpenCodeBlockPanel(tokens, rendered: renderedTokens, source: nsMarkdown,
                                                              renderedLength: output.length, positionMap: result.positionMap)
            if let emptyOpenBlock { codeBlockPanels.append(emptyOpenBlock) }
            var shownTokens = plainWikiLinks.isEmpty ? result.adjustedTokens
                : result.adjustedTokenSources.map { sources in
                    zip(result.adjustedTokens, sources).filter { !plainWikiLinks.contains($0.1) }.map(\.0)
                } ?? result.adjustedTokens
            let shownFootnotes = RangeSearchIndex(footnoteReplacements.keys.map { result.positionMap.renderedRange(fromSource: $0) })
            shownTokens.removeAll { token in
                guard token.kind == .footnoteReference || token.kind == .footnoteDefinition else { return false }
                if let renderedEditingRange, NSIntersectionRange(renderedEditingRange, token.range).length > 0 { return false }
                return !shownFootnotes.intersects(token.range)
            }
            let styledTokens = Self.extendingCodeBlocks(shownTokens, to: codeBlockPanels, in: output.string as NSString)

            // Step 6: Apply styling (vary heading sizes only when setting is on).
            // The editing block keeps colors but skips Render-only paragraph geometry.
            // Grid tables have no pipes to dim and a drawn header band.
            styler.gridTableRanges = RangeSearchIndex(result.tables.filter { $0.display == .grid }.map { table in
                result.positionMap.renderedRange(fromSource: NSUnionRange(table.lines[0], table.lines[table.lines.count - 1]))
            })
            defer { styler.gridTableRanges = RangeSearchIndex([]) }
            // Stripped Markdown can display an empty paragraph even when its source has content.
            var headingsAfterBlankLines = Set<Int>()
            if collapseHeaderSpacingAfterBlankLine, headerSpacing > 0 {
                for (source, shown) in zip(tokens, renderedTokens) where source.kind.isHeading {
                    if let shown, MarkdownSegments.hasBlankLine(before: source.range.location, in: nsMarkdown) {
                        headingsAfterBlankLines.insert(shown.range.location)
                    }
                }
            }
            styler.apply(styledTokens, to: output, varyFontSizes: headerSizes, plainGeometryRange: renderedEditingRange,
                         openCodeBlocksContinue: false, headingsAfterBlankLines: headingsAfterBlankLines)
            if frontmatterPresentation == .expanded, let metadata {
                FrontmatterStyling.apply(to: output, range: result.positionMap.renderedRange(fromSource: metadata),
                                         keyFont: monoFont(ofSize: baseFontSize, weight: .semibold, family: styler.effectiveMonospaceFontFamily))
            }
            releaseCodeBlockEndSpacing(codeBlockPanels, in: output)
            if emptyOpenBlock != nil { reserveEmptyOpenBlockMargin(in: output) }
            return Layout(result: result, renderedTokens: renderedTokens, output: output,
                          renderedEditingRange: renderedEditingRange, codeBlockPanels: codeBlockPanels, emptyOpenBlock: emptyOpenBlock)
        }

        // Step 6b: Lay out tables as grids where they fit. Each grid's column
        // widths come from its own styled cells, which no other table's
        // display changes, so a table that overflows switches to the fallback
        // display in a second layout while the others keep their widths.
        // A grid that overflows is wrapped instead: its cells' styled text
        // comes from this first layout, where it is still a grid.
        var layout = layOut(fallbackTables: [])
        var gridMetrics: [Int: TableGridMetrics] = [:]
        var overflowing = Set<Int>()
        var wrapped: [Int: WrappedTableLayout] = [:]
        let footnoteRanges = RangeSearchIndex(footnotes?.markers.map(\.range) ?? [])
        for table in layout.result.tables where table.display == .grid {
            if let metrics = tableGridMetrics(of: table, in: layout.output, positionMap: layout.result.positionMap) {
                gridMetrics[table.headerLocation] = metrics
                if let availableTableWidth, !Self.tableFits(requiredWidth: metrics.tableWidth, availableWidth: availableTableWidth) {
                    // A wrapped table is one opaque attachment. Keep a table containing
                    // footnotes in the existing expanded presentation so its references
                    // retain individually navigable source ranges.
                    let hasFootnotes = table.lines.contains { footnoteRanges.intersects($0) }
                    if !hasFootnotes, !isExpanded(table), let grid = wrappedTableLayout(of: table, in: layout.output, positionMap: layout.result.positionMap,
                                                                          resolutions: resolutions,
                                                                          tokens: tokens, renderedTokens: layout.renderedTokens,
                                                                          source: nsMarkdown, availableWidth: availableTableWidth) {
                        wrapped[table.headerLocation] = grid
                    } else {
                        overflowing.insert(table.headerLocation)
                    }
                }
            } else {
                overflowing.insert(table.headerLocation)
            }
        }
        if !overflowing.isEmpty || !wrapped.isEmpty {
            layout = layOut(fallbackTables: overflowing, wrappedTables: Set(wrapped.keys))
        }
        let result = layout.result
        let renderedTokens = layout.renderedTokens
        let output = layout.output
        let renderedEditingRange = layout.renderedEditingRange
        var frontmatterRuleRanges: [NSRange] = []
        var frontmatterTagRanges: [NSRange] = []
        if frontmatterPresentation == .expanded, let metadata {
            // Expanded metadata is a literal prefix, so its source and rendered
            // UTF-16 offsets coincide, including when the body is stripped.
            frontmatterTagRanges = FrontmatterTags.apply(to: output, source: nsMarkdown, block: metadata,
                                                         editing: editingBlockRange, fontSize: baseFontSize)
            for delimiter in MarkdownFrontmatter.delimiterRanges(in: nsMarkdown, block: metadata) {
                if let editingBlockRange, NSIntersectionRange(editingBlockRange, delimiter).length > 0 { continue }
                let visible = result.positionMap.renderedRange(fromSource: delimiter)
                output.addAttribute(.foregroundColor, value: PlatformColor.clear, range: visible)
                frontmatterRuleRanges.append(visible)
            }
        }
        let codeBlockPanels = layout.codeBlockPanels
        let emptyOpenBlock = layout.emptyOpenBlock
        let tableLayouts = applyTableGrids(result.tables, metrics: gridMetrics, wrapped: wrapped, to: output, positionMap: result.positionMap)
        var edits: [OutputEdit] = []
        func placed(_ kinds: TokenKind...) -> [(source: Token, rendered: Token)] {
            zip(tokens, renderedTokens)
                .compactMap { source, rendered -> (source: Token, rendered: Token)? in
                    guard let rendered, kinds.contains(source.kind) else { return nil }
                    return (source, rendered)
                }
                .sorted { $0.source.range.location < $1.source.range.location }
        }

        for (source, rendered) in placed(.horizontalRule) {
            if let editingBlockRange, NSIntersectionRange(source.range, editingBlockRange).length > 0 { continue }
            edits.append(.horizontalRule(rendered.range))
        }

        // Step 7: Apply .link (and unresolved styling when applicable) to stripped link and wikilink tokens
        let usesCustomLinkAttributes = recognizesWikiLinks || linkResolver != nil
        let unresolvedColor = style.unresolvedLinkColor
        var renderedLinks: [RenderedLink] = []
        let tokenIndex = Dictionary(tokens.enumerated().map { ("\($0.element.range.location):\($0.element.range.length):\($0.element.kind)", $0.offset) },
                                    uniquingKeysWith: { first, _ in first })
        func index(of token: Token) -> Int? { tokenIndex["\(token.range.location):\(token.range.length):\(token.kind)"] }
        for (source, rendered) in placed(.link, .wikiLink) {
            guard let resolved = index(of: source).flatMap({ resolutions[$0] }) else { continue }
            if resolved.isUnresolved {
                edits.append(.styledLink(resolved.url, unresolvedColor, Self.unresolvedUnderlineStyle, rendered.range))
            } else {
                edits.append(.link(resolved.url, rendered.range))
            }
            renderedLinks.append(RenderedLink(sourceRange: source.range, renderedRange: rendered.range, kind: source.kind, url: resolved.url))
        }

        // Step 7b: Apply .link attribute to auto-link tokens (bare URLs, www., and email).
        // The resolver sees them as standard links: nil keeps their own URL.
        for (source, token) in placed(.autoLink) {
            let shown = (result.cleanedText as NSString).substring(with: token.range)
            guard let resolved = autolinkResolution(written: nsMarkdown.substring(with: source.range), shown: shown) else { continue }
            edits.append(resolved.isUnresolved ? .styledLink(resolved.url, unresolvedColor, Self.unresolvedUnderlineStyle, token.range)
                                               : .link(resolved.url, token.range))
            renderedLinks.append(RenderedLink(sourceRange: source.range, renderedRange: token.range, kind: .autoLink, url: resolved.url))
        }

        // Step 7c: Apply .link attribute to standard image tokens so rendered "🖼 alt" is tappable.
        // Obsidian `![[...]]` embeds name files local to the note collection, not external URLs, so their markers stay unlinked.
        let markerLinkColor = style.linkColor
        for (source, rendered) in placed(.image) {
            if presentations[source.range] == .marker,
               let reference = references[source.range],
               reference.syntax == .standard,
               let url = URL(string: reference.destination) {
                if usesCustomLinkAttributes {
                    edits.append(.styledLink(url, markerLinkColor, NSUnderlineStyle.single.rawValue, rendered.range))
                } else {
                    edits.append(.link(url, rendered.range))
                }
            }
        }

        let protectedLinkRanges: [NSRange] = usesCustomLinkAttributes
            ? edits.compactMap { edit in
                switch edit {
                case .link(_, let r), .styledLink(_, _, _, let r): return r
                default: return nil
                }
            }.sorted { $0.location < $1.location }
            : []

        // Step 8: Build task items, replace checkboxes with vector image attachments,
        // fix indentation for text wrapping, and dim checked text
        var taskItems: [TaskItem] = []
        let nsCleanedText = result.cleanedText as NSString

        let bodyFont = monoFont(ofSize: styler.baseFontSize, family: styler.fontFamily)
        #if os(macOS)
        let checkboxImageSize = styler.baseFontSize
        #else
        let monoWidth = ("M" as NSString).size(withAttributes: [.font: bodyFont]).width
        let checkboxImageSize = styler.baseFontSize - 2
        #endif
        // One image per kind for as long as the size and theme color hold: displays
        // of the same source then carry attachments that compare as the same.
        let completedColor = styler.style.completedTaskColor
        var checkboxes = checkboxImages.flatMap {
            $0.pointSize == checkboxImageSize && $0.completedColor.isEqual(completedColor) ? $0 : nil
        } ?? CheckboxImages(pointSize: checkboxImageSize, completedColor: completedColor)
        defer { checkboxImages = checkboxes }
        let checkboxWidth = checkboxes.image(checked: false)?.size.width
            ?? CheckboxImages.sideLength(for: checkboxImageSize)

        for (sourceToken, adjustedToken) in placed(.taskChecked, .taskUnchecked) {
            let tokenText = nsCleanedText.substring(with: adjustedToken.range)
            let nsTokenText = tokenText as NSString

            // Find ☐ (U+2610) or ☑ (U+2611) in the stripped token text
            // Use .literal to avoid Unicode normalization issues with variation selector U+FE0E
            let uncheckedLoc = nsTokenText.range(of: "\u{2610}", options: .literal)
            let checkedLoc = nsTokenText.range(of: "\u{2611}", options: .literal)

            let cbOffset: Int
            if uncheckedLoc.location != NSNotFound {
                cbOffset = uncheckedLoc.location
            } else if checkedLoc.location != NSNotFound {
                cbOffset = checkedLoc.location
            } else {
                continue
            }

            // Tap target: checkbox char + variation selector + trailing spaces
            let tapLength = min(4, adjustedToken.range.length - cbOffset)
            let checkboxRange = NSRange(
                location: adjustedToken.range.location + cbOffset,
                length: tapLength
            )

            let isChecked = sourceToken.kind == .taskChecked
            taskItems.append(TaskItem(
                checkboxRange: checkboxRange,
                originalRange: sourceToken.range,
                isChecked: isChecked
            ))

            // Replace checkbox Unicode chars with a vector image attachment.
            // Replacement is length-preserving (2 chars → FFFC + zero-width space)
            // so task item, code block, and blockquote ranges stay valid.
            let checkboxCharRange = NSRange(
                location: adjustedToken.range.location + cbOffset,
                length: min(2, adjustedToken.range.length - cbOffset)
            )

            if let image = checkboxes.image(checked: isChecked) {
                edits.append(.checkbox(image, checkboxCharRange))
            }

            var lineStart = 0, lineEnd = 0, contentsEnd = 0
            nsCleanedText.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                                        for: NSRange(location: adjustedToken.range.location, length: 0))
            #if !os(macOS)
            let leadingSpaces = tokenText.prefix(while: { $0 == " " || $0 == "\t" }).count
            let indent = CGFloat(leadingSpaces) * monoWidth + checkboxWidth + 2 * monoWidth
            edits.append(.headIndent(indent, NSRange(location: lineStart, length: lineEnd - lineStart)))
            #endif

            // Dim checked task text (preserving custom link foreground colors when active)
            if isChecked {
                let textStart = adjustedToken.range.location + adjustedToken.range.length
                let textLength = contentsEnd - textStart
                if textLength > 0 {
                    let fullDim = NSRange(location: textStart, length: textLength)
                    if protectedLinkRanges.isEmpty {
                        edits.append(.dim(fullDim))
                    } else {
                        var cursor = fullDim.location
                        let limit = NSMaxRange(fullDim)
                        for linkRange in protectedLinkRanges where NSMaxRange(linkRange) > cursor && linkRange.location < limit {
                            if linkRange.location > cursor {
                                edits.append(.dim(NSRange(location: cursor, length: linkRange.location - cursor)))
                            }
                            cursor = max(cursor, NSMaxRange(linkRange))
                        }
                        if cursor < limit {
                            edits.append(.dim(NSRange(location: cursor, length: limit - cursor)))
                        }
                    }
                }
            }
        }

        var wideMarkers: [Int: WideMarker] = [:]
        #if os(macOS)
        edits.append(contentsOf: RenderedListLayout.edits(tokens: result.adjustedTokens, in: output,
            editingRange: renderedEditingRange, bodyFont: bodyFont, checkboxSize: checkboxWidth,
            listWidths: listWidths, record: { wideMarkers = $0 }))
        #endif
        var footnoteOccurrences: [String: Int] = [:]
        for marker in footnotes?.markers ?? [] {
            let occurrence = footnoteOccurrences[marker.label, default: 0]
            footnoteOccurrences[marker.label] = occurrence + 1
            guard footnoteReplacements[marker.range] != nil,
                  editingBlockRange.map({ NSIntersectionRange($0, marker.range).length == 0 }) ?? true else { continue }
            let range = result.positionMap.renderedRange(fromSource: marker.range)
            guard range.length > 0, NSMaxRange(range) <= output.length else { continue }
            let target = marker.isDefinition ? footnotes?.firstReferences[marker.label] : footnotes?.definitions[marker.label]
            // Stable through prose edits, but distinct for adjacent repeated markers:
            // UIKit otherwise coalesces their link ranges and loses the tapped origin.
            var link = URLComponents()
            link.scheme = "torrey-footnote"
            link.host = "reference"
            link.path = "/\(marker.label)/\(occurrence)"
            if linksFootnotes, target != nil, let url = link.url {
                output.addAttribute(.link, value: url, range: range)
                output.addAttribute(.foregroundColor, value: style.linkColor, range: range)
            }
            if !marker.isDefinition {
                let surrounding = (output.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont) ?? bodyFont
                #if os(macOS)
                let superscript = NSFont(descriptor: surrounding.fontDescriptor, size: surrounding.pointSize * 0.75) ?? surrounding
                #else
                let superscript = surrounding.withSize(surrounding.pointSize * 0.75)
                #endif
                output.addAttribute(.font, value: superscript, range: range)
                output.addAttribute(.baselineOffset, value: surrounding.pointSize * 0.3, range: range)
                // Add breathing room without inserting characters into the position map.
                let padding = surrounding.pointSize * 0.12
                let display = output.string as NSString
                var edges = [NSRange(location: NSMaxRange(range) - 1, length: 1)]
                if range.location > 0 {
                    let previous = display.rangeOfComposedCharacterSequence(at: range.location - 1)
                    if display.substring(with: previous).rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                        edges.append(previous)
                    }
                }
                for edge in edges {
                    let existing = (output.attribute(.kern, at: edge.location, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                    output.addAttribute(.kern, value: existing + Double(padding), range: edge)
                }
            }
        }
        let rendered = Self.finishing(output, with: edits, bodyFont: bodyFont, checkboxImageSize: checkboxImageSize)

        // Step 9: Extract decoration ranges from adjusted tokens
        let codeBlockRanges = result.adjustedTokens
            .filter { $0.kind == .codeBlock }
            .map { $0.range } + (emptyOpenBlock.map { [$0.range] } ?? [])

        // Build blockquote bars per nesting level, merging in SOURCE coordinates.
        // Merging must happen in source space: a blank `>` continuation line strips
        // to nothing in rendered space, which is indistinguishable from the gap
        // between two separate quotes. Each bar covers one nesting depth — for
        //   > a
        //   >
        //   > > b
        // the level-1 bar spans all three lines continuously while the level-2
        // bar covers only the `> > b` line (the GitHub treatment).
        // The editing block shows raw `>` syntax, so it gets no bars — they would
        // double up with the visible markers and misalign against the raw columns.
        var mergedBlockquoteBars: [BlockquoteBar] = []
        let sourceQuoteTokens = tokens
            .filter { $0.kind == .blockquote }
            .filter { token in
                guard let block = editingBlockRange else { return true }
                return NSIntersectionRange(token.range, block).length == 0
            }
            .sorted { $0.range.location < $1.range.location }
        let maxQuoteLevel = sourceQuoteTokens.map(\.nestingLevel).max() ?? 0
        if maxQuoteLevel > 0 {
            for level in 1...maxQuoteLevel {
                // Merge consecutive source lines quoted at this depth or deeper
                // (tokens are per-line; bridge LF or CRLF between lines).
                var runs: [NSRange] = []
                let nsSource = markdown as NSString
                for token in sourceQuoteTokens where token.nestingLevel >= level {
                    if let last = runs.last {
                        let lastEnd = last.location + last.length
                        let bridgesCRLF = token.range.location == lastEnd + 2
                            && lastEnd + 1 < nsSource.length
                            && nsSource.character(at: lastEnd) == 0x0D
                            && nsSource.character(at: lastEnd + 1) == 0x0A
                        if token.range.location <= lastEnd + 1 || bridgesCRLF {
                            let newEnd = max(lastEnd, token.range.location + token.range.length)
                            runs[runs.count - 1] = NSRange(location: last.location, length: newEnd - last.location)
                            continue
                        }
                    }
                    runs.append(token.range)
                }
                // Map each merged source run into rendered coordinates
                for run in runs {
                    let start = result.positionMap.renderedPosition(fromSource: run.location)
                    let end = result.positionMap.renderedPosition(fromSource: run.location + run.length)
                    guard end > start else { continue }
                    mergedBlockquoteBars.append(BlockquoteBar(
                        range: NSRange(location: start, length: end - start),
                        nestingLevel: level
                    ))
                }
            }
        }

        var renderedResult = RenderResult(
            attributedString: rendered,
            codeBlockRanges: codeBlockRanges,
            blockquoteBars: mergedBlockquoteBars,
            tableLayouts: tableLayouts,
            taskItems: taskItems,
            positionMap: result.positionMap,
            // Only placed images: the map's range for one stripping did not
            // place covers the replacement that claimed its start, where no
            // placeholder of its own can be.
            images: placed(.image).compactMap { token, _ in
                guard let reference = references[token.range], let presentation = presentations[token.range] else { return nil }
                var range = result.positionMap.renderedRange(fromSource: token.range)
                if presentation == .placeholder {
                    range = Self.placeholderRange(in: result.cleanedText as NSString, within: range)
                    // Callers attach the photo at this range.
                    guard range.location != NSNotFound else { return nil }
                }
                return RenderedImage(reference: reference, range: range, rendering: presentation)
            },
            sourceTokens: tokens,
            renderedTokens: renderedTokens,
            syntax: parsed,
            lineCrossings: lineCrossings,
            codeBlockPanels: codeBlockPanels,
            links: renderedLinks.sorted { $0.sourceRange.location < $1.sourceRange.location },
            frontmatterRuleRanges: frontmatterRuleRanges,
            frontmatterTagRanges: frontmatterTagRanges
        )
        renderedResult.wideMarkers = wideMarkers
        return renderedResult
    }


    // MARK: - Finishing the Output

    /// An edit steps 7–8 make on the styled output, each followed by a fix of
    /// the range it changed (`fixAttributes(in:of:)`), as a text storage below
    /// 64K UTF-16 units would fix it.
    enum OutputEdit {
        /// Marks a stripped horizontal rule anchor invisible so the text view draws a full-width separator.
        case horizontalRule(NSRange)
        /// Adds `.link` over the range.
        case link(URL, NSRange)
        /// Adds `.link`, explicit foreground color, and explicit underline style over the range.
        case styledLink(URL, PlatformColor, Int, NSRange)
        /// Replaces the checkbox characters (☐ or ☑ and, when two, U+FE0E)
        /// with the image's attachment character and a zero-width space,
        /// keeping their attributes in the body font: a length-preserving
        /// replacement, so task item, code block, and blockquote ranges stay valid.
        case checkbox(PlatformImage, NSRange)
        /// Gives the line the paragraph style at its start with this head indent.
        case headIndent(CGFloat, NSRange)
        #if os(macOS)
        /// Aligns list markers and text without changing source-map offsets.
        case listLayout(RenderedListLayout, NSRange)
        #endif
        /// Dims checked task text.
        case dim(NSRange)

        var range: NSRange {
            switch self {
            case .horizontalRule(let range), .link(_, let range), .styledLink(_, _, _, let range), .checkbox(_, let range), .headIndent(_, let range), .dim(let range): range
            #if os(macOS)
            case .listLayout(_, let range): range
            #endif
            }
        }
    }

    /// The attachment images of checkboxes, made once per render: every task
    /// of a kind shares one image (each still gets its own attachment).
    struct CheckboxImages {
        let pointSize: CGFloat
        let completedColor: PlatformColor
        private var images: [Bool: PlatformImage?] = [:]

        init(pointSize: CGFloat, completedColor: PlatformColor = .systemGreen) {
            self.pointSize = pointSize
            self.completedColor = completedColor
        }

        /// Square side length (in points) for a rendered checkbox: `14 × 14` at
        /// the default `12pt` body size, scaling as an integer square.
        static func sideLength(for pointSize: CGFloat) -> CGFloat {
            max(8, (pointSize * 14.0 / 12.0).rounded())
        }

        /// The vector checkbox image for a checked or unchecked box.
        mutating func image(checked: Bool) -> PlatformImage? {
            if let image = images[checked] { return image }
            let image = Self.makeImage(checked: checked, pointSize: pointSize, completedColor: completedColor)
            images[checked] = image
            return image
        }

        static func makeImage(checked isChecked: Bool, pointSize: CGFloat,
                              completedColor: PlatformColor = .systemGreen) -> PlatformImage? {
            let side = sideLength(for: pointSize)
            let cornerRadius = max(2.0, (side * (3.0 / 14.0) * 2).rounded() / 2)
            #if canImport(UIKit)
            let scale = max(1, UIGraphicsImageRendererFormat.default().scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            let renderBox: (UIColor) -> UIImage = { fillColor in
                UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                    let rect = CGRect(x: 0, y: 0, width: side, height: side)
                    if isChecked {
                        let box = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
                        fillColor.setFill()
                        box.fill()

                        let check = UIBezierPath()
                        check.move(to: CGPoint(x: side * 0.25, y: side * 0.53))
                        check.addLine(to: CGPoint(x: side * 0.43, y: side * 0.72))
                        check.addLine(to: CGPoint(x: side * 0.76, y: side * 0.32))
                        check.lineWidth = max(1.5, (side * 0.135 * 2).rounded() / 2)
                        check.lineCapStyle = .round
                        check.lineJoinStyle = .round
                        UIColor.white.setStroke()
                        check.stroke()
                    } else {
                        let strokeWidth = max(1.0, (side / 14.0 * 2).rounded() / 2)
                        let insetRect = rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
                        let radius = max(1.0, cornerRadius - strokeWidth / 2)
                        let box = UIBezierPath(roundedRect: insetRect, cornerRadius: radius)
                        box.lineWidth = strokeWidth
                        UIColor.black.setStroke()
                        box.stroke()
                    }
                }
            }
            if isChecked {
                // Register light and dark variants with explicit displayScale so UIImageAsset
                // preserves point size (never flattening a @2x/@3x backing image to @1x) and
                // adapts live across appearance changes.
                let asset = UIImageAsset()
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let traits = UITraitCollection {
                        $0.userInterfaceStyle = style
                        $0.displayScale = scale
                    }
                    let variant = renderBox(completedColor.resolvedColor(with: traits))
                        .withRenderingMode(.alwaysOriginal)
                    asset.register(variant, with: traits)
                }
                let initialTraits = UITraitCollection.current.modifyingTraits {
                    $0.displayScale = scale
                }
                return asset.image(with: initialTraits)
            }
            return renderBox(.black).withRenderingMode(.alwaysTemplate)
            #elseif canImport(AppKit)
            let img = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
                if isChecked {
                    let box = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
                    completedColor.setFill()
                    box.fill()

                    let check = NSBezierPath()
                    check.move(to: NSPoint(x: side * 0.25, y: side * 0.53))
                    check.line(to: NSPoint(x: side * 0.43, y: side * 0.72))
                    check.line(to: NSPoint(x: side * 0.76, y: side * 0.32))
                    check.lineWidth = max(1.5, (side * 0.135 * 2).rounded() / 2)
                    check.lineCapStyle = .round
                    check.lineJoinStyle = .round
                    NSColor.white.setStroke()
                    check.stroke()
                } else {
                    let strokeWidth = max(1.0, (side / 14.0 * 2).rounded() / 2)
                    let insetRect = rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
                    let radius = max(1.0, cornerRadius - strokeWidth / 2)
                    let box = NSBezierPath(roundedRect: insetRect, xRadius: radius, yRadius: radius)
                    box.lineWidth = strokeWidth
                    NSColor.tertiaryLabelColor.setStroke()
                    box.stroke()
                }
                return true
            }
            img.isTemplate = false
            img.accessibilityDescription = isChecked ? "Checked" : "Unchecked"
            return img
            #endif
        }
    }

    /// Attachment bounds that preserve the checkbox image's natural size and
    /// center it on `bodyFont.capHeight`, snapped to half-points (Retina pixels).
    static func checkboxBounds(for image: PlatformImage, bodyFont: PlatformFont, fallbackSize: CGFloat) -> CGRect {
        let size = image.size.width > 0 && image.size.height > 0
            ? image.size
            : CGSize(width: fallbackSize, height: fallbackSize)
        let y = (((bodyFont.capHeight - size.height) / 2) * 2).rounded() / 2
        return CGRect(x: 0, y: y, width: size.width, height: size.height)
    }

    /// Paragraph starts at least this far apart split the output into the
    /// pieces `finishing` edits.
    static let minimumPieceLength = 4096

    /// `styled` fixed throughout, then with `edits` made in order, each edit's
    /// range fixed after it.
    ///
    /// Each edit or fix in the middle of a long attributed string shifts every
    /// attribute run after it (O(edits × runs)), so after the font fix below,
    /// `styled` is finished in pieces of whole paragraphs, then joined. No
    /// edit crosses a piece boundary, and every fix stays inside the
    /// paragraphs and composed character sequences of the range it fixes: a
    /// boundary is a paragraph start that also starts a composed character
    /// sequence. Pieces are therefore fixed and edited independently, each in
    /// the order of the whole.
    ///
    /// Font fallback is not local, though: one fix may give a character the
    /// fallback face it chose for an earlier one, even at the earlier size
    /// (after a font change inside that earlier character). So the whole
    /// string's fonts are fixed in one pass first, as one fix of everything
    /// would, and only the paragraph-style and attachment fixes (per paragraph
    /// and per character) run per piece. UIKit has no separate fixes, so there
    /// the whole first fix stays one pass.
    static func finishing(_ styled: NSMutableAttributedString, with edits: [OutputEdit], bodyFont: PlatformFont,
                          checkboxImageSize: CGFloat, minimumPieceLength: Int = minimumPieceLength) -> NSAttributedString {
        let text = styled.string as NSString
        let starts = pieceStarts(in: text, avoiding: edits.map(\.range), minimumLength: minimumPieceLength)
        func finish(_ piece: NSMutableAttributedString, at start: Int, with edits: some Sequence<OutputEdit>) {
            for edit in edits {
                apply(edit, shiftedBy: -start, to: piece, bodyFont: bodyFont, checkboxImageSize: checkboxImageSize)
            }
        }
        let whole = NSRange(location: 0, length: styled.length)
        #if os(macOS)
        if whole.length > 0 { styled.fixFontAttribute(in: whole) }
        func fixPiece(_ piece: NSMutableAttributedString) {
            let all = NSRange(location: 0, length: piece.length)
            guard all.length > 0 else { return }
            piece.fixParagraphStyleAttribute(in: all)
            piece.fixAttachmentAttribute(in: all)
        }
        #else
        fixAttributes(in: whole, of: styled)
        func fixPiece(_ piece: NSMutableAttributedString) {}
        #endif
        guard starts.count > 1 else {
            fixPiece(styled)
            finish(styled, at: 0, with: edits)
            return NSAttributedString(attributedString: styled)
        }

        // Every edit lies inside one piece; keep each piece's edits in order.
        var pieceEdits = [[OutputEdit]](repeating: [], count: starts.count)
        for edit in edits {
            var low = 0, high = starts.count
            while low < high {
                let middle = (low + high) / 2
                if starts[middle] <= edit.range.location { low = middle + 1 } else { high = middle }
            }
            pieceEdits[max(0, low - 1)].append(edit)
        }
        let output = NSMutableAttributedString()
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : text.length
            let piece = NSMutableAttributedString(attributedString: styled.attributedSubstring(from: NSRange(location: start, length: end - start)))
            fixPiece(piece)
            finish(piece, at: start, with: pieceEdits[index])
            output.append(piece)
        }
        return NSAttributedString(attributedString: output)
    }

    /// Piece starts for `finishing`, beginning with 0: each the start of a
    /// paragraph and of a composed character sequence (a line break followed
    /// by U+FE0E is one sequence), at least `minimumLength` after the previous
    /// start, and strictly inside none of `ranges`.
    static func pieceStarts(in text: NSString, avoiding ranges: [NSRange], minimumLength: Int = minimumPieceLength) -> [Int] {
        var starts = [0]
        guard text.length > minimumLength else { return starts }
        let spans = ranges.filter { $0.length > 0 }.sorted { $0.location < $1.location }
        var nextSpan = 0
        var reach = 0  // furthest end of the spans starting before the candidate
        var search = minimumLength - 1
        while search < text.length {
            let newline = text.range(of: "\n", options: .literal, range: NSRange(location: search, length: text.length - search))
            guard newline.location != NSNotFound else { break }
            let candidate = newline.location + 1
            search = candidate
            guard candidate < text.length, text.rangeOfComposedCharacterSequence(at: candidate).location == candidate else { continue }
            while nextSpan < spans.count, spans[nextSpan].location < candidate {
                reach = max(reach, NSMaxRange(spans[nextSpan]))
                nextSpan += 1
            }
            guard reach <= candidate else { continue }
            starts.append(candidate)
            search = candidate + minimumLength - 1
        }
        return starts
    }

    /// Makes `edit`, its range moved by `offset`, on `string`, then fixes the range it changed.
    private static func apply(_ edit: OutputEdit, shiftedBy offset: Int, to string: NSMutableAttributedString,
                              bodyFont: PlatformFont, checkboxImageSize: CGFloat) {
        let range = NSRange(location: edit.range.location + offset, length: edit.range.length)
        switch edit {
        case .horizontalRule:
            string.addAttributes([.renderedHorizontalRule: true, .foregroundColor: PlatformColor.clear], range: range)
            fixAttributes(in: range, of: string)

        case .link(let url, _):
            string.addAttribute(.link, value: url, range: range)
            fixAttributes(in: range, of: string)

        case .styledLink(let url, let color, let underline, _):
            string.addAttributes([
                .link: url,
                .foregroundColor: color,
                .underlineStyle: underline
            ], range: range)
            fixAttributes(in: range, of: string)

        case .checkbox(let image, _):
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = Self.checkboxBounds(for: image, bodyFont: bodyFont, fallbackSize: checkboxImageSize)
            // Preserve existing attributes (paragraph style, foreground color, etc.)
            let existingAttrs = string.attributes(at: range.location, effectiveRange: nil)
            let attachmentStr = NSMutableAttributedString(attachment: attachment)
            if range.length == 2 {
                attachmentStr.append(NSAttributedString(string: "\u{200B}"))
            }
            attachmentStr.addAttributes(existingAttrs, range: NSRange(location: 0, length: attachmentStr.length))
            attachmentStr.addAttribute(.font, value: bodyFont, range: NSRange(location: 0, length: attachmentStr.length))
            #if canImport(UIKit)
            if image.renderingMode == .alwaysTemplate {
                attachmentStr.addAttribute(.foregroundColor, value: PlatformColor.tertiaryLabel, range: NSRange(location: 0, length: attachmentStr.length))
            }
            #endif
            string.replaceCharacters(in: range, with: attachmentStr)
            fixAttributes(in: NSRange(location: range.location, length: attachmentStr.length), of: string)

        case .headIndent(let indent, _):
            if let existingStyle = string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
                let updatedStyle = existingStyle.mutableCopy() as! NSMutableParagraphStyle
                updatedStyle.headIndent = indent
                string.addAttribute(.paragraphStyle, value: updatedStyle, range: range)
                fixAttributes(in: range, of: string)
            }

        case .dim:
            string.addAttribute(.foregroundColor, value: PlatformColor.secondaryLabel, range: range)
            fixAttributes(in: range, of: string)

        #if os(macOS)
        case .listLayout(let layout, _):
            layout.apply(to: string, paragraph: range)
            fixAttributes(in: range, of: string)
        #endif
        }
    }

    /// The object replacement character a placeholder image renders as,
    /// searched for in `range` clamped to `text`: a range the map cannot place
    /// finds nothing (`NSNotFound`) instead of raising NSRangeException.
    static func placeholderRange(in text: NSString, within range: NSRange) -> NSRange {
        let start = min(max(range.location, 0), text.length)
        let end = min(max(range.location + range.length, start), text.length)
        return text.range(of: "\u{FFFC}", options: [], range: NSRange(location: start, length: end - start))
    }

    /// `adjusted[i]` placed at index `sources[i]` of `count` slots.
    // MARK: - Code Block Panels

    /// One panel per `.codeBlock` token, in token order (the order of
    /// `RenderResult.codeBlockRanges`).
    ///
    /// Stripping drops the newline before a closing fence, so a block whose
    /// last line is empty ends its displayed code with the previous line's
    /// terminator, or shows no code at all (`"```\n```"`). The one exception
    /// is the empty line a new block keeps addressable (`"```\n\n```"` →
    /// `"\n"`), whose newline is that line's own terminator. The source
    /// tells them apart: after the code's final newline, an empty last line
    /// still begins in the source, where the exception reaches the fence.
    /// So does the empty line after a fence that never closes, which ends
    /// the source.
    static func codeBlockPanels(_ tokens: [Token], rendered: NSString, source: NSString, positionMap: PositionMap) -> [CodeBlockPanel] {
        tokens.filter { $0.kind == .codeBlock }.map { token in
            let range = token.range
            guard range.location >= 0, NSMaxRange(range) <= rendered.length else { return CodeBlockPanel(range: range) }
            guard range.length > 0 else { return CodeBlockPanel(range: range, endsWithEmptyLine: true) }
            let lastChar = rendered.character(at: NSMaxRange(range) - 1)
            guard lastChar == 0x0A || lastChar == 0x0D else { return CodeBlockPanel(range: range) }
            let newline = positionMap.sourcePosition(fromRendered: NSMaxRange(range) - 1)
            var next = newline + 1
            if newline < source.length, source.character(at: newline) == 0x0D,
               next < source.length, source.character(at: next) == 0x0A {
                next += 1
            }
            // A newline that ends the source ends a fence that never closes:
            // the empty line after it is the block's own last line.
            let endsWithEmptyLine = next >= source.length || [0x0A, 0x0D].contains(source.character(at: next))
            return CodeBlockPanel(range: range, endsWithEmptyLine: endsWithEmptyLine)
        }
    }

    /// The panel of the last source token when it is a fence that never
    /// closes and strips to no text: an empty range at the end of the
    /// rendered text, whose empty last line the block is. Nil otherwise.
    static func emptyOpenCodeBlockPanel(_ sourceTokens: [Token], rendered: [Token?], source: NSString,
                                        renderedLength: Int, positionMap: PositionMap) -> CodeBlockPanel? {
        guard let index = sourceTokens.indices.last(where: { sourceTokens[$0].kind == .codeBlock }),
              index < rendered.count, rendered[index] == nil else { return nil }
        let range = sourceTokens[index].range
        guard NSMaxRange(range) == source.length,
              positionMap.renderedPosition(fromSource: range.location) == renderedLength,
              FencedCodeBlock(token: source.substring(with: range) as NSString)?.isClosed == false else { return nil }
        return CodeBlockPanel(range: NSRange(location: renderedLength, length: 0), endsWithEmptyLine: true)
    }

    /// The paragraph before an empty open block's panel keeps the block's
    /// opening margin below it, as a block's first paragraph keeps it above.
    private func reserveEmptyOpenBlockMargin(in output: NSMutableAttributedString) {
        let text = output.string as NSString
        guard text.length > 0 else { return }
        let paragraph = text.paragraphRange(for: NSRange(location: text.length - 1, length: 0))
        let style = output.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
        guard let updated = style.mutableCopy() as? NSMutableParagraphStyle else { return }
        updated.paragraphSpacing = max(style.paragraphSpacing, styler.paragraphSpacing + CodeBlockLayout.paragraphSpacing)
        output.addAttribute(.paragraphStyle, value: updated, range: paragraph)
    }

    /// `tokens` with each code block that ends with an empty line extended
    /// over that line's terminator, when the text has one, so the line takes
    /// the code font and the block's closing margin.
    static func extendingCodeBlocks(_ tokens: [Token], to panels: [CodeBlockPanel], in text: NSString) -> [Token] {
        let extended = Dictionary(panels.compactMap { panel -> (NSRange, NSRange)? in
            let start = NSMaxRange(panel.range)
            guard panel.endsWithEmptyLine, start < text.length else { return nil }
            let line = text.paragraphRange(for: NSRange(location: start, length: 0))
            guard line.location == start else { return nil }
            return (panel.range, NSRange(location: panel.range.location, length: NSMaxRange(line) - panel.range.location))
        }, uniquingKeysWith: { first, _ in first })
        guard !extended.isEmpty else { return tokens }
        return tokens.map { token in
            guard token.kind == .codeBlock, let range = extended[token.range] else { return token }
            return Token(range: range, kind: token.kind, prefixLength: token.prefixLength, nestingLevel: token.nestingLevel)
        }
    }

    /// A block that ends with an empty line at the end of the text continues
    /// into the extra line fragment, which sits below its last paragraph's
    /// spacing: that paragraph keeps ordinary spacing so the empty line
    /// follows at line pitch, and nothing follows that needs the margin.
    private func releaseCodeBlockEndSpacing(_ panels: [CodeBlockPanel], in output: NSMutableAttributedString) {
        let text = output.string as NSString
        for panel in panels where panel.endsWithEmptyLine && panel.range.length > 0 && NSMaxRange(panel.range) == text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: NSMaxRange(panel.range) - 1, length: 0))
            guard let style = output.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
                  style.paragraphSpacing != styler.paragraphSpacing,
                  let updated = style.mutableCopy() as? NSMutableParagraphStyle else { continue }
            updated.paragraphSpacing = styler.paragraphSpacing
            output.addAttribute(.paragraphStyle, value: updated, range: paragraph)
        }
    }

    private static func aligned(_ adjusted: [Token], sources: [Int]?, count: Int) -> [Token?] {
        guard let sources else { return [] }
        var tokens = [Token?](repeating: nil, count: count)
        for (token, source) in zip(adjusted, sources) { tokens[source] = token }
        return tokens
    }

    /// `string.fixAttributes(in: range)`: font fallback, one paragraph style
    /// per paragraph, attachments only on U+FFFC. `fixAttributes(in:)` first
    /// fixes glyph-info attributes, which Render never sets, by scanning every
    /// attribute run of the whole string; per edit, that scan alone would make
    /// rendering quadratic. On macOS the three remaining fixes run directly,
    /// in `fixAttributes(in:)`'s order.
    static func fixAttributes(in range: NSRange, of string: NSMutableAttributedString) {
        guard range.length > 0 else { return }
        #if os(macOS)
        string.fixFontAttribute(in: range)
        string.fixParagraphStyleAttribute(in: range)
        string.fixAttachmentAttribute(in: range)
        #else
        fixAttributesLocally(in: range, of: string)
        #endif
    }

    /// `fixAttributes(in:)` applied to a copy of the paragraphs around `range`
    /// (UIKit has no public per-attribute fixes), so the glyph-info scan
    /// covers only that copy. The copy includes the neighboring paragraphs:
    /// font fallback extends a fix to whole composed character sequences, and
    /// a sequence can continue past a line break (a newline followed by U+FE0E).
    static func fixAttributesLocally(in range: NSRange, of string: NSMutableAttributedString) {
        guard range.length > 0 else { return }
        let text = string.string as NSString
        let paragraphs = text.paragraphRange(for: range)
        let start = paragraphs.location > 0 ? text.paragraphRange(for: NSRange(location: paragraphs.location - 1, length: 0)).location : 0
        let end = NSMaxRange(paragraphs) < text.length ? NSMaxRange(text.paragraphRange(for: NSRange(location: NSMaxRange(paragraphs), length: 0))) : text.length
        let context = NSRange(location: start, length: end - start)
        guard context.length < text.length else {
            string.fixAttributes(in: range)
            return
        }
        let original = string.attributedSubstring(from: context)
        let piece = NSMutableAttributedString(attributedString: original)
        piece.fixAttributes(in: NSRange(location: range.location - context.location, length: range.length))
        if !piece.isEqual(to: original) {
            string.replaceCharacters(in: context, with: piece)
        }
    }

    // MARK: - Soft Break Joining

    /// Line-structured token kinds: lines touched by these keep their newlines.
    /// (`.blockquote` gets a same-depth, non-blank-content exception inside
    /// `joinSoftBreaks` — two `>` lines at the same nesting depth are one
    /// CommonMark paragraph. Not `private` because `SyntaxStripper` shares
    /// this set for its own hard-break-marker line scan.)
    static let lineStructuredKinds: Set<TokenKind> = [
        .codeBlock, .frontmatter, .horizontalRule, .footnoteDefinition,
        .list, .taskChecked, .taskUnchecked, .blockquote,
        .h1, .h2, .h3, .h4, .h5, .h6,
        .tableHeader, .tableSeparator, .tableRow
    ]

    /// A line whose content is empty once leading/trailing spaces and tabs
    /// are trimmed is blank per CommonMark, even if it isn't zero-length
    /// (e.g. a line containing only spaces).
    private static func isBlankLine(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Replaces soft line breaks with spaces so paragraphs flow to the window
    /// width (CommonMark semantics). A newline is soft when it sits between two
    /// non-blank plain-prose lines, is not a hard break (trailing `  ` or `\`),
    /// and is outside the raw editing block. Two blockquote lines at the same
    /// nesting depth are also soft-joinable, as long as neither is blank once
    /// its `>` marker chain is stripped (a bare `>` continuation line is a
    /// blank line inside the quote, and still breaks the paragraph). All
    /// substitutions are same-length, so every previously computed range
    /// stays valid.
    private func joinSoftBreaks(
        in cleanedText: String,
        source: String,
        tokens: [Token],
        positionMap: PositionMap,
        editingBlockRange: NSRange?,
        preserveQuotePhotoLines: Bool,
        preservedLineRanges: [NSRange]
    ) -> String {
        let nsSource = source as NSString
        guard nsSource.length > 0 else { return cleanedText }

        let protectedRanges = RangeSearchIndex(tokens
            .filter { Self.lineStructuredKinds.contains($0.kind) }
            .map(\.range) + preservedLineRanges)
        func isProtected(_ lineRange: NSRange) -> Bool {
            protectedRanges.intersects(lineRange)
        }
        let preservedLines = RangeSearchIndex(preservedLineRanges)
        // A blockquote line is blank *within the quote* when nothing but
        // whitespace follows its `>` marker chain — distinct from the raw
        // line being blank, since "> " itself is non-empty raw text.
        func blockquoteContentIsBlank(_ token: Token, lineRange: NSRange) -> Bool {
            let contentStart = token.range.location + token.prefixLength
            let contentEnd = lineRange.location + lineRange.length
            guard contentStart < contentEnd else { return true }
            let contentRange = NSRange(location: contentStart, length: contentEnd - contentStart)
            return Self.isBlankLine(nsSource.substring(with: contentRange))
        }

        // Collect line content ranges and the position of each terminating newline
        var lines: [(content: NSRange, newlinePos: Int?)] = []
        var loc = 0
        while loc < nsSource.length {
            var start = 0, end = 0, contentsEnd = 0
            nsSource.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                                  for: NSRange(location: loc, length: 0))
            lines.append((
                content: NSRange(location: start, length: contentsEnd - start),
                newlinePos: contentsEnd < end ? contentsEnd : nil
            ))
            guard end > loc else { break }  // safety
            loc = end
        }

        // The first blockquote token (in token order) intersecting each line's
        // content. Lines are sorted and disjoint, so each token visits only
        // the lines it overlaps instead of every line scanning every token.
        var lineQuotes = [Token?](repeating: nil, count: lines.count)
        for token in tokens where token.kind == .blockquote && token.range.length > 0 {
            var low = 0, high = lines.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(lines[middle].content) <= token.range.location { low = middle + 1 } else { high = middle }
            }
            var index = low
            while index < lines.count, lines[index].content.location < NSMaxRange(token.range) {
                if lineQuotes[index] == nil, NSIntersectionRange(token.range, lines[index].content).length > 0 {
                    lineQuotes[index] = token
                }
                index += 1
            }
        }

        let flowed = NSMutableString(string: cleanedText)
        for i in 0..<max(0, lines.count - 1) {
            let line = lines[i]
            let next = lines[i + 1]
            guard let newlinePos = line.newlinePos else { continue }

            // Preserve the raw block's own newlines and the boundary before it.
            if let block = editingBlockRange,
               NSLocationInRange(newlinePos, block) || NSLocationInRange(next.content.location, block) { continue }

            // Photos and literal examples keep their line boundaries even in
            // a quote whose surrounding prose otherwise soft-wraps.
            if preserveQuotePhotoLines,
               preservedLines.intersects(line.content) || preservedLines.intersects(next.content) { continue }

            // Same-depth, non-blank blockquote lines flow together even though
            // `.blockquote` is normally line-structured (protected).
            let sameDepthBlockquoteJoin: Bool = {
                guard let lineQuote = lineQuotes[i],
                      let nextQuote = lineQuotes[i + 1],
                      lineQuote.nestingLevel == nextQuote.nestingLevel else { return false }
                return !blockquoteContentIsBlank(lineQuote, lineRange: line.content)
                    && !blockquoteContentIsBlank(nextQuote, lineRange: next.content)
            }()

            if !sameDepthBlockquoteJoin {
                let lineText = nsSource.substring(with: line.content)
                let nextText = nsSource.substring(with: next.content)
                guard !Self.isBlankLine(lineText), !Self.isBlankLine(nextText),
                      !isProtected(line.content), !isProtected(next.content) else { continue }
            }

            // CommonMark hard breaks: trailing double space or odd trailing backslash count
            // (matches `SyntaxStripper`'s escaped-backslash parity rule).
            let lineText = nsSource.substring(with: line.content)
            var trailingBackslashes = 0
            var backIdx = line.content.location + line.content.length - 1
            while backIdx >= line.content.location, nsSource.character(at: backIdx) == 0x5C {
                trailingBackslashes += 1
                backIdx -= 1
            }
            if lineText.hasSuffix("  ") || trailingBackslashes % 2 == 1 { continue }

            let rendered = positionMap.renderedPosition(fromSource: newlinePos)
            guard rendered >= 0, rendered < flowed.length else { continue }
            let renderedChar = flowed.character(at: rendered)
            if renderedChar == 0x0A {
                flowed.replaceCharacters(in: NSRange(location: rendered, length: 1), with: " ")
            } else if renderedChar == 0x0D {
                if rendered + 1 < flowed.length, flowed.character(at: rendered + 1) == 0x0A {
                    // Preserve exact 2-unit UTF-16 length for CRLF so PositionMap and token ranges stay aligned.
                    flowed.replaceCharacters(in: NSRange(location: rendered, length: 2), with: " \u{200B}")
                } else {
                    flowed.replaceCharacters(in: NSRange(location: rendered, length: 1), with: " ")
                }
            }
        }
        return flowed as String
    }

    // MARK: - Table Grids

    /// One layout of the stripped text: steps 4–6 for one choice of
    /// tables shown in the fallback display.
    private struct Layout {
        let result: SyntaxStripper.Result
        let renderedTokens: [Token?]
        let output: NSMutableAttributedString
        let renderedEditingRange: NSRange?
        let codeBlockPanels: [CodeBlockPanel]
        let emptyOpenBlock: CodeBlockPanel?
    }

    /// A grid table's geometry in tab-location space (0 = the line
    /// fragment's start, after the text container's line fragment padding).
    struct TableGridMetrics {
        /// Each column's widest cell, rounded up to a whole point.
        let columnWidths: [CGFloat]
        /// Where each column's cell area starts: `cellPadding` past its left rule.
        let columnStarts: [CGFloat]
        let alignments: [TableLayout.ColumnAlignment]
        let cellPadding: CGFloat
        /// From the table's left edge (0) to its right edge.
        var tableWidth: CGFloat { columnStarts[columnStarts.count - 1] + columnWidths[columnWidths.count - 1] + cellPadding }
        /// The interior column rules, left to right.
        var columnRules: [CGFloat] { columnStarts.dropFirst().map { $0 - cellPadding } }

        /// One stop per column; each line's tab before cell `i` goes to stop `i`.
        var tabStops: [NSTextTab] {
            zip(alignments, zip(columnStarts, columnWidths)).map { alignment, column in
                switch alignment {
                case .left: NSTextTab(textAlignment: .left, location: column.0, options: [:])
                case .center: NSTextTab(textAlignment: .center, location: column.0 + column.1 / 2, options: [:])
                case .right: NSTextTab(textAlignment: .right, location: column.0 + column.1, options: [:])
                }
            }
        }
    }

    /// Horizontal padding on each side of a grid cell, as a fraction of `baseFontSize`.
    static let tableCellPaddingRatio: CGFloat = 0.7
    /// Horizontal padding on each side of a wrapped table's cell, as a
    /// fraction of `baseFontSize`: tighter than a grid's, so more tables keep whole words.
    static let wrappedTableCellPaddingRatio: CGFloat = 0.5
    /// Vertical padding above and below a grid row's text, as a fraction of `baseFontSize`.
    static let tableRowPaddingRatio: CGFloat = 0.3
    /// Space between a grid table's box and the text before and after it, as a fraction of `baseFontSize`.
    static let tableMarginRatio: CGFloat = 0.5
    /// How much narrower than the available width a grid table must be:
    /// layout rounds to fractions of a point, so a table measured to the
    /// exact width could still wrap a row.
    public static let tableWidthSlack: CGFloat = 1

    /// Whether a grid table `requiredWidth` wide fits `availableWidth` (nil: assume it fits).
    public static func tableFits(requiredWidth: CGFloat, availableWidth: CGFloat?) -> Bool {
        guard let availableWidth else { return true }
        return requiredWidth <= availableWidth - tableWidthSlack
    }

    /// `table`'s grid geometry measured from its styled cells in `output`,
    /// or nil when a line is not the tab-led line a grid strips it to.
    ///
    /// CoreText measures each cell as TextKit 2 lays it out (it is safe off
    /// the main thread); widths are measured every render and never cached,
    /// since fonts and their metrics differ between systems.
    func tableGridMetrics(of table: SyntaxStripper.Table, in output: NSAttributedString, positionMap: PositionMap) -> TableGridMetrics? {
        let columnCount = table.columnCount
        guard columnCount > 0, let lines = Self.gridCells(of: table, in: output, positionMap: positionMap) else { return nil }
        var widths = [CGFloat](repeating: 0, count: columnCount)
        for line in lines {
            for (column, cell) in line.enumerated() {
                widths[column] = max(widths[column], Self.typographicWidth(of: cell, in: output))
            }
        }
        let padding = Self.tableCellPaddingRatio * baseFontSize
        var starts: [CGFloat] = []
        var x = padding
        for width in widths {
            starts.append(x)
            x += width + 2 * padding
        }
        let alignments = (0..<columnCount).map { $0 < table.alignments.count ? table.alignments[$0] : .left }
        return TableGridMetrics(columnWidths: widths, columnStarts: starts, alignments: alignments, cellPadding: padding)
    }

    /// Each line's cells in a grid layout's `output` (rendered ranges between
    /// the tabs), or nil when a line is not the tab-led line a grid strips it
    /// to or has more cells than the table has columns.
    private static func gridCells(of table: SyntaxStripper.Table, in output: NSAttributedString, positionMap: PositionMap) -> [[NSRange]]? {
        let text = output.string as NSString
        var lines: [[NSRange]] = []
        for line in table.lines {
            let range = positionMap.renderedRange(fromSource: line)
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= text.length,
                  text.character(at: range.location) == 0x09 else { return nil }
            var cells: [NSRange] = []
            var start = range.location + 1
            while true {
                let rest = NSRange(location: start, length: NSMaxRange(range) - start)
                let tab = text.range(of: "\t", options: .literal, range: rest)
                let end = tab.location == NSNotFound ? NSMaxRange(range) : tab.location
                guard cells.count < table.columnCount else { return nil }
                cells.append(NSRange(location: start, length: end - start))
                guard tab.location != NSNotFound else { break }
                start = end + 1
            }
            lines.append(cells)
        }
        return lines
    }

    /// Whether one of `expandedTableRanges` reaches `table` (see there).
    private func isExpanded(_ table: SyntaxStripper.Table) -> Bool {
        let whole = NSUnionRange(table.lines[0], NSUnionRange(table.lines[table.lines.count - 1], table.delimiter))
        return expandedTableRanges.contains { Self.expandedRange($0, reachesTable: whole) }
    }

    /// Whether `range`, one of `expandedTableRanges`, reaches the table at
    /// `table` (its `TableLayout.sourceRange`): a non-empty range when they
    /// share a character, an empty range (a caret) when it lies anywhere
    /// from the table's first character through just after its last.
    public static func expandedRange(_ range: NSRange, reachesTable table: NSRange) -> Bool {
        range.length == 0
            ? range.location >= table.location && range.location <= NSMaxRange(table)
            : NSIntersectionRange(range, table).length > 0
    }

    /// `table`'s wrapped layout at `availableWidth`, its cells' styled text
    /// taken from `output`, a layout where it is a grid.
    private func wrappedTableLayout(of table: SyntaxStripper.Table, in output: NSAttributedString, positionMap: PositionMap,
                                    resolutions: [Int: MarkdownResolvedLink],
                                    tokens: [Token], renderedTokens: [Token?],
                                    source: NSString, availableWidth: CGFloat) -> WrappedTableLayout? {
        guard let lines = Self.gridCells(of: table, in: output, positionMap: positionMap) else { return nil }
        let tableSourceSpan = table.lines.reduce(table.delimiter) { NSUnionRange($0, $1) }
        let unresolvedColor = style.unresolvedLinkColor
        // The same resolutions as the rest of the render: parsed destinations, the resolver
        // for autolinks too.
        let resolvedLinks: [(renderedRange: NSRange, resolved: MarkdownResolvedLink)] = zip(tokens, renderedTokens).enumerated()
            .compactMap { index, pair -> (NSRange, MarkdownResolvedLink)? in
                let (sourceToken, renderedToken) = pair
                guard let renderedToken, NSIntersectionRange(sourceToken.range, tableSourceSpan).length > 0 else { return nil }
                switch sourceToken.kind {
                case .link, .wikiLink:
                    return resolutions[index].map { (renderedToken.range, $0) }
                case .autoLink:
                    let shown = output.attributedSubstring(from: renderedToken.range).string
                    return autolinkResolution(written: source.substring(with: sourceToken.range), shown: shown).map { (renderedToken.range, $0) }
                default:
                    return nil
                }
            }
        var rows: [[(text: NSAttributedString, sourceRange: NSRange)]] = []
        for (line, cells) in zip(table.lines, lines) {
            let sourceCells = MarkdownTableLine(source.substring(with: line) as NSString, recognizesWikiLinks: recognizesWikiLinks).cells
            rows.append(cells.enumerated().map { index, cell in
                let text = NSMutableAttributedString(attributedString: output.attributedSubstring(from: cell))
                let whole = NSRange(location: 0, length: text.length)
                text.removeAttribute(.paragraphStyle, range: whole)
                text.removeAttribute(.attachment, range: whole)
                for (renderedRange, resolved) in resolvedLinks {
                    let overlap = NSIntersectionRange(renderedRange, cell)
                    guard overlap.length > 0 else { continue }
                    let localRange = NSRange(location: overlap.location - cell.location, length: overlap.length)
                    text.addAttribute(.link, value: resolved.url, range: localRange)
                    if resolved.isUnresolved {
                        text.addAttribute(.foregroundColor, value: unresolvedColor, range: localRange)
                        text.addAttribute(.underlineStyle, value: Self.unresolvedUnderlineStyle, range: localRange)
                    }
                }
                let sourceRange = index < sourceCells.count
                    ? NSRange(location: line.location + sourceCells[index].location, length: sourceCells[index].length)
                    : NSRange(location: NSNotFound, length: 0)
                return (NSAttributedString(attributedString: text), sourceRange)
            })
        }
        let alpha = style.tableHeaderTintAlpha
        let bodyFont = monoFont(ofSize: styler.baseFontSize, family: styler.fontFamily)
        return WrappedTableLayout(rows: rows, columnCount: table.columnCount, alignments: table.alignments,
                                  availableWidth: availableWidth, baseFontSize: baseFontSize, lineSpacing: max(0, lineSpacing),
                                  bodyFont: bodyFont as CTFont,
                                  headerTint: alpha > 0 ? (PlatformColor.definedAppAccent ?? style.headingColor).withAlphaComponent(alpha) : nil)
    }

    /// The laid-out width of `range` of `string`, rounded up to a whole point.
    private static func typographicWidth(of range: NSRange, in string: NSAttributedString) -> CGFloat {
        guard range.length > 0 else { return 0 }
        let line = CTLineCreateWithAttributedString(string.attributedSubstring(from: range) as CFAttributedString)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    /// Gives every grid table's lines its tab stops and row spacing, and
    /// describes every table for the text views' decorations.
    private func applyTableGrids(_ tables: [SyntaxStripper.Table], metrics: [Int: TableGridMetrics], wrapped: [Int: WrappedTableLayout],
                                 to output: NSMutableAttributedString, positionMap: PositionMap) -> [TableLayout] {
        let text = output.string as NSString
        let rowPadding = Self.tableRowPaddingRatio * baseFontSize
        let margin = Self.tableMarginRatio * baseFontSize
        let alpha = style.tableHeaderTintAlpha
        // System colors can resolve here in the render's appearance (see `appearance`).
        let headerTint: PlatformColor? = alpha > 0 ? (PlatformColor.definedAppAccent ?? style.headingColor).withAlphaComponent(alpha) : nil
        return tables.compactMap { table in
            if table.display == .wrapped, let grid = wrapped[table.headerLocation] {
                return wrappedTable(table, grid, in: output, positionMap: positionMap, margin: margin, rowPadding: rowPadding,
                                    requiredWidth: metrics[table.headerLocation]?.tableWidth)
            }
            let lineRanges = table.lines.map { positionMap.renderedRange(fromSource: $0) }
            guard let header = lineRanges.first, header.length > 0, NSMaxRange(lineRanges[lineRanges.count - 1]) <= text.length else { return nil }
            let grid = table.display == .grid ? metrics[table.headerLocation] : nil
            if let grid {
                for (index, line) in lineRanges.enumerated() {
                    let paragraph = text.paragraphRange(for: line)
                    let existing = output.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
                    let style = (existing ?? .default).mutableCopy() as! NSMutableParagraphStyle
                    style.tabStops = grid.tabStops
                    style.defaultTabInterval = 0
                    style.firstLineHeadIndent = 0
                    style.headIndent = 0
                    // Rows are one line each; line spacing would sit inside
                    // the cell on one side only (TextKit 2 puts it above the line).
                    style.lineSpacing = 0
                    style.paragraphSpacingBefore = rowPadding + (index == 0 ? margin : 0)
                    style.paragraphSpacing = rowPadding + (index == lineRanges.count - 1 ? margin : 0)
                    output.addAttributes([.paragraphStyle: style, .markdownParagraphSpacing: CGFloat.zero,
                                          .markdownHeaderSpacing: CGFloat.zero], range: paragraph)
                }
            }
            let last = lineRanges[lineRanges.count - 1]
            let requiredWidth: CGFloat?
            switch table.display {
            case .grid, .wrapped, .fallback(canBeGrid: true): requiredWidth = metrics[table.headerLocation]?.tableWidth
            case .fallback(canBeGrid: false), .raw: requiredWidth = nil
            }
            return TableLayout(
                fullRange: NSRange(location: header.location, length: NSMaxRange(last) - header.location),
                sourceRange: table.lines.reduce(table.delimiter) { NSUnionRange($0, $1) },
                headerRange: header,
                rowRanges: lineRanges.dropFirst().filter { $0.length > 0 },
                isGrid: grid != nil,
                columnAlignments: grid?.alignments ?? [],
                columnRuleOffsets: grid?.columnRules ?? [],
                tableWidth: grid?.tableWidth ?? 0,
                requiredWidth: requiredWidth,
                rowVerticalPadding: grid == nil ? 0 : rowPadding,
                headerTint: headerTint,
                wrapped: nil
            )
        }
    }

    /// Sizes a wrapped table's placeholder line to the table and describes it.
    private func wrappedTable(_ table: SyntaxStripper.Table, _ grid: WrappedTableLayout, in output: NSMutableAttributedString,
                              positionMap: PositionMap, margin: CGFloat, rowPadding: CGFloat, requiredWidth: CGFloat?) -> TableLayout? {
        let text = output.string as NSString
        let location = positionMap.renderedPosition(fromSource: table.lines[0].location)
        guard location >= 0, location < text.length, text.character(at: location) == 0xFFFC else { return nil }
        let placeholder = NSRange(location: location, length: 1)
        let paragraph = text.paragraphRange(for: placeholder)
        let existing = output.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        let style = (existing ?? .default).mutableCopy() as! NSMutableParagraphStyle
        style.tabStops = []
        style.firstLineHeadIndent = 0
        style.headIndent = 0
        style.lineSpacing = 0
        style.lineHeightMultiple = 0
        style.minimumLineHeight = grid.size.height
        style.maximumLineHeight = grid.size.height
        style.paragraphSpacingBefore = margin
        style.paragraphSpacing = margin
        output.addAttributes([.paragraphStyle: style, .markdownParagraphSpacing: CGFloat.zero,
                              .markdownHeaderSpacing: CGFloat.zero], range: paragraph)
        // The character only reserves the space; the text view draws the table.
        output.addAttribute(.foregroundColor, value: PlatformColor.clear, range: placeholder)
        output.removeAttribute(.backgroundColor, range: placeholder)
        output.removeAttribute(.underlineStyle, range: placeholder)
        return TableLayout(
            fullRange: placeholder,
            sourceRange: table.lines.reduce(table.delimiter) { NSUnionRange($0, $1) },
            headerRange: placeholder,
            rowRanges: [],
            isGrid: false,
            columnAlignments: grid.columnAlignments,
            columnRuleOffsets: grid.columnRuleOffsets,
            tableWidth: grid.visibleWidth,
            requiredWidth: requiredWidth,
            rowVerticalPadding: rowPadding,
            headerTint: grid.headerTint,
            wrapped: grid
        )
    }
}

extension NSAttributedString.Key {
    static let renderedHorizontalRule = NSAttributedString.Key("Torrey.renderedHorizontalRule")
}

public extension NSAttributedString {
    /// Display anchors for thematic breaks inside the current TextKit viewport.
    func renderedHorizontalRules(in viewport: NSRange?) -> [NSRange] {
        let full = NSRange(location: 0, length: length)
        let visible = viewport.map { NSIntersectionRange($0, full) } ?? full
        guard visible.length > 0 else { return [] }
        var rules: [NSRange] = []
        enumerateAttribute(.renderedHorizontalRule, in: visible, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            if value != nil { rules.append(range) }
        }
        return rules
    }
}
