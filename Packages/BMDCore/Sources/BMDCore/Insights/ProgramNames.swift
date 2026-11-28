import Foundation

/// Names people recognise for programs that go by a technical one.
public enum ProgramNames {
    /// Safari's tabs and the web views of other apps run in these, started by launchd, so macOS
    /// does not let bmd tell which app a page belongs to.
    public static let webPages = "Web pages (WebKit)"
    static let webPagesID = "webkit"

    /// `com.apple.WebKit.WebContent` and its siblings, where macOS keeps them. The name alone
    /// proves nothing: anything can call itself that.
    static func isWebKit(_ path: String) -> Bool {
        path.hasPrefix("/System/") && (path as NSString).lastPathComponent.hasPrefix("com.apple.WebKit.")
    }

    /// Where parts of macOS live. Apple also signs its developer tools (`/usr/bin`, Xcode,
    /// the Command Line Tools), which are the user's own work, not the system's.
    static func isSystemLocation(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
    }

    /// The name to show for an executable key (a path, or `name:<short name>`).
    public static func display(_ key: String) -> String {
        if isWebKit(key) { return webPages }
        return key.hasPrefix("name:") ? String(key.dropFirst(5)) : (key as NSString).lastPathComponent
    }
}
