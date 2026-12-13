import Foundation

/// Geometry shared by fenced-code styling and the native editor backgrounds.
nonisolated public enum CodeBlockLayout {
    /// Inset between the code's text bounds and its rounded background.
    public static let padding: CGFloat = 8

    /// Reserve the painted padding plus a visible gap outside the background.
    static let paragraphSpacing: CGFloat = padding * 2
}

/// The lines a fenced code block's painted background covers, in displayed
/// (rendered or raw) text coordinates.
///
/// `range` alone cannot say where a block ends when its last line is empty:
/// Render mode hides the closing fence, so that line owns no displayed
/// character. Its terminator is either the newline that followed the closing
/// fence or, at the end of the text, the extra line fragment. The same text
/// also arises from a block whose last line is *not* empty (the stripper
/// keeps one empty line addressable in a new block, `"```\n\n```"` → `"\n"`),
/// so the renderer, which still sees the source, records which case it is.
nonisolated public struct CodeBlockPanel: Equatable, Sendable {
    /// The block's displayed characters (`RenderResult.codeBlockRanges`).
    public let range: NSRange
    /// The block's last line is empty and owns no character in `range`: it is
    /// the line that starts at `NSMaxRange(range)`.
    public let endsWithEmptyLine: Bool

    /// Creates a panel for a block whose last line holds `range`'s last
    /// character, unless `endsWithEmptyLine`.
    public init(range: NSRange, endsWithEmptyLine: Bool = false) {
        self.range = range
        self.endsWithEmptyLine = endsWithEmptyLine
    }

    /// The characters whose line fragments the panel covers. A terminator
    /// that ends the block's last line is left out: at the end of the text
    /// its layout reaches into the extra line fragment, which belongs to the
    /// block only when `endsWithEmptyLine`.
    public func lineCharacters(in text: NSString) -> NSRange {
        var characters = range
        if !endsWithEmptyLine, characters.length > 0, NSMaxRange(characters) <= text.length,
           text.character(at: NSMaxRange(characters) - 1) == 0x0A {
            characters.length -= 1
            if characters.length > 0, text.character(at: NSMaxRange(characters) - 1) == 0x0D { characters.length -= 1 }
        }
        return characters
    }

    /// A position whose (empty) line the panel must also cover, beyond the
    /// lines of `lineCharacters(in:)`: the empty last line, or the only line
    /// of a block with no characters to measure. Nil when every line holds one
    /// of those characters.
    public func emptyLineLocation(in text: NSString) -> Int? {
        if endsWithEmptyLine { return NSMaxRange(range) }
        return lineCharacters(in: text).length == 0 ? range.location : nil
    }
}
