# Changelog

## Unreleased

- Redesign `FormatMenuView` as two rows of icons. Active formats are tinted, table commands appear only in a table, and the menu stays open while formats are applied. On Mac, typing closes it and goes to the document. Remove the second quote button.
- Read the formats of the current line or selection with `ActiveFormats`, `MarkdownEditing.activeFormats` and `EditorActions.activeFormats`.
- Choosing Code Block inside a fenced block now removes its fences instead of nesting another pair. `MarkdownEditing.togglingCodeBlock` gives hosts the same edit.
- Apply headings, quotes, lists, checklists, indentation and inline styles in Text and Highlight with the rules Render uses, so a second choice always undoes the first and Indent repeats.
- Apply bold, italic and strikethrough to exactly the selected words, including selections that mix styles, span lines or cover part of a link. A selection that is only partly styled becomes fully styled first. Fenced code, frontmatter, rules and table separators are left alone, and each table cell gets its own delimiters.
- Leave blank lines between selected paragraphs unmarked, except inside a quote. Choosing an inline style twice at the caret removes its empty markers.
- `EditorActions.focusEditor` returns keyboard focus to the document. The Mac format menu uses it when typing closes the menu.
- `EditorActions.toggleChecklist` turns a checklist on and off. `toggleCheckbox` still checks and unchecks an item.

## 0.1.3

- Opt into a floating format bar for selected text in the Mac editor with `showsSelectionFormatBar`. It starts off.
- Keep edits on the intended side of hidden Markdown when deleting across lines, pasting beside a closing code fence or undoing a change in Render.
- Paste complete lines before a hidden heading or quote marker in Render, preserving LF, CRLF and CR line endings.
- Improve list alignment, indentation and renumbering. Moving rows in Lists preserves separators between rows that stay together.
- Map native input once for incremental rendering and undo with `NativeTextEdit`. Both existing `IncrementalRender.edit` overloads remain available.
- Limit decoration work to visible text with `DecorationViewport`. UIKit hosts can also reveal a selection with `TextViewViewport` and reuse `CodeCopyButton` for fenced blocks.

## 0.1.2

- Allow Mac SwiftUI editors with stable link and image callbacks to update a local range in Render mode when using custom links or compact photos. Opt in with `stableRenderProviders: true`. Existing callers keep the default behavior.
- Avoid redundant Mac renders when link and image revisions change together or a document replaces text during input composition.

## 0.1.1

- Keep a visible Mac caret on screen when undoing or redoing a large paste and switching between Text, Highlight and Render. Leave the scroll position alone when the reader has scrolled away from the caret.
- Keep the Mac caret on the intended side of a hidden closing code fence across source navigation and mode changes. Protect the fence during typing, Markdown paste and Forward Delete.
- Add `TextViewViewport` for UIKit hosts that need to keep the insertion line visible during typing, keyboard changes and reflow.
- Add `MarkdownEditing.nativeDifference` and an overload of `IncrementalRender.edit` that accepts the original edit ranges. These disambiguate repeated line breaks around hidden Markdown. Existing calls to `edit` continue to work.

## 0.1.0

First release for macOS 26 and iOS 26, built with Swift 6.2.

- Query titles, links, images, frontmatter and literal ranges with `TorreySyntax`.
- Highlight or render Markdown with `Torrey`. Map UTF-16 offsets between source and display and choose from four built-in themes or supply a custom style. Torrey is the initial theme across all products that render text. Saved theme choices take precedence.
- Use `TorreyEditor` for source-based editing, undo, lists and tables on both platforms. Embed its TextKit 2 editor on macOS with SwiftUI or AppKit.
- Switch between Text, Highlight, Render and Lists on Mac. Render supports inline typing styles and paragraph formatting. Local edits can update just the affected text or rows.
- Enable footnotes, wikilinks and Obsidian-style image embeds as needed. Hosts control image access.

The package requires swift-markdown and swift-cmark 0.9.x. See the [integration guide](INTEGRATION.md) for defaults and parser limits.
