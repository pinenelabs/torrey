#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
@available(macOS 27, *)
struct ParagraphDragItem: Identifiable, Codable, Transferable {
    var id: String
    static var transferRepresentation: some TransferRepresentation {
        // A package cannot declare an exported UTI in its host application's
        // Info.plist. SwiftUI's native reorder destination accepts public.data;
        // an undeclared custom UTI has no data conformance and silently rejects
        // every drop. JSON is the actual Codable wire format and is registered
        // by the system. Process visibility and session IDs still scope moves.
        CodableRepresentation(contentType: .json)
            .visibility(.ownProcess)
    }
}

@available(macOS 27, *)
struct ParagraphDragRow: Identifiable {
    /// Keep drag handles inside the scrollbar gutter; text gains the same margin on both sides.
    static let horizontalMargin: CGFloat = 20

    var id: String
    var sourceIndex: Int
    var image: NSImage
    var frame: NSRect
    var photoRect: NSRect?
    var photoImage: NSImage? = nil
    // Content excludes the separator space that belongs to the reorder slot.
    var contentRect: NSRect? = nil
    var hoverPanel: NSRect? = nil

    var snapshotRect: NSRect {
        // Include the hover panel's top/bottom padding inside the native source
        // bounds, while keeping the authored reorder slot height unchanged.
        guard photoRect == nil, let hoverPanel else { return frame }
        return NSRect(x: frame.minX, y: min(frame.minY, hoverPanel.minY), width: frame.width,
                      height: max(frame.maxY, hoverPanel.maxY) - min(frame.minY, hoverPanel.minY))
    }

    var grabberRect: NSRect {
        let content = photoRect ?? contentRect ?? frame
        let height = min(24, content.height)
        return NSRect(x: frame.maxX - Self.horizontalMargin - 20, y: content.midY - height / 2,
                      width: 20, height: height)
    }

    var compactPhotoSize: NSSize? {
        guard photoImage != nil, let rect = photoRect, rect.width > 0, rect.height > 0 else { return nil }
        let scale = min(1, 180 / rect.width, 140 / rect.height)
        return NSSize(width: rect.width * scale, height: rect.height * scale)
    }
}

@available(macOS 27, *)
@MainActor @Observable
final class ParagraphDragPresentation {
    var rows: [ParagraphDragRow] = []
    var dragging = false
    var nativeDragging = false
    var liftedID: String?
    var compactPhotoID: String?
    var photoLiftProgress: CGFloat = 0
    var landing = false

    func height(for row: ParagraphDragRow) -> CGFloat {
        guard compactPhotoID == row.id, let compact = row.compactPhotoSize else { return row.frame.height }
        return row.frame.height + (compact.height - row.frame.height) * photoLiftProgress
    }
    func photoPreviewRect(for row: ParagraphDragRow) -> CGRect? {
        row.photoRect?.offsetBy(dx: -row.frame.minX, dy: -row.frame.minY)
    }
    func previewSourceOffset(for row: ParagraphDragRow) -> CGFloat {
        row.photoRect == nil ? row.snapshotRect.minY - row.frame.minY : 0
    }
    func previewShapeRect(for row: ParagraphDragRow) -> CGRect? {
        if row.photoRect == nil {
            return row.hoverPanel?.offsetBy(dx: -row.snapshotRect.minX, dy: -row.snapshotRect.minY)
        }
        return photoPreviewRect(for: row)?.offsetBy(dx: 0, dy: -previewSourceOffset(for: row))
    }
    func sourceHeight(for row: ParagraphDragRow) -> CGFloat {
        row.photoRect == nil ? row.snapshotRect.height : height(for: row)
    }
    var hovered: Int?
    var width: CGFloat = 0
    var canvasHeight: CGFloat = 0
    var top: CGFloat = 0
    var background = NSColor.textBackgroundColor
    var committed = false
    var snapshotsPrepared = false
    var begin: (() -> Bool)?
    var move: ((Int, Int?) -> Bool)?
    var end: (() -> Void)?
    var previewPhoto: ((Int) -> Void)?
}

@available(macOS 27, *)
private struct ParagraphReorderLayer: View {
    @Bindable var model: ParagraphDragPresentation
    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(model.rows) { row in
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let photo = row.photoImage, let photoRect = model.previewShapeRect(for: row) {
                            Image(nsImage: photo).resizable()
                                .frame(width: photoRect.width, height: photoRect.height)
                                .offset(x: photoRect.minX, y: photoRect.minY)
                                .frame(width: model.width, height: model.height(for: row), alignment: .topLeading)
                        } else {
                            Image(nsImage: row.image).resizable()
                                .frame(width: model.width, height: row.snapshotRect.height)
                        }
                    }
                    .opacity(model.dragging && model.compactPhotoID != row.id ? 1 : 0)
                    .accessibilityHidden(true)
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: row.grabberRect.height)
                        .contentShape(Rectangle())
                        .padding(.trailing, ParagraphDragRow.horizontalMargin)
                        .offset(y: model.compactPhotoID == row.id ? 0 : row.grabberRect.minY - row.snapshotRect.minY)
                        .opacity(model.compactPhotoID == row.id ? 0 : (model.hovered == row.sourceIndex || model.dragging ? 0.7 : 0.25))
                        .help("Drag to move paragraph")
                        .accessibilityLabel("Move paragraph")
                        .accessibilityAction(named: "Move up") { moveByKeyboard(row.id, up: true) }
                        .accessibilityAction(named: "Move down") { moveByKeyboard(row.id, up: false) }
                }
                .frame(width: model.width, height: model.sourceHeight(for: row), alignment: .top)
                .contentShape(Rectangle())
                .contentShape(.dragPreview, ParagraphPreviewShape(
                    previewRect: model.previewShapeRect(for: row),
                    cornerRadius: row.photoRect == nil ? MacEditorTextView.paragraphHoverCornerRadius : 0))
                .draggable(containerItemID: row.id)
                // Text snapshots include the hover panel padding.
                .offset(y: model.previewSourceOffset(for: row))
                .frame(width: model.width, height: model.height(for: row), alignment: .top)
                .onTapGesture {
                    guard row.photoRect == nil else { return }
                    model.dragging = false
                    model.liftedID = nil
                    model.end?()
                }
                .id(row.id)
                .zIndex(model.compactPhotoID == row.id ? 1 : 0)
            }
            .reorderable()
        }
        .frame(minHeight: max(0, model.canvasHeight - model.top), alignment: .top)
        .reorderContainer(for: ParagraphDragItem.self) { difference in
            guard difference.sources.count == 1, let id = difference.sources.first,
                  let moving = model.rows.first(where: { $0.id == id }) else { return }
            let destination: String?
            switch difference.destination.position {
            case .before(let value): destination = value
            case .end: destination = nil
            }
            // Session-scoped IDs reject drags from another document or window.
            guard destination == nil || model.rows.contains(where: { $0.id == destination }) else { return }
            let target = destination.flatMap { value in model.rows.first(where: { $0.id == value })?.sourceIndex }
            model.committed = true
            if model.move?(moving.sourceIndex, target) == true {
                model.rows.removeAll { $0.id == id }
                let index = destination.flatMap { target in model.rows.firstIndex { $0.id == target } } ?? model.rows.endIndex
                model.rows.insert(moving, at: index)
            } else { model.committed = false }
        }
        .dragContainer(for: ParagraphDragItem.self) { (ids: [String]) -> [ParagraphDragItem] in
            guard let id = ids.first, model.rows.first(where: { $0.id == id })?.photoRect == nil else { return [] }
            model.liftedID = id
            guard model.begin?() == true else { model.liftedID = nil; return [] }
            model.dragging = true
            model.nativeDragging = true
            return ids.map { ParagraphDragItem(id: $0) }
        }
        .dropPreviewsFormation(.none)
        .dragConfiguration(DragConfiguration(
            operationsWithinApp: .init(allowCopy: true, allowMove: true),
            operationsOutsideApp: .init(allowCopy: false)))
        .onDragSessionUpdated { session in
            guard model.nativeDragging else { return }
            switch session.phase {
            case .initial, .active:
                model.dragging = true
            case .ended:
                model.nativeDragging = false
                model.dragging = false; model.liftedID = nil; model.end?()
            case .dataTransferCompleted: break
            @unknown default: break
            }
        }
        .padding(.top, model.top)
        .frame(width: model.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(model.dragging ? Color(nsColor: model.background) : .clear)
    }

    private func moveByKeyboard(_ id: String, up: Bool) {
        guard let index = model.rows.firstIndex(where: { $0.id == id }) else { return }
        if up, index > 0 { _ = model.move?(model.rows[index].sourceIndex, model.rows[index - 1].sourceIndex) }
        else if !up, index + 1 < model.rows.count {
            _ = model.move?(model.rows[index].sourceIndex, index + 2 < model.rows.count ? model.rows[index + 2].sourceIndex : nil)
        }
        model.end?()
    }
}

private struct ParagraphPreviewShape: Shape {
    var previewRect: CGRect?
    var cornerRadius: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        // Text lifts only its rounded hover panel; photos retain their exact
        // image outline. Neither preview includes the row's separator space.
        Path(roundedRect: previewRect ?? rect, cornerRadius: cornerRadius)
    }
}

/// The text view continues handling selection, typing and contextual menus.
/// Text uses native reordering; photos use an independent floating preview.
@available(macOS 27, *)
final class ParagraphReorderHostingView: NSHostingView<AnyView> {
    var presentation = ParagraphDragPresentation()
    lazy var floatingPhotoDrag = FloatingPhotoDragController(host: self)
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        (superview as? MacEditorTextView)?.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        presentation.hovered = nil
        superview?.needsDisplay = true
        super.mouseExited(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { floatingPhotoDrag.cancel(immediately: true) }
        super.viewWillMove(toWindow: newWindow)
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let row = presentation.rows.first(where: { $0.photoRect != nil &&
            ($0.photoRect!.contains(point) || $0.grabberRect.contains(point)) }) else { return }
        floatingPhotoDrag.press(id: row.id, at: point, body: row.photoRect!.contains(point))
    }
    override func mouseDragged(with event: NSEvent) {
        floatingPhotoDrag.drag(to: convert(event.locationInWindow, from: nil), event: event)
    }
    override func mouseUp(with event: NSEvent) {
        floatingPhotoDrag.release(at: convert(event.locationInWindow, from: nil))
    }
    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        sizingOptions = []
        isFlipped = true
    }
    convenience init(_ model: ParagraphDragPresentation) {
        self.init(rootView: AnyView(ParagraphReorderLayer(model: model)))
        presentation = model
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard !isHidden, let editor = superview as? MacEditorTextView, editor.isEditable else { return nil }
        if let event = NSApp.currentEvent {
            if event.type == .rightMouseDown { return nil }
            // Modified photo clicks keep the editor's ordinary selection behavior.
            if !event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
               local.x < bounds.width - 20 { return nil }
        }
        guard presentation.dragging || presentation.rows.contains(where: { row in
            return row.grabberRect.contains(local) || row.photoRect?.contains(local) == true
        }) else { return nil }
        if floatingPhotoDrag.active { return self }
        if presentation.landing { return nil }
        // Hit testing can occur before NSApp.currentEvent changes to mouseDown.
        // Route photo pixels and their grabber consistently to this responder.
        if presentation.rows.contains(where: { $0.photoRect != nil &&
            ($0.photoRect!.contains(local) || $0.grabberRect.contains(local)) }) { return self }
        if NSApp.currentEvent?.type == .leftMouseDown {
            let targetID = presentation.rows.first {
                $0.photoRect?.contains(local) == true ||
                $0.grabberRect.contains(local)
            }?.id
            presentation.liftedID = targetID
            guard presentation.begin?() == true else { presentation.liftedID = nil; return nil }
            let hit = super.hitTest(point)
            presentation.committed = false
            // Make the actual content visible before SwiftUI captures the lift preview.
            presentation.dragging = true
            layoutSubtreeIfNeeded()
            return hit
        }
        return super.hitTest(point)
    }
}
#endif
