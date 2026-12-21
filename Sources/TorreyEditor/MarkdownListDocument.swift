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

    /// A document of `rows`, the parse of `source` (or of the text around them).
    private init(source: String, rows: [Row]) {
        self.source = source
        self.rows = rows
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
        Self.replaceRows(range, of: &rows, with: replacements, shiftingLaterBy: delta)
    }

    private static func replaceRows(_ range: Range<Int>, of rows: inout [Row], with replacements: [Row], shiftingLaterBy delta: Int) {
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
        return Self.reparsedRows(rows, opensFrontmatter: rows[0].range.location == 0 && Self.opensFrontmatter(source as NSString),
                                 replacing: range, length: length, in: newSource)
    }

    /// `reparsedRows(replacing:length:in:)` for `rows`, the parse of a source
    /// whose first line `opensFrontmatter` (only asked when the first row starts it).
    private static func reparsedRows(_ rows: [Row], opensFrontmatter oldOpens: Bool, replacing range: NSRange, length: Int,
                                     in newSource: NSString) -> (old: Range<Int>, new: [Row])? {
        guard !rows.isEmpty else { return nil }
        let delta = length - range.length
        if range.location < rows[0].range.location
            || (rows[0].range.location == 0 && (oldOpens || opensFrontmatter(newSource))) { return nil }
        let edited = rowIndex(in: rows, atSourceLocation: range.location) ?? 0
        let first = max(0, edited - 1)
        let editEnd = range.location + length
        var lines = Lines(newSource, from: rows[first].range.location)
        var replacements: [Row] = []
        var last = rows.count
        _ = parseRows(&lines, from: 0, limit: nil) { row in
            if row.range.location >= editEnd, let match = rowIndex(in: rows, atSourceLocation: row.range.location - delta),
               match >= first, rows[match].range.location == row.range.location - delta {
                assert(rows[match].shifted(by: delta) == row, "Lists rows disagree after their parses met")
                last = match
                return false
            }
            replacements.append(row)
            return true
        }
        return (first..<last, replacements)
    }

    /// `reparsedRows(replacing:length:in:)`, without parsing the rows the
    /// change only moved: a row of `newSource` whose text equals a row's the
    /// change reaches, and whose next line ends it as that row ended, is that
    /// row (a row parses from its own lines and decides its end from the line
    /// after it). Only rows with new text are parsed, so a change that moves
    /// or rewrites rows far apart costs what it rewrote, not what lies between.
    /// `reused[i]` is the row of this parse that `new[i]` is, moved, or nil.
    func reparsedRowsReusing(replacing range: NSRange, length: Int, in newSource: NSString)
        -> (old: Range<Int>, new: [Row], reused: [Int?])? {
        guard !rows.isEmpty else { return nil }
        let old = source as NSString
        let delta = length - range.length
        if range.location < rows[0].range.location
            || (rows[0].range.location == 0 && (Self.opensFrontmatter(old) || Self.opensFrontmatter(newSource))) { return nil }
        let edited = row(atSourceLocation: range.location) ?? 0
        let first = max(0, edited - 1)
        let editEnd = range.location + length
        let text = UnitWindow(newSource)
        // The rows the change can have moved: up to the last one starting before its end.
        var matcher = RowMatcher(rows: rows, candidates: first..<((row(atSourceLocation: NSMaxRange(range)) ?? first) + 1),
                                 old: UnitWindow(old), new: text)
        var replacements: [Row] = [], reused: [Int?] = []
        var last = rows.count
        // The first row's start is a line start, which the change may have left blank.
        var location = Self.rowStart(from: rows[first].range.location, in: text) ?? text.length
        var expected = first
        while location < text.length {
            // From a row starting after the change where one started before, both parses agree.
            if location >= editEnd, let match = row(atSourceLocation: location - delta), match >= first,
               rows[match].range.location == location - delta {
                last = match
                break
            }
            let row: Row
            if let match = matcher.match(at: location, expecting: expected) {
                row = rows[match].shifted(by: location - rows[match].range.location)
                reused.append(match)
                expected = match + 1
            } else {
                guard let parsed = Self.parseRows(in: newSource, from: location, count: 1).first else { break }
                assert(parsed.range.location == location, "Lists rows start where a line with text does")
                row = parsed
                reused.append(nil)
            }
            replacements.append(row)
            guard let next = Self.nextRowStart(after: NSMaxRange(row.range), in: text) else { break }
            location = next
        }
        return (first..<last, replacements, reused)
    }

    /// Finds, for a row start of the new source, a row of the old parse with
    /// the same text that a parse of the new source would find there.
    private struct RowMatcher {
        let rows: [Row]
        let candidates: Range<Int>
        let old: UnitWindow
        let new: UnitWindow
        private var used: [Bool]
        /// Candidates by their first line, built at the first miss.
        private var byFirstLine: [FirstLine: [Int]]?

        init(rows: [Row], candidates: Range<Int>, old: UnitWindow, new: UnitWindow) {
            self.rows = rows
            self.candidates = candidates.clamped(to: rows.indices)
            self.old = old
            self.new = new
            used = Array(repeating: false, count: self.candidates.count)
        }

        /// The unused candidate at `location`: `expected` or the one after it
        /// (a change in between), else one with the same first line, preferring
        /// the first after `expected` so the order of kept rows ascends.
        mutating func match(at location: Int, expecting expected: Int) -> Int? {
            for candidate in [expected, expected + 1] where isFree(candidate) && fits(candidate, at: location) {
                return take(candidate)
            }
            if byFirstLine == nil {
                var index: [FirstLine: [Int]] = [:]
                for candidate in candidates {
                    let row = rows[candidate].range
                    index[FirstLine(old, at: row.location, limit: NSMaxRange(row)), default: []].append(candidate)
                }
                byFirstLine = index
            }
            guard let found = byFirstLine?[FirstLine(new, at: location, limit: new.length)] else { return nil }
            let start = found.lastIndex(atOrBefore: expected - 1, location: { $0 }).map { $0 + 1 } ?? 0
            var tries = 0
            for offset in found.indices {
                let candidate = found[(start + offset) % found.count]
                guard isFree(candidate) else { continue }
                if fits(candidate, at: location) { return take(candidate) }
                tries += 1
                if tries == 16 { break }
            }
            return nil
        }

        private func isFree(_ candidate: Int) -> Bool {
            candidates.contains(candidate) && !used[candidate - candidates.lowerBound]
        }

        private mutating func take(_ candidate: Int) -> Int {
            used[candidate - candidates.lowerBound] = true
            return candidate
        }

        /// Whether row `index`'s text is at `location` and a parse there would end it where it ends.
        private func fits(_ index: Int, at location: Int) -> Bool {
            let row = rows[index]
            let end = location + row.range.length
            guard end <= new.length, UnitWindow.same(old, from: row.range.location, new, from: location, count: row.range.length)
            else { return false }
            return MarkdownListDocument.endsRow(row, of: old.text, at: end, in: new)
        }
    }

    /// A line's code units up to its end or `limit`, as a hash key.
    private struct FirstLine: Hashable {
        let hash: UInt64
        let length: Int

        init(_ text: UnitWindow, at location: Int, limit: Int) {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            var index = location
            while index < limit {
                let unit = text[index]
                if MarkdownListDocument.isLineTerminator(unit) { break }
                hash = (hash ^ UInt64(unit)) &* 0x0100_0000_01B3
                index += 1
            }
            self.hash = hash
            length = index - location
        }
    }

    /// A string's code units, read in place when it stores them as UTF-16 and
    /// otherwise through a buffer refilled from the unit asked for onward
    /// (reads mostly move forward).
    private final class UnitWindow {
        let text: NSString
        let length: Int
        private let direct: UnsafePointer<unichar>?
        private let buffer: UnsafeMutablePointer<unichar>
        private static let capacity = 4096
        private var start = 0, count = 0

        init(_ text: NSString) {
            self.text = text
            length = text.length
            direct = CFStringGetCharactersPtr(text as CFString)
            buffer = .allocate(capacity: Self.capacity)
        }

        deinit { buffer.deallocate() }

        subscript(index: Int) -> unichar {
            if let direct { return direct[index] }
            if index < start || index >= start + count {
                start = index
                count = min(Self.capacity, length - index)
                text.getCharacters(buffer, range: NSRange(location: start, length: count))
            }
            return buffer[index - start]
        }

        /// Whether `count` units of `a` from `aStart` equal those of `b` from `bStart`.
        static func same(_ a: UnitWindow, from aStart: Int, _ b: UnitWindow, from bStart: Int, count: Int) -> Bool {
            if let x = a.direct, let y = b.direct { return memcmp(x + aStart, y + bStart, count * MemoryLayout<unichar>.size) == 0 }
            return withUnsafeTemporaryAllocation(of: unichar.self, capacity: 512) { scratch in
                let x = scratch.baseAddress!, y = scratch.baseAddress! + 256
                var done = 0
                while done < count {
                    let length = min(256, count - done)
                    a.copy(NSRange(location: aStart + done, length: length), into: x)
                    b.copy(NSRange(location: bStart + done, length: length), into: y)
                    if memcmp(x, y, length * MemoryLayout<unichar>.size) != 0 { return false }
                    done += length
                }
                return true
            }
        }

        private func copy(_ range: NSRange, into destination: UnsafeMutablePointer<unichar>) {
            if let direct {
                destination.update(from: direct + range.location, count: range.length)
            } else {
                text.getCharacters(destination, range: range)
            }
        }
    }

    /// Whether a parse of `new` reading `row`'s text (from `old`) so that it
    /// ends at `end` stops there: a line break or the end follows, and the
    /// line after it, if any, does not continue the row, exactly as
    /// `parseRows` decides. An unclosed fence runs to the end of the text.
    private static func endsRow(_ row: Row, of old: NSString, at end: Int, in new: UnitWindow) -> Bool {
        var next = end
        if next < new.length {
            let unit = new[next]
            guard isLineTerminator(unit) else { return false }
            next += unit == 0x0D && next + 1 < new.length && new[next + 1] == 0x0A ? 2 : 1
        }
        if row.kind == .code, !closesFence(row, in: old) { return next >= new.length }
        guard next < new.length else { return true }
        // The line after: blank (only white space) ends every row.
        var index = next
        while index < new.length, isWhitespace(new[index]) { index += 1 }
        if index == new.length || isLineTerminator(new[index]) { return true }
        func line() -> Line {
            var contentsEnd = 0
            new.text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: next, length: 0))
            return Line(range: NSRange(location: next, length: contentsEnd - next), end: contentsEnd,
                        text: new.text.substring(with: NSRange(location: next, length: contentsEnd - next)))
        }
        switch row.kind {
        case .heading, .rule, .code:
            return true
        case .paragraph:
            // Only a Setext underline can extend a paragraph.
            return !isSetextUnderline(line().trimmed)
        case .quote, .table:
            return kind(of: line()) != row.kind
        case .listItem:
            // Only an indented paragraph line continues an item. A bullet with
            // text after it is an item or a rule, never paragraph text.
            let indented = new[next] == 0x20 || new[next] == 0x09
            guard indented else { return true }
            if [0x2D, 0x2B, 0x2A].contains(new[index]), index + 1 < new.length, [0x20, 0x09].contains(new[index + 1]) {
                var text = index + 1
                while text < new.length, isWhitespace(new[text]) { text += 1 }
                if text < new.length, !isLineTerminator(new[text]) { return true }
            }
            return kind(of: line()) != .paragraph
        }
    }

    /// Whether a code row's last line closes the fence its first line opens.
    private static func closesFence(_ row: Row, in source: NSString) -> Bool {
        guard row.range.length > 0 else { return false }
        let lastLine = source.lineRange(for: NSRange(location: NSMaxRange(row.range) - 1, length: 0))
        guard lastLine.location > row.range.location else { return false }
        var firstEnd = 0
        source.getLineStart(nil, end: nil, contentsEnd: &firstEnd, for: NSRange(location: row.range.location, length: 0))
        let opening = source.substring(with: NSRange(location: row.range.location, length: firstEnd - row.range.location))
        guard let fence = fence(opening.trimmingCharacters(in: .whitespaces)) else { return false }
        let closing = source.substring(with: NSRange(location: lastLine.location, length: NSMaxRange(row.range) - lastLine.location))
            .trimmingCharacters(in: .whitespaces)
        let run = closing.prefix(while: { $0 == fence.0 })
        return run.count >= fence.1 && closing.dropFirst(run.count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Where the next row starts after a row ending at `end` (at its last
    /// line's line break): the next line with text, or nil when none follows.
    private static func nextRowStart(after end: Int, in text: UnitWindow) -> Int? {
        guard end < text.length else { return nil }
        return rowStart(from: end + (text[end] == 0x0D && end + 1 < text.length && text[end + 1] == 0x0A ? 2 : 1), in: text)
    }

    /// The first line with text from the line starting at `lineStart`, or nil when none follows.
    private static func rowStart(from lineStart: Int, in text: UnitWindow) -> Int? {
        var location = lineStart
        while location < text.length {
            var index = location
            while index < text.length, isWhitespace(text[index]) { index += 1 }
            guard index < text.length else { return nil }
            let unit = text[index]
            if !isLineTerminator(unit) { return location }
            location = index + (unit == 0x0D && index + 1 < text.length && text[index + 1] == 0x0A ? 2 : 1)
        }
        return nil
    }

    /// The line terminators `NSString` breaks lines at (CRLF is two of them).
    private static func isLineTerminator(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Whether trimming with `.whitespaces` removes this code unit, as a blank line's test does.
    private static func isWhitespace(_ unit: unichar) -> Bool {
        if unit == 0x20 || unit == 0x09 { return true }
        guard unit >= 0x80 else { return false }
        return Unicode.Scalar(unit).map { CharacterSet.whitespaces.contains($0) } ?? false
    }

    /// Whether `text`'s first line is `---`: frontmatter then decides where the
    /// first row starts. An edit before the first row can make or break it,
    /// and an unclosed one can close anywhere.
    private static func opensFrontmatter(_ text: NSString) -> Bool {
        var end = 0
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: 0, length: 0))
        return text.substring(to: end).trimmingCharacters(in: .whitespaces) == "---"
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
        Self.rowIndex(in: rows, atSourceLocation: location)
    }

    private static func rowIndex(in rows: [Row], atSourceLocation location: Int) -> Int? {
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
        // Built in UTF-16, copying runs of the source that stay together in
        // one piece: appending each row to a Swift string would transcode it,
        // and separate substrings would allocate for every row and gap.
        var output = UnitBuilder(source: ns, capacity: ns.length + 2 * order.count)
        output.append(NSRange(location: 0, length: rows[0].range.location))
        let gaps = moveGaps(for: order, in: ns)
        var selection = output.length
        for (slot, original) in order.enumerated() {
            if slot == target { selection = output.length }
            output.append(rows[original].range)
            if slot < gaps.count {
                output.append(gaps[slot].range)
                if gaps[slot].repeatBreak { output.append(gaps[slot].range) }
            }
        }
        let end = NSMaxRange(rows[rows.count - 1].range)
        output.append(NSRange(location: end, length: ns.length - end))
        return RowsChange(text: (output.finish() as String).listsSource, selection: selection,
                          selectedRows: IndexSet(integersIn: target..<(target + indexes.count)))
    }

    /// UTF-16 text assembled from ranges of a source and line feeds, copying
    /// each run of adjacent source ranges at once.
    private struct UnitBuilder: ~Copyable {
        private let source: NSString
        private let buffer: UnsafeMutablePointer<unichar>
        private let capacity: Int
        private var count = 0
        /// The source range waiting to be copied, which the next range may extend.
        private var run = NSRange(location: 0, length: 0)

        init(source: NSString, capacity: Int) {
            self.source = source
            self.capacity = max(1, capacity)
            // `malloc`, which the string made by `finish` frees with `free`.
            buffer = malloc(self.capacity * MemoryLayout<unichar>.stride)!.bindMemory(to: unichar.self, capacity: self.capacity)
        }

        /// The length so far.
        var length: Int { count + run.length }

        mutating func append(_ range: NSRange) {
            guard range.length > 0 else { return }
            if run.length > 0, NSMaxRange(run) == range.location {
                run.length += range.length
            } else {
                flush()
                run = range
            }
        }

        private mutating func flush() {
            guard run.length > 0 else { return }
            precondition(count + run.length <= capacity, "Lists move text overflows its buffer")
            source.getCharacters(buffer + count, range: run)
            count += run.length
            run = NSRange(location: 0, length: 0)
        }

        /// The text, which now owns the buffer.
        consuming func finish() -> NSString {
            flush()
            return NSString(charactersNoCopy: buffer, length: count, freeWhenDone: true)
        }
    }

    /// Keep each surviving pair's original separator, including whitespace on blank
    /// lines. Reuse the displaced separators once each at the new boundaries.
    func moveGaps(for order: [Int], in ns: NSString) -> [(range: NSRange, repeatBreak: Bool)] {
        func gap(after index: Int) -> NSRange {
            let start = NSMaxRange(rows[index].range)
            return NSRange(location: start, length: rows[index + 1].range.location - start)
        }
        func singleBreak(_ range: NSRange) -> Bool {
            range.length == 1 || (range.length == 2 && ns.character(at: range.location) == 13
                && ns.character(at: range.location + 1) == 10)
        }
        var available = Array(repeating: true, count: rows.count - 1)
        var result = [(range: NSRange, repeatBreak: Bool)]()
        var changed = [Int]()
        for (left, right) in zip(order, order.dropFirst()) {
            if right == left + 1 {
                available[left] = false
                result.append((gap(after: left), false))
            } else {
                changed.append(result.count)
                result.append((NSRange(), needsBlankLine(after: rows[left], before: rows[right], in: ns)))
            }
        }
        // Reserve existing blank lines for boundaries that need them first.
        var wide = available.indices.filter { available[$0] && !singleBreak(gap(after: $0)) }.makeIterator()
        for slot in changed where result[slot].repeatBreak {
            guard let index = wide.next() else { break }
            result[slot] = (gap(after: index), false)
            available[index] = false
        }
        var remaining = available.indices.filter { available[$0] }.makeIterator()
        for slot in changed where result[slot].range.length == 0 {
            // Each broken adjacency supplies exactly one separator.
            result[slot].range = gap(after: remaining.next()!)
        }
        return result
    }

    /// Only separate new neighbours when Markdown would absorb one into the other.
    private func needsBlankLine(after first: Row, before second: Row, in ns: NSString) -> Bool {
        switch (first.kind, second.kind) {
        case (.listItem, .paragraph), (.quote, .paragraph), (.quote, .quote), (.table, .table):
            return true
        case (.paragraph, .rule), (.paragraph, .paragraph):
            // A line of dashes or equals would turn the preceding text into a heading.
            let unit = ns.character(at: second.range.location)
            guard unit == 45 || unit == 61 || unit == 32 || unit == 9 else { return false }
            return Self.isSetextUnderline(ns.substring(with: second.range).trimmingCharacters(in: .whitespaces))
        case (.paragraph, .listItem):
            // Only an ordered list starting at 1 can interrupt a paragraph.
            return second.marker != "•" && second.marker != "1." && second.marker != "1)"
        default:
            return false
        }
    }

    /// A replacement of `range` of a source by `replacement`, and the source
    /// location to select afterwards.
    struct RowEdit {
        let range: NSRange
        let replacement: String
        let selection: Int
    }

    /// Applies row edits from the end, retaining source anchors when a block splits.
    ///
    /// `transform` gets each row in a document of only that row and the rows
    /// beside it, which is all a row's edit reads, and returns the edit in that
    /// document's coordinates. The edits apply to one copy of the text, and
    /// each re-parses only the rows it reaches.
    func changingRows(_ indexes: IndexSet, transform: (MarkdownListDocument, Int) -> RowEdit?) -> RowsChange? {
        guard !indexes.isEmpty, indexes.allSatisfy({ rows.indices.contains($0) }) else { return nil }
        let text = NSMutableString(string: source)
        var rows = self.rows
        var locations = Dictionary(uniqueKeysWithValues: indexes.map { ($0, rows[$0].range.location) })
        for index in indexes.reversed() {
            guard let location = locations[index], let current = Self.rowIndex(in: rows, atSourceLocation: location) else { continue }
            let window = Self.window(around: current, of: rows, in: text)
            guard let edit = transform(window.document, window.index) else { continue }
            let range = NSRange(location: edit.range.location + window.offset, length: edit.range.length)
            let length = (edit.replacement as NSString).length
            let delta = length - range.length
            let opensFrontmatter = !rows.isEmpty && rows[0].range.location == 0 && Self.opensFrontmatter(text)
            text.replaceCharacters(in: range, with: edit.replacement)
            if let changed = Self.reparsedRows(rows, opensFrontmatter: opensFrontmatter, replacing: range, length: length, in: text) {
                Self.replaceRows(changed.old, of: &rows, with: changed.new, shiftingLaterBy: delta)
            } else {
                rows = MarkdownListDocument(text as String).rows
            }
            for later in indexes where later > index { locations[later]! += delta }
            locations[index] = edit.selection + window.offset
        }
        let output = (text as String).listsSource
        guard output != source else { return nil }
        let selected = IndexSet(locations.values.compactMap { Self.rowIndex(in: rows, atSourceLocation: $0) })
        return RowsChange(text: output, selection: locations[indexes.first!]!, selectedRows: selected)
    }

    /// Row `index` of `rows` (the parse of `text`) and the rows beside it, as
    /// a document of the text from the first's start to the last's end, which
    /// starts at `offset` of `text`.
    private static func window(around index: Int, of rows: [Row], in text: NSString)
        -> (document: MarkdownListDocument, index: Int, offset: Int) {
        let lower = max(0, index - 1), upper = min(rows.count - 1, index + 1)
        let start = rows[lower].range.location, end = NSMaxRange(rows[upper].range)
        let local = rows[lower...upper].map { $0.shifted(by: -start) }
        return (MarkdownListDocument(source: text.substring(with: NSRange(location: start, length: end - start)), rows: local),
                index - lower, start)
    }

    /// The source with `edit` applied, and where to select.
    private func applying(_ edit: RowEdit) -> (text: String, selection: Int) {
        (source.replacingListsRange(edit.range, with: edit.replacement), edit.selection)
    }

    public func settingListType(in indexes: IndexSet, to type: ListType) -> RowsChange? {
        changingRows(indexes) { $0.listTypeEdit(in: $1, to: type) }
    }

    public func togglingCheckbox(in index: Int) -> String? {
        guard rows.indices.contains(index), let marker = rows[index].checkbox else { return nil }
        return source.replacingListsRange(marker, with: rows[index].isChecked ? " " : "x")
    }

    /// Changes a row's block type while retaining inline Markdown and hard breaks.
    public func settingListType(in index: Int, to type: ListType) -> (text: String, selection: Int)? {
        listTypeEdit(in: index, to: type).map(applying)
    }

    /// The edit `settingListType(in:to:)` makes.
    func listTypeEdit(in index: Int, to type: ListType) -> RowEdit? {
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
            return rowEdit(at: index, with: body, kind: .paragraph)
        }
        if let level = type.headingLevel {
            // Markdown headings occupy one line. Retain any continuation lines
            // as the paragraph that follows the heading rather than losing text.
            return rowEdit(at: index, with: String(repeating: "#", count: level) + " " + body, kind: .heading)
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
        return rowEdit(at: index, with: body, kind: .listItem)
    }

    /// Adds a task marker or sets an existing task's state without duplicating it.
    public func settingCheckbox(in index: Int, checked: Bool) -> (text: String, selection: Int)? {
        checkboxEdit(in: index, checked: checked).map(applying)
    }

    /// The edit `settingCheckbox(in:checked:)` makes.
    func checkboxEdit(in index: Int, checked: Bool) -> RowEdit? {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        let state = checked ? "x" : " "
        if let checkbox = row.checkbox {
            return RowEdit(range: checkbox, replacement: state, selection: row.range.location)
        }
        if row.kind == .listItem {
            return RowEdit(range: NSRange(location: row.contentRange.location, length: 0), replacement: "[\(state)] ",
                           selection: row.range.location)
        }
        let body = blockContent(of: row)
        // Indent continuation lines so a multi-line paragraph stays one task.
        let task = "- [\(state)] " + body.replacingOccurrences(of: "\n", with: "\n      ")
        return rowEdit(at: index, with: task, kind: .listItem)
    }

    /// Whether `body` starts and ends with `wrapper` (two of them, not one shared).
    static func isWrapped(_ body: String, in wrapper: String) -> Bool {
        body.hasPrefix(wrapper) && body.hasSuffix(wrapper) && body.count >= wrapper.count * 2
    }

    /// Wraps a row's content in `wrapper` (`**` for bold, say), or with
    /// `removing` takes off the one around it; nil for an empty row, or one
    /// already wrapped when adding.
    func wrapperEdit(in index: Int, wrapper: String, removing: Bool) -> RowEdit? {
        let range = rows[index].contentRange
        let body = (source as NSString).substring(with: range)
        guard !body.isEmpty, removing || !Self.isWrapped(body, in: wrapper) else { return nil }
        let replacement = removing ? String(body.dropFirst(wrapper.count).dropLast(wrapper.count)) : wrapper + body + wrapper
        return RowEdit(range: range, replacement: replacement, selection: rows[index].range.location)
    }

    /// Removes block and inline Markdown formatting from just this row.
    public func resettingRow(at index: Int,
                             recognizesWikiLinks: Bool = false,
                             recognizesObsidianEmbeds: Bool = false) -> (text: String, selection: Int)? {
        resetEdit(at: index, recognizesWikiLinks: recognizesWikiLinks,
                  recognizesObsidianEmbeds: recognizesObsidianEmbeds).map(applying)
    }

    /// The edit `resettingRow(at:)` makes.
    func resetEdit(at index: Int, recognizesWikiLinks: Bool = false, recognizesObsidianEmbeds: Bool = false) -> RowEdit? {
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
        return rowEdit(at: index, with: body, kind: .paragraph)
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

    /// Replaces row `index` with `body`, a block of `kind`.
    private func rowEdit(at index: Int, with body: String, kind: Row.Kind) -> RowEdit {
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
        return RowEdit(range: row.range, replacement: before + body + after, selection: row.range.location + before.utf16.count)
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

extension String {
    /// Preserve unpaired UTF-16 surrogates when assembling rows. Swift's
    /// normal conversion to contiguous UTF-8 would replace them with U+FFFD.
    var listsSource: String {
        if isContiguousUTF8 { return self }
        let source = self as NSString as CFString
        let length = CFStringGetLength(source)
        let encoding = CFStringBuiltInEncodings.UTF8.rawValue
        let capacity = CFStringGetMaximumSizeForEncoding(length, encoding)
        var converted = 0
        let copy = String(unsafeUninitializedCapacity: capacity) { buffer in
            var used = 0
            converted = CFStringGetBytes(source, CFRange(location: 0, length: length), encoding, 0, false,
                                         buffer.baseAddress, buffer.count, &used)
            return converted == length ? used : 0
        }
        return converted == length ? copy : self
    }

    func replacingListsRange(_ range: NSRange, with replacement: String) -> String {
        let native = replacement.listsSource
        guard isContiguousUTF8, native.isContiguousUTF8 else {
            return (self as NSString).replacingCharacters(in: range, with: replacement)
        }
        return replacingUTF16Range(range, with: native)
    }
}
