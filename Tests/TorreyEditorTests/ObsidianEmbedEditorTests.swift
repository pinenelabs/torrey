//
//  ObsidianEmbedEditorTests.swift
//  TorreyEditorTests
//
//  Editor tests: `recognizesObsidianEmbeds`, `widthHint` clamping &
//  never-upscale, unavailable placeholder width clamping, reference-aware
//  image callbacks (`imageReferenceProvider`, `imageReferenceAllowed`,
//  `onImageReferencePreview`), and `MarkdownEditorView` integration.
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Torrey
@testable import TorreySyntax
@testable import TorreyEditor

@MainActor
final class ObsidianEmbedEditorTests: XCTestCase {

    private func renderController(_ source: String, width: CGFloat = 900) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.recognizesObsidianEmbeds = true
        controller.imagesEnabled = true
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func attachmentBounds(in controller: MacEditorViewController) -> [NSRect] {
        guard let storage = controller.listsEditor.textStorage else { return [] }
        var bounds: [NSRect] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment {
                bounds.append(attachment.bounds)
            }
        }
        return bounds
    }

    func testWidthHintClampsDownscalesNeverUpscalesAndClampsUnavailablePlaceholder() throws {
        let source = """
        ![[wide.jpg|300]]

        ![[small.jpg|500]]

        ![[missing.jpg|260]]
        """
        let (controller, window) = renderController(source, width: 900)
        defer { controller.finishEditingSession(); window.close() }

        var seenReferences: [MarkdownImageReference] = []
        controller.imageReferenceAllowed = { ref in
            seenReferences.append(ref)
            return ref.isStandalone
        }
        controller.imageReferenceProvider = { ref in
            switch ref.destination {
            case "wide.jpg":
                return NSImage(size: NSSize(width: 1000, height: 500))
            case "small.jpg":
                return NSImage(size: NSSize(width: 200, height: 100))
            default:
                return nil
            }
        }
        controller.setMode(.render)

        XCTAssertEqual(seenReferences.map(\.syntax), [
            .obsidianEmbed(widthHint: 300),
            .obsidianEmbed(widthHint: 500),
            .obsidianEmbed(widthHint: 260)
        ])

        let wideBounds = attachmentBounds(in: controller)
        XCTAssertEqual(wideBounds.count, 3)
        // 1. `wide.jpg` (1000x500) with `|300` scales down to 300x150.
        XCTAssertEqual(wideBounds[0].width, 300, accuracy: 0.5)
        XCTAssertEqual(wideBounds[0].height, 150, accuracy: 0.5)
        // 2. `small.jpg` (200x100) with `|500` NEVER upscales past 200x100.
        XCTAssertEqual(wideBounds[1].width, 200, accuracy: 0.5)
        XCTAssertEqual(wideBounds[1].height, 100, accuracy: 0.5)
        // 3. `missing.jpg` (nil image) with `|260` clamps unavailable box width to 260.
        XCTAssertEqual(wideBounds[2].width, 260, accuracy: 0.5)
        XCTAssertEqual(wideBounds[2].height, 90, accuracy: 0.5)

        // Narrowing the window below 300 clamps `wide.jpg|300` to the container width!
        window.setContentSize(NSSize(width: 220, height: 600))
        controller.view.frame = NSRect(x: 0, y: 0, width: 220, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        let narrowBounds = attachmentBounds(in: controller)
        XCTAssertLessThan(narrowBounds[0].width, 220)
        XCTAssertEqual(narrowBounds[0].height, narrowBounds[0].width * 0.5, accuracy: 1.0)
    }

    func testReferenceCallbacksPreviewAndStringFallbackWorkThroughMarkdownEditorView() throws {
        var text = "![[./harbor%20view.jpg|360]]\n*Sunset at the cove*"
        let binding = Binding(get: { text }, set: { text = $0 })
        var capturedController: MacEditorViewController?
        var previewedRef: MarkdownImageReference?

        let view = MarkdownEditorView(
            text: binding,
            mode: .render,
            imagesEnabled: true,
            imageReferenceProvider: { ref in
                XCTAssertEqual(ref.destination, "./harbor%20view.jpg", "Must never percent-decode or strip ./")
                return NSImage(size: NSSize(width: 720, height: 360))
            },
            imageReferenceAllowed: { $0.isStandalone },
            onImageReferencePreview: { previewedRef = $0 },
            recognizesObsidianEmbeds: true,
            ready: { capturedController = $0 }
        )

        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        // `ready` arrives in a main-actor task after the controller is made.
        let deadline = Date().addingTimeInterval(2)
        while capturedController == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

        let controller = try XCTUnwrap(capturedController)
        defer { controller.finishEditingSession(); window.close() }

        XCTAssertEqual(controller.listsEditor.string, "\u{FFFC}\nSunset at the cove")
        let bounds = attachmentBounds(in: controller)
        XCTAssertEqual(bounds.count, 1)
        XCTAssertEqual(bounds[0].width, 360, accuracy: 0.5)
        XCTAssertEqual(bounds[0].height, 180, accuracy: 0.5)

        // Triggering photo preview calls `onImageReferencePreview` with full syntax metadata.
        controller.beginPhotoInteraction(NSRange(location: 0, length: 1))
        controller.previewPhoto(NSRange(location: 0, length: 1))
        XCTAssertEqual(previewedRef?.destination, "./harbor%20view.jpg")
        XCTAssertEqual(previewedRef?.syntax, .obsidianEmbed(widthHint: 360))
    }

    // MARK: - Exact source edits beside embeds

    private func typingEditor(_ source: String, placeholders: Bool) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.recognizesWikiLinks = true
        controller.recognizesObsidianEmbeds = true
        controller.imagesEnabled = true
        if placeholders {
            controller.imageReferenceAllowed = { $0.syntax != .standard }
            controller.imageReferenceProvider = { _ in NSImage(size: NSSize(width: 120, height: 60)) }
        }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    func testRenderModeTypingBesideEmbedsEditsExactSourceBytesAfterNonBMPText() throws {
        let source = "🌿🦊 [[Alex Morgan|Alex]] before ![[a_b.png|300]] mid ![[c.png|Cee]] end"
        let ns = source as NSString
        let first = ns.range(of: "![[a_b.png|300]]"), second = ns.range(of: "![[c.png|Cee]]")
        for placeholders in [false, true] {
            let (controller, window) = typingEditor(source, placeholders: placeholders)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            func shown() -> NSString { view.string as NSString }
            let firstShown = placeholders ? "\u{FFFC}" : "🖼 a_b.png"
            let secondShown = placeholders ? "\u{FFFC}" : "🖼 Cee"
            // Placeholder photos get display-only line breaks around them (`blockImages`).
            let gap = placeholders ? "\n" : ""
            XCTAssertEqual(view.string, "🌿🦊 Alex before \(gap)\(firstShown)\(gap) mid \(gap)\(secondShown)\(gap) end",
                           "placeholders=\(placeholders)")

            func type(_ text: String, at location: Int, replacing length: Int = 0) {
                view.setSelectedRange(NSRange(location: location, length: length))
                view.insertText(text, replacementRange: view.selectedRange())
            }
            func check(_ expected: String, _ line: UInt = #line) {
                XCTAssertEqual(controller.text, expected, "placeholders=\(placeholders)", line: line)
                view.undoManager?.undo()
                XCTAssertEqual(controller.text, source, "undo, placeholders=\(placeholders)", line: line)
            }
            let firstRendered = shown().range(of: firstShown)
            let secondRendered = shown().range(of: secondShown, options: .backwards)

            // Typing at a placeholder photo's edge starts its own line (as for standard
            // images); either way the embed's bytes stay exactly as written.
            type("X", at: firstRendered.location)
            check(ns.replacingCharacters(in: NSRange(location: first.location, length: 0), with: gap + "X" + gap))
            type("Y", at: NSMaxRange(firstRendered))
            check(ns.replacingCharacters(in: NSRange(location: NSMaxRange(first), length: 0), with: gap + "Y" + gap))
            type("Z", at: NSMaxRange(secondRendered))
            check(ns.replacingCharacters(in: NSRange(location: NSMaxRange(second), length: 0), with: gap + "Z" + gap))
            // Replacing all the text between the embeds keeps both embeds' bytes.
            let between = NSRange(location: NSMaxRange(firstRendered), length: secondRendered.location - NSMaxRange(firstRendered))
            type("-", at: between.location, replacing: between.length)
            check(ns.replacingCharacters(in: NSRange(location: NSMaxRange(first), length: second.location - NSMaxRange(first)), with: "-"))
            // Typing in the alias after the emoji still edits only the alias.
            type("!", at: shown().range(of: "Alex").location + 2)
            check(ns.replacingCharacters(in: NSRange(location: ns.range(of: "|Alex]]").location + 3, length: 0), with: "!"))
        }
    }
}
#endif
