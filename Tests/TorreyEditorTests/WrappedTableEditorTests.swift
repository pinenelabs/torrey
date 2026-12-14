//
//  WrappedTableEditorTests.swift
//  TorreyEditorTests
//
//  The macOS editor's Render-mode wrapped tables: drawn as a placeholder
//  until the caret is in them, then shown as text (raw Markdown with the
//  active block's syntax shown, the fallback pipe text without), and
//  shown as text while Find is open.
//

import AppKit
import XCTest
@testable import TorreyEditor
@testable import Torrey

@MainActor
final class WrappedTableEditorTests: XCTestCase {
    static let week = """
    | Day | Morning | Midday | Afternoon | Evening | Night | Notes |
    |-----|---------|--------|-----------|---------|-------|-------|
    | Monday | Run | Emails | Writing | Dinner with friends | Read | Busy start |
    | Tuesday | Swim | Meetings | Code review | Cook | Film | — |
    | Wednesday | Rest | Lunch out | Planning | Walk | Early night | Halfway |
    """
    static let document = "Intro\n\n" + week + "\n\nAfter"

    private func editor(_ source: String = document, showSyntax: Bool, width: CGFloat = 520) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        usePrivateFindPasteboard(for: controller)
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = showSyntax
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.render)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(.text)
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.goToSourceLocation(2)  // in "Intro"
        return (controller, window)
    }

    private var tableStart: Int { (Self.document as NSString).range(of: Self.week).location }
    private var tableEnd: Int { NSMaxRange((Self.document as NSString).range(of: Self.week)) }

    private func isCollapsed(_ controller: MacEditorViewController) -> Bool {
        controller.listsEditor.string.contains("\u{FFFC}") && controller.listsEditor.tableLayouts.contains(where: \.isWrapped)
    }

    func testStartsWrapped() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            XCTAssertTrue(isCollapsed(controller), controller.listsEditor.string)
            XCTAssertEqual(controller.listsEditor.string, "Intro\n\n\u{FFFC}\n\nAfter")
        }
    }

    func testCaretIntoAndOutOfTheTableExpandsAndCollapses() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            for location in [tableStart, tableEnd, tableStart + 30] {
                controller.goToSourceLocation(location)
                XCTAssertFalse(isCollapsed(controller), "showSyntax \(showSyntax), caret \(location)")
                let shown = controller.listsEditor.string
                XCTAssertTrue(showSyntax ? shown.contains(Self.week) : shown.contains("Monday | Run | Emails"), shown)
                // (The fallback display hides a row's leading "| ", so its start maps past it.)
                XCTAssertEqual(Double(controller.sourceInsertionLocation), Double(location), accuracy: showSyntax ? 0 : 2,
                               "the caret keeps its source position")
                controller.goToSourceLocation((Self.document as NSString).length)
                XCTAssertTrue(isCollapsed(controller), "leaving collapses it (showSyntax \(showSyntax))")
            }
        }
    }

    func testArrowingIntoThePlaceholderExpands() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.listsEditor.moveDown(nil)  // blank line
            controller.listsEditor.moveDown(nil)  // the table
            XCTAssertFalse(isCollapsed(controller), "showSyntax \(showSyntax): \(controller.listsEditor.string)")
            let location = controller.sourceInsertionLocation
            XCTAssertTrue(location >= tableStart && location <= tableEnd, "caret \(location) in the table")
        }
    }

    func testClickingACellPutsTheCaretInThatCell() throws {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let layout = try XCTUnwrap(view.tableLayouts.first { $0.isWrapped })
            let rect = try XCTUnwrap(view.wrappedTableRect(for: layout))
            let cell = try XCTUnwrap(layout.wrapped?.cells.first { $0.text.string == "Lunch out" })
            // Scroll the cell into view when the table is wider than the view.
            let offset = view.setHorizontalOffset(max(0, cell.frame.minX - 10), forTableAt: 0)
            XCTAssertEqual(offset > 0, layout.wrapped?.isScrollable == true && cell.frame.minX > 10)
            let point = NSPoint(x: rect.minX + cell.frame.midX - offset, y: rect.minY + cell.frame.midY)
            let hit = try XCTUnwrap(view.wrappedTable(at: point))
            XCTAssertEqual(hit.cell?.text.string, "Lunch out")
            view.onWrappedTableClick?(hit.layout, hit.cell)
            XCTAssertFalse(isCollapsed(controller))
            let expected = NSMaxRange((Self.document as NSString).range(of: "Lunch out"))
            XCTAssertEqual(controller.sourceInsertionLocation, expected, "showSyntax \(showSyntax)")
            // Typing there edits that cell.
            view.insertText("!", replacementRange: view.selectedRange())
            XCTAssertTrue(controller.text.contains("| Lunch out! |"), controller.text)
        }
    }

    func testBackspaceNeverDeletesTheWholeTableInOneKeystroke() {
        for showSyntax in [false, true] {
            let source = Self.week + "\n\nText"
            let (controller, window) = editor(source, showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.goToSourceLocation((source as NSString).range(of: "Text").location)
            controller.listsEditor.deleteBackward(nil)  // the blank line
            controller.listsEditor.deleteBackward(nil)  // the line break after the table
            controller.listsEditor.deleteBackward(nil)
            XCTAssertTrue(controller.text.contains("| Day | Morning"), "showSyntax \(showSyntax): \(controller.text)")
            XCTAssertGreaterThan(controller.text.utf16.count, Self.week.utf16.count - 3)
        }
    }

    func testRangeSelectionOverThePlaceholderCopiesAndDeletesTheTableSource() throws {
        let (controller, window) = editor(showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        XCTAssertTrue(isCollapsed(controller))
        let all = NSRange(location: 0, length: view.string.utf16.count)
        view.setSelectedRange(all)
        XCTAssertTrue(isCollapsed(controller), "a range selection keeps the layout")
        XCTAssertEqual(view.sourceForSelection?(all), Self.document)
        view.setSelectedRange(NSRange(location: 7, length: 1))
        view.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Intro\n\n\n\nAfter", "deleting the selected placeholder deletes the table source")
        try XCTUnwrap(view.undoManager).undo()
        XCTAssertEqual(controller.text, Self.document)
    }

    func testFindShowsWrappedTablesAsSearchableText() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.setShowFind(true)
            XCTAssertFalse(isCollapsed(controller), "showSyntax \(showSyntax)")
            let shown = controller.listsEditor.string as NSString
            let match = shown.range(of: "Lunch out")
            XCTAssertNotEqual(match.location, NSNotFound)
            // A match selected by Find maps to the cell's source text.
            controller.listsEditor.setSelectedRange(match)
            XCTAssertEqual((Self.document as NSString).substring(with: controller.sourceSelectedRange), "Lunch out")
            controller.setShowFind(false)
            XCTAssertFalse(isCollapsed(controller), "the selection is still in the table, so it stays expanded")
            XCTAssertEqual((Self.document as NSString).substring(with: controller.sourceSelectedRange), "Lunch out")
            controller.goToSourceLocation(1)
            XCTAssertTrue(isCollapsed(controller), "with the selection outside it, it collapses")
        }
    }

    func testScrollableTableOffsetsClampRouteScrollsAndSurviveRenders() throws {
        let (controller, window) = editor(showSyntax: false, width: 420)
        defer { controller.finishEditingSession(); window.close() }
        let view = controller.listsEditor
        let wrapped = try XCTUnwrap(view.tableLayouts.first?.wrapped)
        XCTAssertTrue(wrapped.isScrollable)
        XCTAssertEqual(view.setHorizontalOffset(-50, forTableAt: 0), 0)
        XCTAssertEqual(view.setHorizontalOffset(1_000_000, forTableAt: 0), wrapped.maximumHorizontalOffset, accuracy: 0.001)

        // Hit-testing accounts for the offset: the visible left edge shows the last column.
        let rect = try XCTUnwrap(view.wrappedTableRect(for: try XCTUnwrap(view.tableLayouts.first)))
        XCTAssertEqual(rect.width, wrapped.visibleWidth, accuracy: 0.001)
        let lastColumn = wrapped.columnWidths.count - 1
        let hit = try XCTUnwrap(view.wrappedTable(at: NSPoint(x: rect.maxX - 4, y: rect.maxY - 4)))
        XCTAssertEqual(hit.cell?.column, lastColumn)
        XCTAssertEqual(hit.cell?.text.string, "Halfway")

        // A horizontal scroll over the table scrolls it; a vertical one does not.
        view.setHorizontalOffset(0, forTableAt: 0)
        let pointInWindow = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func scroll(dx: Int32, dy: Int32) throws {
            let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
            // A window-less event's locationInWindow is its (bottom-left) screen location:
            // place it where the view's window-coordinate conversion finds the table.
            cgEvent.location = CGPoint(x: pointInWindow.x, y: (NSScreen.screens.first?.frame.height ?? 0) - pointInWindow.y)
            let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
            XCTAssertEqual(event.locationInWindow.x, pointInWindow.x, accuracy: 1)
            XCTAssertEqual(event.locationInWindow.y, pointInWindow.y, accuracy: 1)
            view.scrollWheel(with: event)
        }
        try scroll(dx: -40, dy: 0)
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 40, accuracy: 0.5, "content moves left")
        try scroll(dx: 0, dy: -40)
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 40, accuracy: 0.5, "vertical scrolling leaves the table alone")

        // The offset survives a re-render while the table is still scrollable.
        controller.goToSourceLocation((Self.document as NSString).length)
        controller.refreshImages()
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 40, accuracy: 0.5)
        // And resets once the table fits.
        window.setContentSize(NSSize(width: 1600, height: 700))
        controller.view.frame = NSRect(x: 0, y: 0, width: 1600, height: 700)
        controller.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 0)
    }

    /// Regression: Find → select a match in a wrapped table → close Find →
    /// type used to collapse the table under the selection and write the
    /// text in front of the hidden header.
    func testFindCloseThenTypingReplacesTheMatchInsideTheTable() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            controller.setShowFind(true)
            let view = controller.listsEditor
            view.setSelectedRange((view.string as NSString).range(of: "Lunch out"))
            controller.setShowFind(false)
            XCTAssertEqual((Self.document as NSString).substring(with: controller.sourceSelectedRange), "Lunch out", "showSyntax \(showSyntax)")
            view.insertText("X", replacementRange: view.selectedRange())
            XCTAssertEqual(controller.text, Self.document.replacingOccurrences(of: "Lunch out", with: "X"), "showSyntax \(showSyntax)")
        }
    }

    /// Any re-render keeps the table the selection touches expanded and the selection's source range.
    func testReRendersNeverCollapseATableUnderTheSelection() {
        for showSyntax in [false, true] {
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            controller.goToSourceLocation(tableStart + 30)
            let shown = view.string as NSString
            // A range from inside the table to the paragraph after it.
            let from = shown.range(of: "Swim").location
            view.setSelectedRange(NSRange(location: from, length: shown.length - from))
            let selected = controller.sourceSelectedRange
            controller.refreshImages()
            XCTAssertFalse(isCollapsed(controller), "showSyntax \(showSyntax)")
            XCTAssertEqual(controller.sourceSelectedRange, selected)
            // Settings changes re-render too.
            controller.fontSize += 1
            XCTAssertFalse(isCollapsed(controller), "showSyntax \(showSyntax) after a settings render")
        }
    }

    /// Regression: forward Delete after "Intro" joined the line to the hidden header.
    func testEditsBesideACollapsedTableMoveTheCaretInsteadOfWritingIntoIt() {
        for showSyntax in [false, true] {
            // Delete at the end of the line before, with and without a blank line.
            // The keystroke that would remove the line break next to the table is the guarded one.
            for (source, keystrokes) in [("Intro\n\n" + Self.week, 2), ("Intro\n" + Self.week, 1)] {
                let (controller, window) = editor(source, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                controller.goToSourceLocation(5)
                for _ in 0..<keystrokes { controller.listsEditor.deleteForward(nil) }
                XCTAssertFalse(controller.text.contains("Intro|"), "showSyntax \(showSyntax): \(controller.text.prefix(20))")
                XCTAssertTrue(controller.text.hasSuffix(Self.week))
                XCTAssertFalse(isCollapsed(controller), "the table is shown as text")
                let table = (controller.text as NSString).range(of: Self.week)
                // (Without the active block's syntax, the fallback hides the row's leading "| ".)
                XCTAssertEqual(Double(controller.sourceInsertionLocation), Double(table.location), accuracy: showSyntax ? 0 : 2,
                               "the caret moved to the table's start")
            }
            // Backspace at the start of the line after, with and without a blank line.
            for (source, keystrokes) in [(Self.week + "\n\nText", 2), (Self.week + "\nText", 1)] {
                let (controller, window) = editor(source, showSyntax: showSyntax)
                defer { controller.finishEditingSession(); window.close() }
                controller.goToSourceLocation((source as NSString).range(of: "Text").location)
                for _ in 0..<keystrokes { controller.listsEditor.deleteBackward(nil) }
                XCTAssertTrue(controller.text.hasPrefix(Self.week), "showSyntax \(showSyntax)")
                XCTAssertTrue(controller.text.hasSuffix("\nText"), controller.text)
                XCTAssertEqual(Double(controller.sourceInsertionLocation), Double(Self.week.utf16.count), accuracy: showSyntax ? 0 : 2,
                               "the caret moved to the table's end")
                XCTAssertFalse(isCollapsed(controller))
            }
            // Typing at the collapsed placeholder's edge writes nothing into the table.
            let (controller, window) = editor(showSyntax: showSyntax)
            defer { controller.finishEditingSession(); window.close() }
            let view = controller.listsEditor
            let placeholder = (view.string as NSString).range(of: "\u{FFFC}").location
            view.insertText("Z", replacementRange: NSRange(location: placeholder, length: 0))
            XCTAssertEqual(controller.text, Self.document)
            XCTAssertFalse(isCollapsed(controller))
            // Replacing a range selection that covers the whole table is still allowed.
            controller.goToSourceLocation(1)
            view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))
            view.insertText("Z", replacementRange: view.selectedRange())
            XCTAssertEqual(controller.text, "Z")
        }
    }

    /// Scroll offsets follow their table when tables are inserted or removed above it.
    func testScrollOffsetsFollowTheirTableAcrossInsertionsAbove() throws {
        let view = MacEditorTextView(usingTextLayoutManager: true)
        let renderer = MarkdownRenderer()
        renderer.availableTableWidth = 300
        let other = "| Alpha heading | Beta heading | Gamma heading | Delta heading |\n|---|---|---|---|\n| one | two | three | four |"
        view.tableLayouts = renderer.render(Self.week).tableLayouts
        XCTAssertEqual(view.tableLayouts.first?.wrapped?.isScrollable, true)
        let offset = view.setHorizontalOffset(60, forTableAt: 0)
        XCTAssertEqual(offset, 60)
        view.tableLayouts = renderer.render(other + "\n\n" + Self.week).tableLayouts
        XCTAssertEqual(view.tableLayouts.map(\.isWrapped), [true, true])
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 0, "the inserted table starts unscrolled")
        XCTAssertEqual(view.horizontalOffset(forTableAt: 1), 60, "the offset stays with its table")
        view.tableLayouts = renderer.render(Self.week).tableLayouts
        XCTAssertEqual(view.horizontalOffset(forTableAt: 0), 60, "and survives removing the table above")
        // The keys iOS uses.
        let keys = WrappedTableLayout.scrollKeys(for: renderer.render(Self.week + "\n\nText\n\n" + Self.week).tableLayouts)
        XCTAssertEqual(keys.count, 2)
        XCTAssertNotEqual(keys[0], keys[1], "equal headers are told apart by occurrence")
    }

    /// Width changes are coalesced: one render now, then one at the final width.
    func testWidthChangeRendersAreCoalesced() throws {
        let (controller, window) = editor(showSyntax: false, width: 520)
        defer { controller.finishEditingSession(); window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let before = controller.renderCount
        for width in [500.0, 480, 460, 440, 420] {
            controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
            controller.view.layoutSubtreeIfNeeded()
        }
        XCTAssertLessThanOrEqual(controller.renderCount - before, 1, "one render now at most")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertLessThanOrEqual(controller.renderCount - before, 2, "plus one trailing render")
        let wrapped = try XCTUnwrap(controller.listsEditor.tableLayouts.first?.wrapped)
        XCTAssertFalse(controller.listsEditor.tableLayouts[0].changesLayout(atAvailableWidth: wrapped.availableWidth))
        XCTAssertLessThan(wrapped.availableWidth, 420, "laid out at the final width")
    }

    func testWidthChangeRelaysOutTheWrappedTable() throws {
        let (controller, window) = editor(showSyntax: false)
        defer { controller.finishEditingSession(); window.close() }
        let before = try XCTUnwrap(controller.listsEditor.tableLayouts.first?.wrapped)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        window.setContentSize(NSSize(width: 420, height: 700))
        controller.view.frame = NSRect(x: 0, y: 0, width: 420, height: 700)
        controller.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let after = try XCTUnwrap(controller.listsEditor.tableLayouts.first?.wrapped)
        XCTAssertLessThan(after.availableWidth, before.availableWidth)
        XCTAssertEqual(after.visibleWidth, min(after.size.width, after.availableWidth))
        window.setContentSize(NSSize(width: 1600, height: 700))
        controller.view.frame = NSRect(x: 0, y: 0, width: 1600, height: 700)
        controller.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(controller.listsEditor.tableLayouts.first?.isGrid, true, "wide enough: a live grid")
    }
}
