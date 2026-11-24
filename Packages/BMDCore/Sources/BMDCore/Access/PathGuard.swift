import Foundation

/// The never-touch list. Every path bmd offers to trash, and every trash request,
/// passes through here; a protected path can be shown but never removed.
///
/// Paths are compared the way the file system finds files, not letter by letter: on a
/// normal Mac volume `.SSH`, `.ſſh` and `.ssh` are the same folder. This looks at the text of
/// a path only; `Trasher` checks what is really on disk there.
public struct PathGuard: Sendable {
    /// Protected together with everything inside.
    private let sealed: [[UInt8]]
    /// Protected as a whole (the directory itself and any ancestor), while individual
    /// items inside may still be offered.
    private let anchors: [[UInt8]]

    private static let slash = UInt8(ascii: "/")
    private static let photoLibrary = key(".photoslibrary")

    public init(homePath: String, appBundlePath: String? = nil) {
        let home = homePath
        var sealed = [
            home + "/Library/Keychains", home + "/.ssh", home + "/.gnupg",
            home + "/Library/Mobile Documents", home + "/Library/CloudStorage",
            home + "/Library/Mail", home + "/Library/Messages", home + "/Library/Accounts",
            "/System", "/bin", "/sbin", "/usr/bin", "/usr/lib", "/usr/libexec", "/usr/sbin", "/usr/share",
            "/private/etc", "/private/var/db", "/Library/Keychains",
            // Other ways to spell any path: by file number, or with links resolved in between.
            "/.vol", "/.file", "/.resolve", "/.nofollow",
        ]
        if let appBundlePath { sealed.append(appBundlePath) }
        self.sealed = sealed.map(Self.key)
        self.anchors = [
            home, home + "/Documents", home + "/Desktop", home + "/Downloads", home + "/Pictures",
            home + "/Music", home + "/Movies", home + "/Applications", home + "/Library",
            home + "/Library/Application Support", home + "/Library/Containers",
            home + "/Library/Group Containers", home + "/Library/Preferences", home + "/Library/Caches",
            "/Applications", "/Library", "/Users", "/opt", "/usr", "/usr/local", "/private",
        ].map(Self.key)
    }

    public func isProtected(_ path: String) -> Bool {
        let path = Self.key(path)
        // A zero byte would end the path early for the system, but not for the checks below.
        guard path.first == Self.slash, path.count > 1, !path.contains(0) else { return true }
        for component in path.split(separator: Self.slash, omittingEmptySubsequences: false).dropFirst() {
            if component.isEmpty || component.elementsEqual([0x2E]) || component.elementsEqual([0x2E, 0x2E]) { return true }
            if component.count >= Self.photoLibrary.count, component.suffix(Self.photoLibrary.count).elementsEqual(Self.photoLibrary) { return true }
        }
        for location in sealed where path == location || Self.contains(location, path) || Self.contains(path, location) {
            return true
        }
        for anchor in anchors where anchor == path || Self.contains(path, anchor) {
            return true
        }
        return false
    }

    /// `path` lies inside `folder`.
    private static func contains(_ folder: [UInt8], _ path: [UInt8]) -> Bool {
        path.count > folder.count && path[folder.count] == slash && path.starts(with: folder)
    }

    /// Folded for case and Unicode form, at least as widely as APFS does it, and as bytes:
    /// Swift compares whole characters, so a name starting with a combining mark would
    /// swallow the slash before it.
    private static func key(_ path: String) -> [UInt8] {
        Array(path.decomposedStringWithCanonicalMapping.uppercased().lowercased().decomposedStringWithCanonicalMapping.utf8)
    }
}
