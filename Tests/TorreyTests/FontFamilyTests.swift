import XCTest
@testable import Torrey

final class FontFamilyTests: XCTestCase {
    func testSettingsChoicesAndInstalledFacesOrMatchingFallback() {
        XCTAssertEqual(FontFamily.settingsChoices.map(\.title), ["SF Mono", "Spot Mono", "Founders Grotesque", "Avenir Next", "SF"])
        let faces: [(FontFamily, String, String)] = [(.spotMono, "SpotMono-Regular", "SpotMono-Bold"),
            (.foundersGrotesque, "FoundersGrotesk-Regular", "FoundersGrotesk-Bold"),
            (.avenirNext, "AvenirNext-Regular", "AvenirNext-Bold")]
        for (family, regular, bold) in faces {
            for (weight, name) in [(PlatformFont.Weight.regular, regular), (.bold, bold)] {
                let fallback = family.isMonospaced
                    ? PlatformFont.monospacedSystemFont(ofSize: 17, weight: weight)
                    : PlatformFont.systemFont(ofSize: 17, weight: weight)
                XCTAssertEqual(family.font(ofSize: 17, weight: weight), PlatformFont(name: name, size: 17) ?? fallback)
            }
        }
    }

    func testInlineAndFencedCodeScaleWithEntrySize() throws {
        let source = "Body `inline`\n\n```\nfenced\n```"
        let tokens = HighlightTokenizer().tokens(in: source)
        for size: CGFloat in [7, 14, 17.5, 28, 42] {
            let styler = HighlightStyler()
            styler.baseFontSize = size
            let highlight = NSMutableAttributedString(string: source)
            styler.apply(tokens, to: highlight)
            let renderer = MarkdownRenderer()
            renderer.baseFontSize = size
            for text in [highlight as NSAttributedString, renderer.render(source).attributedString] {
                for (word, scale): (String, CGFloat) in [("Body", 1), ("inline", 0.9), ("fenced", 0.9)] {
                    let range = (text.string as NSString).range(of: word)
                    let font = try XCTUnwrap(text.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont)
                    XCTAssertEqual(font.pointSize, size * scale, accuracy: 0.001)
                }
            }
        }
    }

    func testVulfUsesRegisteredFontOrSystemMonospacedFallback() {
        let weights: [(PlatformFont.Weight, String)] = [
            (.regular, "Regular"), (.medium, "Regular"),
            (.semibold, "Bold"), (.bold, "Bold"),
            (.light, "Light"), (.thin, "Light"),
            (.black, "Black"), (.heavy, "Black")
        ]
        for (weight, suffix) in weights {
            let expected = PlatformFont(name: "VulfMonoCode-\(suffix)", size: 17)
                ?? PlatformFont.monospacedSystemFont(ofSize: 17, weight: weight)
            XCTAssertEqual(FontFamily.vulfMonoCode.font(ofSize: 17, weight: weight), expected)
        }
    }

    func testDefaultRendererProducesBodyAndBoldFontsWithoutBundledAssets() throws {
        let result = MarkdownRenderer().render("plain **bold**")
        let body = try XCTUnwrap(result.attributedString.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont)
        let bold = try XCTUnwrap(result.attributedString.attribute(.font, at: 6, effectiveRange: nil) as? PlatformFont)
        XCTAssertEqual(result.attributedString.string, "plain bold")
        XCTAssertGreaterThan(body.pointSize, 0)
        XCTAssertEqual(body.pointSize, bold.pointSize)
        XCTAssertNotEqual(body, bold)
    }

    func testIoskeleyMonoAndMonospacedChoicesResolveOrFallbackCleanly() {
        XCTAssertTrue(FontFamily.ioskeleyMono.isMonospaced)
        XCTAssertEqual(FontFamily.ioskeleyMono.title, "Ioskeley Mono")
        XCTAssertTrue(FontFamily.monospacedChoices.contains(.ioskeleyMono))
        XCTAssertTrue(FontFamily.monospacedChoices.allSatisfy(\.isMonospaced))

        let weights: [(PlatformFont.Weight, String)] = [
            (.light, "Ioskeley-Mono-Light"),
            (.regular, "Ioskeley-Mono"),
            (.medium, "Ioskeley-Mono-Medium"),
            (.semibold, "Ioskeley-Mono-Semibold"),
            (.bold, "Ioskeley-Mono-Bold")
        ]
        for (weight, postScriptName) in weights {
            let expected = PlatformFont(name: postScriptName, size: 17)
                ?? FontFamily.sfMono.font(ofSize: 17, weight: weight)
            XCTAssertEqual(FontFamily.ioskeleyMono.font(ofSize: 17, weight: weight), expected)
        }
    }
}
