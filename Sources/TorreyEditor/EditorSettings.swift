import Torrey
import SwiftUI

/// Shared editor preferences. Each host injects its own defaults; no cross-app store.
@Observable
public final class EditorSettings {
    @ObservationIgnored private let defaults: UserDefaults
    public static let fontSizeRange = 7...28
    public static let defaultFontSize = 12
    public static let macFontSizeStep = 2
    public static let macResetFontSize = 16

    // No isolated cleanup is needed. Avoid the iOS 26.0-26.2 task-local
    // runtime crash when UIKit/XCTest releases this object outside a task.
    // https://github.com/swiftlang/swift/issues/88036
    nonisolated deinit {}

    // MARK: - Theme

    public enum Theme: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .system: "System"
            case .light:  "Light"
            case .dark:   "Dark"
            }
        }

        public var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light:  .light
            case .dark:   .dark
            }
        }
    }

    // MARK: - Stored backing (observed by @Observable)

    private var _defaultMode: String
    private var _fontFamily: String
    private var _monospaceFontFamily: String
    private var _fontSize: Int
    private var _headerSizes: Bool
    private var _highlightHeaderSizes: Bool
    private var _theme: String
    private var _markdownTheme: MarkdownTheme
    private var _spellCheck: Bool
    private var _autoCorrection: Bool
    private var _paragraphSpacing: Int
    private var _lineSpacing: Int
    private var _collapseHeaderSpacingAfterBlankLine: Bool
    private var _headerSpacing: Int
    private var _showLineNumbers: Bool
    private var _flowParagraphsInRender: Bool
    private var _showStatusBar: Bool

    // MARK: - Public accessors with validation + persistence

    /// Default mode when opening a document.
    public var defaultMode: EditorMode {
        get { EditorMode(rawValue: _defaultMode) ?? .render }
        set {
            _defaultMode = newValue.rawValue
            defaults.set(_defaultMode, forKey: Keys.defaultMode)
        }
    }

    /// Font family for the editor.
    public var fontFamily: FontFamily {
        get { FontFamily(rawValue: _fontFamily) ?? .sfMono }
        set {
            _fontFamily = newValue.rawValue
            defaults.set(_fontFamily, forKey: Keys.fontFamily)
        }
    }

    /// Monospace font family used for frontmatter (and code when body font is proportional).
    public var monospaceFontFamily: FontFamily {
        get {
            if let family = FontFamily(rawValue: _monospaceFontFamily), family.isMonospaced {
                return family
            }
            return .sfMono
        }
        set {
            let resolved = newValue.isMonospaced ? newValue : .sfMono
            _monospaceFontFamily = resolved.rawValue
            defaults.set(_monospaceFontFamily, forKey: Keys.monospaceFontFamily)
        }
    }

    /// Editor font size in points, clamped to 7–28.
    public var fontSize: Int {
        get { _fontSize }
        set {
            _fontSize = max(Self.fontSizeRange.lowerBound, min(Self.fontSizeRange.upperBound, newValue))
            defaults.set(_fontSize, forKey: Keys.fontSize)
        }
    }

    /// Whether Render mode uses larger font sizes for headings.
    public var headerSizes: Bool {
        get { _headerSizes }
        set {
            _headerSizes = newValue
            defaults.set(_headerSizes, forKey: Keys.headerSizes)
        }
    }

    /// Whether Highlight mode uses larger headings while keeping Markdown visible.
    public var highlightHeaderSizes: Bool {
        get { _highlightHeaderSizes }
        set {
            _highlightHeaderSizes = newValue
            defaults.set(newValue, forKey: Keys.highlightHeaderSizes)
        }
    }

    /// Whether Render mode joins consecutive source lines that aren't
    /// separated by a blank line into one flowing paragraph (CommonMark soft
    /// break semantics). When off, Render mode preserves every source line
    /// break, matching what Text and Highlight modes show.
    public var flowParagraphsInRender: Bool {
        get { _flowParagraphsInRender }
        set {
            _flowParagraphsInRender = newValue
            defaults.set(newValue, forKey: Keys.flowParagraphsInRender)
        }
    }

    /// Markdown theme controlling heading scales and colors.
    public var markdownTheme: MarkdownTheme {
        get { _markdownTheme }
        set {
            _markdownTheme = newValue
            defaults.set(newValue.rawValue, forKey: Keys.markdownTheme)
        }
    }

    /// Color scheme preference.
    public var theme: Theme {
        get { Theme(rawValue: _theme) ?? .system }
        set {
            _theme = newValue.rawValue
            defaults.set(_theme, forKey: Keys.theme)
        }
    }

    /// Whether to underline spelling errors while typing.
    public var spellCheckEnabled: Bool {
        get { _spellCheck }
        set {
            _spellCheck = newValue
            defaults.set(newValue, forKey: Keys.spellCheck)
        }
    }

    /// Whether to automatically correct typos while typing.
    public var autoCorrectionEnabled: Bool {
        get { _autoCorrection }
        set {
            _autoCorrection = newValue
            defaults.set(newValue, forKey: Keys.autoCorrection)
        }
    }


    /// Extra space below paragraphs, in points at the 12 pt reference size.
    public var paragraphSpacing: Int {
        get { _paragraphSpacing }
        set {
            _paragraphSpacing = max(0, min(32, newValue))
            defaults.set(_paragraphSpacing, forKey: Keys.paragraphSpacing)
        }
    }

    /// Applied spacing for a body font, including any Dynamic Type scaling.
    public func spacing(for fontSize: CGFloat) -> MarkdownSpacing {
        MarkdownSpacing(fontSize: fontSize, line: CGFloat(lineSpacing),
                        paragraph: CGFloat(paragraphSpacing), header: CGFloat(headerSpacing))
    }

    /// Line spacing in points at 12 pt, clamped to 0–16.
    public var lineSpacing: Int {
        get { _lineSpacing }
        set {
            _lineSpacing = max(0, min(16, newValue))
            defaults.set(_lineSpacing, forKey: Keys.lineSpacing)
        }
    }


    /// Omit the extra header spacing when a blank Markdown line already precedes a heading.
    public var collapseHeaderSpacingAfterBlankLine: Bool {
        get { _collapseHeaderSpacingAfterBlankLine }
        set {
            _collapseHeaderSpacingAfterBlankLine = newValue
            defaults.set(newValue, forKey: Keys.collapseHeaderSpacingAfterBlankLine)
        }
    }

    /// Extra spacing above headings, except at document start, in points at 12 pt.
    public var headerSpacing: Int {
        get { _headerSpacing }
        set {
            _headerSpacing = max(0, min(32, newValue))
            defaults.set(_headerSpacing, forKey: Keys.headerSpacing)
        }
    }

    /// Whether the line number gutter is visible.
    public var showLineNumbers: Bool {
        get { _showLineNumbers }
        set {
            _showLineNumbers = newValue
            defaults.set(_showLineNumbers, forKey: Keys.showLineNumbers)
        }
    }

    /// Whether the bottom status bar (word/character count, caret position)
    /// is visible.
    public var showStatusBar: Bool {
        get { _showStatusBar }
        set {
            _showStatusBar = newValue
            defaults.set(newValue, forKey: Keys.showStatusBar)
        }
    }

    /// Typography used by a host when a preference has never been saved.
    public struct TypographyDefaults {
        public var fontFamily: FontFamily = .sfMono
        public var monospaceFontFamily: FontFamily = .sfMono
        public var fontSize = EditorSettings.defaultFontSize
        public var lineSpacing = 2
        public var paragraphSpacing = 2
        public var headerSpacing = 8

        public init() {}
    }

    // MARK: - Init

    /// Loads editor preferences, using the host's theme when no valid selection is stored.
    public init(defaults: UserDefaults = .standard, defaultMarkdownTheme: MarkdownTheme = .preview,
                typography: TypographyDefaults = .init()) {
        self.defaults = defaults
        let d = defaults
        _defaultMode = d.string(forKey: Keys.defaultMode) ?? EditorMode.render.rawValue
        _fontFamily = d.string(forKey: Keys.fontFamily) ?? typography.fontFamily.rawValue
        let storedMono = d.string(forKey: Keys.monospaceFontFamily).flatMap(FontFamily.init(rawValue:))
        _monospaceFontFamily = (storedMono?.isMonospaced == true ? storedMono : nil)?.rawValue ?? typography.monospaceFontFamily.rawValue
        let storedSize = d.integer(forKey: Keys.fontSize)
        _fontSize = storedSize > 0 ? max(Self.fontSizeRange.lowerBound, min(Self.fontSizeRange.upperBound, storedSize)) : typography.fontSize
        _headerSizes = (d.object(forKey: Keys.headerSizes) as? Bool) ?? true
        _highlightHeaderSizes = d.bool(forKey: Keys.highlightHeaderSizes)
        _theme = d.string(forKey: Keys.theme) ?? "system"
        _markdownTheme = d.string(forKey: Keys.markdownTheme).flatMap(MarkdownTheme.init(rawValue:)) ?? defaultMarkdownTheme
        _spellCheck = (d.object(forKey: Keys.spellCheck) as? Bool) ?? true
        _autoCorrection = (d.object(forKey: Keys.autoCorrection) as? Bool) ?? false
        let storedLineSpacing = d.object(forKey: Keys.lineSpacing) as? Int
        _lineSpacing = storedLineSpacing.map { max(0, min(16, $0)) } ?? typography.lineSpacing
        _paragraphSpacing = (d.object(forKey: Keys.paragraphSpacing) as? Int).map { max(0, min(32, $0)) } ?? typography.paragraphSpacing
        _collapseHeaderSpacingAfterBlankLine = d.object(forKey: Keys.collapseHeaderSpacingAfterBlankLine) as? Bool ?? true
        _headerSpacing = (d.object(forKey: Keys.headerSpacing) as? Int).map { max(0, min(32, $0)) } ?? typography.headerSpacing
        _showLineNumbers = (d.object(forKey: Keys.showLineNumbers) as? Bool) ?? false
        _flowParagraphsInRender = (d.object(forKey: Keys.flowParagraphsInRender) as? Bool) ?? false
        _showStatusBar = (d.object(forKey: Keys.showStatusBar) as? Bool) ?? true
    }

    /// A value snapshot allows hosts to batch one live presentation update.
    public struct Values: Equatable {
        public let fontFamily: FontFamily
        public let monospaceFontFamily: FontFamily
        public let fontSize: Int
        public let headerSizes: Bool
        public let highlightHeaderSizes: Bool
        public let theme: Theme
        public let markdownTheme: MarkdownTheme
        public let spellCheckEnabled: Bool
        public let autoCorrectionEnabled: Bool
        public var paragraphSpacing: Int = 2
        public let lineSpacing: Int
        public var collapseHeaderSpacingAfterBlankLine = true
        public let headerSpacing: Int
        public let showLineNumbers: Bool
        public let flowParagraphsInRender: Bool
        public let showStatusBar: Bool
    }
    public var values: Values {
        Values(fontFamily: fontFamily, monospaceFontFamily: monospaceFontFamily, fontSize: fontSize, headerSizes: headerSizes,
               highlightHeaderSizes: highlightHeaderSizes,
               theme: theme, markdownTheme: markdownTheme, spellCheckEnabled: spellCheckEnabled,
               autoCorrectionEnabled: autoCorrectionEnabled, paragraphSpacing: paragraphSpacing, lineSpacing: lineSpacing, collapseHeaderSpacingAfterBlankLine: collapseHeaderSpacingAfterBlankLine, headerSpacing: headerSpacing,
               showLineNumbers: showLineNumbers, flowParagraphsInRender: flowParagraphsInRender, showStatusBar: showStatusBar)
    }

    private enum Keys {
        static let defaultMode    = "defaultMode"
        static let fontFamily     = "fontFamily"
        static let monospaceFontFamily = "monospaceFontFamily"
        static let fontSize       = "fontSize"
        static let headerSizes    = "headerSizes"
        static let highlightHeaderSizes = "highlightHeaderSizes"
        static let theme          = "theme"
        static let markdownTheme  = "markdownTheme"
        static let spellCheck     = "spellCheckEnabled"
        static let autoCorrection = "autoCorrectionEnabled"
        static let paragraphSpacing = "paragraphSpacing"
        static let lineSpacing    = "lineSpacing"
        static let collapseHeaderSpacingAfterBlankLine = "collapseHeaderSpacingAfterBlankLine"
        static let headerSpacing = "headerSpacing"
        static let showLineNumbers = "showLineNumbers"
        static let flowParagraphsInRender = "flowParagraphsInRender"
        static let showStatusBar = "showStatusBar"
    }
}
