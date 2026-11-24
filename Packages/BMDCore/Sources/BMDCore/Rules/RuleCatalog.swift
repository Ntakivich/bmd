import Foundation

/// One declarative cleanup rule. Exactly one matcher family is used per rule:
/// anchored `paths`, or a "found anywhere in project folders" matcher (`names` / `selfMarker`).
public struct DiskRule: Codable, Sendable, Equatable {
    public let id: String
    public let category: String
    /// Display title; `{name}` is replaced by the matched item's name. Defaults to the name.
    public var title: String?
    public let label: DiskLabel
    public let explanation: String

    /// Absolute (`/…`) or home-relative (`~/…`) patterns. Any component may be a glob.
    public var paths: [String]?
    /// Directory names matched anywhere inside the user's project folders.
    public var names: [String]?
    /// The matched directory must directly contain this entry (e.g. `pyvenv.cfg`).
    public var selfMarker: String?
    /// The matched directory's parent must directly contain one of these entries.
    public var parentMarkers: [String]?

    /// Globs on the matched item's name that are skipped.
    public var exclude: [String]?
    public var minSize: Int64?
    /// Only match when nothing inside was modified for this many days.
    public var staleDays: Int?
    /// Only match when the surrounding project (the parent, minus this item) is this stale.
    public var projectStaleDays: Int?
    /// The item is named after a bundle id; if that app is running, downgrade to attention.
    public var runningCheck: Bool?
    public var trashable: Bool?
    public var command: String?
    /// Matches named like `Product2023.3` are grouped by product within their folder and
    /// only the older versions are reported; `{newest}` in the explanation names the newest.
    public var olderVersionsOnly: Bool?
}

/// An app maker whose data folders are named after it rather than after a bundle id
/// (`~/Library/Application Support/JetBrains`), so leftovers can be recognised once
/// none of its apps is installed.
public struct AppVendor: Codable, Sendable, Equatable {
    /// Shown as the owner of the leftovers, e.g. "JetBrains".
    public let name: String
    /// Bundle id prefixes of its apps (`com.jetbrains.`). While any installed or running
    /// app matches one, the vendor is present. Entries named by an id with one of these
    /// prefixes belong to this vendor too.
    public let owners: [String]
    /// Entry names (globs, case-insensitive) in the per-app Library folders that belong
    /// to the vendor. May be one level deep: `Google/AndroidStudio*`.
    public var folders: [String]?
    /// Its folders can hold the user's own work (notes, decks, collections). Leftovers
    /// are then labelled attention instead of safe.
    public var keepsUserData: Bool?
    /// Id prefixes of entries that are its own though none of its apps has such an id (a
    /// shared updater: `com.microsoft.autoupdate`). Still on disk does not mean still needed.
    public var claims: [String]?
    /// Dot-folders in the home folder: `.cursor`.
    public var home: [String]?

    public init(name: String, owners: [String], folders: [String]? = nil, keepsUserData: Bool? = nil, claims: [String]? = nil) {
        self.claims = claims
        self.name = name
        self.owners = owners
        self.folders = folders
        self.keepsUserData = keepsUserData
    }

    func claims(id: String) -> Bool {
        let lowered = id.lowercased()
        return (claims ?? []).contains { lowered == $0.lowercased() || lowered.hasPrefix($0.lowercased()) }
    }

    /// True when `id` (a bundle id or an id-shaped entry name) belongs to this vendor.
    func owns(id: String) -> Bool {
        let lowered = id.lowercased()
        // `com.vendor.` covers the vendor's ids; `com.vendor.app` also covers `com.vendor.app2`.
        return owners.contains { owner in
            let prefix = owner.lowercased()
            return lowered.hasPrefix(prefix) || lowered + "." == prefix
        }
    }
}

public struct RuleCatalog: Codable, Sendable {
    public let version: Int
    public let rules: [DiskRule]
    /// Makers whose leftovers are recognised by folder name.
    public var vendors: [AppVendor]? = nil
    /// Folder names in the per-app Library folders that belong to macOS or are shared by
    /// many apps; never reported as leftovers when nothing installed matches them.
    public var leftoverIgnore: [String]? = nil

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case duplicateID(String)
        case invalid(rule: String, reason: String)

        public var description: String {
            switch self {
            case .duplicateID(let id): "duplicate rule id \(id)"
            case .invalid(let rule, let reason): "rule \(rule): \(reason)"
            }
        }
    }

    public static func bundled() throws -> RuleCatalog {
        guard let url = CoreResources.url("disk-rules", "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try load(Data(contentsOf: url))
    }

    public static func load(_ data: Data) throws -> RuleCatalog {
        let catalog = try JSONDecoder().decode(RuleCatalog.self, from: data)
        try catalog.validate()
        return catalog
    }

    /// Entry names the scanner must record so marker-based rules can be evaluated.
    public var markerNames: Set<String> {
        var names = Set<String>()
        for rule in rules {
            if let marker = rule.selfMarker { names.insert(marker) }
            names.formUnion(rule.parentMarkers ?? [])
        }
        return names
    }

    public func validate() throws {
        // A placeholder home is enough to check that no rule targets a protected location.
        let home = "/Users/_validate"
        let guardian = PathGuard(homePath: home)
        var seen = Set<String>()
        for rule in rules {
            func fail(_ reason: String) -> ValidationError { .invalid(rule: rule.id, reason: reason) }
            guard !rule.id.isEmpty, seen.insert(rule.id).inserted else { throw ValidationError.duplicateID(rule.id) }
            if rule.category.isEmpty || rule.explanation.isEmpty { throw fail("category and explanation are required") }

            let anchored = !(rule.paths ?? []).isEmpty
            let floating = !(rule.names ?? []).isEmpty || rule.selfMarker != nil
            if anchored == floating { throw fail("needs either paths, or names/selfMarker, but not both") }
            if anchored, rule.parentMarkers != nil || rule.projectStaleDays != nil {
                throw fail("parentMarkers and projectStaleDays only apply to names/selfMarker rules")
            }
            for pattern in rule.paths ?? [] {
                guard pattern.hasPrefix("/") || pattern.hasPrefix("~/") else { throw fail("path must start with / or ~/: \(pattern)") }
                let components = pattern.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
                if components.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) { throw fail("bad path: \(pattern)") }
                if components.count < (pattern.hasPrefix("~/") ? 1 : 2) { throw fail("path too shallow: \(pattern)") }
                let concrete = pattern.hasPrefix("~/") ? home + pattern.dropFirst(1) : pattern
                if rule.trashable != false, guardian.isProtected(concrete.replacingOccurrences(of: "*", with: "x")) {
                    throw fail("targets a protected location: \(pattern)")
                }
            }
            for name in (rule.names ?? []) + (rule.parentMarkers ?? []) + [rule.selfMarker].compactMap({ $0 }) {
                if name.isEmpty || name.contains("/") { throw fail("bad name: \(name)") }
            }
            if let days = rule.staleDays, days <= 0 { throw fail("staleDays must be positive") }
            if let days = rule.projectStaleDays, days <= 0 { throw fail("projectStaleDays must be positive") }
            if let size = rule.minSize, size < 0 { throw fail("minSize must not be negative") }
        }
        var vendorNames = Set<String>()
        for vendor in vendors ?? [] {
            func fail(_ reason: String) -> ValidationError { .invalid(rule: "vendor \(vendor.name)", reason: reason) }
            guard !vendor.name.isEmpty, vendorNames.insert(vendor.name).inserted else { throw ValidationError.duplicateID(vendor.name) }
            // `com.vendor.` or `vendorname.`; never a bare top-level domain such as `com.`.
            let tooBroad = vendor.owners.contains { owner in
                let parts = owner.split(separator: ".")
                return !owner.contains(".") || parts.isEmpty || (parts.count == 1 && parts[0].count <= 4)
            }
            if (vendor.claims ?? []).contains(where: { $0.split(separator: ".").count < 3 }) {
                throw fail("claims must name one product, such as com.vendor.updater")
            }
            if vendor.owners.isEmpty || tooBroad { throw fail("owners must be bundle id prefixes such as com.vendor.") }
            if (vendor.home ?? []).contains(where: { !$0.hasPrefix(".") || $0.count < 3 || $0.contains("/") || $0.contains("*") || $0 == ".ssh" || $0 == ".config" }) {
                throw fail("home entries must be dot-folder names")
            }
            for folder in vendor.folders ?? [] {
                let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count > 2 || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "*" }) {
                    throw fail("bad folder: \(folder)")
                }
            }
        }
    }
}
