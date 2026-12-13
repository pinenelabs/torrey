//
//  PlatformTypes.swift
//  TorreyEditor
//

import Torrey
import Foundation
import CoreText

#if canImport(UIKit)
import UIKit

public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
public typealias PlatformFontDescriptor = UIFontDescriptor
public typealias PlatformImage = UIImage

#elseif canImport(AppKit)
import AppKit

public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
public typealias PlatformFontDescriptor = NSFontDescriptor
public typealias PlatformImage = NSImage

// MARK: - AppKit Color Compatibility

extension NSColor {
    /// UIKit-compatible name for labelColor
    nonisolated static var label: NSColor { .labelColor }
    /// UIKit-compatible name for secondaryLabelColor
    nonisolated static var secondaryLabel: NSColor { .secondaryLabelColor }
    /// UIKit-compatible name for secondaryLabelColor (already defined above)
    nonisolated static var tertiaryLabel: NSColor { .tertiaryLabelColor }
    /// UIKit-compatible name for separatorColor
    nonisolated static var separator: NSColor { .separatorColor }

    /// Approximate equivalent of UIColor.systemGray5 (adaptive light/dark)
    nonisolated static var systemGray5: NSColor {
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1)
            } else {
                return NSColor(srgbRed: 0.9, green: 0.9, blue: 0.92, alpha: 1)
            }
        }
    }

    /// Approximate equivalent of UIColor.systemGray3 (adaptive light/dark)
    nonisolated static var systemGray3: NSColor {
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.28, green: 0.28, blue: 0.29, alpha: 1)
            } else {
                return NSColor(srgbRed: 0.78, green: 0.78, blue: 0.80, alpha: 1)
            }
        }
    }
}

// MARK: - AppKit Font Descriptor Trait Compatibility

extension NSFontDescriptor.SymbolicTraits {
    /// UIKit-compatible name for .bold
    nonisolated static var traitBold: NSFontDescriptor.SymbolicTraits { .bold }
    /// UIKit-compatible name for .italic
    nonisolated static var traitItalic: NSFontDescriptor.SymbolicTraits { .italic }
    /// UIKit-compatible name for .monoSpace
    nonisolated static var traitMonoSpace: NSFontDescriptor.SymbolicTraits { .monoSpace }
}
#endif

// MARK: - Cross-Platform Font Helpers

/// Create a font by applying symbolic traits to a base font.
///
/// Handles API differences: UIKit's `withSymbolicTraits` returns an optional descriptor,
/// while AppKit's version is non-optional; AppKit's `NSFont(descriptor:size:)` is failable.
nonisolated func platformFont(
    from baseFont: PlatformFont,
    withTraits traits: PlatformFontDescriptor.SymbolicTraits,
    size: CGFloat
) -> PlatformFont {
    #if canImport(UIKit)
    guard let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) else {
        return baseFont
    }
    return UIFont(descriptor: descriptor, size: size)
    #elseif canImport(AppKit)
    let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits)
    return NSFont(descriptor: descriptor, size: size) ?? baseFont
    #endif
}

// MARK: - Font Helper

/// Returns a font at the given size and weight for the specified family.
///
/// - `.vulfMonoCode`: Vulf Mono Code (the host must register the font first)
/// - `.sfMono`: SF Mono (system monospaced)
/// - `.sf`: System proportional font
nonisolated func monoFont(ofSize size: CGFloat, weight: PlatformFont.Weight = .regular, family: FontFamily = .sfMono) -> PlatformFont {
    family.font(ofSize: size, weight: weight)
}
