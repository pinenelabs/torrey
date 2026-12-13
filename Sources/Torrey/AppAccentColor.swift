//
//  AppAccentColor.swift
//  Torrey
//

#if canImport(UIKit)
import UIKit

public extension UIColor {
    /// The host app's `AccentColor` asset, or `nil` when the host bundle has
    /// none. Adapts to light and dark appearance.
    nonisolated static var definedAppAccent: UIColor? {
        UIColor(named: "AccentColor", in: .main, compatibleWith: nil)
    }

    /// The host app's `AccentColor` asset, falling back to the system tint.
    nonisolated static var appAccent: UIColor { definedAppAccent ?? .systemBlue }
}

#elseif canImport(AppKit)
import AppKit

public extension NSColor {
    /// The host app's `AccentColor` asset, or `nil` when the host bundle has
    /// none. Adapts to light and dark appearance.
    nonisolated static var definedAppAccent: NSColor? {
        NSColor(named: "AccentColor", bundle: .main)
    }

    /// The host app's `AccentColor` asset, falling back to the system accent.
    nonisolated static var appAccent: NSColor { definedAppAccent ?? .controlAccentColor }
}
#endif
