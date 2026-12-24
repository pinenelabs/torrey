//
//  HighlightStyler.swift
//  Torrey
//

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Applies TextKit 2 attributes to text based on Markdown tokens
nonisolated public final class HighlightStyler {

    /// Creates a styler with the default typography and theme.
    public init() {}

    // MARK: - Semantic Colors

    /// Design-system tokens that are not theme-overridable. Accent colors
    /// (heading, code, list, link, …) live on `MarkdownStyle` instead.
    private struct Colors: Sendable {
        static let label = PlatformColor.label
        static let secondaryLabel = PlatformColor.secondaryLabel
        static let tertiaryLabel = PlatformColor.tertiaryLabel
        static let separator = PlatformColor.separator
    }

    // MARK: - Font Descriptor Traits

    private struct Traits {
        static let italic: PlatformFontDescriptor.SymbolicTraits = .traitItalic
        static let bold: PlatformFontDescriptor.SymbolicTraits = .traitBold
        static let monoSpace: PlatformFontDescriptor.SymbolicTraits = .traitMonoSpace
    }

    // MARK: - Configurable Properties

    /// Theme controlling heading-size ramp and accent colors.
    public var style: any MarkdownStyle = TorreyMarkdownStyle()

    /// Base font size for body text. Heading sizes scale relative to this.
    public var baseFontSize: CGFloat = 16

    /// Font family.
    public var fontFamily: FontFamily = .sfMono

    /// Monospace font family used for frontmatter (and proportional-body code),
    /// or `nil` to derive from `fontFamily` / `.sfMono`.
    public var monospaceFontFamily: FontFamily? = nil

    /// Scale applied to inline code and fenced code block fonts relative to `baseFontSize`.
    public static let codeFontScale: CGFloat = 0.90

    /// Resolved monospaced family for frontmatter and proportional-body code.
    public var effectiveMonospaceFontFamily: FontFamily {
        if let monospaceFontFamily, monospaceFontFamily.isMonospaced {
            return monospaceFontFamily
        }
        return fontFamily.isMonospaced ? fontFamily : .sfMono
    }

    /// Resolved font family for inline code and fenced code blocks.
    /// Monospaced body fonts stay in the body family; proportional body fonts
    /// fall back to `effectiveMonospaceFontFamily`.
    public var effectiveCodeFontFamily: FontFamily {
        fontFamily.isMonospaced ? fontFamily : effectiveMonospaceFontFamily
    }

    #if canImport(UIKit)
    /// Font used for inline code and fenced code blocks at `baseFontSize`.
    public var codeFont: UIFont {
        effectiveCodeFontFamily.font(ofSize: baseFontSize * Self.codeFontScale)
    }
    #elseif canImport(AppKit)
    /// Font used for inline code and fenced code blocks at `baseFontSize`.
    public var codeFont: NSFont {
        effectiveCodeFontFamily.font(ofSize: baseFontSize * Self.codeFontScale)
    }
    #endif

    /// Line spacing in points. Controls NSParagraphStyle.lineSpacing.
    public var lineSpacing: CGFloat = 4

    /// Suppress the extra heading gap when the preceding source line is blank.
    public var collapseHeaderSpacingAfterBlankLine = true
    /// Extra spacing above heading paragraphs, excluding document start.
    public var headerSpacing: CGFloat = 0

    /// When true (the default), header spacing on a text storage restyled in
    /// full reads each paragraph's style from the writes just made instead of
    /// from the storage. Reading the storage makes it fix attributes (font
    /// fallback) over the whole document while styling; this way it fixes them
    /// as layout reads them, for the viewport. The fixed result is the same,
    /// except next to U+FE0E, where the order of fixing can change a
    /// fallback font: a document containing it reads the storage, as before.
    public var defersAttributeFixing = true

    /// Whether header spacing on `textStorage` may read paragraph styles from
    /// the writes made rather than from the storage (`defersAttributeFixing`).
    private func defersFixing(on textStorage: NSMutableAttributedString) -> Bool {
        defersAttributeFixing && textStorage is NSTextStorage
            && (textStorage.string as NSString).range(of: "\u{FE0E}").location == NSNotFound
    }

    /// Applied space below paragraphs, independent of line spacing.
    public var paragraphSpacing: CGFloat = 2

    /// Ranges of tables Render lays out as grids. Their pipes are column
    /// tabs and their header band is drawn by the text view, so table tokens
    /// inside them get neither a dimmed pipe nor a header background. Set
    /// by `MarkdownRenderer` around one `apply`; empty otherwise.
    var gridTableRanges = RangeSearchIndex([])

    /// Cached width of a single character at the current base font size.
    /// Invalidated when `baseFontSize` or `fontFamily` changes.
    private var _cachedMonoCharWidth: CGFloat = 0
    private var _cachedMonoCharWidthKey: String = ""

    /// Returns the measured single-character width for the current `baseFontSize` and `fontFamily`.
    /// Call on the main actor and pass to `setPrecomputedMonoCharWidth(_:)` on background stylers
    /// to avoid invoking AppKit/UIKit text measurement off the main thread.
    public func measureMonoCharWidth() -> CGFloat {
        monoCharWidth
    }

    /// Pre-seeds the cached character width for the current `baseFontSize` and `fontFamily`.
    public func setPrecomputedMonoCharWidth(_ width: CGFloat) {
        guard width > 0 else { return }
        _cachedMonoCharWidthKey = "\(baseFontSize)-\(fontFamily.rawValue)"
        _cachedMonoCharWidth = width
    }

    private var monoCharWidth: CGFloat {
        let key = "\(baseFontSize)-\(fontFamily.rawValue)"
        if key == _cachedMonoCharWidthKey, _cachedMonoCharWidth > 0 {
            return _cachedMonoCharWidth
        }
        let f = font(ofSize: baseFontSize, weight: .regular)
        _cachedMonoCharWidth = ("M" as NSString).size(withAttributes: [.font: f]).width
        _cachedMonoCharWidthKey = key
        return _cachedMonoCharWidth
    }

    /// Convenience to create a font using the stored fontFamily.
    private func font(ofSize size: CGFloat, weight: PlatformFont.Weight = .regular) -> PlatformFont {
        monoFont(ofSize: size, weight: weight, family: fontFamily)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        guard level >= 1, level <= 6 else { return baseFontSize }
        let scales = style.headingScales
        guard level - 1 < scales.count else { return baseFontSize }
        return baseFontSize * scales[level - 1]
    }

    // MARK: - Public Methods

    /// Apply syntax highlighting attributes to a text storage
    /// - Parameters:
    ///   - tokens: The tokens to highlight
    ///   - textStorage: The text storage to apply attributes to. Any mutable attributed
    ///     string works: Render mode styles a plain `NSMutableAttributedString`, which
    ///     never fixes attributes lazily between edits.
    ///   - varyFontSizes: Whether to vary font sizes for headings (true for Render mode, false for Highlight mode)
    ///   - largerHeadings: Override heading scaling independently of Render-specific
    ///     table and paragraph styling. Defaults to `varyFontSizes`.
    ///   - visibleRange: When provided, only reset/apply attributes within this range + buffer.
    ///     Pass `nil` for full-document styling (mode entry).
    ///   - preserveGeometry: When true, uses targeted reset and skips unchanged tokens to
    ///     minimize layout-fragment invalidation. Use on the debounced path.
    ///   - skipGeometryAttributes: When true, skips token indentation writes. Block-boundary
    ///     spacing is still reconciled when it changes. Paragraph styles affect geometry and cause TextKit 2
    ///     to invalidate layout fragments and recompute content size, which triggers compensating
    ///     scrolls. On the debounced path, `NSTextStorage` already preserves and shifts paragraph
    ///     styles correctly through text edits, so they do not need reapplication.
    ///   - editLocation: Cursor position at time of application. Used in
    ///     `preserveGeometry` mode to do a targeted reset around the edit
    ///     point, cleaning up stale attributes from deleted/modified syntax.
    /// - Parameter plainGeometryRange: Range shown as raw Markdown (the Render-mode
    ///   editing block). Tokens intersecting it keep colors but skip Render-only
    ///   paragraph geometry (e.g. blockquote bar indent), so raw syntax stays
    ///   column-aligned like Highlight mode.
    /// - Parameter openCodeBlocksContinue: Whether a code block token that ends
    ///   with a line terminator at the end of the text continues onto the
    ///   empty last line, as raw Markdown's unclosed fence does. Such a block
    ///   keeps no closing margin: nothing follows it, and the empty line must
    ///   follow at line pitch. Render passes false and releases the margin by
    ///   panel instead: stripping can end a block's text with a newline that
    ///   ends its last line (`"```\n\n```"` → `"\n"`).
    /// - Parameter headingsAfterBlankLines: Rendered heading offsets following blank source lines.
    ///   When omitted, read line boundaries directly from the text being styled.
    public func apply(_ tokens: [Token], to textStorage: NSMutableAttributedString, varyFontSizes: Bool = false, largerHeadings: Bool? = nil, visibleRange: NSRange? = nil, preserveGeometry: Bool = false, skipGeometryAttributes: Bool = false, editLocation: Int? = nil, plainGeometryRange: NSRange? = nil, openCodeBlocksContinue: Bool = true, headingsAfterBlankLines: Set<Int>? = nil) {
        textStorage.beginEditing()

        // Determine the working range: visible + buffer, or full document
        let workingRange: NSRange
        if let visible = visibleRange {
            let buffer = 5000
            let start = max(0, visible.location - buffer)
            let end = min(textStorage.length, visible.location + visible.length + buffer)
            workingRange = NSRange(location: start, length: end - start)
        } else {
            workingRange = NSRange(location: 0, length: textStorage.length)
        }

        var pass = makePass(for: textStorage)
        let largerHeadings = largerHeadings ?? varyFontSizes
        let headings = HeadingIndex(tokens)
        var paragraphStyles: NSAttributedString?

        // Tokens intersecting the working range, in the order given; tokens in
        // the raw editing block skip Render-only paragraph geometry.
        func forEachStyledToken(_ body: (Token, _ plainGeometry: Bool) -> Void) {
            for token in tokens {
                guard token.range.location != NSNotFound,
                      token.range.location + token.range.length <= textStorage.length else {
                    continue
                }

                // Skip tokens entirely outside the working range
                if NSIntersectionRange(token.range, workingRange).length == 0 {
                    continue
                }

                body(token, plainGeometryRange.map { NSIntersectionRange(token.range, $0).length > 0 } ?? false)
            }
        }

        if preserveGeometry {
            // Debounced path: text storage attributes are already ~correct from the
            // previous highlight pass (NSTextStorage preserves and shifts attributes
            // during edits). Do a targeted reset only around the edit point to clean
            // up stale attributes from deleted/modified markdown syntax (e.g., removing
            // `**` leaves bold styling). Tokens far from the edit are skipped when
            // their attributes already match. That check reads what earlier tokens
            // wrote, so this path writes each token straight into the storage.
            if let editLoc = editLocation {
                let resetRadius = 500
                let resetStart = max(workingRange.location, editLoc - resetRadius)
                let resetEnd = min(workingRange.location + workingRange.length, editLoc + resetRadius)
                if resetEnd > resetStart {
                    resetVisualAttributes(in: NSRange(location: resetStart, length: resetEnd - resetStart), textStorage: textStorage)
                }
            }
            forEachStyledToken { token, plainGeometry in
                let writes = attributeWrites(for: token, in: &pass, varyFontSizes: varyFontSizes, largerHeadings: largerHeadings, skipGeometryAttributes: skipGeometryAttributes, plainGeometry: plainGeometry,
                                             headingLevel: headings.level(enclosing: token))
                // Fast-path: skip tokens whose main attributes already match the text storage.
                // After a text edit, NSTextStorage preserves and shifts existing attributes,
                // so most tokens far from the edit point are already correct. By skipping
                // unchanged tokens (including their secondary writes: dimmed table pipes
                // and checked-task text), we avoid layout fragment invalidation and scroll jumps.
                // A dimmed prefix differs from the token's color by design, so the check
                // looks past it (a prefix covering the whole token leaves only the font),
                // and the prefix is checked on its own.
                var checked = writes.attributes
                var checkLocation = token.range.location
                if let prefix = writes.prefix {
                    if NSMaxRange(prefix.range) < NSMaxRange(token.range) {
                        checkLocation = NSMaxRange(prefix.range)
                    } else {
                        checked[.foregroundColor] = nil
                    }
                }
                let matches = !writes.attributes.isEmpty
                    && tokenAttributesMatch(checked, at: NSRange(location: checkLocation, length: 0), in: textStorage)
                if !matches, !writes.attributes.isEmpty {
                    textStorage.addAttributes(writes.attributes, range: token.range)
                }
                if let prefix = writes.prefix, !matches || !tokenAttributesMatch(prefix.attributes, at: prefix.range, in: textStorage) {
                    textStorage.addAttributes(prefix.attributes, range: prefix.range)
                }
                if !matches {
                    for write in writes.trailing {
                        textStorage.addAttributes(write.attributes, range: write.range)
                    }
                }
            }
        } else {
            // Full path: nothing is read back, so record the reset and every
            // token's writes, then make them front to back (see AttributeWriteLog).
            var log = AttributeWriteLog(replacingAttributesIn: workingRange, with: baseAttributes(in: &pass))
            forEachStyledToken { token, plainGeometry in
                let writes = attributeWrites(for: token, in: &pass, varyFontSizes: varyFontSizes, largerHeadings: largerHeadings, skipGeometryAttributes: skipGeometryAttributes, plainGeometry: plainGeometry,
                                             headingLevel: headings.level(enclosing: token))
                if !writes.attributes.isEmpty {
                    log.add(writes.attributes, range: token.range)
                }
                if let prefix = writes.prefix {
                    log.add(prefix.attributes, range: prefix.range)
                }
                for write in writes.trailing {
                    log.add(write.attributes, range: write.range)
                }
            }
            log.write(to: textStorage)
            // Restyled in full, the storage's paragraph styles are the log's.
            if visibleRange == nil, defersFixing(on: textStorage) {
                let paragraphs = NSMutableAttributedString(string: textStorage.string)
                log.paragraphStyleWrites().write(to: paragraphs)
                paragraphStyles = paragraphs
            }
        }

        applyBlockSpacing(tokens, to: textStorage, openCodeBlocksContinue: openCodeBlocksContinue, reading: paragraphStyles, headingsAfterBlankLines: headingsAfterBlankLines,
                          preserveGeometry: preserveGeometry)
        textStorage.endEditing()
    }

    /// Apply paragraph spacing and indentation for list/task/blockquote tokens (used by Text mode)
    /// - Parameter baseParagraphStyle: The paragraph style every character has
    ///   (just set over the whole storage), when known: header spacing then
    ///   reads paragraph styles from it and these writes instead of from the
    ///   storage (see `defersAttributeFixing`).
    public func applyLayout(_ tokens: [Token], to textStorage: NSMutableAttributedString, baseParagraphStyle: NSParagraphStyle? = nil) {
        let paragraphs = baseParagraphStyle.flatMap { base in
            defersFixing(on: textStorage) ? NSMutableAttributedString(string: textStorage.string, attributes: [.paragraphStyle: base]) : nil
        }
        var pass = makePass(for: textStorage)
        textStorage.beginEditing()
        for token in tokens {
            guard token.range.location != NSNotFound,
                  token.range.location + token.range.length <= textStorage.length else { continue }

            switch token.kind {
            case .list, .taskUnchecked, .taskChecked:
                let indent = pass.prefixWidth(of: token.range, font: pass.font(ofSize: baseFontSize))
                let style = indentedParagraphStyle(headIndent: indent)
                textStorage.addAttribute(.paragraphStyle, value: style, range: token.range)
                paragraphs?.addAttribute(.paragraphStyle, value: style, range: token.range)
                if token.kind == .taskChecked {
                    dimTextAfterToken(token, in: textStorage)
                }

            case .blockquote:
                let prefixLen = token.prefixLength
                if prefixLen > 0 {
                    let indent = CGFloat(prefixLen) * monoCharWidth
                    let style = indentedParagraphStyle(headIndent: indent)
                    textStorage.addAttribute(.paragraphStyle, value: style, range: token.range)
                    paragraphs?.addAttribute(.paragraphStyle, value: style, range: token.range)
                }

            default: break
            }
        }
        applyBlockSpacing(tokens, to: textStorage, includesCodeBlocks: false, reading: paragraphs)
        textStorage.endEditing()
    }

    // MARK: - Paragraph Style Helpers

    /// Reconcile block boundaries even on debounced edits: new paragraphs can
    /// inherit spacing, and deleted fences must lose it. Only the first and last
    /// paragraphs of a code block reserve room for the painted panel; wrapped
    /// lines and interior paragraphs keep their normal spacing.
    func applyBlockSpacing(_ tokens: [Token], to textStorage: NSMutableAttributedString, includesCodeBlocks: Bool = true,
                           openCodeBlocksContinue: Bool = true, reading paragraphStyles: NSAttributedString? = nil,
                           headingsAfterBlankLines: Set<Int>? = nil, preserveGeometry: Bool = false) {
        let styles = paragraphStyles ?? textStorage
        let text = textStorage.string as NSString
        let headingStarts = Set(tokens.compactMap { token -> Int? in
            guard headerSpacing > 0, token.kind.isHeading, token.range.location < text.length else { return nil }
            let start = text.paragraphRange(for: NSRange(location: token.range.location, length: 0)).location
            if collapseHeaderSpacingAfterBlankLine,
               headingsAfterBlankLines?.contains(token.range.location) ?? MarkdownSegments.hasBlankLine(before: start, in: text) { return nil }
            return start
        })
        var codeStarts = Set<Int>()
        var codeEnds = Set<Int>()
        if includesCodeBlocks {
            for token in tokens where token.kind == .codeBlock {
                guard token.range.location != NSNotFound, token.range.location >= 0,
                      token.range.length > 0, NSMaxRange(token.range) <= text.length else { continue }
                codeStarts.insert(text.paragraphRange(for: NSRange(location: token.range.location, length: 0)).location)
                if openCodeBlocksContinue, NSMaxRange(token.range) == text.length,
                   [0x0A, 0x0D].contains(text.character(at: text.length - 1)) { continue }
                codeEnds.insert(text.paragraphRange(for: NSRange(location: NSMaxRange(token.range) - 1, length: 0)).location)
            }
        }
        // Set common diagnostic annotations in one pass, avoiding two attribute
        // writes per paragraph in large documents. Only headings need an override.
        if !preserveGeometry {
            textStorage.addAttributes([.markdownHeaderSpacing: CGFloat.zero,
                                       .markdownParagraphSpacing: paragraphSpacing],
                                      range: NSRange(location: 0, length: text.length))
        }
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            let headingSpacing: CGFloat = location > 0 && headingStarts.contains(location) ? max(0, headerSpacing) : 0
            if preserveGeometry {
                // A blank line may have been inserted or removed. Update only
                // annotations that differ, including mixed runs left by a paste.
                for (key, amount) in [(NSAttributedString.Key.markdownHeaderSpacing, headingSpacing),
                                      (.markdownParagraphSpacing, paragraphSpacing)] {
                    textStorage.enumerateAttribute(key, in: paragraph) { value, range, _ in
                        if value as? CGFloat != amount { textStorage.addAttribute(key, value: amount, range: range) }
                    }
                }
            } else if headingSpacing > 0 {
                textStorage.addAttribute(.markdownHeaderSpacing, value: headingSpacing, range: paragraph)
            }
            let before = max(headingSpacing, codeStarts.contains(location) ? CodeBlockLayout.paragraphSpacing : 0)
            let after = paragraphSpacing + (codeEnds.contains(location) ? CodeBlockLayout.paragraphSpacing : 0)
            let existing = styles.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle ?? .default
            if existing.paragraphSpacingBefore != before || existing.paragraphSpacing != after {
                let updated = existing.mutableCopy() as! NSMutableParagraphStyle
                updated.paragraphSpacingBefore = before
                updated.paragraphSpacing = after
                textStorage.addAttribute(.paragraphStyle, value: updated, range: paragraph)
            }
            location = NSMaxRange(paragraph)
        }
    }

    /// Creates a paragraph style with standard line/paragraph spacing and the given head indent
    private func indentedParagraphStyle(headIndent: CGFloat, firstLineIndent: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = self.lineSpacing
        style.paragraphSpacing = self.paragraphSpacing
        style.firstLineHeadIndent = firstLineIndent
        style.headIndent = headIndent
        return style
    }

    // MARK: - Private Methods

    /// Check whether the text storage already has the desired attributes at the
    /// given range. Compares font and foreground color at the first character —
    /// these are set by every token type and are sufficient to detect changes.
    /// Returns true if both match (meaning the token can be skipped).
    private func tokenAttributesMatch(_ desired: [NSAttributedString.Key: Any], at range: NSRange, in textStorage: NSMutableAttributedString) -> Bool {
        guard range.location < textStorage.length else { return false }
        let existing = textStorage.attributes(at: range.location, effectiveRange: nil)

        // Check font (set by most token types, affects layout)
        if let desiredFont = desired[.font] as? PlatformFont {
            guard let existingFont = existing[.font] as? PlatformFont,
                  existingFont == desiredFont else { return false }
        }

        // Check foreground color (set by every token type)
        if let desiredColor = desired[.foregroundColor] as? PlatformColor {
            guard let existingColor = existing[.foregroundColor] as? PlatformColor,
                  existingColor.isEqual(desiredColor) else { return false }
        }

        return true
    }

    /// Reset only visual attributes (color, decorations, and selectively font),
    /// preserving paragraph styles. Used by the debounced path to avoid geometry
    /// changes that cause scroll jumps.
    ///
    /// Key insight: ANY `addAttribute`/`removeAttribute` call marks the affected
    /// runs as "edited", triggering TextKit 2 layout fragment invalidation — even
    /// for non-geometry attributes like color. By enumerating and only touching
    /// runs whose values actually differ, we minimize invalidation and prevent
    /// visible reflow during debounced re-highlighting.
    private func resetVisualAttributes(in range: NSRange, textStorage: NSMutableAttributedString) {
        let baseFont = font(ofSize: baseFontSize, weight: .regular)
        let baseColor = style.textColor

        // Only reset .font on runs that differ
        textStorage.enumerateAttribute(.font, in: range, options: []) { value, attrRange, _ in
            if let existing = value as? PlatformFont, existing != baseFont {
                textStorage.addAttribute(.font, value: baseFont, range: attrRange)
            }
        }

        // Only reset .foregroundColor on runs that differ from the body color.
        textStorage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, attrRange, _ in
            if let existing = value as? PlatformColor, !existing.isEqual(baseColor) {
                textStorage.addAttribute(.foregroundColor, value: baseColor, range: attrRange)
            }
        }

        // Fix paragraph styles on runs that lack our custom spacing (e.g. new lines
        // inherit NSParagraphStyle.default from typing attributes). Only touch runs
        // where lineSpacing differs to avoid unnecessary layout fragment invalidation.
        let baseParagraphStyle = indentedParagraphStyle(headIndent: 0)
        textStorage.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, attrRange, _ in
            let existing = value as? NSParagraphStyle ?? NSParagraphStyle.default
            // Block spacing is reconciled after styling. Resetting it here would
            // invalidate unchanged code-block boundaries on every keystroke.
            if existing.lineSpacing != self.lineSpacing {
                textStorage.addAttribute(.paragraphStyle, value: baseParagraphStyle, range: attrRange)
            }
        }

        // Only remove decorations where they actually exist
        textStorage.enumerateAttribute(.backgroundColor, in: range, options: []) { value, attrRange, _ in
            if value != nil {
                textStorage.removeAttribute(.backgroundColor, range: attrRange)
            }
        }
        textStorage.enumerateAttribute(.underlineStyle, in: range, options: []) { value, attrRange, _ in
            if value != nil {
                textStorage.removeAttribute(.underlineStyle, range: attrRange)
            }
        }
        textStorage.enumerateAttribute(.strikethroughStyle, in: range, options: []) { value, attrRange, _ in
            if value != nil {
                textStorage.removeAttribute(.strikethroughStyle, range: attrRange)
                textStorage.removeAttribute(.strikethroughColor, range: attrRange)
            }
        }
    }

    /// The attributes a full pass resets its working range to before styling tokens.
    func baseAttributes(in pass: inout StylingPass) -> [NSAttributedString.Key: Any] {
        // Create paragraph style with spacing and explicit zero indentation
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = self.lineSpacing
        paragraphStyle.paragraphSpacing = self.paragraphSpacing
        paragraphStyle.firstLineHeadIndent = 0
        paragraphStyle.headIndent = 0

        return [
            .font: pass.font(ofSize: baseFontSize, weight: .regular),
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraphStyle
        ]
    }

    /// The writes `apply` makes for one token, in order: the token's own
    /// `attributes` over its range, then `prefix`, then `trailing`. Every write
    /// adds attributes (`addAttributes(_:range:)`); none reads the storage.
    struct TokenAttributeWrites {
        typealias Write = (range: NSRange, attributes: [NSAttributedString.Key: Any])

        /// Over the token's range; empty when the token adds nothing of its own.
        var attributes: [NSAttributedString.Key: Any] = [:]
        /// A raw quote's dimmed `>` prefix. Made after `attributes`, whose color
        /// would otherwise cover it, and checked on its own by the debounced
        /// path, so it lands even for a skipped token.
        var prefix: Write?
        /// Dimmed table pipes and checked-task text.
        var trailing: [Write] = []
    }

    /// Per-call state for one styling pass: values every token reads but none
    /// changes. Attribute edits never change the characters, so `text` is read
    /// once. Creating a font by name runs a font-descriptor match each time, and
    /// every token asks for one of a handful, so fonts are made once per pass.
    struct StylingPass {
        let text: NSString
        let charWidth: CGFloat
        let family: FontFamily
        let monospaceFamily: FontFamily
        private var fonts: [FontRequest: PlatformFont] = [:]
        private var prefixWidths: [PrefixRequest: CGFloat] = [:]

        private struct PrefixRequest: Hashable {
            let prefix: String
            let font: PlatformFont
        }

        private struct FontRequest: Hashable {
            let size: CGFloat
            let weight: CGFloat
            let family: FontFamily
            /// Symbolic traits added to the family's face; 0 for none.
            let traits: UInt32
        }

        init(text: NSString, charWidth: CGFloat, family: FontFamily, monospaceFamily: FontFamily? = nil) {
            self.text = text
            self.charWidth = charWidth
            self.family = family
            if let monospaceFamily, monospaceFamily.isMonospaced {
                self.monospaceFamily = monospaceFamily
            } else {
                self.monospaceFamily = family.isMonospaced ? family : .sfMono
            }
        }

        /// Where the text after a list marker starts, so wrapped lines can start there
        /// too. `font` is the one the marker shows in. Characters of a monospaced
        /// family share one width; a proportional marker or a tab has to be measured.
        mutating func prefixWidth(of range: NSRange, font: PlatformFont) -> CGFloat {
            let prefix = text.substring(with: range)
            if family.isMonospaced, !prefix.contains("\t") { return CGFloat(range.length) * charWidth }
            let request = PrefixRequest(prefix: prefix, font: font)
            if let width = prefixWidths[request] { return width }
            let width = (prefix as NSString).size(withAttributes: [.font: font]).width
            prefixWidths[request] = width
            return width
        }

        /// `monoFont(ofSize:weight:family:)` in the pass's family.
        mutating func font(ofSize size: CGFloat, weight: PlatformFont.Weight = .regular) -> PlatformFont {
            font(ofSize: size, weight: weight, family: family)
        }

        /// Code is always monospaced: when the body family is proportional,
        /// code spans and blocks fall back to the configured monospace family.
        mutating func codeFont(ofSize size: CGFloat, weight: PlatformFont.Weight = .regular) -> PlatformFont {
            font(ofSize: size, weight: weight, family: family.isMonospaced ? family : monospaceFamily)
        }

        /// Frontmatter is always formatted in the configured monospace family.
        mutating func frontmatterFont(ofSize size: CGFloat, weight: PlatformFont.Weight = .regular) -> PlatformFont {
            font(ofSize: size, weight: weight, family: monospaceFamily)
        }

        /// The pass family's face at `size` and `weight` with `traits` added.
        mutating func font(ofSize size: CGFloat, weight: PlatformFont.Weight, adding traits: PlatformFontDescriptor.SymbolicTraits) -> PlatformFont {
            let request = FontRequest(size: size, weight: weight.rawValue, family: family, traits: traits.rawValue)
            if let font = fonts[request] { return font }
            let font = platformFont(from: self.font(ofSize: size, weight: weight), withTraits: traits, size: size)
            fonts[request] = font
            return font
        }

        private mutating func font(ofSize size: CGFloat, weight: PlatformFont.Weight, family: FontFamily) -> PlatformFont {
            let request = FontRequest(size: size, weight: weight.rawValue, family: family, traits: 0)
            if let font = fonts[request] { return font }
            let font = monoFont(ofSize: size, weight: weight, family: family)
            fonts[request] = font
            return font
        }
    }

    /// A styling pass over `string`'s current characters.
    func makePass(for string: NSAttributedString) -> StylingPass {
        StylingPass(text: string.string as NSString, charWidth: monoCharWidth, family: fontFamily, monospaceFamily: effectiveMonospaceFontFamily)
    }

    /// The writes `apply` makes for `token`, by its kind and the pass settings.
    /// - Parameter headingLevel: The level of the heading containing `token`
    ///   (`HeadingIndex.level(enclosing:)`), or nil outside headings. Inline
    ///   styles there keep the heading's size, and emphasis its colour and weight.
    func attributeWrites(for token: Token, in pass: inout StylingPass, varyFontSizes: Bool, largerHeadings: Bool, skipGeometryAttributes: Bool = false, plainGeometry: Bool = false,
                         headingLevel: Int? = nil) -> TokenAttributeWrites {
        var writes = TokenAttributeWrites()
        var attributes: [NSAttributedString.Key: Any] = [:]
        let textSize = headingLevel.map { largerHeadings ? headingSize($0) : baseFontSize } ?? baseFontSize

        switch token.kind {
        case .h1, .h2, .h3, .h4, .h5, .h6:
            let level = token.kind.headingLevel
            let size = largerHeadings ? headingSize(level) : baseFontSize
            attributes[.font] = pass.font(ofSize: size, weight: .bold)
            attributes[.foregroundColor] = style.headingColor(for: level)

        case .bold:
            // A heading is already bold: bold inside one keeps the heading's look.
            attributes[.font] = pass.font(ofSize: textSize, weight: .bold)
            attributes[.foregroundColor] = headingLevel.map { style.headingColor(for: $0) } ?? style.emphasisColor

        case .italic:
            // Inside a heading, italic adds to the heading's bold weight. The
            // traits replace the face's own, so bold is named with italic.
            let inHeading = headingLevel != nil
            var italicTraits: PlatformFontDescriptor.SymbolicTraits = inHeading ? [Traits.bold, Traits.italic] : [Traits.italic]
            if fontFamily.isMonospaced { italicTraits.insert(Traits.monoSpace) }
            attributes[.font] = pass.font(ofSize: textSize, weight: inHeading ? .bold : .regular, adding: italicTraits)
            attributes[.foregroundColor] = headingLevel.map { style.headingColor(for: $0) } ?? style.emphasisColor

        case .boldItalic:
            let boldItalicTraits: PlatformFontDescriptor.SymbolicTraits = !fontFamily.isMonospaced
                ? [Traits.bold, Traits.italic]
                : [Traits.monoSpace, Traits.bold, Traits.italic]
            attributes[.font] = pass.font(ofSize: textSize, weight: .bold, adding: boldItalicTraits)
            attributes[.foregroundColor] = headingLevel.map { style.headingColor(for: $0) } ?? style.emphasisColor

        case .codeInline, .codeBlock:
            // Code keeps its scale relative to the text around it, a heading's included.
            attributes[.font] = pass.codeFont(ofSize: (token.kind == .codeInline ? textSize : baseFontSize) * HighlightStyler.codeFontScale)
            attributes[.foregroundColor] = style.codeColor
            // Fenced blocks draw their background as a single panel.
            if token.kind == .codeInline {
                attributes[.backgroundColor] = style.codeBackgroundColor
            }

        case .list:
            attributes[.foregroundColor] = isOrderedListMarker(in: token.range, text: pass.text)
                ? style.orderedListMarkerColor : style.listMarkerColor
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .semibold)

        case .blockquote:
            attributes[.foregroundColor] = style.blockquoteColor
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .regular)

        case .link, .wikiLink:
            attributes[.foregroundColor] = style.linkColor
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue

        case .taskUnchecked:
            attributes[.foregroundColor] = Colors.secondaryLabel
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .regular)

        case .taskChecked:
            attributes[.foregroundColor] = style.completedTaskColor
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .semibold)

        case .horizontalRule:
            attributes[.foregroundColor] = Colors.separator
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .thin)

        case .strikethrough:
            attributes[.foregroundColor] = Colors.secondaryLabel
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue

        case .autoLink:
            attributes[.foregroundColor] = style.linkColor
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue

        case .image:
            attributes[.foregroundColor] = style.imageColor

        case .tableHeader:
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .semibold)
            attributes[.foregroundColor] = style.textColor
            if varyFontSizes, !gridTableRanges.intersects(token.range) {
                attributes[.backgroundColor] = style.headingColor.withAlphaComponent(style.tableHeaderTintAlpha)
            }

        case .tableSeparator:
            attributes[.foregroundColor] = Colors.tertiaryLabel
            attributes[.font] = pass.font(ofSize: baseFontSize, weight: .thin)

        case .tableRow:
            // Inherits base attributes (regular weight, label color) set by the reset
            break

        case .footnoteReference, .footnoteDefinition:
            attributes[.foregroundColor] = style.linkColor

        case .frontmatter:
            // Metadata, not content: dim the whole block (delimiters included)
            attributes[.foregroundColor] = Colors.tertiaryLabel
            attributes[.font] = pass.frontmatterFont(ofSize: baseFontSize, weight: .regular)
        }

        // Apply paragraph indentation so wrapped lines align past markers.
        // Skipped when skipGeometryAttributes is true (debounced re-highlight path):
        // paragraph styles are geometry-affecting — they change line height and
        // wrapping, which invalidates TextKit 2 layout fragments and recomputes
        // content size, triggering compensating scrolls. NSTextStorage already
        // preserves and shifts paragraph styles correctly through text edits,
        // so they remain accurate without reapplication on the debounced path.
        if !skipGeometryAttributes {
            func listPrefixWidth() -> CGFloat {
                pass.prefixWidth(of: token.range, font: attributes[.font] as? PlatformFont ?? pass.font(ofSize: baseFontSize))
            }
            if varyFontSizes {
                // Render mode: indentation for wrapped text
                switch token.kind {
                case .blockquote:
                    // Raw editing block: no bar indent — `>` prefixes stay column-aligned.
                    guard !plainGeometry else { break }
                    // One baseFontSize unit per nesting level: each level's bar
                    // (baseFontSize × 0.25 wide) sits at its level boundary and the
                    // text starts one unit past the last bar, mirroring the `> `
                    // prefix rhythm of Text/Highlight mode. Geometry is mirrored
                    // in the text views' repositionBlockquoteBars.
                    let barIndent = baseFontSize * CGFloat(max(1, token.nestingLevel))
                    attributes[.paragraphStyle] = indentedParagraphStyle(
                        headIndent: barIndent,
                        firstLineIndent: barIndent
                    )
                case .list, .taskUnchecked, .taskChecked:
                    // Raw lines keep this indent; `RenderedListLayout` replaces the others'.
                    attributes[.paragraphStyle] = indentedParagraphStyle(headIndent: listPrefixWidth())
                default: break
                }
            } else {
                // Highlight mode: indent past list/blockquote markers
                switch token.kind {
                case .list, .taskUnchecked, .taskChecked:
                    attributes[.paragraphStyle] = indentedParagraphStyle(headIndent: listPrefixWidth())

                case .blockquote:
                    // This branch runs whenever `varyFontSizes` is false — that's
                    // true Highlight mode, but ALSO Render mode with the
                    // `headerSizes` setting off (MarkdownRenderer passes
                    // `varyFontSizes: headerSizes`). The two cases need different
                    // geometry: Highlight mode (and the Render-mode raw editing
                    // block) still has the literal `> ` markers in the text, so
                    // indenting wrapped lines past their width is correct and no
                    // `firstLineHeadIndent` is needed — the markers themselves
                    // occupy that space on the first line. Render mode's
                    // non-editing text has already had `> ` stripped by
                    // SyntaxStripper, so with no `firstLineHeadIndent` the first
                    // character rendered flush at column 0 — directly under the
                    // depth-indexed blockquote bar drawn by
                    // repositionBlockquoteBars(), clipping through it. Detecting
                    // which case we're in from the text itself (rather than
                    // threading a mode flag through here) keeps this self-
                    // contained: if the `>` marker isn't actually there, fall
                    // back to the same bar-matching geometry the varyFontSizes
                    // branch above uses.
                    if hasLiteralQuoteMarker(token, in: pass.text) {
                        let prefixLen = token.prefixLength
                        if prefixLen > 0 {
                            let indent = CGFloat(prefixLen) * pass.charWidth
                            attributes[.paragraphStyle] = indentedParagraphStyle(headIndent: indent)
                        }
                    } else {
                        // Mirrors the varyFontSizes branch's `barIndent` formula
                        // exactly, so the gap after the bar is identical whether
                        // or not heading sizes vary.
                        let barIndent = baseFontSize * CGFloat(max(1, token.nestingLevel))
                        attributes[.paragraphStyle] = indentedParagraphStyle(
                            headIndent: barIndent,
                            firstLineIndent: barIndent
                        )
                    }

                default: break
                }
            }
        }

        writes.attributes = attributes

        // Dim a raw quote's `>` prefix wherever the markers show: Highlight
        // mode and Render mode's raw editing block, whatever the geometry.
        if token.kind == .blockquote, token.prefixLength > 0, hasLiteralQuoteMarker(token, in: pass.text) {
            let prefixRange = NSRange(location: token.range.location, length: min(token.prefixLength, token.range.length))
            writes.prefix = (prefixRange, [.foregroundColor: Colors.label.withAlphaComponent(style.blockquotePrefixDimAlpha)])
        }

        // Dim pipe characters in table rows so they recede visually
        if token.kind == .tableHeader || token.kind == .tableSeparator || token.kind == .tableRow,
           !gridTableRanges.intersects(token.range) {
            writes.trailing = pipeRanges(in: token.range, of: pass.text).map { ($0, [.foregroundColor: Colors.tertiaryLabel]) }
        }

        // Dim the text content after a checked task prefix
        if token.kind == .taskChecked, let contentRange = textRange(afterTaskToken: token, in: pass.text) {
            writes.trailing = [(contentRange, checkedTaskTextAttributes)]
        }
        return writes
    }

    /// The headings among a pass's tokens, to find the one containing an
    /// inline token. Headings are single lines, so at most one contains it.
    struct HeadingIndex {
        private let headings: [(range: NSRange, level: Int)]

        init(_ tokens: [Token]) {
            headings = tokens.compactMap { token in
                token.kind.isHeading && token.range.location != NSNotFound ? (token.range, token.kind.headingLevel) : nil
            }.sorted { $0.range.location < $1.range.location }
        }

        /// The level of the heading containing `token`, for the inline kinds
        /// whose styling a heading changes; nil otherwise.
        func level(enclosing token: Token) -> Int? {
            switch token.kind {
            case .bold, .italic, .boldItalic, .codeInline: break
            default: return nil
            }
            guard !headings.isEmpty else { return nil }
            // The last heading starting at or before the token.
            var low = 0, high = headings.count
            while low < high {
                let mid = (low + high) / 2
                if headings[mid].range.location <= token.range.location { low = mid + 1 } else { high = mid }
            }
            guard low > 0 else { return nil }
            let heading = headings[low - 1]
            return NSMaxRange(token.range) <= NSMaxRange(heading.range) ? heading.level : nil
        }
    }

    /// Whether a quote token starts at a literal `>`: true in Highlight mode and
    /// Render mode's raw editing block, false once SyntaxStripper removed the markers.
    private func hasLiteralQuoteMarker(_ token: Token, in ns: NSString) -> Bool {
        token.range.location < ns.length && ns.character(at: token.range.location) == UniChar(UnicodeScalar(">").value)
    }

    private func isOrderedListMarker(in range: NSRange, text: NSString) -> Bool {
        // The marker range ends with horizontal whitespace in source and rendered text.
        for index in (range.location..<NSMaxRange(range)).reversed() {
            switch text.character(at: index) {
            case 0x20, 0x09: continue // space, tab
            case 0x2E, 0x29: return true // . or )
            default: return false
            }
        }
        return false
    }

    /// Every `|` in `range`: table rows dim them to tertiaryLabel so column
    /// dividers recede visually while the cell content stays prominent.
    private func pipeRanges(in range: NSRange, of ns: NSString) -> [NSRange] {
        var pipes: [NSRange] = []
        var searchRange = range
        while searchRange.length > 0 {
            let found = ns.range(of: "|", options: [], range: searchRange)
            guard found.location != NSNotFound, NSMaxRange(found) <= NSMaxRange(range) else { break }
            pipes.append(found)
            let next = NSMaxRange(found)
            guard next < NSMaxRange(range) else { break }
            searchRange = NSRange(location: next, length: NSMaxRange(range) - next)
        }
        return pipes
    }

    /// Dim color and strikethrough for the text after a checked task's prefix.
    private var checkedTaskTextAttributes: [NSAttributedString.Key: Any] {
        [.foregroundColor: Colors.secondaryLabel,
         .strikethroughStyle: NSUnderlineStyle.single.rawValue,
         .strikethroughColor: Colors.secondaryLabel]
    }

    /// The text following a task token to the end of its line, or nil when empty.
    private func textRange(afterTaskToken token: Token, in ns: NSString) -> NSRange? {
        let tokenEnd = token.range.location + token.range.length
        guard tokenEnd < ns.length else { return nil }

        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                        for: NSRange(location: token.range.location, length: 0))

        let textLength = contentsEnd - tokenEnd
        guard textLength > 0 else { return nil }
        return NSRange(location: tokenEnd, length: textLength)
    }

    /// Apply dim color and strikethrough to text following a checked task token to end of line.
    private func dimTextAfterToken(_ token: Token, in textStorage: NSMutableAttributedString) {
        guard let contentRange = textRange(afterTaskToken: token, in: textStorage.string as NSString) else { return }
        textStorage.addAttribute(.foregroundColor, value: Colors.secondaryLabel,
                                 range: contentRange)
        textStorage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                 range: contentRange)
        textStorage.addAttribute(.strikethroughColor, value: Colors.secondaryLabel,
                                 range: contentRange)
    }
}

// MARK: - Attribute Write Log

/// Attribute writes recorded in call order and made afterwards, front to back.
///
/// Tokens arrive grouped by kind, so writing each straight into a long
/// attributed string splits a run in the middle of its run array, and every
/// split shifts the rest of the array: O(tokens × runs). The log first makes
/// the reset (one run), then gives every segment between write boundaries, in
/// location order, the recorded writes covering it merged in call order, so
/// each character gets, key by key, the value of the last write covering it,
/// exactly as writing in call order would, while each split lands at the end
/// of the runs written so far. Attribute runs coalesce equal neighbours, so
/// the result has the same runs too.
nonisolated struct AttributeWriteLog {
    typealias Attributes = [NSAttributedString.Key: Any]

    /// The first write, replacing every attribute in its range (`setAttributes`).
    private let reset: (range: NSRange, attributes: Attributes)
    private var ranges: [NSRange] = []
    private var attributes: [Attributes] = []

    /// A log whose first write replaces every attribute in `range` with
    /// `base`, as `setAttributes(_:range:)` does.
    init(replacingAttributesIn range: NSRange, with base: Attributes) {
        reset = (range, base)
    }

    /// Records `addAttributes(attributes, range: range)`.
    mutating func add(_ attributes: Attributes, range: NSRange) {
        ranges.append(range)
        self.attributes.append(attributes)
    }

    /// The log's `.paragraphStyle` writes alone: written to a string with the
    /// same text, they leave the paragraph styles this log leaves.
    func paragraphStyleWrites() -> AttributeWriteLog {
        var log = AttributeWriteLog(replacingAttributesIn: reset.range,
                                    with: reset.attributes.filter { $0.key == .paragraphStyle })
        for (range, attributes) in zip(ranges, attributes) {
            if let style = attributes[.paragraphStyle] { log.add([.paragraphStyle: style], range: range) }
        }
        return log
    }

    /// Makes the recorded writes on `string`.
    func write(to string: NSMutableAttributedString) {
        string.setAttributes(reset.attributes, range: reset.range)

        // A zero-length write changes no characters, but a text storage still
        // counts its location as edited, so make it as recorded.
        var writes: [Int] = []
        writes.reserveCapacity(ranges.count)
        for index in ranges.indices {
            if ranges[index].length > 0 {
                writes.append(index)
            } else {
                string.addAttributes(attributes[index], range: ranges[index])
            }
        }
        let byStart = writes.sorted { (ranges[$0].location, $0) < (ranges[$1].location, $1) }
        let byEnd = writes.sorted { (NSMaxRange(ranges[$0]), $0) < (NSMaxRange(ranges[$1]), $1) }

        // Sweep the write boundaries. `covering` holds the writes covering the
        // current segment in call order, so later ones win when merged.
        var covering: [Int] = []
        var nextStart = 0, nextEnd = 0
        var position = 0
        while nextEnd < byEnd.count {
            let end = NSMaxRange(ranges[byEnd[nextEnd]])
            let boundary = nextStart < byStart.count ? min(ranges[byStart[nextStart]].location, end) : end
            if boundary > position, !covering.isEmpty {
                var merged = attributes[covering[0]]
                for write in covering.dropFirst() {
                    merged.merge(attributes[write]) { _, later in later }
                }
                string.addAttributes(merged, range: NSRange(location: position, length: boundary - position))
            }
            position = boundary
            while nextEnd < byEnd.count, NSMaxRange(ranges[byEnd[nextEnd]]) == boundary {
                covering.remove(at: covering.firstIndex(of: byEnd[nextEnd])!)
                nextEnd += 1
            }
            while nextStart < byStart.count, ranges[byStart[nextStart]].location == boundary {
                let write = byStart[nextStart]
                covering.insert(write, at: covering.lastIndex { $0 < write }.map { $0 + 1 } ?? 0)
                nextStart += 1
            }
        }
    }
}
