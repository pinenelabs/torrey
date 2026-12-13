import SwiftUI
import Torrey

/// Shared AA control; hosts supply their own persisted settings instance.
public struct EditorTextSizeControl: View {
    @Bindable private var settings: EditorSettings
    @State private var presented = false
    public init(settings: EditorSettings) { self.settings = settings }
    public var body: some View {
        Button { presented.toggle() } label: { Text("Aa") }
            .help("Text Size").accessibilityLabel("Text Size").accessibilityIdentifier("editor-text-size")
            .popover(isPresented: $presented) {
                VStack(spacing: 12) {
                    Text("Text Size").font(.headline)
                    HStack(spacing: 18) {
                        Button { settings.fontSize -= EditorSettings.macFontSizeStep } label: { Text("A").font(.system(size: 12)) }
                            .disabled(settings.fontSize == EditorSettings.fontSizeRange.lowerBound)
                            .accessibilityLabel("Decrease text size")
                        Text("\(settings.fontSize) pt").monospacedDigit().frame(minWidth: 45)
                        Button { settings.fontSize += EditorSettings.macFontSizeStep } label: { Text("A").font(.system(size: 20)) }
                            .disabled(settings.fontSize == EditorSettings.fontSizeRange.upperBound)
                            .accessibilityLabel("Increase text size")
                    }
                    Button("Reset Size") { settings.fontSize = EditorSettings.macResetFontSize }
                }.padding(18)
            }
    }
}

/// Adjusts the space above headings in the host's editor preferences.
public struct EditorHeaderSpacingControl: View {
    @Bindable private var settings: EditorSettings

    public init(settings: EditorSettings) {
        self.settings = settings
    }

    public var body: some View {
        Stepper(value: $settings.headerSpacing, in: 0...32) {
            LabeledContent("Header Spacing", value: "\(settings.headerSpacing) pt")
        }.accessibilityIdentifier("editor-header-spacing")
    }
}

/// Adjusts the space below each paragraph at the reference font size.
public struct EditorParagraphSpacingControl: View {
    @Bindable private var settings: EditorSettings
    public init(settings: EditorSettings) { self.settings = settings }
    public var body: some View {
        Stepper(value: $settings.paragraphSpacing, in: 0...32) {
            LabeledContent("Paragraph Spacing", value: "\(settings.paragraphSpacing) pt")
        }.accessibilityIdentifier("editor-paragraph-spacing")
        Toggle("Collapse Header Spacing After a Blank Line", isOn: $settings.collapseHeaderSpacingAfterBlankLine)
            .accessibilityIdentifier("editor-collapse-header-spacing")
    }
}

public struct EditorSpacingExplanation: View {
    public init() {}
    public var body: some View {
        Text("Header, line, and paragraph spacing values are based on a 12 pt font and scale with text size.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Common editor preferences, with host-local persistence and live observation.
public struct EditorPreferencesView<AdditionalSections: View>: View {
    @Bindable private var settings: EditorSettings
    private let fontChoices: [FontFamily]
    private let monospaceFontChoices: [FontFamily]
    private let additionalSections: AdditionalSections

    public init(settings: EditorSettings, fontChoices: [FontFamily] = FontFamily.settingsChoices,
                monospaceFontChoices: [FontFamily] = FontFamily.monospacedChoices,
                @ViewBuilder additionalSections: () -> AdditionalSections) {
        self.fontChoices = fontChoices
        self.monospaceFontChoices = monospaceFontChoices
        self.settings = settings
        self.additionalSections = additionalSections()
    }

    public init(settings: EditorSettings) where AdditionalSections == EmptyView {
        self.init(settings: settings) { EmptyView() }
    }
    public var body: some View {
        Form {
            Section("Text") {
                Picker("Font", selection: $settings.fontFamily) {
                    ForEach(fontChoices) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("editor-font-family")
                Picker("Monospace Font", selection: $settings.monospaceFontFamily) {
                    ForEach(monospaceFontChoices) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("editor-monospace-font-family")
                Stepper(value: $settings.fontSize, in: EditorSettings.fontSizeRange) {
                    LabeledContent("Font Size", value: "\(settings.fontSize) pt")
                }.accessibilityLabel("Font size, \(settings.fontSize) points")
                Stepper(value: $settings.lineSpacing, in: 0...16) {
                    LabeledContent("Line Spacing", value: "\(settings.lineSpacing) pt")
                }
                EditorParagraphSpacingControl(settings: settings)
                EditorHeaderSpacingControl(settings: settings)
                EditorSpacingExplanation()
            }
            Section("Highlight Mode") {
                Toggle("Larger Headings", isOn: $settings.highlightHeaderSizes)
                    .accessibilityIdentifier("editor-highlight-larger-headings")
            }
            Section("Render Mode") {
                Toggle("Larger Headings", isOn: $settings.headerSizes)
                Toggle(isOn: $settings.flowParagraphsInRender) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Flow Paragraphs")
                        Text("Joins lines that aren't separated by a blank line, as standard Markdown does.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.accessibilityIdentifier("editor-flow-paragraphs")
            }
            Section("Theme") {
                Picker("Color Scheme", selection: $settings.theme) {
                    ForEach(EditorSettings.Theme.allCases) { Text($0.title).tag($0) }
                }
                Picker("Markdown Theme", selection: $settings.markdownTheme) {
                    ForEach(MarkdownTheme.allCases) { Text($0.title).tag($0) }
                }
            }
            additionalSections
        }.formStyle(.grouped).frame(width: 480)
    }
}
