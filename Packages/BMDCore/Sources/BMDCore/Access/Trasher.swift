import Darwin
import Foundation

public struct TrashOutcome: Sendable, Equatable {
    public enum Failure: Sendable, Equatable {
        /// Refused by bmd before touching the file system.
        case refused(String)
        /// The system could not move the item (permissions, in use, missing).
        case system(String)
    }
    public let path: String
    public let failure: Failure?
    public var succeeded: Bool { failure == nil }
}

/// The only place bmd removes anything. Items are moved to the Trash, never deleted,
/// and only when they sit inside the folder the user granted and outside the never-touch list.
///
/// Time passes between a scan and the click, so what is on disk is checked again right
/// before the move: no folder on the way may have become a link, and the item must be the
/// very file or folder the scan saw. A link itself may be moved; its target stays.
public struct Trasher: Sendable {
    public let grantedRoot: String
    public let pathGuard: PathGuard
    /// File numbers the scan saw, by path (`FileNode.fileIDs`). Nil skips that check;
    /// otherwise a path missing here is refused.
    private let fileIDs: [String: UInt64]?
    /// Moves to the Trash and returns where the item went, if known.
    private let move: @Sendable (URL) throws -> URL?

    public init(
        grantedRoot: String, pathGuard: PathGuard, fileIDs: [String: UInt64]? = nil,
        move: @escaping @Sendable (URL) throws -> URL? = Trasher.systemTrash
    ) {
        self.grantedRoot = grantedRoot
        self.pathGuard = pathGuard
        self.fileIDs = fileIDs
        self.move = move
    }

    public static let systemTrash: @Sendable (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public func trash(_ paths: [String]) -> [TrashOutcome] {
        paths.map { TrashOutcome(path: $0, failure: trash($0)) }
    }

    private func trash(_ path: String) -> TrashOutcome.Failure? {
        if let reason = refusal(for: path) { return .refused(reason) }
        let before: stat
        switch inspect(path) {
        case .failure(let failure): return failure.reason
        case .success(let info): before = info
        }
        do {
            let moved = try move(URL(fileURLWithPath: path))
            // Swapped in the instant between the check and the move: it is in the Trash, so say so.
            if let moved, let after = Self.status(moved.path), after.st_dev == before.st_dev, after.st_ino != before.st_ino {
                return .refused("It was replaced while being moved, and the replacement is in the Trash now as \"\(moved.lastPathComponent)\". Put it back from there.")
            }
            return nil
        } catch {
            return .system(error.localizedDescription)
        }
    }

    /// What the text of the path alone rules out.
    func refusal(for path: String) -> String? {
        let prefix = grantedRoot == "/" ? "/" : grantedRoot + "/"
        guard path.utf8.starts(with: prefix.utf8), path.utf8.count > prefix.utf8.count else { return "Outside the folder you gave bmd access to." }
        if pathGuard.isProtected(path) { return Self.protected }
        // The granted folder may itself have been reached through a link.
        if let real = Self.realPath(grantedRoot), real != grantedRoot {
            let inside = (real == "/" ? "" : real) + "/" + String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            if pathGuard.isProtected(inside) { return Self.protected }
        }
        return nil
    }

    private static let protected = "This location is protected and is never removed by bmd."
    private static let changed = "It changed since the scan. Scan again before trashing it."

    private struct Stop: Error { var reason: TrashOutcome.Failure }

    /// Looks at what is on disk now, one step at a time and without following links.
    private func inspect(_ path: String) -> Result<stat, Stop> {
        let rootLength = grantedRoot == "/" ? 0 : grantedRoot.utf8.count
        let steps = path.utf8.dropFirst(rootLength).split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
        var current = grantedRoot == "/" ? "" : grantedRoot
        for (index, step) in steps.enumerated() {
            current += "/" + step
            guard let info = Self.status(current) else {
                return .failure(Stop(reason: .system(String(cString: strerror(errno)))))
            }
            if index == steps.count - 1 {
                if let fileIDs, fileIDs[path] != info.st_ino { return .failure(Stop(reason: .refused(Self.changed))) }
                return .success(info)
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: continue
            case S_IFLNK: return .failure(Stop(reason: .refused("A folder on the way to it is now a link to somewhere else. Scan again before trashing it.")))
            default: return .failure(Stop(reason: .refused(Self.changed)))
            }
        }
        return .failure(Stop(reason: .refused(Self.changed)))
    }

    private static func status(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
