//
//  SelectionFormatBarTests.swift
//  TorreyEditorTests
//
//  The macOS format bar above a selection (`showsSelectionFormatBar`): where it
//  goes, when it shows, and that each button does exactly what the Format
//  popover's button does.
//

#if os(macOS)
import AppKit
@testable import TorreyEditor
import XCTest

@MainActor
final class SelectionFormatBarTests: XCTestCase {
    private typealias Action = MacSelectionFormatBar.Action

    /// Three paragraphs above the selection leave room for the bar there in every mode.
    private static let source = "Line one\n\nLine two\n\nLine three\n\nAlpha beta\nGamma delta\n"
    private static let pair = "Alpha beta\nGamma delta\n"

    // MARK: - Placement

    func testPlacementCentersTheBarJustAboveTheSelection() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let frame = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: NSSize(width: 200, height: 28), selection: NSRect(x: 100, y: 100, width: 80, height: 20), visible: visible))
        XCTAssertEqual(frame, NSRect(x: 40, y: 126, width: 200, height: 28))
        let offset = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: NSSize(width: 200, height: 28), selection: NSRect(x: 100.3, y: 100.4, width: 80, height: 20),
            visible: NSRect(x: 20, y: 40, width: 400, height: 300)))
        XCTAssertEqual(offset, NSRect(x: 40, y: 126, width: 200, height: 28), "The origin is rounded.")
    }

    func testPlacementGoesBelowWithoutRoomAboveAndPinsToTheTopWithoutEither() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 200, height: 28)
        let below = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: size, selection: NSRect(x: 100, y: 250, width: 80, height: 20), visible: visible))
        XCTAssertEqual(below, NSRect(x: 40, y: 216, width: 200, height: 28))
        for tall in [NSRect(x: 100, y: 0, width: 80, height: 300), NSRect(x: 100, y: -500, width: 80, height: 1000)] {
            let pinned = try XCTUnwrap(MacSelectionFormatBar.placement(barSize: size, selection: tall, visible: visible))
            XCTAssertEqual(pinned, NSRect(x: 40, y: 266, width: 200, height: 28))
        }
    }

    func testPlacementStaysInsideBothEdges() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 200, height: 28)
        let left = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: size, selection: NSRect(x: 0, y: 100, width: 10, height: 20), visible: visible))
        XCTAssertEqual(left.minX, 6)
        let partlyOutside = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: size, selection: NSRect(x: -50, y: 100, width: 60, height: 20), visible: visible))
        XCTAssertEqual(partlyOutside.minX, 6)
        let right = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: size, selection: NSRect(x: 390, y: 100, width: 10, height: 20), visible: visible))
        XCTAssertEqual(right.maxX, 394)
        let wide = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: NSSize(width: 500, height: 28), selection: NSRect(x: 390, y: 100, width: 10, height: 20), visible: visible))
        XCTAssertEqual(wide.midX, visible.midX, "A bar wider than the text area centers on it.")
    }

    func testPlacementIsNilOutsideTheVisibleAreaAndAllowsAZeroWidthSelection() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 100, height: 28)
        for outside in [NSRect(x: 100, y: 400, width: 80, height: 20), NSRect(x: 100, y: -40, width: 80, height: 20),
                        NSRect(x: 500, y: 100, width: 80, height: 20), NSRect(x: 100, y: 300, width: 80, height: 20),
                        NSRect.null] {
            XCTAssertNil(MacSelectionFormatBar.placement(barSize: size, selection: outside, visible: visible), "\(outside)")
        }
        XCTAssertNil(MacSelectionFormatBar.placement(barSize: size, selection: NSRect(x: 0, y: 0, width: 10, height: 10), visible: .null))
        let newline = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: size, selection: NSRect(x: 100, y: 100, width: 0, height: 20), visible: visible))
        XCTAssertEqual(newline, NSRect(x: 50, y: 126, width: 100, height: 28))
    }

    func testPlacementCentersOnTheAnchorAndGoesAboveBelowOrPinnedByTheSelection() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 200, height: 28)
        // Right of each selection's centre (200), and far below its top.
        let anchor = NSRect(x: 240, y: 20, width: 40, height: 20)
        let cases: [(String, NSRect, CGFloat)] = [
            ("above", NSRect(x: 20, y: 100, width: 360, height: 60), 166),
            ("below", NSRect(x: 20, y: 230, width: 360, height: 60), 196),
            ("pinned", NSRect(x: 20, y: 0, width: 360, height: 300), 266),
            ("pinned, taller than the text area", NSRect(x: 20, y: -500, width: 360, height: 1000), 266)
        ]
        for (label, selection, y) in cases {
            let frame = try XCTUnwrap(MacSelectionFormatBar.placement(
                barSize: size, selection: selection, anchor: anchor, visible: visible), label)
            XCTAssertEqual(frame, NSRect(x: 160, y: y, width: 200, height: 28), label)
        }
        let outside = NSRect(x: 20, y: 400, width: 360, height: 60)
        XCTAssertNil(MacSelectionFormatBar.placement(barSize: size, selection: outside, anchor: anchor, visible: visible),
                     "A selection outside the text area has no bar, wherever its anchor is.")
    }

    func testPlacementKeepsABarOnItsAnchorInsideBothEdges() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 200, height: 28)
        let selection = NSRect(x: 0, y: 100, width: 400, height: 40)
        for anchorX: CGFloat in [10, -80] {
            let left = try XCTUnwrap(MacSelectionFormatBar.placement(
                barSize: size, selection: selection, anchor: NSRect(x: anchorX, y: 120, width: 30, height: 20), visible: visible))
            XCTAssertEqual(left.minX, 6, "\(anchorX)")
        }
        for anchorX: CGFloat in [360, 450] {
            let right = try XCTUnwrap(MacSelectionFormatBar.placement(
                barSize: size, selection: selection, anchor: NSRect(x: anchorX, y: 120, width: 30, height: 20), visible: visible))
            XCTAssertEqual(right.maxX, 394, "\(anchorX)")
        }
        let wide = try XCTUnwrap(MacSelectionFormatBar.placement(
            barSize: NSSize(width: 500, height: 28), selection: selection,
            anchor: NSRect(x: 360, y: 120, width: 30, height: 20), visible: visible))
        XCTAssertEqual(wide.midX, visible.midX, "A bar wider than the text area centers on it.")
    }

    func testPlacementTreatsANullAnchorAsNone() throws {
        let visible = NSRect(x: 0, y: 0, width: 400, height: 300)
        let size = NSSize(width: 200, height: 28)
        let selections = [NSRect(x: 100, y: 100, width: 80, height: 20), NSRect(x: 100, y: 250, width: 80, height: 20),
                          NSRect(x: 100, y: -500, width: 80, height: 1000), NSRect(x: -50, y: 100, width: 60, height: 20),
                          NSRect(x: 100, y: 400, width: 80, height: 20)]
        for selection in selections {
            let unanchored = MacSelectionFormatBar.placement(barSize: size, selection: selection, visible: visible)
            XCTAssertEqual(MacSelectionFormatBar.placement(barSize: size, selection: selection, anchor: .null, visible: visible),
                           unanchored, "\(selection)")
            XCTAssertEqual(MacSelectionFormatBar.placement(barSize: size, selection: selection, anchor: nil, visible: visible),
                           unanchored, "\(selection)")
        }
        XCTAssertEqual(MacSelectionFormatBar.placement(barSize: size, selection: selections[0], anchor: .null, visible: visible),
                       NSRect(x: 40, y: 126, width: 200, height: 28))
    }

    func testListNumbersAndTaskBoxesAreListMarkersAndOtherWordsAreNot() {
        func isInListMarker(_ word: String, in text: String) -> Bool {
            MacSelectionFormatBar.isInListMarker((text as NSString).range(of: word), in: text as NSString)
        }
        // (text, its marker word, the word after the marker); "0" is a clipped part of "10", and
        // Render shows an ordered item as "1." and a tab.
        let markers: [(String, String, String)] = [
            ("1. Alpha", "1", "Alpha"), ("1.\tAlpha", "1", "Alpha"), ("10) Alpha", "10", "Alpha"), ("  3. Alpha", "3", "Alpha"),
            ("Alpha\n2. Beta", "2", "Beta"), ("10. Alpha", "0", "Alpha"),
            ("- [x] Alpha", "x", "Alpha"), ("* [X] Alpha", "X", "Alpha"), ("  + [x] Alpha", "x", "Alpha"),
            ("> 1. Alpha", "1", "Alpha"), (">1. Alpha", "1", "Alpha"), ("> > - [x] Alpha", "x", "Alpha")
        ]
        for (text, marker, word) in markers {
            XCTAssertTrue(isInListMarker(marker, in: text), "\(marker) in \(text.debugDescription)")
            XCTAssertFalse(isInListMarker(word, in: text), "\(word) in \(text.debugDescription)")
        }
        XCTAssertTrue(isInListMarker("x", in: "- [x]"), "An empty task")

        // An ordered task is not one to Backspace and the caret, so only its number is a marker;
        // and a marker more than 256 units into its line is never read.
        let deep = String(repeating: " ", count: 300)
        let words: [(String, String)] = [
            ("2024 was a good year", "2024"), ("1.5 million", "1.5"), ("x marks the spot", "x"), ("[x] alone", "x"),
            ("1. [x] Alpha", "x"), (deep + "1. Alpha", "1"), ("Alpha\n" + deep + "1. Beta", "1")
        ]
        for (text, word) in words {
            XCTAssertFalse(isInListMarker(word, in: text), "\(word) in \(text.debugDescription)")
        }
    }

    // MARK: - The Bar

    func testBarListsItsFourButtonsInOrderWithLabels() throws {
        let bar = MacSelectionFormatBar()
        XCTAssertEqual(Action.allCases.map(\.title), ["Subtitle", "Heading", "Checklist", "Code Block"])
        XCTAssertEqual(Action.allCases.map(\.identifier),
                       ["selectionFormatSubtitle", "selectionFormatHeading", "selectionFormatChecklist", "selectionFormatCodeBlock"])
        XCTAssertTrue(bar.isAccessibilityElement())
        XCTAssertEqual(bar.accessibilityRole(), .toolbar)
        XCTAssertEqual(bar.accessibilityLabel(), "Format Selection")
        XCTAssertEqual(bar.accessibilityIdentifier(), "selectionFormatBar")
        XCTAssertGreaterThanOrEqual(bar.frame.height, 28)
        bar.layoutSubtreeIfNeeded()
        var lastMaxX = -CGFloat.infinity
        for action in Action.allCases {
            let button = try XCTUnwrap(bar.buttons[action])
            XCTAssertEqual(button.title, action.title)
            XCTAssertEqual(button.accessibilityLabel(), action.title)
            XCTAssertEqual(button.accessibilityIdentifier(), action.identifier)
            XCTAssertFalse(button.toolTip?.isEmpty ?? true, "\(action)")
            XCTAssertFalse(button.acceptsFirstResponder, "A click must leave the text view focused.")
            let frame = button.convert(button.bounds, to: bar)
            XCTAssertTrue(bar.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(action): \(frame) in \(bar.bounds)")
            XCTAssertGreaterThanOrEqual(frame.minX, lastMaxX, "\(action) follows the one before it.")
            lastMaxX = frame.maxX
        }
    }

    func testButtonsReportTheirActionAndScrollingPassesThrough() throws {
        let bar = MacSelectionFormatBar()
        var clicked: [Action] = []
        bar.onAction = { clicked.append($0) }
        for action in Action.allCases { try XCTUnwrap(bar.buttons[action]).performClick(nil) }
        XCTAssertEqual(clicked, Action.allCases)

        let spy = ScrollSpy()
        bar.scrollTarget = spy
        let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                            wheel1: -5, wheel2: 0, wheel3: 0))
        bar.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgEvent)))
        XCTAssertEqual(spy.scrolls, 1)
    }

    // MARK: - When It Shows

    func testBarShowsJustAboveARangeSelectionInTextHighlightAndRender() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(Self.source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select("beta\nGamma", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            XCTAssertTrue(controller.view.subviews.last === bar, "\(mode): the bar is topmost.")
            XCTAssertTrue(bar.scrollTarget === controller.scrollView)
            let area = textArea(of: controller)
            XCTAssertTrue(area.contains(bar.frame), "\(mode): \(bar.frame) in \(area)")
            let selection = try selectionRect(in: controller)
            XCTAssertGreaterThanOrEqual(bar.frame.minY, selection.maxY, "\(mode): \(bar.frame) above \(selection)")
            XCTAssertLessThanOrEqual(bar.frame.minY, selection.maxY + 30, "\(mode): just above it")

            // A selection across lines is highlighted to the column's edge; one word is not.
            select("delta", in: controller)
            settle(controller)
            XCTAssertFalse(bar.isHidden, "\(mode)")
            let word = try selectionRect(in: controller)
            XCTAssertTrue(bar.frame.maxX > word.minX && bar.frame.minX < word.maxX, "\(mode): \(bar.frame) over \(word)")
            XCTAssertGreaterThanOrEqual(bar.frame.minY, word.maxY, "\(mode)")
        }
    }

    func testBarCentersOverAWordInTheMiddleOfALine() throws {
        let source = "One\n\nTwo\n\nThree\n\nThe quick brown fox jumps over the lazy dog and keeps on running\n"
        for mode in [EditorMode.text, .render] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select("lazy", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            let word = try selectionRect(in: controller)
            XCTAssertEqual(bar.frame.midX, word.midX, accuracy: 2, "\(mode): \(bar.frame) over \(word)")
            XCTAssertGreaterThanOrEqual(bar.frame.minY, word.maxY, "\(mode)")
            XCTAssertLessThanOrEqual(bar.frame.minY, word.maxY + 30, "\(mode)")
        }
    }

    func testBarHidesWhenTheSelectionCollapses() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        controller.listsEditor.setSelectedRange(NSRange(location: 3, length: 0))
        settle(controller)
        XCTAssertTrue(bar.isHidden)
        select("Line two", in: controller)
        settle(controller)
        XCTAssertFalse(bar.isHidden, "The same bar comes back for the next selection.")
    }

    func testBarHidesWithoutEditingFocusOrInLists() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)

        controller.isEditable = false
        settle(controller)
        XCTAssertTrue(bar.isHidden, "Read-only")
        controller.isEditable = true
        settle(controller)
        XCTAssertFalse(bar.isHidden, "Editable again")

        window.makeFirstResponder(nil)
        settle(controller)
        XCTAssertTrue(bar.isHidden, "Not first responder")
        window.makeFirstResponder(controller.listsEditor)
        settle(controller)
        XCTAssertFalse(bar.isHidden, "First responder again")

        controller.setMode(.lists)
        settle(controller)
        XCTAssertTrue(bar.isHidden, "Lists")
    }

    func testBarIsNeverMadeWhileOff() throws {
        let (controller, window) = makeEditor(Self.source, showsBar: false)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        XCTAssertNil(controller.selectionFormatBar)
        XCTAssertFalse(controller.view.subviews.contains { $0 is MacSelectionFormatBar })

        controller.showsSelectionFormatBar = true
        settle(controller)
        let bar = try shownBar(of: controller)
        controller.showsSelectionFormatBar = false
        XCTAssertTrue(bar.isHidden, "Turning it off hides it at once.")
        controller.listsEditor.setSelectedRange(NSRange(location: 0, length: 4))
        settle(controller)
        XCTAssertTrue(bar.isHidden)
    }

    func testBarHidesWhenItsSelectionScrollsOutAndReturnsWithIt() throws {
        let source = (1...300).map { "Line \($0) has a few words to fill the page" }.joined(separator: "\n") + "\n"
        let (controller, window) = makeEditor(source)
        defer { controller.finishEditingSession(); window.close() }
        select("Line 5 has", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)

        controller.scrollToFraction(1)
        settle(controller)
        XCTAssertTrue(bar.isHidden, "Scrolled out")

        controller.scrollToFraction(0)
        settle(controller)
        XCTAssertFalse(bar.isHidden, "Scrolled back")
        let selection = try selectionRect(in: controller)
        XCTAssertGreaterThanOrEqual(bar.frame.minY, selection.maxY)
        XCTAssertLessThanOrEqual(bar.frame.minY, selection.maxY + 30)
    }

    func testSelectAllOfALongDocumentPinsTheBarInsideTheTopOfTheText() throws {
        let source = (1...300).map { "Line \($0) has a few words to fill the page" }.joined(separator: "\n") + "\n"
        let (controller, window) = makeEditor(source)
        defer { controller.finishEditingSession(); window.close() }
        controller.listsEditor.selectAll(nil)
        settle(controller)
        let bar = try shownBar(of: controller)
        let area = textArea(of: controller)
        XCTAssertEqual(bar.frame.maxY, area.maxY - 6, accuracy: 1, "\(bar.frame) in \(area)")
    }

    func testBarKeepsClearOfTheFindBar() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        controller.setShowFind(true)
        window.makeFirstResponder(controller.listsEditor)
        select("one", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        let findBar = try XCTUnwrap(controller.findBarView)
        let findFrame = findBar.convert(findBar.bounds, to: controller.view)
        XCTAssertFalse(bar.frame.intersects(findFrame), "\(bar.frame) clear of \(findFrame)")
        XCTAssertTrue(textArea(of: controller).contains(bar.frame))
    }

    func testAPressHidesTheBarAndItsReleaseBringsItBack() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        controller.listsEditor.onMousePressChange?(true)
        XCTAssertTrue(bar.isHidden, "At once, before a drag moves the selection")
        controller.listsEditor.onMousePressChange?(false)
        settle(controller)
        XCTAssertFalse(bar.isHidden)
    }

    func testBarStaysTopmostOverViewsAddedAfterIt() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        let later = NSView(frame: controller.view.bounds)
        controller.view.addSubview(later)
        defer { later.removeFromSuperview() }
        select("Gamma", in: controller)
        settle(controller)
        XCTAssertFalse(bar.isHidden)
        XCTAssertTrue(controller.view.subviews.last === bar)
    }

    func testBarShowsOnlyInTheKeyWindow() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        try XCTSkipIf(window.isKeyWindow, "This host made the test window key.")
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        controller.selectionFormatBarRequiresKeyWindow = true
        controller.updateSelectionFormatBar()
        XCTAssertTrue(bar.isHidden, "Not the key window")
        controller.selectionFormatBarRequiresKeyWindow = false
        controller.updateSelectionFormatBar()
        XCTAssertFalse(bar.isHidden)
    }

    func testOnlyTheEditorWindowsKeyChangesQueueAnUpdate() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        _ = try shownBar(of: controller)
        for _ in 0..<50 where controller.selectionFormatBarUpdatePending {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(controller.selectionFormatBarUpdatePending)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                             backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        // Post the change each window really had, so other observers see no contradiction.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        XCTAssertFalse(controller.selectionFormatBarUpdatePending, "Another window's change is not this one's.")
        let name = window.isKeyWindow ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification
        NotificationCenter.default.post(name: name, object: window)
        XCTAssertTrue(controller.selectionFormatBarUpdatePending)
        settle(controller)
    }

    func testTheEndOfALiveScrollBringsBackTheBar() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        for _ in 0..<50 where controller.selectionFormatBarUpdatePending {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        // As dragging an overlay scroller leaves it: the press over the text hid it.
        bar.isHidden = true
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: controller.scrollView)
        XCTAssertTrue(controller.selectionFormatBarUpdatePending)
        settle(controller)
        XCTAssertFalse(bar.isHidden, "Releasing the scroller brings the bar back.")
    }

    // MARK: - Over the First Word

    /// Two long lines under three short ones: a selection across them is highlighted to the
    /// column's edge, so its own centre is the column's.
    private static let prose = "One\n\nTwo\n\nThree\n\nThe quick brown fox jumps over the extraordinarily lazy dog\n"
        + "and keeps on running into the hills where the grass grows long\n"

    func testBarCentersOnTheFirstWordOfASelectionAcrossLines() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(Self.prose, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select("jumps over the extraordinarily lazy dog\nand keeps", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            let word = try rect(of: "jumps", in: controller)
            assertBar(bar, isCenteredOn: word, of: try selectionRect(in: controller), in: controller, "\(mode)")
        }
    }

    func testBarCentersOnTheFirstOfSeveralWordsOnALine() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(Self.prose, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select("grass grows long", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            let word = try rect(of: "grass", in: controller)
            assertBar(bar, isCenteredOn: word, of: try selectionRect(in: controller), in: controller, "\(mode)")
        }
    }

    func testBarCentersOnTheSelectedPartOfAWordTheSelectionStartsInside() throws {
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(Self.prose, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select("ordinarily lazy dog", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            let part = try rect(of: "ordinarily", in: controller)
            let whole = try rect(of: "extraordinarily", in: controller)
            XCTAssertGreaterThan(abs(part.midX - whole.midX), 10, "\(mode): the whole word centres elsewhere")
            assertBar(bar, isCenteredOn: part, of: try selectionRect(in: controller), in: controller, "\(mode)")
        }
    }

    func testBarCentersOnTheFirstWordAfterMarkdownMarkersInText() throws {
        let source = "One\n\nTwo\n\nThree\n\nThe quick brown fox jumps over the **lazy** dog and keeps on running\n"
        let (controller, window) = makeEditor(source)
        defer { controller.finishEditingSession(); window.close() }
        select("**lazy** dog and keeps", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        let word = try rect(of: "lazy", in: controller)
        let marker = try rect(of: "**", in: controller)
        XCTAssertGreaterThan(abs(word.midX - marker.midX), 20, "The marker centres elsewhere")
        assertBar(bar, isCenteredOn: word, of: try selectionRect(in: controller), in: controller, "text")
    }

    func testBarCentersOnASelectionWithoutWords() throws {
        let source = "One\n\nTwo\n\nThree\n\nThe quick brown fox --- jumps over the lazy dog\n"
        for mode in [EditorMode.text, .highlight, .render] {
            let (controller, window) = makeEditor(source, mode: mode)
            defer { controller.finishEditingSession(); window.close() }
            select(" --- ", in: controller)
            settle(controller)
            let bar = try shownBar(of: controller, "\(mode)")
            let selection = try selectionRect(in: controller)
            XCTAssertEqual(bar.frame.midX, selection.midX, accuracy: 2, "\(mode): \(bar.frame) over \(selection)")
            XCTAssertGreaterThanOrEqual(bar.frame.minY, selection.maxY, "\(mode)")
            XCTAssertLessThanOrEqual(bar.frame.minY, selection.maxY + 30, "\(mode)")
        }
    }

    func testBarPassesOverListNumbersAndTaskBoxesToTheFirstWord() throws {
        // (source, a selection from the start of its first item, and that item's marker word)
        let cases: [(String, String, String)] = [
            ("One\n\nTwo\n\nThree\n\n1. Alpha beta\n2. Gamma delta\n", "1. Alpha beta\n2. Gamma", "1"),
            ("One\n\nTwo\n\nThree\n\n- [x] Alpha beta\n- [x] Gamma delta\n", "- [x] Alpha beta\n- [x] Gamma", "x")
        ]
        for mode in [EditorMode.text, .highlight, .render] {
            for (source, selected, marker) in cases {
                let label = "\(mode) \(marker)"
                let (controller, window) = makeEditor(source, mode: mode)
                defer { controller.finishEditingSession(); window.close() }
                select(selected, in: controller)
                settle(controller)
                _ = try shownBar(of: controller, label)
                // At the column's edge the margin holds the bar, so check the word it centres on.
                let anchor = try XCTUnwrap(controller.selectionFormatBarSelectionRects()?.firstWord, label)
                let word = try rect(of: "Alpha", in: controller)
                XCTAssertEqual(anchor.midX, word.midX, accuracy: 2, "\(label): \(anchor) on \(word)")
                // Render draws a task's box as an attachment, which is no word: nothing to pass over.
                if mode == .render, marker == "x" { continue }
                // Before, the marker was the anchor: the first word of the selection, laid out apart from Alpha.
                let markerRange = try XCTUnwrap(displayRange(of: marker, in: controller), label)
                XCTAssertTrue(NSLocationInRange(markerRange.location, controller.listsEditor.selectedRange()), label)
                let markerRect = try rect(of: marker, in: controller)
                XCTAssertGreaterThan(abs(markerRect.midX - word.midX), 5, "\(label): \(markerRect) is the marker's")
            }
        }
    }

    func testBarKeepsANumberThatStartsAPlainLineAsItsWord() throws {
        let (controller, window) = makeEditor("One\n\nTwo\n\nThree\n\n2024 was a good year\nfor the garden\n")
        defer { controller.finishEditingSession(); window.close() }
        select("2024 was a good year\nfor", in: controller)
        settle(controller)
        _ = try shownBar(of: controller)
        let anchor = try XCTUnwrap(controller.selectionFormatBarSelectionRects()?.firstWord)
        let year = try rect(of: "2024", in: controller)
        XCTAssertEqual(anchor.midX, year.midX, accuracy: 2, "\(anchor) on \(year)")
    }

    // MARK: - What It Does

    func testEachButtonDoesExactlyWhatTheFormatPopoverDoes() throws {
        let cases: [(Action, (EditorActions) -> Void, String)] = [
            (.subtitle, { $0.toggleHeading(2) }, "## Alpha beta\n## Gamma delta\n"),
            (.heading, { $0.toggleHeading(3) }, "### Alpha beta\n### Gamma delta\n"),
            (.checklist, { $0.toggleCheckbox() }, "- [ ] Alpha beta\n- [ ] Gamma delta\n"),
            (.codeBlock, { $0.insertCodeBlock() }, "```\nAlpha beta\nGamma delta\n```\n")
        ]
        for mode in [EditorMode.text, .render] {
            for (action, format, textModeResult) in cases {
                let label = "\(mode) \(action)"
                let (barEditor, barWindow) = makeEditor(Self.pair, mode: mode)
                let (menuEditor, menuWindow) = makeEditor(Self.pair, mode: mode)
                defer {
                    barEditor.finishEditingSession(); barWindow.close()
                    menuEditor.finishEditingSession(); menuWindow.close()
                }
                select("beta\nGamma", in: barEditor)
                select("beta\nGamma", in: menuEditor)
                settle(barEditor)
                let bar = try shownBar(of: barEditor, label)
                try XCTUnwrap(bar.buttons[action]).performClick(nil)
                format(EditorActions(controller: menuEditor))

                XCTAssertNotEqual(barEditor.text, Self.pair, label)
                XCTAssertEqual(barEditor.text, menuEditor.text, label)
                XCTAssertEqual(barEditor.listsEditor.string, menuEditor.listsEditor.string, label)
                XCTAssertEqual(barEditor.listsEditor.selectedRange(), menuEditor.listsEditor.selectedRange(), label)
                if mode == .text { XCTAssertEqual(barEditor.text, textModeResult, label) }
                XCTAssertTrue(barWindow.firstResponder === barEditor.listsEditor, "\(label): the text view keeps focus.")
            }
        }
    }

    func testBarStaysUpAfterItsActionSoASecondClickTogglesItBack() throws {
        let (controller, window) = makeEditor(Self.source)
        defer { controller.finishEditingSession(); window.close() }
        select("beta\nGamma", in: controller)
        settle(controller)
        let bar = try shownBar(of: controller)
        let subtitle = try XCTUnwrap(bar.buttons[.subtitle])
        subtitle.performClick(nil)
        XCTAssertEqual(controller.text, Self.source.replacingOccurrences(of: Self.pair, with: "## Alpha beta\n## Gamma delta\n"))
        settle(controller)
        XCTAssertFalse(bar.isHidden)
        XCTAssertGreaterThanOrEqual(bar.frame.minY, try selectionRect(in: controller).maxY)
        subtitle.performClick(nil)
        XCTAssertEqual(controller.text, Self.source)
        XCTAssertTrue(window.firstResponder === controller.listsEditor)
    }

    // MARK: - Helpers

    private func makeEditor(_ source: String, mode: EditorMode = .text,
                            showsBar: Bool = true) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.showSyntaxForActiveBlock = false
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        // Setting the content view controller sizes the window to the view; size it back, or
        // the editor takes the view's overhang for a toolbar and insets its text below it.
        window.setContentSize(NSSize(width: 700, height: 600))
        window.makeKeyAndOrderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        controller.setMode(mode)
        controller.view.layoutSubtreeIfNeeded()
        window.makeFirstResponder(controller.activeEditorResponder)
        // Windows hosted by `swift test` need not become key.
        controller.selectionFormatBarRequiresKeyWindow = false
        controller.showsSelectionFormatBar = showsBar
        return (controller, window)
    }

    /// Selects the first `needle` in the source, in the text view's own coordinates.
    private func select(_ needle: String, in controller: MacEditorViewController,
                        file: StaticString = #filePath, line: UInt = #line) {
        guard let range = displayRange(of: needle, in: controller, file: file, line: line) else { return }
        controller.listsEditor.setSelectedRange(range)
    }

    /// The first `needle` in the source, as a range of the text view's own string.
    private func displayRange(of needle: String, in controller: MacEditorViewController,
                              file: StaticString = #filePath, line: UInt = #line) -> NSRange? {
        let range = (controller.text as NSString).range(of: needle)
        guard range.location != NSNotFound else {
            XCTFail("\(needle) is not in the source", file: file, line: line)
            return nil
        }
        let rendered = controller.mode.usesRenderedText
        let start = rendered ? controller.renderedPosition(fromSource: range.location) : range.location
        let end = rendered ? controller.renderedPosition(fromSource: NSMaxRange(range)) : NSMaxRange(range)
        return NSRange(location: start, length: end - start)
    }

    /// Lays out the viewport first, then runs the queued bar update.
    private func settle(_ controller: MacEditorViewController) {
        controller.view.layoutSubtreeIfNeeded()
        controller.listsEditor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        controller.listsEditor.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func shownBar(of controller: MacEditorViewController, _ message: String = "",
                          file: StaticString = #filePath, line: UInt = #line) throws -> MacSelectionFormatBar {
        let bar = try XCTUnwrap(controller.selectionFormatBar, "No bar. \(message)", file: file, line: line)
        XCTAssertFalse(bar.isHidden, "The bar is hidden. \(message)", file: file, line: line)
        XCTAssertTrue(bar.superview === controller.view, message, file: file, line: line)
        return bar
    }

    /// Where text shows, in the controller's view: the clip view less its insets, worked
    /// out in the clip view's own flipped coordinates.
    private func textArea(of controller: MacEditorViewController) -> NSRect {
        let scrollView = controller.scrollView!
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        var area = clip.bounds
        area.origin.y += insets.top
        area.size.height -= insets.top + insets.bottom
        return clip.convert(area, to: controller.view)
    }

    /// The selection's laid-out glyphs, in the controller's view.
    private func selectionRect(in controller: MacEditorViewController) throws -> NSRect {
        let textView = controller.listsEditor
        let rect = try XCTUnwrap(textView.boundingRect(for: textView.selectedRange()))
        return textView.convert(rect, to: controller.view)
    }

    /// The laid-out glyphs of the first `needle` in the source, in the controller's view.
    private func rect(of needle: String, in controller: MacEditorViewController,
                      file: StaticString = #filePath, line: UInt = #line) throws -> NSRect {
        let range = try XCTUnwrap(displayRange(of: needle, in: controller, file: file, line: line), file: file, line: line)
        let textView = controller.listsEditor
        let rect = try XCTUnwrap(textView.boundingRect(for: range), "\(needle) is not laid out", file: file, line: line)
        return textView.convert(rect, to: controller.view)
    }

    /// Checks that the bar is centred on `word`, the first word of `selection`, and sits just
    /// above the selection's top line. The word must lie far enough inside the text area that
    /// the margin cannot move the bar, and far enough from the selection's own centre that a
    /// bar centred there fails.
    private func assertBar(_ bar: MacSelectionFormatBar, isCenteredOn word: NSRect, of selection: NSRect,
                           in controller: MacEditorViewController, _ message: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        let area = textArea(of: controller), half = bar.frame.width / 2
        XCTAssertGreaterThan(word.midX - half, area.minX + 8, "\(message): the margin would move the bar", file: file, line: line)
        XCTAssertLessThan(word.midX + half, area.maxX - 8, "\(message): the margin would move the bar", file: file, line: line)
        XCTAssertGreaterThan(abs(word.midX - selection.midX), 20, "\(message): \(word) is near the centre of \(selection)", file: file, line: line)
        XCTAssertEqual(bar.frame.midX, word.midX, accuracy: 2, "\(message): \(bar.frame) over \(word)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(bar.frame.minY, selection.maxY, "\(message): above \(selection)", file: file, line: line)
        XCTAssertLessThanOrEqual(bar.frame.minY, selection.maxY + 30, "\(message): just above it", file: file, line: line)
    }
}

private final class ScrollSpy: NSView {
    var scrolls = 0
    override func scrollWheel(with event: NSEvent) { scrolls += 1 }
}
#endif
