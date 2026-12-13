//
//  HighlightStylerTimeBoundTests.swift
//  TorreyTests
//
//  A coarse time bound that a return to writing tokens into the string kind
//  after kind would exceed. It is generous for slow (debug, busy) machines
//  and times only the styling, not tokenizing.
//

import XCTest
@testable import Torrey

final class HighlightStylerTimeBoundTests: XCTestCase {

    private func seconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// 40,000 list lines with five inline spans each (~1.9 MB, 240,000
    /// tokens grouped by kind, as the tokenizer emits them). Writing each
    /// token straight into the string, kind after kind, split runs in the
    /// middle of the run array and looked up a font for every token: about
    /// 7 s in a debug build. Logged and written front to back with fonts made
    /// once: about 0.8 s.
    func testStylingStaysLinear() {
        let tokens = Self.manyLineTokens(lines: 40_000)
        XCTAssertEqual(tokens.count, 240_000)
        let string = NSMutableAttributedString(string: Self.manyLines(40_000))
        let elapsed = seconds { HighlightStyler().apply(tokens, to: string, varyFontSizes: true) }
        XCTAssertLessThan(elapsed, 3, "styling 1.9 MB took \(elapsed) s")
    }

    static let line = "- item **bold** `code` [link](u) *em* ~~gone~~"

    static func manyLines(_ count: Int) -> String {
        Array(repeating: line, count: count).joined(separator: "\n")
    }

    /// The tokens of `manyLines(lines)`: one line's tokens, each repeated on
    /// every line, so kinds stay grouped. Tokenizing takes seconds in debug.
    static func manyLineTokens(lines: Int) -> [Token] {
        let stride = (line as NSString).length + 1
        return HighlightTokenizer().tokens(in: line).flatMap { token in
            (0..<lines).map { Token(range: NSRange(location: token.range.location + $0 * stride, length: token.range.length),
                                    kind: token.kind, prefixLength: token.prefixLength, nestingLevel: token.nestingLevel) }
        }
    }
}
