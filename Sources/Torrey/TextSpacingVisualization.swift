import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Ephemeral layout annotations, never written to the Markdown source.
public extension NSAttributedString.Key {
    static let markdownHeaderSpacing = NSAttributedString.Key("Torrey.headerSpacing")
    static let markdownParagraphSpacing = NSAttributedString.Key("Torrey.paragraphSpacing")
}

/// Diagnostic geometry from the already laid-out TextKit 2 viewport.
@MainActor
public enum TextSpacingVisualization {
    public enum Kind: Equatable, Sendable { case line, paragraph, header, blockPadding }
    public struct Region {
        public let rect: CGRect
        public let kind: Kind
    }

    /// No layout is forced and no text attributes or selection are changed.
    public static func regions(layout: NSTextLayoutManager, storage: NSAttributedString,
                               origin: CGPoint, width: CGFloat, visibleRect: CGRect) -> [Region] {
        guard let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange,
              storage.length > 0 else { return [] }
        var result: [Region] = []
        func append(_ y: CGFloat, _ height: CGFloat, _ kind: Kind) {
            guard height > 0, height.isFinite, y.isFinite, width > 0 else { return }
            let rect = CGRect(x: origin.x, y: origin.y + y, width: width, height: height)
            if rect.intersects(visibleRect) { result.append(Region(rect: rect, kind: kind)) }
        }
        layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            guard fragment.state == .layoutAvailable else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard offset >= 0, offset < storage.length,
                  let style = storage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle else { return true }
            let lines = fragment.textLineFragments.filter { $0.characterRange.length > 0 }
            guard let first = lines.first, let last = lines.last else { return true }
            let frame = fragment.layoutFragmentFrame
            // Typographic bounds exclude added spacing. The first line's y
            // includes its leading gaps; later lines leave those gaps between
            // bounds. At the document edges TextKit can omit requested space.
            let before = min(max(0, style.paragraphSpacingBefore), max(0, first.typographicBounds.minY))
            let firstLineSpacing = min(max(0, style.lineSpacing), max(0, first.typographicBounds.minY - before))
            let beforeEnd = frame.minY + first.typographicBounds.minY - firstLineSpacing
            let header = min(before,
                (storage.attribute(.markdownHeaderSpacing, at: offset, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0)
            append(beforeEnd - before, before - header, .blockPadding)
            append(beforeEnd - header, header, .header)
            var previousLineEnd: CGFloat = 0
            for (index, line) in lines.enumerated() {
                let available = max(0, line.typographicBounds.minY - previousLineEnd)
                let spacing = index == 0 ? firstLineSpacing : min(max(0, style.lineSpacing), available)
                append(frame.minY + line.typographicBounds.minY - spacing, spacing, .line)
                previousLineEnd = line.typographicBounds.maxY
            }
            let bottom = frame.minY + last.typographicBounds.maxY
            let after = min(max(0, style.paragraphSpacing), max(0, frame.maxY - bottom))
            let paragraph = min(after,
                (storage.attribute(.markdownParagraphSpacing, at: offset, effectiveRange: nil) as? NSNumber)?.doubleValue ?? after)
            append(bottom, paragraph, .paragraph)
            append(bottom + paragraph, after - paragraph, .blockPadding)
            return true
        }
        return result
    }

    #if canImport(AppKit)
    public typealias Color = NSColor
    #else
    public typealias Color = UIColor
    #endif

    public static func color(for kind: Kind) -> Color {
        switch kind {
        case .line: .systemCyan.withAlphaComponent(0.3)
        case .paragraph: .systemGreen.withAlphaComponent(0.3)
        case .header: .systemPurple.withAlphaComponent(0.3)
        case .blockPadding: .systemOrange.withAlphaComponent(0.3)
        }
    }
}
