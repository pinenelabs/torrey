//
//  WindowSpliceTestSupport.swift
//  TorreyTests
//
//  Corpora and random inputs for the window-splice oracles. The Lists corpus
//  and generator are copies of `TorreyEditorTests/ListsSpliceOracleTests.swift`
//  (test targets cannot share sources).
//

import Foundation

/// SplitMix64, so randomised cases are reproducible.
struct WindowRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func chance(_ percent: Int) -> Bool { int(0...99) < percent }
    mutating func element<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }
}

enum WindowSpliceCorpus {
    /// Mostly inert typing, as `SpliceModel.randomStep` uses.
    static let inert = ["a", "x", "Q", "7", " ", ".", ",", ";", ":", "'", "\"", "?", "!", "-", "*", "_", "~", "#", "&",
                        "(", ")", "é", "🌱", "e\u{301}", "ab cd", "**", "__", "~~", "=", "+", "..."]
    /// Syntax that can change how other lines parse.
    static let syntax = ["`", "[", "]", "](", "\n", "|", ">", "<", "\\", "\t", "\n\n", "- ", "# ", "```", "![", "]:"]
    /// Prose keystrokes.
    static let keys = ["a", "Z", "7", " ", ".", ",", ";", ":", "'", "\"", "?", "!", "-", "&", "e", "s", "t"]

    /// The Lists hazard corpus.
    static let lists: [String] = [
        "Para\n\n  ```\ncode\n  ```\n\nAfter",
        "Para\n\n```\nunclosed\n\nMore text\n\n- item",
        "````\n```\n````\n\nText after",
        "~~~ swift\nlet a = 1\n~~~\n\n- item `x`",
        "- a | b\n|---|---|\n| 1 | 2 |\n\nText",
        "Title\n===\n\nPara\nmore\n===\n\nEnd",
        "Sub\n---\n\nPara",
        "#\n\nText after\n\n##\nfoo",
        "# Title #\n\nPara",
        "## x ##\n\n\nnext",
        "- [ ]\n- [x] done\n- [ ] \n\nPara",
        "[a\n\nb](c) tail\n\nNext",
        "![alt][ref]\n\n[ref]: img.png\n\nText",
        "Para ![x](y.png) text\n\nNext",
        "See [a](b) and (paren) text.\n\nNext (open\n\nclose) here",
        "Link [a](b c\n\nd) e",
        "<div>\nhtml\n</div>\n\nText <b>bold</b> end\n\n<!--\ncomment\n\nstill\n-->\n\nAfter",
        "- item `code`\n    - nested `x`\n\t- tab `y`\n\n    indented code\n\nPara",
        "Use `a` and ``b ` c`` ok\n\n- `x()` and `y()`",
        "Line one\\\nline two\n\nPara\\\n\n- item\\\n- next",
        "Two spaces  \nbreak\n\nPara",
        "---\ntitle: x\n---\n\nBody text\n\n- a",
        "+++\nkey = 1\n+++\n\nBody",
        "---\nunclosed\n\nText\n\n- b",
        "---\ntitle: x\n...\n\nBody",
        "Line\r\nnext\r\n\r\n- a\r\n- b",
        "a\u{2028}b\n\nc\u{2029}d",
        "Emoji 🌱 text\n\n- e\u{301} cafe\n\n> 👍🏽 quote",
        "x\u{85}y\n\nz",
        "",
        "Para\n\n- last item",
        "> quote\n> more\nlazy\n\n> > nested\n\nPara",
        "A **bold** and *it* and ~~gone~~ and ***both***.\n\n_under_ __score__",
        "Visit https://example.com/a now or www.example.org.\n\n<https://x.com> and <me@x.com>",
        "1. one\n2) two\n   continued\n10. ten\n\n- [x] done\n- [X] Done\n* [ ] todo",
        "# H1\n## H2 ##\n###### H6\n####### seven\n\nText",
        "Para\n2. not a list\n\nNext",
        "- a\n\n      code in item\n\n- b",
        "First\n\n- [ ] **Task** 🌱\n\nLast",
        "# Heading\n\n- [ ] Task\n- Item\n\nA **bold** paragraph.",
        "# Heading\n\nA long **paragraph** that can wrap in a narrow window.\nIts second line stays in the same row.\n\n- Bullet\n23) Numbered\n- [ ] Task\n\n```swift\nlet a = 1\nlet b = 2\n```",
        "- [ ] Task\n\nA paragraph\nwith a second line.\n\nLast",
        "# Heading\n\n12. [ ] Task\n\nLast",
    ]

    /// Segment-boundary edge cases that Highlight and Text can meet: headings,
    /// tables, quotes, multi-line spans, hard breaks, frontmatter, line
    /// separators, rules, indented code and images.
    static let design: [String] = [
        "Para\n\n# Heading first in a segment\n\nText\n\n## Another\nwith a line",
        "# Top heading\n\nBody",
        "| a | b |\n|---|---|\n| 1 | 2 |\n\nText after the table\n\n| c |\n| --- |\n| 3 |",
        "> a\n>\n> > b\n>> c\n> \n\nText\n\n>\n> bare",
        "Para `code\nspan` end\n\nNext `x` here",
        "Line\\\nnext\n\nTwo  \nbreak\n\nEnd\\",
        "#\n\nfoo\n\n- [ ]\n\n  x\n\n[a\n\nb](c) d",
        "---\ntitle: closed\n---\n\nBody\n\n---\n\nMore",
        "---\nopen frontmatter\n\nBody\n\nMore",
        "a\r\nb\r\n\r\nc\r\n\r\nd",
        "a\u{2028}b\u{2028}\u{2028}c\n\nd\u{2028}\n\ne",
        "*****\n\n***bold* text**\n\n- * * *",
        "# [a](b) title\n\nText [c](d) and ## not\n\n## [e](f)",
        "- a\n\n      code *x*\n\nPara",
        "![a](b.png)\n\nText ![c](d) more\n\n[ref]: x\n\n![e][ref]\n\nTail",
        "# T\n\n#\n\nfoo\n\n# U #\n\nbar\n\nPara\n\n#x\n\nmore\n\n##\n",
        "Text with <b>html</b> and <!-- c --> here\n\n<div>\nblock\n</div>\n\nAfter",
        "Para one\n\n\n\nPara two\n   \n\t\nPara three",
        "\u{0C}form feed\n\n\u{0C}\n\nText\u{0B}vt",
        "# para\n[foo]: /url\n\n![x][foo] and ![y] and [foo]\n\n[bar]: /b\n\nText ![z][bar]",
    ]

    /// Emoji, CJK, combining marks next to syntax, variation selectors,
    /// characters the base fonts lack, right-to-left text.
    static let unicode: [String] = [
        "👨‍👩‍👧 family **bold** text\n\n👍🏽 skin *tone* 👍🏿\n\n- 🏳️‍🌈 flag",
        "日本語の**テキスト**と`コード`\n\n中文 *斜体* 文本\n\n# 見出し",
        "**e**\u{301} cafe\u{301}\n\n*a*\u{308} and `b`\u{301}\n\n> e\u{301}\u{302} quote",
        "☐\u{FE0E} box and ★\u{FE0E} star\n\nPlain text after\n\n- [ ] ☐\u{FE0E}",
        "❤\u{FE0F} heart **❤\u{FE0F}**\n\n✔\u{FE0F} done\n\nText",
        "Arrows → and ★ and ∑ and ⌘\n\n**→** bold *∑*\n\n# ★ heading",
        "שלום **עולם** text\n\nمرحبا *بالعالم*\n\n- עברית",
        "Mixed 🌱 e\u{301} 日本 → ☐\u{FE0E}\n\nNext\u{FE0F} para",
    ]

    static var all: [String] { lists + design + unicode + FenceCorpus.all }

    /// Lines assembled from fragments that exercise row kinds and inline syntax.
    static func randomDocument(using random: inout WindowRandom) -> String {
        if random.chance(15) { return random.element(FenceCorpus.all) }
        let starts = ["", "", " ", "  ", "    ", "\t", "# ", "## ", "#", "- ", "* ", "1. ", "2) ", "- [ ] ", "- [x] ",
                      "> ", ">> ", "```", "~~~", "---", "***", "===", "|", "+++", "  - ", "    - "]
        let middles = ["word", "word", "text", " ", "**b**", "*i*", "_u_", "~~s~~", "`c`", "``d``", "[l](u)", "![i](p)",
                       "https://x.y", "<b>", "\\", "(", ")", "]", "[", "#", " #", "|", "!", "e\u{301}", "🌱", "  "]
        let breaks = ["\n", "\n", "\n", "\n\n", "\n\n", "\r\n", "\u{2028}"]
        var text = random.chance(8) ? "---\ntitle: t\n---\n" : ""
        for line in 0..<random.int(0...18) {
            if line > 0 { text += breaks[random.int(0...(breaks.count - 1))] }
            text += starts[random.int(0...(starts.count - 1))]
            for _ in 0..<random.int(0...5) { text += middles[random.int(0...(middles.count - 1))] }
        }
        return text
    }

    /// Mostly prose: paragraphs, lists, quotes and headings separated by blank
    /// lines, with occasional syntax, so most edits can splice.
    static func proseDocument(using random: inout WindowRandom) -> String {
        let words = ["alpha", "garden", "river", "notes", "plan", "**bold**", "*it*", "`code`", "[l](u)", "e\u{301}", "🌱", "x"]
        let starts = ["", "", "", "- ", "1. ", "> ", "# ", "## ", "- [ ] ", "- [x] ", "  - "]
        var text = ""
        for block in 0..<random.int(2...8) {
            if block > 0 { text += random.chance(80) ? "\n\n" : "\n\n\n" }
            for line in 0..<random.int(1...3) {
                if line > 0 { text += "\n" }
                text += random.element(starts)
                text += (0..<random.int(1...6)).map { _ in random.element(words) }.joined(separator: " ")
            }
        }
        return text
    }

    /// `text` as a Swift literal with every scalar outside printable ASCII escaped.
    static func escaped(_ text: String) -> String {
        "\"" + text.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\n": return "\\n"
            case "\r": return "\\r"
            case "\t": return "\\t"
            case "\"": return "\\\""
            case "\\": return "\\\\"
            case " "..."~": return String(scalar)
            default: return "\\u{\(String(scalar.value, radix: 16))}"
            }
        }.joined() + "\""
    }
}
