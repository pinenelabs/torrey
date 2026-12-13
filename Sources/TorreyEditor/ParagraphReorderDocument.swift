import Foundation
import TorreySyntax

/// Untouched neighbours keep their separator: rows that were adjacent stay as spaced as
/// they were, the hole a moved row leaves takes the wider of its two old separators, and
/// the row adopts the spacing of where it lands (a list item joins a list in the list's
/// own spacing). The prefix and the final-newline convention stay where they are.
struct ParagraphReorderDocument {
    let recognizesFrontmatter: Bool
    let recognizesObsidianEmbeds: Bool
    let source: String
    let ranges: [NSRange]
    /// Whether the parser reads each row as a list item.
    let isListItem: [Bool]
    let prefix: String
    let separators: [String]

    init(_ source: String, recognizesFrontmatter: Bool, recognizesObsidianEmbeds: Bool = false) {
        self.recognizesFrontmatter = recognizesFrontmatter
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        self.source = source
        let blocks = MarkdownImageParser.reorderableBlocks(
            in: source,
            recognizesFrontmatter: recognizesFrontmatter,
            recognizesObsidianEmbeds: recognizesObsidianEmbeds
        )
        let ranges = blocks.map(\.range)
        self.ranges = ranges
        isListItem = blocks.map(\.isListItem)
        let ns = source as NSString
        prefix = ns.substring(to: ranges.first?.location ?? ns.length)
        separators = ranges.enumerated().map { i, range in
            let end = NSMaxRange(range)
            let next = i + 1 < ranges.count ? ranges[i + 1].location : ns.length
            return ns.substring(with: NSRange(location: end, length: max(0, next - end)))
        }
    }

    /// The text with block `id` moved before `destination` (nil: the end), and the moved block's range.
    ///
    /// Separators follow the model in the type's comment. If the result changes what a block
    /// means (a paragraph turning into a list item's lazy continuation, say), blank lines are
    /// ensured beside the moved row, then at the hole it left, then both; the first candidate
    /// that keeps every block intact wins, otherwise the move is refused.
    ///
    /// The neighbour model copies and drops separators, so it is used only when every
    /// separator between rows is whitespace. A separator that holds text (a link reference
    /// definition, say) would be lost or doubled; such documents keep every separator in its slot.
    func moving(_ id: Int, before destination: Int?) -> (text: String, selection: NSRange)? {
        guard ranges.indices.contains(id), destination != id,
              destination.map({ ranges.indices.contains($0) }) ?? true else { return nil }
        let blank: Set<UInt16> = [32, 9, 13, 10]
        let separatorsAreWhitespace = separators.dropLast().allSatisfy { $0.utf16.allSatisfy(blank.contains) }
        return separatorsAreWhitespace ? movingByNeighbours(id, before: destination) : movingBySlots(id, before: destination)
    }

    /// Slot model: the rows are permuted and every separator stays in its slot, used exactly once.
    /// Blank lines are ensured at the junctions of the moved row and its old place if needed.
    private func movingBySlots(_ id: Int, before destination: Int?) -> (text: String, selection: NSRange)? {
        var order = Array(ranges.indices); order.removeAll { $0 == id }
        let target = destination.flatMap { order.firstIndex(of: $0) } ?? order.endIndex
        order.insert(id, at: target)
        guard order != Array(ranges.indices) else { return nil }
        let ns = source as NSString
        let junctions: Set<Int> = [id - 1, id, target - 1, target]
        for ensuring in [false, true] {
            var text = prefix
            var selection = NSRange(location: 0, length: 0)
            for (slot, item) in order.enumerated() {
                if item == id { selection = NSRange(location: text.utf16.count, length: ranges[item].length) }
                let separator = separators[slot]
                let repair = ensuring && slot < ranges.count - 1 && junctions.contains(slot)
                text += ns.substring(with: ranges[item]) + (repair ? ensured(separator) : separator)
            }
            if MarkdownImageParser.preservesReorderedBlocks(
                text, from: source,
                recognizesFrontmatter: recognizesFrontmatter,
                recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                reordering: (ranges, order)) { return (text, selection) }
        }
        return nil
    }

    /// Neighbour model (see the type's comment).
    private func movingByNeighbours(_ id: Int, before destination: Int?) -> (text: String, selection: NSRange)? {
        let count = ranges.count
        let rest = ranges.indices.filter { $0 != id }
        let slot = destination.flatMap { rest.firstIndex(of: $0) } ?? rest.count
        guard slot != id else { return nil }  // dropped where it already is
        let ns = source as NSString

        // Gaps between consecutive rows of `rest`; the one spanning the hole takes the wider old separator.
        let hole = id > 0 && id < count - 1 ? wider(separators[id - 1], separators[id]) : ""
        let gaps = rest.indices.dropLast().map { rest[$0 + 1] == rest[$0] + 1 ? separators[rest[$0]] : hole }
        let holeGap = rest.indices.dropLast().first { rest[$0 + 1] != rest[$0] + 1 }

        // What the moved row lost when it left an end of the document or its place between two rows.
        let lost = id == 0 ? separators[0] : id == count - 1 ? separators[count - 2]
            : narrower(separators[id - 1], separators[id])
        let hasBefore = slot > 0, hasAfter = slot < rest.count
        var before = "", after = ""
        if hasBefore && hasAfter {
            before = gaps[slot - 1]; after = before
        } else {
            // At an end: the wider of its neighbour's own gap and what the row lost.
            let neighbourGap = rest.count > 1 ? gaps[hasBefore ? rest.count - 2 : 0] : nil
            before = neighbourGap.map { wider($0, lost) } ?? lost; after = before
        }
        if isListItem[id] {
            let x = hasBefore ? rest[slot - 1] : nil, y = hasAfter ? rest[slot] : nil
            let xIsItem = x.map { isListItem[$0] } ?? false, yIsItem = y.map { isListItem[$0] } ?? false
            if xIsItem && !yIsItem {
                before = slot >= 2 && isListItem[rest[slot - 2]] ? gaps[slot - 2] : newline
            } else if yIsItem && !xIsItem {
                after = slot + 1 < rest.count && isListItem[rest[slot + 1]] ? gaps[slot] : newline
            }
        }

        func build(ensuringSides: Bool, ensuringHole: Bool) -> (text: String, selection: NSRange) {
            var text = prefix
            var selection = NSRange(location: 0, length: 0)
            for position in 0..<count {
                let row = position < slot ? rest[position] : position == slot ? id : rest[position - 1]
                if row == id { selection = NSRange(location: text.utf16.count, length: ranges[row].length) }
                text += ns.substring(with: ranges[row])
                guard position < count - 1 else { text += separators[count - 1]; break }
                if position + 1 == slot { text += ensuringSides ? ensured(before) : before }
                else if position == slot { text += ensuringSides ? ensured(after) : after }
                else {
                    let gap = position < slot ? position : position - 1
                    text += ensuringHole && gap == holeGap ? ensured(gaps[gap]) : gaps[gap]
                }
            }
            return (text, selection)
        }
        let laidOut = (0..<count).map { position in position < slot ? rest[position] : position == slot ? id : rest[position - 1] }
        var tried: Set<String> = []
        for (sides, atHole) in [(false, false), (true, false), (false, true), (true, true)] {
            let candidate = build(ensuringSides: sides, ensuringHole: atHole)
            guard tried.insert(candidate.text).inserted else { continue }
            if MarkdownImageParser.preservesReorderedBlocks(
                candidate.text, from: source,
                recognizesFrontmatter: recognizesFrontmatter,
                recognizesObsidianEmbeds: recognizesObsidianEmbeds,
                reordering: (ranges, laidOut)) { return candidate }
        }
        return nil
    }

    /// The document's own line break, as `movePhoto` detects it.
    private var newline: String { source.contains("\r\n") ? "\r\n" : source.contains("\r") ? "\r" : "\n" }

    /// The number of line breaks in `separator` (CRLF counts once).
    private func lineBreaks(in separator: String) -> Int {
        var breaks = 0, previous: UInt16 = 0
        for unit in separator.utf16 {
            if unit == 13 || (unit == 10 && previous != 13) { breaks += 1 }
            previous = unit
        }
        return breaks
    }

    /// The separator with more line breaks; ties take the first.
    private func wider(_ a: String, _ b: String) -> String { lineBreaks(in: b) > lineBreaks(in: a) ? b : a }
    /// The separator with fewer line breaks; ties take the first.
    private func narrower(_ a: String, _ b: String) -> String { lineBreaks(in: b) < lineBreaks(in: a) ? b : a }
    /// `separator` if it already holds a blank line, else with one line break added.
    private func ensured(_ separator: String) -> String { lineBreaks(in: separator) >= 2 ? separator : separator + newline }
}
