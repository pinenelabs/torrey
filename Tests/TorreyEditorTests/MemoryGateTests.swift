#if os(macOS)
import AppKit
import XCTest
@testable import TorreyEditor

/// Opt-in memory gate: the live heap while typing into the 2 MB fixture, in
/// each mode. Skipped unless `TORREY_MEMORY_GATE=1`; meant for release builds:
///
///     TORREY_MEMORY_GATE=1 swift test -c release -Xswiftc -enable-testing \
///         --filter MemoryGateTests/testHighlight
///
/// Run one mode per process so one mode's heap does not count in another's.
/// Keys are typed in batches of 50, settling 2 s after each batch; the heap
/// is `malloc_zone_statistics(nil, _).size_in_use` (live allocations, not
/// resident size, which the allocator returns to the system lazily). Undo
/// history must retain memory proportional to the edits, not to the document:
/// growth from "loaded" to the last sample, and what `removeAllActions()`
/// frees, must each stay under 64 MiB.
///
/// `TORREY_MEMORY_KEYS` (default 600) sets the keys for Text, Highlight and
/// Lists, `TORREY_MEMORY_RENDER_KEYS` (default 200) for Render. Lines start
/// with `MEMGATE`.
@MainActor final class MemoryGateTests: XCTestCase {
    nonisolated private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static let limit = 64.0

    override func setUpWithError() throws {
        let enabled = environment["TORREY_MEMORY_GATE"] == "1"
        try XCTSkipUnless(enabled, "Set TORREY_MEMORY_GATE=1 to run the memory gate.")
    }

    func testText() async throws { try await measure(.text) }
    func testHighlight() async throws { try await measure(.highlight) }
    func testRender() async throws { try await measure(.render) }
    func testLists() async throws { try await measure(.lists) }

    private func measure(_ mode: EditorMode) async throws {
        let keys = mode == .render ? Int(environment["TORREY_MEMORY_RENDER_KEYS"] ?? "") ?? 200
            : Int(environment["TORREY_MEMORY_KEYS"] ?? "") ?? 600
        let controller = MacEditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { controller.finishEditingSession(); window.close() }
        let source = "Memory probe paragraph.\n\n" + LargeMarkdownFixture.document(scale: 1)
        controller.text = source
        controller.setMode(mode)
        let editor = controller.listsEditor
        XCTAssertTrue(window.makeFirstResponder(editor))
        controller.view.layoutSubtreeIfNeeded()
        let field: NSTextView
        if mode == .lists {
            await controller.settleListsRendering()
            controller.beginEditingListRow(0)
            field = try XCTUnwrap(window.firstResponder as? NSTextView, "the Lists row editor did not take focus")
            field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        } else {
            controller.goToSourceLocation(22)
            field = editor
        }
        try await Task.sleep(for: .seconds(2))
        let loaded = heap()
        report(mode, "loaded", loaded, editor)
        var last = loaded
        var typed = 0
        while typed < keys {
            let batch = min(50, keys - typed)
            for _ in 0..<batch {
                autoreleasepool { field.insertText("x", replacementRange: field.selectedRange()) }
            }
            typed += batch
            try await Task.sleep(for: .seconds(2))
            last = heap()
            report(mode, "keys-\(typed)", last, editor)
        }
        XCTAssertEqual(controller.text.utf16.count, source.utf16.count + keys, "\(mode): every key reached the source")
        // Lists rows edit through their own field; history is the editor's.
        let undo = try XCTUnwrap(editor.undoManager)
        XCTAssertTrue(undo.canUndo, "\(mode): typing registered undo")
        undo.removeAllActions()
        try await Task.sleep(for: .seconds(2))
        let cleared = heap()
        report(mode, "undo-cleared", cleared, editor)
        let growth = last - loaded, freed = last - cleared
        FileHandle.standardError.write(Data(String(
            format: "MEMGATE %@ summary keys=%d loaded=%.1f last=%.1f cleared=%.1f growth=%.1f freedByClearingUndo=%.1f uptime=%@\n",
            "\(mode)", keys, loaded, last, cleared, growth, freed, Self.uptime()).utf8))
        XCTAssertLessThan(growth, Self.limit, "\(mode): heap grew \(growth) MiB over \(keys) keys")
        XCTAssertLessThan(abs(freed), Self.limit, "\(mode): clearing undo changed the heap by \(freed) MiB")
    }

    /// Live heap in MiB.
    private func heap() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use) / 1_048_576
    }

    private func report(_ mode: EditorMode, _ phase: String, _ heap: Double, _ editor: NSTextView) {
        let line = String(format: "MEMGATE %@ %@ heapInUse=%.1f canUndo=%@\n", "\(mode)", phase, heap,
                          (editor.undoManager?.canUndo ?? false) ? "true" : "false")
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static func uptime() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/uptime")
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return "?" }
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return "\"" + output.trimmingCharacters(in: .whitespacesAndNewlines) + "\""
    }
}
#endif
