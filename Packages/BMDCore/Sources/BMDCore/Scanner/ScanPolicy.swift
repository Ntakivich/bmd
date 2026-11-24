import Foundation

/// Which folders a disk scan leaves alone.
///
/// macOS asks the user for permission, one dialog per kind of data, the moment an app
/// touches certain places: network and removable volumes, cloud storage, Photos, Mail,
/// Contacts, Calendars and so on. None of those hold anything bmd would offer to clean,
/// so the scan never enters them. That keeps the number of dialogs down and keeps bmd
/// out of personal data it has no use for.
public enum ScanPolicy {
    /// Top-level folders of the startup disk worth scanning; everything else there is
    /// system plumbing, mount points or other users.
    private static let rootFolders: Set<String> = ["Applications", "Library", "Users", "opt", "usr", "private"]

    /// Folders in the user's Library that hold personal data or system state, never clutter.
    private static let libraryPrivate: Set<String> = [
        "Accounts", "Assistant", "Autosave Information", "Biome", "Calendars", "CloudStorage", "ContainerManager", "Cookies",
        "CoreFollowUp", "Daemon Containers", "DoNotDisturb", "DuetExpertCenter", "Finance", "HomeKit", "IdentityServices",
        "IntelligencePlatform", "Keychains", "Mail", "Messages", "Metadata", "Mobile Documents", "News", "Passes",
        "PersonalizationPortrait", "Photos", "Reminders", "Safari", "Sharing", "Shortcuts", "StatusKit", "Suggestions",
        "Trial", "Weather",
    ]
    private static let supportPrivate: Set<String> = [
        "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "CloudDocs", "FileProvider", "Knowledge",
    ]

    /// Library folders where apps keep their data, one entry per app. Every entry in them
    /// is listed, however small, so leftovers of removed apps (a settings file, an empty
    /// folder) can be found and an app's last sign of use can be read from its data.
    static let perAppDataSubpaths = OrphanDetector.places.filter { !$0.isSystem }.map { String($0.key.dropFirst(2)) }

    /// Folders listed in full during a scan: the per-app data folders of the user and the
    /// system, the per-user cache folder, and folders in them that several apps share.
    public static func perAppDataFolders(
        homePath: String, catalog: RuleCatalog? = nil, leftovers: LeftoverCatalog? = nil, userCacheFolder: String? = nil
    ) -> Set<String> {
        func absolute(_ key: String) -> String { key.hasPrefix("~") ? homePath + key.dropFirst(1) : key }
        var folders = Set(OrphanDetector.places.map { absolute($0.key) })
        for (place, parents) in sharedParents(catalog: catalog, leftovers: leftovers) {
            for parent in parents { folders.insert(absolute(place) + "/" + parent) }
        }
        if let userCacheFolder { folders.insert(userCacheFolder) }
        return folders
    }

    /// Folders that hold entries of several apps (`Application Support/Microsoft`), by place.
    static func sharedParents(catalog: RuleCatalog?, leftovers: LeftoverCatalog?) -> [String: Set<String>] {
        var parents = leftovers?.sharedParents ?? [:]
        for vendor in catalog?.vendors ?? [] {
            for folder in vendor.folders ?? [] {
                guard let slash = folder.firstIndex(of: "/") else { continue }
                for place in OrphanDetector.places { parents[place.key, default: []].insert(String(folder[..<slash])) }
            }
        }
        return parents
    }

    /// The standard policy for scanning `root` on behalf of the user whose home is `homePath`.
    ///
    /// - Parameter quiet: also stay out of every place macOS would ask about (Desktop, Documents,
    ///   Downloads, other apps' containers), for scanning without any dialog.
    public static func standard(root: String, homePath: String, quiet: Bool = false) -> @Sendable (_ path: String, _ name: String) -> Bool {
        let asking: Set<String> = quiet
            ? Set(["Desktop", "Documents", "Downloads", "Library/Containers", "Library/Group Containers"].map { homePath + "/" + $0 }) : []
        let library = homePath + "/Library"
        let userName = (homePath as NSString).lastPathComponent
        let wholeDisk = root == "/"

        return { path, name in
            if asking.contains(path) { return true }
            // Photo, music and TV libraries each sit behind their own permission dialog.
            if name.hasSuffix(".photoslibrary") || name.hasSuffix(".musiclibrary") || name.hasSuffix(".tvlibrary") { return true }
            if path == homePath + "/Music/Music" || path == homePath + "/Movies/TV" || path == homePath + "/Pictures/Photo Booth Library" {
                return true
            }
            // Apple's apps keep protected working data in the per-user temporary folders too.
            if name.hasPrefix("com.apple."), path.hasPrefix("/private/var/folders/") { return true }

            if path.hasPrefix(library + "/") {
                let parent = (path as NSString).deletingLastPathComponent
                switch parent {
                case library:
                    return libraryPrivate.contains(name) || name.hasPrefix("com.apple.")
                case library + "/Containers":
                    return name.hasPrefix("com.apple.")
                case library + "/Group Containers":
                    return name.contains("com.apple")
                case library + "/Application Support":
                    return supportPrivate.contains(name) || name.hasPrefix("com.apple.")
                case library + "/Caches":
                    // Apple's caches are not offered for cleaning, except Xcode's.
                    return name.hasPrefix("com.apple.") && !name.hasPrefix("com.apple.dt.")
                default:
                    return false
                }
            }

            guard wholeDisk else { return false }
            switch (path as NSString).deletingLastPathComponent {
            case "/": return !rootFolders.contains(name)
            case "/Users": return name != userName && name != "Shared"
            case "/usr": return name != "local"
            case "/private": return name != "var" && name != "tmp"
            case "/private/var": return name != "folders" && name != "tmp"
            default: return false
            }
        }
    }
}
