#if os(macOS)
import AppKit
import XCTest
import TorreySyntax
@testable import TorreyEditor

@MainActor final class ImageCapabilityTests: XCTestCase {
    func testDisabledImagesAreLiteralWithoutHostReadsAndTogglePreservesSource() throws {
        for newline in ["\n", "\r\n", "\r"] {
            let c = MacEditorViewController(); c.loadViewIfNeeded()
            defer { c.finishEditingSession() }
            c.showSyntaxForActiveBlock = false
            let source = ["Before", "![photo](photo.png)", "![[photo.png]]", "After"].joined(separator: newline + newline)
            var reads = 0, authorizations = 0
            c.imageProvider = { _ in reads += 1; return NSImage(size: NSSize(width: 40, height: 30)) }
            c.imageDestinationAllowed = { _ in authorizations += 1; return true }
            c.text = source
            XCTAssertFalse(c.imagesEnabled)
            for mode in [EditorMode.text, .highlight, .render, .lists] {
                c.setMode(mode)
                XCTAssertEqual(c.text, source)
                XCTAssertTrue(c.listsEditor.string.contains("![photo](photo.png)"))
                XCTAssertTrue(c.listsEditor.string.contains("![[photo.png]]"))
                XCTAssertFalse(c.listsEditor.string.contains("\u{FFFC}"))
            }
            XCTAssertEqual(reads, 0); XCTAssertEqual(authorizations, 0)
            c.setMode(.render); c.imagesEnabled = true
            XCTAssertGreaterThan(reads, 0)
            XCTAssertTrue(c.listsEditor.string.contains("\u{FFFC}"))
            let previousReads = reads
            c.imagesEnabled = false
            XCTAssertFalse(c.listsEditor.string.contains("\u{FFFC}"))
            XCTAssertEqual(c.text, source)
            XCTAssertEqual(reads, previousReads)
            XCTAssertFalse(c.listsEditor.imagesEnabled)
            XCTAssertFalse(c.updateFileDrop(at: .zero, commit: true))
        }
    }
    func testPhotoInsertionPreservesNewlinesAndContainerBoundaries() throws {
        for newline in ["\n", "\r\n", "\r"] {
            for prefix in ["Before", "- List item", "> Quote"] {
                let c = MacEditorViewController(); c.loadViewIfNeeded()
                defer { c.finishEditingSession() }
                c.imagesEnabled = true; c.setMode(.text)
                let before = prefix + newline
                c.text = before
                c.listsEditor.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
                XCTAssertTrue(c.insertPhotos(["photo.png"]))
                XCTAssertTrue(c.text.hasPrefix(before))
                let references = MarkdownImageParser.references(in: c.text)
                XCTAssertEqual(references.count, 1)
                XCTAssertTrue(try XCTUnwrap(references.first).isTopLevelImageLine)
                c.imagesEnabled = false
                let saved = c.text
                XCTAssertFalse(c.insertPhotos(["other.png"]))
                XCTAssertEqual(c.text, saved)
            }
        }
        let c = MacEditorViewController(); c.loadViewIfNeeded()
        defer { c.finishEditingSession() }
        c.imagesEnabled = true; c.setMode(.text); c.text = "```\ncode\n```"
        c.listsEditor.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertFalse(c.insertPhotos(["photo.png"]))
        XCTAssertEqual(c.text, "```\ncode\n```")
    }

}
#endif
