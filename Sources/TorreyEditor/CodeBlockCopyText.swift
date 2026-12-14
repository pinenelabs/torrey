//
//  CodeBlockCopyText.swift
//  TorreyEditor
//
//  Pure text extraction backing the Render-mode code-block copy button,
//  used by the macOS editor and available to an iOS host. Isolated from TextKit/AppKit/UIKit
//  so it can be unit-tested directly against a rendered string.
//

import Torrey
import Foundation

/// A fenced code block's copy-to-clipboard payload: the block's rendered
/// (fence-stripped) range, paired with its already-extracted plain text.
/// Building this once per render — rather than having the button re-read
/// text storage at click time — means the copy action never needs to touch
/// the text view, and a pooled button reused for a different block on the
/// next layout pass always has the right text ready before it's clickable.
public struct CodeCopyBlock: Equatable {
    public let range: NSRange
    public let text: String
}

/// Extracts the copyable text for fenced code blocks from a Render-mode
/// rendered string, given the `codeBlockRanges` geometry already computed by
/// `MarkdownRenderer`.
public enum CodeBlockCopyText {

    /// When a splice changes only the text outside code blocks, keep the
    /// existing copy payloads and move their ranges with the panels.
    public static func repositioning(_ blocks: [CodeCopyBlock], to panels: [CodeBlockPanel]) -> [CodeCopyBlock]? {
        guard blocks.count == panels.count else { return nil }
        return zip(panels, blocks).map { CodeCopyBlock(range: $0.range, text: $1.text) }
    }

    /// Extracts the copyable text for one code block.
    ///
    /// `range` is already in rendered (fence-stripped) coordinates — the
    /// opening/closing fence lines are not part of it, so nothing further
    /// needs stripping there. Internal newlines are preserved exactly. At
    /// most one trailing newline is removed: `SyntaxStripper`'s fence
    /// regexes normally consume the newline immediately before the closing
    /// fence, but a blank line right before the fence (e.g. a trailing empty
    /// line inside the block) can leave exactly one behind, and copying that
    /// as a surprise trailing blank line would be wrong.
    ///
    /// Returns an empty string for an out-of-bounds or invalid range rather
    /// than trapping — geometry can be handed here from a stale render pass
    /// mid-edit, and a no-op copy is the safe failure mode.
    public static func extract(from renderedString: String, range: NSRange) -> String {
        let ns = renderedString as NSString
        guard range.location >= 0, range.length >= 0,
              range.location + range.length <= ns.length else { return "" }
        var text = ns.substring(with: range)
        if text.hasSuffix("\n") {
            text.removeLast()
        }
        return text
    }

    /// Builds the full set of copy blocks for a render pass. `codeBlockRanges`
    /// is `MarkdownRenderer.RenderResult.codeBlockRanges`; `renderedString`
    /// is that same result's `attributedString.string`.
    public static func blocks(from renderedString: String, codeBlockRanges: [NSRange]) -> [CodeCopyBlock] {
        codeBlockRanges.map { range in
            CodeCopyBlock(range: range, text: extract(from: renderedString, range: range))
        }
    }
}
