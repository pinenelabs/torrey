#if os(macOS)
import AppKit

/// Native row selection, reuse, scrolling, and drag/drop for Lists mode.
public final class MacListsTableView: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    weak var owner: MacListsTextView?
    lazy var rowReorder = MacListsRowReorder(table: self)
    private let dragID = UUID().uuidString
    private static let rowType = NSPasteboard.PasteboardType("com.pinenelabs.torrey.list-row")
    private var synchronizing = false
    private var selectionAnchor: Int?
    private var lastLayoutWidth: CGFloat = -1
    /// Pins the row style; nil follows `DebugSettings`. Tests pin it so they
    /// never depend on shared user defaults.
    public var rowStyle: MacListsRowStyle? { didSet { applyRowStyle() } }
    /// Where an unpinned table reads the `DebugSettings` style; tests substitute it.
    var panelStyle: () -> MacListsRowStyle = { .debugPanel }
    /// The style rows are currently laid out with.
    public private(set) var activeRowStyle = MacListsRowStyle.standard
    private let measurer = MacListsRowMeasurer()
    /// Line count per row while bodies may wrap; empty when every row has one line.
    private var rowLines: [Int] = []
    private var metrics = RowMetrics()
    private var needsFullRemeasure = false
    private var styleObservation: Task<Void, Never>?

    /// The inputs every row height shares; a change re-lays out all rows.
    private struct RowMetrics: Equatable {
        var singleLine: CGFloat = 28
        var line: CGFloat = 16
        var spacing: CGFloat = 0
    }

    public init(owner: MacListsTextView) {
        self.owner = owner
        super.init(frame: .zero)
        activeRowStyle = panelStyle()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("listRow"))
        column.minWidth = 80
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .inset
        intercellSpacing = NSSize(width: 0, height: activeRowStyle.rowSpacing)
        usesAutomaticRowHeights = false
        metrics = RowMetrics(singleLine: singleLineRowHeight, line: owner.listRowLineHeight, spacing: activeRowStyle.rowSpacing)
        rowHeight = metrics.singleLine
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        allowsColumnReordering = false
        allowsMultipleSelection = true
        allowsEmptySelection = false
        backgroundColor = .textBackgroundColor
        focusRingType = .none
        dataSource = self
        delegate = self
        target = self
        action = #selector(clickedRowAction(_:))
        registerForDraggedTypes([Self.rowType])
        setDraggingSourceOperationMask(.move, forLocal: true)
        setDraggingSourceOperationMask([], forLocal: false)
        setAccessibilityIdentifier("listsTableView")
        setAccessibilityLabel("Document rows")
        styleObservation = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .debugListsLayoutDidChange) {
                self?.applyRowStyle()
            }
        }
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit { styleObservation?.cancel() }

    public override func layout() {
        if lastLayoutWidth != bounds.width {
            rowReorder.cancelImmediately()
            lastLayoutWidth = bounds.width
            sizeLastColumnToFit()
            remeasureForWidthChange()
        }
        super.layout()
        owner?.layoutListInlineEditor()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if needsFullRemeasure {
            needsFullRemeasure = false
            noteHeightsChanged(updateRowHeights())
        }
    }

    // MARK: - Row geometry

    /// Space above and below a row's text.
    public var verticalPadding: CGFloat { activeRowStyle.verticalPadding ?? owner?.listRowPadding ?? 0 }

    /// Height of a one-line row, which is also every row's first-line band.
    public var singleLineRowHeight: CGFloat {
        guard let owner else { return rowHeight }
        return activeRowStyle.verticalPadding.map { owner.listRowLineHeight + 2 * $0 } ?? owner.listRowHeight
    }

    /// Lines `row` may wrap to: headings keep one line.
    public func lineLimit(forRow row: Int) -> Int {
        guard let owner, owner.listRows.indices.contains(row), owner.listRows[row].headingLevel == nil else { return 1 }
        return activeRowStyle.bodyLineLimit
    }

    /// Width of the body text column inside every cell.
    var textColumnWidth: CGFloat {
        let cellWidth = (tableColumns.first?.width ?? 0) - intercellSpacing.width
        return MacListsTableCell.textFrame(in: NSRect(x: 0, y: 0, width: cellWidth, height: 0),
                                           horizontalPadding: activeRowStyle.horizontalPadding).width
    }

    /// The row's rendered text as its cell shows it.
    func displayText(forRow row: Int, wraps: Bool) -> NSAttributedString? {
        guard let owner, owner.listRows.indices.contains(row), let storage = owner.textStorage else { return nil }
        let range = owner.listRows[row].range
        guard NSMaxRange(range) <= storage.length else { return nil }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = owner.listRowLineHeight
        paragraph.maximumLineHeight = owner.listRowLineHeight
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))

        let highlights = owner.findHighlightRanges
        if !highlights.all.isEmpty, range.length > 0 {
            let rowEnd = NSMaxRange(range)
            var low = 0, high = highlights.all.count
            while low < high {
                let mid = low + (high - low) / 2
                if NSMaxRange(highlights.all[mid]) <= range.location { low = mid + 1 } else { high = mid }
            }
            for idx in low..<highlights.all.count {
                let match = highlights.all[idx]
                if match.location >= rowEnd { break }
                let overlap = NSIntersectionRange(match, range)
                guard overlap.length > 0 else { continue }
                let local = NSRange(location: overlap.location - range.location, length: overlap.length)
                let color = (highlights.current == match) ? FindController.currentMatchColor : FindController.findHighlightColor
                text.addAttribute(.backgroundColor, value: color, range: local)
            }
        }
        return text
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        // One line is the fast path: nothing is measured while bodies cannot wrap.
        guard rowLines.indices.contains(row), rowLines[row] > 1 else { return metrics.singleLine }
        return metrics.singleLine + CGFloat(rowLines[row] - 1) * metrics.line
    }

    /// Re-reads the row style and re-lays out the open rows when it changed.
    func applyRowStyle() {
        guard let owner, (rowStyle ?? panelStyle()) != activeRowStyle else { return }
        guard owner.listsEnabled else { activeRowStyle = rowStyle ?? panelStyle(); return }
        rowReorder.cancelImmediately()
        refreshRows()
        if owner.listsEditing { owner.syncListInlineEditor() }
    }

    /// Adopts the pinned or `DebugSettings` style; returns whether row spacing changed.
    private func resolveStyle() -> Bool {
        activeRowStyle = rowStyle ?? panelStyle()
        guard intercellSpacing.height != activeRowStyle.rowSpacing else { return false }
        intercellSpacing = NSSize(width: 0, height: activeRowStyle.rowSpacing)
        return true
    }

    /// Re-measures `rows` (every row when nil) and returns the rows whose
    /// height changed. Wrapped rows wait for `layout()` to fit the column first.
    private func updateRowHeights(measuring rows: IndexSet? = nil) -> IndexSet {
        guard let owner else { return [] }
        let count = owner.listRows.count
        let current = RowMetrics(singleLine: singleLineRowHeight, line: owner.listRowLineHeight, spacing: activeRowStyle.rowSpacing)
        let metricsChanged = current != metrics
        metrics = current
        rowHeight = current.singleLine
        let previous = rowLines
        if activeRowStyle.bodyLineLimit == 1 {
            rowLines = []
        } else if bounds.width >= 1, lastLayoutWidth == bounds.width {
            let width = textColumnWidth
            var lines = rowLines.count == count ? rowLines : Array(repeating: 1, count: count)
            if rows == nil { measurer.trimCache(to: 4 * max(256, count)) }
            for row in rows ?? IndexSet(integersIn: 0..<count) where row < count {
                guard lineLimit(forRow: row) > 1, let text = displayText(forRow: row, wraps: true) else { lines[row] = 1; continue }
                lines[row] = min(activeRowStyle.bodyLineLimit, measurer.lineCount(of: text, width: width))
            }
            rowLines = lines
        } else {
            needsLayout = true
        }
        if metricsChanged { return IndexSet(integersIn: 0..<count) }
        guard !previous.isEmpty || !rowLines.isEmpty else { return [] }
        let lines = { (array: [Int], row: Int) in array.indices.contains(row) ? array[row] : 1 }
        return IndexSet((0..<count).filter { lines(previous, $0) != lines(rowLines, $0) })
    }

    private func remeasureForWidthChange() {
        guard activeRowStyle.bodyLineLimit > 1 else { return }
        // Live resize re-measures only what is on screen; the rest follows when it ends.
        needsFullRemeasure = inLiveResize
        let visible = Range(rows(in: visibleRect)).map { IndexSet(integersIn: $0) }
        noteHeightsChanged(updateRowHeights(measuring: inLiveResize ? visible ?? [] : nil))
    }

    private func noteHeightsChanged(_ rows: IndexSet) {
        let rows = rows.intersection(IndexSet(integersIn: 0..<numberOfRows))
        guard !rows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            noteHeightOfRows(withIndexesChanged: rows)
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int { owner?.listRows.count ?? 0 }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("listRowCell")
        let cell = makeView(withIdentifier: id, owner: self) as? MacListsTableCell ?? MacListsTableCell()
        cell.identifier = id
        configure(cell, at: row)
        return cell
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = MacListsTableRowView()
        view.showsContextMenu = owner?.contextMenuRow == row
        view.rowSpacing = intercellSpacing.height
        return view
    }

    public func cell(at row: Int, makeIfNecessary: Bool = false) -> MacListsTableCell? {
        guard row >= 0, row < numberOfRows else { return nil }
        return view(atColumn: 0, row: row, makeIfNecessary: makeIfNecessary) as? MacListsTableCell
    }

    public func refreshRows() {
        rowReorder.cancelIfStale()
        guard let owner else { return }
        synchronizing = true
        defer { synchronizing = false }
        let spacingChanged = resolveStyle()
        let changed = updateRowHeights()
        if numberOfRows != owner.listRows.count { reloadData() }
        else { noteHeightsChanged(changed) }
        // Existing cells keep their old spacing inset until reloaded in place.
        if spacingChanged, numberOfRows > 0 {
            reloadData(forRowIndexes: IndexSet(integersIn: 0..<numberOfRows), columnIndexes: IndexSet(integer: 0))
        }
        refreshVisibleRows()
        synchronizeSelection()
    }

    public func refreshVisibleRows() {
        enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self else { return }
            (rowView as? MacListsTableRowView)?.rowSpacing = self.intercellSpacing.height
            guard let cell = self.cell(at: row) else { return }
            self.configure(cell, at: row)
        }
    }

    public func synchronizeSelection() {
        guard let owner, owner.listRows.indices.contains(owner.selectedListRow) else { return }
        let wasSynchronizing = synchronizing
        synchronizing = true
        selectionHighlightStyle = owner.listsEditing ? .none : .regular
        let rows = owner.selectedListRows.intersection(IndexSet(integersIn: 0..<numberOfRows))
        if selectedRowIndexes != rows {
            selectRowIndexes(rows, byExtendingSelection: false)
        }
        synchronizing = wasSynchronizing
        refreshVisibleRows()
    }

    public func refreshEmphasis() {
        enumerateAvailableRowViews { [weak self] rowView, row in
            (rowView as? MacListsTableRowView)?.showsContextMenu = self?.owner?.contextMenuRow == row
        }
        refreshVisibleRows()
    }

    private func configure(_ cell: MacListsTableCell, at row: Int) {
        guard let owner, owner.listRows.indices.contains(row), owner.textStorage != nil else { return }
        // Detach the shared field before a cell is reused for another source row.
        if row != owner.selectedListRow || !owner.listsEditing {
            for editor in cell.subviews.compactMap({ $0 as? MacListsInlineEditor }) {
                addSubview(editor)
            }
        }
        let model = owner.listRows[row]
        let limit = lineLimit(forRow: row)
        guard let text = displayText(forRow: row, wraps: limit > 1) else { return }
        let isSelected = selectedRowIndexes.contains(row) && !owner.listsEditing && owner.contextMenuRow != row
        cell.update(text: text, model: model, selected: isSelected,
                    geometry: .init(lineHeight: owner.listRowLineHeight, lineLimit: limit,
                                    verticalPadding: verticalPadding, horizontalPadding: activeRowStyle.horizontalPadding))
        cell.body.isHidden = owner.listsEditing && row == owner.selectedListRow
        cell.menuProvider = { [weak owner] in owner?.menuForListRow(row) }
        cell.handle.onMouseDown = { [weak self] event in self?.mouseDown(with: event) }
        cell.handle.onSelect = { [weak owner] in owner?.onSelectListRow?(row, nil) }
        cell.handle.onMove = { [weak owner] direction in owner?.onMoveListRow?(row, direction < 0 ? row - 1 : row + 2) }
        cell.handle.canMoveUp = row > 0
        cell.handle.canMoveDown = row + 1 < owner.listRows.count
        cell.typeButton.typeMenuProvider = { [weak owner] in owner?.listTypeMenu(for: row) }
        cell.handle.setAccessibilityIdentifier("listRowHandle-\(row)")
        cell.handle.setAccessibilityLabel("Move row \(row + 1): \(model.label)")
        cell.typeButton.setAccessibilityIdentifier("listRowType-\(row)")
    }

    public func selectionShouldChange(in tableView: NSTableView) -> Bool { !(owner?.hasMarkedText() ?? false) }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !synchronizing, selectedRow >= 0 else { return }
        owner?.onSelectListRows?(selectedRowIndexes, selectedRow)
    }

    @objc private func clickedRowAction(_ sender: Any?) {
        if clickedRow >= 0, owner?.listsEditing == true { owner?.onSelectListRow?(clickedRow, nil) }
    }

    public override func mouseDown(with event: NSEvent) {
        guard !(owner?.hasMarkedText() ?? false) else { return }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if event.clickCount >= 2, row >= 0, let owner, let cell = cell(at: row, makeIfNecessary: true) {
            let point = cell.body.convert(event.locationInWindow, from: nil)
            let offset = cell.body.characterIndexForInsertion(at: point)
            owner.onSelectListRow?(row, owner.listRows[row].range.location + min(offset, owner.listRows[row].range.length))
            return
        }
        if row >= 0, event.clickCount == 1, !event.modifierFlags.contains(.control) {
            selectRowForClick(row, modifiers: event.modifierFlags)
            window?.makeFirstResponder(self)
            if selectedRowIndexes.contains(row) {
                rowReorder.trackMouseDown(event, row: row,
                    collapseOnClick: !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.shift))
            }
            return
        }
        super.mouseDown(with: event)
    }

    func selectRowForClick(_ row: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard let owner, !owner.hasMarkedText(), owner.listRows.indices.contains(row) else { return }
        var rows = owner.selectedListRows
        if modifiers.contains(.shift) {
            let anchor = min(max(0, selectionAnchor ?? owner.selectedListRow), numberOfRows - 1)
            let range = IndexSet(integersIn: min(anchor, row)...max(anchor, row))
            rows = modifiers.contains(.command) ? rows.union(range) : range
        } else if modifiers.contains(.command) {
            if rows.contains(row), rows.count > 1 { rows.remove(row) }
            else { rows.insert(row) }
            selectionAnchor = row
        } else {
            if !rows.contains(row) || owner.listsEditing { rows = IndexSet(integer: row) }
            selectionAnchor = row
        }
        owner.onSelectListRows?(rows, rows.contains(row) ? row : rows.first!)
    }

    public override func selectAll(_ sender: Any?) {
        guard let owner, !owner.hasMarkedText(), numberOfRows > 0 else { return }
        selectionAnchor = 0
        owner.onSelectListRows?(IndexSet(integersIn: 0..<numberOfRows), owner.selectedListRow)
    }

    @objc public func performFindPanelAction(_ sender: Any?) {
        if owner?.onPerformFindPanelAction?(sender) == true { return }
        nextResponder?.tryToPerform(#selector(NSTextView.performFindPanelAction(_:)), with: sender)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { rowReorder.cancelImmediately() }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func keyDown(with event: NSEvent) {
        guard let owner else { super.keyDown(with: event); return }
        if !event.modifierFlags.contains(.command) {
            switch event.keyCode {
            case 36, 76: owner.onEditListRowEnd?(owner.selectedListRow); return
            case 125, 126:
                let row = min(max(0, owner.selectedListRow + (event.keyCode == 125 ? 1 : -1)), numberOfRows - 1)
                if event.modifierFlags.contains(.shift) { selectRowForClick(row, modifiers: .shift) }
                else { selectionAnchor = row; owner.onSelectListRow?(row, nil) }
                scrollRowToVisible(row)
                return
            case 49:
                if owner.selectedListRows.count > 1 {
                    let checked = !owner.selectedListRows.allSatisfy { owner.listRows[$0].isChecked == true }
                    owner.onSetListCheckbox?(owner.selectedListRow, checked)
                } else { owner.onToggleListRow?(owner.selectedListRow) }
                return
            case 53: owner.onFinishListEditing?(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return owner?.menuForListRow(row)
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let owner, !owner.hasMarkedText(), owner.listRows.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString("\(dragID):\(owner.revision):\(row)", forType: Self.rowType)
        return item
    }

    private func draggedRow(_ pasteboard: NSPasteboard) -> Int? {
        guard let owner, !owner.hasMarkedText(), let value = pasteboard.string(forType: Self.rowType) else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count == 3, parts[0] == dragID, Int(parts[1]) == owner.revision,
              let row = Int(parts[2]), owner.listRows.indices.contains(row) else { return nil }
        return row
    }

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard draggedRow(info.draggingPasteboard) != nil else { return [] }
        setDropRow(max(0, min(row, numberOfRows)), dropOperation: .above)
        return .move
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        acceptRowDrop(from: info.draggingPasteboard, at: row)
    }

    public func acceptRowDrop(from pasteboard: NSPasteboard, at row: Int) -> Bool {
        guard let source = draggedRow(pasteboard) else { return false }
        owner?.onMoveListRow?(source, max(0, min(row, numberOfRows)))
        scrollRowToVisible(selectedRow)
        return true
    }
}

public final class MacListsTableCell: NSTableCellView {
    public let body = MacListsRowTextView(usingTextLayoutManager: true)
    public let typeButton = MacListsTableTypeButton()
    public let handle = MacListsTableHandle()
    private var geometry = Geometry()
    private var displayText = NSAttributedString()
    private var usesSelectionForeground = false
    public override var backgroundStyle: NSView.BackgroundStyle { didSet { updateDisplayText() } }
    public var menuProvider: (() -> NSMenu?)?
    public var textFrame: NSRect { Self.textFrame(in: bounds, horizontalPadding: geometry.horizontalPadding) }

    /// How a row lays out its text and controls.
    public struct Geometry: Equatable {
        public var lineHeight: CGFloat = 16
        /// Lines the body may wrap to before truncating its last line.
        public var lineLimit = 1
        public var verticalPadding: CGFloat = 6
        public var horizontalPadding: CGFloat = 0
        /// The first line plus its padding: the band the row's controls align to.
        var firstLineBand: CGFloat { lineHeight + 2 * verticalPadding }
    }

    /// The body text area, clear of the leading type button and trailing handle.
    public static func textFrame(in bounds: NSRect, horizontalPadding: CGFloat) -> NSRect {
        NSRect(x: bounds.minX + 36 + horizontalPadding, y: bounds.minY,
               width: max(1, bounds.width - 72 - 2 * horizontalPadding), height: bounds.height)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        body.isEditable = false
        body.isSelectable = false
        body.drawsBackground = false
        body.isVerticallyResizable = false
        body.isHorizontallyResizable = false
        body.textContainer?.widthTracksTextView = true
        body.textContainer?.lineFragmentPadding = 0
        body.textContainer?.maximumNumberOfLines = 1
        typeButton.isBordered = false
        typeButton.setAccessibilityRole(.popUpButton)
        typeButton.setAccessibilityElement(true)
        typeButton.setAccessibilityChildren([])
        typeButton.toolTip = "Change row type"
        handle.toolTip = "Drag to move this row. Control-click for row actions."
        for child in [body, typeButton, handle] { addSubview(child) }
        typeButton.menuProvider = { [weak self] in self?.menuProvider?() }
        handle.menuProvider = { [weak self] in self?.menuProvider?() }
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        body.frame = textFrame
        body.textContainerInset = NSSize(width: 0, height: geometry.verticalPadding)
        // Controls stay with the first line instead of centering in a wrapped row.
        let band = geometry.firstLineBand
        let bandY = isFlipped ? 0 : bounds.height - band
        typeButton.frame = NSRect(x: geometry.horizontalPadding, y: bandY, width: 32, height: band)
        handle.frame = NSRect(x: max(0, bounds.width - geometry.horizontalPadding - 26), y: bandY + (band - 26) / 2,
                              width: 26, height: 26)
    }

    public func update(text: NSAttributedString, model: MacListsTextView.ListRow, selected: Bool, geometry: Geometry) {
        if geometry != self.geometry {
            self.geometry = geometry
            // Wrapped bodies break by word and truncate only their last line.
            body.textContainer?.maximumNumberOfLines = geometry.lineLimit
            body.textContainer?.lineBreakMode = geometry.lineLimit > 1 ? .byTruncatingTail : .byWordWrapping
            needsLayout = true
        }
        displayText = text
        usesSelectionForeground = selected
        updateDisplayText()
        body.textContainerInset = NSSize(width: 0, height: geometry.verticalPadding)
        let marker = model.headingLevel.map { "H\($0)" } ?? model.marker
        let usesTextMarker = model.isChecked == nil && marker != nil
        typeButton.title = usesTextMarker ? marker ?? "" : ""
        typeButton.imagePosition = usesTextMarker ? .noImage : .imageOnly
        typeButton.font = .monospacedDigitSystemFont(ofSize: marker == "•" ? 20 : 12,
                                                   weight: model.headingLevel == nil ? .regular : .semibold)
        typeButton.contentTintColor = model.isChecked == true ? .controlAccentColor : .secondaryLabelColor
        typeButton.image = usesTextMarker ? nil : NSImage(systemSymbolName: model.listType.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: model.isChecked == nil ? 14 : 22, weight: .regular))
        typeButton.setAccessibilityLabel("Row type for \(model.label)")
        typeButton.setAccessibilityValue(model.listType.title)
        needsLayout = true
    }

    private func updateDisplayText() {
        let text = NSMutableAttributedString(attributedString: displayText)
        if usesSelectionForeground {
            let color = backgroundStyle == .emphasized ? NSColor.selectedTextColor : .unemphasizedSelectedTextColor
            text.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: text.length))
        }
        if !body.attributedString().isEqual(to: text) { body.textStorage?.setAttributedString(text) }
    }

    // Keep row clicks with NSTableView; the active editing field and controls
    // remain normal AppKit responders.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === body || hit === self ? nil : hit
    }

    public override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

}

public final class MacListsRowTextView: NSTextView {
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MacListsTableRowView: NSTableRowView {
    public var showsContextMenu = false { didSet { needsDisplay = true } }
    /// The table's gap between rows, which highlights leave clear.
    public var rowSpacing: CGFloat = 0 { didSet { if rowSpacing != oldValue { needsDisplay = true } } }
    public override func drawSelection(in dirtyRect: NSRect) {
        guard !showsContextMenu else { return }
        guard rowSpacing > 0 else { super.drawSelection(in: dirtyRect); return }
        // The inset style merges adjacent highlights across the gap; spaced rows
        // highlight one by one with the same inset and corners instead.
        (isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: rowSpacing / 2), xRadius: 5, yRadius: 5).fill()
    }
    public override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if showsContextMenu {
            NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: rowSpacing / 2), xRadius: 6, yRadius: 6).fill()
        }
    }
}

public final class MacListsTableTypeButton: NSButton {
    public var menuProvider: (() -> NSMenu?)?
    public var typeMenuProvider: (() -> NSMenu?)?
    public init() { super.init(frame: .zero); target = self; action = #selector(showTypes) }
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func showTypes() {
        typeMenuProvider?()?.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
    }
    public override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

public final class MacListsTableHandle: NSView {
    public var menuProvider: (() -> NSMenu?)?
    public var onMouseDown: ((NSEvent) -> Void)?
    public var onSelect: (() -> Void)?
    public var onMove: ((Int) -> Void)?
    public var canMoveUp = false
    public var canMoveDown = false
    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityPerformPress() -> Bool { onSelect?(); return true }
    public override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        if canMoveUp { actions.append(NSAccessibilityCustomAction(name: "Move Up") { [weak self] in self?.onMove?(-1); return true }) }
        if canMoveDown { actions.append(NSAccessibilityCustomAction(name: "Move Down") { [weak self] in self?.onMove?(1); return true }) }
        return actions
    }
    public override func mouseDown(with event: NSEvent) { onMouseDown?(event) }
    public override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    public override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        for y in [7.0, 12.0, 17.0] {
            NSBezierPath(roundedRect: NSRect(x: 7, y: y, width: 12, height: 1.5), xRadius: 0.75, yRadius: 0.75).fill()
        }
    }
}
#endif
