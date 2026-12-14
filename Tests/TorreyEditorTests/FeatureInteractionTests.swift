//
//  FeatureInteractionTests.swift
//  TorreyEditorTests
//
//  Where collapsible frontmatter, line-scoped Render list syntax and the Torrey
//  theme meet photos, embeds and link styling.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class FeatureInteractionTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private func editor(_ source: String, frontmatter: FrontmatterPresentation, showSyntax: Bool = false,
                        wikiLinks: Bool = false, images: ImagePresentation = .compact) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.recognizesObsidianEmbeds = true
        controller.recognizesWikiLinks = wikiLinks
        controller.imagesEnabled = true
        controller.imageProvider = { _ in NSImage(size: NSSize(width: 40, height: 20)) }
        controller.frontmatterPresentation = frontmatter
        controller.imagePresentation = images
        controller.imageReferenceAllowed = { _ in true }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(a.utf16.elementsEqual(b.utf16), "\(a.debugDescription) != \(b.debugDescription) \(message)", file: file, line: line)
    }

    private let header = "---\nphoto: ![[a.png]]\n---\n"

    // A metadata line that looks like an embed is never an image; the photo right
    // after the header is standalone and drawn as one, with either header presentation.
    func testEmbedInFrontmatterIsTextAndThePhotoAfterItIsAPhoto() {
        let source = header + "![[b.png]]\n\nText"
        for presentation in [FrontmatterPresentation.collapsed, .expanded] {
            let (controller, window) = editor(source, frontmatter: presentation)
            defer { controller.finishEditingSession(); window.close() }
            let shown = controller.listsEditor.string
            XCTAssertFalse(shown.contains("b.png"), "\(presentation): \(shown.debugDescription)")
            XCTAssertEqual(shown.components(separatedBy: "\u{FFFC}").count, 2, "\(presentation): one photo")
            XCTAssertTrue(shown.hasSuffix("Text"))
            XCTAssertEqual(presentation == .expanded, shown.contains("![[a.png]]"), "\(presentation)")
            XCTAssertTrue(MarkdownImageParser.ParsedSource(source, skipping: (source as NSString).lineRange(for: NSRange(location: 0, length: header.utf16.count - 1)))
                .references(recognizesFrontmatter: false, recognizesObsidianEmbeds: true).map(\.destination) == ["b.png"])
        }
    }

    // Tag chips in an expanded header, with a photo right after it: renaming, adding
    // and removing a chip change only the tags line, and the photo keeps its bytes.
    func testEditingTagChipsBesideAPhotoChangesOnlyTheTagsLine() throws {
        let body = "![[b.png]]\n\nText"
        let source = "---\ntags: [sample, markdown]\n---\n" + body
        let (controller, window) = editor(source, frontmatter: .expanded, showSyntax: true)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        controller.goToSourceLocation(source.utf16.count)
        XCTAssertEqual(view.frontmatterTagRanges.count, 2)
        XCTAssertFalse(view.string.contains("b.png"))
        let edits: [(String, String, String)] = [
            ("sample", "café", "[café, markdown]"),       // rename
            ("]", ", new]", "[sample, markdown, new]"),   // add
            (", markdown", "", "[sample]"),               // remove
        ]
        for (target, replacement, tags) in edits {
            let range = (source as NSString).range(of: target)
            controller.goToSourceLocation(range.location)
            XCTAssertTrue(view.frontmatterTagRanges.isEmpty, "the tags line shows as text while edited")
            view.setSelectedRange(range)  // expanded metadata: rendered and source offsets coincide
            view.insertText(replacement, replacementRange: range)
            same(controller.text, "---\ntags: \(tags)\n---\n" + body, target)
            XCTAssertFalse(view.string.contains("b.png"), target)
            try XCTUnwrap(view.undoManager).undo()
            same(controller.text, source, "undo \(target)")
        }
        controller.goToSourceLocation(source.utf16.count)
        XCTAssertEqual(view.frontmatterTagRanges.count, 2)
    }

    // Deleting one caption character under a photo right after a header deletes exactly
    // that character; the raw active block never crosses the body start. TOML and YAML,
    // collapsed and expanded.
    func testDeletingACaptionCharacterUnderAPhotoAfterAHeaderDeletesThatCharacter() {
        let caption = "![[b.png]]\n*abcdefghijklmnop*"
        let cases: [(String, FrontmatterPresentation)] = [
            ("+++\nkey = 1\n+++\n", .collapsed), ("---\nkey: 1\n---\n", .collapsed),
            ("+++\nkey = 1\n+++\n", .expanded), ("---\nkey: 1\n---\n", .expanded),
        ]
        for (header, presentation) in cases {
            let source = header + caption
            let (controller, window) = editor(source, frontmatter: presentation, showSyntax: true)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let label = "\(header.prefix(3)) \(presentation)"
            view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "a", options: .backwards).location, length: 0))
            let m = (view.string as NSString).range(of: "m", options: .backwards)
            XCTAssertNotEqual(m.location, NSNotFound, label)
            view.setSelectedRange(m)
            view.deleteBackward(nil)
            same(controller.text, header + "![[b.png]]\n*abcdefghijklnop*", label)
            view.undoManager?.undo()
            same(controller.text, source, "undo \(label)")
        }
    }

    // Typing right after an inline photo's attachment in a list item stays in that
    // item's line, directly after the image.
    func testTypingAtAnInlinePhotoBoundaryInAListItemStaysInline() throws {
        let source = "- see ![[x.png]] here\n- b"
        let (controller, window) = editor(source, frontmatter: .source, images: .inline)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let storage = try XCTUnwrap(view.textStorage)
        var attachment: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value != nil { attachment = range.location; stop.pointee = true }
        }
        let at = try XCTUnwrap(attachment, "an attachment shows the inline photo: \(view.string.debugDescription)")
        view.setSelectedRange(NSRange(location: at + 1, length: 0))
        view.insertText("!", replacementRange: view.selectedRange())
        same(controller.text, "- see ![[x.png]]! here\n- b")
    }

    // Typing beside an image shown as written in a list item, with line-scoped syntax,
    // stays in that item's line.
    func testTypingBesideAPhotoInAListItemStaysInline() {
        let source = "- see ![[x.png]] here\n- b"
        let (controller, window) = editor(source, frontmatter: .source, showSyntax: true, images: .source)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let here = (view.string as NSString).range(of: "here")
        XCTAssertNotEqual(here.location, NSNotFound, view.string)
        view.setSelectedRange(NSRange(location: NSMaxRange(here), length: 0))
        view.insertText("!", replacementRange: view.selectedRange())
        same(controller.text, "- see ![[x.png]] here!\n- b")
    }

    // Render reordering still moves a caption with its photo as one row; Lists
    // rows (one per paragraph line) are a separate document and unchanged.
    func testCaptionAndPhotoStayOneReorderRowBesideListsRows() throws {
        let source = "A\n\n![[a.png]]\n*One*\n\nB"
        let document = ParagraphReorderDocument(source, recognizesFrontmatter: false, recognizesObsidianEmbeds: true)
        XCTAssertEqual(document.ranges.map { (source as NSString).substring(with: $0) }, ["A", "![[a.png]]\n*One*", "B"])
        let moved = try XCTUnwrap(document.moving(1, before: nil))
        XCTAssertEqual(moved.text, "A\n\nB\n\n![[a.png]]\n*One*")

        let lists = MarkdownListDocument("Line one\nLine two\n\n![[a.png]]\n*One*")
        XCTAssertEqual(lists.rows.count, 4, "each paragraph line is its own Lists row")
    }

    func testInitialThemeAndExplicitDefaultReachAllEditorLayers() {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        defer { controller.finishEditingSession() }
        XCTAssertEqual(controller.markdownTheme, .torrey)
        XCTAssertTrue(controller.styler.style is TorreyMarkdownStyle)
        XCTAssertTrue(controller.renderer.style is TorreyMarkdownStyle)
        XCTAssertTrue(controller.listsEditor.markdownStyle is TorreyMarkdownStyle)

        controller.markdownTheme = .default
        XCTAssertTrue(controller.styler.style is DefaultMarkdownStyle)
        XCTAssertTrue(controller.renderer.style is DefaultMarkdownStyle)
        XCTAssertTrue(controller.listsEditor.markdownStyle is DefaultMarkdownStyle)
    }

    // The theme and the link settings each recompute the text view's link
    // attributes from both; neither restores a cached copy over the other.
    func testThemeAndLinkSettingsComposeTheTextViewsLinkAttributes() {
        let system = NSTextView().linkTextAttributes
        for wikiLinks in [false, true] {
            let (controller, window) = editor("[link](https://example.test)", frontmatter: .source, wikiLinks: wikiLinks)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            func check(_ label: String) {
                let attributes = view.linkTextAttributes
                if controller.recognizesWikiLinks || controller.linkResolver != nil {
                    XCTAssertNil(attributes?[.foregroundColor], label)
                    XCTAssertNil(attributes?[.underlineStyle], "\(label): per-run dotted underlines win")
                    XCTAssertNotNil(attributes?[.cursor], label)
                } else if controller.markdownTheme == .torrey {
                    XCTAssertNil(attributes?[.foregroundColor], "\(label): the Torrey theme colors links")
                    XCTAssertEqual(attributes?.count, (system?.count ?? 0) - 1, label)
                } else {
                    XCTAssertEqual(attributes?.count, system?.count, label)
                    XCTAssertNotNil(attributes?[.foregroundColor], label)
                }
            }
            check("initial wiki=\(wikiLinks)")
            controller.markdownTheme = .torrey
            check("torrey wiki=\(wikiLinks)")
            controller.linkResolver = nil          // the SwiftUI wrapper does this every update
            check("torrey, resolver cleared wiki=\(wikiLinks)")
            controller.linkResolver = { _ in nil }
            check("torrey, resolver set wiki=\(wikiLinks)")
            controller.markdownTheme = .gitHub
            check("github, resolver set wiki=\(wikiLinks)")
            controller.linkResolver = nil
            check("github, resolver cleared wiki=\(wikiLinks)")
            controller.markdownTheme = .torrey
            controller.recognizesWikiLinks.toggle()
            check("torrey, wiki toggled from \(wikiLinks)")
            controller.markdownTheme = .default
            check("default, wiki toggled from \(wikiLinks)")
        }
    }

    // The Torrey theme dims its own link color for unresolved links, as the others do.
    func testTorreyThemeHasAnUnresolvedLinkColor() {
        let style = TorreyMarkdownStyle()
        XCTAssertEqual(style.unresolvedLinkColor, appearanceColor(style.linkColor, alpha: 0.55))
        XCTAssertNotEqual(style.unresolvedLinkColor, style.linkColor)
    }
}
#endif
