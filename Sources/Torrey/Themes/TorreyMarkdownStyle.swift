#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The initial theme for the renderer, styler and editors: its own palette with GitHub's heading sizes and decoration spacing.
public nonisolated struct TorreyMarkdownStyle: MarkdownStyle {
    /// Creates the built-in Torrey theme.
    public init() {}

    private let github = GitHubMarkdownStyle()
    private static let ink = color(light: 0x3E3E3E, dark: 0xE4E3E9)
    private static let deepTeal = color(light: 0x005F73, dark: 0x70CBDD)
    private static let teal = color(light: 0x087C7F, dark: 0x56CFCA)
    private static let mint = color(light: 0x347B63, dark: 0x94D2BD)
    private static let paper = color(light: 0xE4E3E9, dark: 0x323138)
    private static let body = color(light: 0x1A1A1A, dark: 0xF2F2F4)
    private static let quoteLine = color(light: 0xE4E3E9, dark: 0x51505A)
    private static let sand = color(light: 0x866C21, dark: 0xE9D8A6)

    public var textColor: Color { Self.body }
    public var emphasisColor: Color? { nil }
    public var headingScales: [CGFloat] { github.headingScales }
    public var headingColor: Color { Self.deepTeal }

    /// Returns the Torrey theme's accent for the given heading level.
    public func headingColor(for level: Int) -> Color {
        switch level {
        case 1: Self.deepTeal
        case 2: Self.teal
        case 3: Self.mint
        default: Self.ink
        }
    }

    public var codeColor: Color { Self.ink }
    public var codeBackgroundColor: Color { Self.paper }
    public var codeBlockBackgroundColor: Color { codeBackgroundColor }
    public var listMarkerColor: Color { Self.teal }
    public var orderedListMarkerColor: Color { Self.deepTeal }
    public var blockquoteColor: Color { Self.ink }
    public var blockquoteLineColor: Color { Self.quoteLine }
    public var linkColor: Color { Self.teal }
    public var imageColor: Color { Self.sand }
    public var completedTaskColor: Color { github.completedTaskColor }
    public var tableHeaderTintAlpha: CGFloat { github.tableHeaderTintAlpha }
    public var blockquotePrefixDimAlpha: CGFloat { github.blockquotePrefixDimAlpha }

    private static func color(light: UInt32, dark: UInt32) -> Color {
        func components(_ rgb: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((rgb >> 16) & 0xFF) / 255,
             CGFloat((rgb >> 8) & 0xFF) / 255,
             CGFloat(rgb & 0xFF) / 255)
        }
        return adaptiveColor(light: components(light), dark: components(dark))
    }
}
