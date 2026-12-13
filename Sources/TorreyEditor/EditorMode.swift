//
//  EditorMode.swift
//  TorreyEditor
//

import Foundation

/// Represents the editing/viewing modes for Markdown documents
public enum EditorMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case text
    case highlight
    case render
    case lists

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lists: return "Lists"
        case .text:
            return "Plain Text"
        case .highlight:
            return "MD Highlight"
        case .render:
            return "MD Render"
        }
    }

    /// Single-letter label for compact UI (e.g. macOS toolbar segmented control)
    public var shortTitle: String {
        switch self {
        case .lists:     return "L"
        case .text:      return "T"
        case .highlight: return "H"
        case .render:    return "R"
        }
    }

    public var iconName: String {
        switch self {
        case .lists: return "list.bullet.rectangle"
        case .text:
            return "doc.plaintext"
        case .highlight:
            return "highlighter"
        case .render:
            return "doc.richtext"
        }
    }

    public var description: String {
        switch self {
        case .lists: return "Select, edit, and reorder Markdown rows"
        case .text:
            return "Plain text, no highlighting"
        case .highlight:
            return "Syntax coloring with TextKit 2"
        case .render:
            return "Fully formatted WYSIWYG editing"
        }
    }

    public var usesRenderedText: Bool {
        self == .render || self == .lists
    }

    /// VoiceOver label for a mode option.
    public var accessibilityLabel: String {
        "\(title) mode"
    }
}
