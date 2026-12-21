//
//  CodeCopyButton.swift
//  TorreyEditor
//
//  Floating copy-to-clipboard control drawn in the top-right of each fenced
//  code block in Render mode. Positioned as a real subview by the owning
//  text view's decoration pool (`MacEditorTextView.repositionCodeCopyButtons()`
//  on macOS, or an iOS host's text view) — unlike the code panel
//  background, which must be painted behind the text (see MacEditorTextView's
//  `drawBackground(in:)`), a clickable control needs to actually receive
//  events, and it lives entirely in the panel's padding where there's no
//  text to occlude.
//
//  macOS reveals this on hover over the whole code block panel (Xcode/GitHub
//  convention); iOS has no hover concept, so it's always visible there,
//  sized for a touch target. Both platforms share the same confirmation
//  behavior: swap to a checkmark for ~1.2s after copying, then revert.
//

#if os(macOS)
import AppKit

final class CodeCopyButton: NSButton {

    /// The exact text this button copies. Pooled buttons are reused across
    /// different code blocks as the document scrolls or re-renders, so this
    /// is reassigned fresh every layout pass — a change here means a
    /// different block now backs this button, so any in-flight "copied!"
    /// confirmation belonged to the old block and must not be left to
    /// revert an icon that's no longer showing what it started with.
    var copyText: String = "" {
        didSet {
            guard copyText != oldValue else { return }
            resetToIdle()
        }
    }

    private var isConfirmed = false
    private var isRevealed = false
    private var iconPointSize: CGFloat = 12

    /// Structured-concurrency handle for the "revert to idle after
    /// confirmation" delay: a `Task` rather than `DispatchQueue`/`Timer`, so
    /// it is cancelled on reuse and a stale delay never flips a pooled button
    /// back to idle after it's already been reassigned.
    private var confirmationTask: Task<Void, Never>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        confirmationTask?.cancel()
    }

    private func configure() {
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        target = self
        action = #selector(handleClick)
        wantsLayer = true
        layer?.cornerRadius = 5
        setAccessibilityRole(.button)
        alphaValue = 0
        isHidden = true
        refreshImage()

        // Deliberately does NOT accept first responder. A plain NSButton
        // click normally makes the button the window's first responder,
        // which here would silently steal focus from the NSTextView the
        // button floats over — dropping its insertion point/selection
        // highlighting mid-edit. Because hit-testing (not first-responder
        // status) is what routes the click to this view, `NSButtonCell`'s
        // own mouseDown tracking still fires `action` normally with this
        // set to false; only the responder-chain side effect is suppressed.
        // The tradeoff is that this control is not reachable via the
        // physical Tab key — acceptable here since Tab already has a
        // meaning inside this editor (list/indent) that a text-editing
        // control must not shadow. VoiceOver is unaffected: it drives
        // controls through the accessibility tree via AXPress, not the
        // key-view loop, so the accessibility label/role below are still
        // fully reachable and actionable.
    }

    override var acceptsFirstResponder: Bool { false }

    // MARK: - Geometry

    /// Updates icon size and corner radius for the current decoration
    /// geometry (driven by `decorationBaseFontSize`, not the text view's
    /// reported font, per the editor's decoration-sizing convention).
    func applyGeometry(iconPointSize: CGFloat, cornerRadius: CGFloat) {
        guard iconPointSize != self.iconPointSize || cornerRadius != (layer?.cornerRadius ?? 0) else { return }
        self.iconPointSize = iconPointSize
        layer?.cornerRadius = cornerRadius
        refreshImage()
    }

    // MARK: - Hover Reveal

    /// Called by the owning text view in response to its own tracking-area
    /// enter/exit events, and re-derived from the live cursor position every
    /// time decoration geometry is rebuilt (see `repositionCodeCopyButtons()`)
    /// so a scroll or edit that moves the panel out from under a stationary
    /// cursor doesn't leave this stuck in a stale reveal state.
    func setRevealed(_ revealed: Bool) {
        guard isRevealed != revealed else { return }
        isRevealed = revealed
        if revealed { isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = revealed ? 1 : 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isRevealed else { return }
                self.isHidden = true
            }
        })
    }

    /// Forces the hidden/idle state without animating — used when the pool
    /// repositions this button onto a block that's off-screen or has no
    /// resolved geometry this pass.
    func hideImmediately() {
        isRevealed = false
        isHidden = true
        alphaValue = 0
    }

    // MARK: - Click / Copy

    @objc private func handleClick() {
        guard !copyText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(copyText, forType: .string)

        confirmationTask?.cancel()
        isConfirmed = true
        refreshImage()
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.isConfirmed = false
            self?.refreshImage()
        }
    }

    private func resetToIdle() {
        confirmationTask?.cancel()
        confirmationTask = nil
        isConfirmed = false
        refreshImage()
    }

    private func refreshImage() {
        let config = NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium)
        let name = isConfirmed ? "checkmark" : "doc.on.doc"
        let description = isConfirmed ? "Copied" : "Copy code"
        image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(config)
        contentTintColor = .secondaryLabelColor
        setAccessibilityLabel(description)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Subtle background so the icon reads against the code panel (and,
        // near its rounded corner, the page background) — matching the
        // panel's own visual weight (systemGray5 fill, thin separators)
        // rather than introducing a heavier control chrome.
        NSColor.controlBackgroundColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: layer?.cornerRadius ?? 5, yRadius: layer?.cornerRadius ?? 5).fill()
        super.draw(dirtyRect)
    }
}

#elseif canImport(UIKit)
import UIKit

/// iOS has no hover concept, so this button is always visible wherever its
/// code block is on-screen — sized as a comfortable touch target rather
/// than the smaller hover-revealed macOS control.
public final class CodeCopyButton: UIButton {

    public private(set) var copyText = ""
    private var blockIndex: Int?

    /// Reusing a control for a different block clears its Copy confirmation,
    /// including when the two blocks contain identical text.
    public func configure(index: Int, text: String) {
        guard blockIndex != index || !MarkdownEditing.sameText(copyText, text) else { return }
        blockIndex = index
        copyText = text
        if isConfirmed { resetToIdle() }
    }

    private var isConfirmed = false
    private var iconPointSize: CGFloat = 13

    /// Structured-concurrency handle for the "revert to idle after confirmation" delay.
    private var confirmationTask: Task<Void, Never>?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        confirmationTask?.cancel()
    }

    private func configure() {
        backgroundColor = UIColor.tertiarySystemFill
        tintColor = .secondaryLabel
        accessibilityTraits = .button
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        refreshImage()
    }

    // MARK: - Geometry

    public func applyGeometry(iconPointSize: CGFloat, cornerRadius: CGFloat) {
        guard iconPointSize != self.iconPointSize || cornerRadius != layer.cornerRadius else { return }
        self.iconPointSize = iconPointSize
        layer.cornerRadius = cornerRadius
        refreshImage()
    }

    // MARK: - Tap / Copy

    @objc private func handleTap() {
        guard !copyText.isEmpty else { return }
        UIPasteboard.general.string = copyText

        confirmationTask?.cancel()
        isConfirmed = true
        refreshImage()
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.isConfirmed = false
            self?.refreshImage()
        }
    }

    private func resetToIdle() {
        confirmationTask?.cancel()
        confirmationTask = nil
        isConfirmed = false
        refreshImage()
    }

    private func refreshImage() {
        let config = UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium)
        let name = isConfirmed ? "checkmark" : "doc.on.doc"
        let description = isConfirmed ? "Copied" : "Copy code"
        setImage(UIImage(systemName: name, withConfiguration: config), for: .normal)
        accessibilityLabel = description
    }
}
#endif
