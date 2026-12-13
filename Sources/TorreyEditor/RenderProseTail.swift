#if os(macOS)
import AppKit
import Torrey

/// A terminal passage with no source-to-display edits or decorations. Its
/// first line follows a paragraph boundary. Soft breaks within it still use
/// the renderer, including when a key fills or empties the final line.
struct RenderProseTail {
    let sourceStart: Int
    let displayStart: Int
    let firstLine: Int
    let appearance: NSAppearance.Name
    var passage: String
    var storageRevision: Int
    static let limit = 4096

    init?(source: String, result: MarkdownRenderer.RenderResult, renderer: MarkdownRenderer,
          storage: NSTextStorage, revision: Int) {
        let ns = source as NSString
        guard ns.length >= 16_384 else { return nil }
        // Search only complete lines of the last few KB. A heading ends the
        // preceding paragraph even without a blank line following it.
        let lower = max(0, ns.length - Self.limit)
        var start = ns.length
        while start > lower {
            let line = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            guard line.location >= lower else { break }
            let contents = ns.substring(with: line)
            if contents == "\n" { break }
            guard Self.isProse(contents) else { break }
            start = line.location
        }
        guard start < ns.length, start == 0 || ns.character(at: start - 1) == 10 else { return nil }
        if start > 1, ns.character(at: start - 2) != 10 {
            let before = ns.lineRange(for: NSRange(location: start - 2, length: 0))
            guard before.location == 0 || (before.location >= 2 && ns.character(at: before.location - 2) == 10),
                  result.sourceTokens.contains(where: {
                $0.kind.isHeading && $0.range.location == before.location && NSMaxRange($0.range) == start - 1
            }) else { return nil }
        }
        guard !result.sourceTokens.contains(where: { NSMaxRange($0.range) > start }),
              !result.lineCrossings.contains(where: { NSMaxRange($0) > start }),
              let syntax = result.syntax,
              !syntax.literalRanges().contains(where: { NSMaxRange($0) > start }) else { return nil }

        appearance = (renderer.appearance ?? NSAppearance.currentDrawing()).name
        sourceStart = start
        displayStart = result.positionMap.renderedPosition(fromSource: start)
        storageRevision = revision
        let length = ns.length - start
        guard displayStart + length == storage.length,
              result.positionMap.sourcePosition(fromRendered: displayStart) == start else { return nil }
        // Also prove the installed runs agree: paragraph style inheritance,
        // font fixing and host image presentation can affect boundary runs.
        passage = ns.substring(from: start)
        let local = renderer.render(passage).attributedString
        let shown = storage.attributedSubstring(from: NSRange(location: displayStart, length: length))
        let bodyStart = renderer.recognizesFrontmatter && renderer.frontmatterPresentation != .source
            ? MarkdownFrontmatter.prefixRange(in: source).map(NSMaxRange) ?? 0 : 0
        guard local.isEqual(to: shown),
              MarkdownEditing.openingFenceLocation(in: source, at: start, startingAt: bodyStart) == nil else { return nil }
        let caret = CaretPositionCalculator.lineScanningPosition(in: source, location: start)
        guard caret.column == 1 else { return nil }
        firstLine = caret.line
    }

    func editingBlock(at location: Int) -> NSRange? {
        MarkdownBlock.editingBlock(in: passage, at: location - sourceStart, fencedBlocks: [], scope: .line)
            .map { NSRange(location: $0.location + sourceStart, length: $0.length) }
    }

    func caretPosition(at selection: NSRange) -> CaretPosition {
        let local = CaretPositionCalculator.position(in: passage, location: selection.location - sourceStart,
                                                     length: selection.length)
        return CaretPosition(line: firstLine + local.line - 1, column: local.column, selectedCount: local.selectedCount)
    }

    private static let wordCharacters = CharacterSet.decimalDigits.union(
        CharacterSet(charactersIn: " !\"',-.;:?–—‘’“”…")
    )

    /// Every nonempty line begins with a letter. Punctuation within prose
    /// cannot close a link, a fence or a definition begun before the passage.
    static func isProse(_ text: String) -> Bool {
        guard !text.isEmpty, text.range(of: "www.", options: .caseInsensitive) == nil else { return false }
        var beginsLine = true
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                beginsLine = true
            } else if CharacterSet.letters.contains(scalar) {
                beginsLine = false
            } else if beginsLine || !wordCharacters.contains(scalar) {
                return false
            }
        }
        return true
    }
}
#endif
