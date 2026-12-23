//
//  FormatMenuView.swift
//  TorreyEditor
//
//  The Format menu: every Markdown formatting action in two rows of icons.
//

import SwiftUI

/// Content for the Format button's popover or sheet.
///
/// Two rows hold the text styles, inline styles, lists, blocks and indentation. A third
/// appears only while the cursor is in a table that can be edited. The formats of the
/// current line or selection are tinted. The menu stays open while formats are applied.
public struct FormatMenuView: View {
    /// - Parameter dismiss: Closes the menu. Called on the VoiceOver escape gesture and, on
    ///   macOS, when a key meant for the document is typed.
    public init(actions: EditorActions, tableContext: TableContext? = nil, isRenderMode: Bool = false, dismiss: @escaping () -> Void = {}) {
        self.actions = actions; self.tableContext = tableContext; self.isRenderMode = isRenderMode; self.dismiss = dismiss
    }

    let actions: EditorActions
    /// The table (if any) enclosing the cursor.
    var tableContext: TableContext? = nil
    /// Table structure editing still requires a source mode.
    var isRenderMode = false
    var dismiss: () -> Void = {}

    /// Counts the applied actions: the editor's formats are not observable.
    @State private var applied = 0

    public var body: some View {
        let _ = applied
        let formats = actions.activeFormats()
        let bold = isOn("**", formats)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                button("Title", text: "H1", isOn: formats.paragraph == .heading(level: 1)) { actions.toggleHeading(1) }
                button("Subtitle", text: "H2", isOn: formats.paragraph == .heading(level: 2)) { actions.toggleHeading(2) }
                button("Heading", text: "H3", isOn: formats.paragraph == .heading(level: 3)) { actions.toggleHeading(3) }
                inlineButton("Bold", symbol: "bold", marker: "**", formats, action: actions.toggleBold)
                    .startsGroup(besideHighlight: bold || formats.paragraph == .heading(level: 3))
                inlineButton("Italic", symbol: "italic", marker: "*", formats, action: actions.toggleItalic)
                inlineButton("Strikethrough", symbol: "strikethrough", marker: "~~", formats, action: actions.toggleStrikethrough)
                inlineButton("Inline Code", symbol: "chevron.left.forwardslash.chevron.right", marker: "`", formats,
                             action: actions.toggleInlineCode)
            }
            HStack(spacing: 0) {
                button("Checklist", symbol: "checklist", isOn: formats.paragraph == .checklist, action: actions.toggleChecklist)
                button("Bullet List", symbol: "list.bullet", isOn: formats.paragraph == .bulletedList, action: actions.toggleUnorderedList)
                button("Numbered List", symbol: "list.number", isOn: formats.paragraph == .numberedList, action: actions.toggleOrderedList)
                button("Quote", symbol: "quote.opening", isOn: formats.paragraph == .quote, action: actions.toggleBlockquoteLines)
                    .startsGroup(besideHighlight: formats.paragraph == .quote || formats.paragraph == .numberedList)
                button("Code Block", symbol: "curlybraces", isOn: formats.paragraph == .codeBlock, action: actions.insertCodeBlock)
                button("Outdent", symbol: "decrease.indent", action: actions.outdent)
                    .startsGroup(besideHighlight: formats.paragraph == .codeBlock)
                button("Indent", symbol: "increase.indent", action: actions.indent)
            }
            if let tableContext, !isRenderMode { tableRow(tableContext) }
        }
        // Seven icons share the width; larger sizes use the large content viewer.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(Metrics.padding)
        #if os(iOS)
        .frame(idealWidth: 340, maxWidth: 420)
        #else
        .frame(width: 264)
        .background(TypingResumer(dismiss: dismiss, focusEditor: actions.focusEditor))
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, dismiss)
    }

    private func tableRow(_ table: TableContext) -> some View {
        VStack(spacing: Metrics.tableSpacing) {
            Divider().padding(.top, Metrics.tableSpacing)
            HStack(spacing: Metrics.tableSpacing) {
                Text("Table").foregroundStyle(.secondary)
                Spacer()
                Menu("Row") {
                    Button("Insert Above") { apply(actions.insertTableRowAbove) }
                    Button("Insert Below") { apply(actions.insertTableRowBelow) }
                    Button("Delete Row", role: .destructive) { apply(actions.deleteTableRow) }
                        .disabled(!table.canDeleteRow)
                }
                .accessibilityLabel("Table Row")
                Menu("Column") {
                    Button("Insert Left") { apply(actions.insertTableColumnBefore) }
                    Button("Insert Right") { apply(actions.insertTableColumnAfter) }
                    Button("Delete Column", role: .destructive) { apply(actions.deleteTableColumn) }
                        .disabled(!table.canDeleteColumn)
                }
                .accessibilityLabel("Table Column")
            }
            .menuStyle(.button)
            .buttonStyle(FormatTextButtonStyle())
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, Metrics.cellInset + 6)
        }
    }

    private func apply(_ action: () -> Void) {
        action()
        applied += 1
    }

    private func inlineButton(_ title: String, symbol: String, marker: String, _ formats: ActiveFormats,
                              action: @escaping () -> Void) -> some View {
        button(title, symbol: symbol, isOn: isOn(marker, formats), action: action)
    }

    private func isOn(_ marker: String, _ formats: ActiveFormats) -> Bool {
        formats.inlineMarkers.contains(marker) || actions.isTypingStyleActive(marker)
    }

    /// A button showing `symbol`, or `text` drawn at a symbol's size.
    private func button(_ title: String, symbol: String? = nil, text: String? = nil, isOn: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button { apply(action) } label: {
            if let symbol { Image(systemName: symbol) } else { Text(text ?? title) }
        }
        .buttonStyle(FormatIconButtonStyle(isOn: isOn))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        #if os(iOS)
        .accessibilityShowsLargeContentViewer {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        #endif
    }
}

// MARK: - Sub-components

private enum Metrics {
    #if os(iOS)
    static let padding: CGFloat = 12
    static let cellHeight: CGFloat = 44
    static let cellInset: CGFloat = 2
    static let highlight = CGSize(width: 44, height: 36)
    static let cornerRadius: CGFloat = 10
    static let tableSpacing: CGFloat = 6
    static let accent = Color(uiColor: .appAccent)
    static let separator = Color(uiColor: .separator)
    #else
    static let padding: CGFloat = 10
    static let cellHeight: CGFloat = 30
    static let cellInset: CGFloat = 1
    static let highlight = CGSize(width: 34, height: 26)
    static let cornerRadius: CGFloat = 6
    static let tableSpacing: CGFloat = 4
    static let accent = Color(nsColor: .appAccent)
    static let separator = Color(nsColor: .separatorColor)
    #endif
}

private extension View {
    /// A hairline before the first button of a group, left out where a highlight already
    /// separates the two.
    func startsGroup(besideHighlight: Bool) -> some View {
        overlay(alignment: .leading) {
            if !besideHighlight {
                Metrics.separator.frame(width: 1, height: Metrics.cellHeight * 0.45).allowsHitTesting(false)
            }
        }
    }
}

/// An icon with no background until it is on, pressed or under the pointer.
private struct FormatIconButtonStyle: ButtonStyle {
    let isOn: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .lineLimit(1)
            .foregroundStyle(isOn ? Metrics.accent : Color.primary)
            .frame(maxWidth: Metrics.highlight.width, minHeight: Metrics.highlight.height, maxHeight: Metrics.highlight.height)
            .background(fill(pressed: configuration.isPressed), in: .rect(cornerRadius: Metrics.cornerRadius))
            .padding(.horizontal, Metrics.cellInset)
            .frame(maxWidth: .infinity, minHeight: Metrics.cellHeight)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }

    private func fill(pressed: Bool) -> Color {
        if isOn { return Metrics.accent.opacity(pressed ? 0.24 : 0.14) }
        return Color.primary.opacity(pressed ? 0.1 : isHovered ? 0.06 : 0)
    }
}

/// The table row's pull-down buttons: a title and a chevron.
private struct FormatTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.label
            Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 8)
        .frame(minHeight: Metrics.highlight.height)
        .background(Color.primary.opacity(configuration.isPressed ? 0.1 : 0), in: .rect(cornerRadius: Metrics.cornerRadius))
        .contentShape(.rect)
    }
}

#if os(macOS)
/// Typing with the popover open closes it and goes to the document, so choosing Bold and
/// typing works. The document's window can stay the key one, but with keyboard navigation
/// the popover's buttons take its focus.
struct TypingResumer: NSViewRepresentable {
    let dismiss: () -> Void
    let focusEditor: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        view.dismiss = dismiss
        view.focusEditor = focusEditor
    }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var dismiss: () -> Void = {}
        var focusEditor: () -> Void = {}
        private var monitor: Any?
        private var isDismissing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            isDismissing = false
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.resume(with: event) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Whether `event` was dealt with here. The event can name either window, and keys go
        /// on arriving while the popover closes. Shortcuts are left to the menu bar.
        func resume(with event: NSEvent) -> Bool {
            guard let window, let document = documentWindow(of: window),
                  window.isKeyWindow || [window, document].contains(event.window ?? NSApp.keyWindow),
                  !event.modifierFlags.contains(.command),
                  isDismissing || !FormatMenuKeys.belongsToMenu(event, keyboardNavigation: NSApp.isFullKeyboardAccessEnabled) else { return false }
            if !isDismissing {
                isDismissing = true
                dismiss()
                document.makeKey()
                focusEditor()
            }
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: event.modifierFlags,
                                             timestamp: event.timestamp, windowNumber: document.windowNumber, context: nil,
                                             characters: event.characters ?? "",
                                             charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                             isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
            document.sendEvent(key)
            return true
        }

        /// The popover never becomes main. In full screen its parent can be the toolbar's window.
        private func documentWindow(of popover: NSWindow) -> NSWindow? {
            sequence(first: popover, next: \.parent).dropFirst().first(where: \.canBecomeMain) ?? NSApp.mainWindow
        }
    }
}

enum FormatMenuKeys {
    /// Escape always closes the menu. Tab, Space, Return and the arrows act on it only while
    /// keyboard navigation can focus its buttons.
    static func belongsToMenu(_ event: NSEvent, keyboardNavigation: Bool) -> Bool {
        switch event.keyCode {
        case 53: true
        case 48, 49, 36, 76, 123...126: keyboardNavigation
        default: false
        }
    }
}
#endif

// MARK: - Preview

#if DEBUG
#Preview {
    FormatMenuView(
        actions: EditorActions(
            toggleBold: {}, toggleItalic: {},
            indent: {}, outdent: {},
            toggleCheckbox: {}, insertLink: {},
            toggleHeading: { _ in }, toggleStrikethrough: {},
            toggleInlineCode: {}, insertCodeBlock: {},
            toggleBlockquote: {}, toggleBlockquoteLines: {},
            toggleUnorderedList: {}, toggleOrderedList: {},
            goToSourceLocation: { _ in },
            insertTableRowAbove: {}, insertTableRowBelow: {},
            deleteTableRow: {}, insertTableColumnBefore: {},
            insertTableColumnAfter: {}, deleteTableColumn: {}
        )
    )
    .padding()
}
#endif
