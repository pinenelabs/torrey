import Torrey

// Preserve the editor module API while the implementation lives with the other themes.
public typealias PreviewMarkdownStyle = Torrey.PreviewMarkdownStyle

// MARK: - Theme registry

/// Built-in themes selectable from settings.
public nonisolated enum MarkdownTheme: String, CaseIterable, Identifiable, Sendable {
    case torrey
    case `default`
    case gitHub
    case preview

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .torrey:  "Torrey"
        case .default: "Default"
        case .gitHub:  "GitHub"
        case .preview: "Preview"
        }
    }

    public var style: any MarkdownStyle {
        switch self {
        case .torrey:  TorreyMarkdownStyle()
        case .default: DefaultMarkdownStyle()
        case .gitHub:  GitHubMarkdownStyle()
        case .preview: PreviewMarkdownStyle()
        }
    }
}
