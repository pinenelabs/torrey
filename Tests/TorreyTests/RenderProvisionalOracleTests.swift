//
//  RenderProvisionalOracleTests.swift
//  TorreyTests
//

#if os(macOS)
import AppKit
import XCTest
@testable import Torrey

/// Provisional Render splices (`RenderPresentation.spliceProvisionally`) keep
/// the state consistent with the text it shows, and installing a full render
/// over it where `RenderInstall.differingRanges` says the two differ leaves
/// exactly the full render's text.
///
/// Every step changes a `RenderProvisionalModel` simulating edits to a
/// large document: an exact splice when the presentation takes the change,
/// otherwise a provisional one. After each provisional step the state's map,
/// display length, raw block, task items and decorations are checked against
/// the text shown; every few steps (and at the end) a full render is
/// installed, sometimes with caret moves made after its request (their
/// windows join the install), and the result is compared with the full render.
@MainActor final class RenderProvisionalOracleTests: XCTestCase {
    private var exhaustive: Bool { ProcessInfo.processInfo.environment["TORREY_RENDER_ORACLE"] == "1" }

    override func invokeTest() {
        RenderSettings.registerVulfMonoIfAvailable()
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { super.invokeTest() }
    }

    func testRandomProvisionalStepsInstallTheFullRender() {
        var random = WindowRandom(seed: 0x9A0F_0001)
        let documents = exhaustive ? 120 : 24
        var stats = RenderProvisionalModel.Stats()
        for document in 0..<documents {
            let settings = RenderSettings(showsRawBlock: document % 5 != 4, imagesEnabled: document % 3 == 1,
                                          allowsLineStructureChanges: true)
            let source: String
            switch document % 4 {
            case 0: source = LargeMarkdownFixture.document(scale: 0.003, seed: UInt64(document))
            case 1: source = WindowSpliceCorpus.randomDocument(using: &random)
            case 2: source = RenderSpliceCorpus.all.shuffledPrefix(6, using: &random).joined(separator: "\n\n")
            default: source = WindowSpliceCorpus.proseDocument(using: &random) + "\n\n```\ncode\n\nmore\n```\n\n- [ ] task\n\n" + random.element(RenderSpliceCorpus.render)
            }
            var model = RenderProvisionalModel(source, settings: settings, caret: random.int(0...(source as NSString).length))
            for step in 0..<(exhaustive ? 60 : 24) {
                let description = model.randomStep(using: &random)
                // (Exact states are the window oracle's; some full renders' maps disagree with their text.)
                if model.presentation.isProvisional, let issue = model.inconsistency() {
                    XCTFail("document \(document) step \(step) \(description): \(issue)\nsource: \(WindowSpliceCorpus.escaped(model.source).prefix(600))")
                    return
                }
                if model.presentation.isProvisional, random.chance(30) {
                    if let issue = model.install(movingCaretAfterRequest: random.chance(30) ? random.int(0...(model.source as NSString).length) : nil) {
                        XCTFail("document \(document) step \(step) \(description) install: \(issue)\nsource: \(WindowSpliceCorpus.escaped(model.source).prefix(600))")
                        return
                    }
                }
            }
            if model.presentation.isProvisional, let issue = model.install(movingCaretAfterRequest: nil) {
                XCTFail("document \(document) final install: \(issue)")
                return
            }
            stats.add(model.stats)
        }
        print("Render provisional model: \(stats)")
        XCTAssertGreaterThan(stats.provisional, 100, "\(stats)")
        XCTAssertGreaterThan(stats.installs, 30, "\(stats)")
        XCTAssertGreaterThan(stats.partialInstalls, stats.installs / 2, "most installs replace little: \(stats)")
        XCTAssertEqual(stats.failures, 0, "provisional splices that could not apply: \(stats)")
    }

    /// Keys that decline on a document: a bracket, a fence, a character the
    /// fonts lack, Return on a fence line, `)` deleted from a link; each
    /// shows provisionally, and the install is local except where the
    /// change reaches far (a fence opened in prose).
    func testDeclinedKeysShowProvisionally() {
        let base = LargeMarkdownFixture.document(scale: 0.004, seed: 7)
        let source = "Para [link](dest) here and `code`.\n\n```\nlet x = 1\n\nlet y = 2\n```\n\n- [ ] task one\n- [x] task two\n\n" + base
        let ns = source as NSString
        let prose = ns.range(of: "here and").location
        let fence = NSMaxRange(ns.range(of: "```\nlet x"))
        let paren = ns.range(of: "dest)").location + 4
        let task = NSMaxRange(ns.range(of: "task one"))
        let cases: [(String, NSRange, String)] = [
            ("bracket", NSRange(location: prose, length: 0), "["),
            ("fence", NSRange(location: prose, length: 0), "```"),
            ("cjk", NSRange(location: prose, length: 0), "日本"),
            ("emoji", NSRange(location: prose, length: 0), "🌱"),
            ("fence return", NSRange(location: fence - 4, length: 0), "\n"),
            ("code typing", NSRange(location: fence + 3, length: 0), "z"),
            ("paren", NSRange(location: paren, length: 1), ""),
            ("task continuation", NSRange(location: task, length: 0), "\n- [ ] "),
            ("variation selector", NSRange(location: prose, length: 0), "☐\u{FE0E}"),
        ]
        for settings in [RenderSettings(allowsLineStructureChanges: true), RenderSettings(imagesEnabled: true, allowsLineStructureChanges: true)] {
            for (name, range, text) in cases {
                var model = RenderProvisionalModel(source, settings: settings, caret: range.location)
                model.edit(range, text)
                XCTAssertTrue(model.presentation.isProvisional, "\(name): provisional")
                if let issue = model.inconsistency() { XCTFail("\(name): \(issue)"); continue }
                // Type on, then move the caret into a hazard window and back.
                model.edit(NSRange(location: range.location + (text as NSString).length, length: 0), "q")
                model.moveCaret(to: fence + 2)
                model.moveCaret(to: range.location)
                if let issue = model.inconsistency() { XCTFail("\(name) after more steps: \(issue)"); continue }
                if let issue = model.install(movingCaretAfterRequest: nil) { XCTFail("\(name) install: \(issue)"); continue }
                if name != "fence" {
                    XCTAssertLessThan(model.lastInstallSourceLength, ns.length / 3, "\(name): local install")
                }
            }
        }
    }
}

extension Array {
    func shuffledPrefix(_ count: Int, using random: inout WindowRandom) -> [Element] {
        var items = self
        for index in items.indices.reversed() where index > 0 { items.swapAt(index, random.int(0...index)) }
        return Array(items.prefix(count))
    }
}

/// A large-document Render display and its presentation: exact splices when
/// they apply, provisional ones otherwise, and installs of full renders.
@MainActor struct RenderProvisionalModel {
    struct Stats: CustomStringConvertible {
        var exact = 0, provisional = 0, failures = 0, brokenMaps = 0, installs = 0, partialInstalls = 0, installedLength = 0
        mutating func add(_ other: Stats) {
            exact += other.exact; provisional += other.provisional; failures += other.failures; brokenMaps += other.brokenMaps
            installs += other.installs; partialInstalls += other.partialInstalls; installedLength += other.installedLength
        }
        var description: String {
            "exact \(exact), provisional \(provisional), failures \(failures), full renders whose map misses its text \(brokenMaps), installs \(installs) (\(partialInstalls) partial, \(installedLength) source units)"
        }
    }

    private(set) var presentation: RenderPresentation
    private(set) var display: NSMutableAttributedString
    private(set) var caret: Int
    let settings: RenderSettings
    let renderer: MarkdownRenderer
    private(set) var stats = Stats()
    private(set) var lastInstallSourceLength = 0
    /// Whether the last full render was authoritative: one that is not may
    /// carry overlapping strips, whose map is not monotone where they overlap.
    private var fullWasAuthoritative = true
    var source: String { presentation.source }

    init(_ source: String, settings: RenderSettings, caret: Int) {
        self.settings = settings
        renderer = settings.makeRenderer()
        self.caret = min(caret, (source as NSString).length)
        (presentation, display) = RenderSpliceModel.full(source, raw: RenderSpliceModel.rawBlock(in: source, at: self.caret, settings: settings),
                                                         settings: settings, renderer: renderer)
        fullWasAuthoritative = presentation.isAuthoritative
    }

    private mutating func apply(_ splice: RenderPresentation.Splice) {
        for edit in splice.storageEdits { display.replaceCharacters(in: edit.range, with: edit.replacement) }
    }

    private mutating func full(_ source: String, raw: NSRange?) {
        // A map that does not end with its text (a renderer bug) declines every provisional splice.
        if presentation.map.renderedPosition(fromSource: (presentation.source as NSString).length) != display.length {
            stats.brokenMaps += 1
        } else {
            stats.failures += 1
        }
        (presentation, display) = RenderSpliceModel.full(source, raw: raw, settings: settings, renderer: renderer)
        fullWasAuthoritative = presentation.isAuthoritative
    }

    mutating func edit(_ range: NSRange, _ replacement: String, movingCaret: Bool = true) {
        let newSource = (source as NSString).replacingCharacters(in: range, with: replacement)
        let delta = (replacement as NSString).length - range.length
        caret = movingCaret ? range.location + (replacement as NSString).length
            : (caret >= NSMaxRange(range) ? caret + delta : min(caret, range.location))
        let raw = RenderSpliceModel.rawBlock(in: newSource, at: caret, settings: settings)
        if let splice = try? presentation.edit(range, replacement: replacement, newSource: newSource, rawBlock: raw,
                                               renderer: renderer, imageRendering: settings.imageRendering) {
            apply(splice)
            stats.exact += 1
        } else if let splice = presentation.spliceProvisionally((range, replacement), newSource: newSource, rawBlock: raw,
                                                                 renderer: renderer, imageRendering: settings.imageRendering) {
            apply(splice)
            stats.provisional += 1
        } else {
            full(newSource, raw: raw)
        }
    }

    @discardableResult
    mutating func moveCaret(to location: Int) -> [NSRange] {
        caret = min(max(0, location), (source as NSString).length)
        let raw = RenderSpliceModel.rawBlock(in: source, at: caret, settings: settings)
        guard raw != presentation.rawBlock else { return [] }
        if let splice = try? presentation.setRawBlock(raw, renderer: renderer, imageRendering: settings.imageRendering) {
            apply(splice)
            stats.exact += 1
            return splice.storageEdits.map(\.window)
        } else if let splice = presentation.spliceProvisionally(nil, newSource: source, rawBlock: raw, renderer: renderer,
                                                                 imageRendering: settings.imageRendering) {
            apply(splice)
            stats.provisional += 1
            return splice.storageEdits.map(\.window)
        } else {
            full(source, raw: raw)
            return []
        }
    }

    /// A random edit (syntax half the time, line breaks too) or caret move.
    mutating func randomStep(using random: inout WindowRandom) -> String {
        let ns = source as NSString
        if ns.length == 0 || random.chance(25) {
            let target = random.chance(60) ? min(ns.length, max(0, caret + random.int(-300...300))) : random.int(0...ns.length)
            moveCaret(to: target)
            return "caret → \(target)"
        }
        var location = random.chance(70) ? random.int(0...ns.length) : MarkdownSegments.line(containing: random.int(0...ns.length), in: ns).contentsEnd
        if location < ns.length { location = ns.rangeOfComposedCharacterSequence(at: location).location }
        let texts = WindowSpliceCorpus.syntax + ["日", "🌱", "☐\u{FE0E}", "\n- [ ] ", "```\n", "![p](a.png)", "[l](u)", "\n\n", "x"]
        let text = random.chance(50) ? random.element(WindowSpliceCorpus.inert) : random.element(texts)
        var length = random.chance(30) ? random.int(0...min(6, ns.length - location)) : 0
        if length > 0 { length = NSMaxRange(ns.rangeOfComposedCharacterSequences(for: NSRange(location: location, length: length))) - location }
        let replacement = length > 0 && random.chance(40) ? "" : text
        let range = NSRange(location: location, length: length)
        let moving = random.chance(80)
        if moving { moveCaret(to: NSMaxRange(range)) }
        edit(range, replacement, movingCaret: moving || random.chance(50))
        return "\(range) → \(replacement.debugDescription)"
    }

    /// The first way the state does not describe the text shown, or nil.
    func inconsistency() -> String? {
        let ns = source as NSString
        let shown = display.string as NSString
        let map = presentation.map
        if presentation.displayLength != display.length { return "display length \(presentation.displayLength) vs \(display.length)" }
        if map.renderedPosition(fromSource: ns.length) != display.length { return "map end \(map.renderedPosition(fromSource: ns.length)) vs \(display.length)" }
        if let raw = presentation.rawBlock {
            let start = presentation.rawBlockRenderedStart
            guard NSMaxRange(raw) <= ns.length, start + raw.length <= shown.length else { return "raw block out of bounds" }
            if presentation.rawBlockRenderedStart != map.renderedPosition(fromSource: raw.location) { return "raw block start" }
            if shown.substring(with: NSRange(location: start, length: raw.length)) != ns.substring(with: raw) {
                return "raw block text \(shown.substring(with: NSRange(location: start, length: raw.length)).debugDescription) vs \(ns.substring(with: raw).debugDescription)"
            }
        }
        if presentation.rawBlock != RenderSpliceModel.rawBlock(in: source, at: caret, settings: settings) { return "raw block is not the caret's" }
        var previous = -1
        for item in presentation.taskItems {
            guard NSMaxRange(item.checkboxRange) <= shown.length, NSMaxRange(item.originalRange) <= ns.length,
                  item.originalRange.location > previous else { return "task item \(item)" }
            previous = item.originalRange.location
            if item.checkboxRange.length > 0, display.attribute(.attachment, at: item.checkboxRange.location, effectiveRange: nil) == nil {
                return "task item \(item) shows no checkbox"
            }
        }
        for range in presentation.codeBlockRanges + presentation.tableLayouts.map(\.fullRange) + presentation.blockquoteBars.map(\.range)
            where NSMaxRange(range) > shown.length { return "decoration \(range) past the text" }
        for image in presentation.images {
            guard NSMaxRange(image.range) <= shown.length, NSMaxRange(image.reference.sourceRange) <= ns.length else { return "image \(image.range)" }
            if image.rendering == .placeholder, shown.character(at: image.range.location) != 0xFFFC { return "placeholder \(image.range)" }
        }
        // Every source position maps into the text, monotonically (sampled).
        guard fullWasAuthoritative else { return nil }
        var last = 0
        for position in stride(from: 0, through: ns.length, by: max(1, ns.length / 500)) {
            let rendered = map.renderedPosition(fromSource: position)
            guard rendered >= last, rendered <= shown.length else { return "map not monotone at \(position)" }
            last = rendered
        }
        return nil
    }

    /// Installs a full render of the current source as the editor does:
    /// requested now (its raw block the caret's), with `movingCaretAfterRequest`
    /// moving the caret after the request (its windows join the install, then
    /// a raw-block splice follows). Returns the first difference from a full render.
    mutating func install(movingCaretAfterRequest move: Int?) -> String? {
        let ns = source as NSString
        let requestShown = NSAttributedString(attributedString: display)
        let requestMap = presentation.map
        let requestRaw = presentation.rawBlock
        let (full, result) = RenderPresentation.rendering(source, rawBlock: requestRaw, blockImages: settings.imagesEnabled,
                                                          renderer: renderer, imageRendering: settings.imageRendering)
        var windows: [NSRange] = []
        if let move { windows = moveCaret(to: move) }
        var ranges = RenderInstall.differingRanges(source: ns, shown: requestShown, shownMap: requestMap,
                                                   full: result.attributedString, fullMap: full.map)
            .map { RenderInstall.merged($0 + windows.map { RenderInstall.boundaries(around: $0, in: ns) }) }
            ?? [NSRange(location: 0, length: ns.length)]
        if ranges == [NSRange(location: 0, length: ns.length)] || presentation.map.renderedPosition(fromSource: ns.length) != display.length {
            // Everything (a map that does not partition its text).
            ranges = [NSRange(location: 0, length: ns.length)]
            display.setAttributedString(result.attributedString)
        } else {
            for range in ranges.reversed() {
                let shownRange = presentation.map.renderedRange(fromSource: range)
                let fullRange = full.map.renderedRange(fromSource: range)
                display.replaceCharacters(in: shownRange, with: result.attributedString.attributedSubstring(from: fullRange))
            }
        }
        let installed = ranges.reduce(0) { $0 + $1.length }
        lastInstallSourceLength = installed
        stats.installs += 1
        stats.installedLength += installed
        if installed < ns.length / 2 { stats.partialInstalls += 1 }
        if let difference = RenderPresentation.difference(display, result.attributedString) { return "installed text: \(difference)" }
        presentation = full
        presentation.allowsLineStructureChanges = settings.allowsLineStructureChanges
        fullWasAuthoritative = presentation.isAuthoritative
        if move != nil {
            // The caret moved while it rendered: its raw block now.
            moveCaret(to: caret)
            if presentation.isProvisional { return nil }
            let (expected, expectedDisplay) = RenderSpliceModel.full(source, raw: RenderSpliceModel.rawBlock(in: source, at: caret, settings: settings),
                                                                     settings: settings, renderer: renderer)
            if let difference = RenderPresentation.difference(display, expectedDisplay) { return "after the raw-block move: \(difference)" }
            return RenderPresentation.difference(presentation, from: expected)
        }
        return nil
    }
}
#endif
