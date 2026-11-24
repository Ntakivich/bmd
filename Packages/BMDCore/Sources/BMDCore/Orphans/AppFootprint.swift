import Foundation

/// What an installed app keeps in the per-app Library folders, and when it last wrote there.
///
/// Spotlight's "last opened" date is often missing (it is reset by migrations and system
/// updates, and never set for apps started by other means), but an app that runs almost
/// always writes something: settings, caches, window state. The newest write is a good
/// lower bound for when the app was last used.
struct AppFootprint {
    let entries: [FileNode]

    var size: Int64 { entries.reduce(0) { $0 + $1.size } }

    /// Newest modification across the app's data, if it has any.
    var lastActivity: Date? {
        let newest = entries.map(\.newest).max() ?? 0
        return newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil
    }

    private static let suffixes = [".plist", ".savedState", ".binarycookies"]

    /// Entries owned by the app: named by its bundle id or a child id of it (any suffix
    /// such as `.plist` removed), `TEAMID.<id>` group containers, or folders named exactly
    /// like the app.
    init(home: FileNode, bundleID: String, names: [String]) {
        let id = bundleID.lowercased()
        let wanted = Set(names.map(AppNames.normalize)).subtracting([""])
        var found: [FileNode] = []
        for subpath in ScanPolicy.perAppDataSubpaths where subpath != "Library/LaunchAgents" {
            guard let directory = home.descendant(subpath.split(separator: "/").map(String.init)) else { continue }
            for entry in directory.allChildren {
                var name = entry.name.lowercased()
                if let suffix = Self.suffixes.first(where: { name.hasSuffix($0.lowercased()) }) { name.removeLast(suffix.count) }
                if subpath == "Library/Group Containers", let team = OrphanDetector.teamPrefix(of: entry.name) {
                    name = String(name.dropFirst(team.count + 1))
                }
                if name == id || name.hasPrefix(id + ".") || wanted.contains(AppNames.normalize(entry.name)) {
                    found.append(entry)
                }
            }
        }
        entries = found
    }
}
