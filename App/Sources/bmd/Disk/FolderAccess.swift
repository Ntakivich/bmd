import AppKit
import BMDCore
import Foundation

/// The folder the user allowed bmd to read, remembered across launches as a
/// security-scoped bookmark (the App Sandbox's way of keeping a user's grant).
@MainActor
final class FolderAccess {
    private static let key = "grantedFolderBookmark"
    private(set) var url: URL?
    private var isAccessing = false

    var path: String? { url?.path }

    init() {
        // Development shortcut for unsandboxed builds: skip the folder picker.
        // Unsandboxed only: in the sandbox the path would be unreadable, and the failed scan would forget the real grant.
        if !SystemInfo.isSandboxed, let override = ProcessInfo.processInfo.environment["BMD_ROOT"], !override.isEmpty {
            url = URL(fileURLWithPath: override)
            return
        }
        restore()
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.key) else { return }
        var stale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        else {
            // The grant no longer resolves (folder gone, or reset by a system update): ask again.
            UserDefaults.standard.removeObject(forKey: Self.key)
            return
        }
        adopt(resolved)
        if stale { save(resolved) }
    }

    private func adopt(_ newURL: URL) {
        if isAccessing { url?.stopAccessingSecurityScopedResource() }
        url = newURL
        isAccessing = newURL.startAccessingSecurityScopedResource()
    }

    private func save(_ url: URL) {
        if let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// Shows the system folder picker. Returns true when the user chose a folder.
    func ask() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/")
        panel.prompt = "Grant Access"
        panel.message = "Choose your startup disk to scan everything, or your home folder to scan only your own files."
        guard panel.runModal() == .OK, let chosen = panel.url else { return false }
        adopt(chosen)
        save(chosen)
        return true
    }

    func forget() {
        if isAccessing { url?.stopAccessingSecurityScopedResource() }
        isAccessing = false
        url = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}
