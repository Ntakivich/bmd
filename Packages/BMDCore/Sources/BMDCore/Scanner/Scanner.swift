import Darwin
import Foundation
import os

public struct ScanOptions: Sendable {
    /// Files and directories smaller than this are rolled into their parent.
    public var sizeFloor: Int64 = 1 << 20
    /// File or directory names worth remembering per directory (project markers
    /// such as `package.json`), exposed later as `FileNode.markers`.
    public var markerNames: Set<String> = []
    /// Absolute paths (as seen under the scan root) that are never entered.
    public var excludedPaths: Set<String> = []
    /// Called for every directory before it is entered, with its path and name; return true
    /// to leave it out of the scan entirely. See `ScanPolicy`.
    public var skipDirectory: (@Sendable (_ path: String, _ name: String) -> Bool)?
    /// Absolute paths of directories whose direct children are all recorded, however
    /// small, as `FileNode.minorChildren`. See `ScanPolicy.perAppDataFolders`.
    public var listAllChildrenOf: Set<String> = []
    public var maxConcurrency: Int = max(2, ProcessInfo.processInfo.activeProcessorCount)

    public init() {}
}

public struct ScanProgress: Sendable {
    public var files: Int = 0
    public var directories: Int = 0
    public var bytes: Int64 = 0
    public var currentPath: String = ""

    public init(files: Int = 0, directories: Int = 0, bytes: Int64 = 0, currentPath: String = "") {
        self.files = files
        self.directories = directories
        self.bytes = bytes
        self.currentPath = currentPath
    }
}

public struct SkippedLocation: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case permissionDenied
        case cloudOnly
        case otherVolume
        case error(Int32)
    }
    public let path: String
    public let reason: Reason
}

public struct ScanResult: Sendable {
    public let root: FileNode
    public let skipped: [SkippedLocation]
    /// Every `.app` bundle seen anywhere under the root, whatever its size.
    public let appBundles: [String]
    public let files: Int
    public let directories: Int
    public let duration: TimeInterval
}

public enum ScanError: Error, Equatable {
    case rootUnreadable(String, Int32)
    case cancelled
}

/// Cooperative cancellation handle shared between the caller and a running scan.
public final class ScanCancellation: Sendable {
    private let flag = OSAllocatedUnfairLock(initialState: false)
    public init() {}
    public func cancel() { flag.withLock { $0 = true } }
    public var isCancelled: Bool { flag.withLock { $0 } }
}

/// Concurrent directory walker that builds a size tree from allocated sizes.
///
/// - Hard-linked files are counted once.
/// - Symlinks are never followed.
/// - Other volumes, and cloud-only ("dataless") directories, are not entered.
public struct Scanner: Sendable {
    public var options: ScanOptions

    public init(options: ScanOptions = ScanOptions()) {
        self.options = options
    }

    /// Scans `rootPath` synchronously on a private pool of worker threads.
    /// Call from a background context.
    ///
    /// - Parameter progress: called from worker threads, at most ~20 times a second.
    public func scan(
        _ rootPath: String,
        cancellation: ScanCancellation = ScanCancellation(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) throws -> ScanResult {
        let started = Date()
        let logicalRoot = Self.normalize(rootPath)
        let physicalRoot = Self.physicalRoot(for: logicalRoot)

        var rootStat = stat()
        guard stat(physicalRoot, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            throw ScanError.rootUnreadable(logicalRoot, errno == 0 ? ENOTDIR : errno)
        }
        let probe = open(physicalRoot, O_RDONLY | O_DIRECTORY)
        guard probe >= 0 else { throw ScanError.rootUnreadable(logicalRoot, errno) }
        close(probe)

        let root = FileNode(name: logicalRoot, isDirectory: true, parent: nil)
        let run = ScanRun(
            options: options,
            device: rootStat.st_dev,
            logicalRoot: logicalRoot,
            physicalRoot: physicalRoot,
            cancellation: cancellation,
            progress: progress
        )
        run.enqueue(root, physicalPath: physicalRoot)
        run.queue.waitUntilAllOperationsAreFinished()

        if cancellation.isCancelled { throw ScanError.cancelled }

        Self.finalize(root, floor: options.sizeFloor)
        let totals = run.state.withLock { ($0.progress.files, $0.progress.directories, $0.skipped, $0.appBundles) }
        return ScanResult(
            root: root,
            skipped: totals.2.sorted { $0.path < $1.path },
            appBundles: totals.3.sorted(),
            files: totals.0,
            directories: totals.1,
            duration: Date().timeIntervalSince(started)
        )
    }

    // MARK: - Paths

    /// Drops trailing slashes. Deliberately not `standardizingPath`, which rewrites
    /// `/private/var` to `/var` and would make reported paths differ from real ones.
    static func normalize(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result.isEmpty ? "/" : result
    }

    /// The startup disk's writable content lives on the Data volume, reachable from `/`
    /// only through firmlinks that sit on a different device. Scanning the Data volume
    /// directly keeps the "stay on one device" rule simple and skips the sealed system.
    static func physicalRoot(for logicalRoot: String) -> String {
        let dataVolume = "/System/Volumes/Data"
        guard logicalRoot == "/" else { return logicalRoot }
        var info = stat()
        return stat(dataVolume, &info) == 0 ? dataVolume : logicalRoot
    }

    // MARK: - Roll-up

    /// Post-order pass: sums sizes, drops entries below the floor, sorts children.
    static func finalize(_ node: FileNode, floor: Int64) {
        guard node.isDirectory else { return }
        var kept: [FileNode] = []
        var minor: [FileNode] = []
        if node.listsAllChildren { node.holdsListing = true }
        kept.reserveCapacity(node.children.count)
        for child in node.children {
            finalize(child, floor: floor)
            if child.isDirectory {
                node.size += child.size
                node.fileCount += child.fileCount
            }
            node.newest = max(node.newest, child.newest)
            // Fully listed folders (and the way to them) are kept whatever their size.
            if child.size >= floor || child.holdsListing {
                if child.holdsListing { node.holdsListing = true }
                kept.append(child)
            } else {
                if child.isDirectory { node.newestLocal = max(node.newestLocal, child.newest) }
                if node.listsAllChildren { minor.append(child) }
            }
        }
        node.newest = max(node.newest, node.newestLocal)
        kept.sort { $0.size > $1.size }
        node.children = kept
        node.minorChildren = minor
    }
}

// MARK: - One scan

private final class ScanRun: @unchecked Sendable {
    struct State {
        var progress = ScanProgress()
        var skipped: [SkippedLocation] = []
        var appBundles: [String] = []
        var seenHardLinks = Set<UInt64>()
        var lastEmit: UInt64 = 0
    }

    let options: ScanOptions
    let device: dev_t
    let logicalRoot: String
    let physicalRoot: String
    let cancellation: ScanCancellation
    let progress: (@Sendable (ScanProgress) -> Void)?
    let queue = OperationQueue()
    let state = OSAllocatedUnfairLock(initialState: State())

    private static let bufferSize = 128 * 1024
    private static let emitIntervalNanos: UInt64 = 50_000_000

    init(
        options: ScanOptions, device: dev_t, logicalRoot: String, physicalRoot: String,
        cancellation: ScanCancellation, progress: (@Sendable (ScanProgress) -> Void)?
    ) {
        self.options = options
        self.device = device
        self.logicalRoot = logicalRoot
        self.physicalRoot = physicalRoot
        self.cancellation = cancellation
        self.progress = progress
        queue.maxConcurrentOperationCount = options.maxConcurrency
        queue.qualityOfService = .userInitiated
    }

    func enqueue(_ node: FileNode, physicalPath: String) {
        queue.addOperation { [self] in
            scanDirectory(node, physicalPath: physicalPath)
        }
    }

    private func logicalPath(_ physicalPath: String) -> String {
        guard physicalRoot != logicalRoot, physicalPath.hasPrefix(physicalRoot) else { return physicalPath }
        let tail = physicalPath.dropFirst(physicalRoot.count)
        if tail.isEmpty { return logicalRoot }
        return logicalRoot == "/" ? String(tail) : logicalRoot + tail
    }

    private func skip(_ physicalPath: String, _ reason: SkippedLocation.Reason) {
        let location = SkippedLocation(path: logicalPath(physicalPath), reason: reason)
        state.withLock { $0.skipped.append(location) }
    }

    private func scanDirectory(_ node: FileNode, physicalPath: String) {
        if cancellation.isCancelled { return }

        let fd = open(physicalPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            let code = errno
            skip(physicalPath, code == EACCES || code == EPERM ? .permissionDenied : .error(code))
            return
        }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        attributes.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var ownBytes: Int64 = 0
        var ownFiles = 0
        var newestLocal: Int64 = 0
        var children: [FileNode] = []
        var markers: [String] = []
        var subdirectories: [(FileNode, String)] = []
        var appBundles: [String] = []
        var hardLinks: [(id: UInt64, size: Int64, name: String, modified: Int64)] = []
        let listsAll = !options.listAllChildrenOf.isEmpty && options.listAllChildrenOf.contains(logicalPath(physicalPath))
        // Small files are only worth a node where every entry is listed.
        let floor = listsAll ? 0 : options.sizeFloor
        let wantsMarkers = !options.markerNames.isEmpty

        while true {
            let count = getattrlistbulk(fd, &attributes, buffer, Self.bufferSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if count <= 0 {
                if count < 0 {
                    // macOS lets some protected folders be opened and refuses to list them.
                    let code = errno
                    skip(physicalPath, code == EACCES || code == EPERM ? .permissionDenied : .error(code))
                }
                break
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                // Fixed layout, guaranteed by FSOPT_PACK_INVAL_ATTRS:
                //  0 length u32 | 4 returned attrs (20) | 24 name ref (8) | 32 dev i32
                // 36 objtype u32 | 40 modtime timespec (16) | 56 flags u32 | 60 fileid u64
                // 68 linkcount u32 | 72 allocsize i64
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }

                let nameOffset = Int(entry.loadUnaligned(fromByteOffset: 24, as: Int32.self))
                let name = String(cString: (entry + 24 + nameOffset).assumingMemoryBound(to: CChar.self))
                let entryDevice = entry.loadUnaligned(fromByteOffset: 32, as: dev_t.self)
                let type = entry.loadUnaligned(fromByteOffset: 36, as: UInt32.self)
                let modified = Int64(entry.loadUnaligned(fromByteOffset: 40, as: Int.self))
                let flags = entry.loadUnaligned(fromByteOffset: 56, as: UInt32.self)
                let fileID = entry.loadUnaligned(fromByteOffset: 60, as: UInt64.self)

                if wantsMarkers, options.markerNames.contains(name) { markers.append(name) }

                if type == VDIR.rawValue {
                    let childPath = physicalPath == "/" ? "/" + name : physicalPath + "/" + name
                    if entryDevice != device {
                        skip(childPath, .otherVolume)
                    } else if flags & UInt32(SF_DATALESS) != 0 {
                        skip(childPath, .cloudOnly)
                    } else if !options.excludedPaths.isEmpty, options.excludedPaths.contains(logicalPath(childPath)) {
                        continue
                    } else if let skip = options.skipDirectory, skip(logicalPath(childPath), name) {
                        continue
                    } else {
                        let child = FileNode(name: name, isDirectory: true, parent: node)
                        child.fileID = fileID
                        children.append(child)
                        subdirectories.append((child, childPath))
                        if name.hasSuffix(".app") { appBundles.append(logicalPath(childPath)) }
                    }
                } else if type == VREG.rawValue || type == VLNK.rawValue {
                    let size = entry.loadUnaligned(fromByteOffset: 72, as: Int64.self)
                    let links = entry.loadUnaligned(fromByteOffset: 68, as: UInt32.self)
                    if type == VREG.rawValue, links > 1 {
                        hardLinks.append((fileID, size, name, modified))
                        continue
                    }
                    ownFiles += 1
                    ownBytes += size
                    newestLocal = max(newestLocal, modified)
                    if size >= floor {
                        children.append(Self.fileNode(name, id: fileID, size: size, modified: modified, parent: node))
                    }
                }
            }
        }

        if !hardLinks.isEmpty {
            // Count each hard-linked file once across the whole scan.
            let candidates = hardLinks
            let fresh = state.withLock { state in
                candidates.filter { state.seenHardLinks.insert($0.id).inserted }
            }
            for link in fresh {
                ownFiles += 1
                ownBytes += link.size
                newestLocal = max(newestLocal, link.modified)
                if link.size >= floor {
                    children.append(Self.fileNode(link.name, id: link.id, size: link.size, modified: link.modified, parent: node))
                }
            }
        }

        node.listsAllChildren = listsAll
        node.size = ownBytes
        node.fileCount = ownFiles
        node.newestLocal = newestLocal
        node.children = children
        node.markers = markers

        if !appBundles.isEmpty {
            let found = appBundles
            state.withLock { $0.appBundles += found }
        }
        report(files: ownFiles, bytes: ownBytes, path: physicalPath)

        for (child, path) in subdirectories {
            enqueue(child, physicalPath: path)
        }
    }

    private static func fileNode(_ name: String, id: UInt64, size: Int64, modified: Int64, parent: FileNode) -> FileNode {
        let file = FileNode(name: name, isDirectory: false, parent: parent)
        file.fileID = id
        file.size = size
        file.fileCount = 1
        file.newest = modified
        file.newestLocal = modified
        return file
    }

    private func report(files: Int, bytes: Int64, path: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        let snapshot: ScanProgress? = state.withLock { state in
            state.progress.files += files
            state.progress.directories += 1
            state.progress.bytes += bytes
            guard progress != nil, now &- state.lastEmit >= Self.emitIntervalNanos else { return nil }
            state.lastEmit = now
            state.progress.currentPath = logicalPath(path)
            return state.progress
        }
        if let snapshot { progress?(snapshot) }
    }
}
