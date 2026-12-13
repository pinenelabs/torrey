//
//  RenderSpliceTimingTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Opt-in timing of Render window splices on the fixture, without TextKit:
/// `RenderPresentation.edit` per prose keystroke (rules, fact-check reparse,
/// window render and checks, splice) and `setRawBlock` per caret move that
/// changes the raw block, at the top, middle and end of the document, beside
/// the full render they replace.
///
///     TORREY_RENDER_TIMING=1 swift test -c release -Xswiftc -enable-testing \
///         --filter RenderSpliceTimingTests
///
/// `TORREY_RENDER_TIMING_SCALE` sets the fixture scale (default 1.0, 2 MB).
@MainActor final class RenderSpliceTimingTests: XCTestCase {
    func testWindowSpliceTiming() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["TORREY_RENDER_TIMING"] == "1", "Set TORREY_RENDER_TIMING=1 (release) to time Render window splices.")
        let scale = Double(environment["TORREY_RENDER_TIMING_SCALE"] ?? "") ?? 1.0
        RenderSettings.registerVulfMonoIfAvailable()
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { time(scale: scale) }
    }

    private func time(scale: Double) {
        let source = LargeMarkdownFixture.document(scale: scale)
        let settings = RenderSettings()
        let renderer = settings.makeRenderer()
        let clock = ContinuousClock()
        func raw(_ source: String, _ caret: Int) -> NSRange? { MarkdownBlock.editingBlock(in: source, at: caret) }

        var result: MarkdownRenderer.RenderResult!
        let render = clock.measure { result = renderer.render(source, editingBlockRange: raw(source, 0)) }
        var presentation: RenderPresentation!
        let build = clock.measure {
            presentation = RenderPresentation(source: source, result: result, rawBlock: raw(source, 0), blockImages: false, renderer: renderer)
        }
        let display = NSMutableAttributedString(attributedString: result.attributedString)
        print(String(format: "Full render at %.2f MB (no TextKit): render %.1f ms; building the presentation %.1f ms; authoritative %@",
                     Double((source as NSString).length) / 1e6, Self.ms(render), Self.ms(build), presentation.isAuthoritative ? "yes" : "no"))

        var random = WindowRandom(seed: 0x7E4D)
        for (region, bounds) in [("top", 0.0..<0.1), ("middle", 0.45..<0.55), ("end", 0.9..<1.0)] {
            var keystrokes: [Double] = [], moves: [Double] = [], applies: [Double] = [], copies: [Double] = []
            var declines: [RenderSpliceDecline: Int] = [:]
            var attempts = 0, moveAttempts = 0
            func full(_ source: String, _ rawBlock: NSRange?) {
                let rendered = renderer.render(source, editingBlockRange: rawBlock)
                presentation = RenderPresentation(source: source, result: rendered, rawBlock: rawBlock, blockImages: false, renderer: renderer)
                display.setAttributedString(rendered.attributedString)
            }
            func apply(_ splice: RenderPresentation.Splice) {
                applies.append(Self.ms(clock.measure {
                    for edit in splice.storageEdits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
                }))
            }
            while attempts < 200 {
                let ns = presentation.source as NSString
                let target = Int(Double(ns.length) * Double.random(in: bounds, using: &random))
                let line = MarkdownSegments.line(containing: min(target, ns.length - 1), in: ns)
                let text = ns.substring(with: line.range).trimmingCharacters(in: .whitespaces)
                let rendered = presentation.map.renderedRange(fromSource: line.range)
                guard !MarkdownSegments.isBlank(line, in: ns), !text.hasPrefix("```"),
                      !presentation.codeBlockRanges.contains(where: { NSIntersectionRange($0, rendered).length > 0 }) else { continue }
                let offset = random.int(0...(line.contentsEnd - line.start))
                let deleting = offset > 0 && random.chance(25)
                    && RenderSpliceCorpus.prose.contains(ns.substring(with: NSRange(location: line.start + offset - 1, length: 1)))
                let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset - 1)
                    : NSRange(location: line.start + offset, length: 0)

                // The caret moves there first (a click or arrow keys).
                let caret = deleting ? NSMaxRange(range) : range.location
                let movedRaw = raw(presentation.source, caret)
                if movedRaw != presentation.rawBlock {
                    moveAttempts += 1
                    var outcome: RenderSpliceDecline?
                    var splice: RenderPresentation.Splice?
                    let elapsed = clock.measure {
                        do throws(RenderSpliceDecline) { splice = try presentation.setRawBlock(movedRaw, renderer: renderer) } catch { outcome = error }
                    }
                    if let splice { moves.append(Self.ms(elapsed)); apply(splice) } else {
                        declines[outcome!, default: 0] += 1
                        full(presentation.source, movedRaw)
                    }
                }

                // Then the keystroke.
                attempts += 1
                let key = deleting ? "" : random.element(WindowSpliceCorpus.keys)
                var newSource = ""
                copies.append(Self.ms(clock.measure { newSource = (presentation.source as NSString).replacingCharacters(in: range, with: key) }))
                let newCaret = range.location + (key as NSString).length
                let newRaw = raw(newSource, newCaret)
                var outcome: RenderSpliceDecline?
                var splice: RenderPresentation.Splice?
                let elapsed = clock.measure {
                    do throws(RenderSpliceDecline) {
                        splice = try presentation.edit(range, replacement: key, newSource: newSource, rawBlock: newRaw, renderer: renderer)
                    } catch {
                        outcome = error
                    }
                }
                if let splice { keystrokes.append(Self.ms(elapsed)); apply(splice) } else {
                    declines[outcome!, default: 0] += 1
                    full(newSource, newRaw)
                }
            }
            func percentile(_ values: [Double], _ p: Double) -> Double {
                let sorted = values.sorted()
                return sorted.isEmpty ? .nan : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
            }
            print(String(format: "Render %@: keystrokes %d of %d spliced, p50 %.2f ms, p95 %.2f ms, max %.2f ms; caret moves %d of %d spliced, p50 %.2f ms, p95 %.2f ms, max %.2f ms; applying to a plain attributed string p50 %.2f ms; new-source copy p50 %.2f ms; declines %@",
                         region, keystrokes.count, attempts, percentile(keystrokes, 0.5), percentile(keystrokes, 0.95), keystrokes.max() ?? .nan,
                         moves.count, moveAttempts, percentile(moves, 0.5), percentile(moves, 0.95), moves.max() ?? .nan,
                         percentile(applies, 0.5), percentile(copies, 0.5), String(describing: declines)))
        }
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
#endif
