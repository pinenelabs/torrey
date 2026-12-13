//
//  HighlightSpliceTimingTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Opt-in timing of Highlight and Text window splices on the fixture, without
/// TextKit: `HighlightPresentation.edit` (rules, fact-check reparse, window
/// tokenize and style, state update) per prose keystroke, at the top, middle
/// and end of the document, beside the full pass it replaces.
///
///     TORREY_HIGHLIGHT_TIMING=1 swift test -c release -Xswiftc -enable-testing \
///         --filter HighlightSpliceTimingTests
///
/// `TORREY_HIGHLIGHT_TIMING_SCALE` sets the fixture scale (default 1.0, 2 MB).
@MainActor final class HighlightSpliceTimingTests: XCTestCase {
    func testWindowSpliceTiming() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["TORREY_HIGHLIGHT_TIMING"] == "1", "Set TORREY_HIGHLIGHT_TIMING=1 (release) to time window splices.")
        let scale = Double(environment["TORREY_HIGHLIGHT_TIMING_SCALE"] ?? "") ?? 1.0
        let source = LargeMarkdownFixture.document(scale: scale)
        let tokenizer = HighlightTokenizer()
        let styler = HighlightStyler()
        let clock = ContinuousClock()

        var parsed: MarkdownImageParser.ParsedSource!
        var lineCrossings: [NSRange] = []
        var tokens: [Token] = []
        let tokenize = clock.measure {
            parsed = MarkdownImageParser.ParsedSource(source)
            tokens = tokenizer.tokens(in: source, parsed: parsed, lineCrossings: &lineCrossings)
        }
        var built: (presentation: HighlightPresentation, tokens: [Token])!
        let facts = clock.measure {
            built = (HighlightPresentation(source: source, tokens: tokens, parsed: parsed, lineCrossings: lineCrossings), tokens)
        }
        let style = clock.measure {
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                styler.apply(built.tokens, to: NSMutableAttributedString(string: source), largerHeadings: false)
            }
        }
        print(String(format: "Full pass at %.2f MB (no TextKit): parse + tokenize %.1f ms, style %.1f ms; building the presentation %.1f ms",
                     Double((source as NSString).length) / 1e6, Self.ms(tokenize), Self.ms(style), Self.ms(facts)))

        let base = HighlightSettings(textMode: true).baseAttributes
        for (name, styling) in [("Highlight", HighlightPresentation.Styling.highlight(largerHeadings: false)),
                                ("Text", .text(baseAttributes: base))] {
            var presentation = built.presentation
            var random = WindowRandom(seed: 0x71AE)
            for (region, bounds) in [("top", 0.0..<0.1), ("middle", 0.45..<0.55), ("end", 0.9..<1.0)] {
                var splices: [Double] = [], copies: [Double] = []
                var declines: [MarkdownSpliceDecline: Int] = [:]
                var attempts = 0
                while attempts < 200 {
                    let ns = presentation.source as NSString
                    let target = Int(Double(ns.length) * Double.random(in: bounds, using: &random))
                    let line = MarkdownSegments.line(containing: min(target, ns.length - 1), in: ns)
                    guard !MarkdownSegments.isBlank(line, in: ns),
                          !presentation.codeBlockRanges.contains(where: { NSIntersectionRange($0, line.range).length > 0 }) else { continue }
                    attempts += 1
                    let offset = random.int(0...(line.contentsEnd - line.start))
                    let deleting = offset > 0 && random.chance(25)
                    let range = deleting ? ns.rangeOfComposedCharacterSequence(at: line.start + offset - 1)
                        : NSRange(location: line.start + offset, length: 0)
                    let key = deleting ? "" : random.element(WindowSpliceCorpus.keys)
                    var newSource = ""
                    copies.append(Self.ms(clock.measure { newSource = ns.replacingCharacters(in: range, with: key) }))
                    var outcome: MarkdownSpliceDecline?
                    let elapsed = clock.measure {
                        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                            do throws(MarkdownSpliceDecline) {
                                _ = try presentation.edit(range, replacement: key, newSource: newSource, styling: styling,
                                                          styler: styler, tokenizer: tokenizer)
                            } catch {
                                outcome = error
                            }
                        }
                    }
                    if let outcome {
                        declines[outcome, default: 0] += 1
                        // A decline means a full pass: rebuild the state for the new source.
                        presentation = HighlightPresentation.tokenizing(newSource, with: tokenizer).presentation
                    } else {
                        splices.append(Self.ms(elapsed))
                    }
                }
                splices.sort()
                copies.sort()
                func percentile(_ values: [Double], _ p: Double) -> Double {
                    values.isEmpty ? .nan : values[min(values.count - 1, Int(Double(values.count) * p))]
                }
                print(String(format: "%@ %@: %d of %d spliced; splice p50 %.2f ms, p95 %.2f ms, max %.2f ms; new-source copy p50 %.2f ms; declines %@",
                             name, region, splices.count, attempts, percentile(splices, 0.5), percentile(splices, 0.95),
                             splices.last ?? .nan, percentile(copies, 0.5), String(describing: declines)))
            }
        }
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}

extension WindowRandom: RandomNumberGenerator {}
#endif
