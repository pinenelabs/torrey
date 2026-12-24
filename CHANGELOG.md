# Changelog

## Unreleased

- Center checkboxes, bullets and numbers in one marker gutter in Render, the same width in every list and at every indentation level. Text starts at one column after it. iOS now uses the layout the Mac had, so wrapped lines meet the text above them there too.
- Start wrapped lines of a list item under its first character in Text, Highlight and raw Render lines with proportional fonts and tabs. The indent was estimated from the width of an “M”.

## 0.1.4

- Redesign `FormatMenuView` as two rows of icons. Active formats are tinted, table commands appear only in a table, and the menu stays open while formats are applied. On Mac, typing calls `dismiss` and goes to the document. Remove the second quote button.
- Read the formats of the current line or selection with `ActiveFormats`, `MarkdownEditing.activeFormats` and `EditorActions.activeFormats`.
- Choosing Code Block inside a closed fenced block now removes its fences instead of nesting another pair. `MarkdownEditing.togglingCodeBlock` gives hosts the same edit.
- Apply headings, quotes, lists, checklists, indentation and inline styles in Text and Highlight with the rules Render uses, so a second choice undoes the first and Indent repeats.
- Leave the text of code as it is when applying headings, lists and quotes. Fenced code takes no headings or lists, also inside a list or quote, and a quote goes around a whole block. Indented code takes no headings; a quote or list marker is added to each line.
- Apply bold, italic and strikethrough to exactly the selected words, including selections that mix styles or span lines. A selection that is only partly styled becomes fully styled first, and one that extends past an end of a link takes in the whole link. Fenced code, frontmatter, rules and table separators are left alone. In a table whose rows start with a pipe, each cell gets its own delimiters.
- Leave blank lines between selected paragraphs unmarked, except inside a quote. Choosing an inline style twice at a caret in Text or Highlight removes the empty delimiters it added, and never ones that were typed. `EmptyStylePair` gives UIKit hosts the same.
- Refuse an inline style that would open a fenced block, or a selection that splits a surrogate pair. This applies to selected text. A style chosen at a caret always adds its delimiters.
- Delete or type over every line of a document in Render on Mac without leaving hidden Markdown behind, such as an empty heading’s marker or a closing code fence. Replacing the words of a one-line document keeps its heading.
- `EditorActions.focusEditor` returns keyboard focus to the document. The Mac format menu uses it when typing closes the menu.
- `EditorActions.toggleChecklist` turns a checklist on and off. `toggleCheckbox` is unchanged.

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
