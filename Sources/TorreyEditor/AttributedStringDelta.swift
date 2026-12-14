#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// The one replacement that turns a shown attributed string into a new one,
/// leaving their common beginning and end alone.
///
/// A Render pass makes the whole display again, but a keystroke changes a few
/// characters of it. Installing only this replacement keeps the text storage
/// equal to the new display while TextKit keeps every paragraph it has laid
/// out outside the change.
public nonisolated struct AttributedStringDelta {
    /// The range of the old string to replace.
    public let range: NSRange
    /// The range of the new string that replaces it.
    public let replacement: NSRange

    /// Nil when the strings are equal (characters and attributes).
    ///
    /// Attribute values compare with `isEqual`. Two plain image attachments
    /// are also the same when they show the same image object at the same
    /// bounds, since every render makes its attachments anew.
    public init?(from old: NSAttributedString, to new: NSAttributedString) {
        let oldText = old.string as NSString, newText = new.string as NSString
        let oldLength = oldText.length, newLength = newText.length
        let shorter = min(oldLength, newLength)
        // Compare in fixed 4 KB UTF-16 chunks so a keystroke in a multi-megabyte
        // document never allocates megabytes of temporary character buffers.
        let chunkSize = 2048
        let bufferLength = min(chunkSize, shorter)
        var oldChunk = [unichar](repeating: 0, count: bufferLength)
        var newChunk = [unichar](repeating: 0, count: bufferLength)

        var prefix = 0
        while prefix < shorter {
            let count = min(chunkSize, shorter - prefix)
            oldText.getCharacters(&oldChunk, range: NSRange(location: prefix, length: count))
            newText.getCharacters(&newChunk, range: NSRange(location: prefix, length: count))
            var matched = 0
            while matched < count, oldChunk[matched] == newChunk[matched] { matched += 1 }
            prefix += matched
            if matched < count { break }
        }
        prefix = Self.sharedAttributePrefix(old, new, limit: prefix)
        if prefix == oldLength, prefix == newLength { return nil }

        let maxSuffix = shorter - prefix
        var suffix = 0
        while suffix < maxSuffix {
            let count = min(chunkSize, maxSuffix - suffix)
            oldText.getCharacters(&oldChunk, range: NSRange(location: oldLength - suffix - count, length: count))
            newText.getCharacters(&newChunk, range: NSRange(location: newLength - suffix - count, length: count))
            var matched = 0
            while matched < count, oldChunk[count - 1 - matched] == newChunk[count - 1 - matched] { matched += 1 }
            suffix += matched
            if matched < count { break }
        }
        suffix = Self.sharedAttributeSuffix(old, new, limit: suffix)

        // Never split a composed character sequence in either string.
        var start = prefix, oldEnd = oldLength - suffix, newEnd = newLength - suffix
        while start > 0 {
            let boundary = min(start < oldLength ? oldText.rangeOfComposedCharacterSequence(at: start).location : start,
                               start < newLength ? newText.rangeOfComposedCharacterSequence(at: start).location : start)
            if boundary == start { break }
            start = boundary
        }
        while oldEnd < oldLength {
            let oldSequence = oldText.rangeOfComposedCharacterSequence(at: oldEnd)
            let newSequence = newText.rangeOfComposedCharacterSequence(at: newEnd)
            if oldSequence.location == oldEnd, newSequence.location == newEnd { break }
            let step = max(NSMaxRange(oldSequence) - oldEnd, NSMaxRange(newSequence) - newEnd)
            oldEnd += step
            newEnd += step
        }
        range = NSRange(location: start, length: oldEnd - start)
        replacement = NSRange(location: start, length: newEnd - start)
    }

    /// How many leading code units, at most `limit`, carry equal attributes.
    private static func sharedAttributePrefix(_ old: NSAttributedString, _ new: NSAttributedString, limit: Int) -> Int {
        let a = old as CFAttributedString, b = new as CFAttributedString
        var location = 0
        while location < limit {
            var oldRun = CFRange(), newRun = CFRange()
            guard sameAttributes(CFAttributedStringGetAttributes(a, location, &oldRun),
                                 CFAttributedStringGetAttributes(b, location, &newRun)) else { break }
            location = min(oldRun.location + oldRun.length, newRun.location + newRun.length)
        }
        return min(location, limit)
    }

    /// How many trailing code units, at most `limit`, carry equal attributes.
    private static func sharedAttributeSuffix(_ old: NSAttributedString, _ new: NSAttributedString, limit: Int) -> Int {
        let a = old as CFAttributedString, b = new as CFAttributedString
        let oldLength = old.length, newLength = new.length
        var count = 0
        while count < limit {
            var oldRun = CFRange(), newRun = CFRange()
            guard sameAttributes(CFAttributedStringGetAttributes(a, oldLength - count - 1, &oldRun),
                                 CFAttributedStringGetAttributes(b, newLength - count - 1, &newRun)) else { break }
            count = min(oldLength - oldRun.location, newLength - newRun.location)
        }
        return min(count, limit)
    }

    /// Compares the runs' own dictionaries: a render has thousands of runs,
    /// and bridging each to a Swift dictionary costs more than comparing it.
    private static func sameAttributes(_ a: CFDictionary?, _ b: CFDictionary?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        if a === b || CFEqual(a, b) { return true }
        let x = a as NSDictionary, y = b as NSDictionary
        guard x.count == y.count else { return false }
        for (key, value) in x {
            guard let other = y[key] else { return false }
            if (value as AnyObject).isEqual(other) { continue }
            guard key as? NSAttributedString.Key == .attachment,
                  let first = value as? NSTextAttachment, let second = other as? NSTextAttachment,
                  sameAttachment(first, second) else { return false }
        }
        return true
    }

    /// Plain attachments of one image object: a checkbox, or a photo its host
    /// caches. (Reading `fileWrapper` would encode the image to make one.)
    private static func sameAttachment(_ a: NSTextAttachment, _ b: NSTextAttachment) -> Bool {
        type(of: a) == NSTextAttachment.self && type(of: b) == NSTextAttachment.self
            && a.bounds == b.bounds && a.image != nil && a.image === b.image
    }
}
