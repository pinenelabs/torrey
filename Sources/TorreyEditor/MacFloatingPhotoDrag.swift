#if os(macOS)
import AppKit
import SwiftUI

/// Geometry uses the editor's flipped coordinates. The floating window owns its
/// image bounds; the placeholder never clips or supplies pixels for the preview.
struct FloatingPhotoGeometry {
    let original: CGRect
    let compact: CGSize
    let pickup: CGPoint
    let anchor: CGPoint

    init(original: CGRect, compact: CGSize, pickup: CGPoint, fromGrabber: Bool) {
        self.original = original; self.compact = compact; self.pickup = pickup
        anchor = CGPoint(x: fromGrabber ? 1 : min(1, max(0, (pickup.x - original.minX) / original.width)),
                         y: min(1, max(0, (pickup.y - original.minY) / original.height)))
    }

    func frame(pointer: CGPoint, progress: CGFloat) -> CGRect {
        let p = min(1, max(0, progress))
        let size = CGSize(width: original.width + (compact.width - original.width) * p,
                          height: original.height + (compact.height - original.height) * p)
        // A gutter pickup begins at the original image, then gently closes the
        // gutter distance as it shrinks until the edge is attached to the cursor.
        let gutter = CGPoint(x: pickup.x - original.minX - anchor.x * original.width,
                             y: pickup.y - original.minY - anchor.y * original.height)
        return CGRect(x: pointer.x - anchor.x * size.width - gutter.x * (1 - p),
                      y: pointer.y - anchor.y * size.height - gutter.y * (1 - p),
                      width: size.width, height: size.height)
    }

    static func interpolate(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
               width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
    }
    static func eased(_ elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
        let t = duration == 0 ? 1 : min(1, max(0, elapsed / duration))
        return t * t * (3 - 2 * t)
    }
}

@available(macOS 27, *)
@MainActor
final class FloatingPhotoDragController {
    static let liftDuration: TimeInterval = 0.2
    private static let reorderTravel: CGFloat = 12
    private static let boundaryHysteresis: CGFloat = 8
    private weak var host: ParagraphReorderHostingView?
    private var pressed: (id: String, point: CGPoint, body: Bool)?
    private var originalRows: [ParagraphDragRow] = []
    private var reorderIntentEstablished = false
    private var geometry: FloatingPhotoGeometry?
    private var pointer = CGPoint.zero
    private var started: TimeInterval = 0
    private var timer: Timer?
    private var escapeMonitor: Any?
    private var lastDragEvent: NSEvent?
    private var settling: (start: TimeInterval, frame: CGRect, progress: CGFloat)?
    private(set) var floatingWindow: NSPanel?
    private(set) var active = false
    var automaticallyTicks = true
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(host: ParagraphReorderHostingView) { self.host = host }

    isolated deinit {
        finish()
    }

    func press(id: String, at point: CGPoint, body: Bool) {
        guard !active else { return }
        pressed = (id, point, body)
        pointer = point
        // A grabber is an explicit pickup affordance. Body clicks retain their
        // small movement threshold so a click still opens Quick Look.
        if !body, let press = pressed, !begin(press) { pressed = nil }
    }

    func drag(to point: CGPoint, event: NSEvent? = nil) {
        guard let press = pressed, settling == nil else { return }
        pointer = point; lastDragEvent = event
        if !active {
            guard hypot(point.x - press.point.x, point.y - press.point.y) >= 4 else { return }
            guard begin(press) else { pressed = nil; return }
        }
        advance(at: now())
        updateDestination(at: point)
    }

    private func begin(_ press: (id: String, point: CGPoint, body: Bool)) -> Bool {
        guard let host, let parent = host.window, !host.isHidden else { return false }
        let model = host.presentation
        model.liftedID = press.id
        guard model.begin?() == true,
              let row = model.rows.first(where: { $0.id == press.id }),
              let rect = row.photoRect, let image = row.photoImage, let compact = row.compactPhotoSize else {
            model.liftedID = nil; return false
        }
        originalRows = model.rows
        reorderIntentEstablished = false
        geometry = FloatingPhotoGeometry(original: rect, compact: compact, pickup: press.point, fromGrabber: !press.body)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true; panel.hasShadow = true; panel.animationBehavior = .none
        let imageView = NSImageView(frame: .zero)
        imageView.image = image; imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageFrameStyle = .none; imageView.autoresizingMask = [.width, .height]
        imageView.setAccessibilityElement(false)
        panel.contentView = imageView
        floatingWindow = panel
        started = now(); active = true
        model.dragging = true; model.compactPhotoID = press.id; model.photoLiftProgress = 0
        model.committed = false
        positionFloating(geometry!.frame(pointer: pointer, progress: 0))
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.active, event.keyCode == 53 else { return event }
            self.cancel(); return nil
        }
        if automaticallyTicks {
            let tick = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.advance(at: self?.now() ?? 0) }
            }
            timer = tick; RunLoop.main.add(tick, forMode: .common)
        }
        return true
    }

    func advance(at time: TimeInterval) {
        guard active, let host, let geometry, let window = host.window, !host.isHidden else {
            if active { finish() }; return
        }
        let model = host.presentation
        if let settling {
            let p = FloatingPhotoGeometry.eased(time - settling.start, duration: reduceMotion ? 0 : Self.liftDuration)
            model.photoLiftProgress = settling.progress * (1 - p)
            if let target = destinationPhotoFrame() {
                positionFloating(FloatingPhotoGeometry.interpolate(settling.frame, target, p))
            }
            if p == 1 { finish() }
            return
        }
        // Typing, switching documents, or losing editability invalidates the
        // captured document. Never commit a move against that stale snapshot.
        guard model.begin?() == true, host.bounds.width == model.width else { finish(); return }
        if let lastDragEvent, let editor = host.superview as? MacEditorTextView {
            _ = editor.autoscroll(with: lastDragEvent)
            pointer = host.convert(lastDragEvent.locationInWindow, from: nil)
        }
        guard window.isVisible else { finish(); return }
        model.photoLiftProgress = FloatingPhotoGeometry.eased(time - started, duration: reduceMotion ? 0 : Self.liftDuration)
        positionFloating(geometry.frame(pointer: pointer, progress: model.photoLiftProgress))
        updateDestination(at: pointer)
    }

    func release(at point: CGPoint) {
        guard let press = pressed, let host else { finish(); return }
        if !active {
            pressed = nil
            if press.body, let row = host.presentation.rows.first(where: { $0.id == press.id }) {
                host.presentation.previewPhoto?(row.sourceIndex)
            }
            return
        }
        guard settling == nil else { return }
        let pointerMoved = point != pointer
        pointer = point; lastDragEvent = nil
        let model = host.presentation
        guard model.begin?() == true else { finish(); return }
        let editor = host.superview as? MacEditorTextView
        if editor?.visibleRect.contains(point) == true {
            if pointerMoved { updateDestination(at: point) }
            if let index = model.rows.firstIndex(where: { $0.id == press.id }) {
                let before = model.rows.dropFirst(index + 1).first?.sourceIndex
                model.committed = true
                if model.move?(model.rows[index].sourceIndex, before) != true {
                    model.committed = false
                    model.rows = originalRows
                }
            }
        } else { model.rows = originalRows }
        settle()
    }

    func cancel(immediately: Bool = false) {
        pressed = active ? pressed : nil
        guard active, let host else { return }
        if immediately { finish(); return }
        lastDragEvent = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: Self.liftDuration)) { host.presentation.rows = originalRows }
        settle()
    }

    private func settle() {
        guard settling == nil, let host, let geometry else { return }
        let model = host.presentation
        model.landing = true
        settling = (now(), geometry.frame(pointer: pointer, progress: model.photoLiftProgress), model.photoLiftProgress)
        advance(at: now())
    }

    /// Pointer travel determines intent independently of the lift clock. Use the
    /// final compact layout for hit testing so animation alone cannot cross a slot.
    func updateDestination(at point: CGPoint) {
        guard active, settling == nil, let host, let press = pressed,
              let source = originalRows.first(where: { $0.id == press.id }) else { return }
        let model = host.presentation
        let travel = point.y - press.point.y
        if abs(travel) >= Self.reorderTravel { reorderIntentEstablished = true }
        guard reorderIntentEstablished,
              let current = model.rows.firstIndex(where: { $0.id == press.id }) else { return }
        let pickupFraction = min(1, max(0, (press.point.y - source.frame.minY) / source.frame.height))
        func hitHeight(_ row: ParagraphDragRow) -> CGFloat {
            row.id == source.id ? (row.compactPhotoSize?.height ?? row.frame.height) : row.frame.height
        }
        let targetY = source.frame.minY + pickupFraction * hitHeight(source) + travel
        var rows = model.rows
        var index = current
        // Cross a neighbour's midpoint by a small dead band. After a swap the
        // reverse boundary is on its opposite side, preventing boundary chatter.
        while index > 0 {
            let previousTop = model.top + rows.prefix(index - 1).reduce(0) { $0 + hitHeight($1) }
            let boundary = previousTop + hitHeight(rows[index - 1]) / 2
            guard targetY < boundary - Self.boundaryHysteresis else { break }
            rows.swapAt(index, index - 1); index -= 1
        }
        while index + 1 < rows.count {
            let nextTop = model.top + rows.prefix(index + 1).reduce(0) { $0 + hitHeight($1) }
            let boundary = nextTop + hitHeight(rows[index + 1]) / 2
            guard targetY > boundary + Self.boundaryHysteresis else { break }
            rows.swapAt(index, index + 1); index += 1
        }
        guard rows.map(\.id) != model.rows.map(\.id) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: Self.liftDuration)) { model.rows = rows }
    }

    private func destinationPhotoFrame() -> CGRect? {
        guard let host, let id = pressed?.id else { return nil }
        var y = host.presentation.top
        for row in host.presentation.rows {
            if row.id == id, let photo = row.photoRect { return photo.offsetBy(dx: 0, dy: y - row.frame.minY) }
            y += host.presentation.height(for: row)
        }
        return nil
    }

    private func positionFloating(_ rect: CGRect) {
        guard let host, let window = host.window else { return }
        floatingWindow?.setFrame(window.convertToScreen(host.convert(rect, to: nil)), display: true)
    }

    private func finish() {
        timer?.invalidate(); timer = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
        if let panel = floatingWindow { panel.parent?.removeChildWindow(panel); panel.close() }
        floatingWindow = nil; settling = nil; geometry = nil; lastDragEvent = nil
        let wasActive = active
        active = false; pressed = nil; originalRows = []
        if let model = host?.presentation {
            model.compactPhotoID = nil; model.photoLiftProgress = 0; model.landing = false
            model.dragging = false; model.liftedID = nil
            if wasActive { model.end?() }
        }
    }
}
#endif
