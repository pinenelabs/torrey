import Foundation

/// Deterministic, mixed-content Markdown for performance and regression tests.
/// A copy of `TorreyEditorTests/LargeMarkdownFixture.swift` (test targets cannot
/// share sources); keep the two generators identical so sizes and timings
/// line up across both suites.
///
/// At scale 1 the document is about 2 MB (2,000,000 UTF-16 units, all ASCII)
/// with roughly 20k Lists rows: ATX headings H1–H3, `-`/`*`/`1.` lists with
/// nesting, `- [ ]`/`- [x]` to-dos, hard-wrapped paragraphs with bold, italic,
/// code, and links, plus occasional blockquotes and fenced code blocks.
/// The same seed and length always produce the same text.
enum LargeMarkdownFixture {
    static let fullSizeLength = 2_000_000

    static func document(scale: Double, seed: UInt64 = 0x5EED_1157) -> String {
        document(targetLength: Int(Double(fullSizeLength) * scale), seed: seed)
    }

    static func document(targetLength: Int, seed: UInt64 = 0x5EED_1157) -> String {
        var builder = Builder(seed: seed, targetLength: targetLength)
        builder.build()
        return builder.output
    }

    /// SplitMix64: tiny, fast, and stable across platforms and Swift versions.
    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int {
            range.lowerBound + Int(next() % UInt64(range.count))
        }
        mutating func chance(_ percent: Int) -> Bool { int(0...99) < percent }
    }

    private struct Builder {
        private static let words = [
            "alpha", "garden", "river", "notes", "plan", "draft", "review", "budget", "meeting", "travel",
            "kitchen", "project", "summer", "window", "update", "design", "market", "letter", "orbit", "lantern",
            "quiet", "rapid", "simple", "native", "layout", "render", "cursor", "sample", "fixture", "harbor",
            "meadow", "signal", "copper", "velvet", "almond", "basket", "candle", "dinner", "engine", "forest"
        ]

        var rng: SplitMix64
        let targetLength: Int
        private(set) var output = ""
        private var length = 0
        private var section = 0

        init(seed: UInt64, targetLength: Int) {
            rng = SplitMix64(state: seed)
            self.targetLength = targetLength
            output.reserveCapacity(targetLength + 4096)
        }

        mutating func build() {
            while length < targetLength {
                appendSection()
            }
        }

        private mutating func append(_ text: String) {
            output += text
            length += text.utf16.count
        }

        private mutating func word() -> String { Self.words[rng.int(0...(Self.words.count - 1))] }

        /// One line of prose with occasional inline Markdown.
        private mutating func sentence(words count: ClosedRange<Int>) -> String {
            var parts: [String] = []
            for _ in 0..<rng.int(count) {
                let w = word()
                switch rng.int(0...99) {
                case 0..<5: parts.append("**\(w) \(word())**")
                case 5..<10: parts.append("*\(w)*")
                case 10..<13: parts.append("`\(w)()`")
                case 13..<16: parts.append("[\(w)](https://example.com/\(w))")
                default: parts.append(w)
                }
            }
            var line = parts.joined(separator: " ")
            line.replaceSubrange(line.startIndex...line.startIndex, with: line.prefix(1).uppercased())
            return line + "."
        }

        private mutating func appendSection() {
            defer { section += 1 }
            let level = section % 12 == 0 ? 1 : (rng.chance(60) ? 2 : 3)
            append(String(repeating: "#", count: level) + " " + sentence(words: 2...5) + "\n\n")
            for _ in 0..<rng.int(3...8) {
                switch rng.int(0...99) {
                case 0..<34: appendParagraph()
                case 34..<54: appendBullets()
                case 54..<66: appendNumbered()
                case 66..<84: appendToDos()
                case 84..<94: appendQuote()
                default: appendCode()
                }
                append("\n")
            }
        }

        /// Hard-wrapped prose: soft line breaks inside one paragraph row.
        private mutating func appendParagraph() {
            for _ in 0..<rng.int(1...3) {
                append(sentence(words: 10...18) + "\n")
            }
        }

        private mutating func appendBullets() {
            let marker = rng.chance(70) ? "-" : "*"
            for _ in 0..<rng.int(2...6) {
                append("\(marker) \(sentence(words: 5...13))\n")
                if rng.chance(30) {
                    for _ in 0..<rng.int(1...2) { append("  \(marker) \(sentence(words: 4...10))\n") }
                }
            }
        }

        private mutating func appendNumbered() {
            for number in 1...rng.int(2...6) {
                append("\(number). \(sentence(words: 5...13))\n")
                if rng.chance(25) { append("   - \(sentence(words: 4...10))\n") }
            }
        }

        private mutating func appendToDos() {
            for _ in 0..<rng.int(2...6) {
                append("- [\(rng.chance(35) ? "x" : " ")] \(sentence(words: 4...12))\n")
                if rng.chance(15) { append("  - [ ] \(sentence(words: 3...9))\n") }
            }
        }

        private mutating func appendQuote() {
            for _ in 0..<rng.int(1...2) {
                append("> \(sentence(words: 8...16))\n")
            }
        }

        private mutating func appendCode() {
            append("```swift\n")
            for index in 0..<rng.int(3...6) {
                append("let \(word())\(index) = \(word())(\(rng.int(0...999)))\n")
            }
            append("```\n")
        }
    }
}
