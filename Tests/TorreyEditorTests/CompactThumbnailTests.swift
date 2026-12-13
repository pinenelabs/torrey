#if os(macOS)
import AppKit
import XCTest
import Torrey
import TorreySyntax
@testable import TorreyEditor

/// `ImagePresentation.compact` thumbnails: the slot at the start of each one-line photo
/// shows a small square of the host's image, or the photo glyph while there is none, at
/// one size, made once per image object and drawn from a cache.
@MainActor final class CompactThumbnailTests: XCTestCase {
    override func invokeTest() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    /// What the host's provider hands back; tests change it between renders.
    final class Provider {
        var images: [String: NSImage] = [:]
        var loads = 0
    }

    private func editor(_ source: String, provider: Provider) -> (MacEditorViewController, NSWindow) {
        let controller = MacEditorViewController()
        controller.loadViewIfNeeded()
        controller.listsEditor.photoGapAnimationsEnabled = false
        controller.showStatusBar = false
        controller.showSyntaxForActiveBlock = false
        controller.recognizesFrontmatter = false
        controller.imagePresentation = .compact
        controller.markdownTheme = .default
        controller.imageDestinationAllowed = { $0.hasSuffix(".jpg") }
        controller.imageProvider = { [provider] destination in
            provider.loads += 1
            return provider.images[destination]
        }
        controller.text = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.setMode(.render)
        window.makeFirstResponder(controller.listsEditor)
        controller.view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        controller.view.layoutSubtreeIfNeeded(); controller.viewDidLayout(); controller.refreshImages()
        controller.listsEditor.undoManager?.groupsByEvent = false
        return (controller, window)
    }

    private func same(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(MarkdownEditing.sameText(a, b), "\(a.debugDescription) != \(b.debugDescription) \(message)",
                      file: file, line: line)
    }

    private func photos(_ view: NSTextView) -> [NSRange] {
        var result: [NSRange] = []
        let text = view.string as NSString
        for index in 0..<text.length where text.character(at: index) == 0xFFFC {
            result.append(NSRange(location: index, length: 1))
        }
        return result
    }

    private func chips(_ c: MacEditorViewController) -> [MacEditorViewController.CompactImageAttachment] {
        photos(c.listsEditor).compactMap {
            c.listsEditor.textStorage?.attribute(.attachment, at: $0.location, effectiveRange: nil)
                as? MacEditorViewController.CompactImageAttachment
        }
    }

    private static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    private static let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    private static let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// A bitmap image `width` by `height` pixels, filled with `color` and then `bands`
    /// (a color and a rectangle in pixels, origin at the bottom left).
    private func bitmapImage(width: Int, height: Int, color: NSColor, bands: [(NSColor, NSRect)] = []) throws -> NSImage {
        let blank = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let rep = try XCTUnwrap(blank.retagging(with: .sRGB))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (bandColor, rect) in bands {
            bandColor.setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    /// `image` drawn at twice its size under `appearance`, as an sRGB bitmap; `flipped` draws
    /// it as a flipped view such as the text view does, which must look the same.
    private func rendered(_ image: NSImage, under appearance: NSAppearance.Name = .aqua,
                          flipped: Bool = false) throws -> NSBitmapImageRep {
        let blank = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(image.size.width * 2)),
                                                   pixelsHigh: Int(ceil(image.size.height * 2)), bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let rep = try XCTUnwrap(blank.retagging(with: .sRGB))
        rep.size = image.size
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            if flipped {
                context.cgContext.translateBy(x: 0, y: image.size.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
            } else {
                NSGraphicsContext.current = context
            }
            image.draw(in: NSRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The pixel of `rep` (drawn at twice the point size) at `point`, in image coordinates
    /// whose origin is the bottom left.
    private func pixel(_ rep: NSBitmapImageRep, at point: NSPoint) throws -> NSColor {
        let x = min(rep.pixelsWide - 1, max(0, Int(point.x * 2)))
        let y = min(rep.pixelsHigh - 1, max(0, rep.pixelsHigh - 1 - Int(point.y * 2)))
        return try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    /// Within a color-management round trip of `expected` (pure primaries drift by up to
    /// about 0.2 through a wide-gamut display space), far from any other primary.
    private func assertColor(_ color: NSColor, _ expected: NSColor, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        for (p, q) in [(color.redComponent, expected.redComponent), (color.greenComponent, expected.greenComponent),
                       (color.blueComponent, expected.blueComponent), (color.alphaComponent, expected.alphaComponent)] {
            XCTAssertEqual(p, q, accuracy: 0.3, "drew \(color), expected \(expected) \(message)", file: file, line: line)
        }
    }

    // MARK: - Drawing

    func testAnImageFromTheProviderFillsTheSlotAndKeepsTheGlyphsGeometry() throws {
        let source = "Above\n\n![Sunrise](photo.jpg)\n\nBelow"
        let glyphProvider = Provider()
        let (glyphEditor, w1) = editor(source, provider: glyphProvider); defer { w1.close() }
        let glyph = try XCTUnwrap(chips(glyphEditor).first)
        XCTAssertFalse(glyph.showsThumbnail, "nil from the provider shows the glyph")
        XCTAssertGreaterThan(glyphProvider.loads, 0, "the slot asks the host for the image")

        let provider = Provider()
        provider.images["photo.jpg"] = try bitmapImage(width: 64, height: 64, color: Self.red)
        let (c, w2) = editor(source, provider: provider); defer { w2.close() }
        let thumb = try XCTUnwrap(chips(c).first)
        XCTAssertTrue(thumb.showsThumbnail)

        // Same geometry with the thumbnail as with the glyph: one line tall, on the baseline,
        // the same square slot, the label in the same place.
        let photo = try XCTUnwrap(photos(c.listsEditor).first)
        let font = try XCTUnwrap(c.listsEditor.textStorage?.attribute(.font, at: photo.location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(thumb.bounds, glyph.bounds)
        XCTAssertEqual(thumb.bounds.height, font.ascender - font.descender, accuracy: 0.5)
        XCTAssertEqual(thumb.bounds.minY, font.descender, accuracy: 0.5)
        XCTAssertEqual(thumb.slotRect, glyph.slotRect)
        XCTAssertEqual(thumb.slotRect, NSRect(x: 0, y: 0, width: thumb.bounds.height, height: thumb.bounds.height))
        XCTAssertEqual(thumb.labelX, glyph.labelX)
        XCTAssertGreaterThan(thumb.labelX, thumb.slotRect.maxX)
        XCTAssertEqual(thumb.showsLabel, glyph.showsLabel)
        XCTAssertTrue(thumb.showsLabel)
        // Nothing else about the line changes.
        XCTAssertEqual(thumb.image?.accessibilityDescription, "Photo, Sunrise")
        XCTAssertEqual(c.listsEditor.textStorage?.attribute(.toolTip, at: photo.location, effectiveRange: nil) as? String, "photo.jpg")
        same(c.listsEditor.string, glyphEditor.listsEditor.string)
        let photoLine = try XCTUnwrap(c.listsEditor.boundingRect(for: photo))
        let glyphLine = try XCTUnwrap(glyphEditor.listsEditor.boundingRect(for: photo))
        XCTAssertEqual(photoLine.height, glyphLine.height, accuracy: 0.01, "the line height is unchanged")

        // The slot is the image's color, with rounded corners and the label drawn after it.
        let image = try XCTUnwrap(thumb.image)
        let rep = try rendered(image)
        let slot = thumb.slotRect
        assertColor(try pixel(rep, at: NSPoint(x: slot.midX, y: slot.midY)), Self.red, "centre")
        assertColor(try pixel(rep, at: NSPoint(x: slot.minX + slot.width * 0.3, y: slot.minY + slot.height * 0.3)), Self.red)
        XCTAssertLessThan(try pixel(rep, at: NSPoint(x: slot.minX + 0.25, y: slot.maxY - 0.25)).alphaComponent, 0.2,
                          "the corner is rounded off")
        var labelInk = 0
        for x in Int(thumb.labelX * 2)..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { labelInk += 1 }
        }
        XCTAssertGreaterThan(labelInk, 10, "the label still draws")
        same(c.text, source)
    }

    func testANonSquareImageIsCroppedToItsCentreNotSquashed() throws {
        let provider = Provider()
        // Wide: green, then a red square in the middle, then blue. Squashed, the slot's edges
        // would be green and blue; cropped to the centre, it is red throughout.
        provider.images["wide.jpg"] = try bitmapImage(width: 200, height: 100, color: Self.red, bands: [
            (Self.green, NSRect(x: 0, y: 0, width: 50, height: 100)), (Self.blue, NSRect(x: 150, y: 0, width: 50, height: 100)),
        ])
        // Tall: green above and below a blue square in the middle.
        provider.images["tall.jpg"] = try bitmapImage(width: 100, height: 200, color: Self.blue, bands: [
            (Self.green, NSRect(x: 0, y: 0, width: 100, height: 50)), (Self.green, NSRect(x: 0, y: 150, width: 100, height: 50)),
        ])
        let (c, w) = editor("![Wide](wide.jpg)\n\n![Tall](tall.jpg)", provider: provider); defer { w.close() }
        let shown = chips(c)
        XCTAssertEqual(shown.count, 2)
        for (chip, expected) in zip(shown, [Self.red, Self.blue]) {
            XCTAssertTrue(chip.showsThumbnail)
            let rep = try rendered(try XCTUnwrap(chip.image))
            let slot = chip.slotRect
            let inset = slot.width * 0.22
            for point in [NSPoint(x: slot.minX + inset, y: slot.midY), NSPoint(x: slot.maxX - inset, y: slot.midY),
                          NSPoint(x: slot.midX, y: slot.minY + inset), NSPoint(x: slot.midX, y: slot.maxY - inset),
                          NSPoint(x: slot.midX, y: slot.midY)] {
                assertColor(try pixel(rep, at: point), expected, "\(chip.image?.accessibilityDescription ?? "") at \(point)")
            }
        }
    }

    func testTheThumbnailIsUprightAsDrawnInAFlippedView() throws {
        let provider = Provider()
        // Red above, blue below.
        provider.images["photo.jpg"] = try bitmapImage(width: 80, height: 80, color: Self.blue, bands: [
            (Self.red, NSRect(x: 0, y: 40, width: 80, height: 40)),
        ])
        let (c, w) = editor("Above\n\n![Sunrise](photo.jpg)\n\nBelow", provider: provider); defer { w.close() }
        let chip = try XCTUnwrap(chips(c).first)
        let slot = chip.slotRect
        for flipped in [false, true] {
            let rep = try rendered(try XCTUnwrap(chip.image), flipped: flipped)
            assertColor(try pixel(rep, at: NSPoint(x: slot.midX, y: slot.maxY - slot.height / 4)), Self.red, "top, flipped \(flipped)")
            assertColor(try pixel(rep, at: NSPoint(x: slot.midX, y: slot.minY + slot.height / 4)), Self.blue, "bottom, flipped \(flipped)")
        }
    }

    func testTheHairlineResolvesUnderEachAppearance() throws {
        let provider = Provider()
        provider.images["photo.jpg"] = try bitmapImage(width: 40, height: 40, color: Self.white)
        let (c, w) = editor("Above\n\n![White wall](photo.jpg)\n\nBelow", provider: provider); defer { w.close() }
        let chip = try XCTUnwrap(chips(c).first)
        let image = try XCTUnwrap(chip.image)
        let edge = NSPoint(x: chip.slotRect.minX + 0.1, y: chip.slotRect.midY)
        let light = try pixel(try rendered(image, under: .aqua), at: edge)
        let dark = try pixel(try rendered(image, under: .darkAqua), at: edge)
        let centre = try pixel(try rendered(image, under: .aqua), at: NSPoint(x: chip.slotRect.midX, y: chip.slotRect.midY))
        assertColor(centre, Self.white, "the photo itself")
        XCTAssertLessThan(light.redComponent, 0.95, "a dark hairline shows a white photo on a light page")
        XCTAssertGreaterThan(dark.redComponent, light.redComponent + 0.05, "the hairline is light in dark mode")
    }

    // MARK: - Arrival and caching

    func testAnImageArrivingLaterReplacesTheGlyphWithoutTouchingTextSelectionScrollOrUndo() throws {
        let filler = (1...60).map { "Line \($0) of the entry, long enough to wrap a little in a narrow column." }.joined(separator: "\n\n")
        let source = "Top\n\n" + filler + "\n\n![Sunrise](photo.jpg)\n\n" + filler
        let provider = Provider()
        let (c, w) = editor(source, provider: provider); defer { c.finishEditingSession(); w.close() }
        let view = c.listsEditor
        XCTAssertEqual(chips(c).map(\.showsThumbnail), [false])
        // An edit to undo later, then a selection and a scroll position away from the top.
        view.insertText("!", replacementRange: NSRange(location: 3, length: 0))
        let edited = c.text
        same(edited, "Top!\n\n" + filler + "\n\n![Sunrise](photo.jpg)\n\n" + filler)
        let photo = try XCTUnwrap(photos(view).first)
        let selection = NSRange(location: photo.location - 20, length: 30)
        view.setSelectedRange(selection)
        let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 900))
        view.enclosingScrollView?.reflectScrolledClipView(clip)
        let origin = clip.bounds.origin
        XCTAssertGreaterThan(origin.y, 100)
        let shown = view.string
        let glyphBounds = try XCTUnwrap(chips(c).first).bounds
        var published = 0
        c.onTextChange = { _ in published += 1 }

        for (image, thumbnail) in [(try bitmapImage(width: 30, height: 30, color: Self.red), true),
                                   (nil, false)] as [(NSImage?, Bool)] {
            provider.images["photo.jpg"] = image
            // What a host's `imageRevision` bump does.
            c.refreshImages()
            let chip = try XCTUnwrap(chips(c).first)
            XCTAssertEqual(chip.showsThumbnail, thumbnail)
            XCTAssertEqual(chip.bounds, glyphBounds, "nothing shifts")
            same(c.text, edited)
            same(view.string, shown)
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 0.5)
            XCTAssertEqual(published, 0)
        }
        // The Undo stack is the one from before: one Undo takes back the typed character.
        XCTAssertTrue(view.undoManager?.canUndo ?? false)
        view.undoManager?.undo()
        same(c.text, source)
    }

    func testReRenderingWithTheSameImagesMakesNoNewThumbnail() throws {
        let provider = Provider()
        let shared = try bitmapImage(width: 300, height: 200, color: Self.red)
        provider.images["a.jpg"] = shared
        provider.images["b.jpg"] = shared
        provider.images["c.jpg"] = try bitmapImage(width: 50, height: 80, color: Self.blue)
        let (c, w) = editor("Intro\n\n![A](a.jpg)\n\n![B](b.jpg)\n\n![C](c.jpg)\n\nEnd", provider: provider)
        defer { c.finishEditingSession(); w.close() }
        XCTAssertEqual(chips(c).map(\.showsThumbnail), [true, true, true])
        // One per image object and size: two lines share one.
        XCTAssertEqual(c.compactThumbnails.madeCount, 2)
        let renders = c.renderCount, loads = provider.loads
        // Keystrokes, a refresh and a selection change all re-render or redraw; none rescales.
        let view = c.listsEditor
        for (index, character) in "words".enumerated() {
            view.insertText(String(character), replacementRange: NSRange(location: 5 + index, length: 0))
        }
        c.refreshImages()
        XCTAssertGreaterThan(c.renderCount, renders)
        XCTAssertGreaterThan(provider.loads, loads, "the host is asked again")
        XCTAssertEqual(c.compactThumbnails.madeCount, 2, "and its unchanged images are not scaled again")
        XCTAssertEqual(chips(c).map(\.showsThumbnail), [true, true, true])
        // A new image object for one line makes one new thumbnail.
        provider.images["c.jpg"] = try bitmapImage(width: 50, height: 80, color: Self.green)
        c.refreshImages()
        XCTAssertEqual(c.compactThumbnails.madeCount, 3)
        // A different slot size (a larger font) is a different thumbnail.
        c.fontSize += 6
        XCTAssertEqual(c.compactThumbnails.madeCount, 5)
    }

    func testTheCacheKeepsNoImageAliveAndStaysBounded() throws {
        let cache = CompactThumbnailCache(limit: 3)
        weak var released: NSImage?
        try autoreleasepool {
            let image = try bitmapImage(width: 20, height: 20, color: Self.red)
            released = image
            XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8))
            XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8))
            XCTAssertEqual(cache.madeCount, 1)
        }
        XCTAssertNil(released, "the cache holds only a weak reference to the image")

        // Five renders of one photo each: only the limit's worth stays.
        let images = try (0..<5).map { _ in try bitmapImage(width: 20, height: 20, color: Self.blue) }
        for image in images {
            cache.beginRender()
            XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8))
        }
        XCTAssertLessThanOrEqual(cache.count, 3)
        // The most recent stay: asking again makes nothing; the oldest went.
        cache.beginRender()
        let made = cache.madeCount
        XCTAssertNotNil(cache.thumbnail(of: images[4], pixels: 8))
        XCTAssertEqual(cache.madeCount, made)
        cache.beginRender()
        XCTAssertNotNil(cache.thumbnail(of: images[0], pixels: 8))
        XCTAssertEqual(cache.madeCount, made + 1)

        // Nothing to draw: no thumbnail, and nothing cached.
        XCTAssertNil(cache.thumbnail(of: NSImage(size: NSSize(width: 40, height: 40)), pixels: 8))
        XCTAssertNil(cache.thumbnail(of: NSImage(), pixels: 8))
    }

    func testARenderWithMorePhotosThanTheLimitKeepsThemAll() throws {
        let cache = CompactThumbnailCache(limit: 3)
        let earlier = try bitmapImage(width: 20, height: 20, color: Self.red)
        cache.beginRender()
        XCTAssertNotNil(cache.thumbnail(of: earlier, pixels: 8))
        // One render of five photos, in the same order each time, makes each once.
        let images = try (0..<5).map { _ in try bitmapImage(width: 20, height: 20, color: Self.blue) }
        for _ in 0..<3 {
            cache.beginRender()
            for image in images { XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8)) }
        }
        XCTAssertEqual(cache.madeCount, 6)
        XCTAssertEqual(cache.count, 5, "the earlier render's thumbnail made room; this render's all stay")
        // A smaller render afterwards brings the cache back within its limit.
        cache.beginRender()
        let later = try (0..<2).map { _ in try bitmapImage(width: 20, height: 20, color: Self.green) }
        for image in later { XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8)) }
        XCTAssertLessThanOrEqual(cache.count, 3)
        cache.beginRender()
        let made = cache.madeCount
        for image in later { XCTAssertNotNil(cache.thumbnail(of: image, pixels: 8)) }
        XCTAssertEqual(cache.madeCount, made)
    }

    func testTheAttachmentDoesNotKeepTheImageAlive() throws {
        let provider = Provider()
        weak var released: NSImage?
        let (c, w) = try autoreleasepool { () -> (MacEditorViewController, NSWindow) in
            let image = try bitmapImage(width: 400, height: 300, color: Self.red)
            released = image
            provider.images["photo.jpg"] = image
            return editor("Above\n\n![Sunrise](photo.jpg)\n\nBelow", provider: provider)
        }
        defer { c.finishEditingSession(); w.close() }
        XCTAssertEqual(chips(c).map(\.showsThumbnail), [true])
        autoreleasepool { provider.images = [:] }
        XCTAssertNil(released, "only the small bitmap stays with the line")
        // It still draws from that bitmap.
        let chip = try XCTUnwrap(chips(c).first)
        let rep = try rendered(try XCTUnwrap(chip.image))
        assertColor(try pixel(rep, at: NSPoint(x: chip.slotRect.midX, y: chip.slotRect.midY)), Self.red)
    }
}
#endif
