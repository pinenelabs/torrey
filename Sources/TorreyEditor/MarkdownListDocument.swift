import Torrey
import Foundation

/// Source ranges for the sortable rows in Lists mode. Parsing never changes text.
public nonisolated struct MarkdownListDocument: Sendable {
    public enum ListType: String, CaseIterable, Sendable {
        case paragraph, bulleted, numbered, toDo, completed
        case heading1, heading2, heading3, heading4, heading5, heading6

        public var headingLevel: Int? {
            switch self {
            case .heading1: 1
            case .heading2: 2
            case .heading3: 3
            case .heading4: 4
            case .heading5: 5
            case .heading6: 6
            default: nil
            }
        }

        static func heading(level: Int) -> Self? {
            allCases.first { $0.headingLevel == level }
        }

        public var title: String {
            switch self {
            case .paragraph: "Paragraph"
            case .bulleted: "Bulleted List"
            case .numbered: "Numbered List"
            case .toDo: "To Do"
            case .completed: "Completed"
            case .heading1: "Heading 1"
            case .heading2: "Heading 2"
            case .heading3: "Heading 3"
            case .heading4: "Heading 4"
            case .heading5: "Heading 5"
            case .heading6: "Heading 6"
            }
        }

        public var symbol: String {
            switch self {
            case .paragraph: "text.alignleft"
            case .bulleted: "list.bullet"
            case .numbered: "list.number"
            case .toDo: "square"
            case .completed: "checkmark.square.fill"
            case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6: "textformat.size"
            }
        }
    }

    public struct Row: Equatable, Sendable {
        public enum Kind: Sendable { case paragraph, heading, listItem, code, quote, table, rule }
        public internal(set) var range: NSRange
        public let kind: Kind
        /// The editable text, excluding list markers, checkboxes, and heading delimiters.
        public internal(set) var contentRange: NSRange
        public let marker: String?
        public internal(set) var checkbox: NSRange?
        public let isChecked: Bool
        public let headingLevel: Int?

        /// This row with every location moved by `delta`.
        func shifted(by delta: Int) -> Row {
            var row = self
            row.range.location += delta
            row.contentRange.location += delta
            row.checkbox?.location += delta
            return row
        }

        public var listType: ListType {
            if let headingLevel, let type = ListType.heading(level: headingLevel) { return type }
            if checkbox != nil { return isChecked ? .completed : .toDo }
            guard let marker else { return .paragraph }
            return marker == "•" ? .bulleted : .numbered
        }
    }
    public internal(set) var source: String
    public internal(set) var rows: [Row]

    private struct Line {
        let range: NSRange
        let end: Int
        let text: String
        /// `text` without leading and trailing `.whitespaces`, computed once per line.
        let trimmed: String
        var isBlank: Bool { trimmed.isEmpty }

        init(range: NSRange, end: Int, text: String) {
            self.range = range
            self.end = end
            self.text = text
            // Most lines have no surrounding whitespace; share their text instead of copying it.
            let units = text.utf16
            if let first = units.first, let last = units.last,
               !Self.isWhitespace(first), !Self.isWhitespace(last) {
                trimmed = text
            } else {
                trimmed = text.trimmingCharacters(in: .whitespaces)
            }
        }

        private static let whitespaces = CharacterSet.whitespaces

        /// Whether trimming with `.whitespaces` removes this code unit. Surrogates are never whitespace.
        private static func isWhitespace(_ unit: UInt16) -> Bool {
            Unicode.Scalar(unit).map { whitespaces.contains($0) } ?? false
        }
    }

    public init(_ source: String) {
        self.source = source
        var lines = Lines(source as NSString, from: 0)
        lines.readAll()
        var i = 0
        // YAML metadata stays at the beginning of the file when rows move.
        if lines.line(0)?.trimmed == "---",
           let close = (1..<lines.count).first(where: { lines[$0].trimmed == "---" || lines[$0].trimmed == "..." }) {
            i = close + 1
        }
        rows = Self.parseRows(&lines, from: i, limit: nil)
    }

    /// Up to `count` rows parsed from `source` starting at `location`, which must
    /// be the start of a row of `source`'s full parse (or of a line where one
    /// could begin). Each row depends only on its own lines and the line after
    /// it, so these rows equal the full parse's rows from there on; only the
    /// lines they need are read.
    static func parseRows(in source: NSString, from location: Int, count: Int) -> [Row] {
        var lines = Lines(source, from: location)
        return parseRows(&lines, from: 0, limit: count)
    }

    /// Replaces row `index` with `row` and moves every later row by `delta`,
    /// for a `source` that differs from the current one only inside that row.
    mutating func replaceRow(at index: Int, with row: Row, source: String, shiftingLaterBy delta: Int) {
        replaceRows(index..<(index + 1), with: [row], source: source, shiftingLaterBy: delta)
    }

    /// Replaces rows `range` with `replacements` and moves every later row by
    /// `delta`, for a `source` that differs from the current one only before them.
    mutating func replaceRows(_ range: Range<Int>, with replacements: [Row], source: String, shiftingLaterBy delta: Int) {
        self.source = source
        if replacements.count == range.count {
            for (offset, row) in replacements.enumerated() { rows[range.lowerBound + offset] = row }
        } else {
            rows.replaceSubrange(range, with: replacements)
        }
        let later = range.lowerBound + replacements.count
        guard delta != 0, later < rows.count else { return }
        rows.withUnsafeMutableBufferPointer { buffer in
            for index in later..<buffer.count {
                buffer[index].range.location += delta
                buffer[index].contentRange.location += delta
                buffer[index].checkbox?.location += delta
            }
        }
    }

    /// The rows a replacement of `range` by `length` code units can change,
    /// and what they become in `newSource` (this source after it): every
    /// other row is unchanged, moved by the change in length after it.
    ///
    /// Parsing starts one row before the edited row (an edited line can join
    /// the row above or end it) and stops at the first row that starts after
    /// the edit where a row of this parse started too: rows depend only on
    /// their lines and the lines after them, so from there both parses agree.
    /// Nil when the edit could change the frontmatter, which decides where
    /// the first row starts, or when there are no rows to start from.
    func reparsedRows(replacing range: NSRange, length: Int, in newSource: NSString) -> (old: Range<Int>, new: [Row])? {
        guard !rows.isEmpty else { return nil }
        let old = source as NSString
        let delta = length - range.length
        // Frontmatter needs `---` on the first line; an edit before the first
        // row can make or break it, and an unclosed one can close anywhere.
        func opensFrontmatter(_ text: NSString) -> Bool {
            var end = 0
            text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: 0, length: 0))
            return text.substring(to: end).trimmingCharacters(in: .whitespaces) == "---"
        }
        if range.location < rows[0].range.location
            || (rows[0].range.location == 0 && (opensFrontmatter(old) || opensFrontmatter(newSource))) { return nil }
        let edited = row(atSourceLocation: range.location) ?? 0
        let first = max(0, edited - 1)
        let editEnd = range.location + length
        var lines = Lines(newSource, from: rows[first].range.location)
        var replacements: [Row] = []
        var last = rows.count
        _ = Self.parseRows(&lines, from: 0, limit: nil) { row in
            if row.range.location >= editEnd, let match = self.row(atSourceLocation: row.range.location - delta),
               match >= first, self.rows[match].range.location == row.range.location - delta {
                assert(self.rows[match].shifted(by: delta) == row, "Lists rows disagree after their parses met")
                last = match
                return false
            }
            replacements.append(row)
            return true
        }
        return (first..<last, replacements)
    }

    /// Lines read on demand from a line start onward, with each line's kind
    /// computed once: continuation checks and the following row's first line
    /// would otherwise classify it twice.
    private struct Lines {
        private let ns: NSString
        private var offset: Int
        private var lines: [Line] = []
        private var kinds: [Row.Kind?] = []

        init(_ ns: NSString, from location: Int) {
            self.ns = ns
            offset = location
        }

        /// The lines read so far.
        var count: Int { lines.count }

        subscript(index: Int) -> Line { lines[index] }

        mutating func readAll() { while readLine() {} }

        /// Whether line `index` exists, reading up to it.
        mutating func contains(_ index: Int) -> Bool {
            while lines.count <= index { guard readLine() else { return false } }
            return true
        }

        mutating func line(_ index: Int) -> Line? { contains(index) ? lines[index] : nil }

        mutating func kind(at index: Int) -> Row.Kind {
            if let kind = kinds[index] { return kind }
            let kind = MarkdownListDocument.kind(of: lines[index])
            kinds[index] = kind
            return kind
        }

        private mutating func readLine() -> Bool {
            guard offset < ns.length else { return false }
            var start = 0, end = 0, contentEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            lines.append(Line(range: NSRange(location: start, length: end - start), end: contentEnd,
                              text: ns.substring(with: NSRange(location: start, length: contentEnd - start))))
            kinds.append(nil)
            offset = end
            return true
        }
    }

    /// Rows from line `start`, at most `limit` of them (all when nil), until
    /// `accept` returns false for one (which is left out).
    private static func parseRows(_ lines: inout Lines, from start: Int, limit: Int?,
                                  accept: (Row) -> Bool = { _ in true }) -> [Row] {
        var result: [Row] = []
        var i = start
        while lines.contains(i), limit.map({ result.count < $0 }) ?? true {
            if lines[i].isBlank { i += 1; continue }
            let first = i
            let line = lines[i]
            var kind = lines.kind(at: first)
            i += 1
            if kind == .paragraph, lines.contains(i), Self.isSetextUnderline(lines[i].trimmed) {
                kind = .heading
                i += 1
            } else if let fence = Self.fence(line.trimmed) {
                while lines.contains(i) {
                    let next = lines[i].trimmed
                    i += 1
                    let run = next.prefix(while: { $0 == fence.0 })
                    if run.count >= fence.1 && next.dropFirst(run.count).trimmingCharacters(in: .whitespaces).isEmpty { break }
                }
            } else if kind == .heading || kind == .rule || kind == .paragraph {
                // Headings, rules, and paragraphs each occupy one source line.
            } else {
                while lines.contains(i) && !lines[i].isBlank {
                    let nextKind = lines.kind(at: i)
                    if kind == .listItem {
                        // Every marker starts a separate row, including nested items.
                        if nextKind != .paragraph || !(lines[i].text.hasPrefix(" ") || lines[i].text.hasPrefix("\t")) { break }
                    } else if nextKind != kind || nextKind == .listItem || nextKind == .heading || nextKind == .rule || nextKind == .code {
                        break
                    }
                    i += 1
                }
            }
            let range = NSRange(location: lines[first].range.location, length: lines[i - 1].end - lines[first].range.location)
            let task = Self.taskMarker(in: line.text)
            let prefix = kind == .listItem ? Self.listPrefix(in: line.text) : nil
            let contentStart = range.location + (prefix?.length ?? 0)
            var contentRange = NSRange(location: contentStart, length: NSMaxRange(range) - contentStart)
            var headingLevel: Int?
            if kind == .heading {
                if let heading = Self.atxHeading(in: line.text) {
                    headingLevel = heading.level
                    contentRange = NSRange(location: range.location + heading.content.location, length: heading.content.length)
                } else {
                    headingLevel = lines[i - 1].trimmed.hasPrefix("=") ? 1 : 2
                    contentRange = NSRange(location: range.location, length: line.end - range.location)
                }
            }
            let row = Row(range: range, kind: kind,
                          contentRange: contentRange,
                          marker: prefix?.marker,
                          checkbox: task.map { NSRange(location: range.location + $0.0, length: 1) },
                          isChecked: task?.1 ?? false, headingLevel: headingLevel)
            guard accept(row) else { break }
            result.append(row)
        }
        return result
    }

    /// The row containing `location`: the last row starting at or before it,
    /// or the first row when `location` precedes every row.
    public func row(atSourceLocation location: Int) -> Int? {
        guard !rows.isEmpty else { return nil }
        // Rows are parsed in document order, so their start locations ascend.
        return rows.lastIndex(atOrBefore: location) { $0.range.location } ?? 0
    }

    /// Moves a row before `destination` (the standard collection drop index).
    /// Text inside every row, metadata, and the file's final newline are retained.
    public func movingRow(at index: Int, to destination: Int) -> (text: String, selection: Int)? {
        guard rows.indices.contains(index),
              let change = movingRows(at: IndexSet(integer: index), to: destination) else { return nil }
        return (change.text, change.selection)
    }

    public struct RowsChange {
        public let text: String
        public let selection: Int
        public let selectedRows: IndexSet
    }

    /// Moves selected rows together in their original document order.
    public func movingRows(at indexes: IndexSet, to destination: Int) -> RowsChange? {
        guard !indexes.isEmpty, indexes.allSatisfy({ rows.indices.contains($0) }),
              (0...rows.count).contains(destination) else { return nil }
        let remaining = rows.indices.filter { !indexes.contains($0) }
        let target = remaining.firstIndex(where: { $0 >= destination }) ?? remaining.count
        var order = remaining
        order.insert(contentsOf: indexes, at: target)
        guard order != Array(rows.indices) else { return nil }
        let ns = source as NSString
        // Built in UTF-16: appending each piece to a Swift string would
        // transcode it (tens of milliseconds for a 2 MB document).
        let output = NSMutableString(capacity: ns.length + 2 * order.count)
        output.append(ns.substring(to: rows[0].range.location))
        var selection = output.length
        for (slot, original) in order.enumerated() {
            if slot == target { selection = output.length }
            output.append(ns.substring(with: rows[original].range))
            if slot + 1 < rows.count {
                let gap = NSRange(location: NSMaxRange(rows[slot].range),
                                  length: rows[slot + 1].range.location - NSMaxRange(rows[slot].range))
                output.append(ns.substring(with: gap))
                let needed = Self.minimumLineBreaks(between: rows[original], and: rows[order[slot + 1]])
                let lineBreaks = Self.lineFeedCharacters(in: gap, of: ns)
                if lineBreaks < needed { output.append(String(repeating: "\n", count: needed - lineBreaks)) }
            }
        }
        output.append(ns.substring(from: NSMaxRange(rows[rows.count - 1].range)))
        return RowsChange(text: output as String, selection: selection, selectedRows: IndexSet(integersIn: target..<(target + indexes.count)))
    }

    /// Minimum line breaks needed so moving `first` before `second` never merges them.
    static func minimumLineBreaks(between first: Row, and second: Row) -> Int {
        switch (first.kind, second.kind) {
        case (.listItem, .listItem),
             (.paragraph, .paragraph),
             (.paragraph, .heading),
             (.paragraph, .listItem),
             (.heading, .paragraph),
             (.heading, .heading),
             (.heading, .listItem),
             (.listItem, .heading):
            return 1
        default:
            return 2
        }
    }

    /// How many Characters of `range` are "\n": LFs, except those ending a CRLF pair (one Character).
    private static func lineFeedCharacters(in range: NSRange, of source: NSString) -> Int {
        var count = 0
        for index in range.location..<NSMaxRange(range) where source.character(at: index) == 0x0A {
            if index == range.location || source.character(at: index - 1) != 0x0D { count += 1 }
        }
        return count
    }

    /// Applies row edits from the end, retaining source anchors when a block splits.
    func changingRows(_ indexes: IndexSet,
                      transform: (MarkdownListDocument, Int) -> (text: String, selection: Int)?) -> RowsChange? {
        guard !indexes.isEmpty, indexes.allSatisfy({ rows.indices.contains($0) }) else { return nil }
        var output = source
        var locations = Dictionary(uniqueKeysWithValues: indexes.map { ($0, rows[$0].range.location) })
        for index in indexes.reversed() {
            let document = MarkdownListDocument(output)
            guard let location = locations[index], let current = document.row(atSourceLocation: location),
                  let change = transform(document, current) else { continue }
            let delta = change.text.utf16.count - output.utf16.count
            for later in indexes where later > index { locations[later]! += delta }
            locations[index] = change.selection
            output = change.text
        }
        guard output != source else { return nil }
        let document = MarkdownListDocument(output)
        let selected = IndexSet(locations.values.compactMap { document.row(atSourceLocation: $0) })
        return RowsChange(text: output, selection: locations[indexes.first!]!, selectedRows: selected)
    }

    public func settingListType(in indexes: IndexSet, to type: ListType) -> RowsChange? {
        changingRows(indexes) { $0.settingListType(in: $1, to: type) }
    }

    public func togglingCheckbox(in index: Int) -> String? {
        guard rows.indices.contains(index), let marker = rows[index].checkbox else { return nil }
        return (source as NSString).replacingCharacters(in: marker, with: rows[index].isChecked ? " " : "x")
    }

    /// Changes a row's block type while retaining inline Markdown and hard breaks.
    public func settingListType(in index: Int, to type: ListType) -> (text: String, selection: Int)? {
        guard rows.indices.contains(index), rows[index].listType != type else { return nil }
        let row = rows[index]
        let ns = source as NSString
        let original = ns.substring(with: row.range)
        let indentation = row.kind == .listItem ? String(original.prefix { $0 == " " || $0 == "\t" }) : ""
        var body: String
        if row.kind == .listItem {
            var lines = ns.substring(with: row.contentRange).components(separatedBy: "\n")
            let prefixLength = row.contentRange.location - row.range.location
            for index in lines.indices.dropFirst() {
                // Remove only structural indentation, retaining extra indentation
                // and trailing spaces (Markdown's explicit hard line breaks).
                let count = lines[index].prefix { $0 == " " || $0 == "\t" }.prefix(prefixLength).count
                lines[index].removeFirst(count)
            }
            body = lines.joined(separator: "\n")
        } else {
            body = row.kind == .rule ? original : blockContent(of: row)
        }
        if type == .paragraph {
            return replacingRow(at: index, with: body, kind: .paragraph)
        }
        if let level = type.headingLevel {
            // Markdown headings occupy one line. Retain any continuation lines
            // as the paragraph that follows the heading rather than losing text.
            return replacingRow(at: index, with: String(repeating: "#", count: level) + " " + body, kind: .heading)
        }
        let marker: String
        switch type {
        case .paragraph, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6: return nil
        case .bulleted: marker = "- "
        case .numbered: marker = (row.marker.flatMap { $0 == "•" ? nil : $0 } ?? "1.") + " "
        case .toDo, .completed:
            let listMarker = row.marker.flatMap { $0 == "•" ? nil : $0 } ?? "-"
            marker = listMarker + (type == .completed ? " [x] " : " [ ] ")
        }
        let prefix = indentation + marker
        let continuation = indentation + String(repeating: " ", count: marker.utf16.count)
        body = prefix + body.replacingOccurrences(of: "\n", with: "\n" + continuation)
        return replacingRow(at: index, with: body, kind: .listItem)
    }

    /// Adds a task marker or sets an existing task's state without duplicating it.
    public func settingCheckbox(in index: Int, checked: Bool) -> (text: String, selection: Int)? {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        let ns = source as NSString
        let state = checked ? "x" : " "
        if let checkbox = row.checkbox {
            return (ns.replacingCharacters(in: checkbox, with: state), row.range.location)
        }
        if row.kind == .listItem {
            return (ns.replacingCharacters(in: NSRange(location: row.contentRange.location, length: 0),
                                            with: "[\(state)] "), row.range.location)
        }
        let body = blockContent(of: row)
        // Indent continuation lines so a multi-line paragraph stays one task.
        let task = "- [\(state)] " + body.replacingOccurrences(of: "\n", with: "\n      ")
        return replacingRow(at: index, with: task, kind: .listItem)
    }

    /// Removes block and inline Markdown formatting from just this row.
    public func resettingRow(at index: Int,
                             recognizesWikiLinks: Bool = false,
                             recognizesObsidianEmbeds: Bool = false) -> (text: String, selection: Int)? {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        var body = blockContent(of: row)
        // Code contents are literal: Markdown-looking text inside is not styling.
        if row.kind != .code {
            let parsed = MarkdownImageParser.ParsedSource(body)
            let refsByRange = Dictionary(uniqueKeysWithValues: parsed.references(
                recognizesFrontmatter: false,
                recognizesObsidianEmbeds: recognizesObsidianEmbeds
            ).map { ($0.sourceRange, $0) })
            var imageReplacements: [NSRange: String] = [:]
            let tokenizer = HighlightTokenizer(recognizesWikiLinks: recognizesWikiLinks,
                                               recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            let tokens = tokenizer.tokens(in: body, parsed: parsed).compactMap { token -> Token? in
                switch token.kind {
                case .bold, .italic, .boldItalic, .strikethrough, .codeInline, .link, .wikiLink, .autoLink:
                    return token
                case .image:
                    // Use the image's label as plain text, without a preview glyph.
                    if let ref = refsByRange[token.range], ref.syntax != .standard {
                        let fallback = (ref.destination as NSString).lastPathComponent
                        imageReplacements[token.range] = !ref.altText.isEmpty
                            ? ref.altText : (fallback.isEmpty ? ref.destination : fallback)
                        return token
                    }
                    return Token(range: token.range, kind: .link)
                default: return nil
                }
            }
            let stripper = SyntaxStripper(recognizesWikiLinks: recognizesWikiLinks,
                                          recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            body = stripper.strip(markdown: body, tokens: tokens, imageReplacements: imageReplacements, parsed: parsed).cleanedText
        }
        return replacingRow(at: index, with: body, kind: .paragraph)
    }

    private func blockContent(of row: Row) -> String {
        var lines = (source as NSString).substring(with: row.contentRange).components(separatedBy: "\n")
        switch row.kind {
        case .heading: break // contentRange already excludes ATX or Setext delimiters.
        case .quote:
            lines = lines.map { $0.replacingOccurrences(of: #"^[ \t]*(?:>[ \t]*)+"#, with: "", options: .regularExpression) }
        case .code:
            if let opening = lines.first, let fence = Self.fence(opening.trimmingCharacters(in: .whitespaces)) {
                lines.removeFirst()
                if let last = lines.last?.trimmingCharacters(in: .whitespaces),
                   last.count >= fence.1, last.allSatisfy({ $0 == fence.0 }) { lines.removeLast() }
            }
        case .listItem:
            lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        case .table:
            // A literal pipe also uses the table row classification; only
            // remove grid syntax when there is a real table separator.
            let separator = #"^[ \t]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)+\|?[ \t]*$"#
            if lines.contains(where: { $0.range(of: separator, options: .regularExpression) != nil }) {
                lines = lines.filter { $0.range(of: separator, options: .regularExpression) == nil }
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "| \t"))
                        .replacingOccurrences(of: "|", with: "\t") }
            }
        case .rule: return ""
        case .paragraph: break
        }
        return lines.joined(separator: "\n")
    }

    private func replacingRow(at index: Int, with body: String, kind: Row.Kind) -> (text: String, selection: Int) {
        let ns = source as NSString
        let row = rows[index]
        // Resetting an item must not merge its text into an adjacent list or
        // paragraph. Keep existing whitespace and add a blank line only as needed.
        func extraBreak(between range: NSRange, other: Row.Kind) -> String {
            if kind == .listItem && other == .listItem { return "" }
            let count = ns.substring(with: range).filter { $0 == "\n" }.count
            return String(repeating: "\n", count: max(0, 2 - count))
        }
        let before = index > 0 ? extraBreak(between: NSRange(location: NSMaxRange(rows[index - 1].range),
            length: row.range.location - NSMaxRange(rows[index - 1].range)), other: rows[index - 1].kind) : ""
        let after = index + 1 < rows.count ? extraBreak(between: NSRange(location: NSMaxRange(row.range),
            length: rows[index + 1].range.location - NSMaxRange(row.range)), other: rows[index + 1].kind) : ""
        return (ns.replacingCharacters(in: row.range, with: before + body + after), row.range.location + before.utf16.count)
    }

    // Each pattern runs only after a cheap check of the first code unit that
    // every match must start with. The NSRegularExpression patterns are
    // compiled once. The `String.range(of:options:)` searches stay as they
    // are: that API matches whole Characters and anchors `$` differently from
    // NSRegularExpression, and Foundation caches its compiled patterns.
    private static let atxOpening = try! NSRegularExpression(pattern: #"^[ \t]*(#{1,6})(?:[ \t]+|$)"#)
    private static let atxClosing = try! NSRegularExpression(pattern: #"[ \t]+#+[ \t]*$"#)
    private static let listPrefixPattern = try! NSRegularExpression(pattern: #"^[ \t]*([-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\](?:[ \t]+|$))?"#)

    /// The first code unit after leading spaces and tabs, the position `^[ \t]*` leaves a pattern at.
    private static func firstUnitAfterIndentation(of text: String) -> UInt16? {
        text.utf16.first { $0 != 0x20 && $0 != 0x09 }
    }

    /// Whether `unit` can begin a list marker: `-`, `+`, `*`, or an ASCII digit.
    private static func canBeginListMarker(_ unit: UInt16?) -> Bool {
        guard let unit else { return false }
        return unit == 0x2D || unit == 0x2B || unit == 0x2A || (0x30...0x39).contains(unit)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func isSetextUnderline(_ trimmed: String) -> Bool {
        guard let first = trimmed.utf16.first, first == 0x3D || first == 0x2D else { return false }
        return trimmed.range(of: #"^(?:=+|-+)$"#, options: .regularExpression) != nil
    }

    private static func atxHeading(in line: String) -> (level: Int, content: NSRange)? {
        guard firstUnitAfterIndentation(of: line) == 0x23,
              let match = firstMatch(atxOpening, in: line) else { return nil }
        let ns = line as NSString
        let start = NSMaxRange(match.range)
        let closing = firstMatch(atxClosing, in: line)?.range.location ?? NSNotFound
        let end = closing == NSNotFound ? ns.length : max(start, closing)
        return (match.range(at: 1).length, NSRange(location: start, length: end - start))
    }

    private static func taskMarker(in line: String) -> (Int, Bool)? {
        guard canBeginListMarker(firstUnitAfterIndentation(of: line)),
              let match = line.range(of: #"^[ \t]*(?:[-+*]|[0-9]+[.)])[ \t]+\[([ xX])\](?=[ \t]|$)"#, options: .regularExpression) else { return nil }
        let prefix = String(line[match]) as NSString
        let position = prefix.length - 2
        return (position, prefix.substring(with: NSRange(location: position, length: 1)).lowercased() == "x")
    }

    private static func listPrefix(in line: String) -> (length: Int, marker: String)? {
        guard canBeginListMarker(firstUnitAfterIndentation(of: line)),
              let match = firstMatch(listPrefixPattern, in: line) else { return nil }
        let marker = (line as NSString).substring(with: match.range(at: 1))
        return (match.range.length, "-+*".contains(marker) ? "•" : marker)
    }

    private static func fence(_ text: String) -> (Character, Int)? {
        guard let first = text.first, first == "`" || first == "~" else { return nil }
        let count = text.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }

    /// At least three of the same `-`, `*`, or `_`, with only spaces and tabs between them.
    static func isThematicBreak(_ trimmed: String) -> Bool {
        guard let first = trimmed.first, "-*_".contains(first) else { return false }
        var count = 0
        for character in trimmed where character != " " && character != "\t" {
            guard character == first else { return false }
            count += 1
        }
        return count >= 3
    }

    private static func kind(of line: Line) -> Row.Kind {
        let trimmed = line.trimmed
        if fence(trimmed) != nil { return .code }
        if atxHeading(in: line.text) != nil { return .heading }
        if isThematicBreak(trimmed) { return .rule }
        if canBeginListMarker(trimmed.utf16.first),
           trimmed.range(of: #"^(?:[-+*]|[0-9]+[.)])[ \t]+"#, options: .regularExpression) != nil { return .listItem }
        if trimmed.hasPrefix(">") { return .quote }
        if trimmed.contains("|") { return .table }
        return .paragraph
    }
}

extension RandomAccessCollection where Index == Int {
    /// Binary-search equivalent of `lastIndex(where: { location($0) <= target })`
    /// for elements whose locations never decrease.
    func lastIndex(atOrBefore target: Int, location: (Element) -> Int) -> Int? {
        var low = startIndex, high = endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if location(self[middle]) <= target { low = middle + 1 } else { high = middle }
        }
        return low == startIndex ? nil : low - 1
    }
}
