#if os(macOS)
import AppKit
import Torrey
@testable import TorreyEditor

/// Verbatim copies of the Lists code that per-line regex compilation and
/// linear scans made slow, kept as oracles for the faster versions.
enum LegacyListsReference {
    // MARK: MarkdownListDocument.movingRows (Swift string appends)

    static func movingRows(_ document: MarkdownListDocument, at indexes: IndexSet, to destination: Int)
        -> (text: String, selection: Int, selectedRows: IndexSet)? {
        let rows = document.rows
        guard !indexes.isEmpty, indexes.allSatisfy({ rows.indices.contains($0) }),
              (0...rows.count).contains(destination) else { return nil }
        let remaining = rows.indices.filter { !indexes.contains($0) }
        let target = remaining.firstIndex(where: { $0 >= destination }) ?? remaining.count
        var order = remaining
        order.insert(contentsOf: indexes, at: target)
        guard order != Array(rows.indices) else { return nil }
        let ns = document.source as NSString
        var output = ns.substring(to: rows[0].range.location)
        var selection = output.utf16.count
        for (slot, original) in order.enumerated() {
            if slot == target { selection = output.utf16.count }
            output += ns.substring(with: rows[original].range)
            if slot + 1 < rows.count {
                let gap = NSRange(location: NSMaxRange(rows[slot].range),
                                  length: rows[slot + 1].range.location - NSMaxRange(rows[slot].range))
                var separator = ns.substring(with: gap)
                let needed = MarkdownListDocument.minimumLineBreaks(between: rows[original], and: rows[order[slot + 1]])
                let lineBreaks = separator.filter { $0 == "\n" }.count
                if lineBreaks < needed { separator += String(repeating: "\n", count: needed - lineBreaks) }
                output += separator
            }
        }
        output += ns.substring(from: NSMaxRange(rows[rows.count - 1].range))
        return (output, selection, IndexSet(integersIn: target..<(target + indexes.count)))
    }

    // MARK: MarkdownListDocument.init (rows only)

    private struct Line {
        let range: NSRange
        let end: Int
        let text: String
        var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
        var isBlank: Bool { trimmed.isEmpty }
    }

    typealias Row = MarkdownListDocument.Row

    static func rows(_ source: String) -> [Row] {
        let ns = source as NSString
        var lines: [Line] = []
        var offset = 0
        while offset < ns.length {
            var start = 0, end = 0, contentEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            lines.append(Line(range: NSRange(location: start, length: end - start), end: contentEnd,
                              text: ns.substring(with: NSRange(location: start, length: contentEnd - start))))
            offset = end
        }
        var result: [Row] = []
        var i = 0
        if lines.first?.trimmed == "---",
           let close = lines.indices.dropFirst().first(where: { lines[$0].trimmed == "---" || lines[$0].trimmed == "..." }) {
            i = close + 1
        }
        while i < lines.count {
            if lines[i].isBlank { i += 1; continue }
            let first = i
            let line = lines[i]
            var kind = Self.kind(line.text)
            i += 1
            if kind == .paragraph, i < lines.count,
               lines[i].trimmed.range(of: #"^(?:=+|-+)$"#, options: .regularExpression) != nil {
                kind = .heading
                i += 1
            } else if let fence = Self.fence(line.trimmed) {
                while i < lines.count {
                    let next = lines[i].trimmed
                    i += 1
                    let run = next.prefix(while: { $0 == fence.0 })
                    if run.count >= fence.1 && next.dropFirst(run.count).trimmingCharacters(in: .whitespaces).isEmpty { break }
                }
            } else if kind == .heading || kind == .rule || kind == .paragraph {
            } else {
                while i < lines.count && !lines[i].isBlank {
                    let nextKind = Self.kind(lines[i].text)
                    if kind == .listItem {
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
            result.append(Row(range: range, kind: kind,
                              contentRange: contentRange,
                              marker: prefix?.marker,
                              checkbox: task.map { NSRange(location: range.location + $0.0, length: 1) },
                              isChecked: task?.1 ?? false, headingLevel: headingLevel))
        }
        return result
    }

    private static func atxHeading(in line: String) -> (level: Int, content: NSRange)? {
        let ns = line as NSString
        guard let regex = try? NSRegularExpression(pattern: #"^[ \t]*(#{1,6})(?:[ \t]+|$)"#),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let start = NSMaxRange(match.range)
        let closing = ns.range(of: #"[ \t]+#+[ \t]*$"#, options: .regularExpression)
        let end = closing.location == NSNotFound ? ns.length : max(start, closing.location)
        return (match.range(at: 1).length, NSRange(location: start, length: end - start))
    }

    private static func taskMarker(in line: String) -> (Int, Bool)? {
        guard let match = line.range(of: #"^[ \t]*(?:[-+*]|[0-9]+[.)])[ \t]+\[([ xX])\](?=[ \t]|$)"#, options: .regularExpression) else { return nil }
        let prefix = String(line[match]) as NSString
        let position = prefix.length - 2
        return (position, prefix.substring(with: NSRange(location: position, length: 1)).lowercased() == "x")
    }

    private static func listPrefix(in line: String) -> (length: Int, marker: String)? {
        let pattern = #"^[ \t]*([-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\](?:[ \t]+|$))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        let marker = (line as NSString).substring(with: match.range(at: 1))
        return (match.range.length, "-+*".contains(marker) ? "•" : marker)
    }

    private static func fence(_ text: String) -> (Character, Int)? {
        guard let first = text.first, first == "`" || first == "~" else { return nil }
        let count = text.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }

    private static func kind(_ text: String) -> Row.Kind {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if fence(trimmed) != nil { return .code }
        if atxHeading(in: text) != nil { return .heading }
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        if let first = compact.first, "-*_".contains(first), compact.count >= 3, compact.allSatisfy({ $0 == first }) { return .rule }
        if trimmed.range(of: #"^(?:[-+*]|[0-9]+[.)])[ \t]+"#, options: .regularExpression) != nil { return .listItem }
        if trimmed.hasPrefix(">") { return .quote }
        if trimmed.contains("|") { return .table }
        return .paragraph
    }

    // MARK: MacListsRenderer.compact

    static func compact(_ result: MarkdownRenderer.RenderResult, document: MarkdownListDocument,
                        fontSize: CGFloat, fontFamily: FontFamily) -> MarkdownRenderer.RenderResult {
        let output = NSMutableAttributedString()
        var edits: [(sourceOffset: Int, sourceLength: Int, renderedLength: Int)] = []
        var previousEnd = 0
        for (index, row) in document.rows.enumerated() {
            let range = result.positionMap.renderedRange(fromSource: row.contentRange)
            let start = min(max(previousEnd, range.location), result.attributedString.length)
            let end = min(max(start, NSMaxRange(range)), result.attributedString.length)
            edits.append((previousEnd, start - previousEnd, index == 0 ? 0 : 1))
            if index > 0 { output.append(NSAttributedString(string: "\n")) }
            let line = NSMutableAttributedString(attributedString: result.attributedString.attributedSubstring(from: NSRange(location: start, length: end - start)))
            let contents = line.string as NSString
            for index in stride(from: line.length - 1, through: 0, by: -1) where line.length > 0 {
                if [9, 10, 13, 0x2028, 0x2029].contains(Int(contents.character(at: index))) {
                    line.replaceCharacters(in: NSRange(location: index, length: 1), with: " ")
                }
            }
            output.append(line)
            previousEnd = end
        }
        edits.append((previousEnd, result.attributedString.length - previousEnd, 0))
        let fullRange = NSRange(location: 0, length: output.length)
        output.enumerateAttribute(.font, in: fullRange) { font, range, _ in
            let base = font as? NSFont ?? monoFont(ofSize: fontSize, family: fontFamily)
            output.addAttribute(.font, value: NSFontManager.shared.convert(base, toSize: fontSize), range: range)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = MacListsRenderer.lineHeight(fontSize: fontSize, fontFamily: fontFamily)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        paragraph.paragraphSpacing = max(0, MacListsRenderer.rowHeight(fontSize: fontSize) - paragraph.minimumLineHeight)
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.firstLineHeadIndent = 32
        paragraph.headIndent = 32
        paragraph.tailIndent = -32
        paragraph.tabStops = []
        output.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        output.removeAttribute(.attachment, range: fullRange)
        output.removeAttribute(.kern, range: fullRange)
        return .init(attributedString: output, codeBlockRanges: [], blockquoteBars: [], tableLayouts: [], taskItems: [],
                     positionMap: result.positionMap.followed(by: PositionMap(edits: edits)))
    }
}
#endif
