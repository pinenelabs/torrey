#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The theme named Default, available as an explicit alternative to Torrey. Multipliers give these heading sizes at
/// `baseFontSize == 16` (28 / 24 / 20 / 18 / 16 / 14 pt) while scaling
/// proportionally at other base sizes.
nonisolated public struct DefaultMarkdownStyle: MarkdownStyle {
    nonisolated public init() {}

    public let headingScales: [CGFloat] = [1.75, 1.5, 1.25, 1.125, 1.0, 0.875]
    public let headingColor = PlatformColor.systemBlue
    public let codeColor = PlatformColor.systemPurple
    public let codeBackgroundColor = PlatformColor.systemGray5
    public let listMarkerColor = PlatformColor.systemOrange
    public let blockquoteColor = PlatformColor.darkGray
    public let linkColor = PlatformColor.systemBlue
    public let imageColor = PlatformColor.systemTeal
    public let completedTaskColor = PlatformColor.systemGreen
    public let tableHeaderTintAlpha: CGFloat = 0.06
    public let blockquotePrefixDimAlpha: CGFloat = 0.12
}
