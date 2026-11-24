import CryptoKit
import Darwin
import Foundation

/// The same app (by bundle id) present more than once, e.g. a copy left in Downloads
/// next to the one in Applications.
struct DuplicateApps {
    let context: ClassifierContext

    func detect(in root: FileNode, claim: (String) -> Bool) -> [DiskFinding] {
        let home = context.homePath
        let starts = ["/Applications", home + "/Applications"] + Self.userFolders(home: home, root: root)
        var apps: [(node: FileNode, identity: AppIdentity)] = []
        for start in starts {
            guard let folder = Self.node(at: start, under: root) else { continue }
            folder.walk { node in
                if node.name.hasSuffix(".app") {
                    if let identity = context.appIdentity(node.path) { apps.append((node, identity)) }
                    return false
                }
                return node.isDirectory && !SizeHeuristics.isPackage(node)
            }
        }

        var findings: [DiskFinding] = []
        for group in Dictionary(grouping: apps, by: { $0.identity.bundleID.lowercased() }).values where group.count > 1 {
            // Keep the copy in an Applications folder, else the newest.
            let ranked = group.sorted { a, b in
                let inA = Self.isInstalledLocation(a.node.path, home: home), inB = Self.isInstalledLocation(b.node.path, home: home)
                if inA != inB { return inA }
                return a.node.newest > b.node.newest
            }
            let kept = ranked[0]
            for copy in ranked.dropFirst() where claim(copy.node.path) {
                let name = (copy.node.name as NSString).deletingPathExtension
                let installed = Self.isInstalledLocation(copy.node.path, home: home)
                let versions = [copy.identity.version, kept.identity.version].allSatisfy { $0 != nil }
                    ? " This copy is version \(copy.identity.version ?? ""), the other \(kept.identity.version ?? "")." : ""
                findings.append(DiskFinding(
                    path: copy.node.path, title: "\(name) (second copy)", category: "Duplicate apps", label: .attention,
                    explanation: "Another copy of the same app is at \(kept.node.path).\(versions) "
                        + (installed
                            ? "Both sit in Applications folders: keep the one you open and drag the other to the Trash in Finder."
                            : "Copies outside Applications are usually left over from installing (opened straight from Downloads or a disk image)."),
                    size: copy.node.size,
                    modified: copy.node.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(copy.node.newest)) : nil,
                    trashable: !installed, command: nil, source: .heuristic("duplicate-app")))
            }
        }
        return findings
    }

    static func isInstalledLocation(_ path: String, home: String) -> Bool {
        path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    /// The home folder's visible folders, where stray app copies end up.
    static func userFolders(home: String, root: FileNode) -> [String] {
        guard let homeNode = node(at: home, under: root) else { return [] }
        return homeNode.children
            .filter { $0.isDirectory && !$0.name.hasPrefix(".") && $0.name != "Library" && $0.name != "Applications" }
            .map(\.path)
    }

    static func node(at path: String, under root: FileNode) -> FileNode? {
        let rootPath = root.path
        if path == rootPath { return root }
        guard path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { return nil }
        return root.descendant(path.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1).split(separator: "/").map(String.init))
    }
}

/// Files with identical contents where the user keeps files. Reads file contents, so it
/// runs as its own step after classification.
public struct DuplicateFiles: Sendable {
    public var homePath: String
    /// Files smaller than this are not compared.
    public var minimumSize: Int64 = 20_000_000
    /// Stop comparing after reading this many bytes, so a disk full of large videos does not take minutes.
    public var readBudget: Int64 = 20_000_000_000

    public init(homePath: String) {
        self.homePath = homePath
    }

    /// - Parameter excluding: paths already reported; files inside them are skipped.
    public func find(in root: FileNode, excluding: Set<String>, cancellation: ScanCancellation = ScanCancellation()) -> [DiskFinding] {
        var bySize: [Int64: [FileNode]] = [:]
        let reported = excluding
        for start in startNodes(root) {
            start.walk { node in
                if reported.contains(node.path) || node.size < minimumSize { return false }
                if node.isDirectory { return !SizeHeuristics.isPackage(node) }
                bySize[node.size, default: []].append(node)
                return false
            }
        }

        var budget = readBudget
        var findings: [DiskFinding] = []
        // Biggest first: they free the most space for the bytes read.
        for (size, nodes) in bySize.sorted(by: { $0.key > $1.key }) where nodes.count > 1 {
            if cancellation.isCancelled || budget <= 0 { break }
            // A cheap look at the start and end rules out most look-alikes before reading everything.
            let byEdges = Dictionary(grouping: nodes) { Self.edgeDigest($0.path) ?? UUID().uuidString }
            for candidates in byEdges.values where candidates.count > 1 {
                guard budget >= size * Int64(candidates.count) else { continue }
                budget -= size * Int64(candidates.count)
                let byContent = Dictionary(grouping: candidates) { Self.fullDigest($0.path) ?? UUID().uuidString }
                for copies in byContent.values where copies.count > 1 {
                    findings += report(copies)
                }
            }
        }
        return findings
    }

    private func report(_ copies: [FileNode]) -> [DiskFinding] {
        let downloads = homePath + "/Downloads/"
        // Keep the copy outside Downloads, then the oldest (most likely the original).
        let ranked = copies.sorted { a, b in
            let inA = a.path.hasPrefix(downloads), inB = b.path.hasPrefix(downloads)
            if inA != inB { return !inA }
            if a.newest != b.newest { return a.newest < b.newest }
            // Same age (a copy keeps its date): the plainer name is the original, not "… copy".
            return (a.name.count, a.path) < (b.name.count, b.path)
        }
        let kept = ranked[0]
        return ranked.dropFirst().compactMap { copy -> DiskFinding? in
            // An APFS clone shares its blocks with the original: trashing it frees almost nothing.
            let freed = Self.privateSize(copy.path) ?? copy.size
            guard freed >= minimumSize / 2 else { return nil }
            return DiskFinding(
                path: copy.path, title: copy.name, category: "Duplicate files", label: .attention,
                explanation: "Same contents, byte for byte, as \(kept.path), which stays. Trashing this copy loses nothing "
                    + "unless you keep the two apart on purpose (a backup on the same disk does not protect against the disk failing).",
                size: freed,
                modified: copy.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(copy.newest)) : nil,
                trashable: true, command: nil, source: .heuristic("duplicate-file"),
                owner: "Copies of \(kept.name)")
        }
    }

    private func startNodes(_ root: FileNode) -> [FileNode] {
        let path = root.path
        if path.hasPrefix(homePath + "/") {
            let first = path.dropFirst(homePath.count + 1).split(separator: "/").first.map(String.init) ?? ""
            return first.hasPrefix(".") || first == "Library" ? [] : [root]
        }
        var starts = DuplicateApps.userFolders(home: homePath, root: root).compactMap { DuplicateApps.node(at: $0, under: root) }
        if let shared = DuplicateApps.node(at: "/Users/Shared", under: root) { starts.append(shared) }
        return starts
    }

    /// SHA-256 of the first and last 64 KB.
    static func edgeDigest(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        guard let head = try? handle.read(upToCount: 65_536) else { return nil }
        hasher.update(data: head)
        if let end = try? handle.seekToEnd(), end > 131_072 {
            try? handle.seek(toOffset: end - 65_536)
            if let tail = try? handle.read(upToCount: 65_536) { hasher.update(data: tail) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fullDigest(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // nil (or empty data) means the end of the file; a thrown error means it could not be read.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 4 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes of the file not shared with any APFS clone; nil when the file system does not say.
    static func privateSize(_ path: String) -> Int64? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        attributes.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 64)
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED) | UInt32(FSOPT_NOFOLLOW)
        guard getattrlist(path, &attributes, &buffer, buffer.count, options) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> Int64? in
            // u32 length | attribute_set_t (5 x u32) | off_t private size
            let returned = raw.loadUnaligned(fromByteOffset: 4 + 16, as: UInt32.self)  // forkattr, fifth word
            guard returned & UInt32(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            return raw.loadUnaligned(fromByteOffset: 24, as: Int64.self)
        }
    }
}
