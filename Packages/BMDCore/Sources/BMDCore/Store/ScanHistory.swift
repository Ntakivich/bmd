import Foundation

/// What one DISK scan found, kept so IMPROVE can advise without scanning again.
public struct ScanSummary: Codable, Sendable, Equatable {
    public var date: Date
    public var root: String
    public var scannedBytes: Int64
    public var safeBytes: Int64
    public var attentionBytes: Int64
    /// Leftovers of removed apps: number of apps, and bytes.
    public var leftoverApps: Int
    public var leftoverBytes: Int64
    /// Names of apps not used for months.
    public var unusedApps: [String]
    public var duplicateBytes: Int64
    /// Bytes per category, for "where does the space go".
    public var categories: [String: Int64]
    /// Project folders (`node_modules`, build output) found: worth keeping out of Spotlight.
    public var projectFolders: Int
    /// What the Trash held, when it could be read.
    public var trashBytes: Int64?
    /// Space in use on the whole volume.
    public var volumeUsed: Int64?
    /// The scan stayed out of the places macOS asks about, so it saw less.
    public var quiet: Bool?

    public init(date: Date, root: String, findings: [DiskFinding], scannedBytes: Int64) {
        self.date = date
        self.root = root
        self.scannedBytes = scannedBytes
        safeBytes = findings.filter { $0.label == .safe }.reduce(0) { $0 + $1.size }
        attentionBytes = findings.filter { $0.label == .attention }.reduce(0) { $0 + $1.size }
        let leftovers = findings.filter { $0.category == OrphanDetector.category }
        leftoverApps = Set(leftovers.compactMap(\.owner)).count
        leftoverBytes = leftovers.reduce(0) { $0 + $1.size }
        unusedApps = findings.filter { $0.source == .heuristic("unused-app") }.map(\.title)
        duplicateBytes = findings.filter { $0.source == .heuristic("duplicate-file") || $0.source == .heuristic("duplicate-app") }
            .reduce(0) { $0 + $1.size }
        categories = Dictionary(grouping: findings, by: \.category).mapValues { $0.reduce(0) { $0 + $1.size } }
        let projectRules = ["node-modules", "build", "target", "venv", "vendor", "pods", "tox", "terraform"]
        projectFolders = findings.filter { finding in
            if case .rule(let id) = finding.source { return projectRules.contains { id.contains($0) } }
            return false
        }.count
    }
}

/// What grew and shrank between two scans of the same folder.
public struct ScanChanges: Sendable, Equatable {
    public var since: Date
    /// Change of the space in use on the volume.
    public var volume: Int64?
    /// The categories that grew most, largest first.
    public var grown: [(category: String, bytes: Int64)]

    public init(since: Date, volume: Int64?, grown: [(category: String, bytes: Int64)]) {
        self.since = since
        self.volume = volume
        self.grown = grown
    }

    public static func == (a: ScanChanges, b: ScanChanges) -> Bool {
        a.since == b.since && a.volume == b.volume && a.grown.map(\.category) == b.grown.map(\.category) && a.grown.map(\.bytes) == b.grown.map(\.bytes)
    }

    /// Compares with the newest earlier scan of the same kind and folder at least `hours` older, so a
    /// rescan a minute later does not hide what happened since yesterday.
    public static func between(_ summary: ScanSummary, and history: [ScanSummary], hours: Double = 12, minimum: Int64 = 100_000_000) -> ScanChanges? {
        guard let before = history.filter({ $0.root == summary.root && ($0.quiet ?? false) == (summary.quiet ?? false) && summary.date.timeIntervalSince($0.date) >= hours * 3600 })
            .max(by: { $0.date < $1.date }) else { return nil }
        let grown = summary.categories
            .map { (category: $0.key, bytes: $0.value - (before.categories[$0.key] ?? 0)) }
            .filter { $0.bytes >= minimum }
            .sorted { ($0.bytes, $0.category) > ($1.bytes, $1.category) }
        var volume: Int64?
        if let now = summary.volumeUsed, let then = before.volumeUsed { volume = now - then }
        return ScanChanges(since: before.date, volume: volume, grown: Array(grown.prefix(3)))
    }
}

/// The newest scan summaries, stored as a small JSON file.
public struct ScanHistory: Sendable {
    public let path: String
    public var limit = 30

    public init(path: String) {
        self.path = path
    }

    public func load() -> [ScanSummary] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return ((try? decoder.decode([ScanSummary].self, from: data)) ?? []).sorted { $0.date > $1.date }
    }

    /// Adds a summary, newest first, dropping the oldest beyond `limit`.
    @discardableResult
    public func append(_ summary: ScanSummary) throws -> [ScanSummary] {
        let all = Array(([summary] + load()).prefix(limit))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try encoder.encode(all).write(to: URL(fileURLWithPath: path), options: .atomic)
        return all
    }
}
