#if os(macOS)
import AppKit

/// Owns only the uncommitted text of a new bubble. The document editor takes
/// over as soon as the input method commits its first text.
final class TrailingTagInput: NSTextField, NSTextFieldDelegate {
    var commit: ((String) -> Bool)?

    private var outsideClick: Any?

    func present(in parent: NSView, font tagFont: NSFont?) {
        delegate = self
        font = tagFont
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        alignment = .center
        wantsLayer = true
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.tertiarySystemFill.cgColor
        setAccessibilityElement(true)
        setAccessibilityLabel("New tag")
        setAccessibilityIdentifier("trailingTagInput")
        parent.addSubview(self)
        guard let window, window.makeFirstResponder(self) else { removeFromSuperview(); return }
        // Toolbar controls can receive a click without taking keyboard focus.
        outsideClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, self.stringValue.isEmpty,
               event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                self.removeFromSuperview()
            }
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: window)
    }

    @objc private func windowResignedKey() {
        if stringValue.isEmpty { removeFromSuperview() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(),
              !editor.string.isEmpty, let commit else { return }
        self.commit = nil
        if commit(editor.string) { removeFromSuperview() } else { self.commit = commit }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        removeFromSuperview()
    }
}
#elseif os(iOS)
import UIKit

/// Empty tag input. The host editor takes back the caret on first committed input.
@MainActor
public final class TrailingTagInput: UITextField, UIGestureRecognizerDelegate {
    private lazy var outsideTap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))

    /// Accepts the first committed text and hands keyboard focus back to the editor.
    public var commit: ((String) -> Bool)?

    /// Presents the bubble at its text-container frame and focuses its native field.
    public func present(in parent: UIView, font tagFont: UIFont?) {
        font = tagFont
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = bounds.height / 2
        textAlignment = .center
        autocapitalizationType = .none
        accessibilityLabel = "New tag"
        accessibilityIdentifier = "trailingTagInput"
        addTarget(self, action: #selector(changed), for: .editingChanged)
        addTarget(self, action: #selector(ended), for: .editingDidEnd)
        parent.addSubview(self)
        guard becomeFirstResponder() else { removeFromSuperview(); return }
        outsideTap.cancelsTouchesInView = false
        outsideTap.delaysTouchesEnded = false
        outsideTap.delegate = self
        window?.addGestureRecognizer(outsideTap)
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { outsideTap.view?.removeGestureRecognizer(outsideTap) }
        super.willMove(toWindow: newWindow)
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === outsideTap else { return true }
        return touch.view?.isDescendant(of: self) != true
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                  shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === outsideTap
    }

    @objc private func tappedOutside() {
        if text?.isEmpty != false { resignFirstResponder() }
    }

    @objc private func changed() {
        guard markedTextRange == nil, let text, !text.isEmpty, let commit else { return }
        self.commit = nil
        if commit(text) { removeFromSuperview() } else { self.commit = commit }
    }

    public override func unmarkText() {
        super.unmarkText()
        if isFirstResponder { changed() }
    }

    @objc private func ended() { removeFromSuperview() }
}
#endif
