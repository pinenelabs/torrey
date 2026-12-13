#if os(macOS)
import AppKit
import Torrey

/// The full Lists render that replaces a provisional state, computed off the
/// main actor from a copy of everything it reads.
///
/// It runs in two steps around a short main-actor hop: rendering, then
/// compacting into rows. Between them the main actor converts the render's
/// fonts to the row size, since `NSFontManager` is not documented as safe
/// to use from other threads.
nonisolated enum MacListsFullRender {
    /// Everything a full Lists render reads from the editor.
    struct Request: Sendable {
        let source: String
        let document: MarkdownListDocument
        /// The raw row's source range, if any.
        let rawBlock: NSRange?
        let fontSize: CGFloat
        let fontFamily: FontFamily
        let monospaceFontFamily: FontFamily?
        let monoCharWidth: CGFloat
        let style: any MarkdownStyle
        let lineSpacing: CGFloat
        var paragraphSpacing: CGFloat = 2
        var collapseHeaderSpacingAfterBlankLine = true
        let headerSpacing: CGFloat
        let headerSizes: Bool
        let flowParagraphs: Bool
        let recognizesFrontmatter: Bool
        let recognizesWikiLinks: Bool
        let recognizesObsidianEmbeds: Bool
        let linkResolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)?
        let imageRendering: MarkdownRenderer.ImageRendering
        /// The main actor's current drawing appearance when this was taken.
        let appearance: SharedAppearance
        /// The editor's source revision when this was taken.
        let revision: Int

        /// A renderer configured as the editor's.
        func makeRenderer() -> MarkdownRenderer {
            let renderer = MarkdownRenderer()
            renderer.baseFontSize = fontSize
            renderer.fontFamily = fontFamily
            renderer.monospaceFontFamily = monospaceFontFamily
            renderer.setPrecomputedMonoCharWidth(monoCharWidth)
            renderer.style = style
            renderer.lineSpacing = lineSpacing
            renderer.paragraphSpacing = paragraphSpacing
            renderer.collapseHeaderSpacingAfterBlankLine = collapseHeaderSpacingAfterBlankLine
            renderer.headerSpacing = headerSpacing
            renderer.headerSizes = headerSizes
            renderer.flowParagraphs = flowParagraphs
            renderer.recognizesFrontmatter = recognizesFrontmatter
            renderer.recognizesWikiLinks = recognizesWikiLinks
            renderer.recognizesObsidianEmbeds = recognizesObsidianEmbeds
            renderer.linkResolver = linkResolver
            // As the editor's renderer in Lists mode: tables keep their original display.
            renderer.laysOutTableGrids = false
            // Colors given an alpha resolve against the rendering thread's
            // appearance; pinning the main actor's keeps this render equal to one made there.
            renderer.appearance = appearance.value
            return renderer
        }
    }

    /// An appearance, read-only from either side. An `NSAppearance` is
    /// immutable once made, and the renderer only runs a block in it.
    struct SharedAppearance: @unchecked Sendable {
        let value: NSAppearance
    }

    /// One render in progress, handed between the steps (never shared).
    final class Job {
        let request: Request
        let full: MarkdownRenderer.RenderResult
        /// The fonts `full` uses, which the row style converts on the main actor.
        let fonts: Set<NSFont>
        /// The row style, its fonts converted, set on the main actor.
        var style: MacListsRenderer.RowStyle?

        init(request: Request, full: MarkdownRenderer.RenderResult, fonts: Set<NSFont>) {
            self.request = request
            self.full = full
            self.fonts = fonts
        }
    }

    /// A finished render: the state a full render leaves, and its display.
    final class Result {
        let presentation: MacListsPresentation
        let display: NSAttributedString
        let style: MacListsRenderer.RowStyle
        let revision: Int

        init(presentation: MacListsPresentation, display: NSAttributedString, style: MacListsRenderer.RowStyle, revision: Int) {
            self.presentation = presentation
            self.display = display
            self.style = style
            self.revision = revision
        }
    }

    /// Renders `request` in full, as `MacEditorViewController.reRender` does for Lists.
    @concurrent static func render(_ request: Request) async -> sending Job {
        let renderer = request.makeRenderer()
        let images = request.imageRendering
        let full = renderer.render(request.source, editingBlockRange: request.rawBlock, blockImages: false) { _ in images }
        return Job(request: request, full: full, fonts: MacListsRenderer.fonts(in: full.attributedString))
    }

    /// Compacts `job`'s render into rows with its row style, whose fonts the
    /// main actor has converted, and builds the state it leaves.
    @concurrent static func present(_ job: sending Job) async -> sending Result? {
        guard let style = job.style else { return nil }
        let display = MacListsRenderer.compact(job.full, document: job.request.document, style: style)
        let presentation = MacListsPresentation(source: job.request.source, document: job.request.document, full: job.full,
                                                display: display, rawBlock: job.request.rawBlock,
                                                recognizesFrontmatter: job.request.recognizesFrontmatter,
                                                recognizesObsidianEmbeds: job.request.recognizesObsidianEmbeds)
        return Result(presentation: presentation, display: display.attributedString, style: style, revision: job.request.revision)
    }
}
#endif
