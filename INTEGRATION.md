# Integrating Torrey

The document is a Markdown `String`. Text displays it as plain text, Highlight styles the source, Render hides syntax, and Lists presents editable rows. Store the source when saving. Attributed text, decoration ranges and position maps belong to a particular rendering of that source.

## AppKit

Load the controller’s view before setting its text.

```swift
#if os(macOS)
import AppKit
import TorreyEditor

@MainActor
func makeEditor(source: String, onChange: @escaping (String) -> Void) -> MacEditorViewController {
    let editor = MacEditorViewController()
    editor.loadViewIfNeeded()
    editor.applyEditorSettings(EditorSettings())
    editor.text = source
    editor.setMode(.highlight)
    editor.showsSelectionFormatBar = true // optional
    editor.onTextChange = onChange // receives the full source after each edit
    return editor
}
#endif
```

The floating format bar is off by default. Enable it for a single selection in an editable Text, Highlight or Render view. The bar hides during pointer tracking and input composition. Lists uses its own row controls.

Do not set `text` synchronously from inside `onTextChange`.

Use `onSourceSelectionChange` for UTF-16 selections, `onEditRejected` for edits the editor cannot represent in Markdown, and `captureViewState()` and `restoreViewState(_:)` to preserve a document’s viewport. Access the controller from SwiftUI through `MarkdownEditorView`’s `ready` closure.

## Appearance and preferences

| Entry point | Initial Markdown theme | Body font | Join soft line breaks |
| --- | --- | --- | --- |
| `MarkdownRenderer` | Torrey | SF Mono, 16 pt | Yes |
| `MacEditorViewController` before settings | Torrey | SF Mono, 16 pt | Yes |
| `MarkdownEditorView` without settings | Torrey | SF, 16 pt | Yes |
| Fresh `EditorSettings` | Torrey | SF Mono, 12 pt | No |
| Quick Look presets | Torrey | SF, 13 pt on Mac and 16 pt on iOS | No |

The SwiftUI wrapper starts with frontmatter recognition off. A bare controller and renderer recognize frontmatter. Applying editor settings changes typography, theme and paragraph flow. It leaves frontmatter recognition alone.

The renderer and `HighlightStyler` start with `TorreyMarkdownStyle`. The theme named Default remains available as `DefaultMarkdownStyle`. Set the renderer or styler’s `style` to any `MarkdownStyle`. The editor’s `MarkdownTheme` choices are Torrey, Default, GitHub and Preview. Pass `defaultMarkdownTheme:` to `EditorSettings` to choose the initial theme. A valid saved selection always wins, including Default and Preview. The separate `theme` preference controls light and dark appearance.

`EditorSettings` writes unprefixed keys such as `fontSize`, `theme` and `markdownTheme` to the supplied `UserDefaults` store. It uses `.standard` by default. Pass a dedicated suite to avoid collisions. The size control’s Reset Size action sets 16 pt.

`DebugSettings.shared` is a process-wide diagnostic interface. It reads and writes `debug_` keys in `UserDefaults.standard` even when editor settings use a separate suite. Its switches can change scroll handling, highlighting and Lists layout across windows. Leave logging off for normal editing. When enabled, it prints to standard output and retains up to 500 lines in memory.

Torrey includes no font files. The stock pickers include optional faces such as Spot Mono and Founders Grotesque. Optional `FontFamily` cases look up installed or host-registered faces by PostScript name and fall back to a system font. Register any fonts you supply before rendering. Pass `fontChoices` and `monospaceFontChoices` to `EditorPreferencesView` to tailor the pickers to available faces.

## Images and links

The Mac editor defaults to literal image source. Enable `imagesEnabled` and supply an authorization callback (`allowsImage` in SwiftUI or `imageDestinationAllowed` in AppKit) and an `imageProvider`. Use the reference-based callbacks when you need the full expression. An explicit `imagePresentation` takes precedence over `imagesEnabled`. When cached images change, increment `imageRevision` or call `refreshImages()`.

`linkResolver` can map links and wikilinks to URLs. Returning `nil` for a standard link leaves its original URL in place. On Mac, handle clicks in `onOpenLink` and return `true` to consume a click, including when declining to open the URL. Returning `false` allows the default open action. With a handler installed, the editor consumes a click it cannot map to a source link without calling the handler or opening the URL. Without a handler, the editor opens ordinary URLs through `NSWorkspace`.

When footnotes are enabled (`recognizesFootnotes`, off by default), rendered footnote markers carry `.link` attributes whose URL scheme is `torrey-footnote`. The macOS editor handles these itself. If you display a `RenderResult` in your own view, treat that scheme as internal navigation rather than opening it, or set `linksFootnotes = false` on the renderer.

## Incremental editing and undo

In `MarkdownEditorView`, custom link resolvers and compact photos normally require a full render on each edit. Pass `stableRenderProviders: true` to let the Mac editor reuse untouched ranges. For each link target, the resolver must return the same URL and resolution state until you advance `linkRevision`. For each image expression, authorization, pixels and compact labels must remain unchanged until you advance `imageRevision`. Advance the corresponding revision in the same update that changes the answers. Leave the option off if callbacks use source offsets or depend on surrounding text. Edits that touch image expressions can still require a full render.

The Mac editor updates a local range when it can verify that the rest of the display stays unchanged. UIKit hosts using the default image markers can initialize `IncrementalRender` from a full render. Leave marked text under the keyboard’s control until composition ends.

1. Before native input, capture the proposed display range and replacement if available. Use UTF-16 offsets. A direct insertion can skip the delegate’s pre-edit callback.
2. After input, call `MarkdownEditing.nativeDifference(from:to:proposed:)` with the previous and current display strings. Pass the proposed `MarkdownEditing.Change` or `nil`. In a run of identical line breaks, the original range tells you which side of a hidden delimiter received the Return. An invalid proposal falls back to the actual difference. Identical text returns `nil`.
3. Map the change to the source with the previous position map and update the Markdown. Call `IncrementalRender.edit` with the updated source, previous display string and live text storage string. If you know the original ranges, pass `nativeEdit: (display: displayRange, source: sourceRange, replacement: text)`. Torrey verifies each range against the corresponding text. You can still call the original overload without a hint.
4. Apply the returned replacement to the live storage and restore the selection through the updated position map. Rebuild from a full render when `edit` returns `nil` or the rendering settings change.

To reuse the same verified input for rendering and undo, create a `NativeTextEdit(from:to:proposed:)` in step 2. Map its `change.range` to the previous source and call `replacing(_:in:prefix:)` on the edit. An invalid range, including an endpoint inside a UTF-16 surrogate pair, returns `nil`. For a valid result, use `mapped.source` as the new document and call `state.edit(mapped, editingBlockRange: nil, renderer: renderer)` when no block is being edited as raw source. The full-render fallback still applies. Keep only the undo step returned by `mapped.undoStep(from:to:)`. If another transformation changed the text, compute undo from the actual before and after strings.

At a hidden closing fence, one display position can correspond to two source positions. Preserve an explicit source caret when available. For an insertion on the code side, use `codeBlockInsertionPosition(fromRendered:in:panels:)` on the position map. For paste, pass the same render’s `codeBlockPanels` to `clipboardSourceRange(for:in:pasting:codeBlockPanels:)`. The original clipboard method remains available. Pass complete rows through the clipboard method even for an empty selection. A paste ending in LF, CRLF or CR at the start of a display line goes before its hidden prefix. An inline paste stays inside the prefix.

`SourceUndoStep` stores the changed text in UTF-16 source coordinates. A host keeps its own selection and document revision with each step, checks the revision before calling `restoring`, and uses `inverse` for redo. Supply the individual edits for a sparse operation such as Replace All so unchanged text between matches stays out of history.

## UIKit viewport

Keep one `TextViewViewport` per `UITextView` on the main actor. Call `typingAnchor(in:atInsertion:)` before UIKit edits the text. Set `atInsertion` to `true` for a single typed character. Use the default for deletion, paste or autocorrection. After the edit, call `revealCaret(in:preserving:)` with the anchor only if its display position survived the change. Otherwise call `revealCaret(in:)`.

Before a keyboard or display-mode change, capture `visibleCaretOffset(in:)`. If it returns a value, pass that value to `preserveCaret(in:at:)` after laying out the new presentation. In your text view’s `layoutSubviews()`, call `super.layoutSubviews()` first, then `didLayout(_:)` when scrolling is allowed. This lets the viewport correct later layout changes while respecting a user’s drag or a new selection.

Use `revealSelection(in:)` to bring selected text into view. To limit decoration work to laid-out text, construct a `DecorationViewport` with TextKit’s UTF-16 viewport range, or `nil` before layout. Pass panels, code copy blocks, tables and quote bars in renderer order. The returned slices keep the original indices. Configure each visible UIKit `CodeCopyButton` with its block index and text.

## Formatting in Render

With a caret, Bold, Italic, Strikethrough and Inline Code arm a typing style. The document stays unchanged until you type. The style follows the text across spaces and Backspace, and ends when you toggle it off, move the caret or start a new paragraph. Inline code is literal. When typed code starts or ends with a backtick, Torrey adds a space inside each delimiter to separate it from the content. Render hides those two spaces, including in existing spans with the same pattern. With a selection, each affected line gets its own inline delimiters. If the change would open a fenced code block, the selection stays as it is. Use Text mode to edit the fence directly.

Titles, checklists, quotes, lists, indentation and code blocks apply to the current source line or every line touched by a selection. A selection ending at the start of the next line excludes it. Render defaults to two spaces per indent because four leading spaces can start a Markdown code block. Headings and lists leave fenced code as it is, also inside a list or quote, and a quote goes around a block only when all of it is selected. Headings leave indented code alone too. It does take lists, because Indent adds four spaces in Text and Highlight. Table structure editing still requires Text or Highlight.

The Mac editor handles these actions directly. UIKit hosts can use `RenderInlineTyping` for committed text, `MarkdownEditing.formattingInlineSelection` for selected content and `MarkdownEditing.formattingParagraphs` for block edits. Restore each edit’s `selectionAfter` through the new position map.

Text and Highlight apply the same rules to selected text and lines. With a caret, they insert an empty pair of delimiters, and choosing the style again before typing removes that pair. Delimiters that were typed by hand stay.

## Format menu

Present `FormatMenuView` in a popover or sheet. It shows the text styles, inline styles, lists, blocks and indentation as two rows of icons. Pass the `TableContext` at the caret to add row and column commands in Text or Highlight. The menu tints the formats of the current line or selection and stays open while they are applied.

Pass a `dismiss` closure that closes your popover or sheet. The menu calls it for the VoiceOver escape gesture. On Mac it also calls it when someone types, then calls `focusEditor` and sends the key to the document. Without the closure the menu stays open.

`EditorActions(controller:)` connects every action to the Mac editor. A UIKit host creates its own `EditorActions` and can set these properties afterward.

- `activeFormats` supplies the tinted formats. Return `MarkdownEditing.activeFormats(in:selection:)` for the source and its UTF-16 selection. The default reports none. Inline styles are reported for selections of up to 20,000 UTF-16 units.
- `isTypingStyleActive` reports a style chosen for the next typed character. In Render, return `RenderInlineTyping.contains(_:)`. In Text and Highlight, return `EmptyStylePair.contains(_:in:at:)`.
- `toggleChecklist` turns task markers on and off for the selected lines. It defaults to the `toggleCheckbox` action.

For an inline style at a caret in Text or Highlight, keep one `EmptyStylePair` per text view, apply the edit that `toggle(_:in:at:)` returns, and place the caret at its `selectionAfter`. Start a new one when the text changes in any other way, such as typing or Undo, so that typed delimiters are never mistaken for added ones. `InputRules.toggleWrapper` only adds a pair at a caret.

Use `MarkdownEditing.togglingCodeBlock(in:selection:)` for the Code Block action. Inside a closed fenced block that starts at the beginning of a line, it removes the fences. A block added to a last line without a line break leaves one there when it is removed.

## Images in rendered output

`MarkdownRenderer.render` takes an `imageRendering` closure that chooses, for each reference, among `.marker` (the default linked marker), `.source` (the authored expression stays visible) and `.placeholder` (one U+FFFC character where your attachment goes).

```swift
import Torrey

func renderWithPhotoSlots(_ source: String) -> MarkdownRenderer.RenderResult {
    let renderer = MarkdownRenderer()
    return renderer.render(source, imageRendering: { reference in
        reference.isTopLevelImageLine ? .placeholder : .source
    })
}
```

`result.images` pairs each reference with its rendered range. Adding an attachment attribute at a placeholder does not change the string length, so the position map and decoration ranges stay valid.

## Threading

`MarkdownRenderer`, `HighlightTokenizer`, `HighlightStyler` and `SyntaxStripper` are not tied to the main actor. A renderer keeps mutable state, so use each instance from one thread at a time and give concurrent renders their own. On macOS, set `renderer.appearance` when rendering off the main thread so dynamic colors resolve as they would on it. The macOS editor controller and the SwiftUI views are main-actor types.

## Parser scope and limits

Torrey recognizes ATX headings (H1 to H6), bold, italic, bold italic, strikethrough, inline code (including multi-backtick spans), fenced code blocks, ordered and unordered lists, task items, blockquotes (nested), inline links, angle-bracket and bare autolinks, images, GitHub Flavored Markdown tables, thematic breaks, and YAML (`---`) or TOML (`+++`) frontmatter at the start of a document. Footnotes, `[[wikilinks]]` and Obsidian-style `![[embeds]]` are recognized only when enabled.

- Styling uses a regular-expression tokenizer. It follows CommonMark where it can (for example the intra-word underscore rule) but escape and nesting edge cases can differ from a reference implementation. Setext headings are not styled as headings.
- Code and HTML ranges come from swift-markdown, and the tokenizer does not match inside them, so image-like or emphasis-like text in code stays literal. HTML is never interpreted.
- Image references come from swift-markdown's CommonMark and GFM parser. `MarkdownImageReference.destination` is unwrapped and Markdown-unescaped, but percent escapes are left for the host to decode exactly once. `sourceRange` is in UTF-16 offsets of the unmodified input. Recognition performs no file system access, remote loading or normalization of the source.
- Image source positions are repaired after parsing. When a reference cannot be matched unambiguously it is omitted from the results rather than given another image's range. The regression fixtures cover known ambiguities.
- `isStandalone` means a top-level paragraph of images, each on its own line. `isTopLevelImageLine` also accepts an image on its own line beside prose in the same top-level paragraph. Images in sentences, lists, quotes, links and tables are neither.
- Frontmatter detection (`MarkdownFrontmatter.range(in:)`) is shared by the tokenizer, renderer and syntax queries. If you render a body whose metadata you already removed, set `recognizesFrontmatter = false` on the renderer and pass `recognizesFrontmatter: false` to direct tokenizer, parser and stripper calls, so a leading thematic break is not read as metadata.

## Testing

Run `swift test` from the package root on macOS. The suite uses XCTest and Swift Testing. Timing, memory and exhaustive comparison cases use opt-in environment variables described in their test files. The standard suite needs no custom fonts or external documents. An optional benchmark reads the ignored `EOF-benchmark-input.txt` file.
