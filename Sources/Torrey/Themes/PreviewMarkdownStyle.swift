#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Apple-documentation look. Values follow the DocC theme from MarkdownUI (MIT):
/// text-colored headings on a tall scale ramp
/// (H1 2×, H2 1.88×, … H6 1×), Apple link blue, and neutral grays.
/// Best paired with the SF font family at ~15pt.
public nonisolated struct PreviewMarkdownStyle: MarkdownStyle {
    public nonisolated init() {}

    public let headingScales: [CGFloat] = [2.0, 1.88, 1.65, 1.41, 1.29, 1.0]
    public let headingColor = PlatformColor.label
    public let codeColor = PlatformColor.label
    // #f5f5f7 light / #2A2828 dark
    public var codeBackgroundColor: Color { Self.codeBackground }
    public let listMarkerColor = PlatformColor.label
    public let blockquoteColor = PlatformColor.secondaryLabel
    // #0066cc light / #2997ff dark
    public var linkColor: Color { Self.link }
    public let imageColor = PlatformColor.systemTeal
    public let completedTaskColor = PlatformColor.systemGreen
    // Tables use hairline borders only in the source design — no header tint
    public let tableHeaderTintAlpha: CGFloat = 0.0
    public let blockquotePrefixDimAlpha: CGFloat = 0.12

    // One color object each for every style value, so colors derived from them
    // (`appearanceColor`) are the same objects too.
    private static let codeBackground = adaptiveColor(light: (0.961, 0.961, 0.969), dark: (0.165, 0.157, 0.157))
    private static let link = adaptiveColor(light: (0.0, 0.4, 0.8), dark: (0.161, 0.592, 1.0))
}
