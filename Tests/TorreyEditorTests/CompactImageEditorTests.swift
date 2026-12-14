#if os(macOS)
import AppKit
import XCTest
import Torrey
import TorreySyntax
@testable import TorreyEditor

/// `ImagePresentation.compact`: each photo `.inline` would draw shows as a one-line
/// attachment (a thumbnail or glyph, and a label) and edits exactly as an inline photo does.
/// The thumbnail itself is tested in `CompactThumbnailTests`.
@MainActor final class CompactImageEditorTests: XCTestCase {
    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    private var loads = 0

    private func editor(_ source: String, authorized: Bool = true, embeds: Bool = false,
                        presentation: ImagePresentation = .compact,
                        frontmatter: FrontmatterPresentation? = nil) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = frontmatter != nil
        if let frontmatter { controller.frontmatterPresentation = frontmatter }
        controller.recognizesObsidianEmbeds = embeds
        controller.imagePresentation = presentation
        if authorized {
            controller.imageDestinationAllowed = { $0 == "photo.jpg" || $0 == "other.jpg" || $0.hasSuffix(".png") }
        }
        controller.imageProvider = { [weak self] _ in
            self?.loads += 1
            return NSImage(size: NSSize(width: 600, height: 300))
        }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        return (controller, window)
    }

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(MarkdownEditing.sameText(a, b), "\(a.debugDescription) != \(b.debugDescription) \(message)",
                      file: file, line: line)
    }

    /// Gives the headless editor its real width, as a window on screen would.
    private func layOut(_ c: MacEditorViewController) {
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
    }

    private func photos(_ view: NSTextView) -> [NSRange] {
        var result: [NSRange] = []
        let text = view.string as NSString
        var start = 0
        while start < text.length {
            let found = text.range(of: "\u{fffc}", range: NSRange(location: start, length: text.length - start))
            guard found.location != NSNotFound else { break }
            result.append(found)
            start = NSMaxRange(found)
        }
        return result
    }

    private func attachment(_ view: NSTextView, _ range: NSRange) -> NSTextAttachment? {
        view.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment
    }

    private func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("torrey-compact-\(UUID().uuidString)"))
    }

    private func pastePlainText(_ text: String, into view: MacEditorTextView) {
        let board = privatePasteboard()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString(text, forType: .string))
        if !view.pasteMarkdown(from: board) {
            XCTAssertTrue(view.readSelection(from: board, type: .string))
        }
    }

    private func markdownPayload(_ pasteboard: NSPasteboard) -> String {
        pasteboard.data(forType: NSPasteboard.PasteboardType("net.daringfireball.markdown"))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    private func markdown(_ text: String) -> NSPasteboard {
        let pasteboard = privatePasteboard()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(text.utf8), forType: NSPasteboard.PasteboardType("net.daringfireball.markdown"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard
    }

    // MARK: - Drawing

    func testCompactPhotoIsOneLineTallAndLabelled() throws {
        let source = "Above words\n\n![A quiet morning](photo.jpg)\n\nBelow words"
        let (c, w) = editor(source); defer { w.close() }
        layOut(c)
        XCTAssertEqual(c.imagePresentation, .compact)
        let v = c.listsEditor
        let photo = try XCTUnwrap(photos(v).first)
        XCTAssertEqual(photos(v).count, 1)
        let chip = try XCTUnwrap(attachment(v, photo))
        let font = try XCTUnwrap(v.textStorage?.attribute(.font, at: photo.location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(chip.bounds.height, font.ascender - font.descender, accuracy: 0.5, "one line of the font tall")
        XCTAssertEqual(chip.bounds.minY, font.descender, accuracy: 0.5, "on the baseline")
        XCTAssertLessThanOrEqual(chip.bounds.width, MacEditorViewController.compactImageMaxWidth)
        XCTAssertEqual(chip.image?.accessibilityDescription, "Photo, A quiet morning")
        XCTAssertEqual(v.textStorage?.attribute(.toolTip, at: photo.location, effectiveRange: nil) as? String, "photo.jpg")
        // This provider's image has nothing to draw: the slot shows the glyph.
        XCTAssertFalse(try XCTUnwrap(chip as? MacEditorViewController.CompactImageAttachment).showsThumbnail)
        // The photo line is no taller than a line of text; an inline photo is.
        let line = try XCTUnwrap(v.boundingRect(for: photo))
        let text = try XCTUnwrap(v.boundingRect(for: (v.string as NSString).range(of: "Below")))
        XCTAssertLessThan(line.height, text.height * 1.5)
        let compactLoads = loads
        XCTAssertGreaterThan(compactLoads, 0, "the slot asks the host for the image")
        c.imagePresentation = .inline
        let inline = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first)))
        XCTAssertGreaterThan(inline.bounds.height, 100)
        XCTAssertGreaterThan(loads, compactLoads)
        same(c.text, source)
    }

    func testCompactGroundIsTransparentSoTheSelectionShowsThrough() throws {
        let (c, w) = editor("Above\n\n![Sunrise](photo.jpg)\n\nBelow"); defer { w.close() }
        layOut(c)
        let v = c.listsEditor
        let image = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first))?.image)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        var clear = 0, drawn = 0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            let alpha = rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
            if alpha == 0 { clear += 1 } else if alpha > 0.3 { drawn += 1 }
        } }
        XCTAssertGreaterThan(drawn, 10, "the glyph and label draw")
        XCTAssertGreaterThan(clear, rep.pixelsWide * rep.pixelsHigh / 3, "no opaque ground")
    }

    /// The most opaque pixel of `image` drawn under `appearance`, in sRGB.
    private func strongestPixel(_ image: NSImage, under appearance: NSAppearance.Name) throws -> NSColor {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        var best = NSColor.clear
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            if let color = rep.colorAt(x: x, y: y), color.alphaComponent > best.alphaComponent { best = color }
        } }
        return try XCTUnwrap(best.usingColorSpace(.sRGB))
    }

    func testCompactColorResolvesWhenDrawnUnderEachAppearance() throws {
        let (c, w) = editor("Above\n\n![Sunrise](photo.jpg)\n\nBelow"); defer { w.close() }
        c.markdownTheme = .default
        layOut(c)
        let v = c.listsEditor
        // One attachment, built once, drawn under both appearances.
        let image = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first))?.image)
        var drawn: [NSColor] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            var expected = NSColor.clear
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                expected = MacEditorViewController.compactImageColor(.labelColor).usingColorSpace(.sRGB)!
            }
            let pixel = try strongestPixel(image, under: name)
            for (p, q) in [(pixel.redComponent, expected.redComponent), (pixel.greenComponent, expected.greenComponent),
                           (pixel.blueComponent, expected.blueComponent), (pixel.alphaComponent, expected.alphaComponent)] {
                XCTAssertEqual(p, q, accuracy: 0.08, "\(name.rawValue): drew \(pixel), expected \(expected)")
            }
            drawn.append(pixel)
        }
        XCTAssertGreaterThan(abs(drawn[0].redComponent - drawn[1].redComponent), 0.5, "light and dark draw differently")
    }

    func testLongLabelsTruncateWithinTheMaximumAndTheContainer() throws {
        let long = String(repeating: "A very long caption word ", count: 30)
        let (c, w) = editor("Above\n\n![\(long)](photo.jpg)\n\nBelow"); defer { w.close() }
        layOut(c)
        let v = c.listsEditor
        let wide = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first)))
        XCTAssertEqual(wide.bounds.width, MacEditorViewController.compactImageMaxWidth, accuracy: 0.5)
        c.view.frame = NSRect(x: 0, y: 0, width: 220, height: 500)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout(); c.refreshImages()
        let narrow = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first)))
        XCTAssertLessThanOrEqual(narrow.bounds.width, c.compactFragmentWidth)
    }

    func testANarrowLineClampsThePhotoAndShowsTheSlotAloneWhenNoLabelFits() throws {
        let (c, w) = editor("Above\n\n![Sunrise over the hills](photo.jpg)\n\nBelow"); defer { w.close() }
        let v = c.listsEditor
        func chip() throws -> MacEditorViewController.CompactImageAttachment {
            try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first)) as? MacEditorViewController.CompactImageAttachment)
        }
        var sawLabel = false, sawSlotAlone = false, sawSlotScaled = false
        for width in [CGFloat(700), 200, 130, 100, 80, 60, 50] {
            c.view.frame = NSRect(x: 0, y: 0, width: width, height: 500)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
            let fragment = c.compactFragmentWidth
            let shown = try chip()
            let slot = shown.bounds.height
            XCTAssertLessThanOrEqual(shown.bounds.width, max(1, fragment), "width \(width): fragment \(fragment)")
            // Room for the slot and a few characters shows the label; less shows the slot alone.
            if fragment >= 100 { XCTAssertTrue(shown.showsLabel, "width \(width): fragment \(fragment)"); sawLabel = true }
            if fragment <= 30 { XCTAssertFalse(shown.showsLabel, "width \(width): fragment \(fragment)"); sawSlotAlone = true }
            if !shown.showsLabel {
                // The slot alone is exactly the slot, or the whole line when even it does not fit.
                XCTAssertEqual(shown.bounds.width, min(slot, max(1, fragment - 1)), accuracy: 0.5, "width \(width)")
                XCTAssertEqual(shown.slotRect.width, shown.bounds.width, accuracy: 0.01, "width \(width)")
                XCTAssertEqual(shown.slotRect.height, shown.slotRect.width, accuracy: 0.01, "a square")
                XCTAssertEqual(shown.slotRect.midY, slot / 2, accuracy: 0.01, "centred on the line")
                if shown.bounds.width < slot - 0.5 { sawSlotScaled = true }
            } else {
                XCTAssertEqual(shown.slotRect, NSRect(x: 0, y: 0, width: slot, height: slot))
            }
            XCTAssertEqual(shown.bounds.height, slot, "the height never changes")
            XCTAssertEqual(shown.image?.accessibilityDescription, "Photo, Sunrise over the hills")
        }
        XCTAssertTrue(sawLabel && sawSlotAlone && sawSlotScaled, "every case was reached")
        // A very large font: the slot and its gap leave no room for a label within the cap.
        c.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
        c.fontSize = 200
        c.refreshImages()
        let huge = try chip()
        XCTAssertFalse(huge.showsLabel)
        XCTAssertLessThanOrEqual(huge.bounds.width, MacEditorViewController.compactImageMaxWidth)
        XCTAssertEqual(c.text, "Above\n\n![Sunrise over the hills](photo.jpg)\n\nBelow")
    }

    func testAPhotoInANestedQuoteFitsItsIndentedLine() throws {
        let long = String(repeating: "A long caption ", count: 30)
        let (c, w) = editor("> > ![\(long)](photo.jpg)\n\nBelow"); defer { w.close() }
        layOut(c)
        let v = c.listsEditor
        let photo = try XCTUnwrap(photos(v).first)
        let chip = try XCTUnwrap(attachment(v, photo))
        let storage = try XCTUnwrap(v.textStorage)
        let indents = MacEditorViewController.lineIndents(in: storage, at: photo.location, column: c.compactFragmentWidth)
        XCTAssertGreaterThan(indents, 0, "a quote indents its lines")
        c.view.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
        let narrow = try XCTUnwrap(attachment(v, try XCTUnwrap(photos(v).first)))
        let narrowIndents = MacEditorViewController.lineIndents(in: storage, at: photo.location, column: c.compactFragmentWidth)
        XCTAssertLessThanOrEqual(narrow.bounds.width + narrowIndents, c.compactFragmentWidth)
        XCTAssertLessThanOrEqual(chip.bounds.width, MacEditorViewController.compactImageMaxWidth)
    }

    func testResizingRedrawsOnlyWhenAPhotoWidthWouldChange() throws {
        let (c, w) = editor("Above\n\n![Sun](photo.jpg)\n\nBelow"); defer { w.close() }
        layOut(c)
        let renders = c.renderCount
        for width in [CGFloat(690), 650, 600, 680] {
            c.view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
            c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
        }
        XCTAssertEqual(c.renderCount, renders, "a short label fits every width here: no re-render")
        // A label the line clamps redraws as the width changes.
        c.compactImageLabel = { _ in String(repeating: "Long label ", count: 40) }
        c.refreshImages()
        let clamped = c.renderCount
        c.view.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        c.view.layoutSubtreeIfNeeded(); c.viewDidLayout()
        XCTAssertGreaterThan(c.renderCount, clamped)
        XCTAssertEqual(c.text, "Above\n\n![Sun](photo.jpg)\n\nBelow")
    }

    func testReplacingASelectionAtAPhotoEdgeKeepsThePhotoOnItsLine() throws {
        for presentation in [ImagePresentation.compact, .inline] {
            for newline in ["\n", "\r\n"] {
                for afterPhoto in [true, false] {
                    for operation in ["type", "paste", "markdown", "compose"] {
                        let source = "Above" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
                        let (c, w) = editor(source, presentation: presentation); defer { w.close() }
                        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                        let photo = try XCTUnwrap(photos(v).first)
                        let shown = v.string as NSString
                        let selection = afterPhoto
                            ? NSRange(location: NSMaxRange(photo), length: NSMaxRange(shown.range(of: "Below")) - NSMaxRange(photo))
                            : NSRange(location: 0, length: photo.location)
                        v.setSelectedRange(selection)
                        let typed = operation == "compose" ? "日本" : "New"
                        v.undoManager?.beginUndoGrouping()
                        switch operation {
                        case "type": v.insertText(typed, replacementRange: v.selectedRange())
                        case "paste":
                            pastePlainText(typed, into: v)
                        case "markdown": XCTAssertTrue(v.pasteMarkdown(from: markdown(typed)))
                        default:
                            v.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: selection)
                            v.insertText(typed, replacementRange: v.markedRange())
                        }
                        v.undoManager?.endUndoGrouping()
                        let expected = afterPhoto
                            ? "Above" + newline + newline + "![alt](photo.jpg)" + newline + typed
                            : typed + newline + "![alt](photo.jpg)" + newline + newline + "Below"
                        let label = "\(presentation) \(newline.debugDescription) after \(afterPhoto) \(operation)"
                        same(c.text, expected, label)
                        let references = MarkdownImageParser.references(in: c.text, recognizesFrontmatter: false, recognizesObsidianEmbeds: false)
                        XCTAssertEqual(references.map(\.isTopLevelImageLine), [true], label)
                        v.undoManager?.undo(); same(c.text, source, label)
                    }
                }
            }
        }
        // Spaces around the photo on its line, an in-sentence photo, and deletions.
        // (source, select from (photo edge or word start), to (word start or end), operation, expected)
        enum Edge { case afterPhoto, beforePhoto, start(String), end(String) }
        let cases: [(String, Edge, Edge, String, String)] = [
            ("![alt](photo.jpg) \n\nCaption\n\nNext", .afterPhoto, .start("Next"), "delete", "![alt](photo.jpg)\nNext"),
            ("![alt](photo.jpg) \n\nCaption\n\nNext", .afterPhoto, .start("Next"), "forward", "![alt](photo.jpg)\nNext"),
            ("![alt](photo.jpg) \n\nCaption\n\nNext", .afterPhoto, .start("Next"), "New", "![alt](photo.jpg)\nNewNext"),
            ("Above\n\n  ![alt](photo.jpg)", .start("Above"), .beforePhoto, "New", "New\n![alt](photo.jpg)"),
            ("Above\n\n  ![alt](photo.jpg)", .start("Above"), .beforePhoto, "delete", "![alt](photo.jpg)"),
            // Spaces alone that would indent the photo into a code block go on their own line.
            ("Above\n\n![alt](photo.jpg)", .start("Above"), .beforePhoto, "    ", "    \n![alt](photo.jpg)"),
            ("Above\n\n![alt](photo.jpg)", .start("Above"), .beforePhoto, "  ", "  ![alt](photo.jpg)"),
            ("Above more\n\n![alt](photo.jpg)", .end("Above"), .beforePhoto, "delete", "Above\n![alt](photo.jpg)"),
            ("See ![alt](photo.jpg)\n\nBelow", .afterPhoto, .end("Below"), "New", "See ![alt](photo.jpg)New"),
            ("See ![alt](photo.jpg)\n\nBelow", .afterPhoto, .end("Below"), "delete", "See ![alt](photo.jpg)")
        ]
        for presentation in [ImagePresentation.compact, .inline] {
            for newline in ["\n", "\r\n"] {
                for (lfSource, from, to, operation, lfExpected) in cases {
                    let source = lfSource.replacingOccurrences(of: "\n", with: newline)
                    let expected = lfExpected.replacingOccurrences(of: "\n", with: newline)
                    let (c, w) = editor(source, presentation: presentation); defer { w.close() }
                    let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                    let photo = try XCTUnwrap(photos(v).first)
                    let shown = v.string as NSString
                    func position(_ edge: Edge) -> Int {
                        switch edge {
                        case .afterPhoto: return NSMaxRange(photo)
                        case .beforePhoto: return photo.location
                        case .start(let word): return shown.range(of: word).location
                        case .end(let word): return NSMaxRange(shown.range(of: word))
                        }
                    }
                    let low = position(from), high = position(to)
                    v.setSelectedRange(NSRange(location: low, length: high - low))
                    v.undoManager?.beginUndoGrouping()
                    switch operation {
                    case "delete": v.deleteBackward(nil)
                    case "forward": v.deleteForward(nil)
                    default: v.insertText(operation, replacementRange: v.selectedRange())
                    }
                    v.undoManager?.endUndoGrouping()
                    let label = "\(presentation) \(newline.debugDescription) \(lfSource.debugDescription) \(operation)"
                    same(c.text, expected, label)
                    v.undoManager?.undo(); same(c.text, source, label)
                }
            }
        }
    }


    func testASettingsChangeKeepsAPhotoEdgeWhileTheOtherEndIsInARawBlock() throws {
        let suite = "compact-settings-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: store)
        let source = "First **bold** paragraph\n\nBefore ![alt](photo.jpg) after"
        let (c, w) = editor(source); defer { w.close() }
        c.showSyntaxForActiveBlock = true
        let v = c.listsEditor
        w.makeFirstResponder(v)
        // The caret in the first paragraph shows it as Markdown; then select from there to the
        // photo's right edge.
        v.setSelectedRange(NSRange(location: 2, length: 0))
        let photo = try XCTUnwrap(photos(v).first)
        v.setSelectedRange(NSRange(location: 2, length: NSMaxRange(photo) - 2))
        XCTAssertTrue(v.string.hasPrefix("First **bold**"), "the first paragraph is shown as Markdown")
        let start = v.selectedRange().location
        settings.fontSize = 21
        c.applyEditorSettings(settings)
        let after = try XCTUnwrap(photos(v).first)
        XCTAssertEqual(v.selectedRange(), NSRange(location: start, length: NSMaxRange(after) - start))
        same(c.text, source)
    }

    func testASelectionAtPhotoEdgesKeepsThemAcrossPresentations() throws {
        for source in ["Before ![alt](photo.jpg) after", "![a](photo.jpg)![b](photo.jpg)"] {
            let (c, w) = editor(source, presentation: .inline); defer { w.close() }
            let v = c.listsEditor
            v.setSelectedRange(try XCTUnwrap(photos(v).first))
            for presentation in [ImagePresentation.compact, .inline, .compact] {
                c.imagePresentation = presentation
                XCTAssertEqual(v.selectedRange(), photos(v).first, "\(source) \(presentation)")
            }
            c.refreshLinks()
            XCTAssertEqual(v.selectedRange(), photos(v).first, "\(source) after refreshLinks")
            same(c.text, source)
        }
    }

    func testASelectionInProseSurvivesPresentationAndModeChanges() {
        let source = "Alpha\n\n![[photo.jpg]]\n\nBeta"
        let (c, w) = editor(source, embeds: true); defer { c.finishEditingSession(); w.close() }
        let v = c.listsEditor
        let beta = (source as NSString).range(of: "Beta")
        v.setSelectedRange((v.string as NSString).range(of: "Beta"))
        for presentation in [ImagePresentation.source, .compact, .inline, .source, .compact] {
            c.imagePresentation = presentation
            XCTAssertEqual(c.sourceRange(fromRendered: v.selectedRange()), beta, "\(presentation)")
        }
        c.setMode(.text)
        XCTAssertEqual(v.selectedRange(), beta)
        same(c.text, source)
    }

    func testTheReorderOverlayTreatsACompactPhotoRowAsText() throws {
        guard #available(macOS 27, *) else { throw XCTSkip("Paragraph reordering needs macOS 27") }
        let source = "Alpha\n\n![alt](photo.jpg)\n\nBeta"
        for presentation in [ImagePresentation.compact, .inline] {
            let (c, w) = editor(source, presentation: presentation); defer { c.finishEditingSession(); w.close() }
            layOut(c)
            c.allowsParagraphReordering = true
            c.allowsPhotoReordering = false
            let view = c.listsEditor
            view.performWithoutScrolling {}
            c.refreshParagraphReorderLayer()
            let host = try XCTUnwrap(view.subviews.compactMap { $0 as? ParagraphReorderHostingView }.first)
            XCTAssertEqual(host.presentation.rows.count, 3, "\(presentation)")
            let photoRows = host.presentation.rows.filter { $0.photoRect != nil }
            XCTAssertEqual(photoRows.count, presentation == .compact ? 0 : 1, "\(presentation): photo hit areas")
            guard presentation == .compact else { continue }
            // The overlay does not take a press on the photo: no floating photo drag starts.
            let photo = try XCTUnwrap(photos(view).first)
            let rect = try XCTUnwrap(view.boundingRect(for: photo))
            let point = host.convert(NSPoint(x: rect.minX + 4, y: rect.midY), from: view)
            host.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
                                                    timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1)!)
            XCTAssertNil(view.photoDragPreviewFrame)
            // Its row still moves by its handle, as a text row does.
            let rows = host.presentation.rows
            XCTAssertTrue(try XCTUnwrap(host.presentation.move)(rows[1].sourceIndex, rows[0].sourceIndex))
            same(c.text, "![alt](photo.jpg)\n\nAlpha\n\nBeta")
        }
    }

    // MARK: - Labels

    func testDefaultLabelIsTheAltTextElseTheFileName() {
        func reference(_ destination: String, alt: String, syntax: MarkdownImageReference.Syntax = .standard) -> MarkdownImageReference {
            MarkdownImageReference(sourceRange: NSRange(location: 0, length: 1), destination: destination, altText: alt,
                                   isStandalone: true, isTopLevelImageLine: true, syntax: syntax)
        }
        XCTAssertEqual(ImagePresentation.defaultCompactLabel(for: reference("photo.jpg", alt: "  Sunrise \n")), "Sunrise")
        XCTAssertEqual(ImagePresentation.defaultCompactLabel(for: reference("images/dome%20top.jpg", alt: " ")), "dome top")
        XCTAssertEqual(ImagePresentation.defaultCompactLabel(for: reference("a.png", alt: "", syntax: .obsidianEmbed(widthHint: 300))), "a")
        XCTAssertEqual(ImagePresentation.defaultCompactLabel(for: reference("100%25.png", alt: "", syntax: .obsidianEmbed(widthHint: nil))), "100%25")
        XCTAssertEqual(ImagePresentation.defaultCompactLabel(for: reference("folder/name", alt: "")), "name")
    }

    func testHostLabelCallbackWinsAndNilFallsBackToTheDefault() throws {
        let (c, w) = editor("Above\n\n![Sunrise](photo.jpg)\n\n![](other.jpg)\n\nBelow"); defer { w.close() }
        let v = c.listsEditor
        func names() -> [String?] { photos(v).map { attachment(v, $0)?.image?.accessibilityDescription } }
        XCTAssertEqual(names(), ["Photo, Sunrise", "Photo, other"])
        var asked: [String] = []
        c.compactImageLabel = { reference in
            asked.append(reference.destination)
            return reference.destination == "photo.jpg" ? "From the host" : nil
        }
        c.refreshImages()
        XCTAssertEqual(names(), ["Photo, From the host", "Photo, other"])
        XCTAssertEqual(asked, ["photo.jpg", "other.jpg"])
        c.compactImageLabel = { _ in "Photo" }
        c.refreshImages()
        XCTAssertEqual(names(), ["Photo", "Photo"])
        same(c.text, "Above\n\n![Sunrise](photo.jpg)\n\n![](other.jpg)\n\nBelow")
    }

    // MARK: - Which images

    func testWithoutAuthorizationCompactIsInline() {
        let sources = ["Above\n\n![alt](photo.jpg)\n\nBelow", "Before ![alt](photo.jpg) after", "- ![alt](photo.jpg)"]
        for source in sources {
            let (inline, w1) = editor(source, authorized: false, presentation: .inline); defer { w1.close() }
            let (compact, w2) = editor(source, authorized: false); defer { w2.close() }
            same(compact.listsEditor.string, inline.listsEditor.string, source)
            XCTAssertTrue(photos(compact.listsEditor).isEmpty)
            same(compact.text, source)
        }
    }

    func testCompactDrawsExactlyTheImagesInlineDrawsAsPhotos() {
        let source = "Before ![alt](photo.jpg) after\n\n![alt](photo.jpg)\n\n![remote](https://example.org/x.jpg)\n\n`![code](photo.jpg)`\n\n![[a.png|300]]\n\n![[Some Note]]"
        let (inline, w1) = editor(source, embeds: true, presentation: .inline); defer { w1.close() }
        let (compact, w2) = editor(source, embeds: true); defer { w2.close() }
        same(compact.listsEditor.string, inline.listsEditor.string)
        XCTAssertEqual(photos(compact.listsEditor).count, 3)
        for range in photos(compact.listsEditor) {
            XCTAssertEqual(compact.listsEditor.sourceForSelection?(range), inline.listsEditor.sourceForSelection?(range))
        }
    }

    // MARK: - Presentation switching

    func testSwitchingPresentationsChangesNoSourceBytes() {
        for source in ["Above\r\n\r\n![alt](photo.jpg)\r\n*Caption*\r\n\r\nBelow 👩🏽‍💻", "![[a.png|300]]\n![[b.png]]\n\nText"] {
            let (c, w) = editor(source, embeds: true, presentation: .inline); defer { w.close() }
            var changes = 0; c.onTextChange = { _ in changes += 1 }
            for presentation in [ImagePresentation.compact, .source, .compact, .inline, .source, .compact, .inline] {
                c.imagePresentation = presentation
                XCTAssertEqual(c.imagePresentation, presentation)
                same(c.text, source, "\(presentation)")
                XCTAssertEqual(photos(c.listsEditor).isEmpty, presentation == .source, "\(presentation)")
            }
            XCTAssertEqual(changes, 0)
            c.imagePresentation = .compact
            for mode in [EditorMode.text, .highlight, .render] {
                c.setMode(mode)
                same(c.text, source)
                if mode != .render { same(c.listsEditor.string, source) }
            }
            XCTAssertEqual(changes, 0)
        }
    }

    func testImagesOffLeavesCompact() {
        let (c, w) = editor("![alt](photo.jpg)"); defer { w.close() }
        c.imagesEnabled = false
        XCTAssertEqual(c.imagePresentation, .source)
        c.imagesEnabled = true
        XCTAssertEqual(c.imagePresentation, .inline)
    }

    // MARK: - Caret and selection

    func testCompactCaretStopsAndSelectionNeverEditSource() {
        let fixtures = ["Earlier\n\nAbove ![alt](photo.jpg) Below", "Above\n\n![alt](photo.jpg)\n\nBelow", "Above ![alt](photo.jpg) Below",
                        "- Above ![alt](photo.jpg) Below", "😀 Above\r\n\r\n![alt](photo.jpg)\r\n\r\nBelow", "![alt](photo.jpg)\n\nBelow",
                        "Above\n\n![alt](photo.jpg)", "# Title\n\n![alt](photo.jpg)\n\nBelow", "![alt](photo.jpg)"]
        for source in fixtures {
            let (c, w) = editor(source); defer { w.close() }
            let v = c.listsEditor, visible = c.listsEditor.string as NSString
            let photo = visible.range(of: "\u{fffc}")
            XCTAssertNotEqual(photo.location, NSNotFound, source)
            let b = photo.location, a = NSMaxRange(photo)
            var p = b, n = a
            while p > 0 && [10, 13].contains(visible.character(at: p - 1)) { p -= 1 }
            while n < visible.length && [10, 13].contains(visible.character(at: n)) { n += 1 }
            var changes = 0; c.onTextChange = { _ in changes += 1 }
            for (start, end, action) in [(b, a, v.moveRight), (a, b, v.moveLeft), (b, a, v.moveDown), (a, b, v.moveUp),
                                         (p, b, v.moveRight), (n, a, v.moveLeft)] where start != end {
                v.setSelectedRange(NSRange(location: start, length: 0)); action(nil)
                XCTAssertEqual(v.selectedRange(), NSRange(location: end, length: 0), source)
                same(c.text, source)
            }
            for (start, action) in [(b, v.moveRightAndModifySelection), (a, v.moveLeftAndModifySelection),
                                    (b, v.moveDownAndModifySelection), (a, v.moveUpAndModifySelection)] {
                v.setSelectedRange(NSRange(location: start, length: 0)); action(nil)
                XCTAssertEqual(v.selectedRange(), photo, source)
                same(c.text, source)
            }
            XCTAssertEqual(changes, 0)
        }
    }

    func testTwoConsecutivePhotosAreTwoSeparateStops() {
        for newline in ["\n", "\r\n"] {
            let source = ["Above", "", "![one](photo.jpg)", "![two](other.jpg)", "", "Below"].joined(separator: newline)
            let (c, w) = editor(source); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let found = photos(v)
            XCTAssertEqual(found.count, 2)
            guard found.count == 2 else { continue }
            let (first, second) = (found[0], found[1])
            XCTAssertLessThan(NSMaxRange(first), second.location, "a stop between them")
            v.setSelectedRange(NSRange(location: first.location, length: 0))
            v.moveRight(nil); XCTAssertEqual(v.selectedRange().location, NSMaxRange(first))
            v.moveRight(nil); XCTAssertEqual(v.selectedRange().location, second.location)
            v.moveRight(nil); XCTAssertEqual(v.selectedRange().location, NSMaxRange(second))
            v.moveLeft(nil); XCTAssertEqual(v.selectedRange().location, second.location)
            XCTAssertEqual(v.sourceForSelection?(first), "![one](photo.jpg)")
            XCTAssertEqual(v.sourceForSelection?(second), "![two](other.jpg)")
            // Backspace after the second removes only the second.
            v.setSelectedRange(NSRange(location: NSMaxRange(second), length: 0))
            v.deleteBackward(nil)
            XCTAssertTrue(c.text.contains("![one](photo.jpg)")); XCTAssertFalse(c.text.contains("![two](other.jpg)"))
            v.undoManager?.undo(); same(c.text, source)
            v.undoManager?.redo(); XCTAssertFalse(c.text.contains("other.jpg"))
            v.undoManager?.undo(); same(c.text, source)
        }
    }

    // MARK: - Deleting

    func testBackspaceAndForwardDeleteAtEachEdgeRemoveTheReferenceWithExactUndoRedo() {
        for newline in ["\n", "\r\n"] {
            let source = "# Title" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
            let expected = "# Title" + newline + newline + "Below"
            for action in 0..<3 {
                let (c, w) = editor(source); defer { w.close() }
                let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                let photo = (v.string as NSString).range(of: "\u{fffc}")
                v.setSelectedRange(action == 2 ? photo : NSRange(location: action == 0 ? NSMaxRange(photo) : photo.location, length: 0))
                if action == 1 { v.deleteForward(nil) } else { v.deleteBackward(nil) }
                same(c.text, expected, "action \(action)")
                v.undoManager?.undo(); same(c.text, source)
                v.undoManager?.redo(); same(c.text, expected)
                v.undoManager?.undo(); same(c.text, source)
                XCTAssertEqual(photos(v).count, 1, "Undo shows the attachment again")
            }
        }
    }

    func testFirstAndLastPhotoInTheEntryDelete() {
        for source in ["![alt](photo.jpg)\n\nBelow", "Above\n\n![alt](photo.jpg)", "![alt](photo.jpg)", "Above\r\n\r\n![alt](photo.jpg)"] {
            for forward in [false, true] {
                let (c, w) = editor(source); defer { w.close() }
                let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                let photo = (v.string as NSString).range(of: "\u{fffc}")
                v.setSelectedRange(NSRange(location: forward ? photo.location : NSMaxRange(photo), length: 0))
                if forward { v.deleteForward(nil) } else { v.deleteBackward(nil) }
                XCTAssertFalse(c.text.contains("photo.jpg"), "\(source.debugDescription) forward \(forward): \(c.text.debugDescription)")
                for word in ["Above", "Below"] where source.contains(word) { XCTAssertTrue(c.text.contains(word)) }
                v.undoManager?.undo(); same(c.text, source)
            }
        }
    }

    func testDeletingACaptionedPhotoLeavesTheCaptionAsEditableText() {
        let source = "Above\n\n![[a.png|The paper dome]]\n*The dome before sunrise*\n\nBelow"
        let (c, w) = editor(source, embeds: true); defer { w.close() }
        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
        XCTAssertTrue(v.string.contains("\u{fffc}\nThe dome before sunrise"), v.string.debugDescription)
        let photo = (v.string as NSString).range(of: "\u{fffc}")
        v.setSelectedRange(photo)
        v.deleteBackward(nil)
        same(c.text, "Above\n\n*The dome before sunrise*\n\nBelow")
        XCTAssertTrue(v.string.contains("The dome before sunrise"))
        let caption = (v.string as NSString).range(of: "The dome")
        v.insertText("Still ", replacementRange: NSRange(location: caption.location, length: 0))
        same(c.text, "Above\n\n*Still The dome before sunrise*\n\nBelow")
        v.undoManager?.undo(); v.undoManager?.undo()
        same(c.text, source)
    }

    // MARK: - Typing

    func testReturnAtPhotoEdgesStartsTheRequestedLine() {
        for (after, newline) in [(false, "\n"), (true, "\n"), (false, "\r\n"), (true, "\r\n")] {
            let source = "Above" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
            let (c, w) = editor(source); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let photo = (v.string as NSString).range(of: "\u{fffc}")
            v.setSelectedRange(NSRange(location: after ? NSMaxRange(photo) : photo.location, length: 0))
            v.insertNewline(nil)
            v.insertText("New", replacementRange: v.selectedRange())
            if newline == "\r\n" { XCTAssertFalse(c.text.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
            let ref = (c.text as NSString).range(of: "![alt](photo.jpg)")
            let typed = (c.text as NSString).range(of: "New")
            XCTAssertTrue(after ? typed.location > NSMaxRange(ref) : NSMaxRange(typed) < ref.location, c.text)
            v.undoManager?.undo(); v.undoManager?.undo(); same(c.text, source)
        }
    }

    func testTypingOnEitherSideStartsItsOwnLineAndUndoKeepsThePhoto() {
        for before in [true, false] {
            let source = "Above\n![alt](photo.jpg)\nBelow"
            let (c, w) = editor(source); defer { w.close() }
            let view = c.listsEditor
            view.undoManager?.groupsByEvent = false
            let photo = (view.string as NSString).range(of: "\u{fffc}")
            view.insertText("Words", replacementRange: NSRange(location: before ? photo.location : NSMaxRange(photo), length: 0))
            same(c.text, before ? "Above\nWords\n![alt](photo.jpg)\nBelow" : "Above\n![alt](photo.jpg)\nWords\nBelow")
            view.insertText("!", replacementRange: view.selectedRange())
            XCTAssertTrue(c.text.contains("Words!"))
            view.undoManager?.undo(); view.undoManager?.undo()
            same(c.text, source)
            view.undoManager?.redo()
            same(c.text, before ? "Above\nWords\n![alt](photo.jpg)\nBelow" : "Above\n![alt](photo.jpg)\nWords\nBelow")
        }
    }

    func testCompositionAtThePhotoBoundaryIsUnchanged() {
        let source = "Before\n![alt](photo.jpg)\nAfter"
        let (c, w) = editor(source); defer { w.close() }
        let view = c.listsEditor
        let photo = (view.string as NSString).range(of: "\u{fffc}")
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSMaxRange(photo), length: 0))
        view.insertText("日本", replacementRange: view.markedRange())
        same(c.text, "Before\n![alt](photo.jpg)\n日本\nAfter")
    }

    func testTypingOverASelectionAcrossThePhotoReplacesIt() {
        for newline in ["\n", "\r\n"] {
            let source = ["Before words", "", "![alt](photo.jpg)", "*Caption*", "", "After words"].joined(separator: newline)
            let (c, w) = editor(source, embeds: true); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            var notices: [String] = []; c.onEditRejected = { notices.append($0) }
            let shown = v.string as NSString
            let start = shown.range(of: "words").location
            let end = NSMaxRange(shown.range(of: "After"))
            v.setSelectedRange(NSRange(location: start, length: end - start))
            v.insertText("X", replacementRange: v.selectedRange())
            let ns = source as NSString
            let from = ns.range(of: "words").location
            let expected = ns.replacingCharacters(in: NSRange(location: from, length: NSMaxRange(ns.range(of: "After")) - from), with: "X")
            same(c.text, expected)
            XCTAssertTrue(notices.isEmpty, "\(notices)")
            XCTAssertTrue(photos(v).isEmpty)
            v.undoManager?.undo(); same(c.text, source)
            v.undoManager?.redo(); same(c.text, expected)
        }
    }

    func testPasteAtEitherPhotoEdgeGoesOnItsOwnLine() throws {
        for presentation in [ImagePresentation.compact, .inline] {
            for newline in ["\n", "\r\n"] {
                for before in [true, false] {
                    for markdownPaste in [true, false] {
                        let source = "Above" + newline + newline + "![alt](photo.jpg)" + newline + newline + "Below"
                        let (c, w) = editor(source, presentation: presentation); defer { w.close() }
                        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
                        let photo = try XCTUnwrap(photos(v).first)
                        v.setSelectedRange(NSRange(location: before ? photo.location : NSMaxRange(photo), length: 0))
                        // AppKit's own paste registers its Undo inside an event's group.
                        v.undoManager?.beginUndoGrouping()
                        if markdownPaste {
                            XCTAssertTrue(v.pasteMarkdown(from: markdown("Words")))
                        } else {
                            pastePlainText("Words", into: v)
                        }
                        v.undoManager?.endUndoGrouping()
                        let expected = before
                            ? "Above" + newline + newline + "Words" + newline + "![alt](photo.jpg)" + newline + newline + "Below"
                            : "Above" + newline + newline + "![alt](photo.jpg)" + newline + "Words" + newline + newline + "Below"
                        let label = "\(presentation) \(newline.debugDescription) before \(before) markdown \(markdownPaste)"
                        same(c.text, expected, label)
                        let references = MarkdownImageParser.references(in: c.text, recognizesFrontmatter: false, recognizesObsidianEmbeds: false)
                        XCTAssertEqual(references.map(\.isTopLevelImageLine), [true], label)
                        v.undoManager?.undo(); same(c.text, source, label)
                    }
                }
            }
        }
    }

    func testACaretAtAPhotoInASentenceKeepsItsEdgeAcrossPresentations() throws {
        let source = "Before ![alt](photo.jpg) after"
        for after in [false, true] {
            let (c, w) = editor(source, presentation: .inline); defer { w.close() }
            let v = c.listsEditor
            func edge() throws -> Int {
                let photo = try XCTUnwrap(photos(v).first)
                return after ? NSMaxRange(photo) : photo.location
            }
            v.setSelectedRange(NSRange(location: try edge(), length: 0))
            for presentation in [ImagePresentation.compact, .inline, .compact] {
                c.imagePresentation = presentation
                XCTAssertEqual(v.selectedRange(), NSRange(location: try edge(), length: 0), "\(presentation) after \(after)")
            }
            same(c.text, source)
        }
    }

    func testReturnAfterAPhotoInAMixedEndingDocumentStartsALine() {
        let source = "Above\r![alt](photo.jpg)\nBelow"
        for presentation in [ImagePresentation.compact, .inline] {
            let (c, w) = editor(source, presentation: presentation); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let photo = (v.string as NSString).range(of: "\u{fffc}")
            XCTAssertNotEqual(photo.location, NSNotFound)
            v.setSelectedRange(NSRange(location: NSMaxRange(photo), length: 0))
            v.insertNewline(nil)
            v.insertText("New", replacementRange: v.selectedRange())
            same(c.text, "Above\r![alt](photo.jpg)\nNew\nBelow", "\(presentation)")
            v.undoManager?.undo(); v.undoManager?.undo()
            same(c.text, source)
        }
    }

    // MARK: - Clipboard

    func testCopyCutAndPasteCarryTheMarkdownBytes() throws {
        for (source, reference, embeds) in [("Above\n\n![alt](photo.jpg)\n\nBelow", "![alt](photo.jpg)", false),
                                             ("Above\r\n\r\n![[a.png|300]]\r\n\r\nBelow", "![[a.png|300]]", true)] {
            let (c, w) = editor(source, embeds: embeds); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let photo = try XCTUnwrap(photos(v).first)
            v.setSelectedRange(photo)
            let copy = privatePasteboard()
            XCTAssertTrue(v.copyMarkdown(to: copy, cutting: false))
            same(markdownPayload(copy), reference)
            same(copy.string(forType: .string) ?? "", reference)
            same(c.text, source)

            // A wider selection copies the source it spans, photo included.
            v.setSelectedRange(NSRange(location: 0, length: v.string.utf16.count))
            let all = privatePasteboard()
            XCTAssertTrue(v.copyMarkdown(to: all, cutting: false))
            same(markdownPayload(all), source, "Select All copies the whole source")
            same(all.string(forType: .string) ?? "", source)

            // Cut removes it; Undo restores the exact bytes.
            v.setSelectedRange(photo)
            let cut = privatePasteboard()
            XCTAssertTrue(v.copyMarkdown(to: cut, cutting: true))
            same(markdownPayload(cut), reference)
            XCTAssertFalse(c.text.contains(reference))
            let afterCut = c.text
            v.undoManager?.undo(); same(c.text, source)
            v.undoManager?.redo(); same(c.text, afterCut)
            v.undoManager?.undo(); same(c.text, source)

            // Pasting the copied Markdown over "Below" makes a second attachment.
            v.setSelectedRange((v.string as NSString).range(of: "Below"))
            XCTAssertTrue(v.pasteMarkdown(from: markdown(reference)))
            same(c.text, (source as NSString).replacingOccurrences(of: "Below", with: reference))
            XCTAssertEqual(photos(v).count, 2)
            XCTAssertEqual(photos(v).compactMap { v.sourceForSelection?($0) }, [reference, reference])
            v.undoManager?.undo(); same(c.text, source)
        }
    }

    // MARK: - Embeds and frontmatter

    func testObsidianEmbedWithWidthHintKeepsItsBytes() throws {
        let source = "Above\r\n\r\n![[a.png|300]]\r\n\r\nBelow"
        let (c, w) = editor(source, embeds: true); defer { w.close() }
        let v = c.listsEditor; v.undoManager?.groupsByEvent = false
        let photo = try XCTUnwrap(photos(v).first)
        let shown = try XCTUnwrap(attachment(v, photo))
        XCTAssertLessThan(shown.bounds.height, 40, "the width hint does not size a compact photo")
        XCTAssertEqual(v.sourceForSelection?(photo), "![[a.png|300]]")
        v.insertText("Next", replacementRange: NSRange(location: NSMaxRange(photo), length: 0))
        same(c.text, "Above\r\n\r\n![[a.png|300]]\r\nNext\r\n\r\nBelow")
        v.undoManager?.undo(); same(c.text, source)
        for mode in [EditorMode.text, .highlight, .render] { c.setMode(mode); same(c.text, source) }
    }

    func testFrontmatterDocumentKeepsTheHeaderAndThePhoto() throws {
        let header = "---\nphoto: ![[a.png]]\n---\n"
        let source = header + "![[b.png]]\n\nText"
        for presentation in [FrontmatterPresentation.collapsed, .expanded] {
            let (c, w) = editor(source, embeds: true, frontmatter: presentation); defer { w.close() }
            let v = c.listsEditor; v.undoManager?.groupsByEvent = false
            let found = photos(v)
            XCTAssertEqual(found.count, 1, "the header's embed is text: \(v.string.debugDescription)")
            let photo = try XCTUnwrap(found.first)
            XCTAssertEqual(v.sourceForSelection?(photo), "![[b.png]]")
            XCTAssertEqual(presentation == .expanded, v.string.contains("![[a.png]]"))

            let text = (v.string as NSString).range(of: "Text")
            v.insertText("X", replacementRange: NSRange(location: text.location, length: 0))
            same(c.text, header + "![[b.png]]\n\nXText", "\(presentation)")
            v.undoManager?.undo(); same(c.text, source)

            v.setSelectedRange(NSRange(location: NSMaxRange(photo), length: 0))
            v.insertText("After", replacementRange: v.selectedRange())
            same(c.text, header + "![[b.png]]\nAfter\n\nText", "\(presentation)")
            v.undoManager?.undo(); same(c.text, source)

            v.setSelectedRange(NSRange(location: NSMaxRange(photo), length: 0))
            v.deleteBackward(nil)
            XCTAssertTrue(c.text.hasPrefix(header), c.text.debugDescription)
            XCTAssertFalse(c.text.contains("b.png"))
            XCTAssertTrue(c.text.hasSuffix("Text"))
            v.undoManager?.undo(); same(c.text, source)
        }
    }
}
#endif
