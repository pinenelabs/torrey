//
//  RenderOffMainTests.swift
//  TorreyTests
//
//  A renderer made and used off the main actor renders exactly as one on the
//  main actor, and renders running at once, each with its own renderer, do
//  not interfere. Run these under Thread Sanitizer too:
//  `swift test --sanitize=thread --filter RenderOffMainTests`.
//

import XCTest
@testable import Torrey
import TorreySyntax
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class RenderOffMainTests: XCTestCase {

    /// Appended to the mixed fixture so every render step runs: a table with
    /// a translucent header tint, nested quotes,
    /// tasks, links, an autolink, an image, code, a rule, and characters that
    /// need fallback fonts.
    private static let sample = """
        | Name | Value |
        | --- | ---: |
        | [link](https://example.com "Title") | `code` |

        > Quote with **bold** and <me@foo.test>
        > > nested ![photo](p.png) www.example.org

        - [ ] open task ☐\u{FE0E} ❤️
        - [x] done task 日本語 \u{2500}\u{FE0E}

        ***

        ```swift
        let x = 1
        ```
        """

    private static let source = LargeMarkdownFixture.document(scale: 0.05) + "\n\n" + sample

    /// A renderer as the editor sets one up. On macOS it renders in light Aqua
    /// on every thread, so colors resolved while rendering match across threads.
    nonisolated private static func makeRenderer(headerSizes: Bool = true, style: (any MarkdownStyle)? = nil) -> MarkdownRenderer {
        let renderer = MarkdownRenderer()
        if let style { renderer.style = style }
        renderer.baseFontSize = 16
        renderer.fontFamily = .vulfMonoCode
        renderer.headerSizes = headerSizes
        #if os(macOS)
        renderer.appearance = NSAppearance(named: .aqua)
        #endif
        return renderer
    }

    /// Makes its own renderer and renders on the global concurrent executor.
    @concurrent nonisolated private static func renderOffMain(_ source: String, editingBlockRange: NSRange?,
                                                              headerSizes: Bool = true,
                                                              style: (any MarkdownStyle)? = nil) async -> sending MarkdownRenderer.RenderResult {
        XCTAssertEqual(pthread_main_np(), 0, "expected to render off the main thread")
        return makeRenderer(headerSizes: headerSizes, style: style).render(source, editingBlockRange: editingBlockRange)
    }

    @MainActor func testOffMainRenderMatchesMainActorRender() async {
        let source = Self.source
        let quote = MarkdownBlock.editingBlock(in: source, at: (source as NSString).range(of: "> Quote").location)
        XCTAssertNotNil(quote)
        // Header sizes off keeps the raw quote's `>` markers dimmed by a system color with alpha.
        for (editing, headerSizes) in [(nil, true), (quote, true), (quote, false), (nil, false)] {
            let onMain = Self.makeRenderer(headerSizes: headerSizes).render(source, editingBlockRange: editing)
            let offMain = await Self.renderOffMain(source, editingBlockRange: editing, headerSizes: headerSizes)
            XCTAssertGreaterThan(offMain.taskItems.count, 2)
            XCTAssertFalse(offMain.tableLayouts.isEmpty)
            XCTAssertEqual(Self.description(of: offMain), Self.description(of: onMain),
                           "editing \(String(describing: editing)) header sizes \(headerSizes)")
        }
    }

    @MainActor func testConcurrentRendersDoNotInterfere() async {
        let source = Self.source
        let expected = Self.description(of: Self.makeRenderer().render(source))
        let descriptions = await withTaskGroup(of: String.self) { group in
            for _ in 0..<4 {
                group.addTask { Self.description(of: await Self.renderOffMain(source, editingBlockRange: nil)) }
            }
            // One more on the main actor while those run.
            var descriptions = [Self.description(of: Self.makeRenderer().render(source))]
            for await description in group { descriptions.append(description) }
            return descriptions
        }
        XCTAssertEqual(descriptions.count, 5)
        for description in descriptions {
            XCTAssertEqual(description, expected)
        }
    }

    #if os(macOS)
    /// `appearance`, not the calling thread's current appearance, decides
    /// the colors rendering resolves.
    @MainActor func testAppearanceDecidesResolvedColors() async {
        // The named Default theme uses a system color for the table tint.
        // Torrey's custom color stays adaptive even after adding an alpha.
        let style = DefaultMarkdownStyle()
        let source = Self.sample
        var inDarkAqua: MarkdownRenderer.RenderResult?
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            inDarkAqua = Self.makeRenderer(style: style).render(source)
        }
        let offMain = await Self.renderOffMain(source, editingBlockRange: nil, style: style)
        XCTAssertEqual(Self.description(of: inDarkAqua!), Self.description(of: offMain))

        // The table header tint, a system color given an alpha, is fixed for the appearance.
        let dark = Self.makeRenderer(style: style)
        dark.appearance = NSAppearance(named: .darkAqua)
        let tint = { (result: MarkdownRenderer.RenderResult) in
            Self.describe(result.tableLayouts[0].headerTint as Any)
        }
        XCTAssertNotEqual(tint(offMain), Self.describe(Optional<NSColor>.none as Any))
        XCTAssertNotEqual(tint(dark.render(source)), tint(offMain))
    }
    #endif

    /// One parse shared by renders on several threads at once, as a caller
    /// may share a `RenderResult.syntax`, answers each the same.
    @MainActor func testSharedParseAnswersAcrossThreads() async {
        let source = Self.source
        let parsed = MarkdownImageParser.ParsedSource(source)
        let expected = Self.description(of: Self.makeRenderer().render(source, parsed: MarkdownImageParser.ParsedSource(source)))
        let descriptions = await withTaskGroup(of: String.self) { group in
            for _ in 0..<3 {
                group.addTask { @concurrent in Self.description(of: Self.makeRenderer().render(source, parsed: parsed)) }
            }
            var descriptions: [String] = []
            for await description in group { descriptions.append(description) }
            return descriptions
        }
        for description in descriptions {
            XCTAssertEqual(description, expected)
        }
    }

    // MARK: - Comparing results

    /// Every field of `result`, with attribute values by what they show:
    /// fonts by face, colors resolved in light and dark, attachments by
    /// geometry and image (each render makes its own objects).
    nonisolated private static func description(of result: MarkdownRenderer.RenderResult) -> String {
        let string = result.attributedString
        var lines = [string.string]
        string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attributes, range, _ in
            let values = attributes.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\(describe($0.value))" }
            lines.append("\(range.location)+\(range.length) " + values.joined(separator: " "))
        }
        lines.append("tasks \(result.taskItems)")
        lines.append("code \(result.codeBlockRanges)")
        lines.append("quotes \(result.blockquoteBars.map { "\($0.range) \($0.nestingLevel)" })")
        lines.append("tables \(result.tableLayouts.map { "\($0.fullRange) \($0.headerRange) \($0.rowRanges) \($0.isGrid) \($0.columnAlignments) \($0.columnRuleOffsets) \($0.tableWidth) \(String(describing: $0.requiredWidth)) \($0.rowVerticalPadding) \(describe($0.headerTint as Any))" })")
        lines.append("images \(result.images.map { "\($0.reference) \($0.range) \($0.rendering)" })")
        lines.append("source tokens \(result.sourceTokens.map { "\($0.range) \($0.kind) \($0.prefixLength) \($0.nestingLevel)" })")
        lines.append("rendered tokens \(result.renderedTokens.map { $0.map { "\($0.range) \($0.kind)" } ?? "-" })")
        lines.append("line crossings \(result.lineCrossings)")
        let map = result.positionMap
        for stage in 0..<map.stageCount {
            lines.append("stage \(stage) \(map.edits(inStage: stage, indices: 0..<map.editCount(inStage: stage)).map { "\($0)" })")
        }
        return lines.joined(separator: "\n")
    }

    nonisolated private static func describe(_ value: Any) -> String {
        switch value {
        case let font as PlatformFont:
            return "\(font.fontName) \(font.pointSize)"
        case let color as PlatformColor:
            return resolved(color)
        case let attachment as NSTextAttachment:
            guard let image = attachment.image else { return "attachment \(attachment.bounds)" }
            #if canImport(UIKit)
            return "attachment \(attachment.bounds) \(image.size) \(image.renderingMode.rawValue)"
            #else
            return "attachment \(attachment.bounds) \(image.size) \(image.isTemplate) \(image.accessibilityDescription ?? "")"
            #endif
        default:
            return "\(value)"
        }
    }

    nonisolated private static func resolved(_ color: PlatformColor) -> String {
        #if canImport(UIKit)
        return [UIUserInterfaceStyle.light, .dark].map {
            "\(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: $0)).cgColor.components ?? [])"
        }.joined(separator: "/")
        #else
        return [NSAppearance.Name.aqua, .darkAqua].map { name in
            var components = ""
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                let srgb = color.usingColorSpace(.extendedSRGB)
                components = srgb.map { "\($0.redComponent) \($0.greenComponent) \($0.blueComponent) \($0.alphaComponent)" } ?? "\(color)"
            }
            return components
        }.joined(separator: "/")
        #endif
    }
}
