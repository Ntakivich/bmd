import Darwin
import Foundation

/// Thresholds, advice texts and the list of well-known background helpers for WATCH findings.
public struct WatchCatalog: Codable, Sendable {
    public struct Thresholds: Codable, Sendable {
        public var heavyRank: Int
        public var heavyCPUPercent: Double
        public var heavyMemoryMB: Double
        public var backgroundCPUPercent: Double
        public var backgroundMemoryMB: Double
        /// At most this many findings are shown, most important first.
        public var maxFindings: Int
        /// How many of the heaviest apps the report explains.
        public var topApps: Int
        public var memoryGrowthMinutes: Int
        public var memoryGrowthMB: Double
        public var memoryGrowthRatio: Double
        public var respawnsPerHour: Double
        public var switchesPerSecond: Double
        public var switchStormMaxCPUPercent: Double
        public var rosettaCPUSeconds: Double
        /// Minutes out of sight after which an app that was also in front answers for its background work.
        public var backgroundMinutes: Int
        public var partlyBackgroundCPUPercent: Double
        public var partlyBackgroundAttentionPercent: Double
        /// A part of macOS is mentioned when it was this busy on average, and did at least this much
        /// work: two cores for a minute and a half count as much as half a core for six.
        public var systemBusyCPUPercent: Double
        public var systemBusyCPUSeconds: Double
        /// Right now, a program is pointed out when it keeps this much of a core busy for this long.
        public var busyNowPercent: Double
        public var busyNowSeconds: Double
        public var helperProcesses: Int
        public var helperMemoryMB: Double
        /// Rate-based findings need at least this much observation to mean anything.
        public var minimumSessionSeconds: Double
    }

    public struct KnownHelper: Codable, Sendable {
        public var id: String
        public var title: String
        /// Case-insensitive fragments looked for in executable paths and launch item labels.
        public var match: [String]
        public var what: String
        public var advice: String
    }

    public struct AppTip: Codable, Sendable {
        /// Fragments looked for in the app's or executable's path (case-sensitive: `/node` must not match `Nodes`).
        public var match: [String]
        public var tip: String
    }

    /// A part of macOS that is sometimes busy for long, and why.
    public struct SystemWorker: Codable, Sendable {
        public var match: String
        public var advice: String
    }

    public var version: Int
    public var thresholds: Thresholds
    /// What to do about each kind of finding.
    public var advice: [String: String]
    /// How the user can verify each kind of finding themselves.
    public var checks: [String: String]
    public var knownHelpers: [KnownHelper]
    public var appTips: [AppTip]
    public var systemWorkers: [SystemWorker]

    public static func bundled() throws -> WatchCatalog {
        guard let url = CoreResources.url("watch-rules", "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try load(Data(contentsOf: url))
    }

    public static func load(_ data: Data) throws -> WatchCatalog {
        let catalog = try JSONDecoder().decode(WatchCatalog.self, from: data)
        try catalog.validate()
        return catalog
    }

    public func validate() throws {
        for kind in WatchFinding.Kind.allCases {
            if let key = kind.adviceKey, advice[key]?.isEmpty != false {
                throw RuleCatalog.ValidationError.invalid(rule: kind.rawValue, reason: "missing advice text")
            }
            if checks[kind.rawValue]?.isEmpty != false {
                throw RuleCatalog.ValidationError.invalid(rule: kind.rawValue, reason: "missing check text")
            }
        }
        for tip in appTips where tip.tip.isEmpty || tip.match.isEmpty || tip.match.contains(where: { $0.count < 4 }) {
            throw RuleCatalog.ValidationError.invalid(rule: tip.match.first ?? "?", reason: "app tip needs text and fragments of 4+ characters")
        }
        for worker in systemWorkers where worker.advice.isEmpty || worker.match.count < 4 {
            throw RuleCatalog.ValidationError.invalid(rule: worker.match, reason: "system worker needs advice and a name of 4+ characters")
        }
        var seen = Set<String>()
        for helper in knownHelpers {
            guard seen.insert(helper.id).inserted else { throw RuleCatalog.ValidationError.duplicateID(helper.id) }
            if helper.match.isEmpty || helper.match.contains(where: { $0.count < 5 }) {
                throw RuleCatalog.ValidationError.invalid(rule: helper.id, reason: "match fragments must be at least 5 characters")
            }
            if helper.title.isEmpty || helper.what.isEmpty || helper.advice.isEmpty {
                throw RuleCatalog.ValidationError.invalid(rule: helper.id, reason: "title, what and advice are required")
            }
        }
    }

    public func tip(for paths: [String]) -> String? {
        appTips.first { tip in tip.match.contains { fragment in paths.contains { $0.contains(fragment) } } }?.tip
    }

    /// By exact name: a prefix would let `birdwatch` pass for `bird`.
    public func systemWorker(_ name: String) -> SystemWorker? { systemWorkers.first { name == $0.match } }

    public func helper(matching text: String) -> KnownHelper? { HelperMatcher(self).helper(in: text) }
}

/// Looks for many fragments in many texts. Compares bytes: going through `String.contains`
/// took most of the time a report took to build.
struct HelperMatcher {
    private let helpers: [(helper: WatchCatalog.KnownHelper, fragments: [[UInt8]])]

    init(_ catalog: WatchCatalog) {
        helpers = catalog.knownHelpers.map { helper in (helper, helper.match.map { Array($0.lowercased().utf8) }) }
    }

    func helper(in text: String) -> WatchCatalog.KnownHelper? {
        let bytes = Array(text.lowercased().utf8)
        return bytes.withUnsafeBytes { haystack in
            helpers.first { entry in
                entry.fragments.contains { fragment in
                    fragment.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
                }
            }?.helper
        }
    }
}
