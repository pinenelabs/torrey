//
//  MarkdownLinkEditing.swift
//  TorreyEditor
//
//  Links as written in Markdown source, found from tokens, and the source text
//  that rewrites, removes or creates one. Plain functions, no window needed.
//

import Torrey
import Foundation

/// A link as written in Markdown source. Ranges are UTF-16 offsets in that source.
public struct MarkdownLinkSpan: Equatable, Sendable {
    public enum Form: Equatable, Sendable {
        /// `[text](destination)`, with an optional title.
        case standard
        /// `[[target]]`, `[[target|alias]]`, or `[[target\|alias]]` (the table form).
        case wiki
        /// `<https://…>`, a bare `https://…` or `www.…` URL, or an email address.
        case autolink
    }

    public let form: Form
    /// The whole link.
    public let range: NSRange
    /// The target as written: a standard link's destination without `<…>` or title,
    /// a wikilink's target with any `#fragment` (no escaping backslash), an autolink's URL.
    public let target: String
    /// The display text as written: a standard link's text, a wikilink's alias
    /// (nil when it has none), nil for an autolink.
    public let text: String?
    /// The source the editor displays as the link's text: a standard link's text, a
    /// wikilink's alias or shown target, an autolink's URL.
    public let displayRange: NSRange
    /// Whether the link is in a GFM table row, where a `|` must be written `\|`.
    public let isInTable: Bool
    /// What `MarkdownRenderer.linkResolver` receives for this link.
    public let linkTarget: MarkdownLinkTarget

    /// A standard link's destination and title as written, between `(` and `)`.
    let destinationSource: String?
    /// A standard link's title as written, including its leading whitespace.
    let titleSource: String?
    /// A wikilink written with `\|` between target and alias.
    let escapesSeparator: Bool
}

/// Finding links in source, and the Markdown that edits one.
public enum MarkdownLinkEditing {

    /// The link whose source holds all of `range` (its edges included), innermost first.
    /// `tokens` are `HighlightTokenizer` tokens of `source`, or of a part of it
    /// shifted to `source`'s coordinates (they need include only the part's links and table rows).
    ///
    /// A standard link's span is the one CommonMark parses (so a destination with balanced
    /// parentheses, or a title holding `)`, is whole); reference-style links are not found.
    public static func link(containing range: NSRange, in source: String, tokens: [Token]) -> MarkdownLinkSpan? {
        let ns = source as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length else { return nil }
        let parsed = parsedLinks(around: range.location, in: ns)
        var best: MarkdownLinkSpan?
        for token in tokens where [.link, .wikiLink, .autoLink].contains(token.kind) && token.range.location <= range.location {
            guard let span = span(of: token, in: ns, tokens: tokens, parsed: parsed),
                  range.location >= span.range.location, NSMaxRange(range) <= NSMaxRange(span.range) else { continue }
            if best.map({ span.range.length < $0.range.length }) ?? true { best = span }
        }
        return best
    }

    /// The link a `.link`, `.wikiLink` or `.autoLink` token writes, or nil.
    public static func span(of token: Token, in source: NSString, tokens: [Token]) -> MarkdownLinkSpan? {
        guard token.range.location >= 0, NSMaxRange(token.range) <= source.length else { return nil }
        let parsed = token.kind == .link ? parsedLinks(around: token.range.location, in: source) : []
        return span(of: token, in: source, tokens: tokens, parsed: parsed)
    }

    /// The source paragraph around `location` (between blank lines).
    static func paragraphRange(around location: Int, in ns: NSString) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        func isBlank(_ line: NSRange) -> Bool {
            ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var start = ns.lineRange(for: NSRange(location: min(location, ns.length - 1), length: 0))
        var end = start
        while start.location > 0 {
            let previous = ns.lineRange(for: NSRange(location: start.location - 1, length: 0))
            if isBlank(previous) { break }
            start = previous
        }
        while NSMaxRange(end) < ns.length {
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            if isBlank(next) { break }
            end = next
        }
        return NSUnionRange(start, end)
    }

    /// CommonMark's links in the paragraph around `location`, in `source`'s coordinates.
    private static func parsedLinks(around location: Int, in source: NSString) -> [MarkdownLinkSyntax] {
        let paragraph = paragraphRange(around: location, in: source)
        guard paragraph.length > 0 else { return [] }
        return MarkdownImageParser.links(in: source.substring(with: paragraph)).map { $0.shifted(by: paragraph.location) }
    }

    private static func span(of token: Token, in source: NSString, tokens: [Token], parsed: [MarkdownLinkSyntax]) -> MarkdownLinkSpan? {
        guard token.range.location >= 0, NSMaxRange(token.range) <= source.length else { return nil }
        let isInTable = tokens.contains {
            ($0.kind == .tableRow || $0.kind == .tableHeader) && NSIntersectionRange($0.range, token.range).length > 0
        }
        let text = source.substring(with: token.range) as NSString
        let base = token.range.location
        switch token.kind {
        case .wikiLink:
            guard let wiki = MarkdownWikiLink.parse(token: text) else { return nil }
            return MarkdownLinkSpan(form: .wiki, range: token.range, target: wiki.rawTarget, text: wiki.alias,
                                    displayRange: NSRange(location: base + wiki.keptRange.location, length: wiki.keptRange.length),
                                    isInTable: isInTable, linkTarget: wiki.linkTarget,
                                    destinationSource: nil, titleSource: nil, escapesSeparator: escapesSeparator(text))
        case .link:
            // The span CommonMark reads, which can run past the tokenizer's first `)`.
            guard let link = parsed.first(where: { $0.range.location == token.range.location && $0.kind == .inline }),
                  let textRange = link.textRange, let destinationRange = link.destinationRange else { return nil }
            let destinationSource = source.substring(with: destinationRange)
            // The title as written, from CommonMark's span (escaped quotes and all).
            let title = link.titleRange.map { source.substring(with: $0) }
            return MarkdownLinkSpan(form: .standard, range: link.range, target: link.destination,
                                    text: source.substring(with: textRange), displayRange: textRange,
                                    isInTable: isInTable, linkTarget: .standard(destination: link.destination),
                                    destinationSource: destinationSource, titleSource: title, escapesSeparator: false)
        case .autoLink:
            var display = NSRange(location: 0, length: text.length)
            if text.length >= 2, text.character(at: 0) == 0x3C, text.character(at: text.length - 1) == 0x3E {
                display = NSRange(location: 1, length: text.length - 2)
            }
            let url = text.substring(with: display)
            return MarkdownLinkSpan(form: .autolink, range: token.range, target: url, text: nil,
                                    displayRange: NSRange(location: base + display.location, length: display.length),
                                    isInTable: isInTable, linkTarget: .standard(destination: url),
                                    destinationSource: nil, titleSource: nil, escapesSeparator: false)
        default:
            return nil
        }
    }

    /// A wikilink token written with `\|` between target and alias.
    private static func escapesSeparator(_ text: NSString) -> Bool {
        let pipe = text.range(of: "|")
        guard pipe.location != NSNotFound, pipe.location < text.length - 2 else { return false }
        var slashes = 0, index = pipe.location - 1
        while index >= 2, text.character(at: index) == 0x5C { slashes += 1; index -= 1 }
        return !slashes.isMultiple(of: 2)
    }

    /// The Markdown that writes `link` with `target` and display `text`, keeping its form;
    /// nil when the form cannot hold them (or for an autolink, which has no text to edit).
    ///
    /// A wikilink with empty `text` is written `[[target]]`. A standard link with empty
    /// `text` shows its target. An unchanged standard destination keeps its bytes and
    /// title; a new one escapes what would end it. In a table every `|` is written `\|`.
    public static func replacement(for link: MarkdownLinkSpan, target: String, text: String) -> String? {
        switch link.form {
        case .wiki:
            return wikiLink(target: target, alias: text, escapingSeparator: link.isInTable || link.escapesSeparator,
                            inTable: link.isInTable)
        case .standard:
            let trimmedTarget = target.trimmingCharacters(in: .whitespaces)
            let destination: String, expected: String
            if sameUnits(trimmedTarget, link.target), let written = link.destinationSource {
                destination = written
                expected = link.target
            } else {
                guard let encoded = encodedDestination(trimmedTarget) else { return nil }
                destination = encoded + (link.titleSource ?? "")
                expected = encoded
            }
            return standardLink(text: text.isEmpty ? trimmedTarget : text, destination: destination,
                                expectedDestination: expected, inTable: link.isInTable)
        case .autolink:
            return nil
        }
    }

    /// Whether `replacement`, written over `range` of `source`, reads there as a link of
    /// `form` covering exactly that span (a `!` before it, say, would make it an image).
    public static func readsAsLink(_ replacement: String, form: MarkdownLinkSpan.Form, over range: NSRange, in source: String) -> Bool {
        let after = (source as NSString).replacingCharacters(in: range, with: replacement) as NSString
        let span = NSRange(location: range.location, length: (replacement as NSString).length)
        switch form {
        case .wiki:
            return MarkdownWikiLink.parse(in: after, at: span.location).map { $0.range == span } ?? false
        case .standard:
            let paragraph = paragraphRange(around: span.location, in: after)
            return parsedLinks(around: span.location, in: after)
                .contains { $0.kind == .inline && $0.range == span && NSMaxRange(span) <= NSMaxRange(paragraph) }
        case .autolink:
            return false
        }
    }

    /// The Markdown that replaces `link` when it stops being a link: its display text as written.
    public static func removingLink(_ link: MarkdownLinkSpan, in source: String) -> String {
        switch link.form {
        case .standard: return link.text ?? ""
        case .wiki, .autolink: return (source as NSString).substring(with: link.displayRange)
        }
    }

    /// A new standard link showing `text` (Markdown as written) and pointing at `target`; nil when invalid.
    public static func newLink(text: String, target: String, inTable: Bool) -> String? {
        let trimmedTarget = target.trimmingCharacters(in: .whitespaces)
        guard let destination = encodedDestination(trimmedTarget) else { return nil }
        return standardLink(text: text.isEmpty ? trimmedTarget : text, destination: destination,
                            expectedDestination: destination, inTable: inTable)
    }

    /// Code-unit identity: canonically equivalent strings with different bytes differ.
    static func sameUnits(_ a: String, _ b: String) -> Bool { MarkdownEditing.sameText(a, b) }

    // MARK: - Writing

    /// Every written link is parsed again and must read back as the link intended (form,
    /// target and text); otherwise nothing is written.
    private static func wikiLink(target: String, alias: String, escapingSeparator: Bool, inTable: Bool) -> String? {
        let target = target.trimmingCharacters(in: .whitespaces)
        let alias = alias.trimmingCharacters(in: .whitespaces)
        func forbidden(_ text: String) -> Bool {
            text.contains { $0 == "[" || $0 == "]" || $0.isNewline }
        }
        guard !target.isEmpty, !forbidden(target), !target.contains("|"), !forbidden(alias) else { return nil }
        let written: String, writtenAlias: String?
        if alias.isEmpty {
            written = "[[\(target)]]"
            writtenAlias = nil
        } else {
            let shown = inTable ? escapingPipes(alias) : alias
            written = "[[\(target)\(escapingSeparator ? "\\|" : "|")\(shown)]]"
            writtenAlias = shown
        }
        guard let parsed = MarkdownWikiLink.parse(token: written as NSString), sameUnits(parsed.rawTarget, target) else { return nil }
        switch (parsed.alias, writtenAlias) {
        case (nil, nil): return written
        case let (read?, intended?): return sameUnits(read, intended) ? written : nil
        default: return nil
        }
    }

    private static func standardLink(text: String, destination: String, expectedDestination: String, inTable: Bool) -> String? {
        guard !text.isEmpty, !text.contains(where: { $0 == "[" || $0 == "]" || $0.isNewline }) else { return nil }
        guard !destination.isEmpty else { return nil }
        let shownText = inTable ? escapingPipes(text) : text
        let written = inTable ? "[\(shownText)](\(escapingPipes(destination)))" : "[\(text)](\(destination))"
        let whole = NSRange(location: 0, length: (written as NSString).length)
        guard let link = MarkdownImageParser.links(in: written).first(where: { $0.range == whole }), link.kind == .inline,
              let textRange = link.textRange, sameUnits((written as NSString).substring(with: textRange), shownText),
              sameUnits(link.destination, expectedDestination) else { return nil }
        return written
    }

    /// A destination CommonMark reads whole: no line break, and space, `(`, `)`, `<`, `>`
    /// and `\` percent-encoded. Nil when empty or multiline.
    static func encodedDestination(_ target: String) -> String? {
        guard !target.isEmpty, !target.contains(where: \.isNewline) else { return nil }
        var result = ""
        for character in target {
            switch character {
            case " ": result += "%20"
            case "(": result += "%28"
            case ")": result += "%29"
            case "<": result += "%3C"
            case ">": result += "%3E"
            case "\\": result += "%5C"
            default: result.append(character)
            }
        }
        return result
    }

    /// `text` with every unescaped `|` written `\|`, as a GFM table cell needs.
    static func escapingPipes(_ text: String) -> String {
        var result = ""
        var slashes = 0
        for character in text {
            if character == "|", slashes.isMultiple(of: 2) { result += "\\" }
            slashes = character == "\\" ? slashes + 1 : 0
            result.append(character)
        }
        return result
    }
}
