import Foundation

/// Which paths each app is known to leave behind, distilled from Homebrew Cask by
/// `scripts/update-leftovers.py`. Paths start with `~/Library/…` or `/Library/…` and may
/// hold globs; see `OrphanDetector` for how they are used.
public struct LeftoverCatalog: Codable, Sendable {
    public struct App: Codable, Sendable, Equatable {
        public var name: String
        /// File names of its app bundles, without `.app`.
        public var apps: [String]
        public var paths: [String]
        /// Installer package ids.
        public var packages: [String]?

        public init(name: String, apps: [String], paths: [String], packages: [String]? = nil) {
            self.name = name
            self.apps = apps
            self.paths = paths
            self.packages = packages
        }
    }

    public var version: Int
    public var source: String
    public var apps: [App]

    public init(version: Int = 1, source: String = "", apps: [App] = []) {
        self.version = version
        self.source = source
        self.apps = apps
    }

    public static func bundled() throws -> LeftoverCatalog {
        guard let url = CoreResources.url("leftovers", "json") else { throw CocoaError(.fileNoSuchFile) }
        let catalog = try JSONDecoder().decode(LeftoverCatalog.self, from: Data(contentsOf: url))
        try catalog.validate()
        return catalog
    }

    /// The file is generated, but it decides what is offered for trashing, so it is checked again here.
    public func validate() throws {
        for app in apps {
            func fail(_ reason: String) -> RuleCatalog.ValidationError { .invalid(rule: app.name, reason: reason) }
            if app.name.isEmpty || app.apps.isEmpty || app.paths.isEmpty { throw fail("name, apps and paths are required") }
            for path in app.paths {
                guard let (place, rest) = Self.split(path) else { throw fail("not in a per-app folder: \(path)") }
                let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count > 2 || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.allSatisfy { "*?".contains($0) } }) {
                    throw fail("bad path: \(path)")
                }
                _ = place
            }
        }
    }

    /// `~/Library/Caches/com.foo` -> (`~/Library/Caches`, `com.foo`), for known per-app folders only.
    static func split(_ path: String) -> (place: String, rest: String)? {
        for place in OrphanDetector.places where path.hasPrefix(place.key + "/") {
            return (place.key, String(path.dropFirst(place.key.count + 1)))
        }
        return nil
    }

    /// Folders that hold entries of several apps (`~/Library/Application Support/Microsoft`),
    /// by place key. Their children have to be listed too.
    public var sharedParents: [String: Set<String>] {
        var parents: [String: Set<String>] = [:]
        for app in apps {
            for path in app.paths {
                guard let (place, rest) = Self.split(path), let slash = rest.firstIndex(of: "/") else { continue }
                let parent = String(rest[..<slash])
                if !parent.contains("*"), !parent.contains("?") { parents[place, default: []].insert(parent) }
            }
        }
        return parents
    }
}

/// Fast lookup of catalog paths: exact names by dictionary, globs one by one.
struct LeftoverIndex {
    private var exact: [String: [Int]] = [:]
    private var globs: [String: [(pattern: String, app: Int)]] = [:]
    let apps: [LeftoverCatalog.App]

    init(_ catalog: LeftoverCatalog) {
        apps = catalog.apps
        for (index, app) in apps.enumerated() {
            for path in app.paths {
                guard let (place, rest) = LeftoverCatalog.split(path) else { continue }
                if rest.contains("*") || rest.contains("?") {
                    globs[place, default: []].append((rest.lowercased(), index))
                } else {
                    exact[place + "/" + rest.lowercased(), default: []].append(index)
                }
            }
        }
    }

    /// Every catalogued app that mentions this entry (`name` or `parent/name`).
    func apps(at relative: String, in place: String) -> [Int] {
        let lowered = relative.lowercased()
        var found = exact[place + "/" + lowered] ?? []
        for glob in globs[place] ?? [] where OrphanDetector.matches(glob.pattern, lowered, pathname: true) { found.append(glob.app) }
        return found
    }
}
