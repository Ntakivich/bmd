import Foundation

/// Facts about the machine that classification depends on, injected so tests can fake them.
public struct ClassifierContext: Sendable {
    public var homePath: String
    public var now: Date
    /// Bundle ids of every app found on disk, including helpers and extensions nested in them.
    public var installedBundleIDs: Set<String>
    /// Team ids of installed apps' signatures.
    public var installedTeamIDs: Set<String>
    public var runningBundleIDs: Set<String>
    /// Names of installed apps, normalised by `AppNames.normalize`: file names, bundle and
    /// executable names, and the vendor and product parts of their bundle ids.
    public var installedAppNames: Set<String>
    /// File names of installed apps only, normalised: the strictest "is this app here" test.
    public var installedAppFiles: Set<String> = []
    /// Application groups claimed by installed apps: group containers that are in use.
    public var installedGroups: Set<String> = []
    /// Apps bmd has seen installed that are no longer here.
    public var removedApps: [AppRecord] = []
    /// What macOS's installer put on this Mac.
    public var installRecords: [InstallRecord] = []
    /// The per-user cache folder in `/private/var/folders`, whose entries are named by bundle id.
    public var userCacheFolder: String?
    /// Whether the system knows an app with this bundle id anywhere (LaunchServices).
    public var isRegistered: @Sendable (String) -> Bool
    /// Last time an app bundle at this path was opened, when known.
    public var appLastUsed: @Sendable (String) -> Date?
    /// Bundle ids that a container folder named by a UUID (as iOS apps' containers are)
    /// might belong to, judging by what is inside it.
    public var containerIdentity: @Sendable (String) -> [String]
    /// Bundle id and names of the app bundle at a path.
    public var appIdentity: @Sendable (String) -> AppIdentity?
    public var appBundlePath: String?

    public init(
        homePath: String,
        now: Date = Date(),
        installedBundleIDs: Set<String> = [],
        installedTeamIDs: Set<String> = [],
        runningBundleIDs: Set<String> = [],
        installedAppNames: Set<String> = [],
        isRegistered: @escaping @Sendable (String) -> Bool = { _ in false },
        appLastUsed: @escaping @Sendable (String) -> Date? = { _ in nil },
        containerIdentity: @escaping @Sendable (String) -> [String] = { _ in [] },
        appIdentity: @escaping @Sendable (String) -> AppIdentity? = { InstalledApps.identity(at: $0) },
        appBundlePath: String? = nil
    ) {
        self.homePath = homePath
        self.now = now
        self.installedBundleIDs = installedBundleIDs
        self.installedTeamIDs = installedTeamIDs
        self.runningBundleIDs = runningBundleIDs
        self.installedAppNames = installedAppNames
        self.isRegistered = isRegistered
        self.appLastUsed = appLastUsed
        self.containerIdentity = containerIdentity
        self.appIdentity = appIdentity
        self.appBundlePath = appBundlePath
    }

    /// The bundle id a container folder belongs to: its name, or for UUID-named folders whatever can be worked out.
    func containerID(name: String, path: String) -> String? {
        guard UUID(uuidString: name) != nil else { return name }
        let candidates = containerIdentity(path)
        // An installed app among the candidates settles it; a single candidate is taken at its
        // word; several unknown ones are left unidentified rather than guessed at.
        if let installed = candidates.first(where: {
            isOwned($0, among: installedBundleIDs) || isOwned($0, among: runningBundleIDs) || isRegistered($0)
        }) { return installed }
        return candidates.count == 1 ? candidates[0] : nil
    }

    var pathGuard: PathGuard { PathGuard(homePath: homePath, appBundlePath: appBundlePath) }

    func age(of timestamp: Int64) -> TimeInterval {
        now.timeIntervalSince1970 - TimeInterval(timestamp)
    }

    /// True when `id` belongs to something present: an exact match, a child id of an
    /// installed app (`com.foo.app.helper`), or a parent id of one.
    func isOwned(_ id: String, among ids: Set<String>) -> Bool {
        let needle = id.lowercased()
        for candidate in ids {
            let other = candidate.lowercased()
            if other == needle || needle.hasPrefix(other + ".") || other.hasPrefix(needle + ".") { return true }
        }
        return false
    }

    /// True when a folder named `name` plausibly belongs to an installed app, judging by
    /// names alone. Errs towards yes: a wrong yes only hides a leftover.
    func isNameOwned(_ name: String) -> Bool {
        let needle = AppNames.normalize(name)
        guard !needle.isEmpty else { return true }
        for candidate in installedAppNames {
            if candidate == needle { return true }
            guard min(candidate.count, needle.count) >= 4 else { continue }
            if needle.hasPrefix(candidate) || candidate.hasPrefix(needle) { return true }
        }
        return false
    }
}

public struct AppIdentity: Sendable, Equatable {
    public var bundleID: String
    /// File name without `.app`, then bundle, display and executable names.
    public var names: [String]
    public var version: String?

    public init(bundleID: String, names: [String], version: String? = nil) {
        self.bundleID = bundleID
        self.names = names
        self.version = version
    }
}

public enum AppNames {
    /// Lowercased letters and digits only: `Visual Studio Code` -> `visualstudiocode`.
    public static func normalize(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
    }

    /// The names an app might use for its data folders.
    public static func tokens(bundleID: String?, names: [String]) -> Set<String> {
        var tokens = Set(names.map(normalize))
        if let bundleID {
            // `com.vendor.product.more` -> vendor, product, more
            for part in bundleID.split(separator: ".").dropFirst() { tokens.insert(normalize(String(part))) }
        }
        tokens.remove("")
        return tokens
    }
}
