#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

func highlightOracleSeed(_ base: UInt64) -> UInt64 {
    base ^ (UInt64(ProcessInfo.processInfo.environment["TORREY_HIGHLIGHT_ORACLE_SEED"] ?? "") ?? 0)
}

/// Attachment-aware comparison of editor storage, for oracles that compare an
/// editor path with the path it replaced.
///
/// Strings must be equal. Attribute runs compare value by value with
/// `isEqual`, except:
/// - attachments, which every render makes anew: checkboxes compare bounds,
///   image size, `isTemplate` and accessibility description; photos compare
///   bounds and image identity;
/// - colors, which each editor's theme may make as its own dynamic instances:
///   they compare by their resolved light and dark values;
/// - fonts, which compare by name and size when not equal (two editors can
///   get different instances of the same fallback font).
/// Both sides are read in the aqua appearance.
enum EditorStorageComparison {
    static func difference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        var result: String?
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            result = unpinnedDifference(a, b)
        }
        return result
    }

    private static func unpinnedDifference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
        guard (a.string as NSString).isEqual(to: b.string) else {
            let x = a.string as NSString, y = b.string as NSString
            var index = 0
            while index < min(x.length, y.length), x.character(at: index) == y.character(at: index) { index += 1 }
            let start = max(0, index - 20)
            return "text differs at \(index) (lengths \(x.length) vs \(y.length)): "
                + "\(x.substring(with: NSRange(location: start, length: min(60, x.length - start))).debugDescription) vs "
                + "\(y.substring(with: NSRange(location: start, length: min(60, y.length - start))).debugDescription)"
        }
        var location = 0
        while location < a.length {
            var first = NSRange(), second = NSRange()
            let x = a.attributes(at: location, effectiveRange: &first)
            let y = b.attributes(at: location, effectiveRange: &second)
            if let key = Set(x.keys).union(y.keys).sorted(by: { $0.rawValue < $1.rawValue }).first(where: { !same($0, x[$0], y[$0]) }) {
                return "\(key.rawValue) at \(location) of \(a.length): \(String(describing: x[key])) vs \(String(describing: y[key]))"
            }
            location = min(NSMaxRange(first), NSMaxRange(second))
        }
        return nil
    }

    private static func same(_ key: NSAttributedString.Key, _ x: Any?, _ y: Any?) -> Bool {
        if key == .attachment {
            guard let x = x as? NSTextAttachment, let y = y as? NSTextAttachment else { return x == nil && y == nil }
            if x === y { return true }
            guard x.bounds == y.bounds else { return false }
            switch (x.image, y.image) {
            case (nil, nil): return true
            case let (p?, q?):
                if p === q { return true }
                return p.size == q.size && p.isTemplate == q.isTemplate && p.accessibilityDescription == q.accessibilityDescription
            default: return false
            }
        }
        if let x = x as? NSColor, let y = y as? NSColor {
            if x.isEqual(y) { return true }
            return [NSAppearance.Name.aqua, .darkAqua].allSatisfy { name in
                var equal = false
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    equal = x.usingColorSpace(.sRGB) == y.usingColorSpace(.sRGB)
                }
                return equal
            }
        }
        if let x = x as? NSFont, let y = y as? NSFont {
            return x.isEqual(y) || (x.fontName == y.fontName && x.pointSize == y.pointSize)
        }
        return (x as? NSObject)?.isEqual(y) ?? (y == nil)
    }
}

/// Two editors fed the same actions: one on the current paths, one with
/// `legacyFullPaths`, compared after every step.
@MainActor final class LegacyEditorPair {
    enum Action: CustomStringConvertible {
        case type(String), returnKey, tab, backtab, backspace, undo, redo
        case caret(Int), select(Int, Int), mode(EditorMode)
        case bold, checkbox, indent, compose(String)
        /// A Highlight checkbox click at a source location (`toggleHighlightCheckbox(at:)`).
        case clickCheckbox(Int)
        case fontFamily(FontFamily), fontSize(CGFloat), lineSpacing(CGFloat), headerSpacing(CGFloat), largerHeadings(Bool)
        /// A Render checkbox click on the `n`th task (`toggleRenderCheckbox(at:)`).
        case renderCheckbox(Int)
        /// `showSyntaxForActiveBlock`, `imagesEnabled`, `headerSizes`, `flowParagraphsInRender`.
        case showSyntax(Bool), images(Bool), headerSizes(Bool), flow(Bool)
        /// A text view command by selector name (`moveDown:`, `moveWordRight:`, ...).
        case command(String)

        var description: String {
            switch self {
            case .type(let text): "type \(text.debugDescription)"
            case .returnKey: "return"
            case .tab: "tab"
            case .backtab: "backtab"
            case .backspace: "backspace"
            case .undo: "undo"
            case .redo: "redo"
            case .caret(let location): "caret \(location)"
            case .select(let location, let length): "select \(location)+\(length)"
            case .mode(let mode): "mode \(mode)"
            case .bold: "bold"
            case .checkbox: "checkbox"
            case .indent: "indent"
            case .compose(let text): "compose \(text)"
            case .clickCheckbox(let location): "click checkbox \(location)"
            case .fontFamily(let family): "font \(family.rawValue)"
            case .fontSize(let size): "font size \(size)"
            case .lineSpacing(let spacing): "line spacing \(spacing)"
            case .headerSpacing(let spacing): "header spacing \(spacing)"
            case .largerHeadings(let larger): "larger headings \(larger)"
            case .renderCheckbox(let index): "render checkbox \(index)"
            case .showSyntax(let shows): "show syntax \(shows)"
            case .images(let enabled): "images \(enabled)"
            case .headerSizes(let sizes): "header sizes \(sizes)"
            case .flow(let flows): "flow \(flows)"
            case .command(let name): name
            }
        }
    }

    let current: MacEditorViewController
    let legacy: MacEditorViewController
    /// Compares the typing attributes value by value, not only their keys.
    var compareTypingAttributesByValue = false
    private let windows: [NSWindow]
    private(set) var published: [String?] = [nil, nil]
    private(set) var carets: [[CaretPosition]] = [[], []]

    /// `reference` configures the second editor (by default the legacy
    /// paths), `configure` both (before any text).
    init(_ source: String, mode: EditorMode, showsRawBlock: Bool = true, size: NSSize = NSSize(width: 600, height: 500),
         configure: (MacEditorViewController) -> Void = { _ in },
         reference: (MacEditorViewController) -> Void = { $0.legacyFullPaths = true }) {
        var made: [(NSWindow, MacEditorViewController)] = []
        for isReference in [false, true] {
            let controller = MacEditorViewController()
            configure(controller)
            if isReference { reference(controller) }
            controller.showSyntaxForActiveBlock = showsRawBlock
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(size)
            controller.text = source
            controller.setMode(mode)
            window.makeFirstResponder(controller.listsEditor)
            controller.view.layoutSubtreeIfNeeded()
            made.append((window, controller))
        }
        current = made[0].1
        legacy = made[1].1
        windows = made.map(\.0)
        for (index, controller) in [current, legacy].enumerated() {
            controller.onTextChange = { [weak self] in self?.published[index] = $0 }
            controller.onCaretPositionChange = { [weak self] in self?.carets[index].append($0) }
        }
    }

    func close() {
        for (window, controller) in zip(windows, [current, legacy]) {
            window.close()
            controller.finishEditingSession()
        }
    }

    func perform(_ action: Action) {
        carets = [[], []]
        for controller in [current, legacy] { Self.perform(action, on: controller) }
        settle()
    }

    /// Runs the deferred main-queue hops and a layout pass, as the next redraw would.
    func settle() {
        for controller in [current, legacy] {
            RunLoop.main.run(until: Date())
            controller.view.layoutSubtreeIfNeeded()
            controller.listsEditor.displayIfNeeded()
        }
    }

    static func perform(_ action: Action, on controller: MacEditorViewController) {
        let view = controller.listsEditor
        let length = (view.string as NSString).length
        switch action {
        case .type(let text): view.insertText(text, replacementRange: view.selectedRange())
        case .returnKey: view.insertNewline(nil)
        case .tab: view.insertTab(nil)
        case .backtab: view.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        case .backspace: view.deleteBackward(nil)
        case .undo: if view.undoManager?.canUndo == true { view.undoManager?.undo() }
        case .redo: if view.undoManager?.canRedo == true { view.undoManager?.redo() }
        case .caret(let location): controller.goToSourceLocation(location)
        case .select(let location, let selected):
            let start = min(location, length)
            view.setSelectedRange(NSRange(location: start, length: min(selected, length - start)))
        case .mode(let mode): controller.setMode(mode)
        case .bold: controller.toggleMarkdownWrapper("**")
        case .checkbox: controller.toggleCheckboxOnCurrentLine()
        case .indent: controller.indentLines()
        case .compose(let text):
            view.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                               replacementRange: view.selectedRange())
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        case .clickCheckbox(let location): controller.toggleHighlightCheckbox(at: min(location, length))
        case .fontFamily(let family): controller.fontFamily = family
        case .fontSize(let size): controller.fontSize = size
        case .lineSpacing(let spacing): controller.lineSpacing = spacing
        case .headerSpacing(let spacing): controller.headerSpacing = spacing
        case .largerHeadings(let larger): controller.highlightHeaderSizes = larger
        case .renderCheckbox(let index): controller.toggleRenderCheckbox(at: index)
        case .showSyntax(let shows): controller.showSyntaxForActiveBlock = shows
        case .images(let enabled): controller.imagesEnabled = enabled
        case .headerSizes(let sizes): controller.headerSizes = sizes
        case .flow(let flows): controller.flowParagraphsInRender = flows
        case .command(let name): view.doCommand(by: NSSelectorFromString(name))
        }
    }

    /// Every difference between the two editors, or an empty list.
    func differences() -> [String] {
        let a = current, b = legacy
        let viewA = a.listsEditor, viewB = b.listsEditor
        var differences: [String] = []
        if !(a.text as NSString).isEqual(to: b.text) { differences.append("text") }
        if let difference = EditorStorageComparison.difference(viewA.attributedString(), viewB.attributedString()) {
            differences.append("storage: \(difference)")
        }
        if viewA.selectedRange() != viewB.selectedRange() { differences.append("selection \(viewA.selectedRange()) vs \(viewB.selectedRange())") }
        if a.sourceInsertionLocation != b.sourceInsertionLocation { differences.append("source caret") }
        if viewA.undoManager?.canUndo != viewB.undoManager?.canUndo || viewA.undoManager?.canRedo != viewB.undoManager?.canRedo {
            differences.append("undo availability")
        }
        if viewA.undoManager?.undoActionName != viewB.undoManager?.undoActionName { differences.append("undo name") }
        if published[0].map({ $0 as NSString }) != published[1].map({ $0 as NSString }) { differences.append("published text") }
        if carets[0].last != carets[1].last { differences.append("caret report \(String(describing: carets[0].last)) vs \(String(describing: carets[1].last))") }
        if viewA.codeBlockRanges != viewB.codeBlockRanges { differences.append("code blocks") }
        if viewA.codeBlockPanels != viewB.codeBlockPanels { differences.append("code panels") }
        if viewA.blockquoteBars.map({ [$0.range.location, $0.range.length, $0.nestingLevel] })
            != viewB.blockquoteBars.map({ [$0.range.location, $0.range.length, $0.nestingLevel] }) { differences.append("quote bars") }
        if viewA.tableLayouts.map({ [$0.fullRange, $0.headerRange] }) != viewB.tableLayouts.map({ [$0.fullRange, $0.headerRange] }) {
            differences.append("tables")
        }
        if viewA.codeCopyBlocks.map(\.range) != viewB.codeCopyBlocks.map(\.range)
            || viewA.codeCopyBlocks.map(\.text) != viewB.codeCopyBlocks.map(\.text) { differences.append("code copy blocks") }
        if viewA.typingAttributes.keys.count != viewB.typingAttributes.keys.count { differences.append("typing attributes") }
        if compareTypingAttributesByValue,
           let difference = EditorStorageComparison.difference(NSAttributedString(string: "x", attributes: viewA.typingAttributes),
                                                               NSAttributedString(string: "x", attributes: viewB.typingAttributes)) {
            differences.append("typing attributes: \(difference)")
        }
        return differences
    }

    @discardableResult
    func assertSame(_ context: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let found = differences()
        guard found.isEmpty else {
            XCTFail("\(context()): \(found.joined(separator: "; "))", file: file, line: line)
            return false
        }
        return true
    }

    /// A random editing action: mostly typing, with structural keys, caret
    /// moves, selections, undo and redo, formatting and mode switches.
    static func randomAction(sourceLength: Int, modes: [EditorMode], using random: inout SeededRandom) -> Action {
        let keys = ["a", "Q", " ", ".", "-", "*", "_", "`", "[", "]", "(", ")", "#", ">", "|", "é", "🌱", "x y", "\\", "~"]
        let location = random.int(0...max(0, sourceLength))
        switch random.int(0...99) {
        case 0..<40: return .type(keys[random.int(0...(keys.count - 1))])
        case 40..<46: return .returnKey
        case 46..<49: return .tab
        case 49..<57: return .backspace
        case 57..<63: return .undo
        case 63..<66: return .redo
        case 66..<80: return .caret(location)
        case 80..<84: return .select(location, random.int(0...40))
        case 84..<88: return .mode(modes[random.int(0...(modes.count - 1))])
        case 88..<91: return .bold
        case 91..<94: return .checkbox
        case 94..<96: return .indent
        case 96..<98: return .backtab
        default: return .compose(["日本", "é"][random.int(0...1)])
        }
    }
}
#endif
