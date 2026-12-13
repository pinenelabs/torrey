import Foundation

/// User spacing preferences are points at a 12 pt body font. Renderers receive
/// the resulting points, so headings and Dynamic Type cannot scale them twice.
public struct MarkdownSpacing: Equatable, Sendable {
    public static let referenceFontSize: CGFloat = 12
    public let line: CGFloat
    public let paragraph: CGFloat
    public let header: CGFloat

    public init(fontSize: CGFloat, line: CGFloat, paragraph: CGFloat = 2, header: CGFloat = 8) {
        let scale = fontSize.isFinite ? max(0, fontSize) / Self.referenceFontSize : 1
        self.line = max(0, line) * scale
        self.paragraph = max(0, paragraph) * scale
        self.header = max(0, header) * scale
    }
}
