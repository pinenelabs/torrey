//
//  DebugSettings.swift
//  TorreyEditor
//
//  Diagnostic toggles for isolating scroll-jump causes, plus Lists row
//  layout tuning and an in-memory log, backed by UserDefaults.
//

import Foundation
import Combine
import Synchronization

public extension Notification.Name {
    static let debugSpacingVisualizationDidChange = Notification.Name("DebugSettings.spacingVisualizationDidChange")
    /// Posted when a Lists row layout setting changes or settings reset, so
    /// open Lists tables re-lay out without a relaunch or mode switch.
    static let debugListsLayoutDidChange = Notification.Name("DebugSettings.listsLayoutDidChange")
}

/// Global debug flags for isolating editor scroll-jump issues.
/// All editors share these switches. They use `debug_` keys in `UserDefaults.standard`,
/// independently of the store supplied to `EditorSettings`. Scroll logging is off by default.
public final class DebugSettings: @unchecked Sendable {
    public static let shared = DebugSettings()

    private let logLinesStorage = Mutex<[String]>([])

    /// In-app log buffer. New entries pushed via `log(_:)`.
    public var logLines: [String] {
        logLinesStorage.withLock { $0 }
    }
    /// Publishes whenever a new log line is appended.
    public let logPublisher = PassthroughSubject<String, Never>()

    /// Append a timestamped line to the in-app log and print to stdout.
    public func log(_ message: String) {
        guard scrollLogging else { return }
        let ts = String(format: "%.3f", Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))
        let line = "[\(ts)] \(message)"
        logLinesStorage.withLock { lines in
            lines.append(line)
            // Keep buffer bounded
            if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        }
        if Thread.isMainThread {
            logPublisher.send(line)
        } else {
            // Best-effort live feed for a debug view: off-main publishes hop via an
            // unordered main-actor Task, so subscribers can see lines out of order
            // relative to `logLines` or after `clearLog()`.
            Task { @MainActor [weak self] in
                self?.logPublisher.send(line)
            }
        }
        print(line)
    }

    public func clearLog() {
        logLinesStorage.withLock { $0.removeAll() }
    }

    private let defaults = UserDefaults.standard
    private func key(_ name: String) -> String { "debug_\(name)" }

    private func bool(_ name: String, default defaultValue: Bool = true) -> Bool {
        defaults.object(forKey: key(name)) == nil ? defaultValue : defaults.bool(forKey: key(name))
    }

    private func set(_ name: String, _ value: Bool) {
        defaults.set(value, forKey: key(name))
    }

    private func int(_ name: String, default defaultValue: Int, in range: ClosedRange<Int>) -> Int {
        let value = defaults.object(forKey: key(name)) == nil ? defaultValue : defaults.integer(forKey: key(name))
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private func set(_ name: String, _ value: Int, in range: ClosedRange<Int>) {
        defaults.set(min(max(value, range.lowerBound), range.upperBound), forKey: key(name))
    }

    private func postListsLayoutChange() {
        NotificationCenter.default.post(name: .debugListsLayoutDidChange, object: self)
    }

    /// Noninteractive spacing overlays; disabled by default.
    public var visualizeSpacing: Bool {
        get { bool("visualizeSpacing", default: false) }
        set {
            set("visualizeSpacing", newValue)
            NotificationCenter.default.post(name: .debugSpacingVisualizationDidChange, object: self)
        }
    }

    // MARK: - Scroll Suppression

    public var overrideSetContentOffset: Bool {
        get { bool("overrideSetContentOffset") }
        set { set("overrideSetContentOffset", newValue) }
    }

    public var layoutIfNeededInSuppression: Bool {
        get { bool("layoutIfNeededInSuppression") }
        set { set("layoutIfNeededInSuppression", newValue) }
    }

    // MARK: - Decoration Views

    public var decorationUpdates: Bool {
        get { bool("decorationUpdates") }
        set { set("decorationUpdates", newValue) }
    }

    // MARK: - Cursor Tap

    public var customCursorTap: Bool {
        get { bool("customCursorTap") }
        set { set("customCursorTap", newValue) }
    }

    // MARK: - Debounced Highlighting

    /// When OFF, `textDidChange` skips the debounced `performHighlighting()` call entirely.
    public var debouncedHighlighting: Bool {
        get { bool("debouncedHighlighting") }
        set { set("debouncedHighlighting", newValue) }
    }

    // MARK: - Scroll-on-Scroll Re-highlight

    /// When OFF, `scrollViewDidScroll` won't trigger re-highlighting when viewport drifts.
    public var scrollReHighlight: Bool {
        get { bool("scrollReHighlight") }
        set { set("scrollReHighlight", newValue) }
    }

    // MARK: - Text Mode Layout

    /// When OFF, `styler.applyLayout` is skipped in Text mode (no paragraph indentation).
    public var textModeLayout: Bool {
        get { bool("textModeLayout") }
        set { set("textModeLayout", newValue) }
    }

    // MARK: - Scroll Restore

    /// When OFF, `textDidChange` won't save/restore scroll origin after styling.
    public var scrollRestoreOnEdit: Bool {
        get { bool("scrollRestoreOnEdit") }
        set { set("scrollRestoreOnEdit", newValue) }
    }

    // MARK: - macOS Scroll Overrides

    /// When OFF, scrollRangeToVisible falls through to super (NSTextView default centering).
    public var customScrollRangeToVisible: Bool {
        get { bool("customScrollRangeToVisible") }
        set { set("customScrollRangeToVisible", newValue) }
    }

    /// When OFF, adjustScroll falls through to super (no compensating-scroll blocking).
    public var customAdjustScroll: Bool {
        get { bool("customAdjustScroll") }
        set { set("customAdjustScroll", newValue) }
    }

    /// When OFF, performWithoutScrolling just runs the block without suppression.
    public var highlightScrollSuppression: Bool {
        get { bool("highlightScrollSuppression") }
        set { set("highlightScrollSuppression", newValue) }
    }

    // MARK: - Lists

    /// Lifts a multi-row Lists drag as a pile when ON, or as a list when OFF.
    public var listsPileFormation: Bool {
        get { bool("listsPileFormation") }
        set { set("listsPileFormation", newValue) }
    }

    public static let listsBodyLineLimitRange = 1...6
    public static let listsRowSpacingRange = 0...16
    public static let listsVerticalPaddingRange = 0...16
    public static let listsHorizontalPaddingRange = 0...24

    /// Lines a non-heading Lists row may wrap to before truncating. Headings
    /// always keep one line.
    public var listsBodyLineLimit: Int {
        get { int("listsBodyLineLimit", default: 1, in: Self.listsBodyLineLimitRange) }
        set { set("listsBodyLineLimit", newValue, in: Self.listsBodyLineLimitRange); postListsLayoutChange() }
    }

    /// Vertical gap between Lists rows, in points.
    public var listsRowSpacing: Int {
        get { int("listsRowSpacing", default: 0, in: Self.listsRowSpacingRange) }
        set { set("listsRowSpacing", newValue, in: Self.listsRowSpacingRange); postListsLayoutChange() }
    }

    /// Space above and below a Lists row's text, in points. Nil keeps the
    /// font-derived padding, which is not a whole number at most sizes.
    public var listsVerticalPadding: Int? {
        get {
            defaults.object(forKey: key("listsVerticalPadding")) == nil
                ? nil : int("listsVerticalPadding", default: 0, in: Self.listsVerticalPaddingRange)
        }
        set {
            if let newValue { set("listsVerticalPadding", newValue, in: Self.listsVerticalPaddingRange) }
            else { defaults.removeObject(forKey: key("listsVerticalPadding")) }
            postListsLayoutChange()
        }
    }

    /// Leading and trailing inset of a Lists row's content, in points.
    public var listsHorizontalPadding: Int {
        get { int("listsHorizontalPadding", default: 0, in: Self.listsHorizontalPaddingRange) }
        set { set("listsHorizontalPadding", newValue, in: Self.listsHorizontalPaddingRange); postListsLayoutChange() }
    }

    // MARK: - Logging

    public var scrollLogging: Bool {
        get { bool("scrollLogging", default: false) }
        set { set("scrollLogging", newValue) }
    }

    // MARK: - Reset

    private static let allKeys = [
        "visualizeSpacing", "overrideSetContentOffset", "layoutIfNeededInSuppression",
        "decorationUpdates", "customCursorTap",
        "debouncedHighlighting", "scrollReHighlight", "textModeLayout",
        "scrollRestoreOnEdit", "scrollLogging",
        "customScrollRangeToVisible", "customAdjustScroll", "highlightScrollSuppression",
        "listsPileFormation", "listsBodyLineLimit", "listsRowSpacing",
        "listsVerticalPadding", "listsHorizontalPadding"
    ]

    public func resetAll() {
        for k in Self.allKeys { defaults.removeObject(forKey: key(k)) }
        postListsLayoutChange()
        NotificationCenter.default.post(name: .debugSpacingVisualizationDidChange, object: self)
    }

    public func disableAll() {
        visualizeSpacing = false
        overrideSetContentOffset = false
        layoutIfNeededInSuppression = false
        decorationUpdates = false
        customCursorTap = false
        debouncedHighlighting = false
        scrollReHighlight = false
        textModeLayout = false
        scrollRestoreOnEdit = false
        customScrollRangeToVisible = false
        customAdjustScroll = false
        highlightScrollSuppression = false
    }
}
