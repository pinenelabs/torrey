import Foundation

extension MarkdownImageReference {
    /// The same reference with its source range moved by `delta` code units,
    /// for a source edited before it (incremental re-tokenizing keeps the
    /// references of an earlier parse in step with later edits).
    public func shifted(by delta: Int) -> MarkdownImageReference {
        MarkdownImageReference(sourceRange: NSRange(location: sourceRange.location + delta, length: sourceRange.length),
                               destination: destination, altText: altText,
                               isStandalone: isStandalone, isTopLevelImageLine: isTopLevelImageLine,
                               syntax: syntax, isInContainer: isInContainer)
    }
}
