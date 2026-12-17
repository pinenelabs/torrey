//
//  WikiLinkEditorTests.swift
//  TorreyEditorTests
//
//  Editor integration tests: `MarkdownTableSource` / `MarkdownTableLine`
//  cell-boundary equivalence, live Render-mode editing inside wikilink aliases
//  (prose and grid tables), `linkResolver` + `linkRevision` / `refreshLinks()`,
//  and Highlight + Lists splice safety with `recognizesWikiLinks = true`.
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class WikiLinkEditorTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private func renderEditor(_ source: String,
                              recognizesWikiLinks: Bool = true,
                              showSyntax: Bool = false) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.recognizesWikiLinks = recognizesWikiLinks
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.text)
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    // MARK: - 1. `MarkdownTableSource` & `MarkdownTableLine` Equivalence

    func testTableSourceAndTableLineCellSpansAgreeAcrossAllPipeAndBacktickCases() throws {
        let lines = [
            "| [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |",
            "| [[Page|A \\| B]] | [[#Section]] |",
            "| [[a | b |",
            "| \\[[a | b]] |",
            "| `[[a` | `b]]` |",
            "| [[a | `b]]` | c |",
            "| [[Target|`Code`]] | plain \\| pipe |"
        ]

        for recognizesWikiLinks in [false, true] {
            for line in lines {
                let sourceSpans = MarkdownTableSource.cellSpans(in: line, recognizesWikiLinks: recognizesWikiLinks)
                let tableLine = MarkdownTableLine(line as NSString, recognizesWikiLinks: recognizesWikiLinks)
                XCTAssertEqual(sourceSpans.map(\.content), tableLine.cells,
                               "cellSpans vs MarkdownTableLine mismatch (wiki=\(recognizesWikiLinks)) on \(line)")
                let splitCells = MarkdownTableSource.splitRow(line, recognizesWikiLinks: recognizesWikiLinks)
                let lineSubstrings = tableLine.cells.map { (line as NSString).substring(with: $0) }
                XCTAssertEqual(splitCells, lineSubstrings,
                               "splitRow vs MarkdownTableLine mismatch (wiki=\(recognizesWikiLinks)) on \(line)")
            }
        }

        // Verify expected cell contents when `recognizesWikiLinks == true`:
        XCTAssertEqual(MarkdownTableSource.splitRow("| [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |", recognizesWikiLinks: true),
                       ["[[Alex Morgan|Alex]]", "[[Sam\\|Sammy]]"])
        XCTAssertEqual(MarkdownTableSource.splitRow("| [[a | b |", recognizesWikiLinks: true),
                       ["[[a", "b"])
        XCTAssertEqual(MarkdownTableSource.splitRow("| \\[[a | b]] |", recognizesWikiLinks: true),
                       ["\\[[a", "b]]"])
        XCTAssertEqual(MarkdownTableSource.splitRow("| `[[a` | `b]]` |", recognizesWikiLinks: true),
                       ["`[[a`", "`b]]`"])

        // `tableContext`, `cellRange`, and `applying` preserve wikilinks and column counts.
        let tableDoc = """
        | Person | Alias |
        |---|---|
        | [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |
        """
        let samOffset = (tableDoc as NSString).range(of: "Sam\\|Sammy").location
        let ctx = try XCTUnwrap(MarkdownTableSource.tableContext(in: tableDoc, at: samOffset, recognizesWikiLinks: true))
        XCTAssertEqual(ctx.columnCount, 2)
        XCTAssertEqual(ctx.dataRowCount, 1)
        XCTAssertEqual(ctx.cursorRow, 1)
        XCTAssertEqual(ctx.cursorColumn, 1)
        let rows = try XCTUnwrap(MarkdownTableSource.sourceRows(from: tableDoc.components(separatedBy: "\n"), recognizesWikiLinks: true))
        XCTAssertEqual(rows[1], ["[[Alex Morgan|Alex]]", "[[Sam\\|Sammy]]"])

        let col0Range = try XCTUnwrap(MarkdownTableSource.cellRange(in: tableDoc, tableAt: 0, row: 1, column: 0, recognizesWikiLinks: true))
        XCTAssertEqual((tableDoc as NSString).substring(with: col0Range), "[[Alex Morgan|Alex]]")

        // `applying(.setCell)` normalizes unescaped `[[Page|Alias]]` to portable `[[Page\|Alias]]` without double-escaping `[[Sam\|Sammy]]`.
        let updated = try XCTUnwrap(MarkdownTableSource.applying(
            .setCell(row: 1, column: 0, markdown: "[[New Page|New]] | extra"),
            toTableAt: 0,
            in: tableDoc,
            recognizesWikiLinks: true
        ))
        let updatedRows = try XCTUnwrap(MarkdownTableSource.sourceRows(from: updated.source.components(separatedBy: "\n"), recognizesWikiLinks: true))
        XCTAssertEqual(updatedRows[1][0], "[[New Page\\|New]] \\| extra")
        XCTAssertEqual(updatedRows[1][1], "[[Sam\\|Sammy]]")
        XCTAssertEqual(MarkdownTableSource.escapedCell("[[Page|Alias]]"), "[[Page\\|Alias]]")
        XCTAssertEqual(MarkdownTableSource.escapedCell("[[Page\\|Alias]]"), "[[Page\\|Alias]]")
    }

    // MARK: - 2. Render-Mode Live Editing in Prose & Grid Tables

    func testRenderModeEditingInsideWikiLinkAliasPreservesTargetInProseAndGridTable() throws {
        // 2a. Prose with `showSyntaxForActiveBlock = false` (wikilink stays stripped while typing!)
        let prose = "Meet [[Alex Morgan|Alex]] tomorrow."
        let (proseController, proseWindow) = renderEditor(prose, recognizesWikiLinks: true, showSyntax: false)
        defer { proseController.finishEditingSession(); proseWindow.close() }

        XCTAssertEqual(proseController.listsEditor.string, "Meet Alex tomorrow.")
        let renderedAlex = (proseController.listsEditor.string as NSString).range(of: "Alex")

        // Typing inside rendered `Alex` edits ONLY the alias after `|`, never `Alex Morgan` before `|`.
        proseController.listsEditor.setSelectedRange(NSRange(location: renderedAlex.location + 2, length: 0))
        proseController.listsEditor.insertText("X", replacementRange: proseController.listsEditor.selectedRange())
        XCTAssertEqual(proseController.text, "Meet [[Alex Morgan|AlXex]] tomorrow.")

        proseController.listsEditor.undoManager?.undo()
        XCTAssertEqual(proseController.text, prose)

        // Replacing the full rendered `Alex` range replaces ONLY the alias after `|`.
        proseController.listsEditor.setSelectedRange(renderedAlex)
        proseController.listsEditor.insertText("Lex", replacementRange: proseController.listsEditor.selectedRange())
        XCTAssertEqual(proseController.text, "Meet [[Alex Morgan|Lex]] tomorrow.")

        proseController.listsEditor.undoManager?.undo()
        XCTAssertEqual(proseController.text, prose)

        // Typing with a collapsed caret at the trailing edge of `Alex` types after `]]` (same as `[Alex](url)`).
        proseController.listsEditor.setSelectedRange(NSRange(location: renderedAlex.upperBound, length: 0))
        proseController.listsEditor.insertText("!", replacementRange: proseController.listsEditor.selectedRange())
        XCTAssertEqual(proseController.text, "Meet [[Alex Morgan|Alex]]! tomorrow.")

        proseController.listsEditor.undoManager?.undo()
        XCTAssertEqual(proseController.text, prose)

        // 2b. Grid table with both `[[Alex Morgan|Alex]]` and `[[Sam\|Sammy]]`
        let tableSource = "| Person | Nickname |\n|---|---|\n| [[Alex Morgan|Alex]] | [[Sam\\|Sammy]] |"
        let (tableController, tableWindow) = renderEditor(tableSource, recognizesWikiLinks: true, showSyntax: false)
        defer { tableController.finishEditingSession(); tableWindow.close() }

        XCTAssertEqual(tableController.listsEditor.tableLayouts.first?.isGrid, true)
        XCTAssertEqual(tableController.listsEditor.string, "\tPerson\tNickname\n\tAlex\tSammy")

        // Edit inside `Alex`
        let gridAlex = (tableController.listsEditor.string as NSString).range(of: "Alex")
        tableController.listsEditor.setSelectedRange(NSRange(location: gridAlex.location + 2, length: 0))
        tableController.listsEditor.insertText("X", replacementRange: tableController.listsEditor.selectedRange())
        XCTAssertTrue(tableController.text.contains("[[Alex Morgan|AlXex]]"), "Got: \(tableController.text)")

        // Replace `Sammy` (`\|` form)
        let gridSammy = (tableController.listsEditor.string as NSString).range(of: "Sammy")
        tableController.listsEditor.setSelectedRange(gridSammy)
        tableController.listsEditor.insertText("Samuel", replacementRange: tableController.listsEditor.selectedRange())
        XCTAssertTrue(tableController.text.contains("[[Sam\\|Samuel]]"), "Got: \(tableController.text)")

        // Pressing Return on the last row appends a 2-column row via `GridTableEditPolicy`.
        tableController.listsEditor.insertText("\n", replacementRange: tableController.listsEditor.selectedRange())
        let ctxAfterReturn = try XCTUnwrap(MarkdownTableSource.tableContext(
            in: tableController.text,
            at: tableController.sourceInsertionLocation,
            recognizesWikiLinks: true
        ))
        XCTAssertEqual(ctxAfterReturn.dataRowCount, 2)
        XCTAssertEqual(ctxAfterReturn.columnCount, 2)
        XCTAssertTrue(tableController.text.contains("[[Alex Morgan\\|AlXex]]"))
        XCTAssertTrue(tableController.text.contains("[[Sam\\|Samuel]]"))
    }

    // MARK: - 3. `linkResolver`, `unresolvedLinkColor`, `refreshLinks()`, & `linkRevision`

    func testRefreshLinksAndMarkdownEditorViewLinkRevisionUpdateAttributesLive() throws {
        try checkLinkRevision(stable: false)
    }

    func testStableResolverRefreshesWhenLinkRevisionChanges() throws {
        try checkLinkRevision(stable: true)
    }

    func testStableProvidersRenderDraftOnceAndShareARefresh() throws {
        let suite = "stable-render-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: defaults)
        var ready: MacEditorViewController?
        var photos = 0
        let source = "See [[Topic]].\n\n![Photo](photo.png)"
        func makeView(_ text: String, revision: Int) -> MarkdownEditorView {
            MarkdownEditorView(
                text: .constant(text), mode: .render, settings: settings,
                imagePresentation: .compact, imageRevision: revision,
                imageProvider: { _ in photos += 1; return nil }, allowsImage: { _ in true },
                recognizesWikiLinks: true, linkRevision: revision, stableRenderProviders: true,
                linkResolver: { _ in MarkdownResolvedLink(url: URL(string: "doc://v\(revision)")!) },
                ready: { ready = $0 }
            )
        }
        let host = NSHostingView(rootView: makeView("", revision: 1))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { ready?.finishEditingSession(); window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let editor = try XCTUnwrap(ready)
        settings.fontSize = 21
        host.rootView = makeView(source, revision: 1)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.fontSize, 21)
        XCTAssertEqual(photos, 1)
        let before = editor.renderCount
        host.rootView = makeView(source, revision: 2)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.renderCount, before + 1)
        XCTAssertEqual(photos, 2)
        let storage = try XCTUnwrap(editor.listsEditor.textStorage)
        let topic = (storage.string as NSString).range(of: "Topic")
        guard topic.location != NSNotFound else { return XCTFail("missing link") }
        XCTAssertEqual((storage.attribute(.link, at: topic.location, effectiveRange: nil) as? URL)?.host, "v2")
        XCTAssertEqual(editor.text, source)
    }

    private func checkLinkRevision(stable: Bool) throws {
        final class LinkCatalog: @unchecked Sendable {
            var existingPages: Set<String> = ["Alex Morgan"]
        }
        let catalog = LinkCatalog()
        let resolver: @Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink? = { target in
            switch target {
            case .wiki(_, let page, _, _):
                let resolved = catalog.existingPages.contains(page)
                return MarkdownResolvedLink(
                    url: URL(string: "doc://wiki/\(page.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page)")!,
                    isUnresolved: !resolved
                )
            case .standard(let dest):
                return URL(string: dest).map { MarkdownResolvedLink(url: $0, isUnresolved: false) }
            }
        }

        var text = "See [[Alex Morgan|Alex]] and [[New Topic|Topic]]."
        let binding = Binding(get: { text }, set: { text = $0 })
        var capturedController: MacEditorViewController?

        func makeView(revision: Int, mode: EditorMode = .render) -> MarkdownEditorView {
            MarkdownEditorView(
                text: binding,
                mode: mode,
                recognizesWikiLinks: true,
                linkRevision: revision,
                stableRenderProviders: stable,
                linkResolver: resolver,
                ready: { capturedController = $0 }
            )
        }

        let hosting = NSHostingView(rootView: makeView(revision: 0))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        let controller = try XCTUnwrap(capturedController)
        defer { controller.finishEditingSession(); window.close() }

        // Ensure NSTextView.linkTextAttributes does not clobber per-run foregroundColor or underlineStyle.
        XCTAssertNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])
        XCTAssertNil(controller.listsEditor.linkTextAttributes?[.underlineStyle])

        let storage = try XCTUnwrap(controller.listsEditor.textStorage)
        XCTAssertEqual(storage.string, "See Alex and Topic.")
        let alexLoc = (storage.string as NSString).range(of: "Alex").location
        let topicLoc = (storage.string as NSString).range(of: "Topic").location
        let dotted = NSUnderlineStyle([.single, .patternDot]).rawValue

        let resolvedColor = storage.attribute(.foregroundColor, at: alexLoc, effectiveRange: nil) as? NSColor
        let unresolvedColor = storage.attribute(.foregroundColor, at: topicLoc, effectiveRange: nil) as? NSColor
        XCTAssertNotNil(resolvedColor)
        XCTAssertNotNil(unresolvedColor)
        XCTAssertNotEqual(resolvedColor, unresolvedColor)
        XCTAssertEqual(storage.attribute(.underlineStyle, at: alexLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int,
                       dotted)

        // Add "New Topic" to catalog without bumping `linkRevision` -> still unresolved until revision bumps.
        catalog.existingPages.insert("New Topic")
        hosting.rootView = makeView(revision: 0)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int, dotted)

        // Bump `linkRevision` -> `updateNSViewController` invokes `refreshLinks()` and updates attributes live!
        hosting.rootView = makeView(revision: 1)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(storage.attribute(.foregroundColor, at: topicLoc, effectiveRange: nil) as? NSColor, resolvedColor)
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)

        XCTAssertEqual(controller.renderPresentation != nil, stable)
        if stable {
            XCTAssertEqual(controller.renderPresentationKey?.providers?.links, 1)
            // The host can invalidate layout when applying a revision. The
            // next edit must use the new link state even if it falls back.
            controller.listsEditor.setSelectedRange(NSRange(location: storage.length, length: 0))
            controller.listsEditor.insertText("x", replacementRange: controller.listsEditor.selectedRange())
            XCTAssertEqual(storage.string, "See Alex and Topic.x")
            XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int,
                           NSUnderlineStyle.single.rawValue)
            XCTAssertNil(controller.renderSpliceMismatch())
        }

        // Also verify Lists mode `refreshLinks()` updates unresolved -> resolved cleanly.
        catalog.existingPages.remove("New Topic")
        hosting.rootView = makeView(revision: 2, mode: .lists)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.listsSpliceMismatch())
        let listsTopicLoc = (storage.string as NSString).range(of: "Topic").location
        XCTAssertEqual(storage.attribute(.underlineStyle, at: listsTopicLoc, effectiveRange: nil) as? Int, dotted)

        catalog.existingPages.insert("New Topic")
        controller.refreshLinks()
        XCTAssertEqual(storage.attribute(.underlineStyle, at: listsTopicLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    // MARK: - 4. Highlight & Lists Mode Splice Consistency with `recognizesWikiLinks = true`

    func testHighlightAndListsModesSpliceCleanlyWithWikiLinksEnabled() throws {
        let source = "# Notes\n\nSee [[Alex_Morgan|Alex]] and [x[Draft]] today.\n\n- [ ] Review [[Roadmap|Plan]]"
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.recognizesWikiLinks = true
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer { controller.finishEditingSession(); window.close() }

        // Highlight mode: edit inside alias (splices) and delete `x` in `[x[Draft]]` (declines `.linkStructure`, full pass)
        controller.setMode(.highlight)
        window.makeFirstResponder(controller.listsEditor)
        XCTAssertNil(controller.highlightPresentationMismatch())

        let aliasInsert = (controller.text as NSString).range(of: "|Alex]]").location + 5
        controller.listsEditor.setSelectedRange(NSRange(location: aliasInsert, length: 0))
        controller.listsEditor.insertText("y", replacementRange: controller.listsEditor.selectedRange())
        XCTAssertNil(controller.highlightPresentationMismatch())

        let xRange = (controller.text as NSString).range(of: "[x[Draft]]")
        controller.listsEditor.setSelectedRange(NSRange(location: xRange.location + 1, length: 1))
        controller.listsEditor.deleteBackward(nil)
        XCTAssertTrue(controller.text.contains("[[Draft]]"))
        XCTAssertNil(controller.highlightPresentationMismatch())

        // Lists mode: inline edit & `resetListRow` strip wikilinks to their kept text cleanly.
        controller.setMode(.lists)
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.listsSpliceMismatch())

        controller.beginEditingListRow(1)
        XCTAssertNil(controller.listsSpliceMismatch())
        if let inlineField = window.firstResponder as? NSTextView, inlineField !== controller.listsEditor {
            inlineField.insertText("!", replacementRange: inlineField.selectedRange())
            XCTAssertNil(controller.listsSpliceMismatch())
        }

        // Resetting the task row strips `- [ ] ` and `[[Roadmap|Plan]]` -> `Review Plan`.
        controller.selectListRow(2, renderedInsertion: nil)
        controller.resetListRow(2)
        XCTAssertTrue(controller.text.hasSuffix("Review Plan"), "Expected stripped wikilink alias after resetListRow, got: \(controller.text)")
        XCTAssertNil(controller.listsSpliceMismatch())
    }

    // MARK: - 5. Regressions (`linkTextAttributes`, Grid Cell-Count Safety, Deferred IME `refreshLinks`)

    func testLinkTextAttributesStayDefaultWhenOffAndSwitchCleanlyWhenOptedIn() {
        let baseline = NSTextView()
        let defaultAttrs = baseline.linkTextAttributes

        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        defer { controller.finishEditingSession() }

        // The Default theme uses AppKit's link attributes when wikilinks are off.
        controller.markdownTheme = .default
        XCTAssertEqual(controller.listsEditor.linkTextAttributes?.count, defaultAttrs?.count)
        XCTAssertNotNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])

        // Enabling `recognizesWikiLinks` switches to cursor-only so per-run link colors/underlines win; disabling restores default.
        controller.recognizesWikiLinks = true
        XCTAssertNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])
        XCTAssertNil(controller.listsEditor.linkTextAttributes?[.underlineStyle])
        XCTAssertNotNil(controller.listsEditor.linkTextAttributes?[.cursor])

        controller.recognizesWikiLinks = false
        XCTAssertNotNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])

        // Setting `linkResolver` (even with `recognizesWikiLinks == false`) also activates custom link attributes; clearing restores default.
        controller.linkResolver = { _ in nil }
        XCTAssertNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])

        controller.linkResolver = nil
        XCTAssertNotNil(controller.listsEditor.linkTextAttributes?[.foregroundColor])
    }

    func testGridTableCellCountNeverSplitsOrMergesAcrossWikiLinkBoundaryEdits() throws {
        func applyPolicy(_ source: String, replacing target: NSRange, with replacement: String,
                         deletion: GridTableEditPolicy.Deletion? = nil) throws -> (source: String, columnCount: Int, rowSpanCount: Int, rowCells: [String]) {
            let renderer = MarkdownRenderer()
            renderer.recognizesWikiLinks = true
            let renderedGrids = renderer.render(source).tableLayouts.filter(\.isGrid).map(\.sourceRange)
            let grids: [NSRange]
            if renderedGrids.isEmpty {
                grids = [try XCTUnwrap(MarkdownTableSource.locateTable(in: source, at: 0, recognizesWikiLinks: true)).sourceRange]
            } else {
                grids = renderedGrids
            }
            let edit = try XCTUnwrap(GridTableEditPolicy.edit(replacing: target, with: replacement, deletion: deletion,
                                                              in: source, gridTables: grids, recognizesWikiLinks: true))
            let updated = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            let lines = updated.components(separatedBy: "\n")
            let rowSpanCount = MarkdownTableSource.cellSpans(in: lines[2], recognizesWikiLinks: true).count
            let ctx = try XCTUnwrap(MarkdownTableSource.tableContext(in: updated, at: 0, recognizesWikiLinks: true))
            let rows = try XCTUnwrap(MarkdownTableSource.sourceRows(from: lines, recognizesWikiLinks: true))
            return (updated, ctx.columnCount, rowSpanCount, rows[1])
        }

        let base = "| H1 | H2 |\n|---|---|\n| [[Page|Alias]] | Other |"
        let nsBase = base as NSString

        // 1. Splitting guard: typing `[` inside `Alias` escapes `|` to `\|` (`[[Page\|Al[ias]]`), keeping 2 columns!
        let alOffset = nsBase.range(of: "Alias").location + 2
        let typedBracket = try applyPolicy(base, replacing: NSRange(location: alOffset, length: 0), with: "[")
        XCTAssertEqual(typedBracket.rowSpanCount, 2)
        XCTAssertEqual(typedBracket.rowCells, ["[[Page\\|Al[ias]]", "Other"])

        // 2. Splitting guard: deleting `Alias` (`[[Page|]]`) and then deleting `Page` produces `[[\|]]`, keeping 2 columns!
        let aliasRange = nsBase.range(of: "Alias")
        let noAlias = try applyPolicy(base, replacing: aliasRange, with: "")
        XCTAssertEqual(noAlias.rowSpanCount, 2)
        XCTAssertEqual(noAlias.rowCells, ["[[Page|]]", "Other"])

        let pageRange = (noAlias.source as NSString).range(of: "Page")
        let emptyBoth = try applyPolicy(noAlias.source, replacing: pageRange, with: "")
        XCTAssertEqual(emptyBoth.rowSpanCount, 2)
        XCTAssertEqual(emptyBoth.rowCells, ["[[\\|]]", "Other"])

        // 3. Splitting guard: collapsed Backspace on closing `]` of `[[Page|Alias]]` escapes `|` to `[[Page\|Alias]`, keeping 2 columns!
        let closeBracketLoc = nsBase.range(of: "]]").location + 1
        let deletedClose = try applyPolicy(base, replacing: NSRange(location: closeBracketLoc, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedClose.rowSpanCount, 2)
        XCTAssertEqual(deletedClose.rowCells, ["[[Page\\|Alias]", "Other"])

        // 4. Merging guard: typing `]` in `| [[a | b] |` escapes `]` to `\]`, keeping 2 columns!
        let mergeCandidate = "| H1 | H2 |\n|---|---|\n| [[a | b] |"
        let afterBClose = (mergeCandidate as NSString).range(of: "b]").upperBound
        let typedClose = try applyPolicy(mergeCandidate, replacing: NSRange(location: afterBClose, length: 0), with: "]")
        XCTAssertEqual(typedClose.rowSpanCount, 2)
        XCTAssertEqual(typedClose.rowCells, ["[[a", "b]\\]"])

        // 5. Merging guard: collapsed Backspace on `\` in `| \[[a | b]] |` moves caret without merging cells!
        let escapedCross = "| H1 | H2 |\n|---|---|\n| \\[[a | b]] |"
        let backslashLoc = (escapedCross as NSString).range(of: "\\[[").location
        let deletedEscape = try applyPolicy(escapedCross, replacing: NSRange(location: backslashLoc, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedEscape.source, escapedCross)
        XCTAssertEqual(deletedEscape.rowSpanCount, 2)

        // 6. Merging guard: selection-deleting `x` in `| [x[a | b]] |` escapes `[[` to `\[[`, keeping 2 columns!
        let splitOpen = "| H1 | H2 |\n|---|---|\n| [x[a | b]] |"
        let xLoc = (splitOpen as NSString).range(of: "[x[").location + 1
        let selectionDeletedX = try applyPolicy(splitOpen, replacing: NSRange(location: xLoc, length: 1), with: "")
        XCTAssertEqual(selectionDeletedX.rowSpanCount, 2)
        XCTAssertEqual(selectionDeletedX.rowCells, ["\\[[a", "b]]"])

        // 7. Non-wikilink cell-count drop: no trailing pipe `| a | b`, Backspace on `b` is NOT swallowed!
        let noTrailingPipe = "| H1 | H2 |\n|---|---|\n| a | b"
        let bLoc = (noTrailingPipe as NSString).range(of: "b", options: .backwards).location
        let deletedTrailingB = try applyPolicy(noTrailingPipe, replacing: NSRange(location: bLoc, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedTrailingB.source, "| H1 | H2 |\n|---|---|\n| a | ")
        XCTAssertEqual(deletedTrailingB.rowSpanCount, 1)

        // 8. Non-wikilink cell-count drop: no leading pipe `a | b |`, Backspace on `a` is NOT swallowed!
        let noLeadingPipe = "| H1 | H2 |\n|---|---|\na | b |"
        let aLoc = (noLeadingPipe as NSString).range(of: "\na |").location + 1
        let deletedLeadingA = try applyPolicy(noLeadingPipe, replacing: NSRange(location: aLoc, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedLeadingA.source, "| H1 | H2 |\n|---|---|\n | b |")
        XCTAssertEqual(deletedLeadingA.rowSpanCount, 1)

        // 9a. Non-wikilink backtick delete (merging cells via code span): deleting middle `` ` `` in ``| `a` | b` |`` is NOT swallowed!
        let codeMergeRow = "| H1 | H2 |\n|---|---|\n| `a` | b` |"
        let middleTick = (codeMergeRow as NSString).range(of: "a`").location + 1
        let deletedMiddleTick = try applyPolicy(codeMergeRow, replacing: NSRange(location: middleTick, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedMiddleTick.source, "| H1 | H2 |\n|---|---|\n| `a | b` |")
        XCTAssertEqual(deletedMiddleTick.rowSpanCount, 1)

        // 9b. Non-wikilink backtick delete (unclosed backtick hiding later pipe): deleting closing `` ` `` of `` `a | b` `` is NOT swallowed!
        let codePipeRow = "| H1 | H2 |\n|---|---|\n| `a | b` | c |"
        let closingTick = (codePipeRow as NSString).range(of: "b`").location + 1
        let deletedTick = try applyPolicy(codePipeRow, replacing: NSRange(location: closingTick, length: 1), with: "", deletion: .backward)
        XCTAssertEqual(deletedTick.source, "| H1 | H2 |\n|---|---|\n| `a | b | c |")
        XCTAssertEqual(deletedTick.rowSpanCount, 1)

        // 10. Merging guard: typing `x` between `!` and `[[` in `| ![[img.png | 100]] | c |` escapes `[[` (`!x\[[`), keeping 3 cells!
        let embedBlocker = "| H1 | H2 | H3 |\n|---|---|---|\n| ![[img.png | 100]] | c |"
        let betweenBangAndBrackets = (embedBlocker as NSString).range(of: "![[").location + 1
        let typedBetween = try applyPolicy(embedBlocker, replacing: NSRange(location: betweenBangAndBrackets, length: 0), with: "x")
        XCTAssertEqual(typedBetween.rowSpanCount, 3)
        XCTAssertEqual(typedBetween.rowCells, ["!x\\[[img.png", "100]]", "c"])

        // 11. Merging guard: selecting `!` and typing `x` in `| ![[img.png | 100]] | c |` escapes `[[` (`x\[[`), keeping 3 cells!
        let bangLoc = (embedBlocker as NSString).range(of: "![[").location
        let replacedBang = try applyPolicy(embedBlocker, replacing: NSRange(location: bangLoc, length: 1), with: "x")
        XCTAssertEqual(replacedBang.rowSpanCount, 3)
        XCTAssertEqual(replacedBang.rowCells, ["x\\[[img.png", "100]]", "c"])

        // 12. Merging guard: typing `\` before `\[[a | b]]` yields an odd backslash run (`\\\[[`), keeping 3 cells!
        let oddEscapeRow = "| H1 | H2 | H3 |\n|---|---|---|\n| \\[[a | b]] | c |"
        let beforeEscapedWiki = (oddEscapeRow as NSString).range(of: "\\[[").location
        let doubledBackslash = try applyPolicy(oddEscapeRow, replacing: NSRange(location: beforeEscapedWiki, length: 0), with: "\\")
        XCTAssertEqual(doubledBackslash.rowSpanCount, 3)
        XCTAssertEqual(doubledBackslash.rowCells, ["\\\\\\[[a", "b]]", "c"])

        // 13. Paste preserving valid inner `[[ok]]` while escaping only the cross-cell closing `]]`!
        let pasteCrossCell = "| H1 | H2 |\n|---|---|\n| [[a | b |"
        let afterB = (pasteCrossCell as NSString).range(of: "| b |").location + 3
        let pastedMix = try applyPolicy(pasteCrossCell, replacing: NSRange(location: afterB, length: 0), with: "]] [[ok]]")
        XCTAssertEqual(pastedMix.rowSpanCount, 2)
        XCTAssertEqual(pastedMix.rowCells, ["[[a", "b]\\] [[ok]]"])

        // 14. Non-BMP emoji immediately after escaped region (`| [[a | b]😀 |`): never splits UTF-16 surrogate pair into U+FFFD!
        let emojiSuffix = "| H1 | H2 |\n|---|---|\n| [[a | b]😀 |"
        let beforeEmoji = (emojiSuffix as NSString).range(of: "😀").location
        let typedBeforeEmoji = try applyPolicy(emojiSuffix, replacing: NSRange(location: beforeEmoji, length: 0), with: "]")
        XCTAssertEqual(typedBeforeEmoji.rowSpanCount, 2)
        XCTAssertEqual(typedBeforeEmoji.rowCells, ["[[a", "b]\\]😀"])
        XCTAssertFalse(typedBeforeEmoji.source.contains("\u{FFFD}"))

        // 15. Non-BMP shared trail surrogate (`😀` D83D DE00 -> `]𠘀` D841 DE00) and shared lead surrogate (`😀!` -> `😁x`): keeps pairs whole!
        let emojiRange = (emojiSuffix as NSString).range(of: "😀")
        let sharedTrail = try applyPolicy(emojiSuffix, replacing: emojiRange, with: "]𠘀")
        XCTAssertEqual(sharedTrail.rowSpanCount, 2)
        XCTAssertEqual(sharedTrail.rowCells, ["[[a", "b]\\]𠘀"])
        XCTAssertFalse(sharedTrail.source.contains("\u{FFFD}"))

        let emojiPrefix = "| H1 | H2 | H3 |\n|---|---|---|\n| 😀![[a | b]] | c |"
        let emojiBangRange = (emojiPrefix as NSString).range(of: "😀!")
        let sharedLead = try applyPolicy(emojiPrefix, replacing: emojiBangRange, with: "😁x")
        XCTAssertEqual(sharedLead.rowSpanCount, 3)
        XCTAssertEqual(sharedLead.rowCells, ["😁x\\[[a", "b]]", "c"])
        XCTAssertFalse(sharedLead.source.contains("\u{FFFD}"))
    }

    func testRefreshLinksDefersDuringMarkedTextIMEAndReplaysOnUnmarkText() throws {
        final class Catalog: @unchecked Sendable {
            var resolved = false
        }
        let catalog = Catalog()

        let source = "Check [[Topic]] here"
        let (controller, window) = renderEditor(source, recognizesWikiLinks: true, showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }

        controller.linkResolver = { target in
            guard case .wiki(_, let page, _, _) = target else { return nil }
            return MarkdownResolvedLink(url: URL(string: "doc://wiki/\(page)")!, isUnresolved: !catalog.resolved)
        }
        controller.refreshLinks()

        let storage = try XCTUnwrap(controller.listsEditor.textStorage)
        let dotted = NSUnderlineStyle([.single, .patternDot]).rawValue
        let topicLoc = (storage.string as NSString).range(of: "Topic").location
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int, dotted)

        // Begin IME composition at the end of the line.
        let endLoc = (storage.string as NSString).length
        controller.listsEditor.setSelectedRange(NSRange(location: endLoc, length: 0))
        controller.listsEditor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                             replacementRange: controller.listsEditor.selectedRange())
        XCTAssertTrue(controller.listsEditor.hasMarkedText())

        // Resolve the link while marked text is active: `refreshLinks()` defers without clobbering IME state!
        catalog.resolved = true
        controller.refreshLinks()
        XCTAssertTrue(controller.listsEditor.hasMarkedText(), "refreshLinks() must not clobber active IME marked text")
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int, dotted)

        // Cancel/unmark IME (`setMarkedText("", ...)` + `unmarkText()`): deferred `refreshLinks()` replays automatically!
        controller.listsEditor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                             replacementRange: controller.listsEditor.markedRange())
        controller.listsEditor.unmarkText()
        XCTAssertFalse(controller.listsEditor.hasMarkedText())
        XCTAssertEqual(storage.attribute(.underlineStyle, at: topicLoc, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue,
                       "Deferred refreshLinks() must replay as soon as IME composition ends")
    }
}
#endif
