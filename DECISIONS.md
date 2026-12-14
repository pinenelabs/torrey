# Design decisions

## Keep the document as Markdown

All four modes operate on one source string. Formatted text and native views are projections of that string. Editing a rendered checkbox changes the Markdown task marker. Switching modes leaves the source intact. The host owns file access, autosave and document history.

The macOS editor uses AppKit and TextKit 2. Native text handles selection, composition and layout. Torrey draws code panels, table grids and other decorations and translates edits back to the source. On iOS the host supplies the editor view.

## Separate structure, display and editing

- `TorreySyntax` uses swift-markdown for structural queries such as image references, links, literal ranges and first-line titles. Its API uses Foundation types.
- `Torrey` tokenizes Markdown, styles it and builds a `PositionMap`. A regular-expression tokenizer keeps local updates practical. Escaping and nesting can differ from CommonMark. See [parser limits](INTEGRATION.md#parser-scope-and-limits).
- `TorreyEditor` adds editing models, preferences and the Mac editor. Clients that only need a title or a rendered preview can leave out the editor.

## Keep both parsers on the 0.9 series

Torrey repairs source positions reported for images. When destination, normalized alt text and sibling order cannot identify the correct range, Torrey omits the reference. A misplaced attachment could otherwise cause an edit to change unrelated text.

Changes to either swift-markdown or swift-cmark can affect those positions. The manifest limits both to 0.9.x. The package lockfile records 0.9.0 for both, but clients resolve their own dependencies. Since swift-markdown 0.9.0 accepts a wider range, `TorreySyntax` depends directly on the same `cmark-gfm` product to keep the narrower constraint in the host graph. Hosts requiring 0.10.x cannot resolve this release. Run the image regression fixtures before widening the range.

## Measure source and display in UTF-16

AppKit and UIKit text ranges use UTF-16 offsets. Swift considers composed and decomposed forms of é equal even though their UTF-16 lengths differ. `MarkdownEditing.sameText` compares code units so a host’s normalization change cannot silently invalidate selections.

`PositionMap` records insertions, removals and replacements. It uses binary searches over cumulative changes and composes maps across rendering stages. A boundary may map to more than one source offset, so callers can specify upstream affinity. Render and Lists refuse replacement text containing U+FFFC, which the display uses for attachments. Use Text mode to insert that character literally.

`SourceUndoStep` keeps changed spans and the expected source length. This bounds storage for small edits to large documents. The host still needs to match each step to a document revision because unchanged spans are outside the patch.

## Update only the affected region when possible

A delimiter can change the meaning of text far beyond the edited line. The editor checks surrounding structure before replacing a local window. Highlight checks literal ranges and cross-line syntax. Lists can reuse unchanged rows after moves. Render must also account for position maps, shared list widths, tables and decorations. Tests compare incremental results with full passes.

When local updates are unsafe the editor falls back to a wider render. In Text, Highlight and Lists, documents of at least 100,000 UTF-16 units can show provisional styling while a full pass waits for 300 ms of inactivity. Results for superseded revisions are discarded. Styling outside the visible edit can briefly lag behind.

Use a separate renderer for each concurrent render. On macOS, pin its drawing appearance when working off the main thread. The AppKit editor runs on the main actor. Some scroll adjustments use the main dispatch queue to run after AppKit’s queued layout compensation.

## Preserve the native editing position

Several edits can produce the same displayed text. A Return next to a hidden Markdown fence can belong inside or outside the code block. When a host supplies the original range, Torrey checks that the replacement reproduces the new UTF-16 text before using it. This keeps the input position when possible and allows for autocorrection and composition.

AppKit and UIKit share the calculation for keeping the insertion line visible. Each platform handles its own layout timing. UIKit hosts own the text view and report edits and layout changes to a per-view `TextViewViewport`, so the library needs no document or keyboard controller.

## Give the host control over data access

The editor shows literal image source by default. To display photos the host authorizes references and supplies decoded images. Torrey does not fetch remote images or resolve file paths. The separate Quick Look loader reads a bounded prefix of a URL supplied by the host.

`EditorSettings` keeps plain preference keys so stored values remain readable. Supply a dedicated defaults suite to isolate them. Process-wide diagnostics use their own keys in the standard store. See [appearance and preferences](INTEGRATION.md#appearance-and-preferences).
