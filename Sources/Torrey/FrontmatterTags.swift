import CoreText
import TorreySyntax
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension MarkdownFrontmatter {
    /// Error thrown when a document's frontmatter has a `tags` structure that
    /// cannot be safely rewritten as a flat tag list without losing metadata.
    public struct UnsupportedTagsFrontmatterError: LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? {
            "This document’s frontmatter uses a custom tags structure. Edit its tags directly in the document."
        }
    }

    /// Trims whitespace and leading `#` markers, returning `nil` when empty or
    /// when the tag cannot be represented losslessly as a single-line scalar.
    public static func normalizeTag(_ raw: String) -> String? {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let stripped = String(collapsed.drop { $0 == "#" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        guard FrontmatterTags.formatScalar(stripped, toml: false) != nil,
              FrontmatterTags.formatScalar(stripped, toml: true) != nil else { return nil }
        return stripped
    }

    /// Case-insensitive identity key for matching and deduplicating tags.
    public static func canonicalTagKey(_ tag: String) -> String {
        tag.folding(options: [.caseInsensitive], locale: nil)
    }

    /// Recognized root `tags` in YAML or TOML frontmatter, deduplicated
    /// case-insensitively in order of appearance. Matches Render tag chips.
    public static func tags(in source: String) -> [String] {
        guard let block = range(in: source) else { return [] }
        let ns = source as NSString
        let rows = FrontmatterTags.parsedRows(in: ns, block: block)
        var seen: Set<String> = []
        var result: [String] = []
        for row in rows {
            for label in row.labels {
                let value = ns.substring(with: label)
                if !value.trimmingCharacters(in: .whitespaces).isEmpty, seen.insert(canonicalTagKey(value)).inserted {
                    result.append(value)
                }
            }
        }
        return result
    }

    /// An edit to the Markdown source and the UTF-16 caret after applying it.
    public struct TagEdit {
        public let range: NSRange
        public let replacement: String
        public let caret: Int
    }

    /// Opens a trailing insertion point without adding an empty value to the tag list.
    public static func beginTag(in source: String) throws -> TagEdit {
        try FrontmatterTags.beginTag(in: source)
    }

    /// Appends the first input from a transient bubble as a single source edit.
    public static func insertingTag(_ value: String, in source: String) throws -> TagEdit {
        let opening = try beginTag(in: source)
        let staged = (source as NSString).replacingCharacters(in: opening.range, with: opening.replacement)
        let caret = NSRange(location: opening.caret, length: 0)
        let typed = try FrontmatterTags.editTag(in: staged, label: caret, range: caret, text: value)
        if opening.replacement.isEmpty { return typed }
        let relative = NSRange(location: typed.range.location - opening.range.location, length: typed.range.length)
        let replacement = (opening.replacement as NSString).replacingCharacters(in: relative, with: typed.replacement)
        return TagEdit(range: opening.range, replacement: replacement, caret: typed.caret)
    }

    /// Edits the scalar under a rendered bubble, quoting it when its contents require it.
    public static func editTag(in source: String, labels: [NSRange], selection: NSRange,
                               replacing range: NSRange, with text: String) throws -> TagEdit? {
        guard let label = labels.first(where: {
            range.location >= $0.location && NSMaxRange(range) <= NSMaxRange($0)
        }) else {
            // Backspacing or forward-deleting at the edge must keep the invisible separator.
            if text.isEmpty, selection.length == 0, range.length > 0, labels.contains(where: {
                ($0.location == selection.location && NSMaxRange(range) == selection.location) ||
                (NSMaxRange($0) == selection.location && range.location == selection.location)
            }) { return TagEdit(range: selection, replacement: "", caret: selection.location) }
            return nil
        }
        if text == "\n" || text == "\t" { return try beginTag(in: source) }
        return try FrontmatterTags.editTag(in: source, label: label, range: range, text: text)
    }

    /// Removes the tapped occurrence while preserving the spelling and order of its siblings.
    public static func deletingTag(at label: NSRange, in source: String) throws -> TagEdit {
        try FrontmatterTags.deletingTag(at: label, in: source)
    }

    /// Rewrites root `tags` in YAML or TOML frontmatter, creating minimal YAML
    /// frontmatter when absent and removing otherwise-empty frontmatter when
    /// the last tag is removed.
    public static func settingTags(_ rawTags: [String], in source: String) throws -> String {
        var seen: Set<String> = []
        var normalized: [String] = []
        for raw in rawTags {
            guard let clean = normalizeTag(raw) else { continue }
            if seen.insert(canonicalTagKey(clean)).inserted {
                normalized.append(clean)
            }
        }
        return try FrontmatterTags.settingTags(normalized, in: source)
    }
}

/// Recognizes a flat string list on the root `tags` field. A field must parse
/// completely before its punctuation can be hidden. Unsupported metadata stays literal.
enum FrontmatterTags {
    fileprivate struct Row {
        let syntax: NSRange
        let labels: [NSRange]
        let commas: [Int]
    }

    private enum TagFieldLocation {
        case absent(tomlInsertOffset: Int?, rootIndent: String)
        case inline(lineRange: NSRange, valueRange: NSRange)
        case blockList(linesRange: NSRange, keyLine: String, itemIndent: String)
        case unsupported
    }

    private static let tagKey = try! NSRegularExpression(pattern: #"^[ \t]*(?:tags|'tags'|"tags")[ \t]*([:=])"#)
    private static let scalar = try! NSRegularExpression(
        pattern: #""([^"\\]*)"|'([^']*)'|([\p{L}\p{M}\p{N}\p{S}\p{Cf}_./+-]+(?:[ \t]+[\p{L}\p{M}\p{N}\p{S}\p{Cf}_./+-]+)*)"#
    )
    private static let safeUnquotedYAML = try! NSRegularExpression(
        pattern: #"^[\p{L}\p{M}\p{N}\p{S}\p{Cf}_/][\p{L}\p{M}\p{N}\p{S}\p{Cf}_./+-]*(?:[ ]+[\p{L}\p{M}\p{N}\p{S}\p{Cf}_./+-]+)*$"#
    )
    private static let yamlReservedWords: Set<String> = [
        "true", "false", "null", "yes", "no", "on", "off", "~"
    ]

    fileprivate static func parsedRows(in source: NSString, block: NSRange) -> [Row] {
        rows(in: source, block: block)
    }

    fileprivate static func formatScalar(_ tag: String, toml: Bool) -> String? {
        guard !tag.isEmpty, tag.unicodeScalars.allSatisfy({ !CharacterSet.newlines.contains($0) }) else {
            return nil
        }
        if !toml {
            let ns = tag as NSString
            let full = NSRange(location: 0, length: ns.length)
            if safeUnquotedYAML.firstMatch(in: tag, range: full)?.range == full,
               let first = tag.first, !first.isNumber, !"|>`".contains(first),
               !yamlReservedWords.contains(tag.lowercased()) {
                return tag
            }
        }
        if !tag.contains("\"") && !tag.contains("\\") {
            return "\"\(tag)\""
        }
        if !tag.contains("'") {
            return "'\(tag)'"
        }
        return nil
    }

    typealias TagEdit = MarkdownFrontmatter.TagEdit

    static func beginTag(in source: String) throws -> TagEdit {
        let ns = source as NSString
        let zero = NSRange(location: 0, length: 0)
        guard let block = MarkdownFrontmatter.range(in: source) else {
            return TagEdit(range: zero, replacement: "---\ntags: []\n---\n\n", caret: "---\ntags: [".utf16.count)
        }
        let fences = MarkdownFrontmatter.delimiterRanges(in: ns, block: block)
        guard let first = fences.first, let last = fences.last else {
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
        }
        let toml = ns.substring(with: first).trimmingCharacters(in: .whitespaces) == "+++"
        let rows = rows(in: ns, block: block)
        if let draft = rows.last?.labels.last, draft.length == 0 {
            return TagEdit(range: draft, replacement: "", caret: draft.location)
        }
        let eol = ns.substring(with: NSRange(location: NSMaxRange(first),
                                             length: NSMaxRange(ns.lineRange(for: first)) - NSMaxRange(first)))
        func insert(_ prefix: String, _ suffix: String, at location: Int) -> TagEdit {
            TagEdit(range: NSRange(location: location, length: 0), replacement: prefix + suffix,
                    caret: location + prefix.utf16.count)
        }
        switch inspectField(in: ns, block: block, firstFence: first, lastFence: last, toml: toml) {
        case .unsupported:
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
        case .absent(let offset, let indent):
            return insert(indent + (toml ? "tags = [" : "tags: ["), "]" + eol, at: offset ?? last.location)
        case .inline(_, let value):
            guard !rows.isEmpty else { throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError() }
            if ns.character(at: value.location) == 91 {
                return insert(", ", "", at: NSMaxRange(value) - 1)
            }
            let prefix = "[" + ns.substring(with: value) + ", "
            return TagEdit(range: value, replacement: prefix + "]", caret: value.location + prefix.utf16.count)
        case .blockList(let lines, let key, let indent):
            if rows.isEmpty {
                // A bare tags key can take an empty flow list before its comment.
                guard lines.length == ns.lineRange(for: NSRange(location: lines.location, length: 0)).length,
                      let match = tagKey.firstMatch(in: key, range: NSRange(location: 0, length: key.utf16.count)) else {
                    throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
                }
                return insert(" [", "]", at: lines.location + NSMaxRange(match.range))
            }
            return insert(indent + " ", " " + eol, at: NSMaxRange(lines))
        }
    }

    static func editTag(in source: String, label: NSRange, range: NSRange, text: String) throws -> TagEdit {
        let ns = source as NSString
        guard NSMaxRange(label) <= ns.length, range.location >= label.location,
              NSMaxRange(range) <= NSMaxRange(label), !text.contains(where: { $0.isNewline || $0 == "\t" }) else {
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
        }
        let relative = NSRange(location: range.location - label.location, length: range.length)
        let value = (ns.substring(with: label) as NSString).replacingCharacters(in: relative, with: text)
        let toml = source.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("+++")
        let predecessor = label.location > 0 ? ns.character(at: label.location - 1) : 0
        let quoted = (predecessor == 34 || predecessor == 39) && NSMaxRange(label) < ns.length
            && ns.character(at: NSMaxRange(label)) == predecessor
        let scalar: String
        if quoted, predecessor == 39, !value.contains("'") { scalar = "'" + value + "'" }
        else if quoted, predecessor == 34, !value.contains("\""), !value.contains("\\") { scalar = "\"" + value + "\"" }
        else if value.isEmpty { scalar = "\"\"" }
        else if let formatted = formatScalar(value, toml: toml) { scalar = formatted }
        else { throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError() }

        var edit = quoted ? NSRange(location: label.location - 1, length: label.length + 2) : label
        var prefix = ""
        if label.length == 0, !quoted, label.location < ns.length, ns.character(at: label.location) == 32 {
            // Replace the two reserved spaces with the YAML list marker.
            edit = NSRange(location: label.location - 1, length: 2)
            prefix = "- "
        }
        let caret = edit.location + prefix.utf16.count + (scalar.utf16.count > value.utf16.count ? 1 : 0)
            + relative.location + text.utf16.count
        // Let plain text input (and the native keyboard transaction) use its original range.
        let replacement = prefix + scalar
        let local = NSRange(location: range.location - edit.location, length: range.length)
        let direct = (ns.substring(with: edit) as NSString).replacingCharacters(in: local, with: text)
        if direct.utf16.elementsEqual(replacement.utf16) {
            return TagEdit(range: range, replacement: text, caret: caret)
        }
        return TagEdit(range: edit, replacement: replacement, caret: caret)
    }

    static func deletingTag(at label: NSRange, in source: String) throws -> TagEdit {
        let ns = source as NSString
        guard label.length > 0, let block = MarkdownFrontmatter.range(in: source) else {
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
        }
        let rows = parsedRows(in: ns, block: block)
        guard let row = rows.first(where: { $0.labels.contains(label) }),
              let index = row.labels.firstIndex(of: label) else {
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
        }
        let line = ns.lineRange(for: row.syntax)
        let tail = NSMaxRange(row.syntax)
        let comment = ns.range(of: "#", options: .literal,
                               range: NSRange(location: tail, length: NSMaxRange(line) - tail))
        let itemRemoval = comment.location == NSNotFound ? line :
            NSRange(location: row.syntax.location, length: comment.location - row.syntax.location)
        if rows.flatMap(\.labels).filter({ $0.length > 0 }).count == 1 {
            let fences = MarkdownFrontmatter.delimiterRanges(in: ns, block: block)
            guard let first = fences.first, let last = fences.last else {
                throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
            }
            let toml = ns.substring(with: first).trimmingCharacters(in: .whitespaces) == "+++"
            switch inspectField(in: ns, block: block, firstFence: first, lastFence: last, toml: toml) {
            case .inline(let field, let value):
                if comment.location != NSNotFound {
                    return TagEdit(range: value, replacement: "[]", caret: value.location + 1)
                }
                return removingFieldEdit(field, in: source)
            case .blockList(let field, let key, _):
                // Keep comments on the key, between items, or on the deleted item.
                let prefix = NSRange(location: field.location, length: line.location - field.location)
                if comment.location != NSNotFound || ns.range(of: "#", options: .literal, range: prefix).location != NSNotFound,
                   let match = tagKey.firstMatch(in: key, range: NSRange(location: 0, length: key.utf16.count)) {
                    let replacement = NSMutableString(string: ns.substring(with: field))
                    replacement.deleteCharacters(in: NSRange(location: itemRemoval.location - field.location,
                                                              length: itemRemoval.length))
                    replacement.insert(" []", at: NSMaxRange(match.range))
                    return TagEdit(range: field, replacement: replacement as String,
                                   caret: field.location + NSMaxRange(match.range) + 2)
                }
                return removingFieldEdit(field, in: source)
            default: throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
            }
        }
        var removal = itemRemoval
        if row.labels.count > 1 {
            func scalarRange(_ label: NSRange) -> NSRange {
                let start = label.location
                if start > 0, NSMaxRange(label) < ns.length {
                    let quote = ns.character(at: start - 1)
                    if (quote == 34 || quote == 39), ns.character(at: NSMaxRange(label)) == quote {
                        return NSRange(location: start - 1, length: label.length + 2)
                    }
                }
                return label
            }
            let token = scalarRange(label)
            let start: Int, end: Int
            if index + 1 < row.labels.count {
                start = token.location
                end = scalarRange(row.labels[index + 1]).location
            } else {
                start = NSMaxRange(scalarRange(row.labels[index - 1]))
                end = NSMaxRange(token)
            }
            removal = NSRange(location: start, length: end - start)
        }
        return TagEdit(range: removal, replacement: "", caret: removal.location)
    }

    fileprivate static func settingTags(_ tags: [String], in source: String) throws -> String {
        guard let block = MarkdownFrontmatter.range(in: source) else {
            guard !tags.isEmpty else { return source }
            let formatted = try tags.map { tag in
                guard let scalar = formatScalar(tag, toml: false) else {
                    throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
                }
                return scalar
            }.joined(separator: ", ")
            return "---\ntags: [\(formatted)]\n---\n\n" + source
        }

        let ns = source as NSString
        let fences = MarkdownFrontmatter.delimiterRanges(in: ns, block: block)
        guard let firstFence = fences.first, let lastFence = fences.last else { return source }
        let toml = ns.substring(with: firstFence).trimmingCharacters(in: .whitespaces) == "+++"
        let firstLineRange = ns.lineRange(for: firstFence)
        let newline = ns.substring(with: NSRange(location: NSMaxRange(firstFence),
                                                 length: NSMaxRange(firstLineRange) - NSMaxRange(firstFence)))
        let eol = newline.isEmpty ? "\n" : newline

        switch inspectField(in: ns, block: block, firstFence: firstFence, lastFence: lastFence, toml: toml) {
        case .unsupported:
            throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()

        case .absent(let tomlInsertOffset, let rootIndent):
            guard !tags.isEmpty else { return source }
            let scalars = try tags.map { tag -> String in
                guard let scalar = formatScalar(tag, toml: toml) else {
                    throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
                }
                return scalar
            }.joined(separator: ", ")
            let line = toml
                ? "\(rootIndent)tags = [\(scalars)]\(eol)"
                : "\(rootIndent)tags: [\(scalars)]\(eol)"
            let insertAt = (toml ? tomlInsertOffset : nil) ?? lastFence.location
            let mutable = NSMutableString(string: source)
            mutable.insert(line, at: insertAt)
            return mutable as String

        case .inline(let lineRange, let valueRange):
            if tags.isEmpty {
                return ns.replacingCharacters(in: removingFieldEdit(lineRange, in: source).range, with: "")
            }
            let scalars = try tags.map { tag -> String in
                guard let scalar = formatScalar(tag, toml: toml) else {
                    throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
                }
                return scalar
            }.joined(separator: ", ")
            let mutable = NSMutableString(string: source)
            mutable.replaceCharacters(in: valueRange, with: "[\(scalars)]")
            return mutable as String

        case .blockList(let linesRange, let keyLine, let itemIndent):
            if tags.isEmpty {
                return ns.replacingCharacters(in: removingFieldEdit(linesRange, in: source).range, with: "")
            }
            let items = try tags.map { tag -> String in
                guard let scalar = formatScalar(tag, toml: false) else {
                    throw MarkdownFrontmatter.UnsupportedTagsFrontmatterError()
                }
                return "\(itemIndent)- \(scalar)"
            }
            let replacement = ([keyLine] + items).joined(separator: eol) + eol
            let mutable = NSMutableString(string: source)
            mutable.replaceCharacters(in: linesRange, with: replacement)
            return mutable as String
        }
    }

    private static func removingFieldEdit(_ fieldRange: NSRange, in source: String) -> TagEdit {
        let field = TagEdit(range: fieldRange, replacement: "", caret: fieldRange.location)
        let mutable = NSMutableString(string: source)
        mutable.replaceCharacters(in: fieldRange, with: "")
        let updated = mutable as String
        guard let updatedBlock = MarkdownFrontmatter.range(in: updated) else { return field }
        let updatedNS = updated as NSString
        let fences = MarkdownFrontmatter.delimiterRanges(in: updatedNS, block: updatedBlock)
        guard let first = fences.first, let last = fences.last else { return field }
        let innerStart = NSMaxRange(updatedNS.lineRange(for: first))
        let inner = NSRange(location: innerStart, length: max(0, last.location - innerStart))
        if updatedNS.substring(with: inner).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let prefix = MarkdownFrontmatter.prefixRange(in: updated) {
            let tail = updatedNS.substring(from: NSMaxRange(prefix))
            let blankLine = tail.hasPrefix("\r\n") ? 2 : (tail.hasPrefix("\n") ? 1 : 0)
            return TagEdit(range: NSRange(location: 0, length: NSMaxRange(prefix) + fieldRange.length + blankLine),
                           replacement: "", caret: 0)
        }
        return field
    }

    private static func inspectField(in source: NSString, block: NSRange,
                                     firstFence: NSRange, lastFence: NSRange, toml: Bool) -> TagFieldLocation {
        let fenceIndent = String(source.substring(with: firstFence).prefix { $0 == " " || $0 == "\t" })
        var offset = NSMaxRange(source.lineRange(for: firstFence))
        var rootIndent: Int?
        var rootIndentText: String?
        var firstTOMLTableOffset: Int?

        while offset < lastFence.location {
            var end = 0, next = 0
            source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
            let start = offset
            let fullLineRange = NSRange(location: start, length: next - start)
            offset = next
            let line = source.substring(with: NSRange(location: start, length: end - start))
            let content = line.drop { $0 == " " || $0 == "\t" }
            guard !content.isEmpty, content.first != "#" else { continue }
            let indent = line.utf16.count - content.utf16.count
            if rootIndent == nil {
                rootIndent = indent
                rootIndentText = String(line.prefix { $0 == " " || $0 == "\t" })
            }
            let root = rootIndent!

            if toml, content.first == "[" {
                if firstTOMLTableOffset == nil { firstTOMLTableOffset = start }
                return .absent(tomlInsertOffset: firstTOMLTableOffset, rootIndent: rootIndentText ?? fenceIndent)
            }

            if toml || indent == root {
                let ns = line as NSString
                if let key = tagKey.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                   ns.substring(with: key.range(at: 1)) == (toml ? "=" : ":") {
                    let value = NSMaxRange(key.range)
                    if !toml, value < ns.length, ![32, 9].contains(ns.character(at: value)) {
                        // e.g. `tags:foo` is not a YAML mapping separator.
                    } else {
                        let tail = ns.substring(from: value).drop { $0 == " " || $0 == "\t" }
                        if !toml, tail.isEmpty || tail.first == "#" {
                            return inspectBlockList(in: source, keyLine: line, keyLineRange: fullLineRange,
                                                    afterOffset: offset, lastFence: lastFence,
                                                    root: root, rootIndentText: rootIndentText ?? fenceIndent)
                        }
                        if let emptyRange = emptyFlowArrayRange(in: line, start: start, valueStart: value, toml: toml) {
                            return .inline(lineRange: fullLineRange, valueRange: emptyRange)
                        }
                        guard let row = parse(line, start: start, valueStart: value, toml: toml) else {
                            return .unsupported
                        }
                        if !toml, hasIndentedContinuation(in: source, from: offset, lastFence: lastFence, root: root) {
                            return .unsupported
                        }
                        return .inline(lineRange: fullLineRange, valueRange: row.syntax)
                    }
                }
            }

            if toml || indent == root {
                guard let separator = content.firstIndex(of: toml ? "=" : ":") else {
                    if !toml, content.hasPrefix("- ") { continue }
                    return .unsupported
                }
                if mayContinue(content[content.index(after: separator)...], toml: toml) {
                    // Skip YAML block scalars (`|` / `>`) safely if needed, or bail on ambiguous flow multiline.
                    let afterSep = content[content.index(after: separator)...]
                    if !toml, isYAMLBlockScalarHeader(afterSep) {
                        offset = skipIndentedBlock(in: source, from: offset, lastFence: lastFence, ownerIndent: root)
                        continue
                    }
                    return .unsupported
                }
            }
        }
        return .absent(tomlInsertOffset: firstTOMLTableOffset, rootIndent: rootIndentText ?? fenceIndent)
    }

    private static func isYAMLBlockScalarHeader(_ raw: Substring) -> Bool {
        let text = raw.drop { $0 == " " || $0 == "\t" }
        guard text.first == "|" || text.first == ">" else { return false }
        let rest = text.dropFirst().drop { "+-123456789".contains($0) }
        if rest.isEmpty { return true }
        guard rest.first == " " || rest.first == "\t" else { return false }
        let comment = rest.drop { $0 == " " || $0 == "\t" }
        return comment.isEmpty || comment.first == "#"
    }

    private static func skipIndentedBlock(in source: NSString, from startOffset: Int, lastFence: NSRange, ownerIndent: Int) -> Int {
        var offset = startOffset
        while offset < lastFence.location {
            var end = 0, next = 0
            source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
            let line = source.substring(with: NSRange(location: offset, length: end - offset))
            let content = line.drop { $0 == " " || $0 == "\t" }
            if content.isEmpty {
                offset = next
                continue
            }
            let indent = line.utf16.count - content.utf16.count
            if indent <= ownerIndent { break }
            offset = next
        }
        return offset
    }

    private static func hasIndentedContinuation(in source: NSString, from startOffset: Int, lastFence: NSRange, root: Int) -> Bool {
        var offset = startOffset
        while offset < lastFence.location {
            var end = 0, next = 0
            source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
            let line = source.substring(with: NSRange(location: offset, length: end - offset))
            let content = line.drop { $0 == " " || $0 == "\t" }
            offset = next
            guard !content.isEmpty, content.first != "#" else { continue }
            let indent = line.utf16.count - content.utf16.count
            return indent > root || content.hasPrefix("- ")
        }
        return false
    }

    private static func inspectBlockList(in source: NSString, keyLine: String, keyLineRange: NSRange,
                                         afterOffset: Int, lastFence: NSRange,
                                         root: Int, rootIndentText: String) -> TagFieldLocation {
        var offset = afterOffset
        var itemIndent: Int?
        var itemIndentText: String?
        var blockEnd = NSMaxRange(keyLineRange)

        while offset < lastFence.location {
            var end = 0, next = 0
            source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
            let start = offset
            offset = next
            let line = source.substring(with: NSRange(location: start, length: end - start))
            let content = line.drop { $0 == " " || $0 == "\t" }
            guard !content.isEmpty else { continue }
            if content.first == "#" { continue }
            let indent = line.utf16.count - content.utf16.count
            if indent >= root, content.hasPrefix("- "), itemIndent == nil || indent == itemIndent {
                itemIndent = indent
                if itemIndentText == nil {
                    itemIndentText = String(line.prefix { $0 == " " || $0 == "\t" })
                }
                guard parse(line, start: start, valueStart: indent + 1, toml: false, bullet: indent) != nil else {
                    return .unsupported
                }
                blockEnd = next
                continue
            }
            if indent > root || content.hasPrefix("- ") {
                return .unsupported
            }
            break
        }

        let range = NSRange(location: keyLineRange.location, length: blockEnd - keyLineRange.location)
        return .blockList(linesRange: range, keyLine: keyLine, itemIndent: itemIndentText ?? (rootIndentText + "  "))
    }

    private static func emptyFlowArrayRange(in line: String, start: Int, valueStart: Int, toml: Bool) -> NSRange? {
        let ns = line as NSString
        var i = valueStart
        func peek() -> unichar? { i < ns.length ? ns.character(at: i) : nil }
        func skipSpaces() { while peek() == 32 || peek() == 9 { i += 1 } }
        skipSpaces()
        let syntaxStart = i
        guard peek() == 91 else { return nil } // [
        i += 1
        skipSpaces()
        guard peek() == 93 else { return nil } // ]
        i += 1
        let syntaxEnd = i
        skipSpaces()
        guard i == ns.length || (peek() == 35 && (toml || i > syntaxEnd)) else { return nil }
        return NSRange(location: start + syntaxStart, length: syntaxEnd - syntaxStart)
    }

    static func apply(to output: NSMutableAttributedString, source: NSString, block: NSRange,
                      editing: NSRange?, fontSize: CGFloat) -> [NSRange] {
        guard source.range(of: "tags", options: .literal, range: block).location != NSNotFound else { return [] }
        let padding = FrontmatterTagLayout.horizontalPadding(for: fontSize)
        var labels: [NSRange] = []
        for row in rows(in: source, block: block) {
            if let editing, NSIntersectionRange(row.syntax, editing).length > 0 { continue }
            output.addAttribute(.foregroundColor, value: PlatformColor.clear, range: row.syntax)
            for label in row.labels {
                output.addAttribute(.foregroundColor, value: PlatformColor.label, range: label)
            }
            if let first = row.labels.first {
                reserve(padding, at: [first.location - 1], in: output)
            }
            reserve(2 * padding, at: row.commas, in: output)
            if let last = row.labels.last {
                let end = NSMaxRange(last)
                if end < source.length, let next = Unicode.Scalar(source.character(at: end)), !CharacterSet.newlines.contains(next) {
                    reserve(padding, at: [end], in: output)
                }
            }
            labels.append(contentsOf: row.labels)
        }
        return labels
    }

    /// Widen the separator glyph itself. TextKit divides kerning across caret
    /// boundaries, which would put some of this space inside the label's bounds.
    /// All offsets in a batch represent the same separator in the same row.
    private static func reserve(_ width: CGFloat, at offsets: [Int], in text: NSMutableAttributedString) {
        guard let first = offsets.first,
              let font = text.attribute(.font, at: first, effectiveRange: nil) as? PlatformFont else { return }
        var character = (text.string as NSString).character(at: first)
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1) else { return }
        let advance = CTFontGetAdvancesForGlyphs(font as CTFont, .horizontal, &glyph, nil, 1)
        guard advance > 0 else { return }
        var matrix = CTFontGetMatrix(font as CTFont).scaledBy(x: 1 + width / advance, y: 1)
        let wide = CTFontCreateCopyWithAttributes(font as CTFont, 0, &matrix, nil) as PlatformFont
        for offset in offsets {
            text.addAttribute(.font, value: wide, range: NSRange(location: offset, length: 1))
        }
    }

    private static func rows(in source: NSString, block: NSRange) -> [Row] {
        let fences = MarkdownFrontmatter.delimiterRanges(in: source, block: block)
        guard let first = fences.first, let last = fences.last else { return [] }
        let toml = source.substring(with: first).trimmingCharacters(in: .whitespaces) == "+++"
        var offset = NSMaxRange(source.lineRange(for: first))
        var rootIndent: Int?
        var itemIndent: Int?
        var foundKey = false
        var blockList = false
        var result: [Row] = []
        while offset < last.location {
            var end = 0, next = 0
            source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
            let start = offset
            offset = next
            let line = source.substring(with: NSRange(location: start, length: end - start))
            let content = line.drop { $0 == " " || $0 == "\t" }
            guard !content.isEmpty, content.first != "#" else { continue }
            let indent = line.utf16.count - content.utf16.count
            let root = rootIndent ?? indent
            rootIndent = root
            if foundKey {
                if blockList, indent >= root, content.hasPrefix("- "), itemIndent == nil || indent == itemIndent {
                    itemIndent = indent
                    guard let row = parse(line, start: start, valueStart: indent + 1, toml: false, bullet: indent) else { return [] }
                    result.append(row)
                    continue
                }
                // An indented continuation can change the meaning of the last scalar.
                if !toml, indent > root || content.hasPrefix("- ") { return [] }
                break
            }
            // TOML fields after a table header belong to that table.
            if toml, content.first == "[" { return [] }
            if toml || indent == root {
                let ns = line as NSString
                if let key = tagKey.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                   ns.substring(with: key.range(at: 1)) == (toml ? "=" : ":") {
                    let value = NSMaxRange(key.range)
                    if !toml, value < ns.length, ![32, 9].contains(ns.character(at: value)) { continue }
                    let tail = ns.substring(from: value).drop { $0 == " " || $0 == "\t" }
                    foundKey = true
                    if !toml, tail.isEmpty || tail.first == "#" { blockList = true; continue }
                    guard let row = parse(line, start: start, valueStart: value, toml: toml) else { return [] }
                    result.append(row)
                    if toml { break }
                    continue
                }
            }
            // Ambiguous multiline flow values and quoted strings can contain
            // complete-looking assignments. Leave them to a full YAML/TOML parser.
            if toml || indent == root {
                guard let separator = content.firstIndex(of: toml ? "=" : ":") else {
                    // An unindented YAML sequence can belong to a preceding key.
                    if !toml, content.hasPrefix("- ") { continue }
                    return []
                }
                let tail = content[content.index(after: separator)...]
                if !toml, isYAMLBlockScalarHeader(tail) {
                    offset = skipIndentedBlock(in: source, from: offset, lastFence: last, ownerIndent: root)
                } else if mayContinue(tail, toml: toml) { return [] }
            }
        }
        if blockList, let field = inspectBlockDraft(in: source, rows: result, block: block) {
            result.append(field)
        }
        return result
    }

    // A whitespace-only line after the last item gives a block-list draft a
    // caret without inserting a YAML null. Its final space stands in for text.
    private static func inspectBlockDraft(in source: NSString, rows: [Row], block: NSRange) -> Row? {
        guard let last = rows.last else { return nil }
        let line = source.lineRange(for: last.syntax)
        let indent = last.syntax.location - line.location
        let next = NSMaxRange(line)
        let prefix = source.substring(with: NSRange(location: line.location, length: indent)) + "  "
        guard next + prefix.utf16.count < NSMaxRange(block) else { return nil }
        let nextLine = source.lineRange(for: NSRange(location: next, length: 0))
        guard source.substring(with: nextLine).trimmingCharacters(in: .newlines) == prefix else { return nil }
        let anchor = next + prefix.utf16.count - 1
        return Row(syntax: NSRange(location: next, length: prefix.utf16.count),
                   labels: [NSRange(location: anchor, length: 0)], commas: [])
    }

    private static func mayContinue(_ raw: Substring, toml: Bool) -> Bool {
        var value = raw.drop { $0 == " " || $0 == "\t" }
        guard let first = value.first, "[{\"'".contains(first) else { return false }
        var quote: Character?
        var escaped = false
        var closing: [Character] = []
        while let char = value.popFirst() {
            if let openQuote = quote {
                if escaped { escaped = false }
                else if char == "\\", openQuote == "\"" { escaped = true }
                else if char == openQuote {
                    if !toml, char == "'", value.first == "'" { value.removeFirst() } // YAML doubled single quote
                    else { quote = nil }
                }
            } else {
                switch char {
                case "'", "\"":
                    if toml, value.starts(with: [char, char]) { return true }
                    quote = char
                case "[": closing.append("]")
                case "{": closing.append("}")
                case "]", "}": if closing.popLast() != char { return true }
                case "#": return true // A collection continues past this comment.
                default: break
                }
            }
            if quote == nil, closing.isEmpty {
                let rest = value.drop { $0 == " " || $0 == "\t" }
                return !rest.isEmpty && rest.first != "#"
            }
        }
        return true
    }

    private static func parse(_ line: String, start: Int, valueStart: Int, toml: Bool, bullet: Int? = nil) -> Row? {
        let ns = line as NSString
        var i = valueStart
        func peek() -> unichar? { i < ns.length ? ns.character(at: i) : nil }
        func skipSpaces() { while peek() == 32 || peek() == 9 { i += 1 } }
        func take(_ char: unichar) -> Bool {
            guard peek() == char else { return false }
            i += 1
            return true
        }

        skipSpaces()
        let syntaxStart = bullet ?? i
        let array = bullet == nil && take(91) // [
        var labels: [NSRange] = []
        var commas: [Int] = []
        repeat {
            skipSpaces()
            if array, take(93) {
                labels.append(NSRange(location: start + i - 1, length: 0))
                break
            }
            guard let match = scalar.firstMatch(in: line, options: .anchored,
                                                range: NSRange(location: i, length: ns.length - i)) else { return nil }
            guard let label = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { return nil }
            if match.range(at: 3).location != NSNotFound {
                guard !toml, let first = ns.substring(with: label).first, !"|>`".contains(first) else { return nil }
            }

            labels.append(NSRange(location: start + label.location, length: label.length))
            i = NSMaxRange(match.range)
            guard array else { break }
            skipSpaces()
            if take(93) { break } // ]
            guard take(44) else { return nil } // ,
            commas.append(start + i - 1)
            skipSpaces()

        } while true

        let syntaxEnd = i
        skipSpaces()
        guard i == ns.length || (peek() == 35 && (toml || i > syntaxEnd)) else { return nil }
        return Row(syntax: NSRange(location: start + syntaxStart, length: syntaxEnd - syntaxStart), labels: labels, commas: commas)
    }
}
