import Foundation
import Markdown
import Synchronization

/// An authored image, with ranges in the original string's UTF-16 coordinates.
/// Recognition uses CommonMark block/inline context; code and escaped examples
/// are never references. No file or network access occurs during parsing.
public struct MarkdownImageReference: Equatable, Sendable {
    /// How the reference is written.
    public enum Syntax: Equatable, Sendable {
        /// `![alt](destination)`.
        case standard
        /// `![[name]]`, `![[name|alt]]` or `![[name|400]]` (`\|` in a table). A numeric
        /// suffix is a display width hint in points: it caps the width and never upscales.
        case obsidianEmbed(widthHint: Int?)
    }

    public let sourceRange: NSRange
    /// The parser removes angle delimiters, Markdown escapes, and entities for standard
    /// references; Obsidian embed filenames remain literal as written (never percent-decoded
    /// and never `./`-stripped). Percent escapes remain intact: the filesystem owner decodes once.
    public let destination: String
    public let altText: String
    /// A top-level image paragraph, optionally containing further image lines. When
    /// embeds are recognized, the paragraph may also end in one italic caption line
    /// directly below the images (a legacy single-line `*caption*` form).
    /// Images in sentences, links, lists, quotes, and tables are not standalone.
    public let isStandalone: Bool
    /// An image occupying its own source line in a top-level paragraph.
    /// Unlike `isStandalone`, adjacent prose lines need not be separated by a
    /// blank line. Images inside sentences, links, lists, quotes or tables are excluded.
    public let isTopLevelImageLine: Bool
    public let syntax: Syntax
    /// Inside a list item, block quote or table cell (rather than a top-level paragraph or heading).
    public let isInContainer: Bool

    public init(sourceRange: NSRange, destination: String, altText: String,
                isStandalone: Bool, isTopLevelImageLine: Bool,
                syntax: Syntax = .standard, isInContainer: Bool = false) {
        self.sourceRange = sourceRange
        self.destination = destination
        self.altText = altText
        self.isStandalone = isStandalone
        self.isTopLevelImageLine = isTopLevelImageLine
        self.syntax = syntax
        self.isInContainer = isInContainer
    }
}

extension MarkdownImageReference {
    /// The same reference with other placement answers.
    fileprivate func with(isStandalone: Bool, isTopLevelImageLine: Bool) -> MarkdownImageReference {
        MarkdownImageReference(sourceRange: sourceRange, destination: destination, altText: altText,
                               isStandalone: isStandalone, isTopLevelImageLine: isTopLevelImageLine, syntax: syntax,
                               isInContainer: isInContainer)
    }

    /// Whether `node` sits in a list item, block quote or table.
    static func isInContainer(_ node: any Markup) -> Bool {
        var cursor = node.parent
        while let current = cursor {
            if current is ListItem || current is BlockQuote || current is Table { return true }
            cursor = current.parent
        }
        return false
    }
}

public enum MarkdownImageParser {
    /// Code and HTML ranges whose contents must remain literal while presenting
    /// images. Includes unfinished fences and code nested in lists or quotes.
    public static func literalRanges(in source: String, includeInline: Bool = true) -> [NSRange] {
        ParsedSource(source).literalRanges(includeInline: includeInline)
    }

    /// One swift-markdown parse of a source string that answers `literalRanges`
    /// and `references` without parsing again. A full parse dominates either
    /// query, so a caller that needs several answers for the same text (one
    /// render, say) builds one of these and shares it. Answers are computed on
    /// first use and kept; they equal the static functions' for `source`.
    ///
    /// Safe to share across threads: the parse and the answers kept from it
    /// are only read and written while a lock is held.
    public final class ParsedSource: Sendable {
        /// The text this parse describes.
        public let source: String
        private let state: Mutex<State>

        private struct ReferenceKey: Hashable {
            let recognizesFrontmatter: Bool
            let recognizesObsidianEmbeds: Bool
        }

        private struct State {
            /// Nil for answers supplied by `init(_:literalRanges:blockLiteralRanges:references:)`.
            let document: Document?
            let positions: SourcePositions?
            /// Code and HTML nodes, block and inline, in document order.
            let literals: [(node: any Markup, isBlock: Bool)]
            var literalRanges: [Bool: [NSRange]] = [:]
            var references: [ReferenceKey: [MarkdownImageReference]] = [:]
            /// Supplied answers only: photo blocks by embed recognition, and where the
            /// parsed body starts (links are then found in the body alone).
            var suppliedPhotoBlocks: [Bool: [NSRange]]?
            var bodyStart = 0
            var bodyParse: ParsedSource?
            var links: [MarkdownLinkSyntax]?
        }

        /// Parses `source` once.
        public init(_ source: String) {
            self.source = source
            let document = Document(parsing: source, options: [.disableSmartOpts])
            // One walk finds the literals for `literalRanges` and the block
            // literals whose lines `SourcePositions` must leave untouched.
            // Literals have no children, so the walk visits every node.
            var literals: [(node: any Markup, isBlock: Bool)] = []
            var pending: [any Markup] = [document]
            while let node = pending.popLast() {
                let isBlock = node is CodeBlock || node is HTMLBlock
                if isBlock || node is InlineCode || node is InlineHTML {
                    literals.append((node, isBlock))
                } else {
                    pending.append(contentsOf: node.children.reversed())
                }
            }
            let positions = SourcePositions(source, document: document, blockLiterals: literals.lazy.filter(\.isBlock).map(\.node))
            state = Mutex(State(document: document, positions: positions, literals: literals))
        }

        /// Answers an earlier parse already established, without parsing:
        /// for a slice of a parsed document whose literal ranges and images
        /// are known, rebased to the slice. `literalRanges` and
        /// `blockLiteralRanges` answer `literalRanges(includeInline:)` with
        /// `true` and `false`; `references` answers both frontmatter settings,
        /// so it suits slices without frontmatter.
        public init(_ source: String, literalRanges: [NSRange], blockLiteralRanges: [NSRange],
                    references: [MarkdownImageReference]) {
            self.source = source
            state = Mutex(State(
                document: nil, positions: nil, literals: [],
                literalRanges: [true: literalRanges, false: blockLiteralRanges],
                references: [
                    ReferenceKey(recognizesFrontmatter: true, recognizesObsidianEmbeds: false): references,
                    ReferenceKey(recognizesFrontmatter: false, recognizesObsidianEmbeds: false): references,
                    ReferenceKey(recognizesFrontmatter: true, recognizesObsidianEmbeds: true): references,
                    ReferenceKey(recognizesFrontmatter: false, recognizesObsidianEmbeds: true): references
                ]
            ))
        }

        /// Answers a body parse established, rebased to `source` (whose first `bodyStart`
        /// code units, a metadata prefix, the body parse did not see): references and photo
        /// blocks for each embed setting, so a skipped prefix keeps embeds and photo blocks.
        package init(_ source: String, literalRanges: [NSRange], blockLiteralRanges: [NSRange],
                     referencesByEmbeds: [Bool: [MarkdownImageReference]], photoBlocksByEmbeds: [Bool: [NSRange]],
                     bodyStart: Int, bodyParse: ParsedSource) {
            self.source = source
            var references: [ReferenceKey: [MarkdownImageReference]] = [:]
            for frontmatter in [true, false] {
                for embeds in [true, false] {
                    references[ReferenceKey(recognizesFrontmatter: frontmatter, recognizesObsidianEmbeds: embeds)] = referencesByEmbeds[embeds] ?? []
                }
            }
            state = Mutex(State(document: nil, positions: nil, literals: [],
                                literalRanges: [true: literalRanges, false: blockLiteralRanges],
                                references: references, suppliedPhotoBlocks: photoBlocksByEmbeds, bodyStart: bodyStart, bodyParse: bodyParse))
        }

        private static func computeLiteralRanges(_ state: inout State, includeInline: Bool) -> [NSRange] {
            if let cached = state.literalRanges[includeInline] { return cached }
            guard state.document != nil, let positions = state.positions else { return [] }
            // Both answers at once: inline literals have no children, so a
            // walk for block literals alone meets them in this same order.
            var ranges: [NSRange] = [], blockRanges: [NSRange] = []
            for literal in state.literals {
                guard let range = positions.range(of: literal.node) else { continue }
                ranges.append(range)
                if literal.isBlock { blockRanges.append(range) }
            }
            state.literalRanges = [true: ranges, false: blockRanges]
            return includeInline ? ranges : blockRanges
        }

        /// Same as `MarkdownImageParser.literalRanges(in: source, includeInline:)`.
        public func literalRanges(includeInline: Bool = true) -> [NSRange] {
            state.withLock { state -> [NSRange] in
                Self.computeLiteralRanges(&state, includeInline: includeInline)
            }
        }

        /// Same as `MarkdownImageParser.references(in: source, recognizesFrontmatter:recognizesObsidianEmbeds:)`.
        public func references(recognizesFrontmatter: Bool = true,
                               recognizesObsidianEmbeds: Bool = false) -> [MarkdownImageReference] {
            let source = source
            let key = ReferenceKey(recognizesFrontmatter: recognizesFrontmatter,
                                   recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            return state.withLock { state -> [MarkdownImageReference] in
                if let cached = state.references[key] { return cached }
                guard !source.isEmpty, let document = state.document, let positions = state.positions else { return [] }
                let frontmatter = recognizesFrontmatter ? MarkdownFrontmatter.range(in: source) : nil
                var pending: [any Markup] = [document]
                var references: [MarkdownImageReference] = []
                while let node = pending.popLast() {
                    if let image = node as? Markdown.Image,
                       let sourceRange = positions.range(of: image),
                       frontmatter.map({ NSIntersectionRange($0, sourceRange).length == 0 }) ?? true {
                        let paragraph = image.parent as? Paragraph
                        let topLevelImageLine = paragraph?.parent is Document && positions.isWholeLine(sourceRange)
                        let standalone = topLevelImageLine && paragraph?.children.allSatisfy {
                            $0 is Markdown.Image || $0 is SoftBreak || $0 is LineBreak || ($0 as? Markdown.Text)?.string.isEmpty == true
                        } == true
                        references.append(MarkdownImageReference(
                            sourceRange: sourceRange, destination: image.source ?? "",
                            altText: image.plainText, isStandalone: standalone, isTopLevelImageLine: topLevelImageLine,
                            syntax: .standard, isInContainer: MarkdownImageReference.isInContainer(image)
                        ))
                        // An image's alt text may contain inline nodes; it does not
                        // represent additional, independently displayed photos.
                        continue
                    }
                    pending.append(contentsOf: node.children.reversed())
                }

                if recognizesObsidianEmbeds {
                    let literals = Self.computeLiteralRanges(&state, includeInline: true)
                    references = MarkdownImageParser.mergingObsidianEmbeds(
                        in: source,
                        document: document,
                        positions: positions,
                        frontmatter: frontmatter,
                        literalRanges: literals,
                        standardReferences: references
                    )
                } else {
                    references.sort { $0.sourceRange.location < $1.sourceRange.location }
                }

                state.references[key] = references
                return references
            }
        }

        /// Same as `MarkdownImageParser.links(in: source)`, also for answers supplied by
        /// `init(_:literalRanges:blockLiteralRanges:references:)` (which parse here for it).
        public func links() -> [MarkdownLinkSyntax] {
            let ns = source as NSString
            return state.withLock { state -> [MarkdownLinkSyntax] in
                if let links = state.links { return links }
                guard let document = state.document, let positions = state.positions else {
                    let start = state.bodyStart
                    let links = start < ns.length
                        ? (state.bodyParse ?? ParsedSource(ns.substring(from: start))).links().map { $0.shifted(by: start) } : []
                    state.links = links
                    return links
                }
                var result: [MarkdownLinkSyntax] = []
                var pending: [any Markup] = [document]
                while let node = pending.popLast() {
                    if node is CodeBlock || node is HTMLBlock { continue }
                    if let link = node as? Link, let range = positions.range(of: link), range.length > 0 {
                        result.append(MarkdownLinkSyntax(range: range, destination: link.destination ?? "", in: ns))
                    }
                    pending.append(contentsOf: node.children.reversed())
                }
                let links = result.sorted { $0.range.location < $1.range.location }
                state.links = links
                return links
            }
        }

        /// Same as `MarkdownImageParser.photoBlocks(in: source, recognizesFrontmatter:recognizesObsidianEmbeds:)`.
        public func photoBlocks(recognizesFrontmatter: Bool = true, recognizesObsidianEmbeds: Bool = false) -> [NSRange] {
            let standalone = references(recognizesFrontmatter: recognizesFrontmatter,
                                        recognizesObsidianEmbeds: recognizesObsidianEmbeds).filter(\.isStandalone)
            guard !standalone.isEmpty else { return [] }
            let ns = source as NSString
            return state.withLock { state -> [NSRange] in
                if let supplied = state.suppliedPhotoBlocks { return supplied[recognizesObsidianEmbeds] ?? [] }
                guard let document = state.document, let positions = state.positions else { return [] }
                var blocks: [NSRange] = []
                var next = 0
                for block in document.children {
                    guard block is Paragraph, let range = positions.range(of: block), range.length > 0 else { continue }
                    while next < standalone.count, standalone[next].sourceRange.location < range.location { next += 1 }
                    guard next < standalone.count, NSMaxRange(standalone[next].sourceRange) <= NSMaxRange(range) else { continue }
                    let start = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
                    var contentsEnd = 0
                    ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                                    for: NSRange(location: NSMaxRange(range) - 1, length: 0))
                    blocks.append(NSRange(location: start, length: contentsEnd - start))
                }
                return blocks
            }
        }
    }

    /// Every link CommonMark finds in `source` (inline, reference and autolinks, nested
    /// ones included), outside code and HTML, in source order. No network access.
    public static func links(in source: String) -> [MarkdownLinkSyntax] {
        guard !source.isEmpty else { return [] }
        return ParsedSource(source).links()
    }

    /// The source of each top-level photo block: a paragraph whose images are standalone
    /// (`isStandalone`), with any caption line it holds. Each range runs from the start of
    /// the paragraph's first line to the end of its last line's content (no terminator).
    public static func photoBlocks(in source: String, recognizesFrontmatter: Bool = true,
                                   recognizesObsidianEmbeds: Bool = false) -> [NSRange] {
        guard !source.isEmpty else { return [] }
        return ParsedSource(source).photoBlocks(recognizesFrontmatter: recognizesFrontmatter,
                                                recognizesObsidianEmbeds: recognizesObsidianEmbeds)
    }

    /// Contexts that cannot be split by inserting a generated standalone block.
    public static func allowsBlockInsertion(in source: String, at location: Int,
                                            recognizesObsidianEmbeds: Bool = false) -> Bool {
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let positions = SourcePositions(source, document: document)
        var pending: [any Markup] = [document]
        while let node = pending.popLast() {
            if node is CodeBlock || node is HTMLBlock || node is InlineCode || node is InlineHTML || node is Link || node is Markdown.Image || node is Table {
                if let range = positions.range(of: node), location > range.location && location < NSMaxRange(range) { return false }
            }
            pending.append(contentsOf: node.children)
        }
        if recognizesObsidianEmbeds {
            for ref in ParsedSource(source).references(recognizesFrontmatter: true, recognizesObsidianEmbeds: true) {
                if location > ref.sourceRange.location && location < NSMaxRange(ref.sourceRange) { return false }
            }
        }
        return true
    }

    /// Authored line boundaries in top-level prose, plus whole-block edges.
    /// Visual wraps and protected Markdown interiors are never drop targets.
    public static func blockInsertionLocations(in source: String,
                                               recognizesFrontmatter: Bool = true,
                                               recognizesObsidianEmbeds: Bool = false) -> [Int] {
        let parsed = recognizesObsidianEmbeds ? ParsedSource(source) : nil
        let embedRanges = parsed?.references(recognizesFrontmatter: recognizesFrontmatter, recognizesObsidianEmbeds: true)
            .filter { $0.syntax != .standard }
            .map(\.sourceRange) ?? []
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let positions = SourcePositions(source, document: document)
        let ns = source as NSString
        let frontmatter = recognizesFrontmatter ? MarkdownFrontmatter.range(in: source) : nil
        let minimum = frontmatter.map(NSMaxRange) ?? 0
        var locations: Set<Int> = [minimum, ns.length]
        for block in document.children {
            guard let range = positions.range(of: block), range.length > 0 else { continue }
            let start = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
            let end = NSMaxRange(ns.lineRange(for: NSRange(location: NSMaxRange(range) - 1, length: 0)))
            if start >= minimum { locations.insert(start) }
            if end >= minimum { locations.insert(end) }
            if block is Paragraph {
                var nodes = Array(block.children)
                var protected: [NSRange] = embedRanges.filter { NSIntersectionRange($0, NSRange(location: start, length: end - start)).length > 0 }
                while let node = nodes.popLast() {
                    if node is InlineCode || node is InlineHTML || node is Link || node is Markdown.Image
                        || node is Emphasis || node is Strong || node is Strikethrough,
                       let range = positions.range(of: node) { protected.append(range) }
                    else { nodes.append(contentsOf: node.children) }
                }
                var next = NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0)))
                while next < end {
                    if next >= minimum, !protected.contains(where: { next > $0.location && next < NSMaxRange($0) }) { locations.insert(next) }
                    let following = NSMaxRange(ns.lineRange(for: NSRange(location: next, length: 0)))
                    guard following > next else { break }
                    next = following
                }
            }
        }
        // A caption belongs to the photo line above it: no boundary between them.
        if let parsed {
            let references = parsed.references(recognizesFrontmatter: recognizesFrontmatter, recognizesObsidianEmbeds: true)
            for block in parsed.photoBlocks(recognizesFrontmatter: recognizesFrontmatter, recognizesObsidianEmbeds: true) {
                let last = ns.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
                if last.location > block.location,
                   !references.contains(where: { NSIntersectionRange($0.sourceRange, last).length > 0 }) {
                    locations.remove(last.location)
                }
            }
        }
        return locations.sorted()
    }

    /// Authored paragraphs and list items for native reordering. Visual wraps remain
    /// one row; source line breaks separate prose and photo rows, and every list item
    /// (nested ones too) is its own row. Quotes, code, tables and multiline inline
    /// constructs stay whole.
    public static func reorderableBlockRanges(in source: String,
                                              recognizesFrontmatter: Bool = true,
                                              recognizesObsidianEmbeds: Bool = false) -> [NSRange] {
        reorderableBlocks(in: source, recognizesFrontmatter: recognizesFrontmatter,
                          recognizesObsidianEmbeds: recognizesObsidianEmbeds).map(\.range)
    }

    /// `reorderableBlockRanges` with, per row, whether the parser reads it as a list item
    /// (at any depth). A list item row is never part of a quote, so this is not a text match.
    public static func reorderableBlocks(in source: String,
                                         recognizesFrontmatter: Bool = true,
                                         recognizesObsidianEmbeds: Bool = false) -> [(range: NSRange, isListItem: Bool)] {
        reorderableRows(in: source, recognizesFrontmatter: recognizesFrontmatter,
                        recognizesObsidianEmbeds: recognizesObsidianEmbeds, splitsItemBlocks: false)
    }

    /// The rows behind `reorderableBlocks`. With `splitsItemBlocks`, every block of an item
    /// after its first starts its own row: `preservesReorderedBlocks` compares documents this
    /// way, because moving a nested item can make its parent's blocks adjacent.
    private static func reorderableRows(in source: String,
                                        recognizesFrontmatter: Bool,
                                        recognizesObsidianEmbeds: Bool,
                                        splitsItemBlocks: Bool) -> [(range: NSRange, isListItem: Bool)] {
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let positions = SourcePositions(source, document: document)
        let ns = source as NSString
        let minimum = recognizesFrontmatter ? MarkdownFrontmatter.range(in: source).map(NSMaxRange) ?? 0 : 0
        let boundaries = blockInsertionLocations(in: source, recognizesFrontmatter: recognizesFrontmatter,
                                                 recognizesObsidianEmbeds: recognizesObsidianEmbeds)
        var result: [(range: NSRange, isListItem: Bool)] = []
        func append(_ range: NSRange, isListItem: Bool = false) {
            var start = range.location, end = NSMaxRange(range)
            while start < end, [UInt16(10), 13].contains(ns.character(at: start)) { start += 1 }
            // Keep indentation, but exclude trailing line separators from the block.
            start = ns.lineRange(for: NSRange(location: start, length: 0)).location
            while end > start, ns.character(at: end - 1) == 10 || ns.character(at: end - 1) == 13 { end -= 1 }
            if end > start, start >= minimum { result.append((NSRange(location: start, length: end - start), isListItem)) }
        }
        /// First-line starts of the items of `list` and of lists nested directly in its items
        /// (`items`), and of the blocks that follow a nested list inside an item (`continuations`:
        /// they belong to the outer item, not to the nested child above them).
        /// Containers inside an item (quotes, code) are not entered: they stay in the item's row.
        func listLineStarts(of list: any Markup) -> (items: Set<Int>, continuations: Set<Int>) {
            var items: Set<Int> = [], continuations: Set<Int> = []
            var pending: [any Markup] = [list]
            while let current = pending.popLast() {
                for item in current.children where item is ListItem {
                    if let start = positions.lineStart(of: item) { items.insert(start) }
                    var seenNestedList = false
                    for (index, child) in item.children.enumerated() {
                        if child is UnorderedList || child is OrderedList {
                            seenNestedList = true
                            pending.append(child)
                        } else if seenNestedList || (splitsItemBlocks && index > 0), let start = positions.lineStart(of: child) {
                            continuations.insert(start)
                        }
                    }
                }
            }
            return (items, continuations)
        }
        for block in document.children {
            guard let range = positions.range(of: block), range.length > 0, range.location >= minimum else { continue }
            let full = ns.lineRange(for: range)
            var cursor = full.location
            if block is Paragraph {
                for boundary in boundaries where boundary > cursor && boundary < NSMaxRange(full) {
                    append(NSRange(location: cursor, length: boundary - cursor))
                    cursor = boundary
                }
            } else if block is UnorderedList || block is OrderedList {
                // Every item, at every depth, is its own row (as in Lists mode).
                let (items, continuations) = listLineStarts(of: block)
                var cursorIsItem = true
                for start in items.union(continuations).sorted() where start > cursor && start < NSMaxRange(full) {
                    append(NSRange(location: cursor, length: start - cursor), isListItem: cursorIsItem)
                    cursor = start
                    cursorIsItem = items.contains(start)
                }
                if cursor < NSMaxRange(full) {
                    append(NSRange(location: cursor, length: NSMaxRange(full) - cursor), isListItem: cursorIsItem)
                }
                continue
            }
            if cursor < NSMaxRange(full) {
                append(NSRange(location: cursor, length: NSMaxRange(full) - cursor))
            }
        }
        return result
    }

    /// Refuse moves that would reinterpret a list, fence, heading or other block
    /// because its new neighbors no longer provide the required separators.
    ///
    /// `reordering` is the intended permutation: the source's public row ranges (as
    /// `reorderableBlockRanges` returns them) and the indices of those rows in the order the
    /// result lays them out. With it, the result's rows must equal the source's, regrouped in
    /// that order, position by position. Without it, the two are compared as sorted multisets.
    public static func preservesReorderedBlocks(_ result: String, from source: String,
                                                recognizesFrontmatter: Bool,
                                                recognizesObsidianEmbeds: Bool = false,
                                                reordering: (ranges: [NSRange], order: [Int])? = nil) -> Bool {
        /// Per comparison row, in document order: where it starts and its signature.
        func signatures(_ text: String) -> [(location: Int, signature: String)] {
            let document = Document(parsing: text, options: [.disableSmartOpts])
            let positions = SourcePositions(text, document: document)
            let blocks = document.children.compactMap { block -> (NSRange, String)? in
                // Ordered and unordered lists are one kind: an item moved beside the other
                // type stays a list item (as in Lists mode), whereas turning into text does not.
                positions.range(of: block).map { ($0, block is UnorderedList || block is OrderedList ? "List" : String(describing: type(of: block))) }
            }
            let rows = reorderableRows(in: text, recognizesFrontmatter: recognizesFrontmatter,
                                       recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                                       splitsItemBlocks: true).map(\.range)
            // The blocks nested in each row (list items, their paragraphs, code, quotes), so a row
            // whose inner blocks a new parent would reinterpret does not match. Containers count by
            // kind; every other block by its structural dump (node types and literal text, no
            // positions; detached, as the dump draws edges by sibling position). Lists are left
            // out (a nested list starts on whichever item is first) and tables are not entered.
            var inner = [[String]](repeating: [], count: rows.count)
            func collect(_ node: any Markup) {
                for child in node.children where child is BlockMarkup {
                    if !(child is UnorderedList || child is OrderedList), let line = positions.lineStart(of: child) {
                        var low = 0, high = rows.count
                        while low < high {
                            let mid = (low + high) / 2
                            if NSMaxRange(rows[mid]) <= line { low = mid + 1 } else { high = mid }
                        }
                        if low < rows.count, rows[low].location <= line {
                            let isContainer = child is ListItem || child is BlockQuote
                            inner[low].append(isContainer ? String(describing: type(of: child))
                                              : child.detachedFromParent.debugDescription())
                        }
                    }
                    if !(child is Table) { collect(child) }
                }
            }
            for block in document.children where !(block is Table) { collect(block) }
            return rows.enumerated().map { index, range in
                let kind = blocks.first { NSIntersectionRange($0.0, range).length > 0 }?.1 ?? ""
                return (range.location, kind + "\u{0}" + inner[index].joined(separator: "\u{1}") + "\u{0}" + (text as NSString).substring(with: range))
            }
        }
        let after = signatures(result).map(\.signature)
        let before = signatures(source)
        if let (ranges, order) = reordering {
            // Both lists are in document order, so one pass finds each row's public row.
            var groups = [[String]](repeating: [], count: ranges.count)
            var owner = 0
            for row in before {
                while owner < ranges.count, NSMaxRange(ranges[owner]) <= row.location { owner += 1 }
                guard owner < ranges.count, NSLocationInRange(row.location, ranges[owner]) else { return false }
                groups[owner].append(row.signature)
            }
            guard Set(order).count == order.count, order.allSatisfy(groups.indices.contains) else { return false }
            guard sameUnits(after, order.flatMap { groups[$0] }) else { return false }
        } else {
            guard sameUnits(after.sorted(), before.map(\.signature).sorted()) else { return false }
        }
        // Rows of one photo block are joined by a single line break: a move that puts
        // another row between them, or one of them beside prose, changes the block.
        guard recognizesObsidianEmbeds else { return true }
        func photoBlocks(_ text: String) -> [String] {
            MarkdownImageParser.photoBlocks(in: text, recognizesFrontmatter: recognizesFrontmatter, recognizesObsidianEmbeds: true)
                .map { (text as NSString).substring(with: $0) }.sorted()
        }
        return sameUnits(photoBlocks(result), photoBlocks(source))
    }

    /// Code-unit equality of two lists of strings (`==` would accept canonical equivalents).
    private static func sameUnits(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { ($0 as NSString).length == ($1 as NSString).length && ($0 as NSString).isEqual(to: $1)
            && $0.utf16.elementsEqual($1.utf16) }
    }

    public static func references(in source: String,
                                  recognizesFrontmatter: Bool = true,
                                  recognizesObsidianEmbeds: Bool = false) -> [MarkdownImageReference] {
        guard !source.isEmpty else { return [] }
        return ParsedSource(source).references(recognizesFrontmatter: recognizesFrontmatter,
                                               recognizesObsidianEmbeds: recognizesObsidianEmbeds)
    }

    // MARK: - Opt-In Obsidian Embed Scanning (`![[...]]`)

    private static func isEmbedLineBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    private static func trimEmbedWhitespace(in ns: NSString, range: NSRange) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start < end {
            let ch = ns.character(at: start)
            if ch == 0x20 || ch == 0x09 { start += 1 } else { break }
        }
        while end > start {
            let ch = ns.character(at: end - 1)
            if ch == 0x20 || ch == 0x09 { end -= 1 } else { break }
        }
        return NSRange(location: start, length: end - start)
    }

    private struct ParsedEmbed {
        let range: NSRange
        let destination: String
        let altText: String
        let syntax: MarkdownImageReference.Syntax
        /// The interior's first `|` is not backslash-escaped. A GFM table splits its cell there.
        let hasBarePipe: Bool
    }

    private static func parseObsidianEmbed(in ns: NSString, at open: Int) -> ParsedEmbed? {
        let length = ns.length
        guard open >= 0, open + 5 < length,
              ns.character(at: open) == 0x21,      // !
              ns.character(at: open + 1) == 0x5B,  // [
              ns.character(at: open + 2) == 0x5B   // [
        else { return nil }

        // Odd run of `\` before `!` escapes the `!` (`\![[...]]` is literal).
        var backslashes = 0
        var lookbehind = open - 1
        while lookbehind >= 0, ns.character(at: lookbehind) == 0x5C {
            backslashes += 1
            lookbehind -= 1
        }
        guard backslashes.isMultiple(of: 2) else { return nil }

        let interiorStart = open + 3
        var closeStart = NSNotFound
        var cursor = interiorStart
        var runSlashes = 0
        while cursor < length {
            let ch = ns.character(at: cursor)
            if isEmbedLineBreak(ch) { return nil }
            if ch == 0x5D, runSlashes.isMultiple(of: 2) {
                guard cursor + 1 < length, ns.character(at: cursor + 1) == 0x5D else { return nil }
                closeStart = cursor
                break
            }
            runSlashes = ch == 0x5C ? runSlashes + 1 : 0
            cursor += 1
        }
        guard closeStart != NSNotFound else { return nil }

        let tokenRange = NSRange(location: open, length: (closeStart + 2) - open)

        // Split interior on the first `|` (`[[dest|suffix]]` or `[[dest\|suffix]]`).
        var pipeIndex = NSNotFound
        for idx in interiorStart..<closeStart where ns.character(at: idx) == 0x7C {
            pipeIndex = idx
            break
        }

        let rawDestRange: NSRange
        let suffixRange: NSRange?
        var hasBarePipe = false
        if pipeIndex != NSNotFound {
            var pipeSlashes = 0
            var b = pipeIndex - 1
            while b >= interiorStart, ns.character(at: b) == 0x5C {
                pipeSlashes += 1
                b -= 1
            }
            hasBarePipe = pipeSlashes.isMultiple(of: 2)
            let rawDestEnd = hasBarePipe ? pipeIndex : (pipeIndex - 1)
            rawDestRange = NSRange(location: interiorStart, length: rawDestEnd - interiorStart)
            suffixRange = NSRange(location: pipeIndex + 1, length: closeStart - (pipeIndex + 1))
        } else {
            rawDestRange = NSRange(location: interiorStart, length: closeStart - interiorStart)
            suffixRange = nil
        }

        let trimmedDestRange = trimEmbedWhitespace(in: ns, range: rawDestRange)
        guard trimmedDestRange.length > 0 else { return nil }
        // Literal filename as written: never percent-decode and never strip `./`.
        let destination = ns.substring(with: trimmedDestRange)

        let altText: String
        let syntax: MarkdownImageReference.Syntax
        if let suffixRange {
            let trimmedSuffix = ns.substring(with: trimEmbedWhitespace(in: ns, range: suffixRange))
            if !trimmedSuffix.isEmpty,
               trimmedSuffix.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
               let widthHint = Int(trimmedSuffix), widthHint > 0 {
                syntax = .obsidianEmbed(widthHint: widthHint)
                altText = ""
            } else {
                syntax = .obsidianEmbed(widthHint: nil)
                altText = trimmedSuffix
            }
        } else {
            syntax = .obsidianEmbed(widthHint: nil)
            altText = ""
        }

        return ParsedEmbed(range: tokenRange, destination: destination, altText: altText, syntax: syntax,
                           hasBarePipe: hasBarePipe)
    }

    /// Adds the `![[...]]` embeds of `source` to `standardReferences`, in source order.
    ///
    /// swift-markdown reads an embed as plain text, so embeds are found on the UTF-16
    /// source outside frontmatter, code, HTML and standard images, and only inside a
    /// paragraph, heading or table (so a link reference definition's destination is
    /// never one). Inside a link only the link text may hold one. In a table, a bare
    /// `|` ends the GFM cell, so only the escaped `\|` form is an embed there.
    ///
    /// Placement then follows the line-context rule: an embed alone on its line in a
    /// top-level paragraph is a top-level image line; a top-level paragraph whose lines
    /// are all image lines is a photo block (every image standalone), and so is one whose
    /// image lines are followed by a single italic caption line (`*caption*`).
    /// A standard image keeps the standalone answer CommonMark gave it and may gain the
    /// caption rule; it never loses one.
    private static func mergingObsidianEmbeds(
        in source: String,
        document: Document,
        positions: SourcePositions,
        frontmatter: NSRange?,
        literalRanges: [NSRange],
        standardReferences: [MarkdownImageReference]
    ) -> [MarkdownImageReference] {
        let ns = source as NSString
        let length = ns.length
        guard ns.range(of: "![[", options: .literal).location != NSNotFound || !standardReferences.isEmpty else {
            return standardReferences
        }

        // Blocks whose inline content may hold an embed, the tables among them, and links.
        var hosts: [(range: NSRange, nested: Bool)] = [], tables: [NSRange] = []
        var links: [(range: NSRange, text: String)] = []
        var topParagraphs: [(paragraph: Paragraph, range: NSRange)] = []
        var pending: [any Markup] = [document]
        while let node = pending.popLast() {
            if node is Paragraph || node is Heading || node is Table, let range = positions.range(of: node) {
                hosts.append((range, node is Table || MarkdownImageReference.isInContainer(node)))
                if node is Table { tables.append(range) }
                if let paragraph = node as? Paragraph, paragraph.parent is Document {
                    topParagraphs.append((paragraph, range))
                }
            }
            if let link = node as? Link, let range = positions.range(of: link) {
                links.append((range, link.plainText))
            }
            if node is CodeBlock || node is HTMLBlock { continue }
            pending.append(contentsOf: node.children)
        }
        topParagraphs.sort { $0.range.location < $1.range.location }
        func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
            inner.location >= outer.location && NSMaxRange(inner) <= NSMaxRange(outer)
        }
        func intersects(_ a: NSRange, _ b: NSRange) -> Bool {
            NSIntersectionRange(a, b).length > 0
        }

        var embeds: [MarkdownImageReference] = []
        var searchCursor = 0
        while searchCursor < length {
            let found = ns.range(of: "![[", options: .literal, range: NSRange(location: searchCursor, length: length - searchCursor))
            guard found.location != NSNotFound else { break }
            let open = found.location
            searchCursor = open + 1
            if let frontmatter, NSLocationInRange(open, frontmatter) {
                searchCursor = NSMaxRange(frontmatter)
                continue
            }
            guard let parsed = parseObsidianEmbed(in: ns, at: open) else { continue }
            let range = parsed.range
            let interior = NSRange(location: range.location + 3, length: range.length - 5)
            if let frontmatter, intersects(frontmatter, range) { continue }
            // An embed is opaque: a code span or HTML wholly inside its filename is part of
            // the filename; one around it or across its edge makes it literal text.
            if literalRanges.contains(where: { intersects($0, range) && !contains(interior, $0) })
                || standardReferences.contains(where: { intersects($0.sourceRange, range) }) { continue }
            guard let host = hosts.first(where: { contains($0.range, range) }) else { continue }
            if parsed.hasBarePipe, tables.contains(where: { contains($0, range) }) { continue }
            let embedText = ns.substring(with: range)
            if links.contains(where: { intersects($0.range, range) && !contains(interior, $0.range)
                                       && !($0.text.contains(embedText) && contains($0.range, range)) }) {
                continue
            }
            embeds.append(MarkdownImageReference(
                sourceRange: range, destination: parsed.destination, altText: parsed.altText,
                isStandalone: false, isTopLevelImageLine: false, syntax: parsed.syntax, isInContainer: host.nested
            ))
            searchCursor = NSMaxRange(range)
        }

        var combined = (standardReferences + embeds).sorted { $0.sourceRange.location < $1.sourceRange.location }
        guard !combined.isEmpty, !topParagraphs.isEmpty else { return combined }

        // An embed's top-level image line: alone on its line in a top-level paragraph
        // and not inside the paragraph's links or emphasis.
        func wrappers(of paragraph: Paragraph) -> [NSRange] {
            var result: [NSRange] = []
            var stack = Array(paragraph.children)
            while let child = stack.popLast() {
                if child is Link || child is Emphasis || child is Strong || child is Strikethrough,
                   let range = positions.range(of: child) { result.append(range) }
                stack.append(contentsOf: child.children)
            }
            return result
        }

        var referenceIndex = 0
        for (paragraph, paragraphRange) in topParagraphs {
            while referenceIndex < combined.count, combined[referenceIndex].sourceRange.location < paragraphRange.location {
                referenceIndex += 1
            }
            var indices: [Int] = []
            var cursor = referenceIndex
            while cursor < combined.count, NSMaxRange(combined[cursor].sourceRange) <= NSMaxRange(paragraphRange) {
                indices.append(cursor)
                cursor += 1
            }
            referenceIndex = cursor
            guard !indices.isEmpty else { continue }

            let paragraphWrappers = wrappers(of: paragraph)
            for index in indices where combined[index].syntax != .standard {
                let reference = combined[index]
                // Only syntax around or across the embed wraps it; emphasis inside its filename does not.
                let wrapped = paragraphWrappers.contains {
                    intersects($0, reference.sourceRange) && !contains(reference.sourceRange, $0)
                }
                if !wrapped, positions.isWholeLine(reference.sourceRange) {
                    combined[index] = reference.with(isStandalone: false, isTopLevelImageLine: true)
                }
            }

            // The paragraph's lines, without terminators.
            var lines: [NSRange] = []
            var lineStart = ns.lineRange(for: NSRange(location: paragraphRange.location, length: 0)).location
            while lineStart < NSMaxRange(paragraphRange) {
                var end = 0, contentsEnd = 0
                ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
                lines.append(NSRange(location: lineStart, length: contentsEnd - lineStart))
                guard end > lineStart else { break }
                lineStart = end
            }
            func imageOnLine(_ line: NSRange) -> Int? {
                let onLine = indices.filter { intersects(combined[$0].sourceRange, line) }
                guard onLine.count == 1, combined[onLine[0]].isTopLevelImageLine else { return nil }
                return onLine[0]
            }
            let imageLines = lines.map(imageOnLine)
            let isPhotoBlock: Bool
            if imageLines.allSatisfy({ $0 != nil }) {
                isPhotoBlock = true
            } else if lines.count >= 2, imageLines.dropLast().allSatisfy({ $0 != nil }),
                      let caption = lines.last, !indices.contains(where: { intersects(combined[$0].sourceRange, caption) }) {
                // One italic caption line: the paragraph's last child is emphasis spanning the line's content.
                let trimmed = trimEmbedWhitespace(in: ns, range: caption)
                let last = paragraph.childCount > 0 ? paragraph.child(at: paragraph.childCount - 1) : nil
                isPhotoBlock = trimmed.length > 0 && last is Emphasis && last.flatMap { positions.range(of: $0) } == trimmed
            } else {
                isPhotoBlock = false
            }
            guard isPhotoBlock else { continue }
            for index in imageLines.compactMap({ $0 }) where !combined[index].isStandalone {
                let reference = combined[index]
                combined[index] = reference.with(isStandalone: true, isTopLevelImageLine: true)
            }
        }
        return combined
    }

}

/// swift-markdown locations use one-based UTF-8 byte columns. AppKit uses UTF-16.
/// Build the conversion once, retaining the original CR/LF and Unicode bytes.
private final class SourcePositions {
    let source: NSString
    let bytes: [UInt8]
    let byteOffsets: [Int]
    let lineStarts: [Int]
    let positionDocument: Document?
    private var definitionLines: [String: Int] = [:]

    convenience init(_ text: String, document: Document) {
        var blockLiterals: [any Markup] = []
        var pending: [any Markup] = [document]
        while let node = pending.popLast() {
            if node is CodeBlock || node is HTMLBlock { blockLiterals.append(node) } else { pending.append(contentsOf: node.children) }
        }
        self.init(text, document: document, blockLiterals: blockLiterals)
    }

    /// `blockLiterals`: every code and HTML block of `document`.
    init(_ text: String, document: Document, blockLiterals: some Sequence<any Markup>) {
        source = text as NSString
        let original = Array(text.utf8)
        var originalOffsets = Array(repeating: -1, count: original.count + 1)
        var byte = 0, utf16 = 0
        originalOffsets[0] = 0
        for scalar in text.unicodeScalars {
            byte += scalar.utf8.count
            utf16 += scalar.utf16.count
            originalOffsets[byte] = utf16
        }
        // cmark does not advance its inline source line after a backslash hard
        // break. A position-only parse quotes that backslash, so cmark consumes
        // the newline normally. Keep a non-whitespace character at that point:
        // replacing it with spaces could turn an invalid HTML tag into HTML.
        // The original AST remains the authority on recognition and values.
        // Block literals must be untouched (a backslash can invalidate a fence).
        var blockLiteralLines: Set<Int> = []
        for node in blockLiterals {
            if let range = node.range { blockLiteralLines.formUnion(range.lowerBound.line...range.upperBound.line) }
        }
        var bytes: [UInt8] = [], offsets = [0], line = 1, slashes = 0
        var changed = false
        for index in original.indices {
            let value = original[index]
            slashes = value == 92 ? slashes + 1 : 0
            if value == 92, slashes % 2 == 1, index + 1 < original.count,
               original[index + 1] == 10 || original[index + 1] == 13,
               !blockLiteralLines.contains(line) {
                bytes.append(contentsOf: [92, 92])
                offsets.append(originalOffsets[index])
                offsets.append(originalOffsets[index + 1])
                changed = true
            } else {
                bytes.append(value)
                offsets.append(originalOffsets[index + 1])
            }
            if value == 10 || (value == 13 && (index + 1 == original.count || original[index + 1] != 10)) { line += 1 }
        }
        self.bytes = bytes
        byteOffsets = offsets
        var starts = [0]
        for index in bytes.indices where bytes[index] == 10 || (bytes[index] == 13 && (index + 1 == bytes.count || bytes[index + 1] != 10)) {
            starts.append(index + 1)
        }
        lineStarts = starts
        positionDocument = changed ? Document(parsing: String(decoding: bytes, as: UTF8.self), options: [.disableSmartOpts]) : nil
    }

    /// Where the line a block starts on begins. Block lines come from cmark's block parser,
    /// which a backslash hard break (an inline matter) does not disturb, so the original
    /// parse is used without `range(of:)`'s per-ancestor walk of the position document.
    func lineStart(of block: any Markup) -> Int? {
        if let line = block.range?.lowerBound.line, line > 0, line <= lineStarts.count,
           lineStarts[line - 1] < byteOffsets.count, byteOffsets[lineStarts[line - 1]] >= 0 {
            return byteOffsets[lineStarts[line - 1]]
        }
        return range(of: block).map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location }
    }

    func range(of originalNode: any Markup) -> NSRange? {
        let node: any Markup
        if let positionDocument {
            var path: [(node: any Markup, index: Int)] = [], cursor: (any Markup)? = originalNode
            // Ignore Text and hard/soft-break siblings changed by quoting;
            // validate the remaining constructs while mapping their positions.
            func children(of parent: any Markup) -> [any Markup] {
                parent.children.filter { !($0 is Markdown.Text || $0 is SoftBreak || $0 is LineBreak) }
            }
            while let current = cursor, let parent = current.parent {
                guard let index = children(of: parent).firstIndex(where: { $0.indexInParent == current.indexInParent }) else { return nil }
                path.append((current, index))
                cursor = parent
            }
            var mapped: any Markup = positionDocument
            for (original, index) in path.reversed() {
                let candidates = children(of: mapped)
                if let image = original as? Markdown.Image, let parent = original.parent {
                    // The position parse can lose a reference whose label
                    // contains a backslash break, or gain another to the same
                    // destination. Match destination, normalized alt and occurrence
                    // with equal sibling counts. Ignore only whitespace/backslashes
                    // changed by the position parse; preserve original semantic alt.
                    func matchingAlt(_ text: String) -> String {
                        String(text.filter { !$0.isWhitespace && $0 != "\\" })
                    }
                    let alt = matchingAlt(image.plainText)
                    func matches(_ candidate: any Markup) -> Bool {
                        guard let other = candidate as? Markdown.Image else { return false }
                        return other.source == image.source && matchingAlt(other.plainText) == alt
                    }
                    let originals = children(of: parent).filter(matches)
                    let positions = candidates.filter(matches)
                    guard originals.count == positions.count,
                          let occurrence = originals.firstIndex(where: { $0.indexInParent == original.indexInParent }) else { return nil }
                    mapped = positions[occurrence]
                } else {
                    guard candidates.indices.contains(index) else { return nil }
                    mapped = candidates[index]
                }
                guard type(of: mapped) == type(of: original) else { return nil }
            }
            guard type(of: mapped) == type(of: originalNode) else { return nil }
            node = mapped
        } else { node = originalNode }
        guard let range = node.range else { return nil }
        var block: (any Markup)? = node is any InlineMarkup ? node.parent : nil
        while let parent = block, parent is any InlineMarkup { block = parent.parent }
        let skippedLines = block.map { leadingDefinitionLines(in: $0) } ?? 0
        func offset(_ location: SourceLocation, isEnd: Bool = false) -> Int? {
            let line = location.line + skippedLines
            guard line > 0, line <= lineStarts.count, location.column > 0 else { return nil }
            var column = location.column - 1
            if let block, let start = block.range?.lowerBound, line > start.line {
                // Inline columns retain the first line's block offset, whereas
                // each continuation removes its own container/indent prefix.
                let base = start.column - 1
                column += continuationPrefix(line: line, block: block) - base
                // Multiline code/HTML end columns omit block_offset. HTML also
                // excludes its final character in cmark's newline adjustment.
                if isEnd, location.line > range.lowerBound.line, node is InlineCode || node is InlineHTML {
                    column += base + (node is InlineHTML ? 1 : 0)
                }
            }
            let lineEnd = line < lineStarts.count ? lineStarts[line] : bytes.count
            if let cell = block as? Markdown.Table.Cell, let cellStart = cell.range?.lowerBound, cellStart.line == line {
                column = tableCellSourceColumn(column, cellStartColumn: cellStart.column - 1,
                                               lineStart: lineStarts[line - 1], lineEnd: lineEnd)
            }
            let byte = lineStarts[line - 1] + column
            guard column >= 0, byte <= lineEnd, byte < byteOffsets.count, byteOffsets[byte] >= 0 else { return nil }
            return byteOffsets[byte]
        }
        guard let start = offset(range.lowerBound), let end = offset(range.upperBound, isEnd: true), end >= start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// The source column of `column`, an inline position cmark-gfm reports
    /// inside a table cell that starts at `cellStartColumn` (both zero-based
    /// byte columns of the line at `lineStart`).
    ///
    /// cmark-gfm removes the backslash of every `\|` from a cell's content
    /// before parsing its inlines, so each such backslash earlier in the same
    /// cell moves later inline positions one byte left (escapes in other
    /// cells do not). Walk the cell, skipping those backslashes, to undo it.
    private func tableCellSourceColumn(_ column: Int, cellStartColumn: Int, lineStart: Int, lineEnd: Int) -> Int {
        var byte = lineStart + cellStartColumn
        var remaining = column - cellStartColumn
        while remaining > 0, byte < lineEnd {
            if bytes[byte] == 92, byte + 1 < lineEnd, bytes[byte + 1] == 124 {
                byte += 1
                continue
            }
            byte += 1
            remaining -= 1
        }
        return byte - lineStart + max(0, remaining)
    }

    private func leadingDefinitionLines(in block: any Markup) -> Int {
        guard block is Paragraph || block is Heading, let range = block.range else { return 0 }
        let key = "\(range.lowerBound.line):\(range.lowerBound.column):\(range.upperBound.line)"
        if let cached = definitionLines[key] { return cached }
        var prefix = "", removed = 0, candidate = ""
        for line in range.lowerBound.line...range.upperBound.line {
            let start = lineStarts[line - 1] + (line == range.lowerBound.line ? range.lowerBound.column - 1 : continuationPrefix(line: line, block: block))
            let end = line < lineStarts.count ? lineStarts[line] : bytes.count
            guard start >= 0, start <= end else { break }
            let text = String(decoding: bytes[start..<end], as: UTF8.self)
            if candidate.isEmpty {
                let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if first.hasPrefix("[") {
                    // Previous definitions cannot affect this definition's
                    // recognition. Retain them only for an optional title.
                    prefix = ""
                } else if removed == 0 || !["\"", "'", "("].contains(where: first.hasPrefix) { break }
            }
            candidate += text
            if candidate.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("["),
               !canStartDefinition(candidate) { break }
            // Definitions and their optional multiline titles can consume more
            // than one line. Let the same parser recognize the entire prefix.
            prefix += text
            if Document(parsing: prefix, options: [.disableSmartOpts]).childCount == 0 {
                removed = line - range.lowerBound.line + 1
                candidate = ""
            }
        }
        definitionLines[key] = removed
        return removed
    }

    /// Reject ordinary bracket prose before reparsing a growing paragraph.
    /// The pinned cmark limits labels to 1000 bytes, disallows unescaped brackets,
    /// and requires a colon immediately after the closing bracket. This is only
    /// a bounded lookahead; the parser still recognizes the definition.
    private func canStartDefinition(_ text: String) -> Bool {
        let label = Array(text.utf8.drop(while: { $0 == 32 || $0 == 9 }))
        guard label.first == 91 else { return false }
        var index = 1, length = 0
        while index < label.count {
            if label[index] == 93 { return index + 1 < label.count && label[index + 1] == 58 }
            if label[index] == 91 { return false }
            if label[index] == 92, index + 1 < label.count,
               (33...47).contains(label[index + 1]) || (58...64).contains(label[index + 1]) ||
                (91...96).contains(label[index + 1]) || (123...126).contains(label[index + 1]) {
                index += 1
                length += 1
            } else if label[index] == 13, index + 1 < label.count, label[index + 1] == 10 {
                // cmark normalizes CRLF to one newline before counting labels.
                index += 1
            }
            index += 1
            length += 1
            if length > 1000 { return false }
        }
        return true
    }

    private func continuationPrefix(line: Int, block: any Markup, trimWhitespace: Bool = true) -> Int {
        continuationCursor(line: line, block: block, trimWhitespace: trimWhitespace).inputOrigin - lineStarts[line - 1]
    }

    private func continuationCursor(line: Int, block: any Markup, trimWhitespace: Bool) -> LineCursor {
        var ancestors: [any Markup] = []
        var ancestor = block.parent
        while let node = ancestor { ancestors.append(node); ancestor = node.parent }
        var cursor = LineCursor(bytes: bytes, offset: lineStarts[line - 1])
        for node in ancestors.reversed() {
            if node is BlockQuote {
                var next = cursor
                next.skipWhitespace()
                guard next.column - cursor.column <= 3, next.peek == 62 else { return cursor }
                next.advance()
                if next.isWhitespace { next.advanceColumn() }
                cursor = next
            } else if let item = node as? ListItem {
                let needed = listIndent(item)
                if item.range?.lowerBound.line != line {
                    var next = cursor
                    next.skipWhitespace()
                    guard next.column - cursor.column >= needed else { return cursor }
                }
                for _ in 0..<needed { cursor.advanceColumn() }
            }
        }
        if trimWhitespace { cursor.skipWhitespace() }
        return cursor
    }

    private func listIndent(_ item: ListItem) -> Int {
        guard let start = item.range?.lowerBound else { return 0 }
        let lineStart = lineStarts[start.line - 1]
        var marker = LineCursor(bytes: bytes, offset: lineStart)
        while marker.offset < lineStart + start.column - 1 { marker.advance() }
        let markerColumn = marker.column
        if let c = marker.peek, (48...57).contains(c) {
            while let c = marker.peek, (48...57).contains(c) { marker.advance() }
        }
        marker.advance() // bullet or ordered-list delimiter
        let markerWidth = marker.column - markerColumn
        let afterMarker = marker.column
        marker.skipWhitespace()
        let spaces = marker.column - afterMarker
        let padding = markerWidth + ((1...4).contains(spaces) && !marker.isLineEnd ? spaces : 1)
        // Include indentation between the enclosing container and the marker.
        // The item's first line may already be a continuation of outer lists.
        let outer = continuationCursor(line: start.line, block: item, trimWhitespace: false)
        return max(0, markerColumn - outer.column) + padding
    }

    func isWholeLine(_ range: NSRange) -> Bool {
        let line = source.lineRange(for: range)
        let before = source.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let after = source.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range)))
        let suffix = after.trimmingCharacters(in: .whitespacesAndNewlines)
        let endsWithBreak = suffix == "\\" && after.contains(where: \.isNewline)
        return before.trimmingCharacters(in: .whitespaces).isEmpty && (suffix.isEmpty || endsWithBreak)
    }
}

/// Byte offsets and visual tab columns are distinct in CommonMark container
/// prefixes. A tab can be partially consumed by a list or quote marker.
private struct LineCursor {
    let bytes: [UInt8]
    var offset: Int
    var column = 0
    var tabRemainder = 0
    // cmark expands a partly consumed tab into remaining spaces before parsing
    // a lazy continuation. Convert those synthetic columns back to one byte.
    var inputOrigin: Int { offset + (tabRemainder > 0 ? 1 - tabRemainder : 0) }
    var peek: UInt8? { offset < bytes.count ? bytes[offset] : nil }
    var isWhitespace: Bool { tabRemainder > 0 || peek == 32 || peek == 9 }
    var isLineEnd: Bool { peek == nil || peek == 10 || peek == 13 }
    mutating func advance() {
        guard let value = peek else { return }
        column += value == 9 ? 4 - column % 4 : 1
        offset += 1
        tabRemainder = 0
    }
    mutating func advanceColumn() {
        if tabRemainder == 0, peek == 9 { tabRemainder = 4 - column % 4 }
        if tabRemainder > 0 {
            tabRemainder -= 1
            column += 1
            if tabRemainder == 0 { offset += 1 }
        } else { advance() }
    }
    mutating func skipWhitespace() { while isWhitespace { advanceColumn() } }
}

/// A link as CommonMark reads it, with UTF-16 ranges in its source.
public struct MarkdownLinkSyntax: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `[text](destination "title")`.
        case inline
        /// `[text][label]`, `[text][]` or `[label]`, resolved through a definition.
        case reference
        /// `<https://…>`, or a bare URL or email address (GFM).
        case autolink
    }

    public let kind: Kind
    /// The whole link.
    public let range: NSRange
    /// Between the link text's brackets (inline and reference links).
    public let textRange: NSRange?
    /// Between `(` and the closing `)`, title included (inline links).
    public let destinationRange: NSRange?
    /// The destination as CommonMark reads it: `<…>`, backslash escapes and entities resolved.
    public let destination: String
    /// Inline links: the title as written, with the whitespace before it (nil without a title).
    public let titleRange: NSRange?

    init(range: NSRange, destination: String, in source: NSString) {
        self.range = range
        self.destination = destination
        let end = NSMaxRange(range)
        guard source.character(at: range.location) == 0x5B,
              let close = Self.textEnd(in: source, open: range.location, limit: end) else {
            kind = .autolink; textRange = nil; destinationRange = nil; titleRange = nil
            return
        }
        textRange = NSRange(location: range.location + 1, length: close - range.location - 1)
        if close + 1 < end, source.character(at: close + 1) == 0x28, source.character(at: end - 1) == 0x29 {
            kind = .inline
            let inside = NSRange(location: close + 2, length: end - 1 - (close + 2))
            destinationRange = inside
            titleRange = Self.title(in: source, inside: inside)
        } else {
            kind = .reference
            destinationRange = nil
            titleRange = nil
        }
    }

    /// What follows the destination inside `(…)`, when it holds a title: a `<…>`
    /// destination ends at its `>`, a bare one at whitespace outside nested parentheses.
    private static func title(in source: NSString, inside: NSRange) -> NSRange? {
        let end = NSMaxRange(inside)
        func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D }
        var index = inside.location
        while index < end, isSpace(source.character(at: index)) { index += 1 }
        if index < end, source.character(at: index) == 0x3C {
            index += 1
            while index < end, source.character(at: index) != 0x3E {
                index += source.character(at: index) == 0x5C ? 2 : 1
            }
            index = min(end, index + 1)
        } else {
            var depth = 0
            while index < end {
                let unit = source.character(at: index)
                if unit == 0x5C { index += 2; continue }
                if isSpace(unit), depth == 0 { break }
                if unit == 0x28 { depth += 1 }
                if unit == 0x29 { depth -= 1 }
                index += 1
            }
            index = min(end, index)
        }
        let rest = NSRange(location: index, length: end - index)
        var probe = index
        while probe < end, isSpace(source.character(at: probe)) { probe += 1 }
        return probe < end ? rest : nil
    }

    /// The same link `delta` code units later, as in a larger source.
    public func shifted(by delta: Int) -> MarkdownLinkSyntax {
        MarkdownLinkSyntax(kind: kind, range: NSRange(location: range.location + delta, length: range.length),
                           textRange: textRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                           destinationRange: destinationRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                           destination: destination,
                           titleRange: titleRange.map { NSRange(location: $0.location + delta, length: $0.length) })
    }

    private init(kind: Kind, range: NSRange, textRange: NSRange?, destinationRange: NSRange?, destination: String, titleRange: NSRange?) {
        self.kind = kind; self.range = range; self.textRange = textRange
        self.destinationRange = destinationRange; self.destination = destination; self.titleRange = titleRange
    }

    /// The `]` matching the `[` at `open`: brackets nest, a backslash escapes the next
    /// character, and a code span's contents are literal.
    private static func textEnd(in source: NSString, open: Int, limit: Int) -> Int? {
        var depth = 0
        var index = open
        while index < limit {
            let unit = source.character(at: index)
            if unit == 0x5C { index += 2; continue }
            if unit == 0x60 {
                var run = index
                while run < limit, source.character(at: run) == 0x60 { run += 1 }
                let count = run - index
                var cursor = run, closing: Int?
                while cursor < limit {
                    guard source.character(at: cursor) == 0x60 else { cursor += 1; continue }
                    var other = cursor
                    while other < limit, source.character(at: other) == 0x60 { other += 1 }
                    if other - cursor == count { closing = other; break }
                    cursor = other
                }
                index = closing ?? run
                continue
            }
            if unit == 0x5B { depth += 1 }
            if unit == 0x5D {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }
}
