@testable import TorreyEditor
import Foundation
import XCTest

final class QuickLookDocumentLoaderTests: XCTestCase {

    func testDecodeStripsBOMNormalizesLineEndingsAndTracksTruncation() throws {
        let raw = "\u{FEFF}# Title\r\nLine 1\rLine 2\n"
        let data = Data(raw.utf8)

        let full = try QuickLookDocumentLoader.decode(data, maximumBytes: data.count)
        XCTAssertEqual(full.text, "# Title\nLine 1\nLine 2\n")
        XCTAssertFalse(full.isTruncated)
        XCTAssertFalse(full.hasUnresolvedHeader)

        let capped = try QuickLookDocumentLoader.decode(data, maximumBytes: 10)
        XCTAssertTrue(capped.isTruncated)
        XCTAssertTrue(capped.text.hasPrefix("# Title"))
    }

    func testDecodeTrimsSplitMultiByteUTF8BoundarySafely() throws {
        // "A" (1 byte) + "🚀" (4 bytes: F0 9F 9A 80) + "B" (1 byte) = 6 bytes.
        let data = Data("A🚀B".utf8)
        XCTAssertEqual(data.count, 6)

        // Truncating inside the 4-byte emoji (cap = 3 bytes -> A + 2 bytes of 🚀) must trim cleanly to "A".
        let midEmoji = try QuickLookDocumentLoader.decode(data, maximumBytes: 3)
        XCTAssertEqual(midEmoji.text, "A")
        XCTAssertTrue(midEmoji.isTruncated)

        // Cap = 5 bytes includes the full emoji + flags truncation because "B" remains.
        let fullEmoji = try QuickLookDocumentLoader.decode(data, maximumBytes: 5)
        XCTAssertEqual(fullEmoji.text, "A🚀")
        XCTAssertTrue(fullEmoji.isTruncated)
    }

    func testDecodeRejectsInvalidBinaryData() {
        let invalid = Data([0xFF, 0xFE, 0x00, 0x80, 0xC0])
        XCTAssertThrowsError(try QuickLookDocumentLoader.decode(invalid, maximumBytes: 1024)) { error in
            let cocoa = error as? CocoaError
            XCTAssertEqual(cocoa?.code, .fileReadInapplicableStringEncoding)
        }
    }

    func testUnresolvedHeaderFlagWhenFrontmatterIsCutOff() throws {
        let truncatedFrontmatter = "---\ntitle: Big Note\ntags: [a, b]\nbody: " + String(repeating: "x", count: 200)
        let data = Data(truncatedFrontmatter.utf8)

        let truncated = try QuickLookDocumentLoader.decode(data, maximumBytes: 40)
        XCTAssertTrue(truncated.isTruncated)
        XCTAssertTrue(truncated.hasUnresolvedHeader)

        let completeFrontmatter = "---\ntitle: Ok\n---\n\n" + String(repeating: "hello ", count: 50)
        let completeTruncated = try QuickLookDocumentLoader.decode(Data(completeFrontmatter.utf8), maximumBytes: 40)
        XCTAssertTrue(completeTruncated.isTruncated)
        XCTAssertFalse(completeTruncated.hasUnresolvedHeader)
    }

    func testLoadReadsFileFromDiskWithByteCap() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ql-loader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("note.md")
        try "# Heading\r\n\r\nBody text here.\r\n".write(to: file, atomically: true, encoding: .utf8)

        let content = try await QuickLookDocumentLoader.load(url: file, maximumBytes: 1024)
        XCTAssertEqual(content.text, "# Heading\n\nBody text here.\n")
        XCTAssertFalse(content.isTruncated)

        let capped = try await QuickLookDocumentLoader.load(url: file, maximumBytes: 9)
        XCTAssertEqual(capped.text, "# Heading")
        XCTAssertTrue(capped.isTruncated)
    }

    func testTimedOperationFailsWithTimeoutErrorWhenStalled() async {
        do {
            let _: Int = try await QuickLookDocumentLoader.withTimedOperation(timeout: .milliseconds(50)) {
                Thread.sleep(forTimeInterval: 0.4)
                return 42
            }
            XCTFail("Expected timeout error")
        } catch let error as QuickLookDocumentLoader.LoadError {
            XCTAssertEqual(error, .timedOut)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
