#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Colors derived from a theme color with an alpha resolve under the appearance they are
/// drawn in, not the one current when they were made: `withAlphaComponent` fixes a dynamic
/// color, so a render made under one appearance kept that shade under the other.
final class AppearanceColorTests: XCTestCase {
    private func srgb(_ color: NSColor, _ name: NSAppearance.Name) -> NSColor {
        var resolved = color
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    private func assertClose(_ a: NSColor, _ b: NSColor, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let x = a.usingColorSpace(.sRGB)!, y = b.usingColorSpace(.sRGB)!
        for (p, q) in [(x.redComponent, y.redComponent), (x.greenComponent, y.greenComponent),
                       (x.blueComponent, y.blueComponent), (x.alphaComponent, y.alphaComponent)] {
            XCTAssertEqual(p, q, accuracy: 0.004, "\(message): \(x) vs \(y)", file: file, line: line)
        }
    }

    private let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    func testTorreyTableTintFollowsTheDrawingAppearance() throws {
        let renderer = MarkdownRenderer()
        renderer.appearance = NSAppearance(named: .aqua)
        let table = renderer.render("| Name | Value |\n| --- | --- |\n| A | B |")
        let tint = try XCTUnwrap(table.tableLayouts.first?.headerTint)
        let theme = TorreyMarkdownStyle()
        for name in appearances {
            let expected = srgb(theme.headingColor, name).withAlphaComponent(theme.tableHeaderTintAlpha)
            assertClose(srgb(tint, name), expected, name.rawValue)
        }
        XCTAssertNotEqual(srgb(tint, .aqua), srgb(tint, .darkAqua))
    }

    func testUnresolvedLinkColorFollowsTheAppearanceItIsDrawnIn() {
        let styles: [any MarkdownStyle] = [DefaultMarkdownStyle(), GitHubMarkdownStyle(), TorreyMarkdownStyle(), PreviewMarkdownStyle()]
        for style in styles {
            // Made once, outside any drawing appearance, as a render stores it.
            let unresolved = style.unresolvedLinkColor
            for name in appearances {
                assertClose(srgb(unresolved, name), srgb(style.linkColor, name).withAlphaComponent(0.55), "\(type(of: style)) \(name.rawValue)")
            }
        }
        // The check means something: the system blue differs between the two.
        XCTAssertNotEqual(srgb(.systemBlue, .aqua), srgb(.systemBlue, .darkAqua))
    }

    func testAnUnresolvedLinkRenderedUnderOneAppearanceResolvesUnderTheOther() throws {
        let style = DefaultMarkdownStyle()
        for (renderedIn, shownIn) in [(NSAppearance.Name.aqua, NSAppearance.Name.darkAqua), (.darkAqua, .aqua)] {
            let renderer = MarkdownRenderer()
            renderer.style = style
            renderer.recognizesWikiLinks = true
            renderer.linkResolver = { target in
                guard case .wiki(_, let page, _, _) = target else { return nil }
                return MarkdownResolvedLink(url: URL(string: "doc://wiki/x")!, isUnresolved: page == "Missing Page")
            }
            var result: MarkdownRenderer.RenderResult?
            NSAppearance(named: renderedIn)!.performAsCurrentDrawingAppearance {
                renderer.appearance = NSAppearance(named: renderedIn)
                result = renderer.render("See [[Missing Page|Ghost]] and [[Found|Here]].")
            }
            let text = try XCTUnwrap(result).attributedString
            let ghost = (text.string as NSString).range(of: "Ghost").location
            let here = (text.string as NSString).range(of: "Here").location
            let unresolved = try XCTUnwrap(text.attribute(.foregroundColor, at: ghost, effectiveRange: nil) as? NSColor)
            let resolved = try XCTUnwrap(text.attribute(.foregroundColor, at: here, effectiveRange: nil) as? NSColor)
            for name in [renderedIn, shownIn] {
                assertClose(srgb(unresolved, name), srgb(style.linkColor, name).withAlphaComponent(0.55),
                            "rendered in \(renderedIn.rawValue), shown in \(name.rawValue)")
                assertClose(srgb(resolved, name), srgb(style.linkColor, name), "resolved link, shown in \(name.rawValue)")
            }
        }
    }

    func testTheSameStyleGivesTheSameColorAndTheCacheStaysBounded() {
        XCTAssertTrue(PreviewMarkdownStyle().unresolvedLinkColor === PreviewMarkdownStyle().unresolvedLinkColor)
        XCTAssertTrue(TorreyMarkdownStyle().unresolvedLinkColor === TorreyMarkdownStyle().unresolvedLinkColor)
        for _ in 0..<300 {
            _ = PreviewMarkdownStyle().unresolvedLinkColor
            // A host color made anew each time still adds entries; the cache stays bounded.
            _ = appearanceColor(NSColor(name: nil) { _ in .red }, alpha: 0.5)
        }
        XCTAssertLessThanOrEqual(appearanceColorCacheCount(), appearanceColorCacheLimit)
    }

    func testAppearanceColorResolvesItsBaseWhenUsed() {
        let tinted = appearanceColor(.labelColor, alpha: 0.4)
        for name in appearances {
            assertClose(srgb(tinted, name), srgb(.labelColor, name).withAlphaComponent(0.4), name.rawValue)
        }
    }
}
#endif
