#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Render changes and caret moves applied by window splices leave the
/// controller exactly as the full render every change used to run: storage
/// (attachment-aware, Aqua), selection, caret report, published text, undo
/// state, decorations, task items, photos, the raw block's bookkeeping and the
/// position map's answers. A second controller with
/// `renderSplicesEnabled = false` takes every action too, and the two are
/// compared after each step; the splicing one is also compared with a fresh
/// full render (`renderSpliceMismatch`).
@MainActor final class RenderSpliceControllerTests: XCTestCase {

    /// A splicing editor and a full-render one, in Render.
    static func pair(_ source: String, showsRawBlock: Bool = true, images: Bool = false,
                     configure: @escaping (MacEditorViewController) -> Void = { _ in }) -> LegacyEditorPair {
        let pair = LegacyEditorPair(source, mode: .render, showsRawBlock: showsRawBlock, configure: { controller in
            if images { Self.enableImages(controller) }
            configure(controller)
        }, reference: { $0.renderSplicesEnabled = false })
        pair.compareTypingAttributesByValue = true
        return pair
    }

    /// Photos for `*.png` destinations (one shared image, so both editors
    /// show the same one), markers for remote ones, none for `*.gif`.
    static func enableImages(_ controller: MacEditorViewController) {
        controller.imageDestinationAllowed = { !$0.hasPrefix("http") }
        controller.imageProvider = { $0.hasSuffix(".png") ? Self.photo : nil }
        controller.imagesEnabled = true
    }

    static let photo: NSImage = {
        let image = NSImage(size: NSSize(width: 120, height: 60))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 120, height: 60).fill()
        image.unlockFocus()
        return image
    }()

    func testStableProvidersPreserveShiftedLinksAndPhotos() {
        let source = "[[First]]\n\n![First](a.png)\n\nOne\n\nTwo\n\nWrite here.\n\nThree\n\nFour\n\n![Last](b.png)\n\n[[Last|Alias]]"
        for style in [ImagePresentation.inline, .compact] {
            let pair = Self.pair(source, showsRawBlock: false, images: true) {
                $0.recognizesWikiLinks = true
                $0.imagePresentation = style
                $0.compactImageLabel = { _ in "Photo" }
                $0.linkResolver = { _ in MarkdownResolvedLink(url: URL(string: "doc://resolved")!, isUnresolved: false) }
                $0.renderProviderRevision = .init(links: 1, images: 1, hasResolver: true)
            }
            defer { pair.close() }
            pair.perform(.caret(NSMaxRange((source as NSString).range(of: "Write"))))
            let count = pair.current.renderSpliceCount
            pair.perform(.type(" more"))
            XCTAssertEqual(pair.current.renderSpliceCount, count + 1, "\(pair.current.renderDeclines)")
            XCTAssertEqual(pair.current.renderedImages.count, 2)
            XCTAssertEqual(pair.current.renderedLinks.count, 2)
            XCTAssertEqual(pair.current.renderedLinks, pair.legacy.renderedLinks)
            check(pair, "shifted \(style)")
            pair.perform(.undo)
            check(pair, "undo \(style)")
            pair.perform(.redo)
            check(pair, "redo \(style)")
            // A fallback font may require a full render even with stable callbacks.
            pair.perform(.type(" 🐋"))
            check(pair, "emoji \(style)")

            for editor in [pair.current, pair.legacy] {
                editor.imageDestinationAllowed = { $0 != "b.png" }
                editor.renderProviderRevision = .init(links: 1, images: 2, hasResolver: true)
            }
            XCTAssertFalse(pair.current.renderPresentationIsCurrentForTests)
            pair.perform(.type("x"))
            XCTAssertEqual(pair.current.renderedImages.count, 1)
            check(pair, "authorization changed")
            for editor in [pair.current, pair.legacy] {
                editor.linkResolver = { _ in MarkdownResolvedLink(url: URL(string: "doc://changed")!, isUnresolved: true) }
            }
            let full = pair.current.renderCount
            pair.perform(.type("y"))
            XCTAssertGreaterThan(pair.current.renderCount, full)
            XCTAssertNil(pair.current.renderPresentation)
            check(pair, "unversioned resolver")
        }
    }

    func testCompactPhotosWithoutStableProvidersStillRenderInFull() {
        let pair = Self.pair("Write here.\n\n![Photo](a.png)", showsRawBlock: false, images: true) {
            $0.imagePresentation = .compact
            $0.compactImageLabel = { String($0.sourceRange.location) }
        }
        defer { pair.close() }
        pair.perform(.caret(2))
        let full = pair.current.renderCount
        pair.perform(.type("x"))
        XCTAssertGreaterThan(pair.current.renderCount, full)
        XCTAssertNil(pair.current.renderPresentation)
        check(pair, "position-dependent label")
    }

    func testBodyTypingWithFootnotesAndMetadataEnabled() {
        let source = "---\ntags: [work]\n---\n\n# Title\n\nWrite here today.\n\nA note[^a].\n\n[^a]: More\n\nEnd"
        for style in [FrontmatterPresentation.collapsed, .expanded] {
            let pair = Self.pair(source, showsRawBlock: false, images: true) {
                $0.recognizesFootnotes = true
                $0.frontmatterPresentation = style
            }
            defer { pair.close() }
            pair.perform(.caret(NSMaxRange((source as NSString).range(of: "Write here"))))
            let before = pair.current.renderSpliceCount
            pair.perform(.type(" quickly"))
            XCTAssertEqual(pair.current.renderSpliceCount, before + 1, "\(pair.current.renderDeclines)")
            check(pair, "body with \(style) header")
            pair.perform(.returnKey)
            check(pair, "Return")
            pair.perform(.undo)
            check(pair, "undo Return")
            pair.perform(.caret((pair.current.text as NSString).range(of: "[^a]").location + 2))
            let count = pair.current.renderCount
            pair.perform(.type("b"))
            XCTAssertGreaterThan(pair.current.renderCount, count)
            check(pair, "changed reference")
        }
    }

    func testClickAtLastCodeCharacterKeepsTypingInsideHiddenFence() throws {
        let prefix = "Above\n\n```swift\nlet x = 1\n\nlast 🌲"
        let suffix = "\n```\n\nBelow **here**"
        let pair = Self.pair(prefix + suffix, showsRawBlock: false)
        defer { pair.close() }
        let controller = pair.current
        let view = controller.listsEditor
        let last = try XCTUnwrap(view.string.range(of: "last 🌲"))
        view.setSelectedRange(NSRange(location: NSMaxRange(NSRange(last, in: view.string)), length: 0))
        XCTAssertEqual(controller.sourceInsertionLocation, prefix.utf16.count)
        view.insertText("!", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, prefix + "!" + suffix)
        view.insertNewline(nil)
        view.insertText("2", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, prefix + "!\n2" + suffix)
        XCTAssertFalse(view.string.contains("```"))
        XCTAssertTrue(view.string.contains("Below here"))
        let below = try XCTUnwrap(view.string.range(of: "Below"))
        view.setSelectedRange(NSRange(location: NSMaxRange(NSRange(below, in: view.string)), length: 0))
        view.insertText("?", replacementRange: view.selectedRange())
        XCTAssertEqual(controller.text, prefix + "!\n2\n```\n\nBelow? **here**")
    }

    func testTypingInsideAClosedFenceMatchesFullRender() {
        let source = "Before **here**\n\n```swift\nlet x = 1\n\nreturn x\n```\n\nAfter\n\n- [ ] Task"
        let pair = Self.pair(source, showsRawBlock: false, images: true) {
            $0.recognizesFootnotes = true
            $0.frontmatterPresentation = .collapsed
        }
        defer { pair.close() }
        pair.perform(.caret(NSMaxRange((source as NSString).range(of: "let x = 1"))))
        for action in [LegacyEditorPair.Action.type("2"), .returnKey, .type("print"), .undo, .redo] {
            let count = pair.current.renderSpliceCount
            pair.perform(action)
            XCTAssertEqual(pair.current.renderSpliceCount, count + 1, "\(action) \(pair.current.renderDeclines)")
            check(pair, "fence \(action)")
        }
    }

    func testSpliceMovesNavigationAndGridRanges() {
        let source = "First paragraph\n\n# Topic\n\n[Details](https://example.org)\n\n| Key | Value |\n| --- | --- |\n| a | b |"
        let pair = Self.pair(source)
        defer { pair.close() }
        pair.perform(.caret(4))
        let before = pair.current.renderSpliceCount
        pair.perform(.type(" added"))
        XCTAssertEqual(pair.current.renderSpliceCount, before + 1)
        XCTAssertFalse(pair.current.renderedLinks.isEmpty)
        XCTAssertFalse(pair.current.headingSourceStarts.isEmpty)
        XCTAssertEqual(pair.current.renderedLinks, pair.legacy.renderedLinks)
        XCTAssertEqual(pair.current.headingSourceStarts, pair.legacy.headingSourceStarts)
        XCTAssertEqual(pair.current.listsEditor.tableLayouts.first?.sourceRange.location,
                       (pair.current.text as NSString).range(of: "| Key").location)
        check(pair, "navigation after insertion")
        pair.perform(.undo)
        check(pair, "navigation after undo")
    }

    // MARK: - Random editing

    private static func useStableProviders(_ editor: MacEditorViewController, revision: Int) {
        editor.recognizesWikiLinks = true
        editor.recognizesObsidianEmbeds = true
        editor.imagePresentation = .compact
        editor.linkResolver = { target in
            let page: String
            switch target {
            case .wiki(_, let name, _, _): page = name
            case .standard(let destination): page = destination
            }
            let url = URL(string: "doc://v\(revision)")!.appendingPathComponent(page)
            return MarkdownResolvedLink(url: url, isUnresolved: page == "Missing")
        }
        editor.imageDestinationAllowed = { $0 != "deferred.png" || revision > 1 }
        editor.renderProviderRevision = .init(links: revision, images: revision, hasResolver: true)
    }

    func testStableProvidersChangeDuringComposition() throws {
        let source = "Write here.\n\nOne\n\nTwo\n\n![late](deferred.png)\n\n[[First|Topic]]"
        let pair = Self.pair(source, showsRawBlock: false, images: true) { Self.useStableProviders($0, revision: 1) }
        defer { pair.close() }
        pair.perform(.caret(5))
        for editor in [pair.current, pair.legacy] {
            let view = editor.listsEditor
            XCTAssertTrue(editor.renderedImages.isEmpty)
            view.setMarkedText("e", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            Self.useStableProviders(editor, revision: 2)
            editor.refreshImages()
            editor.refreshLinks()
            XCTAssertTrue(view.hasMarkedText())
            XCTAssertTrue(editor.pendingImageRefresh && editor.pendingLinkRefresh)
            view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        pair.settle()
        let editor = pair.current
        XCTAssertEqual(editor.text, source.replacingOccurrences(of: "Write", with: "Writeé"))
        XCTAssertFalse(editor.pendingImageRefresh || editor.pendingLinkRefresh)
        XCTAssertEqual(editor.renderedImages.count, 1)
        let view = editor.listsEditor
        let range = (view.string as NSString).range(of: "Topic")
        XCTAssertNotEqual(range.location, NSNotFound)
        if range.location != NSNotFound {
            XCTAssertEqual((view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? URL)?.absoluteString,
                           "doc://v2/First")
        }
        check(pair, "committed composition with new providers")
        pair.perform(.undo)
        check(pair, "undo with new providers")
    }

    func testReplacingDocumentDuringCompositionConsumesDeferredRefreshes() {
        let pair = Self.pair("Old text.\n\n[[First]]", showsRawBlock: false, images: true) {
            Self.useStableProviders($0, revision: 1)
        }
        defer { pair.close() }
        let replacement = "Write here.\n\nOne\n\nTwo\n\n![late](deferred.png)\n\n[[Second|Topic]]"
        pair.perform(.caret(3))
        // Both hosts install the same providers. Only the first asks for a
        // refresh before the swap. AppKit can unmark synchronously during the
        // swap, but draining the old request must not add a full render.
        var swapRenders: [Int] = []
        for editor in [pair.current, pair.legacy] {
            let view = editor.listsEditor
            view.setMarkedText("e", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            Self.useStableProviders(editor, revision: 2)
            if editor === pair.current {
                editor.refreshLinks()
                editor.refreshImages()
                XCTAssertTrue(editor.pendingLinkRefresh && editor.pendingImageRefresh)
            }
            let renders = editor.renderCount
            editor.text = replacement
            swapRenders.append(editor.renderCount - renders)
            XCTAssertFalse(editor.pendingLinkRefresh || editor.pendingImageRefresh)
            XCTAssertEqual(editor.renderedImages.count, 1)
            let range = (view.string as NSString).range(of: "Topic")
            XCTAssertNotEqual(range.location, NSNotFound)
            if range.location != NSNotFound {
                let link = view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? URL
                XCTAssertEqual(link?.absoluteString, "doc://v2/Second")
            }
        }
        XCTAssertEqual(swapRenders[0], swapRenders[1])
        pair.settle()
        pair.perform(.caret(5))
        let before = pair.current.renderSpliceCount
        pair.perform(.type(" more"))
        XCTAssertEqual(pair.current.renderSpliceCount, before + 1, "\(pair.current.renderDeclines)")
        XCTAssertEqual(pair.current.text, replacement.replacingOccurrences(of: "Write", with: "Write more"))
        check(pair, "document replaced during composition")
    }

    func testRandomEditingMatchesTheFullPath() {
        checkRandomEditing(stable: false)
    }

    func testRandomEditingWithStableProvidersMatchesTheFullPath() {
        checkRandomEditing(stable: true)
    }

    private func checkRandomEditing(stable: Bool) {
        let rich = "- [[First|First link]]\n- [Other](second)\n\n> [[Missing]]\n\n![Photo](photo.png)\n\n"
            + "| Name | URL |\n| --- | --- |\n| [[First]] | [Details](third) |\n\nWrite here."
        let sources = (stable ? [rich] : []) + EditorStorageSwapTests.corpus + Self.renderCases + Self.unicode
            + [HighlightSpliceControllerTests.taskDocument, LargeMarkdownFixture.document(scale: 0.005)]
        var random = SeededRandom(seed: 0x5E11)
        var steps = 0
        var declines: [String: Int] = [:]
        var splices = 0, moves = 0
        for (index, source) in sources.enumerated() {
            let pair = Self.pair(source, images: stable || index % 3 == 1) {
                if stable { Self.useStableProviders($0, revision: 1) }
            }
            defer { pair.close() }
            let last = index == sources.count - 1
            for step in 0..<(last ? 60 : 22) {
                let action = Self.randomAction(in: pair.current, modes: [.render, .render, .render, .text, .highlight], using: &random)
                pair.perform(action)
                steps += 1
                guard check(pair, "source \(index) step \(step) \(action)") else { return }
            }
            splices += pair.current.renderSpliceCount
            moves += pair.current.renderRawBlockSpliceCount
            for (reason, count) in pair.current.renderDeclines { declines[reason.rawValue, default: 0] += count }
            for (reason, count) in pair.current.renderRawBlockDeclines { declines["move " + reason.rawValue, default: 0] += count }
        }
        print("render random editing: \(steps) steps, \(splices) splices, \(moves) raw-block moves; declines \(declines.sorted { $0.value > $1.value })")
        XCTAssertGreaterThan(steps, 300)
        XCTAssertGreaterThan(splices + moves, steps / 4)
    }

    /// Settings, the raw block's visibility, images and mode switches between splices.
    func testSplicesSurviveSettingsAndModeSwitches() {
        var random = SeededRandom(seed: 0x5E12)
        let source = HighlightSpliceControllerTests.taskDocument + "\n\n" + Self.renderCases[13] + "\n\n"
            + LargeMarkdownFixture.document(scale: 0.003)
        let pair = Self.pair(source, images: true)
        defer { pair.close() }
        for step in 0..<80 {
            let action: LegacyEditorPair.Action = step % 6 == 5
                ? Self.randomSetting(using: &random)
                : Self.randomAction(in: pair.current, modes: [.render, .render, .text, .highlight, .lists], using: &random)
            pair.perform(action)
            guard check(pair, "step \(step) \(action)") else { return }
            if step % 11 == 10, pair.current.purgeTextElementCache() != nil {
                // Purging TextKit's element cache changes nothing else.
                pair.settle()
                XCTAssertTrue(pair.current.renderPresentationIsCurrentForTests || pair.current.renderSpliceMismatch() == nil)
                guard check(pair, "step \(step) purge") else { return }
            }
        }
        let current = pair.current
        print("render settings and switches: \(current.renderSpliceCount) spliced, \(current.renderRawBlockSpliceCount) moves; "
              + "declines \(current.renderDeclines), moves \(current.renderRawBlockDeclines)")
        XCTAssertGreaterThan(current.renderSpliceCount + current.renderRawBlockSpliceCount, 10)
    }

    /// The active block shown without its syntax: caret moves change nothing,
    /// and every edit splices with no raw block.
    func testHiddenSyntaxSplices() {
        var random = SeededRandom(seed: 0x5E13)
        let pair = Self.pair(HighlightSpliceControllerTests.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.003),
                             showsRawBlock: false)
        defer { pair.close() }
        for step in 0..<50 {
            var action = Self.randomAction(in: pair.current, modes: [.render], using: &random)
            if case .showSyntax = action { action = .caret(step * 37 % max(1, (pair.current.text as NSString).length)) }
            pair.perform(action)
            guard check(pair, "step \(step) \(action)") else { return }
        }
        print("render hidden syntax: \(pair.current.renderSpliceCount) spliced; declines \(pair.current.renderDeclines)")
        XCTAssertGreaterThan(pair.current.renderSpliceCount, 10)
        XCTAssertEqual(pair.current.renderRawBlockSpliceCount, 0)
    }

    /// Return (with list, quote and task continuation), Backspace joining
    /// lines, Tab and Shift-Tab, and multi-line pastes.
    func testLineStructureEdits() {
        let source = HighlightSpliceControllerTests.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.003)
        let pair = Self.pair(source)
        defer { pair.close() }
        let controller = pair.current
        let text = source as NSString
        var actions: [LegacyEditorPair.Action] = []
        for needle in ["Task one", "Item two", "quoted", "Plain paragraph", "1. First"] {
            let found = text.range(of: needle)
            guard found.location != NSNotFound else { continue }
            actions += [.caret(NSMaxRange(found)), .returnKey, .type("new"), .returnKey, .returnKey, .backspace, .backspace,
                        .caret(found.location), .backspace, .returnKey, .tab, .backtab, .type("x\ny\n\nz")]
        }
        let before = controller.renderSpliceCount
        for (step, action) in actions.enumerated() {
            pair.perform(action)
            guard check(pair, "step \(step) \(action)") else { return }
        }
        let edits = actions.filter { if case .caret = $0 { return false }; return true }.count
        let spliced = controller.renderSpliceCount - before
        // Task lines decline (`bracket` for `- [ ] ` continuations, `hazard`
        // next to blank lines), and the pastes leave odd tasks that make the
        // document non-authoritative for a while: this sequence checks equality.
        print("render scripted line-structure edits: \(spliced) of \(edits) spliced; declines \(controller.renderDeclines)")
        XCTAssertGreaterThanOrEqual(spliced, 8)
    }

    // MARK: - Checkboxes, compositions, undo

    /// Checkbox clicks and toggles, compositions, and undo and redo of each.
    func testCheckboxesCompositionsAndUndo() {
        let pair = Self.pair(HighlightSpliceControllerTests.taskDocument + "\n\nMore text here.\n\n- [ ] Last task\n")
        defer { pair.close() }
        let controller = pair.current
        let start = controller.renderSpliceCount
        let actions: [LegacyEditorPair.Action] = [
            .renderCheckbox(0), .renderCheckbox(1), .renderCheckbox(2), .undo, .undo, .redo,
            .caret(40), .renderCheckbox(0), .compose("ü"), .compose("é"), .undo, .redo, .type("x"),
            .caret(120), .checkbox, .checkbox, .compose("ñ"), .undo, .undo, .redo, .renderCheckbox(2),
            // Characters the fonts lack render in full (`fontFallback`), and so do later checkbox windows.
            .caret(5), .compose("日本"), .renderCheckbox(1), .undo,
            .bold, .undo, .indent, .undo,
        ]
        for (step, action) in actions.enumerated() {
            pair.perform(action)
            guard check(pair, "step \(step) \(action)") else { return }
        }
        print("render checkboxes/compositions/undo: \(controller.renderSpliceCount - start) spliced; declines \(controller.renderDeclines)")
        XCTAssertGreaterThan(controller.renderSpliceCount - start, actions.count / 2)
    }

    /// A storage edit made outside the splice and full-render paths leaves
    /// the presentation stale, and the next change renders in full. A
    /// composition splices when only it edited the storage since it began.
    func testEditsOutsideTheSplicePathsRenderInFull() {
        let pair = Self.pair("# Title\n\nSome **bold** text.\n\n- [ ] task\n\nLast line here")
        defer { pair.close() }
        let controller = pair.current
        pair.perform(.caret(22))
        pair.perform(.type("x"))
        XCTAssertTrue(controller.renderPresentationIsCurrentForTests, "a splice keeps it current")
        let splices = controller.renderSpliceCount

        for editor in [pair.current, pair.legacy] {
            editor.listsEditor.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 3))
        }
        XCTAssertFalse(controller.renderPresentationIsCurrentForTests, "an outside attribute edit")
        pair.perform(.type("y"))
        XCTAssertEqual(controller.renderSpliceCount, splices, "the next change is not spliced")
        XCTAssertTrue(controller.renderPresentationIsCurrentForTests, "the full render makes it current again")
        guard check(pair, "after an outside attribute edit") else { return }

        // (Characters the fonts lack, such as CJK, render in full: `fontFallback`.)
        pair.perform(.compose("é"))
        XCTAssertEqual(controller.renderSpliceCount, splices + 1, "a composition splices")
        guard check(pair, "after a composition") else { return }

        // Several marked-text steps replacing a selection, then the commit.
        pair.perform(.select(14, 3))
        for editor in [pair.current, pair.legacy] {
            let view = editor.listsEditor
            view.setMarkedText("e", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            view.setMarkedText("e\u{301}", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        pair.settle()
        XCTAssertEqual(controller.renderSpliceCount, splices + 2, "a multi-step composition splices")
        guard check(pair, "after a multi-step composition") else { return }

        // One that something else edited the storage during renders in full.
        for editor in [pair.current, pair.legacy] {
            let view = editor.listsEditor
            view.setMarkedText("u", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
            view.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 1))
            view.insertText("ü", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        pair.settle()
        XCTAssertEqual(controller.renderSpliceCount, splices + 2, "an edit during the composition")
        guard check(pair, "after an edit during a composition") else { return }

        // Settings render in full; later splices use them.
        for setting in [LegacyEditorPair.Action.fontSize(13), .fontFamily(.sf), .headerSpacing(8), .headerSizes(false), .flow(false)] {
            pair.perform(setting)
            guard check(pair, "\(setting)") else { return }
            let before = controller.renderSpliceCount
            pair.perform(.type("k"))
            XCTAssertEqual(controller.renderSpliceCount, before + 1, "typing after \(setting) splices")
            guard check(pair, "typing after \(setting)") else { return }
        }

        // A layout and display pass changes nothing the sentinel sees.
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.display()
        XCTAssertTrue(controller.renderPresentationIsCurrentForTests, "display keeps it current")
    }

    // MARK: - Large document (opt-in)

    /// The 2 MB fixture, opt-in (`TORREY_RENDER_ORACLE=1`, release): random
    /// actions compared with the full path after each.
    func testFullSizeFixtureMatchesTheFullPath() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TORREY_RENDER_ORACLE"] == "1",
                          "Set TORREY_RENDER_ORACLE=1 (release) for the 2 MB Render controller oracle.")
        var random = SeededRandom(seed: 0x5E16)
        let steps = Int(ProcessInfo.processInfo.environment["TORREY_RENDER_ORACLE_STEPS"] ?? "") ?? 40
        let pair = Self.pair(LargeMarkdownFixture.document(scale: 1.0))
        defer { pair.close() }
        let controller = pair.current
        for step in 0..<steps {
            let action = Self.randomAction(in: controller, modes: [.render], syntaxPercent: 30, using: &random)
            pair.perform(action)
            guard check(pair, "step \(step) \(action)", fullRender: step % 10 == 9) else { return }
        }
        print("2 MB render: \(controller.renderSpliceCount) spliced, \(controller.renderRawBlockSpliceCount) moves spliced, "
              + "\(controller.renderCount) full; declines \(controller.renderDeclines), moves \(controller.renderRawBlockDeclines)")
    }

    // MARK: - Helpers

    @discardableResult
    func check(_ pair: LegacyEditorPair, _ context: String, fullRender: Bool = true,
               file: StaticString = #filePath, line: UInt = #line) -> Bool {
        Self.check(pair, context, fullRender: fullRender, file: file, line: line)
    }

    /// The pair are the same (Render's bookkeeping and map answers included),
    /// and the splicing editor equals a fresh full render.
    @discardableResult
    static func check(_ pair: LegacyEditorPair, _ context: String, fullRender: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard pair.assertSame(context, file: file, line: line) else { return false }
        let a = pair.current.renderStateForTests(), b = pair.legacy.renderStateForTests()
        if a != b {
            let first = zip(a, b).first { $0 != $1 }.map { "\($0.0.prefix(300)) vs \($0.1.prefix(300))" } ?? "\(a.count) vs \(b.count)"
            XCTFail("\(context): render state \(first)", file: file, line: line)
            return false
        }
        if pair.current.renderVerifyMismatchCount > 0 {
            XCTFail("\(context): \(pair.current.renderVerifyMismatchCount) splices differed from a full render "
                    + "(TORREY_RENDER_VERIFY_SPLICE)", file: file, line: line)
            return false
        }
        if fullRender, let mismatch = pair.current.renderSpliceMismatch() {
            XCTFail("\(context): full render \(mismatch)", file: file, line: line)
            return false
        }
        return true
    }

    static func isProse(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || " .,;:'?".unicodeScalars.contains(scalar)
    }

    /// A caret position inside a prose line outside code blocks, between two prose characters or at the line's end.
    static func proseCaret(in text: NSString, using random: inout SeededRandom) -> Int? {
        for _ in 0..<20 {
            let location = random.int(0...(text.length - 1))
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            var end = NSMaxRange(line)
            while end > line.location, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
            guard end > line.location, !HighlightSpliceControllerTests.inCodeBlock(line.location, of: text),
                  let first = Unicode.Scalar(text.character(at: line.location)), CharacterSet.letters.contains(first) else { continue }
            let caret = line.location + random.int(0...(end - line.location))
            if caret < end, text.rangeOfComposedCharacterSequence(at: caret).location != caret { continue }
            return caret
        }
        return nil
    }

    /// The end of a list item or quote line (not a task) outside code blocks.
    static func containerLineEnd(in text: NSString, using random: inout SeededRandom) -> Int? {
        for _ in 0..<40 {
            let line = text.lineRange(for: NSRange(location: random.int(0...(text.length - 1)), length: 0))
            let content = text.substring(with: line)
            guard content.hasPrefix("- ") || content.hasPrefix("> "), !content.hasPrefix("- ["),
                  !HighlightSpliceControllerTests.inCodeBlock(line.location, of: text) else { continue }
            var end = NSMaxRange(line)
            while end > line.location, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
            return end
        }
        return nil
    }

    static func randomSetting(using random: inout SeededRandom) -> LegacyEditorPair.Action {
        switch random.int(0...8) {
        case 0: .fontFamily([.vulfMonoCode, .sfMono, .sf][random.int(0...2)])
        case 1: .fontSize([12, 14, 16][random.int(0...2)])
        case 2: .lineSpacing([2, 4, 6][random.int(0...2)])
        case 3: .headerSpacing([0, 8][random.int(0...1)])
        case 4: .headerSizes(random.chance(50))
        case 5: .flow(random.chance(50))
        case 6: .showSyntax(random.chance(60))
        case 7: .images(random.chance(60))
        default: .largerHeadings(random.chance(50))
        }
    }

    /// A random Render action: mostly typing (prose and syntax), with line
    /// structure keys, pastes, undo and redo, caret moves (source, display and
    /// arrow keys) and selections, compositions, checkbox clicks and toggles,
    /// formatting and mode switches.
    /// Characters the fonts lack (`fallbackPercent` of typing and a fifth of
    /// compositions) make their windows, and checkbox windows before them,
    /// render in full.
    static func randomAction(in controller: MacEditorViewController, modes: [EditorMode], syntaxPercent: Int = 25,
                             fallbackPercent: Int = 4, using random: inout SeededRandom) -> LegacyEditorPair.Action {
        let prose = random.chance(fallbackPercent) ? ["🌱", "日", "→"] : ["a", "Z", "7", " ", ".", ",", "é", "word ", "ü"]
        let syntax = ["`", "[", "]", "(", ")", "*", "_", "#", "> ", "- ", "|", "~", "\\", "![", "]:", "```", "---", "<b>", "- [ ] ",
                      "**", "[l](u)", "![p](a.png)"]
        let pastes = ["line one\nline two", "\n\n", "- a\n- b\n", "```\ncode\n```\n", "# H\n\ntext", "> q\n> r"]
        let text = controller.text as NSString
        let display = controller.listsEditor.string as NSString
        switch random.int(0...99) {
        case 0..<38:
            return .type(random.chance(syntaxPercent) ? syntax[random.int(0...(syntax.count - 1))] : prose[random.int(0...(prose.count - 1))])
        case 38..<44: return .returnKey
        case 44..<51: return .backspace
        case 51..<53: return .tab
        case 53..<54: return .backtab
        case 54..<57: return .type(pastes[random.int(0...(pastes.count - 1))])
        case 57..<61: return .undo
        case 61..<64: return .redo
        case 64..<73: return .caret(random.int(0...text.length))
        case 73..<77: return .select(random.int(0...display.length), 0)
        case 77..<81: return .command(["moveDown:", "moveUp:", "moveRight:", "moveLeft:", "moveToEndOfParagraph:"][random.int(0...4)])
        case 81..<83: return .select(random.int(0...display.length), random.int(1...30))
        case 83..<85: return .compose(["日本", "é", "ñ", "ü", "é"][random.int(0...4)])
        case 85..<89: return .renderCheckbox(random.int(0...6))
        case 89..<91: return .bold
        case 91..<93: return .checkbox
        case 93..<95: return .indent
        case 95..<97: return .showSyntax(random.chance(70))
        default: return .mode(modes[random.int(0...(modes.count - 1))])
        }
    }

    /// Cases specific to Render.
    static let renderCases: [String] = [
        "Para\n\n# Heading first\n\nText\n\n## Another ##\nwith a line",
        "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\nText after\n\n| c |\n| --- |\n| 5 |",
        "> a\n>\n> > b\n>> c\n> \n\nText\n\n>\n> bare\n\n> > > deep\n> back",
        "Para `code\nspan` end\n\nNext `x` here\n\nTail",
        "Line\\\nnext\\\nlast\n\nTwo  \nbreak  \nend\n\nEnd\\",
        "#\n\nfoo\n\n- [ ]\n\n  x\n\n[a\n\nb](c) d\n\nTail",
        "---\ntitle: closed\n---\n\nBody\n\n---\n\nMore",
        "---\nopen\n\nBody **b**\n\nMore",
        "a\r\nb **c**\r\n\r\nd\r\n\r\ne",
        "a\u{2028}b\u{2028}\u{2028}c\n\nd **e**\u{2028}\n\nf",
        "*****\n\n***bold* text**\n\n- * * *\n\nAfter",
        "# [a](b) title\n\nText [c](d) and ## not\n\n## [e](f) ##\n\n# **b** #\n\nEnd",
        "- a\n\n      code *x*\n\nPara",
        "Text ![a](b.png) more\n\n![c](d.png)\n\nPara ![e](f.gif) after\n\n![r](https://x.y/r.png)\n\nTail **x**",
        "1. one\n2. two\n   continued\n\n- [x] done *it*\n- [ ] todo `c`\n  - [ ] nested\n\nEnd",
        "Para with **bold\ncontinued** across\n\nNext *it\nalic* here",
        "Visit https://example.com and <id\u{40}example.org>\n\n[l](u \"title\") and [m](v)",
        "Para one\nPara two\nPara three\n\n> q one\n> q two\n\n- l one\n  cont",
    ]

    /// Emoji, CJK, combining marks next to syntax, variation selectors,
    /// characters the fonts lack, right-to-left text.
    static let unicode: [String] = [
        "👨‍👩‍👧 family **bold** text\n\n👍🏽 skin *tone* 👍🏿\n\n- 🏳️‍🌈 flag",
        "日本語の**テキスト**と`コード`\n\n中文 *斜体* 文本\n\n# 見出し",
        "**e**\u{301} cafe\u{301}\n\n*a*\u{308} and `b`\u{301}\n\n> e\u{301}\u{302} quote",
        "☐\u{FE0E} box and ★\u{FE0E} star\n\nPlain text after\n\n- [ ] ☐\u{FE0E}",
        "❤\u{FE0F} heart **❤\u{FE0F}**\n\n✔\u{FE0F} done\n\nText",
        "Arrows → and ★ and ∑ and ⌘\n\n**→** bold *∑*\n\n# ★ heading\n\n- [ ] task after",
        "שלום **עולם** text\n\nمرحبا *بالعالم*\n\n- עברית",
    ]
}
#endif
