import AppKit
import CoreServices
import Foundation
import Security

public enum SystemInfo {
    /// Whether this process runs inside the App Sandbox.
    public static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Bytes in use and total size of the volume holding `path`.
    public static func volumeUsage(at path: String) -> (used: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity else { return nil }
        return (Int64(total - free), Int64(total))
    }

    /// `/private/var/folders/xx/yyyy/C`, the real one even inside the App Sandbox (which appends its own id).
    public static var userCacheFolder: String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let parts = path.split(separator: "/").map(String.init)
        guard let start = parts.firstIndex(of: "folders"), parts.count > start + 3, parts[start + 3] == "C" else { return nil }
        return "/private/var/folders/\(parts[start + 1])/\(parts[start + 2])/C"
    }

    /// When a file was created, if the file system says.
    @Sendable public static func creationDate(of path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
    }

    /// The real home folder, even inside the App Sandbox (where `NSHomeDirectory()` is the container).
    public static var realHomePath: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }
}

/// Inventory of installed apps, gathered from the usual application folders.
public struct InstalledApps: Sendable {
    public var bundleIDs = Set<String>()
    public var teamIDs = Set<String>()
    /// See `ClassifierContext.installedAppNames`.
    public var names = Set<String>()
    /// See `ClassifierContext.installedAppFiles`.
    public var fileNames = Set<String>()
    /// Application groups from the entitlements of installed apps and their extensions.
    public var groups = Set<String>()
    /// Third-party apps in the Applications folders, for `AppHistory`.
    public var records: [AppRecord] = []

    private static let nestedLocations = [
        "Contents/PlugIns", "Contents/XPCServices", "Contents/Library/LoginItems", "Contents/Helpers",
        "Contents/Extensions", "Contents/Library/SystemExtensions", "Contents/Frameworks", "Contents/Applications",
        "Contents/Library/LaunchServices", "Contents/Resources",
    ]
    private static let bundleExtensions: Set<String> = ["app", "appex", "xpc", "systemextension", "bundle"]

    public static func scan(homePath: String) -> InstalledApps {
        var apps = InstalledApps()
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            "/System/Library/CoreServices", "/System/Library/CoreServices/Applications",
            homePath + "/Applications", "/Applications/Setapp",
        ]
        let manager = FileManager.default
        for folder in folders {
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    apps.add(bundleAt: path, signature: true)
                } else if !name.contains("."), folder == "/Applications" || folder == homePath + "/Applications" {
                    // One level of grouping folders, e.g. /Applications/Vendor/App.app.
                    for inner in (try? manager.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") {
                        apps.add(bundleAt: path + "/" + inner, signature: true)
                    }
                }
            }
        }
        return apps
    }

    /// Bundle ids of app bundles found in unusual places (inside other apps' data,
    /// game launchers, developer folders), so their data is not mistaken for leftovers.
    public static func bundleIDs(ofAppsAt paths: [String]) -> Set<String> {
        var ids = Set<String>()
        for path in paths {
            if let id = bundleID(at: path) { ids.insert(id) }
        }
        return ids
    }

    /// Bundle ids and names of app bundles at the given paths.
    ///
    /// Background-only bundles (no Dock icon, no windows) inside the user's Library are
    /// skipped: there they are usually helpers left inside a removed app's data, such as
    /// `Application Support/JetBrains/Daemon/…/jetbrainsd.app`. Real apps installed there
    /// by launchers (IDEs, games) have a user interface and still count.
    public static func inventory(
        ofAppsAt paths: [String], homePath: String? = nil, isDiscarded: (String) -> Bool = InstalledApps.isDiscarded
    ) -> InstalledApps {
        var apps = InstalledApps()
        for path in paths {
            if isDiscarded(path) { continue }
            let inLibrary = path.hasPrefix("/Library/") || (homePath.map { path.hasPrefix($0 + "/Library/") } ?? false)
            if inLibrary, isBackgroundOnly(at: path) { continue }
            apps.add(bundleAt: path, signature: false, nested: false)
        }
        return apps
    }

    /// Copies that do not make an app "installed": in the Trash, in caches (updaters keep old
    /// versions there), in temporary folders.
    public static func isDiscarded(_ path: String) -> Bool {
        ["/.Trash/", "/.Trashes/", "/Library/Caches/", "/private/var/folders/", "/private/tmp/"].contains { path.contains($0) }
    }

    static func isBackgroundOnly(at path: String) -> Bool {
        guard let info = info(at: path) else { return false }
        func flag(_ key: String) -> Bool {
            if let value = info[key] as? Bool { return value }
            if let value = info[key] as? String { return value == "1" || value.lowercased() == "true" || value.lowercased() == "yes" }
            return (info[key] as? NSNumber)?.boolValue ?? false
        }
        return flag("LSUIElement") || flag("LSBackgroundOnly")
    }

    private mutating func add(bundleAt path: String, signature: Bool, nested: Bool = true) {
        let info = Self.info(at: path)
        let id = (info?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let id { bundleIDs.insert(id) }
        let ownNames = Self.names(at: path, info: info)
        names.formUnion(AppNames.tokens(bundleID: id, names: ownNames))
        fileNames.insert(AppNames.normalize(ownNames[0]))
        let signed = signature ? Self.signature(at: path) : nil
        if let team = signed?.team { teamIDs.insert(team) }
        guard nested else { return }
        let thirdParty = id.map { !$0.lowercased().hasPrefix("com.apple.") } ?? false
        var ids: [String] = [], ownGroups = Set(signed?.groups ?? [])
        let manager = FileManager.default
        for location in Self.nestedLocations {
            let folder = path + "/" + location
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? []
            where Self.bundleExtensions.contains((name as NSString).pathExtension.lowercased()) {
                guard let nestedID = Self.bundleID(at: folder + "/" + name) else { continue }
                bundleIDs.insert(nestedID)
                guard signature, thirdParty else { continue }
                // Frameworks and resource bundles of libraries are not the app's own.
                if location != "Contents/Frameworks", location != "Contents/Resources" { ids.append(nestedID) }
                if name.hasSuffix(".appex") || name.hasSuffix(".app") || name.hasSuffix(".xpc") {
                    ownGroups.formUnion(Self.signature(at: folder + "/" + name)?.groups ?? [])
                }
            }
        }
        groups.formUnion(ownGroups)
        if signature, thirdParty, let id {
            records.append(AppRecord(
                bundleID: id, name: (info?["CFBundleDisplayName"] as? String) ?? ownNames[0], path: path, team: signed?.team,
                groups: ownGroups.sorted(), ids: Array(Set(ids)).sorted(),
                // The executable's name is often generic ("Electron"); the others are the app's own.
                names: Array(Set(ownNames.filter { $0 != info?["CFBundleExecutable"] as? String || $0 == ownNames[0] })).sorted()))
        }
    }

    public static func identity(at path: String) -> AppIdentity? {
        guard let info = info(at: path), let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        return AppIdentity(bundleID: id, names: names(at: path, info: info), version: info["CFBundleShortVersionString"] as? String)
    }

    private static func names(at path: String, info: [String: Any]?) -> [String] {
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return [fileName] + ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"].compactMap { info?[$0] as? String }
    }

    static func bundleID(at path: String) -> String? {
        guard let id = info(at: path)?["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// The bundle's Info.plist: macOS layout, iOS layout, or an iOS app wrapped for Apple silicon Macs.
    static func info(at path: String) -> [String: Any]? {
        for plist in [path + "/Contents/Info.plist", path + "/Info.plist", path + "/WrappedBundle/Info.plist"] {
            guard let data = FileManager.default.contents(atPath: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] is String else { continue }
            return info
        }
        return nil
    }

    struct Signature {
        var team: String?
        var groups: [String]
    }

    static func teamID(at path: String) -> String? { signature(at: path)?.team }

    /// Team id and application groups from a bundle's signature.
    static func signature(at path: String) -> Signature? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        let entitlements = dictionary[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return Signature(
            team: dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
            groups: entitlements?["com.apple.security.application-groups"] as? [String] ?? [])
    }
}

public enum ContainerIdentity {
    /// Analytics and SDK settings files that sit in every app's preferences and say nothing about whose they are.
    private static let noise = ["com.apple.", "com.firebase.", "com.google.", "com.facebook.", "com.crashlytics.", "io.fabric.",
                                "com.appsflyer.", "com.adjust.", "com.unity3d.", "com.unity.", "io.sentry.", "com.amplitude."]

    /// An app keeps its settings in a file named after its bundle id inside its own container,
    /// usually next to files from the libraries it uses. Returns every id-shaped name found.
    public static func bundleIDs(inContainerAt path: String) -> [String] {
        // macOS records the owner in the container's metadata. Reading it needs Full Disk
        // Access; without it, fall back to what the app keeps inside.
        if let id = metadataIdentifier(ofContainerAt: path) { return [id] }
        let preferences = path + "/Data/Library/Preferences"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: preferences)) ?? []
        return names.sorted().compactMap { name -> String? in
            guard name.hasSuffix(".plist") else { return nil }
            let id = String(name.dropLast(6))
            guard OrphanDetector.looksLikeBundleID(id), !noise.contains(where: id.lowercased().hasPrefix) else { return nil }
            return id
        }
    }
}

extension ContainerIdentity {
    static func metadataIdentifier(ofContainerAt path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path + "/.com.apple.containermanagerd.metadata.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["MCMMetadataIdentifier"] as? String, !id.isEmpty else { return nil }
        return id
    }
}

extension ClassifierContext {
    /// Counts app bundles found elsewhere (by the scan) as installed.
    public mutating func addApps(at paths: [String]) {
        let apps = InstalledApps.inventory(ofAppsAt: paths, homePath: homePath)
        installedBundleIDs.formUnion(apps.bundleIDs)
        installedAppNames.formUnion(apps.names)
        installedAppFiles.formUnion(apps.fileNames)
    }

    /// Context describing the real machine. Reads application folders; call off the main thread.
    ///
    /// - Parameter history: where apps seen installed are remembered; updated with what is installed now.
    public static func live(appBundlePath: String? = Bundle.main.bundlePath, history: AppHistory? = nil) -> ClassifierContext {
        let home = SystemInfo.realHomePath
        let apps = InstalledApps.scan(homePath: home)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var context = ClassifierContext(
            homePath: home,
            installedBundleIDs: apps.bundleIDs,
            installedTeamIDs: apps.teamIDs,
            runningBundleIDs: running,
            installedAppNames: apps.names,
            isRegistered: { id in
                // LaunchServices keeps pointing at apps that sit in the Trash or are gone.
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains { url in
                    // An app on a disk that is not connected right now is still installed.
                    !InstalledApps.isDiscarded(url.path) && (FileManager.default.fileExists(atPath: url.path) || url.path.hasPrefix("/Volumes/"))
                }
            },
            appLastUsed: { path in
                guard let item = MDItemCreate(nil, path as CFString) else { return nil }
                return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            },
            containerIdentity: { ContainerIdentity.bundleIDs(inContainerAt: $0) },
            appBundlePath: appBundlePath?.hasSuffix(".app") == true ? appBundlePath : nil
        )
        context.installedAppFiles = apps.fileNames
        context.installedGroups = apps.groups
        context.installRecords = InstallRecord.load()
        context.userCacheFolder = SystemInfo.userCacheFolder
        if let history {
            let here = Set(apps.bundleIDs.map { $0.lowercased() })
            context.removedApps = history.update(with: apps.records).filter { !here.contains($0.bundleID.lowercased()) }
        }
        return context
    }
}
