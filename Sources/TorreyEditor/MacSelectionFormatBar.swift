//
//  MacSelectionFormatBar.swift
//  TorreyEditor
//
//  The small floating bar the macOS editor shows just above a text selection:
//  Subtitle, Heading, Checklist and Code Block, the Format popover's own actions.
//

#if os(macOS)
import AppKit

/// A compact glass capsule of four text buttons that the editor floats above a selection
/// (`MacEditorViewController.showsSelectionFormatBar`). Its buttons never take focus, so the
/// text view keeps its selection while they apply.
final class MacSelectionFormatBar: NSView {
    /// The bar's buttons, in order.
    enum Action: CaseIterable {
        case subtitle, heading, checklist, codeBlock

        var title: String {
            switch self {
            case .subtitle: "Subtitle"
            case .heading: "Heading"
            case .checklist: "Checklist"
            case .codeBlock: "Code Block"
            }
        }

        /// The button's accessibility identifier.
        var identifier: String {
            switch self {
            case .subtitle: "selectionFormatSubtitle"
            case .heading: "selectionFormatHeading"
            case .checklist: "selectionFormatChecklist"
            case .codeBlock: "selectionFormatCodeBlock"
            }
        }

        var toolTip: String {
            switch self {
            case .subtitle: "Make the selected lines a subtitle"
            case .heading: "Make the selected lines a heading"
            case .checklist: "Turn the selected lines into a checklist"
            case .codeBlock: "Put the selection in a code block"
            }
        }
    }

    /// Called with the action of the button the user clicked.
    var onAction: ((Action) -> Void)?
    /// Receives scroll-wheel events over the bar (the editor's scroll view), so the document
    /// still scrolls under it.
    weak var scrollTarget: NSView?
    /// Each action's button.
    private(set) var buttons: [Action: NSButton] = [:]

    private let glass = NSGlassEffectView()
    /// The bar is at least this tall; it grows only if its buttons need more.
    private static let minimumHeight: CGFloat = 28

    init() {
        super.init(frame: .zero)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 2
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        for (index, action) in Action.allCases.enumerated() {
            let button = NSButton(title: action.title, target: self, action: #selector(buttonClicked(_:)))
            button.tag = index
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.focusRingType = .none
            // A click must never take focus from the text view (see `CodeCopyButton`):
            // hit-testing still routes it here and the action still fires.
            button.refusesFirstResponder = true
            button.toolTip = action.toolTip
            button.setAccessibilityLabel(action.title)
            button.setAccessibilityIdentifier(action.identifier)
            row.addArrangedSubview(button)
            buttons[action] = button
        }
        // Sized once, from the row's fitting size: the titles never change.
        let fitting = row.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: max(Self.minimumHeight, ceil(fitting.height) + 4))
        setFrameSize(size)
        row.frame = NSRect(origin: .zero, size: size)
        row.autoresizingMask = [.width, .height]
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        glass.style = .regular
        glass.cornerRadius = size.height / 2
        glass.contentView = row
        addSubview(glass)
        // The text view sets its I-beam from a cursor-update tracking area, so the bar has one too.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))

        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Format Selection")
        setAccessibilityIdentifier("selectionFormatBar")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        guard Action.allCases.indices.contains(sender.tag) else { return }
        onAction?(Action.allCases[sender.tag])
    }

    // MARK: - Events

    /// Swallows clicks on the bar between its buttons.
    override func mouseDown(with event: NSEvent) {}

    override func scrollWheel(with event: NSEvent) {
        if let scrollTarget {
            scrollTarget.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// The text view's I-beam ends at the bar.
    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    // MARK: - Placement

    /// Where a bar of `barSize` goes for `selection`, in the coordinates of the bar's
    /// superview, which are unflipped. It is centred on `anchor` (the first selected word),
    /// or without one (nil or null) on the part of the selection inside `visible`, and kept
    /// `margin` inside `visible`. It goes `gap` above the part of the selection inside
    /// `visible`; below it when there is no room above; otherwise inside the top of `visible`,
    /// over the selection. Nil when the selection is outside `visible`. A selection may have
    /// no width (a selected bare newline). The origin is rounded to whole points.
    nonisolated static func placement(barSize: NSSize, selection: NSRect, anchor: NSRect? = nil, visible: NSRect,
                                      gap: CGFloat = 6, margin: CGFloat = 6) -> NSRect? {
        guard !selection.isNull, !visible.isNull else { return nil }
        let minX = max(selection.minX, visible.minX), maxX = min(selection.maxX, visible.maxX)
        let minY = max(selection.minY, visible.minY), maxY = min(selection.maxY, visible.maxY)
        guard minX <= maxX, minY < maxY else { return nil }
        let shown = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        let centerX = anchor.flatMap { $0.isNull ? nil : $0.midX } ?? shown.midX
        let leftmost = visible.minX + margin, rightmost = visible.maxX - margin - barSize.width
        let x = rightmost < leftmost ? visible.midX - barSize.width / 2
            : min(max(centerX - barSize.width / 2, leftmost), rightmost)

        let above = shown.maxY + gap, below = shown.minY - gap - barSize.height
        let y: CGFloat
        if above + barSize.height <= visible.maxY - margin {
            y = above
        } else if below >= visible.minY + margin {
            y = below
        } else {
            y = visible.maxY - margin - barSize.height
        }
        return NSRect(x: x.rounded(), y: y.rounded(), width: barSize.width, height: barSize.height)
    }

    /// Whether `word`, a range of `string`, lies in its line's list prefix, after any
    /// blockquote markers: an ordered item's number or a task's `x`, which the bar never
    /// centres on. The prefix is the one Backspace and the caret use
    /// (`InputRules.fullListPrefixLength`). Only 256 UTF-16 units before the word and 256 from
    /// its line's start are read, so a word deeper in its line is never in a prefix.
    nonisolated static func isInListMarker(_ word: NSRange, in string: NSString) -> Bool {
        let reach = max(0, word.location - 256)
        let previousBreak = string.rangeOfCharacter(from: .newlines, options: .backwards,
                                                    range: NSRange(location: reach, length: word.location - reach))
        guard previousBreak.location != NSNotFound || reach == 0 else { return false }
        let lineStart = previousBreak.location == NSNotFound ? 0 : NSMaxRange(previousBreak)
        let head = NSRange(location: lineStart, length: min(256, string.length - lineStart))
        let lineBreak = string.rangeOfCharacter(from: .newlines, range: head)
        let lineEnd = lineBreak.location == NSNotFound ? NSMaxRange(head) : lineBreak.location
        let line = string.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart)) as NSString
        // Blockquote markers come off first: `>1.`, `> 1.` or `> > 1.`, after any indentation.
        func isBlank(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }
        var index = 0, quote = 0
        while index < line.length, isBlank(line.character(at: index)) { index += 1 }
        while index < line.length, line.character(at: index) == 0x3E {
            index += 1
            while index < line.length, isBlank(line.character(at: index)) { index += 1 }
            quote = index
        }
        let prefix = InputRules.fullListPrefixLength(line.substring(from: quote))
        return prefix > 0 && word.location < lineStart + quote + prefix
    }
}
#endif
