# Design decisions

Short records of choices whose reasons are not obvious from the code. Each gives the decision, the reason, and the trade-off accepted.

## TextKit 2 only, no web views or HTML

All display goes through `NSAttributedString` and TextKit 2 (`NSTextLayoutManager`); there is no TextKit 1 path, no `WKWebView` and no HTML conversion. Native text keeps selection, input methods, accessibility, Dynamic Type and undo in the system's hands, and keeps a single layout engine to reason about. The cost is that every visual (code panels, table grids, checkboxes, blockquote bars) is drawn by hand, and nothing from the HTML/CSS ecosystem can be reused.

## The source string is the single truth

The editor holds one Markdown `String`; every mode is a presentation computed from it, and edits in rendered modes are translated back into source edits. Attributed text is never handed out as the document and never persisted. This makes mode switches lossless by construction and keeps the host's file format plain Markdown. The trade-off is a translation layer (position maps, source-level undo, rejection of edits that cannot be mapped) that a rich-text editor would not need.

## Text identity is by UTF-16 code units, not canonical equivalence

`MarkdownEditing.sameText` compares code units, and the editor uses it to decide whether the source changed. Swift's `==` treats `é` and `e` + U+0301 as equal, so a host that rewrites one as the other would otherwise see its change ignored and the next edit write the old bytes back. The cost is that canonically equal strings are treated as different documents, which can trigger a re-render that changes nothing visible.

## A regex tokenizer styles; swift-markdown answers structural questions

Styling uses `HighlightTokenizer`, a single-pass set of regular expressions that produces UTF-16 token ranges. swift-markdown is used in `TorreySyntax` only where exact CommonMark structure matters: image references, link spans and destinations, code and HTML literal ranges (so the tokenizer never styles inside them), and first-line titles. The tokenizer is fast, predictable and easy to splice incrementally; a full AST pass on every keystroke is not. The accepted cost is that emphasis, escapes and nesting are approximations of CommonMark rather than exact.

## Keep swift-markdown and swift-cmark on the 0.9 series

`TorreySyntax` repairs image source ranges using parser output. A change in either swift-markdown or its C parser, swift-cmark, could move or drop those ranges. Both packages use `.upToNextMinor(from: "0.9.0")` so hosts can take patch releases. Before widening either range, rerun the image regression fixtures.

swift-markdown 0.9.0 accepts swift-cmark versions in `0.9.0..<1.0.0`. SwiftPM can ignore an unused package requirement when a host resolves Torrey. To enforce the narrower range in hosts, `TorreySyntax` depends directly on `cmark-gfm`, the same product swift-markdown already uses. A host requiring swift-cmark 0.10.x cannot resolve this version of Torrey. Torrey's own `Package.resolved` records 0.9.0 for both packages.

## Ambiguous image positions are dropped, not guessed

When the image-position repair cannot match a reference unambiguously (by destination, normalised alt text and sibling order), the reference is omitted from the results. A wrong range would let a later edit or attachment land on the wrong image, which is worse than showing one image as literal source. The trade-off is that some unusual documents render an image as text.

## Keystrokes splice one window instead of restyling the document

In Text, Highlight and Lists, an edit re-tokenizes and re-styles only the window around it and replaces that window in the text storage (`HighlightPresentation`, `MarkdownSpliceFacts`, `MarkdownSpliceRules`). This keeps typing responsive in multi-megabyte documents. A splice is allowed only when its result provably equals a full pass: swift-markdown facts are checked by reparsing the region around the edit, and rules R1 to R7 cover what that reparse cannot see (fence pairing, links and reference definitions that cross lines, headings reaching past the window, the window's final line break, frontmatter, line-structure changes, and blank-line changes). Anything else is declined and takes the full path. The cost is a body of rules that must be kept in step with the tokenizer, guarded by oracle tests that compare splices with full passes.

## Large documents show a provisional state first

For documents of at least 100,000 UTF-16 code units, an edit the splice declines is applied at once by restyling its window on its own (`HighlightProvisionalState`, and a provisional Lists state). Once changes stop for 300 ms, a full pass made off the main actor replaces it, provided the source has not changed meanwhile; in Text and Highlight it is installed only where it can differ from what is shown. Shorter documents keep the simpler synchronous full pass. The trade-off is that, for a moment after such an edit, styling outside the window can be stale (an opened fence, say, shows only in its window).

## Undo is recorded on the source, as patches

Undo steps (`SourceUndoStep`) hold only the changed spans of the source and the length they apply to, not attributed storage and not whole copies of the source. Recording against the source makes undo identical in every mode and across mode switches. Keeping patches rather than full strings keeps history memory proportional to what was edited; whole-source steps grew the heap by about 2 MiB per keystroke on a 2 MB document. The cost is that each step must check it is being applied to the source it was recorded against.

## Rendered replacement text containing U+FFFC is rejected

In Render and Lists, an edit whose replacement contains U+FFFC (the object replacement character) is refused and reported through `onEditRejected`. Rendered text uses that character for attachments such as photos; accepting it from paste, transpose or other text commands would write an invisible attachment placeholder into the Markdown source. Users must switch to Text mode to work with that character directly.

## Image loading belongs to the host and is off by default

`imagesEnabled` defaults to `false`, and it is a host capability rather than a stored preference. When off, image Markdown stays literal and no image or file callback is called. When on, the host authorises each destination and supplies decoded images; the library never opens image files or fetches URLs. This keeps image file access and all networking out of the library, and leaves sandbox and privacy policy to the app. The cost is that a host must write its own loader before any image appears.

## Run-loop ordering for AppKit scroll compensation

A few places in the macOS editor use `DispatchQueue.main.async` instead of a `Task`, notably ending scroll suppression after programmatic layout and following the caret after an edit made under that suppression. Others defer work until the current layout pass is over. AppKit queues its own compensating scroll adjustments during the current run-loop turn; work queued on the main dispatch queue runs after them, while a main-actor `Task` has no ordering guarantee relative to AppKit's internal work. Elsewhere, structured concurrency is the rule. The trade-off is a handful of call sites whose correctness depends on AppKit's run-loop behaviour rather than on the compiler's isolation checks.

## Settings keys are unprefixed, and the host supplies the store

`EditorSettings` uses plain keys such as `fontSize` and `markdownTheme`, and writes to the `UserDefaults` passed to its initialiser (`.standard` by default). The keys stay unprefixed so preferences already stored under those names remain readable, and `EditorSettings` cannot read another app's preferences because it only sees the store it is given. The trade-off is possible key collisions in a shared store; a host that needs isolation passes its own suite.

## Positions are mapped through a staged edit list

`PositionMap` records how rendering changed the source as a list of edits (removals, insertions, replacements), and maps offsets in both directions with binary searches over running totals rather than a walk over every edit. Maps from successive stages compose (`followed(by:)`) and can be spliced in place after an edit. Every rendered-mode edit, selection and decoration depends on this mapping, so it must stay exact and fast on large documents. The cost is that every rendering step must report its edits precisely, and boundary positions need an explicit affinity (`upstream`).

## Rendering may run off the main thread

`MarkdownRenderer`, the tokenizer, the styler and the stripper are `nonisolated`, call no main-thread-only API and share no mutable state between instances, so large renders can run on a background task. On macOS, a system color given an alpha resolves against the calling thread's current drawing appearance, so the renderer accepts a pinned `appearance` to make a background render match a main-thread one. The trade-off is a threading contract the caller must follow: one renderer per concurrent render.
