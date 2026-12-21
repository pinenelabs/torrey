#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

final class RenderedListLayoutTests: XCTestCase {
    func testSharedColumnsPreserveSourcePositionsAndCheckboxMetadata() throws {
        let source = "1. Number 🐳\n12) Longer **number**\n- Bullet\n* Another\n- [ ] Task\n- [X] Completed\n"
        let result = MarkdownRenderer().render(source)
        let display = result.attributedString
        let text = display.string as NSString
        var styles: [NSParagraphStyle] = []
        for word in ["Number 🐳", "Longer", "number", "Bullet", "Another", "Task", "Completed"] {
            let range = text.range(of: word)
            XCTAssertNotEqual(range.location, NSNotFound)
            XCTAssertEqual((source as NSString).substring(with: result.positionMap.sourceRange(fromRendered: range)), word)
            styles.append(try XCTUnwrap(display.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle))
        }
        let indent = try XCTUnwrap(styles.first).headIndent
        for style in styles {
            XCTAssertEqual(style.firstLineHeadIndent, 0)
            XCTAssertEqual(style.headIndent, indent)
            XCTAssertEqual(style.tabStops.first?.location, indent)
        }
        XCTAssertEqual(result.taskItems.map(\.isChecked), [false, true])
        for item in result.taskItems {
            XCTAssertEqual(text.character(at: item.checkboxRange.location), 0xFFFC)
            XCTAssertTrue((source as NSString).substring(with: item.originalRange).contains("["))
        }
    }

    func testRawActiveListBlockKeepsItsLiteralPrefix() throws {
        let source = "1. Active\n\n- Bullet\n- [ ] Task"
        let active = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let result = MarkdownRenderer().render(source, editingBlockRange: active)
        XCTAssertTrue(result.attributedString.string.hasPrefix("1. Active\n"))
        XCTAssertTrue(result.attributedString.string.contains("•\tBullet"))
        XCTAssertEqual(result.taskItems.count, 1)
    }

    func testPlainTextWithoutAListDelimiterRemainsUnchanged() {
        let source = "3  Keep the interface focused."
        XCTAssertEqual(MarkdownRenderer().render(source).attributedString.string, source)
    }

    func testContinuationLinesShareTheirItemsTextColumnWithoutChangingLength() throws {
        let sources = ["- One  \n  Two\n\nTail", "12. One  \n    Two\n\nTail", "- [ ] One  \n  Two\n\nTail",
                       "- Parent\n  - Nested  \n    Deep\n\nTail"]
        for source in sources {
            let plain = MarkdownRenderer()
            let result = plain.render(source)
            let display = result.attributedString
            let text = display.string as NSString
            let item = (source.contains("Nested") ? "Nested" : "One")
            let continuation = (source.contains("Deep") ? "Deep" : "Two")
            let itemStyle = try XCTUnwrap(display.attribute(.paragraphStyle, at: text.range(of: item).location, effectiveRange: nil) as? NSParagraphStyle)
            let lineStyle = try XCTUnwrap(display.attribute(.paragraphStyle, at: text.range(of: continuation).location, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(lineStyle.headIndent, itemStyle.headIndent, source.debugDescription)
            XCTAssertEqual(lineStyle.firstLineHeadIndent, 0)
            let range = text.range(of: continuation)
            XCTAssertNotNil(display.attribute(.kern, at: text.lineRange(for: range).location, effectiveRange: nil), "leading space is kerned to the text column")
            XCTAssertEqual(text.character(at: range.location - 1), 0x20, "leading whitespace is left untouched")
            XCTAssertEqual((source as NSString).substring(with: result.positionMap.sourceRange(fromRendered: range)), continuation)
            let tail = text.range(of: "Tail")
            XCTAssertEqual((display.attribute(.paragraphStyle, at: tail.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent, 0)
        }
    }

    func testNestedContinuationUsesItsOwnItemsColumn() throws {
        let source = "- Parent\n  - Nested  \n    Deep\n"
        let display = MarkdownRenderer().render(source).attributedString
        let text = display.string as NSString
        func head(_ word: String) -> CGFloat {
            (display.attribute(.paragraphStyle, at: text.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? -1
        }
        XCTAssertEqual(head("Deep"), head("Nested"))
        XCTAssertGreaterThan(head("Deep"), head("Parent"))
    }

    func testOnlyContiguousIndentedLinesJoinTheItem() throws {
        let source = "- One\nlazy\n\n  After blank\n\n- Two  \n  held  \nplain  \n  stranded\n"
        let display = MarkdownRenderer().render(source).attributedString
        let text = display.string as NSString
        func style(_ word: String) -> NSParagraphStyle? {
            display.attribute(.paragraphStyle, at: text.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle
        }
        let column = try XCTUnwrap(style("Two")).headIndent
        XCTAssertEqual(style("held")?.headIndent, column)
        for word in ["lazy", "After blank", "plain", "stranded"] {
            XCTAssertEqual(style(word)?.headIndent, 0, word)
        }
    }

    func testCheckboxAttachmentsAreExactSquaresAndAlignListGutter() throws {
        let source = "- [ ] Open\n- [x] Done\n"
        for size: CGFloat in [10, 12, 14, 16, 20, 24] {
            let renderer = MarkdownRenderer()
            renderer.baseFontSize = size
            let result = renderer.render(source)
            let display = result.attributedString
            let bodyFont = renderer.fontFamily.font(ofSize: size)
            let spaceWidth = (" " as NSString).size(withAttributes: [.font: bodyFont]).width
            let expectedSide = MarkdownRenderer.CheckboxImages.sideLength(for: size)
            let expectedY = (((bodyFont.capHeight - expectedSide) / 2) * 2).rounded() / 2

            XCTAssertEqual(result.taskItems.count, 2)
            for item in result.taskItems {
                let attachment = try XCTUnwrap(
                    display.attribute(.attachment, at: item.checkboxRange.location, effectiveRange: nil) as? NSTextAttachment
                )
                let image = try XCTUnwrap(attachment.image)
                XCTAssertEqual(image.size, NSSize(width: expectedSide, height: expectedSide), "size \(size)")
                XCTAssertEqual(attachment.bounds.size, image.size, "size \(size)")
                XCTAssertEqual(attachment.bounds.origin.y, expectedY, accuracy: 0.01, "size \(size)")
                XCTAssertFalse(image.isTemplate)
                XCTAssertEqual(image.accessibilityDescription, item.isChecked ? "Checked" : "Unchecked")

                let style = try XCTUnwrap(
                    display.attribute(.paragraphStyle, at: item.checkboxRange.location, effectiveRange: nil) as? NSParagraphStyle
                )
                let expectedGap = RenderedListLayout.markerGap(for: bodyFont, spaceWidth: spaceWidth)
                XCTAssertEqual(style.headIndent, expectedSide + expectedGap, accuracy: 0.01, "size \(size)")
            }
        }
    }

    @MainActor
    func testRenderedCheckboxGlyphsDrawSquareWithoutChangingLineHeight() throws {
        func renderBitmap(of attr: NSAttributedString, width: CGFloat = 120, height: CGFloat = 48,
                          appearance: NSAppearance.Name = .aqua, background: NSColor? = nil,
                          scale: CGFloat = 2) -> (NSBitmapImageRep, CGFloat) {
            let view = NSTextView(usingTextLayoutManager: true)
            view.appearance = NSAppearance(named: appearance)
            view.isVerticallyResizable = false
            view.isHorizontallyResizable = false
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            view.drawsBackground = background != nil
            if let background { view.backgroundColor = background }
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
            view.textStorage?.setAttributedString(attr)
            view.layoutSubtreeIfNeeded()
            let lm = view.textLayoutManager!
            lm.ensureLayout(for: lm.documentRange)
            var lineHeight: CGFloat = 0
            lm.enumerateTextLayoutFragments(from: lm.documentRange.location, options: []) { fragment in
                lineHeight = fragment.layoutFragmentFrame.height
                return false
            }
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width * scale),
                pixelsHigh: Int(height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            rep.size = NSSize(width: width, height: height)
            view.appearance?.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            return (rep, lineHeight)
        }

        func inkSize(in rep: NSBitmapImageRep, scale: CGFloat = 2) -> NSSize {
            var maxAlpha: CGFloat = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    maxAlpha = max(maxAlpha, rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                }
            }
            let threshold = maxAlpha * 0.3
            var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > threshold {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard maxX >= minX, maxY >= minY else { return .zero }
            return NSSize(width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
        }

        for size: CGFloat in [10, 12, 14, 16, 20, 24] {
            let renderer = MarkdownRenderer()
            renderer.baseFontSize = size
            let plainHeight = renderBitmap(of: renderer.render("Plain").attributedString).1
            let expectedSide = MarkdownRenderer.CheckboxImages.sideLength(for: size)

            for markdown in ["- [ ] Task", "- [x] Task"] {
                let rendered = renderer.render(markdown)
                let taskHeight = renderBitmap(of: rendered.attributedString).1
                if size == 12 || size == 14 {
                    XCTAssertEqual(taskHeight, plainHeight, accuracy: 0.01, "\(markdown) at \(size)pt")
                }

                let item = try XCTUnwrap(rendered.taskItems.first)
                let glyphOnly = rendered.attributedString.attributedSubstring(
                    from: NSRange(location: item.checkboxRange.location, length: 1)
                )
                let (rep, _) = renderBitmap(of: glyphOnly, width: 40, height: 40)
                let ink = inkSize(in: rep)
                XCTAssertEqual(ink.width, expectedSide, accuracy: 0.01, "\(markdown) at \(size)pt width")
                XCTAssertEqual(ink.height, expectedSide, accuracy: 0.01, "\(markdown) at \(size)pt height")
                if size == 12 {
                    XCTAssertEqual(ink.width, 14, accuracy: 0.01, "\(markdown) at 12pt should render 14x14")
                }
            }
        }

        // Checked checkbox keeps a crisp white checkmark in Dark Mode instead of punching through to black.
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 12
        let checked = renderer.render("- [x] Done")
        let item = try XCTUnwrap(checked.taskItems.first)
        let glyphOnly = checked.attributedString.attributedSubstring(
            from: NSRange(location: item.checkboxRange.location, length: 1)
        )
        let (darkRep, _) = renderBitmap(of: glyphOnly, width: 30, height: 30,
                                        appearance: .darkAqua, background: NSColor(white: 0.1, alpha: 1))
        var hasBrightCheckPixel = false
        for y in 0..<darkRep.pixelsHigh {
            for x in 0..<darkRep.pixelsWide {
                if let c = darkRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   c.redComponent > 0.9, c.greenComponent > 0.9, c.blueComponent > 0.9 {
                    hasBrightCheckPixel = true
                    break
                }
            }
            if hasBrightCheckPixel { break }
        }
        XCTAssertTrue(hasBrightCheckPixel, "Dark Mode checked checkbox should draw a white checkmark")

        // Unchecked checkbox draws dynamic tertiaryLabel gray (~#BDBDBD on white, ~#565656 on dark), not black.
        let unchecked = renderer.render("- [ ] Open")
        let openItem = try XCTUnwrap(unchecked.taskItems.first)
        let openGlyph = unchecked.attributedString.attributedSubstring(
            from: NSRange(location: openItem.checkboxRange.location, length: 1)
        )
        let (openLightRep, _) = renderBitmap(of: openGlyph, width: 30, height: 30,
                                             appearance: .aqua, background: .white)
        var minLightRed: CGFloat = 1.0
        for y in 0..<openLightRep.pixelsHigh {
            for x in 0..<openLightRep.pixelsWide {
                if let c = openLightRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    minLightRed = min(minLightRed, c.redComponent)
                }
            }
        }
        XCTAssertGreaterThan(minLightRed, 0.65, "Light Mode unchecked outline should be light gray (~0.74), not black")
        XCTAssertLessThan(minLightRed, 0.85, "Light Mode unchecked outline should be visible light gray")

        let (openDarkRep, _) = renderBitmap(of: openGlyph, width: 30, height: 30,
                                            appearance: .darkAqua, background: NSColor(white: 0.12, alpha: 1))
        var maxDarkRed: CGFloat = 0.0
        for y in 0..<openDarkRep.pixelsHigh {
            for x in 0..<openDarkRep.pixelsWide {
                if let c = openDarkRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    maxDarkRed = max(maxDarkRed, c.redComponent)
                }
            }
        }
        XCTAssertGreaterThan(maxDarkRed, 0.25, "Dark Mode unchecked outline should be visible mid-gray (~0.34), not black")
        XCTAssertLessThan(maxDarkRed, 0.50, "Dark Mode unchecked outline should stay subtle")
    }
}
#elseif canImport(UIKit)
import UIKit
import XCTest
@testable import Torrey

final class IOSCheckboxRenderingTests: XCTestCase {
    func testCheckedAndUncheckedCheckboxAttachmentsMatchPointSizeScaleAndAdaptAppearance() async throws {
        let renderer = MarkdownRenderer()
        renderer.baseFontSize = 14
        let expectedSide = MarkdownRenderer.CheckboxImages.sideLength(for: 14 - 2)

        func verify(_ result: MarkdownRenderer.RenderResult, label: String) throws {
            XCTAssertEqual(result.taskItems.count, 2, label)
            let uncheckedAttachment = try XCTUnwrap(
                result.attributedString.attribute(.attachment, at: result.taskItems[0].checkboxRange.location, effectiveRange: nil) as? NSTextAttachment,
                label
            )
            let checkedAttachment = try XCTUnwrap(
                result.attributedString.attribute(.attachment, at: result.taskItems[1].checkboxRange.location, effectiveRange: nil) as? NSTextAttachment,
                label
            )
            let uncheckedImage = try XCTUnwrap(uncheckedAttachment.image, label)
            let checkedImage = try XCTUnwrap(checkedAttachment.image, label)

            XCTAssertEqual(uncheckedImage.size.width, expectedSide, accuracy: 0.01, "\(label) unchecked image width")
            XCTAssertEqual(uncheckedImage.size.height, expectedSide, accuracy: 0.01, "\(label) unchecked image height")
            XCTAssertEqual(checkedImage.size.width, expectedSide, accuracy: 0.01, "\(label) checked image width")
            XCTAssertEqual(checkedImage.size.height, expectedSide, accuracy: 0.01, "\(label) checked image height")
            XCTAssertEqual(checkedImage.scale, uncheckedImage.scale, accuracy: 0.01, "\(label) scale mismatch")
            XCTAssertEqual(uncheckedAttachment.bounds.size, CGSize(width: expectedSide, height: expectedSide), "\(label) unchecked bounds")
            XCTAssertEqual(checkedAttachment.bounds.size, CGSize(width: expectedSide, height: expectedSide), "\(label) checked bounds")

            // Checked image adapts between Light and Dark appearances without changing point size.
            let asset = try XCTUnwrap(checkedImage.imageAsset, "\(label) missing UIImageAsset")
            let lightTraits = UITraitCollection {
                $0.userInterfaceStyle = .light
                $0.displayScale = checkedImage.scale
            }
            let darkTraits = UITraitCollection {
                $0.userInterfaceStyle = .dark
                $0.displayScale = checkedImage.scale
            }
            let lightVariant = asset.image(with: lightTraits)
            let darkVariant = asset.image(with: darkTraits)
            XCTAssertEqual(lightVariant.size, CGSize(width: expectedSide, height: expectedSide), "\(label) light size")
            XCTAssertEqual(darkVariant.size, CGSize(width: expectedSide, height: expectedSide), "\(label) dark size")
            XCTAssertEqual(lightVariant.scale, checkedImage.scale, accuracy: 0.01, "\(label) light scale")
            XCTAssertEqual(darkVariant.scale, checkedImage.scale, accuracy: 0.01, "\(label) dark scale")

            func cornerFillPixel(of image: UIImage) -> (r: UInt8, g: UInt8, b: UInt8)? {
                guard let cg = image.cgImage else { return nil }
                var pixel: [UInt8] = [0, 0, 0, 0]
                guard let ctx = CGContext(
                    data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return nil }
                ctx.draw(cg, in: CGRect(x: -cg.width / 2 + 2, y: -2, width: cg.width, height: cg.height))
                return (pixel[0], pixel[1], pixel[2])
            }
            let lightPixel = try XCTUnwrap(cornerFillPixel(of: lightVariant), "\(label) light pixel")
            let darkPixel = try XCTUnwrap(cornerFillPixel(of: darkVariant), "\(label) dark pixel")
            XCTAssertNotEqual(lightPixel.g, darkPixel.g, "\(label) light and dark completed green should differ")
        }

        let mainResult = renderer.render("- [ ] Open\n- [x] Done")
        try verify(mainResult, label: "main thread")

        let detachedResult = await Task.detached {
            let bg = MarkdownRenderer()
            bg.baseFontSize = 14
            return bg.render("- [ ] Open\n- [x] Done")
        }.value
        try verify(detachedResult, label: "detached thread")
    }
}
#endif
