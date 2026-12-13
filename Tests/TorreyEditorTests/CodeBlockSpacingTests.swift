#if os(macOS)
import AppKit
import XCTest
import Torrey
@testable import TorreyEditor

@MainActor
final class CodeBlockSpacingTests: XCTestCase {
    func testPanelsClearSurroundingTextAndEachOther() throws {
        let source = "Before\n```swift\n" + String(repeating: "wrapped code ", count: 12)
            + "\nsecond line\n```\n~~~\nnext block\n~~~\nAfter"
        for mode in [EditorMode.highlight, .render] {
            for (family, fontSize) in [(FontFamily.sfMono, CGFloat(12)), (.sfMono, 16), (.sfMono, 28),
                                       (.sf, 12), (.sf, 16), (.sf, 28)] {
                for lineSpacing: CGFloat in [0, 4, 12] {
                    let controller = MacEditorViewController()
                    controller.loadViewIfNeeded()
                    controller.fontFamily = family
                    controller.fontSize = fontSize
                    controller.lineSpacing = lineSpacing
                    controller.showSyntaxForActiveBlock = false
                    controller.showStatusBar = false
                    controller.text = source
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 900),
                                          styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentViewController = controller
                    window.makeKeyAndOrderFront(nil)
                    defer { controller.finishEditingSession(); window.close() }
                    controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 900)
                    controller.view.layoutSubtreeIfNeeded()
                    controller.viewDidLayout()
                    controller.setMode(mode)
                    let view = controller.listsEditor
                    let text = view.string as NSString
                    let before = try XCTUnwrap(view.boundingRect(for: text.range(of: "Before")))
                    let after = try XCTUnwrap(view.boundingRect(for: text.range(of: "After")))
                    XCTAssertEqual(view.codeBlockRanges.count, 2)
                    let panels = try view.codeBlockRanges.map {
                        try XCTUnwrap(view.boundingRect(for: $0)).insetBy(dx: -8, dy: -8)
                    }
                    let first = try XCTUnwrap(panels.first)
                    let last = try XCTUnwrap(panels.last)
                    let context = "\(mode), \(family) \(fontSize), line spacing \(lineSpacing)"
                    XCTAssertGreaterThanOrEqual(first.minY - before.maxY, 4, context + " above")
                    XCTAssertGreaterThanOrEqual(last.minY - first.maxY, 4, context + " between panels")
                    XCTAssertGreaterThanOrEqual(after.minY - last.maxY, 4, context + " below")
                    XCTAssertEqual(controller.text, source)
                }
            }
        }
    }
}
#endif
