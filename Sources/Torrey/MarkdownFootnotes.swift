import Foundation
import TorreySyntax

/// Source-coordinate footnotes. Definitions stay in source order; numbering follows references.
nonisolated public struct MarkdownFootnotes {
    public struct Marker: Sendable {
        public let range: NSRange
        public let label: String
        public let isDefinition: Bool
    }
    public let markers: [Marker]
    public let numbers: [String: Int]
    public let definitions: [String: NSRange]
    public let firstReferences: [String: NSRange]

    public init(_ source: String, parsed: MarkdownImageParser.ParsedSource? = nil, recognizesFrontmatter: Bool = true) {
        let ns = source as NSString
        guard source.contains("[^") else {
            markers = []; numbers = [:]; definitions = [:]; firstReferences = [:]; return
        }
        let parsed = parsed ?? MarkdownImageParser.ParsedSource(source)
        var exclusions = parsed.literalRanges()
        if recognizesFrontmatter, let frontmatter = MarkdownFrontmatter.range(in: source) { exclusions.append(frontmatter) }
        let literals = RangeSearchIndex(exclusions)
        // Code-only candidates never require image/link discovery or another body parse.
        var semanticExclusions: RangeSearchIndex?

        let pattern = try! NSRegularExpression(pattern: #"\[\^([^\s\[\]\\|*_~]+)\]"#)
        var found: [Marker] = []
        var defs: [String: NSRange] = [:]
        for match in pattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let range = match.range
            if literals.intersects(range) { continue }
            var escapes = 0, i = range.location
            while i > 0 && ns.character(at: i - 1) == 92 { escapes += 1; i -= 1 }
            if escapes % 2 == 1 { continue }
            let end = NSMaxRange(range)
            // An explicit inline link owns its label.
            if end < ns.length && ns.character(at: end) == 40 { continue }
            if semanticExclusions == nil {
                semanticExclusions = RangeSearchIndex(
                    parsed.references(recognizesFrontmatter: recognizesFrontmatter).map(\.sourceRange)
                    + parsed.links().filter { $0.kind == .inline || $0.kind == .autolink }.map(\.range))
            }
            if semanticExclusions?.intersects(range) == true { continue }
            let label = ns.substring(with: match.range(at: 1)).lowercased()
            var definition = false
            if end < ns.length && ns.character(at: end) == 58 {
                let line = ns.lineRange(for: range)
                let prefix = ns.substring(with: NSRange(location: line.location, length: range.location - line.location))
                definition = prefix.count <= 3 && prefix.allSatisfy { $0 == " " }
                if !definition, prefix.range(of: #"^(?:[ \t]*>[ \t]*)+$|^[ \t]*(?:[-+*]|[0-9]+[.)])[ \t]+$"#, options: .regularExpression) != nil { continue }
            }
            let markerRange = NSRange(location: range.location, length: range.length + (definition ? 1 : 0))
            found.append(Marker(range: markerRange, label: label, isDefinition: definition))
            if definition && defs[label] == nil { defs[label] = markerRange }
        }
        var assigned: [String: Int] = [:], refs: [String: NSRange] = [:]
        for marker in found where !marker.isDefinition && defs[marker.label] != nil {
            if assigned[marker.label] == nil {
                assigned[marker.label] = assigned.count + 1
                refs[marker.label] = marker.range
            }
        }
        markers = found; numbers = assigned; definitions = defs; firstReferences = refs
    }

    /// Only resolved, canonical markers receive display replacements.
    public var replacements: [NSRange: String] {
        var result: [NSRange: String] = [:]
        for marker in markers {
            guard let number = numbers[marker.label] else { continue }
            if marker.isDefinition && definitions[marker.label] != marker.range { continue }
            result[marker.range] = marker.isDefinition ? "\(number)." : String(number)
        }
        return result
    }
}

/// Tracks the reference followed by the reader without retaining stale source offsets.
nonisolated public struct FootnoteNavigation {
    private var origin: (source: String, range: NSRange, label: String)?
    public init() {}

    /// Resolves an action against the current document. Returns nil for an unresolved marker.
    public mutating func destination(at location: Int, in source: String, acceptsTrailingCaret: Bool = false) -> NSRange? {
        let index = MarkdownFootnotes(source)
        let contained = index.markers.first { NSLocationInRange(location, $0.range) }
        let trailing = acceptsTrailingCaret ? index.markers.first { NSMaxRange($0.range) == location } : nil
        guard let marker = contained ?? trailing, index.numbers[marker.label] != nil,
              !marker.isDefinition || index.definitions[marker.label] == marker.range else { return nil }
        if !marker.isDefinition {
            guard let target = index.definitions[marker.label] else { return nil }
            origin = (source, marker.range, marker.label)
            return target
        }
        if let origin, origin.label == marker.label,
           let range = Self.rebased(origin.range, from: origin.source, to: source),
           index.markers.contains(where: { !$0.isDefinition && $0.label == origin.label && $0.range == range }) {
            return range
        }
        return index.firstReferences[marker.label]
    }

    /// Returns to the last followed reference, revalidating it against current text.
    public func returnDestination(in source: String) -> NSRange? {
        guard let origin else { return nil }
        let index = MarkdownFootnotes(source)
        if let range = Self.rebased(origin.range, from: origin.source, to: source),
           index.markers.contains(where: { !$0.isDefinition && $0.label == origin.label && $0.range == range }) { return range }
        return index.firstReferences[origin.label]
    }

    // Treat all changes since the jump as one replacement. If they overlap the
    // origin, discard it rather than guessing which repeated reference survived.
    private static func rebased(_ range: NSRange, from old: String, to new: String) -> NSRange? {
        let a = old as NSString, b = new as NSString
        var prefix = 0
        while prefix < min(a.length, b.length), a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < min(a.length, b.length),
              a.character(at: a.length - suffix - 1) == b.character(at: b.length - suffix - 1) { suffix += 1 }
        func mapped(prefix: Int, suffix: Int) -> NSRange? {
            if NSMaxRange(range) <= prefix { return range }
            if range.location >= a.length - suffix {
                return NSRange(location: range.location + b.length - a.length, length: range.length)
            }
            return nil
        }
        let left = mapped(prefix: min(prefix, min(a.length, b.length) - suffix), suffix: suffix)
        let right = mapped(prefix: prefix, suffix: min(suffix, min(a.length, b.length) - prefix))
        return left == right ? left : nil
    }
}

extension MarkdownFootnotes {
    /// A readable destination announcement, without the source marker syntax.
    public static func announcement(at target: NSRange, in source: String) -> String {
        let notes = MarkdownFootnotes(source)
        guard let marker = notes.markers.first(where: { $0.range == target }), let number = notes.numbers[marker.label] else { return "Footnote" }
        guard marker.isDefinition else { return "Reference to footnote \(number)" }
        let ns = source as NSString
        let line = ns.lineRange(for: target)
        let body = ns.substring(with: NSRange(location: NSMaxRange(target), length: NSMaxRange(line) - NSMaxRange(target))).trimmingCharacters(in: .whitespacesAndNewlines)
        return "Footnote \(number). \(body)"
    }
}
