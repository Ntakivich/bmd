import Foundation

public enum DiskLabel: String, Codable, Sendable {
    /// Regenerable or ownerless data; pre-selected for trashing.
    case safe
    /// Deleting has a consequence the user must judge; never pre-selected.
    case attention
}

/// One item surfaced by the DISK section.
public struct DiskFinding: Identifiable, Sendable, Equatable {
    public enum Source: Sendable, Hashable {
        case rule(String)
        case orphan(bundleID: String)
        case heuristic(String)
    }

    public var id: String { path }
    public let path: String
    public let title: String
    public let category: String
    public let label: DiskLabel
    public let explanation: String
    public let size: Int64
    /// Newest modification inside the item.
    public let modified: Date?
    /// False when bmd only points at the item (needs admin rights, or a tool must do the cleanup).
    public let trashable: Bool
    /// A command that cleans this up better than deleting files, if any.
    public let command: String?
    public let source: Source
    /// The app an item belongs to, for leftovers: findings with the same owner are shown together.
    public let owner: String?
    /// When the app (for apps) or its owner was last seen in use, when known.
    public let lastUsed: Date?

    public init(
        path: String, title: String, category: String, label: DiskLabel, explanation: String, size: Int64,
        modified: Date?, trashable: Bool, command: String?, source: Source, owner: String? = nil, lastUsed: Date? = nil
    ) {
        self.path = path
        self.title = title
        self.category = category
        self.label = label
        self.explanation = explanation
        self.size = size
        self.modified = modified
        self.trashable = trashable
        self.command = command
        self.source = source
        self.owner = owner
        self.lastUsed = lastUsed
    }
}
