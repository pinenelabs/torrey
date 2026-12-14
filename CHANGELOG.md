# Changelog

## 0.1.0

First release for macOS 26 and iOS 26, built with Swift 6.2.

- Query titles, links, images, frontmatter and literal ranges with `TorreySyntax`.
- Highlight or render Markdown with `Torrey`. Map UTF-16 offsets between source and display and choose from four built-in themes or supply a custom style. Torrey is the initial theme across all products that render text. Saved theme choices take precedence.
- Use `TorreyEditor` for source-based editing, undo, lists and tables on both platforms. Embed its TextKit 2 editor on macOS with SwiftUI or AppKit.
- Switch between Text, Highlight, Render and Lists on Mac. Render supports inline typing styles and paragraph formatting. Local edits can update just the affected text or rows.
- Enable footnotes, wikilinks and Obsidian-style image embeds as needed. Hosts control image access.

The package requires swift-markdown and swift-cmark 0.9.x. See the [integration guide](INTEGRATION.md) for defaults and parser limits.
