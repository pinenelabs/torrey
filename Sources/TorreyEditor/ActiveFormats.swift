import Foundation
import Torrey
import TorreySyntax

/// The formats a Format control shows as on: those of the line at the insertion
/// point, or those shared by the whole selection. Choosing one again removes it.
public struct ActiveFormats: Equatable, Sendable {
    public enum Paragraph: Equatable, Sendable {
        case heading(level: Int), checklist, bulletedList, numberedList, quote, codeBlock
    }

    public var paragraph: Paragraph?
    /// Delimiters of the inline styles: `**`, `*`, `~~` and `` ` ``. A style chosen
    /// for the next typed character is in `EditorActions.isTypingStyleActive`.
    public var inlineMarkers: Set<String>

    public init(paragraph: Paragraph? = nil, inlineMarkers: Set<String> = []) {
        self.paragraph = paragraph
        self.inlineMarkers = inlineMarkers
    }
}

extension MarkdownEditing {
    /// Inline styles are looked up only in selections up to this many UTF-16 units,
    /// so opening a Format control after Select All stays fast in a long document.
    static let activeInlineFormatLimit = 20_000

    public static func activeFormats(in source: String, selection: NSRange) -> ActiveFormats {
        guard selection.location >= 0, NSMaxRange(selection) <= source.utf16.count else { return ActiveFormats() }
        if enclosingCodeBlock(in: source, selection: selection) != nil { return ActiveFormats(paragraph: .codeBlock) }
        let text = source as NSString
        let lines = lineParts(text.substring(with: selectedLineRange(in: source, selection: selection))).map { paragraphParts(of: $0.body) }
        var formats = ActiveFormats()
        if let kind = lines.first(where: { !($0.kind.isEmpty && $0.content.isEmpty) })?.kind, paragraphState(of: lines, for: kind).removes {
            formats.paragraph = .init(prefix: kind)
        }
        if selection.length == 0 {
            formats.inlineMarkers = Set(["**", "*", "~~", "`"].filter { InputRules.isInsideEmptyPair($0, in: text, at: selection.location) })
        } else if selection.length <= activeInlineFormatLimit {
            let selected = InlineSelection(source, selection: selection)
            formats.inlineMarkers = Set(["**", "*", "~~", "`"].filter(selected.isOn))
        }
        return formats
    }

    /// Every fenced block, without a line-by-line scan of a document that has none.
    static func codeBlocks(in text: NSString, startingAt start: Int) -> [FencedCodeBlock] {
        let hasFences = ["```", "~~~"].contains { text.range(of: $0, options: .literal).location != NSNotFound }
        return hasFences ? FencedCodeBlock.blocks(in: text, startingAt: start) : []
    }

    /// The closed fenced block that holds every selected line, if there is one.
    static func enclosingCodeBlock(in source: String, selection: NSRange) -> FencedCodeBlock? {
        let text = source as NSString
        let lines = selectedLineRange(in: source, selection: selection)
        let bodyStart = MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0
        return codeBlocks(in: text, startingAt: bodyStart).first { block in
            guard let closing = block.closingLine else { return false }
            return lines.location >= block.range.location && lines.location <= closing.location
                && NSMaxRange(lines) <= NSMaxRange(text.lineRange(for: closing))
        }
    }

    /// Puts the selected lines in a fenced code block, or takes away the fences
    /// of the block they are already in.
    public static func togglingCodeBlock(in source: String, selection: NSRange) -> Change {
        guard let block = enclosingCodeBlock(in: source, selection: selection), let closing = block.closingLine else {
            return fencedBlock(in: source, selection: selection)
        }
        // The break before the closing fence goes with it; the one after stays.
        let code = (source as NSString).substring(with: block.content)
        let ending = lineParts(code).last?.ending.utf16.count ?? 0
        let content = (code as NSString).substring(to: code.utf16.count - ending)
        let start = block.openingLine.location
        func moved(_ position: Int) -> Int {
            start + min(max(0, position - block.content.location), content.utf16.count)
        }
        let first = moved(selection.location)
        return Change(range: NSRange(location: start, length: NSMaxRange(closing) - start), replacement: content,
                      selectionAfter: NSRange(location: first, length: moved(NSMaxRange(selection)) - first))
    }
}

private extension ActiveFormats.Paragraph {
    /// From the prefix that `MarkdownEditing.ParagraphFormat.prefix` toggles.
    init?(prefix: String) {
        switch prefix {
        case "- [ ] ": self = .checklist
        case "- ": self = .bulletedList
        case "1. ": self = .numberedList
        case "> ": self = .quote
        case _ where prefix.hasPrefix("#"): self = .heading(level: prefix.count - 1)
        default: return nil
        }
    }
}
