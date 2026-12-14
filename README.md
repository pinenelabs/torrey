# Torrey

Torrey is a Markdown editing and rendering library for macOS 26 and iOS 26, built on TextKit 2. It tokenizes and styles Markdown into native attributed strings, maps positions between the Markdown source and its rendered form, and provides a TextKit 2 editor for macOS. It does not use web views and does not render Markdown through HTML: text is `NSAttributedString` laid out by TextKit 2, and the rest (decorations such as code panels and table grids, and the Lists table) is drawn with native views.

## Requirements

- macOS 26 or iOS 26
- A Swift 6.2 toolchain (the manifest uses `swift-tools-version: 6.2` and Swift 6 language mode)

## Products

| Product | What it contains | Platforms |
| --- | --- | --- |
| `TorreySyntax` | Structural queries backed by swift-markdown: image references, link spans, code and HTML literal ranges, frontmatter range, a document's first-line title. Foundation only. | macOS, iOS |
| `Torrey` | The tokenizer (`HighlightTokenizer`), styler (`HighlightStyler`), renderer (`MarkdownRenderer`), syntax stripping, `PositionMap`, themes, footnotes, wikilinks and incremental-splice state. | macOS, iOS |
| `TorreyEditor` | Editing models and a macOS editor. | see below |

`TorreyEditor` is split by platform:

- **On macOS** you get the editor itself: `MacEditorViewController` (an AppKit view controller around a TextKit 2 text view), the SwiftUI wrapper `MarkdownEditorView`, Find and Replace, formatting commands, table editing, Lists mode, link and image interaction.
- **On iOS** there is no editor view. You get the platform-neutral parts to build your own UIKit editor on: `EditorMode`, `EditorSettings` and its SwiftUI preference controls, `InputRules` and `MarkdownEditing` (Return, Tab, list and wrapper edits as source changes), `MarkdownListDocument` (the Lists row model), `MarkdownTableSource`, `MarkdownLinkEditing`, `FindController`, `FormatMenuView`, `MarkdownTheme` and `QuickLookDocumentLoader`.

## Installation

Add the package with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/pinenelabs/torrey.git", from: "0.1.0")
]
```

Then add the products you need to your target:

```swift
.product(name: "TorreySyntax", package: "torrey"),
.product(name: "Torrey", package: "torrey"),
.product(name: "TorreyEditor", package: "torrey"),
```

Torrey requires `0.9.x` of both [swift-markdown](https://github.com/swiftlang/swift-markdown) and its C parser, [swift-cmark](https://github.com/swiftlang/swift-cmark). Hosts can use compatible patch releases. Torrey tests image source ranges with both packages at `0.9.0`.

## Quick start

Render Markdown to an attributed string with the core module:

```swift
import Foundation
import Torrey

func renderedMarkdown(_ source: String) -> NSAttributedString {
    let renderer = MarkdownRenderer()
    renderer.fontFamily = .sf
    renderer.baseFontSize = 15
    renderer.style = GitHubMarkdownStyle()
    let result = renderer.render(source)
    // result.positionMap maps rendered offsets back to the source:
    // result.positionMap.sourcePosition(fromRendered: 0)
    // result.taskItems, result.tableLayouts and result.blockquoteBars
    // describe decorations a text view can draw.
    return result.attributedString
}
```

Embed the editor in a SwiftUI app on macOS. The binding always holds the complete Markdown source:

```swift
#if os(macOS)
import SwiftUI
import TorreyEditor

struct NoteEditor: View {
    @State private var source = "# Notes\n\n- [ ] Write something\n"
    @State private var mode: EditorMode = .render
    @State private var settings = EditorSettings(defaults: .standard)

    var body: some View {
        MarkdownEditorView(text: $source, mode: mode, settings: settings)
            .toolbar {
                Picker("Mode", selection: $mode) {
                    ForEach(EditorMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
    }
}
#endif
```

Or use the AppKit controller directly. Load its view before setting text:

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
    editor.onTextChange = onChange // receives the full source after each edit
    return editor
}
#endif
```

Do not set `text` synchronously from inside `onTextChange`.

## The model

There is one source string, and it is the truth. Each mode is a presentation of it:

- **Text**: the source in uniform typography.
- **Highlight**: the source with Markdown syntax styled in place (`HighlightTokenizer` plus `HighlightStyler`).
- **Render**: syntax hidden, formatting applied (`MarkdownRenderer`), and still editable. The macOS controller can show the raw Markdown of the block holding the caret (`showSyntaxForActiveBlock`).
- **Lists**: the document as rows that can be selected, edited, retyped and reordered.

Switching modes never changes the source. Edits made in Render and Lists are mapped back to edits of the source (Render through `PositionMap`), and undo is recorded against the source. Attributed text is a display artifact; nothing in the library writes it anywhere.

The library owns tokenizing, styling, rendering, position mapping and, on macOS, the editing behaviour of the text view. The host owns:

- **File IO.** The editor reads and writes a `String`; opening, saving, file coordination and autosave are yours. `QuickLookDocumentLoader` is a bounded, read-only helper for Quick Look extensions that reads a URL you pass it.
- **Settings storage.** `EditorSettings(defaults:)` persists to the `UserDefaults` you pass (`.standard` by default). Pass a suite if the plain key names (`fontSize`, `theme`, and so on) could collide with your own.
- **Images.** Image display is off by default (`imagesEnabled: false` on `MarkdownEditorView` and `MacEditorViewController.imagesEnabled`). When off, image Markdown stays literal and no image callback is called. When on, the editor asks `allowsImage` / `imageReferenceAllowed` whether a destination may be shown and `imageProvider` / `imageReferenceProvider` for the decoded image. The library never opens image files or fetches URLs. When your image cache changes, bump `imageRevision` on the wrapper or call `refreshImages()` on the controller.
- **Links.** `linkResolver` maps standard links and wikilinks to URLs (returning `nil` leaves a standard link's own URL in place). On macOS, `onOpenLink` is called first when a rendered link is clicked; if it is unset or returns `false`, the URL is opened with `NSWorkspace`.
- **Fonts.** See below.

Other host hooks on the macOS controller include `onSourceSelectionChange`, `onCaretPositionChange`, `onTableContextChange`, `onEditRejected` (a user-facing message when an edit is refused), `onFileDrop`, `captureViewState()` / `restoreViewState(_:)`, and `EditorActions(controller:)` for wiring menu commands. `MarkdownEditorView` hands you the controller through its `ready` closure.

When footnotes are enabled (`recognizesFootnotes`, off by default), rendered footnote markers carry `.link` attributes whose URL scheme is `torrey-footnote`. The macOS editor handles these itself. If you display a `RenderResult` in your own view, treat that scheme as internal navigation rather than opening it, or set `linksFootnotes = false` on the renderer.

### Incremental editing and undo

The Mac editor updates a local range when it can verify that the rest of the display stays unchanged. UIKit hosts using the default image markers can initialize `IncrementalRender` from a full render. After committed input, pass the updated source, the previous display string and the live text storage string to `edit`. Apply the returned replacement in the live storage and restore the selection through the updated position map. Rebuild from a full render when `edit` returns `nil` or the rendering settings change. Leave marked text under the keyboard's control until composition ends.

`SourceUndoStep` stores the changed text in UTF-16 source coordinates. A host keeps its own selection and document revision with each step, checks the revision before calling `restoring`, and uses `inverse` for redo. Supply the individual edits for a sparse operation such as Replace All so unchanged text between matches stays out of history.

### Formatting in Render

With a caret, Bold, Italic, Strikethrough and Inline Code arm a typing style. The document stays unchanged until you type. The style follows the text across spaces and Backspace, and ends when you toggle it off, move the caret or start a new paragraph. Inline code is literal. With a selection, each affected line gets its own inline delimiters.

Titles, checklists, quotes, lists, indentation and code blocks apply to the current source line or every line touched by a selection. A selection ending at the start of the next line excludes it. Render defaults to two spaces per indent because four leading spaces can start a Markdown code block. Table structure editing still requires Text or Highlight.

The Mac editor handles these actions directly. UIKit hosts can use `RenderInlineTyping` for committed text, `MarkdownEditing.formattingInlineSelection` for selected content and `MarkdownEditing.formattingParagraphs` for block edits. Restore each edit’s `selectionAfter` through the new position map.

### Images in rendered output

`MarkdownRenderer.render` takes an `imageRendering` closure that chooses, per reference, between `.marker` (the default linked marker), `.source` (the authored expression stays visible) and `.placeholder` (one U+FFFC character where your attachment goes):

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

### Threading

`MarkdownRenderer`, `HighlightTokenizer`, `HighlightStyler` and `SyntaxStripper` are not tied to the main actor. A renderer keeps mutable state, so use each instance from one thread at a time and give concurrent renders their own. On macOS, set `renderer.appearance` when rendering off the main thread so dynamic colors resolve as they would on it. The macOS editor controller and the SwiftUI views are main-actor types.

## Themes and fonts

`MarkdownStyle` is the theme protocol in `Torrey`. Four themes are built in: `TorreyMarkdownStyle`, `DefaultMarkdownStyle`, `GitHubMarkdownStyle` and `PreviewMarkdownStyle`. `TorreyEditor` lists them in `MarkdownTheme` (`.torrey`, `.default`, `.gitHub`, `.preview`) for settings UIs. Theme raw values are stored in preferences, so they are kept stable. To use your own theme, implement `MarkdownStyle` and assign it to a renderer's or styler's `style`; the macOS editor chooses only among `MarkdownTheme` cases.

`FontFamily` names typefaces: `sfMono`, `sf`, `spotMono`, `foundersGrotesque`, `avenirNext`, `vulfMonoCode`, `allo`, `katagamiSans`, `katagamiRound`, `katagamiText`, `katagamiSerif`, `katagamiMono` and `ioskeleyMono`. `FontFamily.settingsChoices` is the shorter list the preferences view offers by default. **The package ships no font files.** `font(ofSize:weight:)` looks each family up by PostScript name; a family that is not installed or registered falls back to a system font of the same size and weight (monospaced for monospaced families). A host that wants a commercial face registers its own licensed files with Core Text before rendering. Rendering never requires any font registration.

`MarkdownRenderer`, `HighlightStyler` and `MacEditorViewController` default to `.sfMono`. Set `fontFamily`, or apply `EditorSettings`, to choose another family.

## Parser scope and limits

Recognised: ATX headings (H1 to H6), bold, italic, bold italic, strikethrough, inline code (including multi-backtick spans), fenced code blocks, ordered and unordered lists, task items, blockquotes (nested), inline links, angle-bracket and bare autolinks, images, GitHub Flavored Markdown tables, thematic breaks, and YAML (`---`) or TOML (`+++`) frontmatter at the start of a document. Footnotes, `[[wikilinks]]` and Obsidian-style `![[embeds]]` are recognised only when enabled.

Limits:

- Styling comes from a single-pass, regular-expression tokenizer, not a full CommonMark parser. It follows CommonMark where it can (for example the intra-word underscore rule) but escape and nesting edge cases can differ from a reference implementation. Setext headings are not styled as headings.
- Code and HTML ranges come from swift-markdown, and the tokenizer does not match inside them, so image-like or emphasis-like text in code stays literal. HTML is never interpreted.
- Image references come from swift-markdown's CommonMark and GFM parser. `MarkdownImageReference.destination` is unwrapped and Markdown-unescaped, but percent escapes are left for the host to decode exactly once. `sourceRange` is in UTF-16 offsets of the unmodified input. Recognition performs no file system access, remote loading or normalisation of the source.
- Image source positions are repaired after parsing. When a reference cannot be matched unambiguously it is omitted from the results rather than given another image's range. This is covered by regression fixtures, not a grammar guarantee.
- `isStandalone` means a top-level paragraph of images, each on its own line. `isTopLevelImageLine` also accepts an image on its own line beside prose in the same top-level paragraph. Images in sentences, lists, quotes, links and tables are neither.
- Frontmatter detection (`MarkdownFrontmatter.range(in:)`) is shared by the tokenizer, renderer and syntax queries. If you render a body whose metadata you already removed, set `recognizesFrontmatter = false` on the renderer and pass `recognizesFrontmatter: false` to direct tokenizer, parser and stripper calls, so a leading thematic break is not read as metadata.

## Tests

```sh
swift test
```

The suite uses both XCTest and Swift Testing. Performance, memory and exhaustive oracle suites are opt-in and are switched on by environment variables documented in the test sources; without them those tests skip or run a reduced case. One opt-in benchmark reads a local input file from the package root, which is ignored by Git.

## Acknowledgements

- [swift-markdown](https://github.com/swiftlang/swift-markdown) and [swift-cmark](https://github.com/swiftlang/swift-cmark) provide the CommonMark and GFM parsing used by `TorreySyntax`.
- The Preview theme's values follow the DocC theme from MarkdownUI (MIT).

## Support

Torrey is published as-is, and the repository is mostly for reading. Issues are welcome but may go unanswered, and pull requests are generally not accepted. There is no roadmap and no promise of future releases. If you need something different, you are warmly encouraged to fork it and make it your own.

## License

MIT. See [`LICENSE`](LICENSE).
