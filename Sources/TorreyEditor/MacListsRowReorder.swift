#if os(macOS)
import AppKit
import QuartzCore

/// Row reordering for the virtualized table that Lists mode uses. Pickup geometry stays fixed; only a visual order changes until drop.
@MainActor
final class MacListsRowReorder {
    /// How a multi-row drag lifts. A trial switch: `DebugSettings` chooses
    /// between them until one is kept.
    enum BundleFormation { case list, pile }
    /// Pins the multi-row formation; nil follows the `DebugSettings` toggle.
    var formation: BundleFormation?
    /// A large selection lifts as a short list; the badge still counts every row.
    static let bundleLimit = 6
    /// The drop gap opens for at most this many dragged rows; it widens to fit
    /// every dragged row only as they land.
    static let gapLimit = 3
    /// A pile shows this many rows behind the grabbed card, one step deeper each.
    static let pileDepth = 3
    /// Full-width layers peek out bottom-leading, inside the table's margin.
    static let pileStep = CGSize(width: -3, height: 6)
    /// Deeper pile layers wash toward the table background so each step reads
    /// as a lighter stair; the cards stay opaque so no row text shows through.
    static let pileLayerWash: [CGFloat] = [0.2, 0.4, 0.55]
    static let gatherAnimationKey = "listsBundleGather"
    static let gatherFadeAnimationKey = "listsBundleGatherFade"
    private static let gatherDuration: CFTimeInterval = 0.2
    private weak var table: MacListsTableView?
    private var monitor: Any?
    private var deactivationObserver: NSObjectProtocol?
    private var scrollTask: Task<Void, Never>?
    private var pending: (row: Int, start: NSPoint, collapseOnClick: Bool)?
    private var pointerInWindow = NSPoint.zero
    private var session: Session?
    private var overlay: ReorderCanvas?
    private var images: [Int: NSImage] = [:]
    /// Snapshots of the other rows as they reflow around the gap.
    private(set) var cards: [Int: NSImageView] = [:]
    private(set) var floating: [Int: NSImageView] = [:]
    private(set) var badge: ReorderCountBadge?
    private(set) var washes: [Int: NSView] = [:]

    private struct Session {
        let token = UUID()
        let revision: Int
        let source: Int
        let sources: IndexSet
        let frames: [NSRect]
        /// Fixed geometry the pointer is hit-tested against: the pickup frames,
        /// or for a capped gap the capped layout with the gap at the grabbed row.
        let reference: [NSRect]
        /// How far beyond the visible rect reflowing rows are snapshotted.
        let margin: CGFloat
        let formation: BundleFormation
        /// Pickup-space formation of the lifted cards, anchored on `source`.
        let bundle: [Int: NSRect]
        let start: NSPoint
        var before: Int
        var landing = false
    }

    init(table: MacListsTableView) { self.table = table }
    var isActive: Bool { session != nil }
    var previewOrder: [Int] {
        guard let session else { return [] }
        return Self.order(count: session.frames.count, sources: session.sources, before: session.before)
    }
    var dropSlots: [NSRect] { overlay?.slots ?? [] }

    /// Transparent window chrome overlaps the scroll view but is not a drop target.
    var dropViewport: NSRect {
        guard let table, let scroll = table.enclosingScrollView else { return .zero }
        let bounds = scroll.contentView.bounds
        let insets = scroll.contentInsets
        let unobscured = NSRect(x: bounds.minX + insets.left, y: bounds.minY + insets.top,
                                width: max(0, bounds.width - insets.left - insets.right),
                                height: max(0, bounds.height - insets.top - insets.bottom))
        return table.convert(unobscured, from: scroll.contentView).intersection(table.visibleRect)
    }

    /// Compare against pickup frames, never against animated neighboring rows.
    static func destination(at y: CGFloat, source: Int, frames: [NSRect]) -> Int {
        destination(at: y, sources: IndexSet(integer: source), frames: frames)
    }

    static func destination(at y: CGFloat, sources: IndexSet, frames: [NSRect]) -> Int {
        frames.indices.first { !sources.contains($0) && y < frames[$0].midY } ?? frames.count
    }

    static func order(count: Int, source: Int, before: Int) -> [Int] {
        order(count: count, sources: IndexSet(integer: source), before: before)
    }

    static func order(count: Int, sources: IndexSet, before: Int) -> [Int] {
        var result = Array(0..<count).filter { !sources.contains($0) }
        let index = result.firstIndex(where: { $0 >= before }) ?? result.endIndex
        result.insert(contentsOf: sources, at: index)
        return result
    }

    /// The preview layout: the other rows close up around a gap for the dragged
    /// rows, each at its pickup height (spacing included). Unless `full`, the gap
    /// holds only the first `gapLimit` dragged rows in document order; later ones
    /// collapse to zero height at its end.
    static func targetFrames(frames: [NSRect], sources: IndexSet, before: Int, full: Bool) -> [Int: NSRect] {
        let gapped = full ? sources : IndexSet(sources.prefix(gapLimit))
        var result: [Int: NSRect] = [:]
        var y = frames.first?.minY ?? 0
        for row in order(count: frames.count, sources: sources, before: before) {
            var frame = frames[row]
            frame.origin.y = y
            if !gapped.contains(row), sources.contains(row) { frame.size.height = 0 }
            result[row] = frame
            y += frame.height
        }
        return result
    }

    /// Lifted rows as one touching list in source order: the grabbed row keeps
    /// its pickup frame, and up to `limit` selected rows nearest it stack above
    /// and below at their pickup heights.
    static func bundleFrames(source: Int, sources: IndexSet, frames: [NSRect], limit: Int = bundleLimit) -> [Int: NSRect] {
        guard frames.indices.contains(source) else { return [:] }
        let rows = nearestRows(to: source, in: sources.intersection(IndexSet(integersIn: frames.indices)), limit: limit)
        let anchor = frames[source]
        var result = [source: anchor]
        // Nearest-first order walks outward on each side of the grabbed row.
        var y = anchor.minY
        for row in rows where row < source {
            y -= frames[row].height
            result[row] = NSRect(x: anchor.minX, y: y, width: frames[row].width, height: frames[row].height)
        }
        y = anchor.maxY
        for row in rows where row > source {
            result[row] = NSRect(x: anchor.minX, y: y, width: frames[row].width, height: frames[row].height)
            y += frames[row].height
        }
        return result
    }

    /// Lifted rows as a pile: the grabbed row keeps its pickup frame on top, and
    /// up to `depth` selected rows nearest it sit behind, nearest first, each one
    /// `pileStep` further from the grabbed origin at its own pickup size.
    static func pileFrames(source: Int, sources: IndexSet, frames: [NSRect], depth: Int = pileDepth) -> [Int: NSRect] {
        guard frames.indices.contains(source) else { return [:] }
        let rows = nearestRows(to: source, in: sources.intersection(IndexSet(integersIn: frames.indices)), limit: depth + 1)
        let origin = frames[source].origin
        var result: [Int: NSRect] = [:]
        for (layer, row) in rows.enumerated() {
            let offset = CGFloat(layer)
            result[row] = NSRect(origin: NSPoint(x: origin.x + pileStep.width * offset, y: origin.y + pileStep.height * offset),
                                 size: frames[row].size)
        }
        return result
    }

    /// The grabbed row, then up to `limit - 1` selected rows nearest it by row
    /// distance; ties go to the row above.
    static func nearestRows(to source: Int, in sources: IndexSet, limit: Int) -> [Int] {
        var result = [source]
        var previous = sources.integerLessThan(source), next = sources.integerGreaterThan(source)
        while result.count < limit, previous != nil || next != nil {
            if let row = previous, next.map({ source - row <= $0 - source }) ?? true {
                result.append(row); previous = sources.integerLessThan(row)
            } else if let row = next {
                result.append(row); next = sources.integerGreaterThan(row)
            }
        }
        return result
    }

    func trackMouseDown(_ event: NSEvent, row: Int, collapseOnClick: Bool = true) {
        cancelImmediately()
        pending = (row, event.locationInWindow, collapseOnClick)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self.map { $0.handle(event) == nil } ?? false }
            return consumed ? nil : event
        }
        deactivationObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: table?.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelImmediately() }
            }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let table, event.window === table.window else { cancelImmediately(); return event }
        if event.type == .keyDown {
            if event.keyCode == 53 { finish(commit: false) }
            return session == nil && pending == nil ? event : nil
        }
        pointerInWindow = event.locationInWindow
        if event.type == .leftMouseDragged {
            if let pending, session == nil {
                let distance = hypot(event.locationInWindow.x - pending.start.x, event.locationInWindow.y - pending.start.y)
                guard distance >= 5 else { return nil }
                guard begin(row: pending.row, at: table.convert(pending.start, from: nil)) else {
                    cancelImmediately(); return nil
                }
                startAutoscroll()
            }
            update(at: table.convert(event.locationInWindow, from: nil))
            return nil
        }
        if event.type == .leftMouseUp {
            if session != nil {
                let point = table.convert(event.locationInWindow, from: nil)
                update(at: point)
                finish(commit: dropViewport.contains(point))
            } else {
                let clicked = pending
                cancelImmediately()
                if let clicked, clicked.collapseOnClick { table.owner?.onSelectListRow?(clicked.row, nil) }
            }
            return nil
        }
        return event
    }

    @discardableResult
    func begin(row: Int, at point: NSPoint) -> Bool {
        guard session == nil, let table, let owner = table.owner, owner.listsEnabled,
              !owner.listsEditing, !owner.hasMarkedText(), owner.listRows.indices.contains(row),
              table.numberOfRows == owner.listRows.count else { return false }
        table.layoutSubtreeIfNeeded()
        let frames = (0..<table.numberOfRows).map { table.rect(ofRow: $0) }
        let sources = owner.selectedListRows.contains(row) ? owner.selectedListRows : IndexSet(integer: row)
        guard sources.allSatisfy({ frames.indices.contains($0) }), let image = snapshot(row) else { return false }
        images[row] = image
        let canvas = ReorderCanvas(frame: table.bounds)
        canvas.wantsLayer = true
        table.addSubview(canvas, positioned: .above, relativeTo: nil)
        overlay = canvas
        // A single row lifts and tracks the same way in either formation.
        let formation = sources.count > 1 ? (self.formation ?? (DebugSettings.shared.listsPileFormation ? .pile : .list)) : .list
        let lifted: (IndexSet) -> [Int: NSRect] = { rows in
            switch formation {
            case .list: Self.bundleFrames(source: row, sources: rows, frames: frames)
            case .pile: Self.pileFrames(source: row, sources: rows, frames: frames)
            }
        }
        // Snapshot only the capped formation; selecting a long document must not
        // eagerly instantiate every offscreen table row. Pile layers go in
        // deepest first so the grabbed card ends up on top.
        let stack = formation == .pile ? Array(Self.nearestRows(to: row, in: sources, limit: Self.pileDepth + 1).reversed())
                                       : lifted(sources).keys.sorted()
        for source in stack {
            guard let image = images[source] ?? snapshot(source) else { continue }
            images[source] = image
            let card = imageView(image)
            card.layer?.shadowColor = NSColor.black.cgColor
            card.layer?.shadowOpacity = 0.18
            card.layer?.shadowRadius = 10
            card.layer?.shadowOffset = CGSize(width: 0, height: -3)
            canvas.addSubview(card)
            floating[source] = card
        }
        if sources.count > 1 {
            let badge = ReorderCountBadge(count: sources.count)
            canvas.addSubview(badge)
            self.badge = badge
        }
        // A capped gap is hit-tested against its own layout, anchored where the
        // grabbed row was, so the gap follows the pointer over the reflowed rows.
        let capped = sources.count > Self.gapLimit
        let reference = capped ? Self.targetFrames(frames: frames, sources: sources, before: row + 1, full: false) : [:]
        // Rows whose snapshot failed close up rather than leaving a hole. No gap
        // is open yet, so the first update reflows from the pickup layout.
        session = Session(revision: owner.revision, source: row, sources: sources, frames: frames,
                          reference: capped ? frames.indices.map { reference[$0] ?? frames[$0] } : frames,
                          margin: 2 * (frames.map(\.height).max() ?? table.rowHeight), formation: formation,
                          bundle: lifted(IndexSet(floating.keys)), start: point, before: -1)
        if formation == .pile {
            for (layer, source) in Self.nearestRows(to: row, in: IndexSet(floating.keys), limit: floating.count).enumerated().dropFirst() {
                guard let card = floating[source], let image = images[source] else { continue }
                let wash = PileWash(image: image, color: table.backgroundColor, frame: card.bounds)
                wash.alphaValue = Self.pileLayerWash[min(layer, Self.pileLayerWash.count) - 1]
                card.addSubview(wash)
                washes[source] = wash
            }
        }
        // A capped gap is smaller than the rows that left, so the rows below
        // slide up into place; an uncapped gap matches the pickup layout.
        update(at: point, animated: capped)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { gather(from: frames) }
        return true
    }

    /// Flies the lifted cards from their rows into the bundle. Frames already
    /// hold the pointer-following formation; an additive translation decays to
    /// zero on top, so per-event frame updates and the landing's `position`
    /// animation compose with it instead of cancelling or snapping it.
    private func gather(from pickup: [NSRect]) {
        for (row, card) in floating {
            guard let layer = card.layer else { continue }
            if let wash = washes[row], let washLayer = wash.layer {
                // Wash in from the plain row instead of at lift.
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = Float(wash.alphaValue)
                fade.duration = Self.gatherDuration
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                washLayer.add(fade, forKey: Self.gatherFadeAnimationKey)
            }
            // AppKit owns how a view frame maps onto its layer (anchor point,
            // flipped geometry), so measure the offset in layer space.
            let bundled = card.frame, target = layer.position
            card.frame = pickup[row]
            let origin = layer.position
            card.frame = bundled
            guard origin != target else { continue }
            let offset = CABasicAnimation(keyPath: "transform.translation")
            offset.isAdditive = true
            offset.fromValue = NSValue(size: NSSize(width: origin.x - target.x, height: origin.y - target.y))
            offset.toValue = NSValue(size: .zero)
            offset.duration = Self.gatherDuration
            offset.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(offset, forKey: Self.gatherAnimationKey)
        }
    }

    func update(at point: NSPoint, animated: Bool = true) {
        cancelIfStale()
        guard var current = session, !current.landing, let table, let overlay else { return }
        let before = Self.destination(at: point.y, sources: current.sources, frames: current.reference)
        let changed = before != current.before
        current.before = before
        session = current
        let targets = Self.targetFrames(frames: current.frames, sources: current.sources, before: before, full: false)
        let visible = table.visibleRect.insetBy(dx: 0, dy: -current.margin)
        var needed = Set<Int>()
        for row in previewOrder where !current.sources.contains(row) {
            guard let frame = targets[row], frame.intersects(visible) else { continue }
            needed.insert(row)
            if cards[row] == nil, let image = images[row] ?? snapshot(row) {
                images[row] = image
                let card = imageView(image)
                card.frame = changed ? current.frames[row] : frame
                // Reflowing rows stay beneath every lifted card and the badge.
                overlay.addSubview(card, positioned: .below, relativeTo: nil)
                cards[row] = card
            }
        }
        for row in Array(cards.keys) where !needed.contains(row) {
            cards.removeValue(forKey: row)?.removeFromSuperview()
            images.removeValue(forKey: row)
        }
        // Repeated pointer events must not restart or snap an in-flight gap animation.
        if changed {
            animate(enabled: animated) {
                for (row, card) in self.cards {
                    guard let frame = targets[row] else { continue }
                    card.animator().frame = frame
                }
            }
        }
        table.addSubview(overlay, positioned: .above, relativeTo: nil)
        overlay.slots = current.sources.prefix(Self.gapLimit).compactMap { targets[$0] }
        // A pile tracks only vertically, so its leading layer strips never clip.
        let dx = current.formation == .pile ? 0 : point.x - current.start.x, dy = point.y - current.start.y
        for (row, card) in floating {
            card.frame = (current.bundle[row] ?? current.frames[row]).offsetBy(dx: dx, dy: dy)
            if !animated {
                card.layer?.removeAnimation(forKey: Self.gatherAnimationKey)
                washes[row]?.layer?.removeAnimation(forKey: Self.gatherFadeAnimationKey)
            }
        }
        if let badge {
            // Straddle the top-trailing corner of the list or the pile's top card,
            // like a Finder drag count, but stay readable while full-width cards
            // overhang the viewport.
            let top = current.formation == .pile ? current.bundle[current.source] : nil
            let bounds = (top ?? current.bundle.values.reduce(NSRect.null) { $0.union($1) }).offsetBy(dx: dx, dy: dy)
            let viewport = dropViewport.isEmpty ? overlay.bounds : dropViewport
            let size = badge.frame.size
            badge.setFrameOrigin(NSPoint(x: min(bounds.maxX, viewport.maxX) - size.width - 12,
                                         y: min(max(bounds.minY - size.height / 2, viewport.minY + 4), bounds.maxY - size.height)))
        }
    }

    func finish(commit: Bool, animated: Bool = true) {
        pending = nil
        stopTracking()
        cancelIfStale()
        guard var current = session, !current.landing else { return }
        current.landing = true
        session = current
        let targets = commit ? Self.targetFrames(frames: current.frames, sources: current.sources, before: current.before, full: true)
                             : Dictionary(uniqueKeysWithValues: current.frames.enumerated().map { ($0.offset, $0.element) })
        let completed = current
        // Hand an in-flight wash fade to the landing so it never jumps.
        for wash in washes.values where wash.layer?.animation(forKey: Self.gatherFadeAnimationKey) != nil {
            if let opacity = wash.layer?.presentation()?.opacity { wash.alphaValue = CGFloat(opacity) }
            wash.layer?.removeAnimation(forKey: Self.gatherFadeAnimationKey)
        }
        let changes = {
            self.overlay?.slots = completed.sources.compactMap { targets[$0] }
            for (row, card) in self.floating {
                card.animator().frame = targets[row] ?? .zero
                card.layer?.shadowOpacity = 0
            }
            for wash in self.washes.values { wash.animator().alphaValue = 0 }
            self.badge?.animator().alphaValue = 0
            // A landing opens the gap to its full size as the cards spread into
            // their slots; a cancel closes it.
            for (row, card) in self.cards { card.animator().frame = targets[row] ?? completed.frames[row] }
        }
        let completion: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.session?.token == completed.token else { return }
            let owner = self.table?.owner
            let valid = owner?.revision == completed.revision && owner?.listsEnabled == true
            // Remove the visual preview and commit in the same main-thread turn.
            self.cancelImmediately()
            if commit && valid {
                if completed.sources.count > 1 { owner?.onMoveListRows?(completed.sources, completed.before) }
                else { owner?.onMoveListRow?(completed.source, completed.before) }
            }
        }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animate(enabled: true, changes, completion: completion)
        } else { changes(); completion() }
    }

    func cancelIfStale() {
        guard let session else { return }
        if table?.owner?.revision != session.revision || table?.owner?.listsEnabled != true {
            cancelImmediately()
        }
    }

    func cancelImmediately() {
        stopTracking()
        pending = nil
        session = nil
        overlay?.removeFromSuperview(); overlay = nil
        floating.removeAll(); washes.removeAll(); badge = nil
        cards.removeAll(); images.removeAll()
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver); self.deactivationObserver = nil }
        scrollTask?.cancel(); scrollTask = nil
    }

    private func startAutoscroll() {
        scrollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let table = self.table, self.session?.landing == false,
                      let scroll = table.enclosingScrollView else { return }
                let point = table.convert(self.pointerInWindow, from: nil)
                let visible = self.dropViewport
                let delta: CGFloat = point.y < visible.minY + 44 ? -14 : point.y > visible.maxY - 44 ? 14 : 0
                if delta != 0, point.x >= visible.minX, point.x <= visible.maxX {
                    var origin = scroll.contentView.bounds.origin
                    let minimum = -scroll.contentInsets.top
                    let maximum = max(minimum, table.bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom)
                    origin.y = min(maximum, max(minimum, origin.y + delta))
                    scroll.contentView.scroll(to: origin)
                    scroll.reflectScrolledClipView(scroll.contentView)
                    self.update(at: table.convert(self.pointerInWindow, from: nil))
                }
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
        }
    }

    private func snapshot(_ row: Int) -> NSImage? {
        guard let view = table?.rowView(atRow: row, makeIfNecessary: true), view.bounds.width > 0 else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func imageView(_ image: NSImage) -> NSImageView {
        let view = NSImageView()
        view.image = image; view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        return view
    }

    private func animate(enabled: Bool, _ changes: () -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.24 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            changes()
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }

    isolated deinit {
        scrollTask?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
    }
}

@MainActor
private final class ReorderCanvas: NSView {
    var slots: [NSRect] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.3).setStroke()
        for slot in slots where slot.intersects(dirtyRect) {
            let outline = NSBezierPath(roundedRect: slot.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6)
            outline.lineWidth = 1
            outline.setLineDash([5, 4], count: 2, phase: 0)
            outline.stroke()
        }
    }
}

/// Lightens a deeper pile card toward the table background, only where the
/// snapshot has pixels, so the card's rounded corners stay clean.
@MainActor
private final class PileWash: NSView {
    private let image: NSImage
    private let color: NSColor

    init(image: NSImage, color: NSColor, frame: NSRect) {
        self.image = image
        self.color = color
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        // Drawing resolves the dynamic color for this view's appearance.
        image.draw(in: bounds)
        color.setFill()
        bounds.fill(using: .sourceAtop)
    }
}

/// The system multi-item drag count: a red capsule with the total row count.
@MainActor
final class ReorderCountBadge: NSView {
    let count: Int
    private let label: NSAttributedString

    init(count: Int) {
        self.count = count
        label = NSAttributedString(string: count.formatted(), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        let height: CGFloat = 20
        super.init(frame: NSRect(x: 0, y: 0, width: max(height, ceil(label.size().width) + 12), height: height))
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let size = label.size()
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}
#endif
