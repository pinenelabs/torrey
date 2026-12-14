//
//  FormatMenuView.swift
//  TorreyEditor
//
//  Popover presenting Markdown formatting actions inspired by rich text editors.
//

import SwiftUI

/// Popover content for the Format toolbar button.
/// Organised into Titles, Inline, Blocks, and Indent sections.
public struct FormatMenuView: View {
    public init(actions: EditorActions, tableContext: TableContext? = nil, isRenderMode: Bool = false, dismiss: @escaping () -> Void = {}) {
        self.actions = actions; self.tableContext = tableContext; self.isRenderMode = isRenderMode; self.dismiss = dismiss
    }

    let actions: EditorActions
    /// The table (if any) enclosing the cursor. Drives the TABLE section's
    /// enabled/disabled state; nil hides nothing but disables every pill.
    var tableContext: TableContext? = nil
    /// Table structure editing still requires a source mode.
    var isRenderMode = false
    /// Dismiss the popover after a tap.
    var dismiss: () -> Void = {}

    // MARK: - Metrics

    private let sectionSpacing: CGFloat = 16
    private let itemSpacing: CGFloat = 6

    public var body: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {

            // ── TITLES ──────────────────────────────────
            SectionHeader("TITLES")
            HStack(spacing: itemSpacing) {
                FormatPillButton("Title", shortcut: "⌘1") {
                    actions.toggleHeading(1); dismiss()
                }
                FormatPillButton("Subtitle", shortcut: "⌘2") {
                    actions.toggleHeading(2); dismiss()
                }
                FormatPillButton("Heading", shortcut: "⌘3") {
                    actions.toggleHeading(3); dismiss()
                }
            }

            // ── INLINE ──────────────────────────────────
            HStack(spacing: 0) {
                FormatGridButton(systemImage: "bold", label: "Bold",
                                 selected: actions.isTypingStyleActive("**")) {
                    actions.toggleBold(); dismiss()
                }
                FormatGridButton(systemImage: "italic", label: "Italic",
                                 selected: actions.isTypingStyleActive("*")) {
                    actions.toggleItalic(); dismiss()
                }
                FormatGridButton(systemImage: "strikethrough", label: "Strikethrough",
                                 selected: actions.isTypingStyleActive("~~")) {
                    actions.toggleStrikethrough(); dismiss()
                }
                FormatGridButton(systemImage: "chevron.left.forwardslash.chevron.right", label: "Inline Code",
                                 selected: actions.isTypingStyleActive("`")) {
                    actions.toggleInlineCode(); dismiss()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // ── BLOCKS ──────────────────────────────────
            HStack(spacing: 0) {
                FormatGridButton(systemImage: "checkmark.square", label: "Checkbox") {
                    actions.toggleCheckbox(); dismiss()
                }
                FormatGridButton(systemImage: "text.quote", label: "Blockquote") {
                    actions.toggleBlockquote(); dismiss()
                }
                FormatGridButton(systemImage: "list.bullet", label: "Bullet List") {
                    actions.toggleUnorderedList(); dismiss()
                }
                FormatGridButton(systemImage: "list.number", label: "Numbered List") {
                    actions.toggleOrderedList(); dismiss()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // ── INDENT ──────────────────────────────────
            HStack(spacing: 0) {
                FormatGridButton(systemImage: "decrease.indent", label: "Outdent") {
                    actions.outdent(); dismiss()
                }
                FormatGridButton(systemImage: "increase.indent", label: "Indent") {
                    actions.indent(); dismiss()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // ── BLOCKS ──────────────────────────────────
            SectionHeader("BLOCKS")
            HStack(spacing: itemSpacing) {
                FormatPillButton("Quote") {
                    actions.toggleBlockquoteLines(); dismiss()
                }
                FormatPillButton("Code") {
                    actions.insertCodeBlock(); dismiss()
                }
            }

            // ── TABLE ──────────────────────────────────
            SectionHeader("TABLE")
            HStack(spacing: itemSpacing) {
                FormatPillButton("Row Above") {
                    actions.insertTableRowAbove(); dismiss()
                }
                .disabled(isRenderMode || tableContext == nil)
                FormatPillButton("Row Below") {
                    actions.insertTableRowBelow(); dismiss()
                }
                .disabled(isRenderMode || tableContext == nil)
                FormatPillButton("Delete Row") {
                    actions.deleteTableRow(); dismiss()
                }
                .disabled(isRenderMode || tableContext?.canDeleteRow != true)
            }
            HStack(spacing: itemSpacing) {
                FormatPillButton("Column Left") {
                    actions.insertTableColumnBefore(); dismiss()
                }
                .disabled(isRenderMode || tableContext == nil)
                FormatPillButton("Column Right") {
                    actions.insertTableColumnAfter(); dismiss()
                }
                .disabled(isRenderMode || tableContext == nil)
                FormatPillButton("Delete Column") {
                    actions.deleteTableColumn(); dismiss()
                }
                .disabled(isRenderMode || tableContext?.canDeleteColumn != true)
            }
        }
        .padding()
        #if os(iOS)
        .frame(idealWidth: 340, maxWidth: 420)
        #else
        .frame(width: 280)
        #endif
    }
}

// MARK: - Sub-components

/// Small grey section header label (e.g. "TITLES").
private struct SectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
    }
}

/// Rounded pill button used for headings row (Title / Subtitle / Heading).
private struct FormatPillButton: View {
    let title: String
    let shortcut: String
    let action: () -> Void

    init(_ title: String, shortcut: String = "", action: @escaping () -> Void) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .accessibilityLabel(title)
    }
}

/// Square grid button used for inline / block / indent rows.
/// Fills equally within an HStack and uses a tertiary background.
private struct FormatGridButton: View {
    let systemImage: String
    let label: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body)
                .fontWeight(.medium)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.clear)
        #if os(iOS)
        .background(Color(.secondarySystemFill))
        #else
        .background(Color(.controlBackgroundColor))
        #endif
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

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
