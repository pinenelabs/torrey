//
//  MacEditorViewController+PhotosAndDrag.swift
//  TorreyEditor
//
//  Paragraph reordering, photo interactions, drag/drop, and keyboard photo navigation.
//

#if os(macOS)
import AppKit
import Torrey
import QuartzCore
import SwiftUI

extension MacEditorViewController {

    // MARK: - Paragraph Reordering

    func scheduleParagraphReorderRefresh() {
        guard isViewLoaded, !paragraphReorderRefreshPending else { return }
        paragraphReorderRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.paragraphReorderRefreshPending = false
            if #available(macOS 27, *) { self.refreshParagraphReorderLayer() }
        }
    }

    @available(macOS 27, *)
    func refreshParagraphReorderLayer() {
        guard allowsParagraphReordering, isEditable, mode != .lists, let storage = textView?.textStorage,
              !textView.hasMarkedText() else {
            (paragraphReorderHost as? NSView)?.isHidden = true
            paragraphReorderAttributes = nil
            return
        }
        if let host = paragraphReorderHost as? ParagraphReorderHostingView, host.presentation.dragging {
            if !host.presentation.committed, !(paragraphReorderDocument.map { MarkdownEditing.sameText($0.source, text) } ?? false) || paragraphReorderMode != mode {
                host.isHidden = true
            }
            return
        }
        let width = textView.bounds.width
        guard width > 50 else { return }
        if (paragraphReorderDocument.map { MarkdownEditing.sameText($0.source, text) } ?? false), paragraphReorderMode == mode,
           paragraphReorderWidth == width, paragraphReorderAttributes?.isEqual(to: storage) == true {
            (paragraphReorderHost as? NSView)?.isHidden = false
            return
        }
        let document = ParagraphReorderDocument(
            text,
            recognizesFrontmatter: recognizesFrontmatter,
            recognizesObsidianEmbeds: recognizesObsidianEmbeds
        )
        let host: ParagraphReorderHostingView
        if let existing = paragraphReorderHost as? ParagraphReorderHostingView { host = existing }
        else {
            host = ParagraphReorderHostingView(ParagraphDragPresentation())
            paragraphReorderHost = host
            textView.addSubview(host)
        }
        host.isHidden = true
        textView.performWithoutScrolling {}
        var geometries: [(Int, NSRect, NSRect?)] = []
        for (id, range) in document.ranges.enumerated() {
            let start = mode.usesRenderedText ? renderedPosition(fromSource: range.location) : range.location
            let end = mode.usesRenderedText ? renderedPosition(fromSource: NSMaxRange(range)) : NSMaxRange(range)
            guard end > start, let rect = textView.boundingRect(for: NSRange(location: start, length: end - start)) else { continue }
            let photo = renderedImages.first {
                NSIntersectionRange($0.reference.sourceRange, range).length > 0 &&
                (text as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines) ==
                (text as NSString).substring(with: $0.reference.sourceRange).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // A `.compact` photo is a line of text: its row is a text row, with no photo
            // hit area, click preview or floating photo drag.
            let photoRect = mode == .render && !compactsImages ? photo.flatMap { textView.imageAttachmentRect(for: $0.range) } : nil
            geometries.append((id, rect, photoRect))
        }
        // A missing or overlapping block cannot be represented faithfully by a stack.
        guard geometries.count == document.ranges.count,
              zip(geometries, geometries.dropFirst()).allSatisfy({ $0.0.1.minY < $0.1.1.minY }) else { return }
        let session = UUID().uuidString
        var rows: [ParagraphDragRow] = []
        for (index, geometry) in geometries.enumerated() {
            let bottom = index + 1 < geometries.count ? geometries[index + 1].1.minY : geometry.1.maxY + 2
            let frame = NSRect(x: 0, y: geometry.1.minY, width: width, height: max(1, bottom - geometry.1.minY))
            let image = NSImage(size: frame.size)
            rows.append(ParagraphDragRow(id: session + ":" + String(geometry.0), sourceIndex: geometry.0, image: image, frame: frame, photoRect: geometry.2, contentRect: geometry.1, hoverPanel: textView.paragraphHoverPanel(for: geometry.1)))
        }
        paragraphReorderDocument = document
        paragraphReorderMode = mode
        paragraphReorderAttributes = NSAttributedString(attributedString: storage)
        paragraphReorderWidth = width
        let model = host.presentation
        model.rows = rows; model.width = width; model.top = rows.first?.frame.minY ?? 0
        model.background = textView.backgroundColor; model.committed = false; model.snapshotsPrepared = false
        let capturedMode = mode
        model.begin = { [weak self] in
            guard let self else { return false }
            guard self.allowsParagraphReordering, self.isEditable, MarkdownEditing.sameText(self.text, document.source),
                  self.mode == capturedMode, !self.textView.hasMarkedText() else { return false }
            return self.prepareParagraphSnapshots()
        }
        model.move = { [weak self] id, destination in
            guard let self, self.mode == capturedMode else { return false }
            return self.moveParagraph(id, before: destination, in: document)
        }
        model.end = { [weak self] in
            self?.paragraphReorderAttributes = nil
            self?.scheduleParagraphReorderRefresh()
        }
        model.previewPhoto = { [weak self] id in
            guard let self, self.mode == .render, !self.compactsImages, document.ranges.indices.contains(id), MarkdownEditing.sameText(self.text, document.source),
                  let image = self.renderedImages.first(where: { NSIntersectionRange($0.reference.sourceRange, document.ranges[id]).length > 0 }) else { return }
            self.beginPhotoInteraction(image.range); self.previewPhoto(image.range)
        }
        host.frame = NSRect(x: 0, y: 0, width: width, height: max(textView.bounds.height, rows.last?.frame.maxY ?? 0))
        model.canvasHeight = host.frame.height
        host.isHidden = false
    }

    /// Capture only when picking up a block; typing never rasterizes the document.
    @available(macOS 27, *)
    private func prepareParagraphSnapshots() -> Bool {
        guard let host = paragraphReorderHost as? ParagraphReorderHostingView else { return false }
        if host.presentation.snapshotsPrepared { return true }
        host.isHidden = true
        textView.isCapturingReorderSnapshot = true
        defer { host.isHidden = false; textView.isCapturingReorderSnapshot = false; textView.reorderSnapshotHighlightRect = nil }
        var rows = host.presentation.rows
        for index in rows.indices {
            if rows[index].photoRect != nil, let document = paragraphReorderDocument,
               document.ranges.indices.contains(rows[index].sourceIndex),
               let photo = renderedImages.first(where: {
                   NSIntersectionRange($0.reference.sourceRange, document.ranges[rows[index].sourceIndex]).length > 0
               }), photo.range.location < (textView.textStorage?.length ?? 0),
               let attachment = textView.textStorage?.attribute(.attachment, at: photo.range.location, effectiveRange: nil) as? NSTextAttachment {
                rows[index].photoImage = attachment.image
            }
            // Photos already have the original attachment image. The overlay
            // renders it directly; rasterizing a full photo row delays pickup.
            if rows[index].photoImage != nil { continue }
            let frame = rows[index].snapshotRect
            textView.reorderSnapshotHighlightRect = rows[index].id == host.presentation.liftedID && rows[index].photoRect == nil
                ? rows[index].hoverPanel : nil
            guard let bitmap = textView.bitmapImageRepForCachingDisplay(in: frame) else { return false }
            textView.cacheDisplay(in: frame, to: bitmap)
            let image = NSImage(size: frame.size); image.addRepresentation(bitmap)
            rows[index].image = image
        }
        host.presentation.rows = rows
        host.presentation.snapshotsPrepared = true
        return true
    }

    @discardableResult
    func moveParagraph(_ id: Int, before destination: Int?, in document: ParagraphReorderDocument) -> Bool {
        guard allowsParagraphReordering, isEditable, mode != .lists, MarkdownEditing.sameText(text, document.source),
              !textView.hasMarkedText(), let moved = document.moving(id, before: destination) else { return false }
        return applyFormattingChange(.init(range: NSRange(location: 0, length: text.utf16.count), replacement: moved.text),
                                     selection: moved.selection, name: "Move Paragraph")
    }

    // MARK: - Photo Interaction, Drag & Drop, and Keyboard Navigation

    var hasImageAuthorization: Bool {
        imageReferenceAllowed != nil || imageDestinationAllowed != nil
    }

    var hasImagePreviewHandler: Bool {
        onImageReferencePreview != nil || onImagePreview != nil
    }

    func isImageReferenceAuthorized(_ reference: MarkdownImageReference) -> Bool {
        if let imageReferenceAllowed { return imageReferenceAllowed(reference) }
        return imageDestinationAllowed?(reference.destination) ?? false
    }

    func loadImage(for reference: MarkdownImageReference) -> NSImage? {
        if let imageReferenceProvider { return imageReferenceProvider(reference) }
        return imageProvider?(reference.destination)
    }

    func beginPhotoInteraction(_ range: NSRange) {
        guard mode == .render, let image = renderedImages.first(where: { $0.range == range }), !textView.hasMarkedText() else { return }
        photoDragSnapshot = (text, range, image.reference.sourceRange,
            MarkdownImageParser.blockInsertionLocations(in: text, recognizesFrontmatter: recognizesFrontmatter,
                                                        recognizesObsidianEmbeds: recognizesObsidianEmbeds))
    }

    func previewPhoto(_ range: NSRange) {
        guard mode == .render, let snapshot = photoDragSnapshot, MarkdownEditing.sameText(snapshot.source, text),
              let image = renderedImages.first(where: { $0.range == range && $0.reference.sourceRange == snapshot.reference }) else { return }
        if let onImageReferencePreview {
            onImageReferencePreview(image.reference)
        } else {
            onImagePreview?(image.reference.destination)
        }
    }

    private struct PhotoMenuContext {
        let source: String
        let reference: NSRange
        let session: UUID
    }

    func photoDeleteMenuItem(at point: NSPoint) -> NSMenuItem? {
        guard mode == .render, let image = renderedImages.first(where: {
            textView.boundingRect(for: $0.range)?.contains(point) == true
        }) else { return nil }
        let item = NSMenuItem(title: "Delete", action: #selector(deletePhotoFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = PhotoMenuContext(source: text, reference: image.reference.sourceRange, session: photoMenuSession)
        item.isEnabled = isEditable && !textView.hasMarkedText()
        return item
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(editLinkFromMenu(_:)) { return validateEditLinkItem(item) }
        guard item.action == #selector(deletePhotoFromMenu(_:)) else { return true }
        guard let context = item.representedObject as? PhotoMenuContext else { return false }
        return isEditable && mode == .render && !textView.hasMarkedText()
            && context.session == photoMenuSession && MarkdownEditing.sameText(context.source, text)
            && renderedImages.contains(where: { $0.reference.sourceRange == context.reference })
    }

    @objc private func deletePhotoFromMenu(_ item: NSMenuItem) {
        guard isEditable, mode == .render, !textView.hasMarkedText(),
              let context = item.representedObject as? PhotoMenuContext,
              context.session == photoMenuSession, MarkdownEditing.sameText(context.source, text),
              let image = renderedImages.first(where: { $0.reference.sourceRange == context.reference }),
              let range = photoDeletionRange(image.range, source: text) else { return }
        applyFormattingChange(.init(range: range, replacement: ""),
                              selection: NSRange(location: range.location, length: 0), name: "Delete Photo")
        textView.window?.makeFirstResponder(activeEditorResponder)
    }

    /// One source edit, one Undo. A stale source, read-only editor, or unsafe
    /// boundary refuses the move without mutating anything.
    @discardableResult
    func movePhoto(_ range: NSRange, in snapshot: String, to location: Int) -> Bool {
        guard imagesEnabled, allowsPhotoReordering, isEditable, mode == .render, !textView.hasMarkedText(), MarkdownEditing.sameText(text, snapshot),
              renderedImages.contains(where: { $0.reference.sourceRange == range }),
              MarkdownImageParser.blockInsertionLocations(in: snapshot, recognizesFrontmatter: recognizesFrontmatter,
                                                          recognizesObsidianEmbeds: recognizesObsidianEmbeds).contains(location) else { return false }
        let ns = snapshot as NSString
        let line = ns.lineRange(for: range)
        let prefix = ns.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let suffix = ns.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range)))
        let removal = prefix.trimmingCharacters(in: .whitespaces).isEmpty && suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? line : range
        guard location < removal.location || location > NSMaxRange(removal) else { return false }
        let reference = ns.substring(with: range)
        let remaining = ns.replacingCharacters(in: removal, with: "") as NSString
        let target = location > NSMaxRange(removal) ? location - removal.length : location
        let newline = snapshot.contains("\r\n") ? "\r\n" : snapshot.contains("\r") ? "\r" : "\n"
        let before = remaining.substring(to: target), after = remaining.substring(from: target)
        let leading = before.isEmpty || before.hasSuffix(newline) ? "" : newline
        let trailing = after.isEmpty || after.hasPrefix(newline) ? "" : newline
        let result = before + leading + reference + trailing + after
        let refs = MarkdownImageParser.references(in: result, recognizesFrontmatter: recognizesFrontmatter,
                                                  recognizesObsidianEmbeds: recognizesObsidianEmbeds)
        let originalRefs = MarkdownImageParser.references(in: snapshot, recognizesFrontmatter: recognizesFrontmatter,
                                                          recognizesObsidianEmbeds: recognizesObsidianEmbeds)
        // Reparse the proposed source: every photo must still be recognized,
        // and the moved reference must be intact at its new standalone position.
        let newLocation = target + leading.utf16.count
        // Sorted by code units: `<` on String would order canonical equivalents as equal.
        let signatures = { (list: [MarkdownImageReference]) in
            list.map { $0.destination + "\u{0}" + $0.altText }.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        }
        guard !MarkdownEditing.sameText(result, snapshot), refs.count == originalRefs.count,
              zip(signatures(refs), signatures(originalRefs)).allSatisfy({ MarkdownEditing.sameText($0, $1) }),
              refs.contains(where: { $0.sourceRange == NSRange(location: newLocation, length: range.length) && $0.isTopLevelImageLine }) else { return false }
        applyFormattingChange(.init(range: NSRange(location: 0, length: ns.length), replacement: result),
                              selection: NSRange(location: newLocation + range.length, length: 0), name: "Move Photo")
        placeCaretAfterPhoto(endingAt: newLocation + range.length)
        if let placed = renderedImages.first(where: { $0.reference.sourceRange == NSRange(location: newLocation, length: range.length) }) {
            textView.animatePhotoInsertion(placed.range)
        }
        return true
    }

    func updatePhotoDrag(at point: NSPoint, commit: Bool) {
        guard imagesEnabled, allowsPhotoReordering, isEditable, mode == .render, let snapshot = photoDragSnapshot,
              MarkdownEditing.sameText(snapshot.source, text) else { textView.clearPhotoDragPresentation(); return }
        if !commit { textView.showPhotoDragPreview(snapshot.rendered, at: point) }
        guard textView.visibleRect.insetBy(dx: -8, dy: -8).contains(point) else { textView.clearPhotoDropGap(animated: true); return }
        guard let target = photoDropTarget(at: point, locations: snapshot.locations) else { return }
        if commit {
            // Resolve in the collapsed layout, then restore before applying the source edit.
            textView.clearPhotoDragPresentation()
            _ = movePhoto(snapshot.reference, in: snapshot.source, to: target.source)
        }
        else { textView.showPhotoDropGap(source: target.source, rendered: mode.usesRenderedText ? renderedPosition(fromSource: target.source) : target.source, marker: target.marker, pointerY: point.y) }
    }


    /// Shared geometry for the hover marker and the committed source position.
    /// Horizontal movement never selects a character inside a line.
    func photoDropTarget(at point: NSPoint, locations: [Int]) -> (source: Int, marker: NSRect)? {
        if let source = textView.photoDropGapSource, locations.contains(source),
           let marker = textView.photoDropIndicator,
           textView.isInsidePhotoDropGap(point.y) {
            return (source, marker)
        }
        let length = textView.string.utf16.count
        let origin = textView.textContainerOrigin
        let candidates: [(source: Int, y: CGFloat)] = locations.compactMap { source in
            if source == textView.photoDropGapSource, let marker = textView.photoDropIndicator { return (source, marker.midY) }
            if length == 0 { return (source, origin.y) }
            let rendered = min(length, max(0, mode.usesRenderedText ? renderedPosition(fromSource: source) : source))
            if let caret = textView.insertionRect(at: rendered) {
                // At EOF without a final return, the drop belongs below the last line.
                let endsInReturn = textView.string.hasSuffix("\n") || textView.string.hasSuffix("\r")
                return (source, rendered == length && !endsInReturn ? caret.maxY : caret.minY)
            }
            guard let rect = textView.boundingRect(for: NSRange(location: min(rendered, length - 1), length: 1)) else { return nil }
            return (source, rendered == length ? rect.maxY : rect.minY)
        }
        guard let closest = candidates.min(by: { abs($0.y - point.y) < abs($1.y - point.y) }) else { return nil }
        if closest.source == textView.photoDropGapSource, let marker = textView.photoDropIndicator { return (closest.source, marker) }
        return (closest.source, NSRect(x: origin.x, y: closest.y - 1.5,
            width: max(40, textView.bounds.width - 2 * origin.x), height: 3))
    }

    @discardableResult
    func updateFileDrop(at point: NSPoint, commit: Bool) -> Bool {
        fileDropInsertionLocation = nil
        guard imagesEnabled, isEditable, !textView.hasMarkedText() else { textView.clearPhotoDropGap(); return false }
        guard photoDropsAtBlockBoundaries else {
            if commit { textView.setSelectedRange(NSRange(location: textView.characterIndexForInsertion(at: point), length: 0)) }
            return true
        }
        if !(fileDropSnapshot.map { MarkdownEditing.sameText($0.source, text) } ?? false) {
            textView.clearPhotoDropGap()
            let locations = MarkdownImageParser.blockInsertionLocations(in: text, recognizesFrontmatter: recognizesFrontmatter,
                                                                        recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            fileDropSnapshot = (text, locations)
        }
        guard let snapshot = fileDropSnapshot,
              let target = photoDropTarget(at: point, locations: snapshot.locations) else { return false }
        if commit {
            // Retain the exact source boundary: rendered positions may be many-to-one.
            fileDropInsertionLocation = target.source
            textView.clearPhotoDropGap()
        } else {
            textView.showPhotoDropGap(source: target.source, rendered: mode.usesRenderedText ? renderedPosition(fromSource: target.source) : target.source, marker: target.marker, pointerY: point.y)
        }
        return true
    }

    func endFileDrop() {
        textView?.clearPhotoDropGap()
        fileDropSnapshot = nil
        fileDropInsertionLocation = nil
    }

    /// UTF-16 source insertion location, captured before a host opens a picker.
    /// The selection in source coordinates.
    var sourceSelectedRange: NSRange { sourceRange(fromRendered: textView.selectedRange()) }
    public var sourceInsertionLocation: Int { fileDropInsertionLocation ?? sourceRange(fromRendered: textView.selectedRange()).location }

    /// Insert host-imported relative image references as one source Undo action.
    /// The host owns file publication; a false result lets it roll back new files.
    @discardableResult
    public func insertPhotos(_ destinations: [String]) -> Bool {
        guard imagesEnabled, isEditable, isViewLoaded, !textView.hasMarkedText(),
              !destinations.isEmpty else { return false }
        let before = text
        let locations = MarkdownImageParser.blockInsertionLocations(in: before, recognizesFrontmatter: recognizesFrontmatter,
                                                                    recognizesObsidianEmbeds: recognizesObsidianEmbeds)
        let cursor = sourceInsertionLocation
        guard MarkdownImageParser.allowsBlockInsertion(in: before, at: cursor,
                                                       recognizesObsidianEmbeds: recognizesObsidianEmbeds) else { return false }
        guard let location = locations.min(by: { abs($0 - cursor) < abs($1 - cursor) }),
              MarkdownImageParser.allowsBlockInsertion(in: before, at: location,
                                                       recognizesObsidianEmbeds: recognizesObsidianEmbeds) else { return false }
        let ns = before as NSString
        let prefix = ns.substring(to: location), suffix = ns.substring(from: location)
        let newline = before.contains("\r\n") ? "\r\n" : before.contains("\r") ? "\r" : "\n"
        let leading = prefix.isEmpty || prefix.hasSuffix(newline) ? "" : newline
        let trailing = suffix.isEmpty || suffix.hasPrefix(newline) ? "" : newline
        let markup = destinations.map { "![](\($0))" }.joined(separator: newline)
        let originalImages = MarkdownImageParser.references(in: before, recognizesFrontmatter: recognizesFrontmatter,
                                                            recognizesObsidianEmbeds: recognizesObsidianEmbeds)
        for separator in [leading, leading + newline] {
            let inserted = separator + markup + trailing
            let after = prefix + inserted + suffix
            let images = MarkdownImageParser.references(in: after, recognizesFrontmatter: recognizesFrontmatter,
                                                        recognizesObsidianEmbeds: recognizesObsidianEmbeds)
            let start = location + separator.utf16.count
            let added = images.filter { $0.sourceRange.location >= start && NSMaxRange($0.sourceRange) <= start + markup.utf16.count }
            guard added.map(\.destination) == destinations, added.allSatisfy(\.isTopLevelImageLine),
                  originalImages.allSatisfy({ original in
                      let expected = NSRange(location: original.sourceRange.location + (original.sourceRange.location >= location ? inserted.utf16.count : 0), length: original.sourceRange.length)
                      return images.contains { $0.sourceRange == expected && $0.destination == original.destination && $0.altText == original.altText }
                  }) else { continue }
            let end = start + markup.utf16.count
            applyFormattingChange(.init(range: NSRange(location: location, length: 0), replacement: inserted),
                                  selection: NSRange(location: end, length: 0), name: "Insert Photos")
            return MarkdownEditing.sameText(text, after)
        }
        return false
    }

    /// A replaced source range (typing over a selection, paste, replace, a composition,
    /// a deletion) that takes the line break after a standalone photo line, or before one,
    /// would join other text onto the photo's line. A photo that was a line of its own
    /// (`isTopLevelImageLine`, which allows spaces around it) and lies outside the range stays
    /// one: a line break goes between it and the text that would join it. A photo that shared
    /// its line with other text gets none. Returns the replacement to use and how many code
    /// units it added before the original.
    func keepingPhotoLines(_ range: NSRange, _ replacement: String, in source: String) -> (replacement: String, leading: Int)? {
        guard mode == .render, range.length > 0, !renderedImages.isEmpty else { return nil }
        let ns = source as NSString
        guard NSMaxRange(range) <= ns.length else { return nil }
        let newline = source.contains("\r\n") ? "\r\n" : source.contains("\r") ? "\r" : "\n"
        func isBreak(_ unit: unichar) -> Bool { unit == 10 || unit == 13 }
        func hasText(_ string: String) -> Bool { !string.trimmingCharacters(in: .whitespaces).isEmpty }
        /// The text from `location` to the next line break (or the end).
        func restOfLine(from location: Int) -> String {
            var end = location
            while end < ns.length, !isBreak(ns.character(at: end)) { end += 1 }
            return ns.substring(with: NSRange(location: location, length: end - location))
        }
        /// The text from the previous line break (or the start) to `location`.
        func lineBefore(_ location: Int) -> String {
            var start = location
            while start > 0, !isBreak(ns.character(at: start - 1)) { start -= 1 }
            return ns.substring(with: NSRange(location: start, length: location - start))
        }
        func firstLine(_ string: String) -> String {
            String(string.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" })
        }
        func lastLine(_ string: String) -> String {
            String(string.reversed().prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }.reversed())
        }
        var leading = "", trailing = ""
        for image in renderedImages where image.reference.isTopLevelImageLine {
            let reference = image.reference.sourceRange
            guard NSIntersectionRange(reference, range).length == 0 else { continue }
            // The range starts after the photo on its line and takes that line's break.
            let lineEnd = NSMaxRange(reference) + (restOfLine(from: NSMaxRange(reference)) as NSString).length
            if range.location >= NSMaxRange(reference), range.location <= lineEnd, NSMaxRange(range) > lineEnd {
                let joined = firstLine(replacement)
                    + (replacement.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) ? "" : restOfLine(from: NSMaxRange(range)))
                if hasText(joined) { leading = newline }
            }
            // The range ends before the photo on its line and takes the break before it.
            let lineStart = reference.location - (lineBefore(reference.location) as NSString).length
            if NSMaxRange(range) <= reference.location, NSMaxRange(range) >= lineStart, range.location < lineStart {
                let joined = (replacement.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) ? "" : lineBefore(range.location))
                    + lastLine(replacement)
                // Spaces alone would indent the photo's line: four columns or a tab make it
                // an indented code block, and the photo would stop being one.
                let indent = joined + ns.substring(with: NSRange(location: NSMaxRange(range), length: reference.location - NSMaxRange(range)))
                let indentsToCode = !joined.isEmpty && !hasText(joined) && (indent.contains("\t") || indent.utf16.count >= 4)
                if hasText(joined) || indentsToCode { trailing = newline }
            }
        }
        guard !leading.isEmpty || !trailing.isEmpty else { return nil }
        return (leading + replacement + trailing, leading.utf16.count)
    }

    /// Photos are single editable units in Render; typed prose starts on its
    /// own line. Source modes deliberately retain ordinary Markdown editing.
    func photoBoundaryEdit(range: NSRange, replacement: String, source: String) -> (range: NSRange, replacement: String, cursor: Int)? {
        guard mode == .render, range.length == 0, !replacement.isEmpty,
              renderedImages.contains(where: { range.location == $0.range.location || range.location == NSMaxRange($0.range) }) else { return nil }
        let newline = source.contains("\r\n") ? "\r\n" : source.contains("\r") ? "\r" : "\n"
        let isReturn = ["\n", "\r", "\r\n"].contains(replacement)
        let replacement = isReturn ? newline : replacement
        // In a list item, block quote or table cell a line break would split the
        // container: typing beside a photo there is inline text.
        if !isReturn, let image = renderedImages.first(where: {
            $0.reference.isInContainer && (range.location == $0.range.location || range.location == NSMaxRange($0.range))
        }) {
            let offset = range.location == image.range.location ? image.reference.sourceRange.location : NSMaxRange(image.reference.sourceRange)
            return (NSRange(location: offset, length: 0), replacement, offset + replacement.utf16.count)
        }
        // By code unit: `"\r\n"` is one Character, so `hasSuffix("\n")` is false for it.
        func endsInBreak(_ string: String) -> Bool { string.utf16.last.map { $0 == 10 || $0 == 13 } ?? false }
        func startsWithBreak(_ string: String) -> Bool { string.utf16.first.map { $0 == 10 || $0 == 13 } ?? false }
        for image in renderedImages {
            if range.location == image.range.location {
                let offset = image.reference.sourceRange.location
                let prefix = (source as NSString).substring(to: offset)
                let leading = prefix.isEmpty || endsInBreak(prefix) ? "" : newline
                let inserted = leading + replacement + (endsInBreak(replacement) ? "" : newline)
                return (NSRange(location: offset, length: 0), inserted, isReturn ? offset + leading.utf16.count : offset + leading.utf16.count + replacement.utf16.count)
            }
            if range.location == NSMaxRange(image.range) {
                let offset = NSMaxRange(image.reference.sourceRange)
                let suffix = (source as NSString).substring(from: offset)
                let trailing = suffix.isEmpty || startsWithBreak(suffix) ? "" : newline
                // A `\r` before the next line's `\n` would join it into one CRLF.
                let replacement = replacement == "\r" && suffix.utf16.first == 10 ? "\n" : replacement
                let inserted = (startsWithBreak(replacement) ? "" : newline) + replacement
                return (NSRange(location: offset, length: 0), inserted + trailing, offset + inserted.utf16.count)
            }
        }
        return nil
    }


    /// Display-only stops: paragraph end, photo before/after, next paragraph start.
    func handlePhotoCommand(_ command: String) -> Bool {
        guard mode == .render, !textView.hasMarkedText(), !renderedImages.isEmpty else { return false }
        let selection = textView.selectedRange()
        let deleting = command == "deleteBackward:" || command == "deleteForward:"
        let backward = command == "deleteBackward:" || command.hasPrefix("moveLeft") || command.hasPrefix("moveUp") || command.hasPrefix("moveBackward")
        let extending = command.contains("AndModifySelection")
        guard selection.length == 0 || extending else { photoSelection = nil; return false }
        if deleting && !isEditable { return true }
        let anchor: Int
        let head: Int
        if extending, let previous = photoSelection, previous.range == selection {
            anchor = previous.anchor; head = previous.head
        } else {
            head = backward ? selection.location : NSMaxRange(selection)
            anchor = backward ? NSMaxRange(selection) : selection.location
        }
        // Give the photo at the caret priority over a preceding photo's
        // separator navigation. Authored empty lines are real caret stops.
        if deleting && backward, let image = renderedImages.first(where: { $0.range.location == head }) {
            let source = text as NSString
            let photoLine = source.lineRange(for: NSRange(location: image.reference.sourceRange.location, length: 0))
            if photoLine.location > 0, photoLine.location == image.reference.sourceRange.location {
                let previousLine = source.lineRange(for: NSRange(location: photoLine.location - 1, length: 0))
                if source.substring(with: previousLine).trimmingCharacters(in: .newlines).isEmpty {
                    let destination = renderedPosition(fromSource: previousLine.location)
                    let next = NSRange(location: destination, length: 0)
                    textView.setSelectedRange(next)
                    photoSelection = nil
                    textView.scrollRangeToVisible(next)
                    return true
                }
            }
        }
        let visible = textView.string as NSString
        func isBreak(_ index: Int) -> Bool { [10, 13].contains(visible.character(at: index)) }
        for image in renderedImages {
            let before = image.range.location, after = NSMaxRange(image.range)
            var above = before, below = after
            while above > 0 && isBreak(above - 1) { above -= 1 }
            while below < visible.length && isBreak(below) { below += 1 }
            // Authored empty lines are editable. Only display separators should
            // be traversed by the photo's two-stop caret rule.
            if deleting && backward && head > after && head <= below {
                let ns = text as NSString
                let cursor = sourceRange(fromRendered: NSRange(location: head, length: 0)).location
                let photoEnd = NSMaxRange(image.reference.sourceRange)
                if cursor > photoEnd, cursor <= ns.length {
                    let currentLine = ns.lineRange(for: NSRange(location: cursor, length: 0))
                    let emptyLine = ns.substring(with: currentLine).trimmingCharacters(in: .newlines).isEmpty
                    let previous = ns.rangeOfComposedCharacterSequence(at: cursor - 1)
                    if emptyLine, previous.location >= photoEnd,
                       ns.substring(with: previous).trimmingCharacters(in: .newlines).isEmpty {
                        photoSelection = nil
                        return false
                    }
                }
            }
            var destination: Int?
            if backward {
                if head > after && head <= below { destination = after }
                else if head == before { destination = above }
                else if head == after && !deleting { destination = before }
            } else {
                if head >= above && head < before { destination = before }
                else if head == after { destination = below }
                else if head == before && !deleting { destination = after }
            }
            if let destination {
                let next = extending ? NSRange(location: min(anchor, destination), length: abs(destination - anchor)) : NSRange(location: destination, length: 0)
                textView.setSelectedRange(next)
                photoSelection = extending ? (anchor, destination, next) : nil
                textView.scrollRangeToVisible(next)
                return true
            }
        }
        photoSelection = nil
        return false
    }

    func finishPhotoVerticalMovement(backward: Bool, previous: NSRange, extending: Bool) {
        guard mode == .render, !textView.hasMarkedText() else { return }
        let selected = textView.selectedRange()
        let head = backward ? selected.location : NSMaxRange(selected)
        let visible = textView.string as NSString
        for image in renderedImages {
            let before = image.range.location, after = NSMaxRange(image.range)
            var above = before, below = after
            while above > 0 && [10,13].contains(visible.character(at: above - 1)) { above -= 1 }
            while below < visible.length && [10,13].contains(visible.character(at: below)) { below += 1 }
            let target: Int?
            if backward && head > after && head <= below { target = after }
            else if !backward && head >= above && head < before { target = before }
            else { target = nil }
            if let target {
                let anchor = backward ? NSMaxRange(previous) : previous.location
                let range = extending ? NSRange(location: min(anchor, target), length: abs(target - anchor)) : NSRange(location: target, length: 0)
                textView.setSelectedRange(range)
                photoSelection = extending ? (anchor, target, range) : nil
                return
            }
        }
    }

    /// Remove a standalone photo line and its redundant separator, preserving
    /// inline prose and the file's authored newline convention exactly.
    func photoDeletionRange(_ rendered: NSRange, source: String) -> NSRange? {
        guard mode == .render, let image = renderedImages.first(where: { $0.range == rendered }) else { return nil }
        let ns = source as NSString, reference = image.reference.sourceRange
        let line = ns.lineRange(for: reference)
        let prefix = ns.substring(with: NSRange(location: line.location, length: reference.location - line.location))
        let suffix = ns.substring(with: NSRange(location: NSMaxRange(reference), length: NSMaxRange(line) - NSMaxRange(reference)))
        // Container prefixes belong to the removed line only when it contains
        // no authored prose besides the photo.
        let containerOnly = prefix.range(of: #"^\s*(?:>\s*)*(?:(?:[-+*]|\d+[.)])\s+)?$"#, options: .regularExpression) != nil
        guard containerOnly, suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return reference }
        let preceding = line.location > 0 ? ns.lineRange(for: NSRange(location: line.location - 1, length: 0)) : nil
        let following = NSMaxRange(line) < ns.length ? ns.lineRange(for: NSRange(location: NSMaxRange(line), length: 0)) : nil
        let blankBefore = preceding.map { ns.substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let blankAfter = following.map { ns.substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        // With prose immediately on both sides the emptied photo line itself
        // is the single required blank line (including a quote's prefix).
        if !blankBefore && !blankAfter && preceding != nil && following != nil { return reference }
        var result = line
        if NSMaxRange(line) < ns.length {
            let following = ns.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
            if ns.substring(with: following).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.length += following.length
            }
        } else if line.location > 0 {
            let preceding = ns.lineRange(for: NSRange(location: line.location - 1, length: 0))
            if ns.substring(with: preceding).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result = NSRange(location: preceding.location, length: NSMaxRange(line) - preceding.location)
            }
        }
        return result
    }

    public func refreshImages() {
        guard isViewLoaded, mode.usesRenderedText else { return }
        // Mid-composition the refresh waits for the composition to end, as link refreshes do.
        if textView.hasMarkedText() || textView.isChangingTextComposition {
            pendingImageRefresh = true
            return
        }
        pendingImageRefresh = false
        let shown = textView.selectedRange()
        let selection = sourceRange(fromRendered: shown)
        let edges = photoEdges(of: shown)
        expansionSelection = selection
        isBatchEditing = true
        let map = mode == .lists ? renderLists(source: text, selection: selection.location) : reRender(source: text)
        restoreRenderedSelection(selection, edges: edges, map: map)
        isBatchEditing = false
    }

    /// The endpoints of a rendered selection that sit at a photo's edge, by the photo's
    /// source range and the edge. The display breaks around a photo share one source
    /// offset, so such an endpoint maps back by the photo, not by the offset.
    struct PhotoEdges {
        var start: (reference: NSRange, after: Bool)?
        var end: (reference: NSRange, after: Bool)?
    }

    func photoEdges(of shown: NSRange) -> PhotoEdges? {
        guard mode == .render, !renderedImages.isEmpty else { return nil }
        func edge(_ position: Int, preferringAfter: Bool) -> (reference: NSRange, after: Bool)? {
            let after = renderedImages.first { NSMaxRange($0.range) == position }.map { (reference: $0.reference.sourceRange, after: true) }
            let before = renderedImages.first { $0.range.location == position }.map { (reference: $0.reference.sourceRange, after: false) }
            return preferringAfter ? after ?? before : before ?? after
        }
        let start = edge(shown.location, preferringAfter: shown.length == 0)
        let end = shown.length == 0 ? start : edge(NSMaxRange(shown), preferringAfter: true)
        return start == nil && end == nil ? nil : PhotoEdges(start: start, end: end)
    }

    /// Selects `selection` (source) after a render with `map`: an endpoint that was at a
    /// photo's edge (`edges`) goes to that edge of the same photo when it is still drawn.
    func restoreRenderedSelection(_ selection: NSRange, edges: PhotoEdges?, map: PositionMap) {
        restoreRenderedSelection(selection, edges: edges) { map.renderedPosition(fromSource: $0) }
    }

    /// As above, mapping an endpoint that is not at a photo's edge with `position`; each
    /// endpoint is placed on its own, so a raw block at one end leaves the other's photo edge.
    func restoreRenderedSelection(_ selection: NSRange, edges: PhotoEdges?, position mapped: (Int) -> Int) {
        func position(_ edge: (reference: NSRange, after: Bool)?) -> Int? {
            guard mode == .render, let edge,
                  let image = renderedImages.first(where: { $0.reference.sourceRange == edge.reference }) else { return nil }
            return edge.after ? NSMaxRange(image.range) : image.range.location
        }
        let length = (textView.string as NSString).length
        let start = min(length, max(0, position(edges?.start) ?? mapped(selection.location)))
        let end = min(length, max(start, position(edges?.end) ?? mapped(NSMaxRange(selection))))
        textView.setSelectedRange(NSRange(location: start, length: end - start))
    }
}

// MARK: - NSDraggingSource

/// MacEditorViewController participates in the macOS drag-and-drop system as a drag source.
/// Currently used for intra-editor block reordering initiated by gesture.
extension MacEditorViewController: NSDraggingSource {
    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        return .move
    }
}
#endif
