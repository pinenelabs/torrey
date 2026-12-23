# Torrey

A native Markdown editor for macOS and a Markdown toolkit for macOS and iOS, from Pinene Labs.

Keep a single Markdown string as your document. Show the source, highlight its syntax, edit the formatted text, or rearrange it as rows. Torrey maps selections and edits back to the source, even when the visible text hides Markdown delimiters.
<p align="center">
  <img src="docs/images/torrey-logo.jpg" width="300" alt="Torrey logomark.">
</p>
<p align="center">
  <img src="docs/images/torrey-sample.png" width="420" alt="Torrey’s SwiftUI editor on macOS in Render mode, showing a hiking note with a checklist, blockquote, inline code and table.">
</p>

## Edit Markdown in SwiftUI

On macOS, bind the TextKit 2 editor to your document and switch modes without converting the text.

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

To show formatting controls above selected text, set [`showsSelectionFormatBar`](INTEGRATION.md#appkit) on the Mac controller in the view’s `ready` closure.

On iOS, bring your own UIKit text view. Use [`TextViewViewport`](INTEGRATION.md#uikit-viewport) to keep the caret visible as the keyboard moves and text reflows. The parser, renderer, position maps and editing models work on both platforms.

## Install

Use **Xcode 27 or later**. Deployment targets start at **macOS 26** and **iOS 26**. The Mac editor uses the macOS 27 SDK for optional paragraph reordering. The manifest uses Swift tools 6.2 and Swift 6 language mode.

In Xcode, add `https://github.com/pinenelabs/torrey.git` as a package dependency and select the products you use.

| Product | Use it to |
| --- | --- |
| `TorreySyntax` | Extract titles, links, images, frontmatter and literal ranges without importing a UI framework. |
| `Torrey` | Highlight or render Markdown as native attributed text and map UTF-16 offsets between source and display. |
| `TorreyEditor` | Embed the macOS editor in SwiftUI or AppKit. Use source edits, undo, lists and table models on either platform. |

For Swift Package Manager, add this entry to your package dependencies and the products you need to your target dependencies.

```swift
.package(url: "https://github.com/pinenelabs/torrey.git", .upToNextMinor(from: "0.1.4"))
```

```swift
.product(name: "TorreySyntax", package: "torrey"),
.product(name: "Torrey", package: "torrey"),
.product(name: "TorreyEditor", package: "torrey"),
```

Torrey uses [swift-markdown](https://github.com/swiftlang/swift-markdown) and [swift-cmark](https://github.com/swiftlang/swift-cmark), both in the 0.9.x series. See [Design decisions](DECISIONS.md) for the source-range requirements.

## Read and render

For a document list, extract a plain-text title from the first line.

```swift
import TorreySyntax

func title(for source: String) -> String {
    TorreySyntax.MarkdownFirstLine.text(in: source)
}
```

For a preview, render to an attributed string with the built-in Torrey theme. The result also carries layout information for checkboxes, tables and blockquotes. Use the position map to take a click in the preview back to the source.

```swift
import Torrey

func preview(_ source: String) -> MarkdownRenderer.RenderResult {
    let renderer = MarkdownRenderer()
    renderer.fontFamily = .sf
    return renderer.render(source)
}

func sourceOffset(for displayOffset: Int, in result: MarkdownRenderer.RenderResult) -> Int {
    result.positionMap.sourcePosition(fromRendered: displayOffset)
}
```

## Integrate

Your app owns files, persistence and image access. The Mac editor shows image syntax by default. To display photos, enable image presentation and provide a loader. Footnotes, wikilinks and Obsidian embeds are opt-in. Styling uses a tokenizer with [known Markdown limits](INTEGRATION.md#parser-scope-and-limits).

The [integration guide](INTEGRATION.md) covers AppKit, images and links, themes, defaults, and incremental editing for UIKit hosts. Run `swift test` on macOS to run the standard suite. See the [changelog](CHANGELOG.md) for release notes.

## Support and license

Torrey is published as-is. Issues are welcome and may go unanswered. We generally don’t accept pull requests or promise future releases. Forks are welcome.

[MIT](LICENSE) © 2026 Pinene Labs. See [third-party notices](NOTICES.md).
