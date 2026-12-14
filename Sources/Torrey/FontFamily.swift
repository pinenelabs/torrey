import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Available font families for the editor.
nonisolated public enum FontFamily: String, CaseIterable, Identifiable, Sendable {
    case vulfMonoCode = "vulfMonoCode"
    case allo = "allo"
    case sfMono = "sfMono"
    case sf = "sf"
    case spotMono = "spotMono"
    case foundersGrotesque = "foundersGrotesque"
    case avenirNext = "avenirNext"
    case katagamiSans
    case katagamiRound
    case katagamiText
    case katagamiSerif
    case katagamiMono
    case ioskeleyMono

    /// Settings choices; keep legacy Vulf values readable for existing hosts.
    public static let settingsChoices: [FontFamily] = [.sfMono, .spotMono, .foundersGrotesque, .avenirNext, .sf]

    /// Monospaced font families selectable for frontmatter and code.
    public static var monospacedChoices: [FontFamily] {
        allCases.filter(\.isMonospaced)
    }

    public var isMonospaced: Bool {
        switch self {
        case .vulfMonoCode, .sfMono, .spotMono, .katagamiMono, .ioskeleyMono: true
        case .allo, .sf, .foundersGrotesque, .avenirNext,
             .katagamiSans, .katagamiRound, .katagamiText, .katagamiSerif: false
        }
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .vulfMonoCode: "Vulf Mono Code"
        case .allo: "Allo"
        case .sfMono: "SF Mono"
        case .sf: "SF"
        case .spotMono: "Spot Mono"
        case .foundersGrotesque: "Founders Grotesque"
        case .avenirNext: "Avenir Next"
        case .katagamiSans: "Katagami Sans"
        case .katagamiRound: "Katagami Round"
        case .katagamiText: "Katagami Text"
        case .katagamiSerif: "Katagami Serif"
        case .katagamiMono: "Katagami Mono"
        case .ioskeleyMono: "Ioskeley Mono"
        }
    }

    #if canImport(UIKit)
    /// Resolves the family by PostScript name, falling back to a system font with matching proportional or monospaced spacing.
    public func font(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        resolvedFont(ofSize: size, weight: weight)
    }
    #elseif canImport(AppKit)
    /// Resolves the family by PostScript name, falling back to a system font with matching proportional or monospaced spacing.
    public func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        resolvedFont(ofSize: size, weight: weight)
    }
    #endif

    private func resolvedFont(ofSize size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
        switch self {
        case .vulfMonoCode:
            let name: String
            switch weight {
            case .bold, .semibold: name = "VulfMonoCode-Bold"
            case .light, .thin:    name = "VulfMonoCode-Light"
            case .black, .heavy:   name = "VulfMonoCode-Black"
            default:               name = "VulfMonoCode-Regular"
            }
            return PlatformFont(name: name, size: size)
                ?? PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)

        case .allo:
            let suffix: String
            switch weight {
            case .ultraLight: suffix = "ExtraLight"
            case .thin: suffix = "Thin"
            case .light: suffix = "Light"
            case .medium: suffix = "Medium"
            case .semibold: suffix = "SemiBold"
            case .bold: suffix = "Bold"
            case .heavy: suffix = "ExtraBold"
            case .black: suffix = "Black"
            default: suffix = "Regular"
            }
            return PlatformFont(name: "Allo-" + suffix, size: size)
                ?? PlatformFont.systemFont(ofSize: size, weight: weight)

        case .sfMono:
            let name: String
            switch weight {
            case .bold:     name = "SFMono-Bold"
            case .semibold: name = "SFMono-Semibold"
            case .medium:   name = "SFMono-Medium"
            case .light:    name = "SFMono-Light"
            case .thin:     name = "SFMono-Light"       // SF Mono has no thin; use light
            default:        name = "SFMono-Regular"
            }
            return PlatformFont(name: name, size: size)
                ?? PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)

        case .spotMono:
            let suffix: String
            switch weight {
            case .bold, .semibold, .black, .heavy: suffix = "Bold"
            case .medium: suffix = "Medium"
            default: suffix = "Regular"
            }
            return PlatformFont(name: "SpotMono-" + suffix, size: size)
                ?? PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)

        case .foundersGrotesque:
            let suffix: String
            switch weight {
            case .bold, .black, .heavy: suffix = "Bold"
            case .semibold: suffix = "Semibold"
            case .medium: suffix = "Medium"
            case .light, .thin, .ultraLight: suffix = "Light"
            default: suffix = "Regular"
            }
            return PlatformFont(name: "FoundersGrotesk-" + suffix, size: size)
                ?? PlatformFont.systemFont(ofSize: size, weight: weight)

        case .avenirNext:
            let suffix: String
            switch weight {
            case .bold: suffix = "Bold"
            case .semibold: suffix = "DemiBold"
            case .medium: suffix = "Medium"
            case .black, .heavy: suffix = "Heavy"
            case .light, .thin, .ultraLight: suffix = "UltraLight"
            default: suffix = "Regular"
            }
            return PlatformFont(name: "AvenirNext-" + suffix, size: size)
                ?? PlatformFont.systemFont(ofSize: size, weight: weight)

        case .katagamiSans, .katagamiRound, .katagamiText, .katagamiSerif, .katagamiMono:
            let suffix: String
            switch weight {
            case .ultraLight: suffix = "Thin"
            case .thin: suffix = "ExtraLight"
            case .light: suffix = "Light"
            case .medium: suffix = "Medium"
            case .semibold: suffix = "SemiBold"
            case .bold: suffix = "Bold"
            case .heavy: suffix = self == .katagamiMono ? "Bold" : "ExtraBold"
            case .black: suffix = self == .katagamiMono ? "Bold" : "Black"
            default: suffix = "Regular"
            }
            let name = title.replacingOccurrences(of: " ", with: "") + "-" + suffix
            let fallback: FontFamily = isMonospaced ? .sfMono : .sf
            return PlatformFont(name: name, size: size) ?? fallback.font(ofSize: size, weight: weight)

        case .ioskeleyMono:
            let name: String
            switch weight {
            case .ultraLight, .thin, .light: name = "Ioskeley-Mono-Light"
            case .medium: name = "Ioskeley-Mono-Medium"
            case .semibold: name = "Ioskeley-Mono-Semibold"
            case .bold, .heavy, .black: name = "Ioskeley-Mono-Bold"
            default: name = "Ioskeley-Mono"
            }
            return PlatformFont(name: name, size: size) ?? FontFamily.sfMono.font(ofSize: size, weight: weight)

        case .sf:
            return PlatformFont.systemFont(ofSize: size, weight: weight)
        }
    }

}
