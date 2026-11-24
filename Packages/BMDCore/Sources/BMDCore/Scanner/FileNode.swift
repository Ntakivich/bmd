import Foundation

/// One entry in the scanned size tree.
///
/// Only directories and files at or above the scan's size floor are kept as nodes;
/// everything smaller is rolled into its parent's totals.
///
/// Nodes are built by the scanner and are immutable once a `ScanResult` is returned,
/// which is what makes sharing them across threads safe.
public final class FileNode: @unchecked Sendable {
    public let name: String
    public let isDirectory: Bool
    public private(set) weak var parent: FileNode?

    /// Allocated bytes of the whole subtree (or of the file itself).
    public internal(set) var size: Int64 = 0
    /// The file system's number for this entry: stays the same when it is moved or written to,
    /// and differs when something else has taken its place.
    public internal(set) var fileID: UInt64 = 0
    /// Number of files in the subtree (1 for a file node).
    public internal(set) var fileCount: Int = 0
    /// Newest modification time in the subtree, seconds since 1970. 0 when empty.
    public internal(set) var newest: Int64 = 0
    /// Newest modification time among this directory's own files and the
    /// subdirectories that were too small to keep as nodes.
    public internal(set) var newestLocal: Int64 = 0
    /// Kept children, largest first.
    public internal(set) var children: [FileNode] = []
    /// Children below the size floor, kept only for directories listed in
    /// `ScanOptions.listAllChildrenOf` (per-app data folders, where small entries
    /// still say which apps left something behind). Not part of `children`, so rules
    /// and heuristics never see them.
    public internal(set) var minorChildren: [FileNode] = []
    /// Set by the scanner for directories listed in `ScanOptions.listAllChildrenOf`.
    var listsAllChildren = false
    /// This directory or one kept below it lists all children; kept whatever its size so the listing stays reachable.
    var holdsListing = false

    /// `children` plus `minorChildren`.
    public var allChildren: [FileNode] { children + minorChildren }
    /// Names from `ScanOptions.markerNames` found directly inside this directory.
    public internal(set) var markers: [String] = []

    init(name: String, isDirectory: Bool, parent: FileNode?) {
        self.name = name
        self.isDirectory = isDirectory
        self.parent = parent
    }

    /// Absolute path. The root node's name is the scan root's path.
    public var path: String {
        var parts: [String] = []
        var node: FileNode? = self
        while let current = node {
            parts.append(current.name)
            node = current.parent
        }
        let root = parts.removeLast()
        if parts.isEmpty { return root }
        let tail = parts.reversed().joined(separator: "/")
        return root.hasSuffix("/") ? root + tail : root + "/" + tail
    }

    public func child(named name: String) -> FileNode? {
        children.first { $0.name == name }
    }

    /// Follows `components` down from this node; nil if any step is missing
    /// (which also happens when that entry was below the size floor).
    public func descendant(_ components: [String]) -> FileNode? {
        var node = self
        for component in components {
            guard let next = node.child(named: component) else { return nil }
            node = next
        }
        return node
    }

    /// The node at an absolute path at or below this one.
    public func node(at path: String) -> FileNode? { DuplicateApps.node(at: path, under: self) }

    /// File numbers of the entries at `paths`, as the scan saw them. Small entries count too.
    public func fileIDs(of paths: some Sequence<String>) -> [String: UInt64] {
        let root = Array(path.utf8)
        let base = root.count == 1 ? 0 : root.count
        var found: [String: UInt64] = [:]
        for path in paths where path.utf8.starts(with: root) {
            var node: FileNode? = self
            for step in path.utf8.dropFirst(base).split(separator: UInt8(ascii: "/")) {
                let name = String(decoding: step, as: UTF8.self)
                node = node?.child(named: name) ?? node?.minorChildren.first { $0.name == name }
            }
            if let node, node !== self, node.fileID != 0 { found[path] = node.fileID }
        }
        return found
    }

    public func hasMarker(_ name: String) -> Bool {
        markers.contains(name)
    }

    /// Depth-first visit of this node and everything kept below it.
    /// Return false from `visit` to skip a node's children.
    public func walk(_ visit: (FileNode) -> Bool) {
        guard visit(self) else { return }
        for child in children { child.walk(visit) }
    }
}
