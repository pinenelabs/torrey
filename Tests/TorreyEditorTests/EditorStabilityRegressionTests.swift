#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

@MainActor
final class EditorStabilityRegressionTests: XCTestCase {
    private func makeEditor(_ source: String, mode: EditorMode) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        window.makeFirstResponder(controller.listsEditor)
        return (controller, window)
    }

    private func waitForDebouncedHighlight(_ controller: MacEditorViewController, expectedCount: Int) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while (controller.debouncedHighlightCount < expectedCount || controller.isDebouncedHighlightPending),
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Debounced Highlight passes (scheduled via native `textDidChange` edits such
    /// as autocorrect/Services/dictation) must actually execute, clear
    /// `isDebouncedHighlightPending`, update styling, and survive an intervening
    /// attribute-only edit (e.g. Find highlight).
    func testDebouncedHighlightPassRunsAndSurvivesAttributeOnlyEdit() async throws {
        let (controller, window) = makeEditor("Visit site\n", mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }

        let view = controller.listsEditor
        let storage = try XCTUnwrap(view.textStorage)
        let selection = ("Visit site\n" as NSString).range(of: "site")

        // Native text-view mutation fires `textDidChange` → `performHighlighting(immediate: false)`.
        storage.replaceCharacters(in: selection, with: "[site](https://example.com)")
        view.didChangeText()

        XCTAssertEqual(controller.text, "Visit [site](https://example.com)\n")
        XCTAssertTrue(controller.isDebouncedHighlightPending,
                      "Native textDidChange in Highlight mode must schedule a debounced pass")

        // Simulate an attribute-only edit (e.g. Find highlight) during the 200ms debounce window.
        storage.beginEditing()
        storage.addAttribute(.backgroundColor, value: NSColor.systemYellow, range: NSRange(location: 0, length: 5))
        storage.endEditing()

        await waitForDebouncedHighlight(controller, expectedCount: 1)

        XCTAssertEqual(controller.debouncedHighlightCount, 1,
                       "Debounced Highlight pass must run even after an attribute-only edit")
        XCTAssertFalse(controller.isDebouncedHighlightPending,
                       "Pending debounced Highlight flag must clear after the pass runs")

        let linkOffset = (controller.text as NSString).range(of: "site").location
        let underline = storage.attribute(.underlineStyle, at: linkOffset, effectiveRange: nil) as? Int
        XCTAssertEqual(underline, NSUnderlineStyle.single.rawValue,
                       "Debounced Highlight pass must style the newly created link")
    }

    /// A debounced Highlight pass must respect `recognizesFrontmatter = false`
    /// and never leave `isDebouncedHighlightPending` stuck after a character change.
    func testDebouncedHighlightPassRespectsRecognizesFrontmatterFalse() async throws {
        let source = "---\ntitle: Bold\n---\n"
        let (controller, window) = makeEditor(source, mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }
        controller.recognizesFrontmatter = false

        let view = controller.listsEditor
        let storage = try XCTUnwrap(view.textStorage)
        let boldRange = (source as NSString).range(of: "Bold")
        storage.replaceCharacters(in: boldRange, with: "**Bold**")
        view.didChangeText()

        XCTAssertTrue(controller.isDebouncedHighlightPending)
        await waitForDebouncedHighlight(controller, expectedCount: 1)

        XCTAssertEqual(controller.debouncedHighlightCount, 1)
        XCTAssertFalse(controller.isDebouncedHighlightPending)

        let boldOffset = (controller.text as NSString).range(of: "**Bold**").location + 2
        let font = try XCTUnwrap(storage.attribute(.font, at: boldOffset, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold),
                      "Debounced Highlight pass must style **Bold** inside leading --- block when recognizesFrontmatter=false")
    }

    /// Extra line fragment height at EOF inside a trailing empty code block line
    /// must match a populated code line across font families, monospace overrides,
    /// font sizes, and both Highlight and Render modes.
    func testTrailingEmptyCodeBlockLineHeightMatchesPopulatedCodeLine() async throws {
        let configurations: [(FontFamily, FontFamily?, CGFloat)] = [
            (.vulfMonoCode, nil, 16),
            (.vulfMonoCode, .sfMono, 16),
            (.sfMono, nil, 12),
            (.sf, .sfMono, 16),
            (.sf, .vulfMonoCode, 22)
        ]

        for (bodyFamily, monoOverride, size) in configurations {
            for mode in [EditorMode.highlight, .render] {
                let emptySource = "Before\n```\ncode\n\n```"
                let filledSource = "Before\n```\ncode\nx\n```"
                let label = "mode=\(mode) family=\(bodyFamily) mono=\(String(describing: monoOverride)) size=\(size)"

                let (emptyVC, emptyWindow) = makeEditor(emptySource, mode: mode)
                defer { emptyVC.finishEditingSession(); emptyWindow.close() }
                emptyVC.showSyntaxForActiveBlock = false
                emptyVC.fontFamily = bodyFamily
                emptyVC.monospaceFontFamily = monoOverride
                emptyVC.fontSize = size
                emptyVC.view.layoutSubtreeIfNeeded()

                let (filledVC, filledWindow) = makeEditor(filledSource, mode: mode)
                defer { filledVC.finishEditingSession(); filledWindow.close() }
                filledVC.showSyntaxForActiveBlock = false
                filledVC.fontFamily = bodyFamily
                filledVC.monospaceFontFamily = monoOverride
                filledVC.fontSize = size
                filledVC.view.layoutSubtreeIfNeeded()

                if mode == .highlight {
                    // Highlight unclosed fence ending in an empty line at EOF
                    let unclosedEmpty = "Before\n```\ncode\n"
                    let unclosedFilled = "Before\n```\ncode\nx"
                    emptyVC.text = unclosedEmpty
                    filledVC.text = unclosedFilled
                    emptyVC.view.layoutSubtreeIfNeeded()
                    filledVC.view.layoutSubtreeIfNeeded()
                }

                let emptyView = emptyVC.listsEditor
                let filledView = filledVC.listsEditor
                let emptyPanel = try XCTUnwrap(emptyView.codeBlockPanels.first.flatMap { emptyView.lineBounds(for: $0) }, label)
                let filledPanel = try XCTUnwrap(filledView.codeBlockPanels.first.flatMap { filledView.lineBounds(for: $0) }, label)
                XCTAssertEqual(emptyPanel.height, filledPanel.height, accuracy: 0.75,
                               "Trailing empty code line height must match populated code line (\(label))")
            }
        }
    }

    /// When the document does not end in an empty code block line, typing attributes
    /// must not be overwritten on unrelated Highlight edits.
    func testNonTrailingCodeBlockDoesNotClobberTypingAttributes() throws {
        let (controller, window) = makeEditor("# Heading\n\n**Bold** text\n", mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }

        let view = controller.listsEditor
        let customBoldFont = monoFont(ofSize: controller.fontSize, weight: .bold, family: controller.fontFamily)
        var attrs = view.typingAttributes
        attrs[.font] = customBoldFont
        view.typingAttributes = attrs

        let loc = (controller.text as NSString).range(of: "text").location
        view.setSelectedRange(NSRange(location: loc, length: 0))
        view.insertText("s", replacementRange: NSRange(location: loc, length: 0))

        XCTAssertEqual(view.typingAttributes[.font] as? NSFont, customBoldFont,
                       "syncTrailingCodeBlockTypingAttributes must not overwrite typingAttributes when not in a trailing empty code block")
    }

    /// Setting `recognizesFrontmatter = false` must exclude leading YAML blocks
    /// from frontmatter styling across Highlight (live toggle, splice edits,
    /// debounced pass), Text mode, and table detection/editing.
    func testRecognizesFrontmatterFalseIsRespectedAcrossModesEditsAndTables() async throws {
        let source = "---\ntitle: **Bold**\n---\n\n# Heading\n"
        let (controller, window) = makeEditor(source, mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }

        let boldOffset = (source as NSString).range(of: "**Bold**").location + 2
        let storage = try XCTUnwrap(controller.listsEditor.textStorage)

        // With frontmatter enabled, **Bold** inside YAML metadata is NOT bolded.
        let fontWithFrontmatter = try XCTUnwrap(storage.attribute(.font, at: boldOffset, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(fontWithFrontmatter.fontDescriptor.symbolicTraits.contains(.bold),
                       "Default recognizesFrontmatter=true should treat leading YAML block as frontmatter, not bold prose")

        // Disabling recognizesFrontmatter must immediately re-style Highlight mode so **Bold** is bolded.
        controller.recognizesFrontmatter = false
        let fontWithoutFrontmatter = try XCTUnwrap(storage.attribute(.font, at: boldOffset, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(fontWithoutFrontmatter.fontDescriptor.symbolicTraits.contains(.bold),
                      "Disabling recognizesFrontmatter must immediately re-style Highlight mode without frontmatter")
        XCTAssertNil(controller.highlightPresentationMismatch(),
                     "Highlight presentation must match fresh tokenization with recognizesFrontmatter=false")

        // Typing inside the leading ---...--- block must splice cleanly with recognizesFrontmatter=false.
        let view = controller.listsEditor
        let insertAt = (controller.text as NSString).range(of: "Bold").location
        view.setSelectedRange(NSRange(location: insertAt, length: 0))
        view.insertText("Very ", replacementRange: NSRange(location: insertAt, length: 0))
        let fontAfterSplice = try XCTUnwrap(storage.attribute(.font, at: insertAt, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(fontAfterSplice.fontDescriptor.symbolicTraits.contains(.bold),
                      "Splice edit inside leading --- block must preserve bold styling when recognizesFrontmatter=false")
        XCTAssertNil(controller.highlightPresentationMismatch(),
                     "Splice presentation must match fresh tokenization with recognizesFrontmatter=false")

        // Text mode must also keep an exact presentation with recognizesFrontmatter=false.
        controller.setMode(.text)
        XCTAssertNil(controller.highlightPresentationMismatch(),
                     "Text presentation must match fresh tokenization with recognizesFrontmatter=false")

        // Re-enabling recognizesFrontmatter in Highlight restores frontmatter styling.
        controller.setMode(.highlight)
        controller.recognizesFrontmatter = true
        let boldAfterRestore = (controller.text as NSString).range(of: "Very Bold").location
        let fontRestored = try XCTUnwrap(storage.attribute(.font, at: boldAfterRestore, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(fontRestored.fontDescriptor.symbolicTraits.contains(.bold),
                       "Re-enabling recognizesFrontmatter must immediately restore frontmatter styling")
    }

    /// A table placed inside a leading `---...---` block must be detected and
    /// editable when `recognizesFrontmatter = false` (both Highlight and Render).
    func testTableInsideLeadingDashesWorksWhenRecognizesFrontmatterIsFalse() throws {
        let tableDoc = "---\n| A | B |\n| --- | --- |\n| 1 | 2 |\n---\n"
        let (controller, window) = makeEditor(tableDoc, mode: .highlight)
        defer { controller.finishEditingSession(); window.close() }

        let view = controller.listsEditor
        let cellLocation = (tableDoc as NSString).range(of: "| 1 |").location + 2

        // With frontmatter recognized, the leading ---...--- block hides the table.
        view.setSelectedRange(NSRange(location: cellLocation, length: 0))
        controller.insertTableRowBelow()
        XCTAssertEqual(controller.text, tableDoc,
                       "With recognizesFrontmatter=true, table inside leading YAML block is ignored")

        // With frontmatter disabled, the table is recognized and editable.
        controller.recognizesFrontmatter = false
        view.setSelectedRange(NSRange(location: cellLocation, length: 0))
        controller.insertTableRowBelow()
        XCTAssertNotEqual(controller.text, tableDoc,
                          "With recognizesFrontmatter=false, table inside leading --- block must be editable")
        XCTAssertTrue(controller.text.contains("|   |   |") || controller.text.components(separatedBy: "\n").count > tableDoc.components(separatedBy: "\n").count)
    }

    /// Structural table edits (`insertTableRowBelow`) must participate in
    /// `SourceUndoStep` history across both Highlight and Text modes so undoing
    /// past a table edit still restores earlier edits.
    func testTableEditPreservesEarlierSourceUndoHistory() throws {
        for mode in [EditorMode.highlight, .text] {
            let initial = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n"
            let (controller, window) = makeEditor(initial, mode: mode)
            defer { controller.finishEditingSession(); window.close() }

            let view = controller.listsEditor
            let undo = try XCTUnwrap(view.undoManager)
            undo.groupsByEvent = false

            // Step 1: Make a source-tracked edit before the table.
            undo.beginUndoGrouping()
            view.setSelectedRange(NSRange(location: 5, length: 0))
            view.insertText("!", replacementRange: NSRange(location: 5, length: 0))
            undo.endUndoGrouping()
            let afterType = controller.text
            XCTAssertEqual(afterType, "Intro!\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n", "mode=\(mode)")

            // Step 2: Place cursor inside the data row and insert a table row below.
            let cellLocation = (afterType as NSString).range(of: "| 1 |").location + 2
            view.setSelectedRange(NSRange(location: cellLocation, length: 0))
            controller.insertTableRowBelow()
            let afterTableEdit = controller.text
            XCTAssertNotEqual(afterTableEdit, afterType, "mode=\(mode)")

            // Step 3: Undo the table row insertion — returns to `afterType`.
            undo.undo()
            XCTAssertEqual(controller.text, afterType, "mode=\(mode)")

            // Step 4: Undo the pre-table typing edit — must NOT silently no-op.
            undo.undo()
            XCTAssertEqual(controller.text, initial, "mode=\(mode)")

            // Step 5: Redo both edits cleanly.
            undo.redo()
            XCTAssertEqual(controller.text, afterType, "mode=\(mode)")
            undo.redo()
            XCTAssertEqual(controller.text, afterTableEdit, "mode=\(mode)")
        }
    }

    /// `DebugSettings.log(_:)` and `clearLog()` must be safe to call concurrently
    /// across threads without data races.
    func testDebugSettingsConcurrentLoggingIsThreadSafe() async {
        let settings = DebugSettings.shared
        let defaultsKey = "debug_scrollLogging"
        let originalObject = UserDefaults.standard.object(forKey: defaultsKey)
        settings.scrollLogging = true
        settings.clearLog()
        defer {
            settings.clearLog()
            if let originalObject {
                UserDefaults.standard.set(originalObject, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for idx in 0..<25 {
                        settings.log("worker-\(worker)-\(idx)")
                        _ = settings.logLines.count
                    }
                }
            }
        }
        XCTAssertEqual(settings.logLines.count, 200)
    }
}
#endif
