//
//  MarkdownStyle.swift
//  Torrey
//
//  Visual styling configuration for Markdown rendering.
//

import Synchronization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Protocol

/// Theme-level styling for Markdown rendering, consumed by `HighlightStyler`
/// in both Highlight and Render modes.
///
/// Heading sizes are expressed as multipliers of the body font size (rather
/// than absolute deltas), so typography scales proportionally as the base size
/// changes from 7pt to 28pt.
public protocol MarkdownStyle: Sendable {
    #if canImport(UIKit)
    typealias Color = UIColor
    #elseif canImport(AppKit)
    typealias Color = NSColor
    #endif

    /// Foreground color for ordinary document text.
    nonisolated var textColor: Color { get }

    /// Foreground override for emphasis, or `nil` to inherit the enclosing color.
    nonisolated var emphasisColor: Color? { get }

    /// Size multipliers for H1–H6, applied to `baseFontSize` in Render mode.
    /// Must contain exactly 6 values, ordered H1, H2, … H6.
    nonisolated var headingScales: [CGFloat] { get }

    /// Base heading accent, also used to tint table headers.
    nonisolated var headingColor: Color { get }

    /// Returns the text color for the given heading level (1–6).
    nonisolated func headingColor(for level: Int) -> Color

    /// Color for inline code and code-block text.
    nonisolated var codeColor: Color { get }

    /// Background tint for inline code spans.
    nonisolated var codeBackgroundColor: Color { get }

    /// Background color of the full-width fenced code panel.
    nonisolated var codeBlockBackgroundColor: Color { get }

    /// Color for unordered list markers.
    nonisolated var listMarkerColor: Color { get }

    /// Color for ordered list markers, including their delimiter.
    nonisolated var orderedListMarkerColor: Color { get }

    /// Color for blockquote text.
    nonisolated var blockquoteColor: Color { get }

    /// Color of the vertical line alongside a rendered blockquote.
    nonisolated var blockquoteLineColor: Color { get }

    /// Color for inline links and autolinks.
    nonisolated var linkColor: Color { get }

    /// Color for unresolved links (e.g. wikilinks to missing pages).
    nonisolated var unresolvedLinkColor: Color { get }

    /// Color for image references and rendered image markers.
    nonisolated var imageColor: Color { get }

    /// Color for completed task content (checkmark glyph + strikethrough body).
    nonisolated var completedTaskColor: Color { get }

    /// Alpha multiplier for the table header background tint (over `headingColor`).
    nonisolated var tableHeaderTintAlpha: CGFloat { get }

    /// Alpha multiplier for the dimmed `>` prefix on blockquote lines (over `label`).
    nonisolated var blockquotePrefixDimAlpha: CGFloat { get }
}

/// `base` with `alpha`, resolved under the appearance (or traits) it is drawn with.
///
/// `withAlphaComponent` resolves a dynamic color under the appearance current when it is
/// called and returns a fixed one, so a color stored in text attributes would keep the
/// shade of whichever appearance rendered it. This one resolves `base` when it is used.
/// Equal arguments return the same color, so two renders' attributes compare equal.
public nonisolated func appearanceColor(_ base: MarkdownStyleColor, alpha: CGFloat) -> MarkdownStyleColor {
    AppearanceColors.shared.withLock { cache in
        let key = AppearanceColorKey(base: base, alpha: alpha)
        if let color = cache[key] { return color }
        #if canImport(UIKit)
        let color = UIColor { traits in key.base.resolvedColor(with: traits).withAlphaComponent(key.alpha) }
        #elseif canImport(AppKit)
        let color = NSColor(name: nil) { appearance in
            var resolved = key.base
            appearance.performAsCurrentDrawingAppearance {
                resolved = key.base.usingColorSpace(.sRGB) ?? key.base
            }
            return resolved.withAlphaComponent(key.alpha)
        }
        #endif
        // Bounded: a host whose style makes a new dynamic color on every call would
        // otherwise add an entry each time. The built-in styles keep theirs in statics.
        if cache.count >= appearanceColorCacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = color
        return color
    }
}

/// The most colors `appearanceColor(_:alpha:)` keeps.
let appearanceColorCacheLimit = 64

/// How many colors `appearanceColor(_:alpha:)` keeps now.
nonisolated func appearanceColorCacheCount() -> Int {
    AppearanceColors.shared.withLock { $0.count }
}

#if canImport(UIKit)
public typealias MarkdownStyleColor = UIColor
#elseif canImport(AppKit)
public typealias MarkdownStyleColor = NSColor
#endif

private struct AppearanceColorKey: Hashable, @unchecked Sendable {
    let base: MarkdownStyleColor
    let alpha: CGFloat
}

private enum AppearanceColors {
    nonisolated static let shared = Mutex<[AppearanceColorKey: MarkdownStyleColor]>([:])
}

public extension MarkdownStyle {
    /// A link color dimmed: the target is missing, the link still reads as one.
    nonisolated var unresolvedLinkColor: Color { appearanceColor(linkColor, alpha: 0.55) }
    nonisolated var textColor: Color { .label }
    nonisolated var emphasisColor: Color? { textColor }
    nonisolated func headingColor(for level: Int) -> Color { headingColor }
    nonisolated var codeBlockBackgroundColor: Color { .systemGray5 }
    nonisolated var orderedListMarkerColor: Color { listMarkerColor }
    nonisolated var blockquoteLineColor: Color { .systemGray3 }
}
