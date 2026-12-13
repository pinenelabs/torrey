//
//  LegacyHighlightStyler.swift
//  TorreyTests
//

import Foundation
@testable import Torrey

/// Test oracle: the full-document path of `HighlightStyler.apply` as it was
/// before writes were logged and made front to back. It resets the working
/// range, then writes each token's attributes straight into the string in
/// token order, with fonts made afresh for every token. The per-token rules
/// are shared with production (`attributeWrites`), so this checks only how
/// the writes compose. A deliberate change to that composition must be made
/// here too.
nonisolated enum LegacyHighlightStyler {
    static func apply(_ tokens: [Token], to textStorage: NSMutableAttributedString, with styler: HighlightStyler,
                      varyFontSizes: Bool = false, largerHeadings: Bool? = nil, visibleRange: NSRange? = nil,
                      skipGeometryAttributes: Bool = false, plainGeometryRange: NSRange? = nil) {
        textStorage.beginEditing()

        let workingRange: NSRange
        if let visible = visibleRange {
            let start = max(0, visible.location - 5000)
            let end = min(textStorage.length, visible.location + visible.length + 5000)
            workingRange = NSRange(location: start, length: end - start)
        } else {
            workingRange = NSRange(location: 0, length: textStorage.length)
        }

        let shared = styler.makePass(for: textStorage)
        func freshPass() -> HighlightStyler.StylingPass {
            HighlightStyler.StylingPass(text: shared.text, charWidth: shared.charWidth, family: shared.family, monospaceFamily: shared.monospaceFamily)
        }

        let headings = HighlightStyler.HeadingIndex(tokens)
        var basePass = freshPass()
        textStorage.setAttributes(styler.baseAttributes(in: &basePass), range: workingRange)

        for token in tokens {
            guard token.range.location != NSNotFound,
                  token.range.location + token.range.length <= textStorage.length,
                  NSIntersectionRange(token.range, workingRange).length > 0 else { continue }
            let isPlain = plainGeometryRange.map { NSIntersectionRange(token.range, $0).length > 0 } ?? false
            var pass = freshPass()
            let writes = styler.attributeWrites(for: token, in: &pass, varyFontSizes: varyFontSizes,
                                                largerHeadings: largerHeadings ?? varyFontSizes,
                                                skipGeometryAttributes: skipGeometryAttributes, plainGeometry: isPlain,
                                                headingLevel: headings.level(enclosing: token))
            if !writes.attributes.isEmpty {
                textStorage.addAttributes(writes.attributes, range: token.range)
            }
            // A quote's dimmed `>` prefix goes after the quote's own color (it went first and was covered).
            if let prefix = writes.prefix {
                textStorage.addAttributes(prefix.attributes, range: prefix.range)
            }
            for write in writes.trailing {
                textStorage.addAttributes(write.attributes, range: write.range)
            }
        }

        styler.applyBlockSpacing(tokens, to: textStorage)
        textStorage.endEditing()
    }
}
