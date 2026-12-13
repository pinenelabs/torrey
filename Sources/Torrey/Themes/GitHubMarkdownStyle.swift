#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// GitHub-flavored theme. Headings inherit body color and the scale ramp
/// matches `github.com/markdown` (H1 = 2x, H6 = 0.85x).
nonisolated public struct GitHubMarkdownStyle: MarkdownStyle {
    nonisolated public init() {}

    public let headingScales: [CGFloat] = [2.0, 1.5, 1.25, 1.0, 0.875, 0.85]
    public let headingColor = PlatformColor.label
    public let codeColor = PlatformColor.label
    public let codeBackgroundColor = PlatformColor.systemGray5
    public let listMarkerColor = PlatformColor.label
    public let blockquoteColor = PlatformColor.secondaryLabel
    public let linkColor = PlatformColor.systemBlue
    public let imageColor = PlatformColor.systemTeal
    public let completedTaskColor = PlatformColor.systemGreen
    public let tableHeaderTintAlpha: CGFloat = 0.08
    public let blockquotePrefixDimAlpha: CGFloat = 0.15
}
