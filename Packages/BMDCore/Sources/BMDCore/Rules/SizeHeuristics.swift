import Foundation

public struct HeuristicThresholds: Sendable {
    public var largeFile: Int64 = 1_000_000_000
    public var largeOldFile: Int64 = 200_000_000
    public var oldFileDays = 180
    public var largeApp: Int64 = 2_000_000_000
    public var unusedAppDays = 180
    public var unusedAppMinSize: Int64 = 0
    /// Folders reported as leftovers by name alone must be untouched this long.
    public var nameOnlyLeftoverDays = 60
    public var installerDays = 30
    public var maxLargeFiles = 100
    public var largeAppData: Int64 = 1_000_000_000

    public init() {}
}

/// Items that no rule knows about but that are big enough to deserve a look.
struct SizeHeuristics {
    let context: ClassifierContext
    let thresholds: HeuristicThresholds

    private static let installerExtensions: Set<String> = ["dmg", "pkg", "iso", "xip", "mpkg"]
    /// Directories presented by Finder as single files; treated as one item.
    private static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "xcarchive", "vmwarevm", "utm", "pvm", "sparsebundle", "photoslibrary",
        "musiclibrary", "tvlibrary", "fcpbundle", "logicx", "band", "imovielibrary", "xcodeproj", "playground",
    ]

    static func isPackage(_ node: FileNode) -> Bool {
        node.isDirectory && packageExtensions.contains((node.name as NSString).pathExtension.lowercased())
    }

    /// - Parameter claim: returns true if the path is free to report (not covered by an earlier finding).
    func detect(in root: FileNode, claim: (String) -> Bool) -> [DiskFinding] {
        var findings: [DiskFinding] = []
        let downloads = context.homePath + "/Downloads"
        var largeFiles: [DiskFinding] = []

        // Large files are only looked for where the user keeps files. App data and
        // tool folders are full of big files that are not the user's to judge one by one.
        for start in userSpace(under: root) {
            start.walk { node in
                if node.size < thresholds.largeOldFile { return false }
                let isItem = !node.isDirectory || Self.isPackage(node)
                guard isItem else { return true }
                if let finding = fileFinding(node, downloads: downloads), claim(node.path) { largeFiles.append(finding) }
                return false
            }
        }

        let home = nodeAt(context.homePath, under: root)
        for folder in ["/Applications", context.homePath + "/Applications"] {
            guard let apps = nodeAt(folder, under: root) else { continue }
            apps.walk { node in
                if node === apps { return true }
                if node.name.hasSuffix(".app") {
                    if let finding = appFinding(node, home: home), claim(node.path) { findings.append(finding) }
                    return false
                }
                return node.isDirectory && !Self.isPackage(node)
            }
        }

        for folder in ["Library/Application Support", "Library/Containers", "Library/Group Containers"] {
            guard let directory = nodeAt(context.homePath + "/" + folder, under: root) else { continue }
            for node in directory.children where node.size >= thresholds.largeAppData && claim(node.path) {
                let owner = folder == "Library/Containers" ? context.containerID(name: node.name, path: node.path) : node.name
                findings.append(make(
                    node, title: "App data: \(owner ?? "unidentified app (\(node.name.prefix(8)))")", category: "Large app data",
                    explanation: "Data stored by an app that is still installed. Deleting it here can break the app; "
                        + "free space from inside the app instead (downloads, offline content, old projects).",
                    kind: "app-data", trashable: false))
            }
        }

        // Installers in Downloads can be small; look at them separately.
        if let folder = nodeAt(downloads, under: root) {
            for node in folder.children where !node.isDirectory {
                let ext = (node.name as NSString).pathExtension.lowercased()
                guard Self.installerExtensions.contains(ext),
                      context.age(of: node.newest) >= TimeInterval(thresholds.installerDays) * 86_400,
                      !largeFiles.contains(where: { $0.path == node.path }),
                      claim(node.path) else { continue }
                findings.append(make(
                    node, title: node.name, category: "Old installers",
                    explanation: "An installer or disk image downloaded more than \(thresholds.installerDays) days ago. "
                        + "Once the app is installed the installer is not needed.",
                    kind: "installer"))
            }
        }

        largeFiles.sort { $0.size > $1.size }
        return findings + largeFiles.prefix(thresholds.maxLargeFiles)
    }

    /// The home folder's visible folders (not Library, not dot-directories), plus /Users/Shared.
    private func userSpace(under root: FileNode) -> [FileNode] {
        let home = context.homePath
        let path = root.path
        if path.hasPrefix(home + "/") {
            let first = path.dropFirst(home.count + 1).split(separator: "/").first.map(String.init) ?? ""
            return first.hasPrefix(".") || first == "Library" ? [] : [root]
        }
        var starts: [FileNode] = []
        if let homeNode = nodeAt(home, under: root) {
            starts += homeNode.children.filter { !$0.name.hasPrefix(".") && $0.name != "Library" && $0.name != "Applications" }
        }
        if let shared = nodeAt("/Users/Shared", under: root) { starts.append(shared) }
        return starts
    }

    private func nodeAt(_ path: String, under root: FileNode) -> FileNode? {
        let rootPath = root.path
        if path == rootPath { return root }
        guard path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { return nil }
        let tail = path.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1)
        return root.descendant(tail.split(separator: "/").map(String.init))
    }

    private func appFinding(_ node: FileNode, home: FileNode?) -> DiskFinding? {
        let name = (node.name as NSString).deletingPathExtension
        if node.size >= thresholds.unusedAppMinSize, let usage = lastUse(of: node, home: home) {
            let days = Int(context.now.timeIntervalSince(usage.date) / 86_400)
            if days >= thresholds.unusedAppDays {
                let since = usage.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_GB")))
                var explanation = "Last used \(Self.roughly(days)) ago (\(since)\(usage.fromData ? ", judging by when it last saved its data" : ""))."
                if usage.dataSize >= 1_000_000 {
                    explanation += " Its data in your Library takes another \(ByteCountFormatter.string(fromByteCount: usage.dataSize, countStyle: .file))."
                }
                explanation += " If you no longer need it, drag it to the Trash in Finder and scan again: bmd will then offer "
                    + "what it left behind. You can reinstall it later."
                return make(
                    node, title: name, category: "Unused apps", explanation: explanation,
                    kind: "unused-app", trashable: false, lastUsed: usage.date)
            }
        }
        guard node.size >= thresholds.largeApp else { return nil }
        return make(
            node, title: name, category: "Large apps",
            explanation: "One of the largest apps on this Mac. Keep it if you use it.",
            kind: "large-app", trashable: false)
    }

    /// When an app was last seen in use: the later of Spotlight's last-opened date and the
    /// newest write to its data. Nil when there is no evidence either way, or it runs now.
    private func lastUse(of node: FileNode, home: FileNode?) -> (date: Date, fromData: Bool, dataSize: Int64)? {
        let identity = context.appIdentity(node.path)
        if let id = identity?.bundleID, context.isOwned(id, among: context.runningBundleIDs) { return nil }
        let opened = context.appLastUsed(node.path)
        var footprint: AppFootprint?
        // Apple's apps keep their data where the scan does not look; their footprint would be stale.
        if let identity, let home, !identity.bundleID.lowercased().hasPrefix("com.apple.") {
            footprint = AppFootprint(home: home, bundleID: identity.bundleID, names: identity.names)
        }
        let written = footprint?.lastActivity
        guard let date = [opened, written].compactMap({ $0 }).max() else { return nil }
        return (date, date != opened, footprint?.size ?? 0)
    }

    static func roughly(_ days: Int) -> String {
        if days >= 730 { return "\(days / 365) years" }
        if days >= 60 { return "\(days / 30) months" }
        return "\(days) days"
    }

    private func fileFinding(_ node: FileNode, downloads: String) -> DiskFinding? {
        let ageDays = Int(context.age(of: node.newest) / 86_400)
        let ext = (node.name as NSString).pathExtension.lowercased()
        if Self.installerExtensions.contains(ext), node.path.hasPrefix(downloads + "/"),
           ageDays >= thresholds.installerDays {
            return nil  // reported by the installers pass
        }
        if node.size >= thresholds.largeFile {
            return make(
                node, title: node.name, category: "Large files",
                explanation: "A very large file, last changed \(ageDays) days ago. Check whether you still need it.",
                kind: "large-file")
        }
        if node.size >= thresholds.largeOldFile, ageDays >= thresholds.oldFileDays {
            return make(
                node, title: node.name, category: "Large old files",
                explanation: "A large file that has not changed for \(ageDays) days. Check whether you still need it.",
                kind: "large-old-file")
        }
        return nil
    }

    private func make(
        _ node: FileNode, title: String, category: String, explanation: String, kind: String, trashable: Bool = true,
        lastUsed: Date? = nil
    ) -> DiskFinding {
        DiskFinding(
            path: node.path, title: title, category: category, label: .attention, explanation: explanation,
            size: node.size,
            modified: node.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(node.newest)) : nil,
            trashable: trashable, command: nil, source: .heuristic(kind), lastUsed: lastUsed)
    }
}
