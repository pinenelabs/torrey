#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor
import Torrey

/// Format → Code Block puts the fences in place of the line: no blank line
/// is added above it, and one blank line below it stays one.
@MainActor
final class CodeBlockFormatTests: XCTestCase {
    private let cases: [(source: String, line: String, expected: String)] = [
        ("Intro\nPara\n\nNext", "Para", "Intro\n```\nPara\n```\n\nNext"),
        ("# Title\nPara\nNext", "Para", "# Title\n```\nPara\n```\nNext"),
        ("Para\n\nNext", "Para", "```\nPara\n```\n\nNext"),
        ("Intro\n\nPara\n\nNext", "Para", "Intro\n\n```\nPara\n```\n\nNext"),
        ("Intro\nPara", "Para", "Intro\n```\nPara\n```\n"),
    ]

    func testFencedBlockAddsNoBlankLines() {
        for (source, line, expected) in cases {
            let location = (source as NSString).range(of: line).location
            let change = MarkdownEditing.fencedBlock(in: source, selection: NSRange(location: location, length: 0))
            XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement), expected)
        }
        for newline in ["\r\n", "\r"] {
            let source = ["Intro", "Para", "", "Next"].joined(separator: newline)
            let change = MarkdownEditing.fencedBlock(in: source, selection: NSRange(location: 7, length: 0))
            XCTAssertEqual((source as NSString).replacingCharacters(in: change.range, with: change.replacement),
                           ["Intro", "```", "Para", "```", "", "Next"].joined(separator: newline))
        }
    }

    func testInsertCodeBlockInEveryPresentationUndoesExactly() {
        for (mode, showSyntax) in [(EditorMode.render, true), (.render, false), (.text, true), (.highlight, true)] {
            for (source, line, expected) in cases {
                let context = "\(mode) showSyntax=\(showSyntax) \(source.debugDescription)"
                let controller = MacEditorViewController()
                controller.loadViewIfNeeded()
                controller.showSyntaxForActiveBlock = showSyntax
                controller.text = source
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = controller
                controller.setMode(mode)
                window.makeFirstResponder(controller.listsEditor)
                defer { controller.finishEditingSession(); window.close() }
                let undo = controller.listsEditor.undoManager
                undo?.groupsByEvent = false
                let location = (source as NSString).range(of: line).location
                controller.goToSourceLocation(location)
                controller.insertCodeBlock()
                XCTAssertEqual(controller.text, expected, context)
                XCTAssertEqual(controller.sourceInsertionLocation, (expected as NSString).range(of: line).location, context)
                undo?.undo(); XCTAssertEqual(controller.text, source, context)
                undo?.redo(); XCTAssertEqual(controller.text, expected, context)
            }
        }
    }
}
#endif
