import Foundation

enum FenceCorpus {
    static let neighbors = "- [ ] Task\n- [x] Done\n\n| A | B |\n|---|---|\n| 1 | 2 |"
    static let blocks = [
        "Before\n```swift\nfirst\n\nsecond\n```\nAfter",
        "Before\n\n```\nfirst\n\nlast",
        "Before\n\n```\nfirst\n\nlast\n",
        "Before\n~~~swift\nfirst\n\nsecond\n~~~\nAfter",
        "Before\n\n    ```\nnot fenced\n\nAfter",
        "Before\n```\nfirst\n\nsecond\n`````\nAfter",
        "# Before\n```\nfirst\n\nsecond\n```\n## After",
        "```\nfirst\n```\n\n~~~\nsecond\n~~~",
        "```\nfirst\n\nsecond\n```\n\nAfter",
        "Before\n\n```\nfirst\n\nsecond\n```",
        "Before\n\n~~~\nfirst\n\nlast",
        "Before\n\n~~~\nfirst\n\nlast\n"
    ]
    static var all: [String] {
        blocks + blocks.map { neighbors + "\n\n" + $0 } + blocks.map { $0 + "\n\n" + neighbors }
    }
    static func edits(in source: String) -> [(NSRange, String)] {
        let text = source as NSString
        var edits: [(NSRange, String)] = [(NSRange(location: text.length, length: 0), "x")]
        var location = 0
        while location < text.length {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            for offset in Set([start, (start + contentsEnd) / 2, contentsEnd]).sorted() {
                edits.append((NSRange(location: offset, length: 0), "x"))
            }
            let line = NSRange(location: start, length: contentsEnd - start)
            if text.substring(with: line).contains("```") || text.substring(with: line).contains("~~~") {
                edits.append((line, ""))
            }
            location = end
        }
        return edits
    }
}
