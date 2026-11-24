import Foundation

/// One installed app and everything that says which data is its own. Remembered, so that
/// once the app is gone its remains can be recognised exactly.
public struct AppRecord: Codable, Sendable, Equatable {
    public var bundleID: String
    public var name: String
    public var path: String
    public var team: String?
    /// Application groups from its entitlements and its extensions': the exact names of its group containers.
    public var groups: [String]
    /// Bundle ids of the helpers and extensions inside it.
    public var ids: [String]
    /// File, bundle and display names.
    public var names: [String]
    public var firstSeen: Date
    public var lastSeen: Date

    public init(
        bundleID: String, name: String, path: String, team: String? = nil, groups: [String] = [], ids: [String] = [],
        names: [String] = [], firstSeen: Date = Date(), lastSeen: Date = Date()
    ) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.team = team
        self.groups = groups
        self.ids = ids
        self.names = names
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }

    /// `id` is this app's, or one of its helpers'.
    func owns(id: String) -> Bool {
        let lowered = id.lowercased()
        return ([bundleID] + ids).contains { own in
            let own = own.lowercased()
            return lowered == own || lowered.hasPrefix(own + ".")
        }
    }
}

/// The apps bmd has ever seen installed, in a small JSON file.
public struct AppHistory: Sendable {
    public let path: String
    /// Records of removed apps are kept this long.
    public var keepDays = 730.0

    public init(path: String) {
        self.path = path
    }

    public func load() -> [AppRecord] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([AppRecord].self, from: data)) ?? []
    }

    /// Merges the apps installed now into the history and returns all of it.
    @discardableResult
    public func update(with current: [AppRecord], now: Date = Date()) -> [AppRecord] {
        let known = Dictionary(load().map { ($0.bundleID.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var merged = known
        for var record in current {
            let key = record.bundleID.lowercased()
            if let old = known[key] {
                record.firstSeen = old.firstSeen
                // Helpers come and go between versions; remember them all.
                record.ids = Array(Set(record.ids + old.ids)).sorted()
                record.groups = Array(Set(record.groups + old.groups)).sorted()
                record.names = Array(Set(record.names + old.names)).sorted()
            } else {
                record.firstSeen = now
            }
            record.lastSeen = now
            merged[key] = record
        }
        let kept = merged.values
            .filter { now.timeIntervalSince($0.lastSeen) < keepDays * 86_400 }
            .sorted { $0.bundleID < $1.bundleID }
        // An unreadable Applications folder must not look like every app being removed.
        guard !current.isEmpty else { return kept }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(kept) {
            try? FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return kept
    }
}

/// What macOS's installer remembers: which packages were installed, and when.
public struct InstallRecord: Sendable, Equatable {
    public var name: String
    public var packages: [String]
    public var date: Date

    public init(name: String, packages: [String], date: Date) {
        self.name = name
        self.packages = packages
        self.date = date
    }

    public static let historyPath = "/Library/Receipts/InstallHistory.plist"

    /// Third-party installs, newest first. Empty when the file cannot be read.
    public static func load(from path: String = historyPath) -> [InstallRecord] {
        guard let data = FileManager.default.contents(atPath: path),
              let entries = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let name = entry["displayName"] as? String, let date = entry["date"] as? Date else { return nil }
            let packages = (entry["packageIdentifiers"] as? [String] ?? []).filter { !$0.hasPrefix("com.apple.") }
            return packages.isEmpty ? nil : InstallRecord(name: name, packages: packages, date: date)
        }
        .sorted { $0.date > $1.date }
    }
}
