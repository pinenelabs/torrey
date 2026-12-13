import Torrey
import TorreySyntax
import Foundation

/// Curated typography and theme defaults for Quick Look previews.
/// Designed behind a small value type so a host can supply user preferences
/// later without changing a host's preview controller.
public nonisolated struct QuickLookRenderConfiguration: Equatable, Sendable {
    public var fontFamily: FontFamily
    public var monospaceFontFamily: FontFamily
    public var baseFontSize: Double
    public var lineSpacing: Double
    public var paragraphSpacing: Double
    public var headerSpacing: Double
    public var varyHeadingSizes: Bool
    public var flowParagraphs: Bool
    public var theme: MarkdownTheme

    public init(
        fontFamily: FontFamily = .sf,
        monospaceFontFamily: FontFamily = .sfMono,
        baseFontSize: Double = 14,
        lineSpacing: Double = 1,
        paragraphSpacing: Double = 6,
        headerSpacing: Double = 9,
        varyHeadingSizes: Bool = true,
        flowParagraphs: Bool = false,
        theme: MarkdownTheme = .torrey
    ) {
        self.fontFamily = fontFamily
        self.monospaceFontFamily = monospaceFontFamily
        self.baseFontSize = baseFontSize
        self.lineSpacing = lineSpacing
        self.paragraphSpacing = paragraphSpacing
        self.headerSpacing = headerSpacing
        self.varyHeadingSizes = varyHeadingSizes
        self.flowParagraphs = flowParagraphs
        self.theme = theme
    }

    public static let macDefault = QuickLookRenderConfiguration(baseFontSize: 13)
    public static let iosDefault = QuickLookRenderConfiguration(baseFontSize: 16)
}

/// Bounded, sandbox-safe Markdown file reader for Quick Look extensions.
///
/// Reads at most `maximumBytes + 1` bytes, closes the file descriptor immediately
/// before returning, trims incomplete trailing UTF-8 sequences, strips UTF-8 BOM,
/// normalizes CRLF/CR to LF, flags truncated/unresolved frontmatter, and enforces
/// a strict timeout so stalled network volumes or evicted cloud files fall back
/// cleanly to the system preview.
public nonisolated enum QuickLookDocumentLoader {
    public static let macMaximumBytes = 256 * 1024
    public static let iosMaximumBytes = 128 * 1024
    public static let defaultTimeout: Duration = .seconds(3)

    public struct Content: Equatable, Sendable {
        public let text: String
        public let isTruncated: Bool

        public init(text: String, isTruncated: Bool) {
            self.text = text
            self.isTruncated = isTruncated
        }

        /// True when a byte-capped read starts with a YAML (`---`) or TOML (`+++`)
        /// frontmatter delimiter whose closing fence was cut off by truncation.
        /// Callers disable frontmatter parsing in this case so ordinary prose isn't swallowed.
        public var hasUnresolvedHeader: Bool {
            guard isTruncated,
                  let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
                return false
            }
            let opener = firstLine.trimmingCharacters(in: .whitespaces)
            return (opener == "---" || opener == "+++") && MarkdownFrontmatter.range(in: text) == nil
        }
    }

    public enum LoadError: Error, LocalizedError, Equatable, Sendable {
        case timedOut

        public var errorDescription: String? {
            switch self {
            case .timedOut:
                "Timed out while reading the document for Quick Look."
            }
        }
    }

    /// Reads and decodes a bounded prefix of `url` off the calling actor with a timeout guard.
    public static func load(
        url: URL,
        maximumBytes: Int,
        timeout: Duration = defaultTimeout
    ) async throws -> Content {
        try await withTimedOperation(timeout: timeout) {
            try readSynchronously(url: url, maximumBytes: maximumBytes)
        }
    }

    /// Synchronous bounded read that manages security-scoped access and closes
    /// the file descriptor deterministically before returning.
    public static func readSynchronously(url: URL, maximumBytes: Int) throws -> Content {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cap = max(0, maximumBytes)
        let data = try handle.read(upToCount: cap + 1) ?? Data()
        return try decode(data, maximumBytes: cap)
    }

    /// Decodes a bounded byte buffer as UTF-8, trimming up to 3 trailing bytes when
    /// truncation splits a multi-byte UTF-8 sequence, stripping UTF-8 BOM, and
    /// normalizing CRLF/CR line endings to LF.
    public static func decode(_ data: Data, maximumBytes: Int) throws -> Content {
        let cap = max(0, maximumBytes)
        let isTruncated = data.count > cap
        let prefix = isTruncated ? Data(data.prefix(cap)) : data
        let maxTrim = isTruncated ? min(3, prefix.count) : 0

        for trim in 0...maxTrim {
            let candidate = trim == 0 ? prefix : prefix.dropLast(trim)
            if var text = String(data: candidate, encoding: .utf8) {
                if text.hasPrefix("\u{FEFF}") {
                    text.removeFirst()
                }
                let normalized = text
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                return Content(text: normalized, isTruncated: isTruncated)
            }
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    /// Runs `operation` on a detached thread so a blocked POSIX `open`/`read` on a
    /// stalled network volume cannot pin Swift's cooperative pool, failing with
    /// `LoadError.timedOut` if `timeout` elapses first.
    static func withTimedOperation<Value: Sendable>(
        timeout: Duration,
        operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let box = OneShotContinuationBox<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.install(continuation)

                let timer = Task.detached(priority: .userInitiated) {
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    box.resume(throwing: LoadError.timedOut)
                }

                let worker = Thread {
                    do {
                        let value = try operation()
                        timer.cancel()
                        box.resume(returning: value)
                    } catch {
                        timer.cancel()
                        box.resume(throwing: error)
                    }
                }
                worker.qualityOfService = .userInitiated
                worker.start()
            }
        } onCancel: {
            box.resume(throwing: CancellationError())
        }
    }
}

private final class OneShotContinuationBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pending: Result<Value, Error>?
    private var resumed = false

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let pending, !resumed {
            resumed = true
            self.pending = nil
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(returning value: Value) {
        resume(with: .success(value))
    }

    func resume(throwing error: Error) {
        resume(with: .failure(error))
    }

    private func resume(with result: Result<Value, Error>) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        if let continuation {
            resumed = true
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        } else {
            pending = result
            lock.unlock()
        }
    }
}
