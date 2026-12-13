//
//  EmbedEditingEdgeCaseTests.swift
//  TorreyEditorTests
//
//  Edge cases of editing beside rendered images: a marker is one opaque
//  replacement, typing beside a photo inside a list, quote or table cell stays
//  inline, and a composition whose visible change is ambiguous across identical
//  markers uses the composition's own range or is refused. Plus byte-exact
//  edits and undo around embeds in common shapes.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey
@testable import TorreyEditor

@MainActor
final class EmbedEditingEdgeCaseTests: XCTestCase {

    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private func editor(_ source: String, placeholders: Bool) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.recognizesWikiLinks = true
        controller.recognizesObsidianEmbeds = true
        controller.imagesEnabled = true
        if placeholders {
            controller.imageReferenceAllowed = { _ in true }
            controller.imageReferenceProvider = { _ in NSImage(size: NSSize(width: 60, height: 30)) }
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

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(a.utf16.elementsEqual(b.utf16), "\(a.debugDescription) != \(b.debugDescription) \(message)", file: file, line: line)
    }

    private func typeAndUndo(_ controller: MacEditorViewController, _ text: String, at location: Int, replacing length: Int = 0,
                             expect: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let view = controller.listsEditor
        let before = controller.text
        view.setSelectedRange(NSRange(location: location, length: length))
        view.insertText(text, replacementRange: view.selectedRange())
        same(controller.text, expect, message, file: file, line: line)
        view.undoManager?.undo()
        same(controller.text, before, "undo " + message, file: file, line: line)
        view.undoManager?.redo()
        same(controller.text, expect, "redo " + message, file: file, line: line)
        view.undoManager?.undo()
    }

    // A marker is one opaque replacement.
    func testTypingBeforeAMarkerWhoseTextIsInTheFilenameEditsOutsideIt() {
        for source in ["![[🖼 cat|cat]]", "Hi ![[🖼 cat|cat]] there"] {
            let (controller, window) = editor(source, placeholders: false)
            defer { controller.finishEditingSession(); window.close() }
            let marker = (controller.listsEditor.string as NSString).range(of: "🖼 cat")
            let token = (source as NSString).range(of: "![[🖼 cat|cat]]")
            typeAndUndo(controller, "X", at: marker.location,
                        expect: (source as NSString).replacingCharacters(in: NSRange(location: token.location, length: 0), with: "X"), source)
            typeAndUndo(controller, "Y", at: NSMaxRange(marker),
                        expect: (source as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(token), length: 0), with: "Y"), source)
        }
    }

    // Typing beside a photo in a list, quote or table cell stays inline.
    func testTypingBesideAPhotoInAContainerStaysInline() {
        for (source, reference) in [("| A |\n|---|\n| ![[a.png\\|400]] tail |", "![[a.png\\|400]]"),
                                    ("> ![[a.png]]", "![[a.png]]"), ("- ![[a.png]]", "![[a.png]]"),
                                    ("- ![a](a.png) tail", "![a](a.png)"), ("> Quote ![a](a.png)", "![a](a.png)")] {
            let (controller, window) = editor(source, placeholders: true)
            defer { controller.finishEditingSession(); window.close() }
            let photo = (controller.listsEditor.string as NSString).range(of: "\u{FFFC}")
            XCTAssertNotEqual(photo.location, NSNotFound, source)
            let token = (source as NSString).range(of: reference)
            typeAndUndo(controller, "X", at: photo.location,
                        expect: (source as NSString).replacingCharacters(in: NSRange(location: token.location, length: 0), with: "X"), source)
            typeAndUndo(controller, "Y", at: NSMaxRange(photo),
                        expect: (source as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(token), length: 0), with: "Y"), source)
        }
    }

    // An ambiguous composition uses its own range or is refused.
    func testCompositionAcrossIdenticalMarkersRemovesTheOneTheUserReplaced() {
        let source = "![[a.png|X]]![[b.png|X]]Z"
        let (controller, window) = editor(source, placeholders: false)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertEqual(view.string, "🖼 X🖼 XZ")
        let first = NSRange(location: 0, length: ("🖼 X" as NSString).length)
        view.setSelectedRange(first)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: first)
        view.insertText("", replacementRange: view.markedRange())
        same(controller.text, "![[b.png|X]]Z", "the first embed goes")
        view.undoManager?.undo()
        same(controller.text, source)

        let second = NSRange(location: first.length, length: first.length)
        view.setSelectedRange(second)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: second)
        view.insertText("", replacementRange: view.markedRange())
        same(controller.text, "![[a.png|X]]Z", "the second embed goes")
        view.undoManager?.undo()
        same(controller.text, source)
    }

    func testByteExactEditsAroundEmbedsInEveryShape() {
        for source in ["![[a.png]]\r\n\r\nText\r\n", "![[a.png]]\n![[b.png]]\n*Cap*\n\nText", "Text\n\n![[a.png|X]]\n\n![[b.png|X]]",
                       "Teh ![[a.png|X]] ![[a.png|X]] end"] {
            for placeholders in [false, true] {
                let (controller, window) = editor(source, placeholders: placeholders)
                defer { controller.finishEditingSession(); window.close() }
                let shown = controller.listsEditor.string as NSString
                // A word replaced as autocorrect replaces it.
                if let word = ["Text", "Teh"].map({ shown.range(of: $0) }).first(where: { $0.location != NSNotFound }) {
                    let sourceWord = (source as NSString).range(of: shown.substring(with: word))
                    typeAndUndo(controller, "The", at: word.location, replacing: word.length,
                                expect: (source as NSString).replacingCharacters(in: sourceWord, with: "The"), source)
                }
                // At the very end of the document.
                let end = shown.length
                let expected = placeholders && shown.hasSuffix("\u{FFFC}") ? nil : source + "!"
                if let expected, !source.hasSuffix("\n") {
                    typeAndUndo(controller, "!", at: end, expect: expected, "end \(source)")
                }
            }
        }
    }
}
#endif
