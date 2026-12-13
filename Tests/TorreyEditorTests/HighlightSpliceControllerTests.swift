#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

/// Text and Highlight changes applied by window splices, or for large
/// documents provisionally and then by a full pass made off the main actor,
/// leave the controller exactly as the full pass every change used to run:
/// storage (attachment-aware, Aqua), selection, caret report, published
/// text, undo state, code blocks. A second controller with
/// `highlightSplicesEnabled = false` takes every action too, and the two are
/// compared after each step (large documents: once the full pass settles).
@MainActor final class HighlightSpliceControllerTests: XCTestCase {

    /// A splicing editor and a full-path one.
    static func pair(_ source: String, mode: EditorMode, configure: @escaping (MacEditorViewController) -> Void = { _ in }) -> LegacyEditorPair {
        let pair = LegacyEditorPair(source, mode: mode, configure: configure, reference: { $0.highlightSplicesEnabled = false })
        pair.compareTypingAttributesByValue = true
        return pair
    }

    // MARK: - Random editing

    func testRandomEditingMatchesTheFullPath() {
        let originalSources = EditorStorageSwapTests.corpus + [Self.taskDocument, LargeMarkdownFixture.document(scale: 0.005)]
        let sources = originalSources + FenceCorpus.all
        var random = SeededRandom(seed: highlightOracleSeed(0x4A11))
        var steps = 0, splices = 0
        var originalSteps = 0, originalSplices = 0
        var declines: [String: Int] = [:]
        for (index, source) in sources.enumerated() {
            for mode in [EditorMode.text, .highlight] {
                let pair = Self.pair(source, mode: mode)
                defer { pair.close() }
                for step in 0..<(index == originalSources.count - 1 ? 50 : 26) {
                    let action = Self.randomAction(in: pair.current, modes: [.text, .highlight], using: &random)
                    pair.perform(action)
                    steps += 1
                    if index < originalSources.count { originalSteps += 1 }
                    guard check(pair, "source \(index) \(mode) step \(step) \(action)") else { return }
                }
                splices += pair.current.highlightSpliceCount
                if index < originalSources.count { originalSplices += pair.current.highlightSpliceCount }
                for (reason, count) in pair.current.highlightDeclines { declines[reason.rawValue, default: 0] += count }
            }
        }
        print("random editing: \(steps) steps, \(splices) splices; declines \(declines.sorted { $0.value > $1.value })")
        XCTAssertGreaterThan(steps, 300)
        XCTAssertGreaterThan(originalSplices, originalSteps / 3)
    }

    /// Mode switches (Render included), settings and IME in between splices.
    func testSplicesSurviveModeSwitchesAndSettings() {
        var random = SeededRandom(seed: highlightOracleSeed(0x4A12))
        let pair = Self.pair(LargeMarkdownFixture.document(scale: 0.004), mode: .highlight)
        defer { pair.close() }
        for step in 0..<70 {
            let action: LegacyEditorPair.Action = step % 7 == 6
                ? Self.randomSetting(using: &random)
                : Self.randomAction(in: pair.current, modes: [.text, .highlight, .render], using: &random)
            pair.perform(action)
            guard check(pair, "step \(step) \(action)") else { return }
            if step % 9 == 8 {
                // Purging TextKit's element cache changes nothing else.
                pair.current.purgeTextElementCache()
                pair.settle()
                guard check(pair, "step \(step) purge") else { return }
            }
        }
    }

    // MARK: - Coverage

    /// Typing prose (letters, digits, spaces, punctuation, deleting one
    /// character) anywhere outside code blocks splices at least 90% of the time.
    func testProseKeystrokesSplice() {
        let source = LargeMarkdownFixture.document(scale: 0.01)
        for mode in [EditorMode.highlight, .text] {
            var random = SeededRandom(seed: highlightOracleSeed(0x4A13))
            let pair = Self.pair(source, mode: mode)
            defer { pair.close() }
            let controller = pair.current
            var attempts = 0, spliced = 0
            let declinesBefore = controller.highlightDeclines
            for step in 0..<70 {
                let text = controller.text as NSString
                let location = random.int(0...(text.length - 1))
                let line = text.lineRange(for: NSRange(location: location, length: 0))
                var end = NSMaxRange(line)
                while end > line.location, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
                guard end > line.location, !Self.inCodeBlock(line.location, of: text) else { continue }
                var caret = line.location + random.int(0...(end - line.location))
                if caret < end { caret = text.rangeOfComposedCharacterSequence(at: caret).location }
                let deleting = caret > line.location && random.chance(25)
                pair.perform(.caret(caret))
                let before = controller.highlightSpliceCount
                pair.perform(deleting ? .backspace : .type(["a", "Z", "7", " ", ".", ",", "'", "?", "-", "é"][random.int(0...9)]))
                attempts += 1
                if controller.highlightSpliceCount > before { spliced += 1 }
                if step % 20 == 19 { guard check(pair, "\(mode) keystroke \(step)") else { return } }
            }
            XCTAssertTrue(check(pair, "\(mode) after keystrokes"))
            let declines = controller.highlightDeclines.filter { $0.value != declinesBefore[$0.key] }
            let rate = Double(spliced) / Double(max(1, attempts))
            print("\(mode) prose keystrokes: \(spliced) of \(attempts) spliced (\(Int(rate * 100))%); declines \(declines)")
            XCTAssertGreaterThanOrEqual(rate, 0.9, "\(mode): \(spliced) of \(attempts) spliced; declines \(declines)")
        }
    }

    /// Return (with list, quote and task continuation), Backspace joining
    /// lines, Tab and Shift-Tab, and multi-line pastes splice too.
    func testLineStructureEditsSplice() {
        let source = Self.taskDocument + "\n\n" + LargeMarkdownFixture.document(scale: 0.003)
        for mode in [EditorMode.highlight, .text] {
            let pair = Self.pair(source, mode: mode)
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
            let before = controller.highlightSpliceCount
            for (step, action) in actions.enumerated() {
                pair.perform(action)
                guard check(pair, "\(mode) step \(step) \(action)") else { return }
            }
            let edits = actions.filter { if case .caret = $0 { return false }; return true }.count
            let spliced = controller.highlightSpliceCount - before
            print("\(mode) line-structure edits: \(spliced) of \(edits) spliced; declines \(controller.highlightDeclines)")
            XCTAssertGreaterThanOrEqual(spliced * 10, edits * 6, "\(mode): \(spliced) of \(edits); declines \(controller.highlightDeclines)")
        }
    }

    // MARK: - Exactness sentinel

    /// Any storage edit made outside the splice and full paths (here made
    /// straight to the storage) leaves the presentation inexact, and the next
    /// change runs the full pass. A composition commits by a splice when only
    /// it edited the storage since it began.
    func testEditsOutsideTheSplicePathsTakeTheFullPath() throws {
        for mode in [EditorMode.highlight, .text] {
            let pair = Self.pair("# Title\n\nSome **bold** text.\n\n- [ ] task\n\nLast", mode: mode)
            defer { pair.close() }
            let controller = pair.current
            pair.perform(.caret(22))
            pair.perform(.type("x"))
            XCTAssertTrue(controller.highlightPresentationIsExact, "\(mode): a splice keeps it exact")
            let splices = controller.highlightSpliceCount

            // An attribute edit straight to the storage.
            for editor in [pair.current, pair.legacy] {
                editor.listsEditor.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 3))
            }
            XCTAssertFalse(controller.highlightPresentationIsExact, "\(mode): an outside attribute edit")
            pair.perform(.type("y"))
            XCTAssertEqual(controller.highlightSpliceCount, splices, "\(mode): the next change is not spliced")
            XCTAssertTrue(controller.highlightPresentationIsExact, "\(mode): the full pass makes it exact again")
            guard check(pair, "\(mode) after an outside attribute edit") else { return }

            // A character edit straight to the storage.
            for editor in [pair.current, pair.legacy] {
                editor.listsEditor.textStorage!.replaceCharacters(in: NSRange(location: 2, length: 0), with: "Z")
            }
            XCTAssertFalse(controller.highlightPresentationIsExact, "\(mode): an outside character edit")
            pair.perform(.type("w"))
            XCTAssertEqual(controller.highlightSpliceCount, splices, "\(mode): not spliced")
            guard check(pair, "\(mode) after an outside character edit") else { return }

            // A composition only it edited the storage for commits by a splice.
            pair.perform(.compose("日本"))
            XCTAssertEqual(controller.highlightSpliceCount, splices + 1, "\(mode): a composition splices")
            XCTAssertTrue(controller.highlightPresentationIsExact, "\(mode): exact after the composition")
            guard check(pair, "\(mode) after a composition") else { return }
            pair.perform(.type("v"))
            XCTAssertEqual(controller.highlightSpliceCount, splices + 2, "\(mode): typing splices again")
            guard check(pair, "\(mode) after typing again") else { return }

            // Several marked-text steps, replacing a selection, then the commit.
            pair.perform(.select(2, 3))
            for editor in [pair.current, pair.legacy] {
                let view = editor.listsEditor
                view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                view.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                view.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            pair.settle()
            XCTAssertEqual(controller.highlightSpliceCount, splices + 3, "\(mode): a multi-step composition splices")
            guard check(pair, "\(mode) after a multi-step composition") else { return }

            // One that something else edited the storage during takes the full pass.
            for editor in [pair.current, pair.legacy] {
                let view = editor.listsEditor
                view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                view.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 1))
                view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            pair.settle()
            XCTAssertEqual(controller.highlightSpliceCount, splices + 3, "\(mode): an edit during the composition")
            XCTAssertTrue(controller.highlightPresentationIsExact, "\(mode): the full pass makes it exact")
            guard check(pair, "\(mode) after an edit during a composition") else { return }

            // A layout and display pass changes nothing the sentinel sees.
            controller.view.layoutSubtreeIfNeeded()
            controller.listsEditor.display()
            XCTAssertTrue(controller.highlightPresentationIsExact, "\(mode): display keeps it exact")
        }
    }

    /// Settings restyle in full, and splices afterwards use the new settings.
    func testSettingsChangesRestyleAndLaterSplicesUseThem() {
        let pair = Self.pair(Self.taskDocument, mode: .highlight)
        defer { pair.close() }
        let controller = pair.current
        pair.perform(.caret(10))
        let changes: [LegacyEditorPair.Action] = [.fontFamily(.sf), .fontSize(13), .lineSpacing(7), .headerSpacing(8), .largerHeadings(true),
                                                  .mode(.text), .fontFamily(.sfMono), .lineSpacing(2), .mode(.highlight)]
        for change in changes {
            pair.perform(change)
            guard check(pair, "\(change)") else { return }
            let before = controller.highlightSpliceCount
            pair.perform(.type("k"))
            XCTAssertEqual(controller.highlightSpliceCount, before + 1, "typing after \(change) splices")
            guard check(pair, "typing after \(change)") else { return }
        }
    }

    /// Checkbox clicks in Highlight find their task through the spliced tokens.
    func testCheckboxClicksAfterSplices() {
        let pair = Self.pair(Self.taskDocument, mode: .highlight)
        defer { pair.close() }
        let tasks = ["Task one", "Task two"]
        for (step, needle) in (tasks + tasks).enumerated() {
            let text = pair.current.text as NSString
            let found = text.range(of: needle)
            pair.perform(.caret(NSMaxRange(found)))
            pair.perform(.type("!"))
            let line = (pair.current.text as NSString).lineRange(for: NSRange(location: found.location, length: 0))
            pair.perform(.clickCheckbox(line.location + 3))
            guard check(pair, "step \(step) click \(needle)") else { return }
        }
        XCTAssertTrue(pair.current.text.contains("- [ ] Task one!!\n- [x] Task two!!"), pair.current.text)
    }

    // MARK: - Helpers

    static let taskDocument = """
        # Tasks

        - [ ] Task one
        - [x] Task two
        - Item one
        - Item two

        > quoted line
        > more quoted

        1. First
        2. Second

        Plain paragraph with **bold**, `code` and a [link](https://example.com).

        ```
        fenced code
        ```

        End
        """

    @discardableResult
    func check(_ pair: LegacyEditorPair, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        Self.check(pair, context, file: file, line: line)
    }

    /// The pair are the same, the presentation equals a full tokenization's,
    /// and the cached text is the storage's.
    @discardableResult
    static func check(_ pair: LegacyEditorPair, _ context: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard pair.assertSame(context, file: file, line: line) else { return false }
        if let mismatch = pair.current.highlightPresentationMismatch() {
            XCTFail("\(context): presentation \(mismatch)", file: file, line: line)
            return false
        }
        if !(pair.current.captureViewState()?.mode.usesRenderedText ?? false),
           !(pair.current.text as NSString).isEqual(to: pair.current.listsEditor.string) {
            XCTFail("\(context): cached text differs from the storage", file: file, line: line)
            return false
        }
        return true
    }

    static func inCodeBlock(_ location: Int, of text: NSString) -> Bool {
        var inFence = false, lineStart = 0
        while lineStart < text.length, lineStart <= location {
            let line = text.lineRange(for: NSRange(location: lineStart, length: 0))
            if text.substring(with: line).hasPrefix("```") { inFence.toggle() }
            if location < NSMaxRange(line) { return inFence || text.substring(with: line).hasPrefix("```") }
            lineStart = NSMaxRange(line)
        }
        return inFence
    }

    static func randomSetting(using random: inout SeededRandom) -> LegacyEditorPair.Action {
        switch random.int(0...4) {
        case 0: .fontFamily([.vulfMonoCode, .sfMono, .sf][random.int(0...2)])
        case 1: .fontSize([12, 14, 16][random.int(0...2)])
        case 2: .lineSpacing([2, 4, 6][random.int(0...2)])
        case 3: .headerSpacing([0, 8][random.int(0...1)])
        default: .largerHeadings(random.chance(50))
        }
    }

    /// A random editing action: mostly typing (prose and syntax), with line
    /// structure keys, pastes, undo and redo, caret moves and selections,
    /// compositions, checkbox clicks, formatting and mode switches.
    static func randomAction(in controller: MacEditorViewController, modes: [EditorMode], syntaxPercent: Int = 25,
                             using random: inout SeededRandom) -> LegacyEditorPair.Action {
        let prose = ["a", "Z", "7", " ", ".", ",", "é", "🌱", "word "]
        let syntax = ["`", "[", "]", "(", ")", "*", "_", "#", "> ", "- ", "|", "~", "\\", "![", "]:", "```", "---", "<b>", "- [ ] "]
        let pastes = ["line one\nline two", "\n\n", "- a\n- b\n", "```\ncode\n```\n", "# H\n\ntext"]
        let text = controller.text as NSString
        let location = random.int(0...text.length)
        switch random.int(0...99) {
        case 0..<40:
            return .type(random.chance(syntaxPercent) ? syntax[random.int(0...(syntax.count - 1))] : prose[random.int(0...(prose.count - 1))])
        case 40..<47: return .returnKey
        case 47..<55: return .backspace
        case 55..<58: return .tab
        case 58..<60: return .backtab
        case 60..<63: return .type(pastes[random.int(0...(pastes.count - 1))])
        case 63..<68: return .undo
        case 68..<71: return .redo
        case 71..<83: return .caret(location)
        case 83..<85: return .select(location, random.int(0...30))
        case 85..<87: return .compose(["日本", "é"][random.int(0...1)])
        case 87..<90:
            var tasks: [Int] = []
            var search = NSRange(location: 0, length: text.length)
            while tasks.count < 20 {
                let found = text.range(of: "- [", options: [], range: search)
                guard found.location != NSNotFound else { break }
                tasks.append(found.location + 3)
                search = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
            return tasks.isEmpty ? .caret(location) : .clickCheckbox(tasks[random.int(0...(tasks.count - 1))])
        case 90..<93: return .bold
        case 93..<95: return .checkbox
        case 95..<97: return .indent
        default: return .mode(modes[random.int(0...(modes.count - 1))])
        }
    }
}
#endif
