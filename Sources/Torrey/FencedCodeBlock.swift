//
//  FencedCodeBlock.swift
//  Torrey
//
//  The one definition of a fenced code block's extent, shared by the
//  tokenizer, the stripper and Render-mode block detection.
//

import Foundation

/// A fenced code block as this library recognizes it, in UTF-16 source coordinates.
///
/// Construct: Fenced code block (CommonMark 4.5)
/// Type: Block
/// Pattern: an opening fence at the start of a line (column 0): three or more
///   backticks or tildes, then an info string, which for a backtick fence
///   contains no backtick. The block closes at the first later line holding
///   0–3 spaces, a run of the same character at least as long as the opening
///   fence, and only spaces or tabs after it.
/// Token Kind: `.codeBlock`
/// Range Semantics: the opening fence through the closing fence's trailing
///   white space (not its line terminator). A fence that never closes extends
///   to the end of the document, its final line terminator included, so the
///   empty line after it belongs to the block.
/// Nesting: nothing; code is literal.
/// Precedence: wins over every other construct; frontmatter and other
///   literals (HTML blocks) contain it rather than the reverse.
/// Edge Cases: `"```"` alone is an (empty) unclosed block; a shorter or
///   different-character fence inside a block is content; `"```a`b"` is no
///   fence; an indented (1–3 space) opening fence is not recognized (the
///   Markdown parse still treats its contents as literal).
nonisolated public struct FencedCodeBlock: Equatable, Sendable {
    /// The whole block (see the type's range semantics).
    public let range: NSRange
    /// The opening fence's line, including its line terminator when it has one.
    public let openingLine: NSRange
    /// The closing fence's line without its terminator, or nil when the
    /// block runs to the end of the text.
    public let closingLine: NSRange?

    /// Whether a closing fence ends the block.
    public var isClosed: Bool { closingLine != nil }

    /// The code: everything between the opening fence's line and the closing
    /// fence's line (the terminator before the closing fence included), or
    /// to the end of the text when unclosed.
    public var content: NSRange {
        let end = closingLine?.location ?? NSMaxRange(range)
        return NSRange(location: NSMaxRange(openingLine), length: end - NSMaxRange(openingLine))
    }

    /// The block whose opening fence starts at `lineStart`, which must be the
    /// start of a line of `text`, or nil when that line opens no block.
    /// Costs time linear in the block's length.
    public init?(openingAt lineStart: Int, in text: NSString) {
        var scanner = LineScanner(text)
        self.init(openingAt: lineStart, scanner: &scanner)
    }

    /// The block that the whole of `text` is: `text` must start with an
    /// opening fence whose block ends exactly at the end of `text`, as a
    /// `.codeBlock` token's source text does.
    public init?(token text: NSString) {
        guard let block = FencedCodeBlock(openingAt: 0, in: text), NSMaxRange(block.range) == text.length else { return nil }
        self = block
    }

    /// Every block of `text`, in order: a scan for opening fences that skips
    /// each block found. Linear in the length of `text`.
    public static func blocks(in text: NSString) -> [FencedCodeBlock] {
        blocks(in: text, startingAt: 0)
    }

    /// Scans for blocks beginning on or after the supplied UTF-16 offset, retaining
    /// document coordinates. Editors use this to begin at the first Markdown body line.
    public static func blocks(in text: NSString, startingAt location: Int) -> [FencedCodeBlock] {
        var scanner = LineScanner(text)
        var blocks: [FencedCodeBlock] = []
        var lineStart = scanner.lineStart(atOrAfter: location)
        while lineStart < scanner.length {
            if let block = FencedCodeBlock(openingAt: lineStart, scanner: &scanner) {
                blocks.append(block)
                lineStart = scanner.lineStart(atOrAfter: NSMaxRange(block.range))
            } else {
                lineStart = scanner.line(at: lineStart).next
            }
        }
        return blocks
    }

    init?(openingAt lineStart: Int, scanner: inout LineScanner) {
        let opening = scanner.line(at: lineStart)
        guard let fence = scanner.openingFence(in: opening) else { return nil }
        openingLine = NSRange(location: lineStart, length: opening.next - lineStart)
        var start = opening.next
        while start < scanner.length {
            let line = scanner.line(at: start)
            if scanner.closes(fence, line) {
                closingLine = NSRange(location: start, length: line.contentsEnd - start)
                range = NSRange(location: lineStart, length: line.contentsEnd - lineStart)
                return
            }
            start = line.next
        }
        closingLine = nil
        range = NSRange(location: lineStart, length: scanner.length - lineStart)
    }
}

/// Line access over a UTF-16 buffer with CommonMark line endings: LF, CR and
/// CRLF (not U+2028 or U+0085, which `NSString` line APIs also break at).
nonisolated struct LineScanner {
    struct Line {
        let start: Int
        /// The end of the line's characters, before its terminator.
        let contentsEnd: Int
        /// The start of the next line (the text's length after the last line).
        let next: Int
    }

    struct Fence {
        let character: unichar
        let length: Int
    }

    private static let backtick: unichar = 0x60
    private static let tilde: unichar = 0x7E
    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let lineFeed: unichar = 0x0A
    private static let carriageReturn: unichar = 0x0D

    private let units: [unichar]
    var length: Int { units.count }

    init(_ text: NSString) {
        var units = [unichar](repeating: 0, count: text.length)
        if text.length > 0 {
            units.withUnsafeMutableBufferPointer { buffer in
                text.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: text.length))
            }
        }
        self.units = units
    }

    /// The line starting at `start`.
    func line(at start: Int) -> Line {
        var end = start
        while end < units.count, units[end] != Self.lineFeed, units[end] != Self.carriageReturn { end += 1 }
        var next = end
        if next < units.count {
            next += 1
            if units[end] == Self.carriageReturn, next < units.count, units[next] == Self.lineFeed { next += 1 }
        }
        return Line(start: start, contentsEnd: end, next: next)
    }

    /// `location` when a line starts there, else the start of the next line.
    func lineStart(atOrAfter location: Int) -> Int {
        guard location > 0, location < units.count else { return min(max(location, 0), units.count) }
        let previous = units[location - 1]
        if previous == Self.lineFeed { return location }
        if previous == Self.carriageReturn, units[location] != Self.lineFeed { return location }
        return line(at: location).next
    }

    /// The fence `line` opens: three or more backticks or tildes at its
    /// start, then an info string (with no backtick after backticks).
    func openingFence(in line: Line) -> Fence? {
        guard line.start < line.contentsEnd else { return nil }
        let character = units[line.start]
        guard character == Self.backtick || character == Self.tilde else { return nil }
        var end = line.start
        while end < line.contentsEnd, units[end] == character { end += 1 }
        guard end - line.start >= 3 else { return nil }
        if character == Self.backtick {
            for index in end..<line.contentsEnd where units[index] == Self.backtick { return nil }
        }
        return Fence(character: character, length: end - line.start)
    }

    /// Whether `line` closes `fence`: up to three spaces, a run of the
    /// fence's character at least as long, then only spaces or tabs.
    func closes(_ fence: Fence, _ line: Line) -> Bool {
        var index = line.start
        while index < line.contentsEnd, index - line.start < 3, units[index] == Self.space { index += 1 }
        let runStart = index
        while index < line.contentsEnd, units[index] == fence.character { index += 1 }
        guard index - runStart >= fence.length else { return false }
        while index < line.contentsEnd {
            guard units[index] == Self.space || units[index] == Self.tab else { return false }
            index += 1
        }
        return true
    }
}
