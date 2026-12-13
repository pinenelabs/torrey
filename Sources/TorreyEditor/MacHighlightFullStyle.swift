#if os(macOS)
import AppKit
import Torrey

/// The full Highlight or Text pass that replaces a large document's
/// provisional state (`HighlightProvisionalState`), computed off the main
/// actor from a copy of everything it reads, as `MacListsFullRender` does for Lists.
nonisolated enum MacHighlightFullStyle {
    /// Everything a full Highlight or Text pass reads from the editor.
    struct Request: Sendable {
        /// The provisional state the pass will replace (its source is the one styled).
        let state: HighlightProvisionalState
        /// Text mode's pass (base attributes, then layout) rather than Highlight's.
        let textMode: Bool
        let fontSize: CGFloat
        let fontFamily: FontFamily
        let monospaceFontFamily: FontFamily?
        let monoCharWidth: CGFloat
        let style: any MarkdownStyle
        let lineSpacing: CGFloat
        var paragraphSpacing: CGFloat = 2
        var collapseHeaderSpacingAfterBlankLine = true
        let headerSpacing: CGFloat
        /// Highlight's larger headings.
        let largerHeadings: Bool
        /// The main actor's current drawing appearance when this was taken.
        let appearance: MacListsFullRender.SharedAppearance
        /// The editor's provisional revision when this was taken.
        let revision: Int
        var recognizesFootnotes = false

        /// A styler configured as the editor's.
        func makeStyler() -> HighlightStyler {
            let styler = HighlightStyler()
            styler.baseFontSize = fontSize
            styler.fontFamily = fontFamily
            styler.monospaceFontFamily = monospaceFontFamily
            styler.setPrecomputedMonoCharWidth(monoCharWidth)
            styler.style = style
            styler.lineSpacing = lineSpacing
            styler.paragraphSpacing = paragraphSpacing
            styler.collapseHeaderSpacingAfterBlankLine = collapseHeaderSpacingAfterBlankLine
            styler.headerSpacing = headerSpacing
            return styler
        }

        var styling: HighlightPresentation.Styling {
            textMode ? .text(baseAttributes: MacHighlightFullStyle.textBaseAttributes(fontSize: fontSize, fontFamily: fontFamily,
                                                                                       lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, textColor: style.textColor))
                : .highlight(largerHeadings: largerHeadings)
        }
    }

    /// A finished pass: the exact state it leaves, its styled text, and
    /// where that must replace the storage.
    final class Result {
        let presentation: HighlightPresentation
        /// The full tokenization, in the tokenizer's order.
        let tokens: [Token]
        let styled: NSAttributedString
        /// Whole paragraphs to install (`HighlightProvisionalState.installRanges`); nil for everything.
        let installRanges: [NSRange]?
        let revision: Int

        init(presentation: HighlightPresentation, tokens: [Token], styled: NSAttributedString, installRanges: [NSRange]?, revision: Int) {
            self.presentation = presentation
            self.tokens = tokens
            self.styled = styled
            self.installRanges = installRanges
            self.revision = revision
        }
    }

    /// Text mode's attributes for every character, before layout:
    /// `MacEditorViewController.applyTextMode`'s, which every Text splice uses too.
    static func textBaseAttributes(fontSize: CGFloat, fontFamily: FontFamily, lineSpacing: CGFloat, paragraphSpacing: CGFloat = 2,
                                   textColor: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = paragraphSpacing
        return [
            .font: monoFont(ofSize: fontSize, family: fontFamily),
            .foregroundColor: textColor,
            .paragraphStyle: paragraphStyle
        ]
    }

    /// Tokenizes and styles `request`'s source in full, as the editor's full
    /// pass does, on a plain attributed string (which never fixes attributes
    /// lazily, so it reads back exactly what was written), in the main
    /// actor's appearance.
    @concurrent static func style(_ request: Request) async -> sending Result {
        var result: Result?
        request.appearance.value.performAsCurrentDrawingAppearance {
            let source = request.state.source
            let tokenizer = HighlightTokenizer(
                recognizesWikiLinks: request.state.recognizesWikiLinks,
                recognizesObsidianEmbeds: request.state.recognizesObsidianEmbeds, recognizesFootnotes: request.recognizesFootnotes
            )
            let (presentation, tokens) = HighlightPresentation.tokenizing(source, with: tokenizer,
                                                                         recognizesFrontmatter: request.state.recognizesFrontmatter)
            let styler = request.makeStyler()
            let styled: NSMutableAttributedString
            switch request.styling {
            case .highlight(let largerHeadings):
                styled = NSMutableAttributedString(string: source)
                styler.apply(tokens, to: styled, largerHeadings: largerHeadings)
            case .text(let baseAttributes):
                styled = NSMutableAttributedString(string: source, attributes: baseAttributes)
                styler.applyLayout(tokens, to: styled)
                styled.fixAttributes(in: NSRange(location: 0, length: styled.length))
            }
            result = Result(presentation: presentation, tokens: tokens, styled: styled,
                            installRanges: request.state.installRanges(fullTokens: tokens), revision: request.revision)
        }
        return result!
    }
}
#endif
