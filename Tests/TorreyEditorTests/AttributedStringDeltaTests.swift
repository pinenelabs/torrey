#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

final class AttributedStringDeltaTests: XCTestCase {
    private let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14)]
    private let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 14)]

    private func styled(_ pieces: [(String, [NSAttributedString.Key: Any])]) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for (text, attributes) in pieces { result.append(NSAttributedString(string: text, attributes: attributes)) }
        return result
    }

    /// Applying the delta must produce exactly the new string.
    private func assertApplies(_ old: NSAttributedString, _ new: NSAttributedString, sameObjects: Bool = true,
                               file: StaticString = #filePath, line: UInt = #line) -> AttributedStringDelta? {
        let delta = AttributedStringDelta(from: old, to: new)
        let result = NSMutableAttributedString(attributedString: old)
        if let delta { result.replaceCharacters(in: delta.range, with: new.attributedSubstring(from: delta.replacement)) }
        // Attachments that count as the same are still different objects.
        if sameObjects { XCTAssertTrue(result.isEqual(to: new), file: file, line: line) }
        XCTAssertEqual(result.string, new.string, file: file, line: line)
        return delta
    }

    func testEqualStringsNeedNoChange() {
        let text = styled([("One ", body), ("two", bold), (" three\n", body)])
        XCTAssertNil(AttributedStringDelta(from: text, to: NSAttributedString(attributedString: text)))
        XCTAssertNil(AttributedStringDelta(from: NSAttributedString(), to: NSAttributedString()))
    }

    func testInsertionDeletionAndReplacementStayLocal() {
        let old = styled([("First paragraph\n", body), ("Second ", body), ("bold", bold), (" paragraph\n", body)])
        let inserted = styled([("First paragraph\n", body), ("Second x", body), ("bold", bold), (" paragraph\n", body)])
        XCTAssertEqual(assertApplies(old, inserted)?.range, NSRange(location: 23, length: 0))
        XCTAssertEqual(assertApplies(inserted, old)?.range, NSRange(location: 23, length: 1))
        let replaced = styled([("First paragraph\n", body), ("Second ", body), ("bald", bold), (" paragraph\n", body)])
        XCTAssertEqual(assertApplies(old, replaced)?.range, NSRange(location: 24, length: 1))
    }

    func testRepeatedCharactersNeverOverlap() {
        for (a, b) in [("aaa", "aa"), ("aa", "aaa"), ("abab", "ab"), ("", "x"), ("x", ""), ("xx\n", "x\nx\n")] {
            _ = assertApplies(NSAttributedString(string: a, attributes: body), NSAttributedString(string: b, attributes: body))
        }
    }

    func testAttributeChangesBoundTheReplacement() {
        let old = styled([("Heading\n", body), ("Body text\n", body)])
        let new = styled([("Heading\n", bold), ("Body text\n", body)])
        XCTAssertEqual(assertApplies(old, new)?.range, NSRange(location: 0, length: 8))
        let tail = styled([("Heading\n", body), ("Body ", body), ("text\n", bold)])
        XCTAssertEqual(assertApplies(old, tail)?.range, NSRange(location: 13, length: 5))
    }

    func testComposedSequencesStayWhole() {
        let old = NSAttributedString(string: "caf\u{65}\u{301} 👍🏽 end", attributes: body)
        let accent = NSAttributedString(string: "caf\u{65}\u{300} 👍🏽 end", attributes: body)
        XCTAssertEqual(assertApplies(old, accent)?.range, NSRange(location: 3, length: 2))
        let tone = NSAttributedString(string: "caf\u{65}\u{301} 👍🏿 end", attributes: body)
        let delta = assertApplies(old, tone)
        XCTAssertEqual(delta?.range, NSRange(location: 6, length: 4))
    }

    func testAttachmentsOfOneImageAreTheSame() {
        let image = NSImage(size: NSSize(width: 10, height: 10))
        func checkbox(_ image: NSImage, width: CGFloat = 10) -> NSAttributedString {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: 0, width: width, height: 10)
            let text = NSMutableAttributedString(attachment: attachment)
            text.addAttributes(body, range: NSRange(location: 0, length: 1))
            return text
        }
        func line(_ box: NSAttributedString, _ text: String) -> NSAttributedString {
            let result = NSMutableAttributedString(attributedString: box)
            result.append(NSAttributedString(string: text, attributes: body))
            return result
        }
        let old = line(checkbox(image), " task\n")
        XCTAssertEqual(assertApplies(old, line(checkbox(image), " task!\n"), sameObjects: false)?.range, NSRange(location: 6, length: 0))
        XCTAssertEqual(assertApplies(old, line(checkbox(image, width: 12), " task\n"))?.range, NSRange(location: 0, length: 1))
        let other = NSImage(size: NSSize(width: 10, height: 10))
        XCTAssertEqual(assertApplies(old, line(checkbox(other), " task\n"))?.range, NSRange(location: 0, length: 1))
    }

    func testChunkedDeltaAcrossLargeBoundariesAndSurrogatePairs() {
        // Exercise multiple 2048-UTF-16-unit comparison chunks, including a
        // surrogate pair straddling the 2048 boundary.
        let prefix = String(repeating: "a", count: 2047) + "👋" + String(repeating: "b", count: 2100)
        let suffix = String(repeating: "c", count: 2500) + "🌍" + String(repeating: "d", count: 2200)

        let identical = NSAttributedString(string: prefix + "middle" + suffix, attributes: body)
        XCTAssertNil(AttributedStringDelta(from: identical, to: NSAttributedString(attributedString: identical)))

        let editedMiddle = NSAttributedString(string: prefix + "MID!" + suffix, attributes: body)
        let middleDelta = assertApplies(identical, editedMiddle)
        XCTAssertEqual(middleDelta?.range, NSRange(location: (prefix as NSString).length, length: 6))

        // Change right at the surrogate pair straddling the 2048-unit boundary.
        let changedEmoji = NSAttributedString(
            string: String(repeating: "a", count: 2047) + "🎉" + String(repeating: "b", count: 2100) + "middle" + suffix,
            attributes: body
        )
        let emojiDelta = assertApplies(identical, changedEmoji)
        XCTAssertEqual(emojiDelta?.range, NSRange(location: 2047, length: 2))

        // Change near the start (multi-chunk shared suffix).
        let editedStart = NSAttributedString(string: "Z" + String(prefix.dropFirst()) + "middle" + suffix, attributes: body)
        let startDelta = assertApplies(identical, editedStart)
        XCTAssertEqual(startDelta?.range, NSRange(location: 0, length: 1))

        // Change near the end (multi-chunk shared prefix).
        let editedEnd = NSAttributedString(string: prefix + "middle" + String(suffix.dropLast()) + "Z", attributes: body)
        let endDelta = assertApplies(identical, editedEnd)
        XCTAssertEqual(endDelta?.range, NSRange(location: identical.length - 1, length: 1))
    }
}
#endif
