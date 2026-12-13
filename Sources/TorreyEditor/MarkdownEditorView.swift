#if os(macOS)
import AppKit
import Torrey
import TorreySyntax
import SwiftUI

/// Native editor host used by applications that own their own document lifecycle.
/// The binding always contains Markdown source, never rendered attachment storage.
public struct MarkdownEditorView: NSViewControllerRepresentable {
    @Binding private var text: String
    private let settingsValues: EditorSettings.Values?
    private let mode: EditorMode
    private let editable: Bool
    private let focusRequest: Int
    public var recognizesWikiLinks: Bool
    public var recognizesObsidianEmbeds: Bool
    public var linkResolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)?
    public var linkRevision: Int
    private let imagesEnabled: Bool
    private let imagePresentation: ImagePresentation?
    private let imageRevision: Int
    private let imageProvider: (String) -> NSImage?
    private let allowsImage: (String) -> Bool
    private let imagePreview: ((String) -> Void)?
    private let imageReferenceProvider: ((MarkdownImageReference) -> NSImage?)?
    private let imageReferenceAllowed: ((MarkdownImageReference) -> Bool)?
    private let onImageReferencePreview: ((MarkdownImageReference) -> Void)?
    private let compactImageLabel: ((MarkdownImageReference) -> String?)?
    private let photoReordering: Bool
    private let photoDropsAtBlockBoundaries: Bool
    private let fileDrop: (NSPasteboard) -> Bool
    private let allowsLinkEditing: Bool
    private let onOpenLink: ((MarkdownEditorLink, NSEvent?) -> Bool)?
    private let onHoverLink: ((MarkdownEditorLinkHover?) -> Void)?
    private let ready: (MacEditorViewController) -> Void

    public init(text: Binding<String>, mode: EditorMode, settings: EditorSettings? = nil, editable: Bool = true, focusRequest: Int = 0,
                imagesEnabled: Bool = false, imagePresentation: ImagePresentation? = nil, imageRevision: Int = 0, imageProvider: @escaping (String) -> NSImage? = { _ in nil },
                allowsImage: @escaping (String) -> Bool = { _ in false },
                imagePreview: ((String) -> Void)? = nil,
                imageReferenceProvider: ((MarkdownImageReference) -> NSImage?)? = nil,
                imageReferenceAllowed: ((MarkdownImageReference) -> Bool)? = nil,
                onImageReferencePreview: ((MarkdownImageReference) -> Void)? = nil,
                compactImageLabel: ((MarkdownImageReference) -> String?)? = nil,
                photoReordering: Bool = false,
                photoDropsAtBlockBoundaries: Bool = false,
                fileDrop: @escaping (NSPasteboard) -> Bool = { _ in false },
                recognizesWikiLinks: Bool = false,
                recognizesObsidianEmbeds: Bool = false,
                linkRevision: Int = 0,
                linkResolver: (@Sendable (MarkdownLinkTarget) -> MarkdownResolvedLink?)? = nil,
                allowsLinkEditing: Bool = false,
                onOpenLink: ((MarkdownEditorLink, NSEvent?) -> Bool)? = nil,
                onHoverLink: ((MarkdownEditorLinkHover?) -> Void)? = nil,
                ready: @escaping (MacEditorViewController) -> Void = { _ in }) {
        _text = text; self.mode = mode; self.settingsValues = settings?.values; self.editable = editable; self.focusRequest = focusRequest
        self.recognizesWikiLinks = recognizesWikiLinks
        self.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        self.linkRevision = linkRevision
        self.linkResolver = linkResolver
        self.imagesEnabled = imagesEnabled
        self.imagePresentation = imagePresentation
        self.imageRevision = imageRevision; self.imageProvider = imageProvider; self.allowsImage = allowsImage
        self.imagePreview = imagePreview
        self.imageReferenceProvider = imageReferenceProvider
        self.imageReferenceAllowed = imageReferenceAllowed
        self.onImageReferencePreview = onImageReferencePreview
        self.compactImageLabel = compactImageLabel
        self.photoReordering = photoReordering
        self.photoDropsAtBlockBoundaries = photoDropsAtBlockBoundaries
        self.fileDrop = fileDrop; self.ready = ready
        self.allowsLinkEditing = allowsLinkEditing
        self.onOpenLink = onOpenLink
        self.onHoverLink = onHoverLink
    }
    public func makeCoordinator() -> Coordinator { Coordinator() }
    public final class Coordinator {
        var imageRevision = -1
        var linkRevision: Int?
        var focusRequest = 0
        public init() {}
    }
    public func makeNSViewController(context: Context) -> MacEditorViewController {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.fontFamily = .sf
        controller.fontSize = 16
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.linkResolver = linkResolver
        controller.recognizesWikiLinks = recognizesWikiLinks
        controller.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        controller.imageReferenceProvider = imageReferenceProvider
        controller.imageReferenceAllowed = imageReferenceAllowed
        controller.onImageReferencePreview = onImageReferencePreview
        controller.compactImageLabel = compactImageLabel
        controller.allowsLinkEditing = allowsLinkEditing
        controller.onOpenLink = onOpenLink
        controller.onHoverLink = onHoverLink
        controller.onTextChange = { text = $0 }
        controller.text = text
        Task { @MainActor [weak controller] in if let controller { ready(controller) } }
        return controller
    }
    public func updateNSViewController(_ controller: MacEditorViewController, context: Context) {
        controller.onTextChange = { text = $0 }
        controller.isEditable = editable
        controller.linkResolver = linkResolver
        controller.recognizesWikiLinks = recognizesWikiLinks
        controller.recognizesObsidianEmbeds = recognizesObsidianEmbeds
        controller.imageProvider = imageProvider
        controller.imageDestinationAllowed = allowsImage
        controller.onImagePreview = imagePreview
        controller.imageReferenceProvider = imageReferenceProvider
        controller.imageReferenceAllowed = imageReferenceAllowed
        controller.onImageReferencePreview = onImageReferencePreview
        controller.compactImageLabel = compactImageLabel
        controller.allowsPhotoReordering = photoReordering
        controller.photoDropsAtBlockBoundaries = photoDropsAtBlockBoundaries
        controller.onFileDrop = fileDrop
        controller.allowsLinkEditing = allowsLinkEditing
        controller.onOpenLink = onOpenLink
        controller.onHoverLink = onHoverLink
        // `imagePresentation`, when given, wins over `imagesEnabled`.
        controller.imagePresentation = imagePresentation ?? (imagesEnabled ? .inline : .source)
        if !MarkdownEditing.sameText(controller.text, text) { controller.text = text }
        controller.setMode(mode)
        if let settingsValues { controller.applyEditorSettings(settingsValues) }
        if context.coordinator.imageRevision != imageRevision {
            context.coordinator.imageRevision = imageRevision
            controller.refreshImages()
        }
        if let previousLinkRevision = context.coordinator.linkRevision {
            if previousLinkRevision != linkRevision {
                context.coordinator.linkRevision = linkRevision
                controller.refreshLinks()
            }
        } else {
            context.coordinator.linkRevision = linkRevision
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            controller.requestEditorFocus()
        }
    }
    public static func dismantleNSViewController(_ controller: MacEditorViewController, coordinator: Coordinator) {
        controller.finishEditingSession()
    }
}
#endif
