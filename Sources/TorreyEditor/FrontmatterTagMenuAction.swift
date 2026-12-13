import Foundation

/// Commands offered by a rendered tag bubble in an editable document.
public enum FrontmatterTagMenuAction: String, CaseIterable {
    case edit = "Edit"
    case select = "Select"
    case delete = "Delete"

    /// Selection to give the document editor for a non-destructive command.
    public func selection(for label: NSRange, insertionOffset: Int) -> NSRange? {
        switch self {
        case .edit: NSRange(location: min(max(label.location, insertionOffset), NSMaxRange(label)), length: 0)
        case .select: label
        case .delete: nil
        }
    }
}
