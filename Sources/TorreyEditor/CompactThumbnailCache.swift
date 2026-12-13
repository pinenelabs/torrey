//
//  CompactThumbnailCache.swift
//  TorreyEditor
//
//  The small square bitmaps `.compact` photo lines draw in their slot.
//

#if os(macOS)
import AppKit

/// Square thumbnails of the host's images, each made once and drawn from then on.
///
/// A thumbnail is keyed by the image object it was made from and its side in pixels, so a
/// re-render that gets the same image object back for a slot of the same size reuses it
/// and decodes or scales nothing. A host whose image changes must therefore hand back a
/// new image object: one altered in place keeps its old thumbnail. The cache keeps only a
/// weak reference to that image, never the image itself. It holds `limit` thumbnails,
/// dropping the least recently used first, and more only while one render asks for more:
/// a thumbnail the render in progress has used is never dropped, so a document with more
/// photos than `limit` does not remake them on every render.
@MainActor
final class CompactThumbnailCache {
    private struct Key: Hashable {
        let image: ObjectIdentifier
        let pixels: Int
    }

    private struct Entry {
        /// The image the thumbnail was made from. An identifier alone could name a new image
        /// at a freed one's address, so a hit also checks that this is still the same object.
        weak var source: NSImage?
        let thumbnail: CGImage
        var lastUse: Int
    }

    /// The most thumbnails kept. At the default size and scale each takes a few kilobytes.
    let limit: Int
    private var entries: [Key: Entry] = [:]
    private var clock = 0
    /// The clock when the render in progress began (`beginRender()`).
    private var renderStart = 0
    /// How many thumbnails have been made, for tests: a hit makes none.
    private(set) var madeCount = 0

    init(limit: Int = 256) {
        self.limit = max(1, limit)
    }

    var count: Int { entries.count }

    /// Marks the start of a render: thumbnails used from here on outlive `limit` until the
    /// next render begins.
    func beginRender() {
        renderStart = clock
    }

    /// The thumbnail of `image` that is `pixels` square: its centre, cropped to a square and
    /// scaled to fill. Nil when `image` has nothing to draw (no size, or no representation).
    func thumbnail(of image: NSImage, pixels: Int) -> CGImage? {
        guard pixels > 0 else { return nil }
        clock &+= 1
        let key = Key(image: ObjectIdentifier(image), pixels: pixels)
        if var entry = entries[key], entry.source === image {
            entry.lastUse = clock
            entries[key] = entry
            return entry.thumbnail
        }
        guard let thumbnail = Self.makeThumbnail(of: image, pixels: pixels) else { return nil }
        madeCount += 1
        entries[key] = Entry(source: image, thumbnail: thumbnail, lastUse: clock)
        evict()
        return thumbnail
    }

    private func evict() {
        guard entries.count > limit else { return }
        // Thumbnails of images that are gone can never be hit again.
        entries = entries.filter { $0.value.source != nil }
        guard entries.count > limit else { return }
        // Oldest first, and never one the render in progress has used.
        let droppable = entries.filter { $0.value.lastUse <= renderStart }.sorted { $0.value.lastUse < $1.value.lastUse }
        for (key, _) in droppable.prefix(entries.count - limit) { entries.removeValue(forKey: key) }
    }

    /// Draws the centred square of `image` into a `pixels`-square sRGB bitmap.
    static func makeThumbnail(of image: NSImage, pixels: Int) -> CGImage? {
        let size = image.size
        guard pixels > 0, size.width > 0, size.height > 0, !image.representations.isEmpty, image.isValid,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let side = min(size.width, size.height)
        let crop = NSRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: crop, operation: .copy, fraction: 1,
                   respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        return context.makeImage()
    }
}
#endif
