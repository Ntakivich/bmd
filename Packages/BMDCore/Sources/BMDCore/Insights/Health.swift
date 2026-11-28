import Foundation

// MARK: - Inputs

/// The parts of one WATCH session that IMPROVE needs.
public struct WatchDigest: Sendable, Equatable {
    public struct AppLoad: Sendable, Equatable {
        public var name: String
        public var path: String
        public var cpu: Double
        public var memory: UInt64
    }

    public var sessionID: Int64
    public var date: Date
    public var activeSeconds: Double
    /// The session is still going; this is what it saw so far.
    public var isRunning: Bool
    public var minutes: Int
    public var pressureWarningMinutes: Int
    public var pressureCriticalMinutes: Int
    public var thermalMinutes: Int
    /// Percentage points of battery lost per hour on battery; nil without enough time on battery.
    public var batteryDropPerHour: Double?
    public var batteryMinutes = 0
    public var findings: [WatchFinding]
    /// Third-party apps that worked while never in front.
    public var background: [AppLoad]
    /// The apps holding the most memory, largest first.
    public var memoryHogs: [AppLoad]
    /// Average load of every measured app worth mentioning, for "compared with usual".
    public var apps: [AppLoad]
    /// Shares of the whole Mac, 0…1.
    public var averageCPU = 0.0, peakCPU = 0.0, averageMemory = 0.0, peakMemory = 0.0
    public var averageGPU: Double?
    public var peakGPU: Double?
    /// Minutes with nearly every core busy.
    public var saturatedMinutes = 0
    /// Minutes in which the Mac was warm, not yet slowing down.
    public var warmMinutes = 0
    /// Parts of macOS that kept the Mac busy, with what they were doing.
    public var systemBusy: [SystemLoad] = []
    public struct SystemLoad: Sendable, Equatable {
        public var name: String
        /// Percent of one core.
        public var cpu: Double
        public var why: String
    }
    /// The app that used the most energy, and its share.
    public var topApp: String?
    public var topAppShare = 0.0

    public init(report: WatchReport, backgroundCPU: Double = 2) {
        sessionID = report.session.id
        date = report.session.startedAt
        activeSeconds = report.session.activeSeconds
        isRunning = report.session.endedAt == nil
        minutes = report.series.minutes.count
        pressureWarningMinutes = report.series.pressure.filter { $0 >= 2 }.count
        pressureCriticalMinutes = report.series.pressure.filter { $0 >= 4 }.count
        thermalMinutes = report.series.thermal.filter { $0 >= 2 }.count
        (batteryDropPerHour, batteryMinutes) = Self.drain(report.series)
        findings = report.findings + report.systemNotes
        averageCPU = report.averageCPU
        peakCPU = report.peakCPU
        averageMemory = report.averageMemory
        peakMemory = report.peakMemory
        averageGPU = report.averageGPU
        peakGPU = report.peakGPU
        saturatedMinutes = report.series.cpu.filter { $0 >= 0.85 }.count
        warmMinutes = report.series.thermal.filter { $0 == 1 }.count
        let busy = report.signals.filter { $0.kind == .systemBusy }
        systemBusy = report.apps.compactMap { app in
            busy.first { $0.subject == app.id }.map { SystemLoad(name: app.name, cpu: app.averageCPU, why: $0.advice) }
        }
        topApp = report.apps.first?.name
        topAppShare = report.apps.first?.energyShare ?? 0
        let measured = report.apps.filter(\.hasMetrics)
        let partly = Set(report.signals.filter { $0.kind == .backgroundCPU }.map(\.subject))
        let minuteCount = Double(max(minutes, 1))
        background = measured.compactMap { app in
            guard app.signing != .apple else { return nil }
            // What an app did while it was not in front, averaged over the whole session.
            let cpu = app.frontShare == 0 ? app.averageCPU
                : partly.contains(app.id) ? app.backgroundCPU * Double(app.backgroundMinutes) / minuteCount : 0
            return cpu >= backgroundCPU ? AppLoad(name: app.name, path: app.id, cpu: cpu, memory: app.averageMemory) : nil
        }
        memoryHogs = measured.sorted { $0.averageMemory > $1.averageMemory }.prefix(3)
            .map { AppLoad(name: $0.name, path: $0.id, cpu: $0.averageCPU, memory: $0.averageMemory) }
        apps = measured.filter { $0.averageCPU >= 0.5 || $0.averageMemory >= 200 << 20 }
            .map { AppLoad(name: $0.name, path: $0.id, cpu: $0.averageCPU, memory: $0.averageMemory) }
    }

    /// Battery lost per hour over the minutes actually spent on battery (charging in between does not count).
    static func drain(_ series: WatchReport.Series) -> (perHour: Double?, minutes: Int) {
        var lost = 0, minutes = 0
        for index in series.battery.indices where index < series.onBattery.count && series.onBattery[index] {
            minutes += 1
            guard index > 0, series.onBattery[index - 1], let now = series.battery[index], let before = series.battery[index - 1], now <= before else { continue }
            lost += before - now
        }
        // The level moves in whole percents; under 20 minutes the rate would be noise.
        guard minutes >= 20 else { return (nil, minutes) }
        return (Double(lost) / (Double(minutes) / 60), minutes)
    }
}

/// What the numbers are taken from: the last session, however short. While it is shorter than
/// a few minutes, the sessions just before it fill up the rest, so one noisy minute does not
/// decide alone.
struct WatchPicture {
    /// Sessions with the share of each that counts, newest first.
    let parts: [(watch: WatchDigest, share: Double)]
    /// Minutes of WATCH the picture is made of.
    let minutes: Double

    init(_ watches: [WatchDigest], enoughMinutes: Double, withinDays: Double) {
        var parts: [(watch: WatchDigest, share: Double)] = []
        var covered = 0.0
        for watch in watches {
            let length = watch.activeSeconds / 60
            guard length > 0 else { continue }
            if let first = parts.first?.watch {
                guard covered < enoughMinutes, first.date.timeIntervalSince(watch.date) <= withinDays * 86_400 else { break }
                let share = min((enoughMinutes - covered) / length, 1)
                parts.append((watch, share))
                covered += length * share
            } else {
                parts.append((watch, 1))
                covered = length
            }
        }
        self.parts = parts
        minutes = covered
    }

    var watches: [WatchDigest] { parts.map(\.watch) }

    func total(_ value: (WatchDigest) -> Double) -> Double { parts.reduce(0) { $0 + value($1.watch) * $1.share } }
}

public struct HealthInputs: Sendable {
    public var now = Date()
    public var snapshot: SystemSnapshot
    /// Newest first.
    public var scans: [ScanSummary]
    /// Newest first; only sessions worth considering (say, the last 30 days).
    public var watches: [WatchDigest]
    public var launchItems: [LaunchItem]
    public var homePath: String
    /// Apps that bring their own login or background items (inside their bundle).
    public var backgroundApps: [String] = []
    /// Settings checks that came out wrong.
    public var settingsProblems = 0
    /// Whether something still exists on disk; evidence about things that are gone is dropped.
    public var exists: @Sendable (String) -> Bool = { _ in true }
    /// Executables running right now.
    public var running: Set<String> = []

    public init(snapshot: SystemSnapshot, scans: [ScanSummary], watches: [WatchDigest], launchItems: [LaunchItem], homePath: String) {
        self.snapshot = snapshot
        self.scans = scans
        self.watches = watches
        self.launchItems = launchItems
        self.homePath = homePath
    }

    /// Evidence about a file that no longer exists (an app removed since, a launch item
    /// deleted) is history. Names that are not paths cannot be checked and stay.
    func stillThere(_ subject: String) -> Bool { !subject.hasPrefix("/") || exists(subject) }

    func isRunning(_ finding: WatchFinding) -> Bool {
        let path = finding.path ?? finding.subject
        if running.contains(path) { return true }
        return finding.subject.hasSuffix(".app") && running.contains { $0.hasPrefix(finding.subject + "/") }
    }
}

// MARK: - Output

public enum AdviceImpact: Int, Sendable, Comparable, CaseIterable {
    /// Green: worth doing when convenient.
    case low = 0
    /// Yellow: noticeable effect.
    case medium = 1
    /// Red: do this first.
    case high = 2
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum DiskFocus: String, Sendable {
    case safe, apps, duplicates, all
}

public enum AdviceAction: Sendable, Hashable {
    case scanDisk
    /// A scan that leaves nothing out.
    case scanFully
    case watch(minutes: Int)
    case showDisk(DiskFocus)
    case openSettings(label: String, url: String)
    case openApp(label: String, path: String)
    case copy(label: String, command: String)
    case openWatchSession(Int64)
    /// The running session's live view.
    case showLive

    public var label: String {
        switch self {
        case .scanDisk: "SCAN DISK"
        case .scanFully: "FULL SCAN"
        case .watch(let minutes): minutes >= 60 ? "WATCH \(minutes / 60) HOUR" : "WATCH \(minutes) MIN"
        case .showDisk(let focus):
            switch focus {
            case .safe: "SHOW SAFE ITEMS"
            case .apps: "SHOW OLD APPS"
            case .duplicates: "SHOW DUPLICATES"
            case .all: "SHOW DISK RESULTS"
            }
        case .openSettings(let label, _), .openApp(let label, _), .copy(let label, _): label
        case .openWatchSession: "OPEN REPORT"
        case .showLive: "LIVE VIEW"
        }
    }
}

public struct Advice: Sendable, Identifiable, Equatable {
    public var id: String
    public var impact: AdviceImpact
    public var area: HealthArea.Kind
    public var title: String
    public var detail: String
    public var steps: [String]
    public var actions: [AdviceAction]
    /// Where the evidence comes from, e.g. "WATCH, 3 sessions".
    public var basis: String

    public init(
        id: String, impact: AdviceImpact, area: HealthArea.Kind, title: String, detail: String, steps: [String],
        actions: [AdviceAction], basis: String
    ) {
        self.id = id
        self.impact = impact
        self.area = area
        self.title = title
        self.detail = detail
        self.steps = steps
        self.actions = actions
        self.basis = basis
    }
}

public struct HealthArea: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case storage, memory, cpu, battery, background

        public var title: String {
            switch self {
            case .storage: "STORAGE"
            case .memory: "MEMORY"
            case .cpu: "CPU & HEAT"
            case .battery: "BATTERY"
            case .background: "BACKGROUND & SAFETY"
            }
        }

        /// Share of the overall score.
        var weight: Double {
            switch self {
            case .storage: 0.25
            case .memory: 0.25
            case .cpu: 0.2
            case .battery: 0.1
            case .background: 0.2
            }
        }
    }

    public var id: String { kind.rawValue }
    public var kind: Kind
    /// 0…100, nil when there is nothing to judge it by yet.
    public var score: Int?
    /// One line: what the score is based on, or what is missing.
    public var note: String

    public init(kind: Kind, score: Int?, note: String) {
        self.kind = kind
        self.score = score
        self.note = note
    }
}

public struct HealthReport: Sendable, Equatable {
    public enum Confidence: String, Sendable {
        case low = "LOW", medium = "MEDIUM", high = "HIGH"
    }

    /// 0…100 hit points; nil before there is anything to go on.
    public var hp: Int?
    public var confidence: Confidence
    public var areas: [HealthArea]
    /// Most important first.
    public var advice: [Advice]
    /// What the verdict is based on, in a sentence.
    public var basis: String
    /// How fresh the evidence is.
    public var data = DataStatus()
    /// What an earlier session saw and the last one did not. Not part of the score.
    public var earlier: [EarlierItem] = []
    /// The most demanding session of the last week, and how the Mac took it. Not part of the score.
    public var hardest: HardSession?

    public struct DataStatus: Sendable, Equatable {
        public var lastScan: Date?
        public var lastWatch: Date?
        /// Length of the last session in minutes.
        public var lastWatchMinutes = 0
        /// The last session is still running.
        public var watchIsRunning = false
        public var scanIsStale = true
        public var scanWasQuiet = false
        public var watchIsStale = true

        public init(
            lastScan: Date? = nil, lastWatch: Date? = nil, lastWatchMinutes: Int = 0, watchIsRunning: Bool = false,
            scanIsStale: Bool = true, scanWasQuiet: Bool = false, watchIsStale: Bool = true
        ) {
            self.lastScan = lastScan
            self.lastWatch = lastWatch
            self.lastWatchMinutes = lastWatchMinutes
            self.watchIsRunning = watchIsRunning
            self.scanIsStale = scanIsStale
            self.scanWasQuiet = scanWasQuiet
            self.watchIsStale = watchIsStale
        }
    }

    public init(hp: Int?, confidence: Confidence, areas: [HealthArea], advice: [Advice], basis: String) {
        self.hp = hp
        self.confidence = confidence
        self.areas = areas
        self.advice = advice
        self.basis = basis
    }
}

/// A demanding session and how the Mac took it. Using a Mac hard is not a fault, so this does
/// not change the score; it shows that the load was seen and whether there was room to spare.
public struct HardSession: Sendable, Equatable {
    public enum Outcome: String, Sendable { case coped, warm, hot, shortOfMemory }

    public var sessionID: Int64
    public var date: Date
    public var activeSeconds: Double
    public var outcome: Outcome
    /// `Mostly AFKJourney (71% of the energy). CPU 21% on average, 69% at most; …`
    public var load: String
    /// `The Mac coped: it stayed cool and memory was never short.`
    public var verdict: String

    public init(sessionID: Int64, date: Date, activeSeconds: Double, outcome: Outcome, load: String, verdict: String) {
        self.sessionID = sessionID
        self.date = date
        self.activeSeconds = activeSeconds
        self.outcome = outcome
        self.load = load
        self.verdict = verdict
    }
}

/// Something an earlier session saw and the last one did not.
public struct EarlierItem: Sendable, Identifiable, Equatable {
    public var id: String
    /// The advice it would be if it were seen again.
    public var adviceID: String
    public var title: String
    public var seen: Date
    public var sessionID: Int64
    /// Minutes of WATCH since then without it.
    public var cleanMinutes: Int
    public var isSuspicious: Bool

    public init(id: String, adviceID: String, title: String, seen: Date, sessionID: Int64, cleanMinutes: Int, isSuspicious: Bool) {
        self.id = id
        self.adviceID = adviceID
        self.title = title
        self.seen = seen
        self.sessionID = sessionID
        self.cleanMinutes = cleanMinutes
        self.isSuspicious = isSuspicious
    }
}

// MARK: - Catalog

/// Texts of IMPROVE advice. `{name}` placeholders are filled by the engine.
public struct ImproveCatalog: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var id: String
        public var title: String
        public var detail: String
        public var steps: [String]?
    }

    public var version: Int
    public var advice: [Entry]
    /// System Settings deep links by name (`loginItems`, `battery`, …).
    public var settings: [String: String]
    /// Settings worth checking once in a while.
    public var checkup: [CheckupEntry]
    /// What the monster says.
    public var voice: MonsterVoice

    public static func bundled() throws -> ImproveCatalog {
        guard let url = CoreResources.url("improve-rules", "json") else { throw CocoaError(.fileNoSuchFile) }
        return try load(Data(contentsOf: url))
    }

    public static func load(_ data: Data) throws -> ImproveCatalog {
        let catalog = try JSONDecoder().decode(ImproveCatalog.self, from: data)
        var seen = Set<String>()
        for entry in catalog.advice {
            guard seen.insert(entry.id).inserted else { throw RuleCatalog.ValidationError.duplicateID(entry.id) }
            if entry.title.isEmpty || entry.detail.isEmpty {
                throw RuleCatalog.ValidationError.invalid(rule: entry.id, reason: "title and detail are required")
            }
        }
        for id in HealthEngine.adviceIDs where !seen.contains(id) {
            throw RuleCatalog.ValidationError.invalid(rule: id, reason: "missing advice text")
        }
        for entry in catalog.checkup {
            guard seen.insert("checkup." + entry.id).inserted else { throw RuleCatalog.ValidationError.duplicateID(entry.id) }
            if entry.title.isEmpty || entry.why.isEmpty || entry.steps.isEmpty || catalog.settings[entry.settings] == nil
                || !entry.source.url.hasPrefix("https://support.apple.com/") {
                throw RuleCatalog.ValidationError.invalid(rule: entry.id, reason: "needs title, why, steps, a settings link and an Apple source")
            }
        }
        for mood in HealthMood.allCases where catalog.voice.moods[mood.rawValue]?.isEmpty != false {
            throw RuleCatalog.ValidationError.invalid(rule: mood.rawValue, reason: "the monster has nothing to say")
        }
        for name in HealthEngine.settingsNames where catalog.settings[name]?.hasPrefix("x-apple.systempreferences:") != true {
            throw RuleCatalog.ValidationError.invalid(rule: name, reason: "missing System Settings link")
        }
        return catalog
    }

    func entry(_ id: String) -> Entry? { advice.first { $0.id == id } }
}

// MARK: - Engine

/// Turns what bmd knows (the machine now, the last scan, the last WATCH session) into a
/// score per area, one overall HP and a ranked list of advice.
///
/// The page shows the present: a finding counts while the last session saw it, however short
/// that session was. Earlier ones move to `HealthReport.earlier`, out of the score, until
/// enough clean time has passed to forget them.
///
/// Scoring follows the usual health-index design: each area maps measurements to 0–100,
/// areas are combined by weight, and the worst area caps the total so one serious problem
/// cannot hide behind four good areas.
public struct HealthEngine: Sendable {
    public var catalog: ImproveCatalog
    /// Scans older than this no longer count as current.
    public var staleScanDays = 7.0
    public var staleWatchDays = 3.0
    /// WATCH time that makes the activity areas trustworthy.
    public var enoughWatchMinutes = 10.0

    static let adviceIDs = [
        "scan.none", "scan.stale", "scan.quiet", "watch.none", "watch.stale", "watch.more",
        "disk.low", "disk.safe", "disk.leftovers", "disk.unused", "disk.duplicates", "disk.spotlight",
        "memory.pressure", "memory.browser", "memory.leak", "system.uptime",
        "cpu.background", "cpu.system", "cpu.webpages", "cpu.thermal", "cpu.respawn", "cpu.rosetta",
        "battery.health", "battery.drain", "energy.helpers",
        "security.suspicious", "background.orphaned", "background.many", "background.new",
    ]
    static let settingsNames = ["loginItems", "battery", "spotlight", "storage"]
    static let suspiciousKinds: Set<WatchFinding.Kind> = [
        .unverified, .unverifiedHeavy, .unusualLocation, .hiddenProgram, .appleLookalike, .scriptLaunchItem, .scriptEngine,
        .unknownLaunchItem, .vendorLookalike,
    ]
    static let activityMonitor = "/System/Applications/Utilities/Activity Monitor.app"

    public init(catalog: ImproveCatalog) {
        self.catalog = catalog
    }

    public func evaluate(_ inputs: HealthInputs) -> HealthReport {
        var advice: [Advice] = []
        let snapshot = inputs.snapshot, now = inputs.now
        let watches = inputs.watches.sorted { $0.date > $1.date }
        let lastScan = inputs.scans.first
        let scanAge = lastScan.map { now.timeIntervalSince($0.date) / 86_400 }
        let watchAge = watches.first.map { now.timeIntervalSince($0.date) / 86_400 }
        let picture = WatchPicture(watches, enoughMinutes: enoughWatchMinutes, withinDays: staleWatchDays)
        let totalMinutes = max(picture.total { Double($0.minutes) }, .leastNonzeroMagnitude)

        // A few minutes of WATCH can catch a passing spike; until there is enough, activity
        // advice is never "do first" (something suspicious still is) and activity scores are
        // pulled towards a neutral value in proportion to how little was seen.
        let evidence = min(picture.minutes / enoughWatchMinutes, 1)
        let activityIDs: Set<String> = ["memory.pressure", "memory.browser", "memory.leak", "cpu.background", "cpu.thermal", "cpu.respawn",
                                        "cpu.rosetta", "cpu.system", "cpu.webpages", "battery.drain", "energy.helpers"]
        func shrink(_ score: Double) -> Double { 80 + (score - 80) * max(evidence, 0.2) }

        func add(
            _ id: String, _ impact: AdviceImpact, _ area: HealthArea.Kind, _ values: [String: String] = [:],
            actions: [AdviceAction] = [], steps extra: [String] = [], basis: String
        ) {
            guard let entry = catalog.entry(id) else { return }
            let impact = activityIDs.contains(id) && evidence < 1 ? min(impact, .medium) : impact
            func fill(_ text: String) -> String {
                values.reduce(text) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
            }
            advice.append(Advice(
                id: id, impact: impact, area: area, title: fill(entry.title), detail: fill(entry.detail),
                steps: (entry.steps ?? []).map(fill) + extra, actions: actions, basis: basis))
        }
        func settings(_ name: String, _ label: String) -> AdviceAction {
            .openSettings(label: label, url: catalog.settings[name] ?? "x-apple.systempreferences:")
        }
        let watchBasis = Self.basis(picture)
        let scanBasis = lastScan.map { "\($0.quiet == true ? "quiet " : "")DISK scan of \(Self.day($0.date))" } ?? "DISK"
        let liveBasis = "This Mac right now"
        /// Names of the subjects of a kind of finding that still hold, and where they were seen.
        func open(_ kind: WatchFinding.Kind, titles: Bool = false) -> (names: [String], basis: String)? {
            Self.openSubjects(watches.first, kind: kind, titles: titles, inputs: inputs)
        }

        // Data to go on.
        if lastScan == nil {
            add("scan.none", .medium, .storage, actions: [.scanDisk], basis: "No DISK scan yet")
        } else if let scanAge, scanAge > staleScanDays {
            add("scan.stale", .low, .storage, ["days": "\(Int(scanAge))"], actions: [.scanDisk], basis: scanBasis)
        } else if lastScan?.quiet == true {
            add("scan.quiet", .low, .storage, actions: [.scanFully], basis: scanBasis)
        }
        if watches.isEmpty {
            add("watch.none", .medium, .cpu, actions: [.watch(minutes: 10), .watch(minutes: 60)], basis: "No WATCH session yet")
        } else if let watchAge, watchAge > staleWatchDays {
            add("watch.stale", .low, .cpu, ["days": "\(Int(watchAge))"], actions: [.watch(minutes: 10), .watch(minutes: 60)], basis: watchBasis)
        } else if evidence < 1 {
            let minutes = max(Int(picture.minutes), 1)
            add("watch.more", .low, .cpu, ["minutes": "\(minutes) minute\(minutes == 1 ? "" : "s")"], actions: [.watch(minutes: 10), .watch(minutes: 60)], basis: watchBasis)
        }

        // Storage.
        let freeText = Self.bytes(snapshot.volumeFree), percentText = "\(Int((snapshot.freeShare * 100).rounded()))%"
        if snapshot.volumeTotal > 0 {
            let critical = snapshot.freeShare < 0.10 || snapshot.volumeFree < 15_000_000_000
            let tight = snapshot.freeShare < 0.20 || snapshot.volumeFree < 30_000_000_000
            if critical || tight {
                add("disk.low", critical ? .high : .medium, .storage, ["free": freeText, "percent": percentText],
                    actions: [lastScan == nil ? .scanDisk : .showDisk(.safe), settings("storage", "OPEN STORAGE"),
                              .copy(label: "COPY SNAPSHOT CHECK", command: "tmutil listlocalsnapshots /")],
                    basis: liveBasis)
            }
        }
        if let lastScan {
            if lastScan.safeBytes >= 1_000_000_000 {
                add("disk.safe", lastScan.safeBytes >= 10_000_000_000 ? .medium : .low, .storage,
                    ["size": Self.bytes(lastScan.safeBytes)], actions: [.showDisk(.safe)], basis: scanBasis)
            }
            if lastScan.leftoverApps > 0, lastScan.leftoverBytes >= 50_000_000 || lastScan.leftoverApps >= 3 {
                add("disk.leftovers", lastScan.leftoverBytes >= 1_000_000_000 ? .medium : .low, .storage,
                    ["count": "\(lastScan.leftoverApps) removed app\(lastScan.leftoverApps == 1 ? "" : "s")", "size": Self.bytes(lastScan.leftoverBytes)],
                    actions: [.showDisk(.apps)], basis: scanBasis)
            }
            if !lastScan.unusedApps.isEmpty {
                add("disk.unused", .low, .storage,
                    ["count": "\(lastScan.unusedApps.count) app\(lastScan.unusedApps.count == 1 ? " has" : "s have")", "apps": Self.list(lastScan.unusedApps)],
                    actions: [.showDisk(.apps)], basis: scanBasis)
            }
            if lastScan.duplicateBytes >= 500_000_000 {
                add("disk.duplicates", lastScan.duplicateBytes >= 5_000_000_000 ? .medium : .low, .storage,
                    ["size": Self.bytes(lastScan.duplicateBytes)], actions: [.showDisk(.duplicates)], basis: scanBasis)
            }
            if lastScan.projectFolders >= 3 {
                add("disk.spotlight", .low, .cpu, ["count": "\(lastScan.projectFolders)"],
                    actions: [settings("spotlight", "OPEN SPOTLIGHT")], basis: scanBasis)
            }
        }

        // Memory.
        let pressureShare = picture.total { Double($0.pressureWarningMinutes) } / totalMinutes
        let criticalShare = picture.total { Double($0.pressureCriticalMinutes) } / totalMinutes
        // Swap by itself is normal; more of it than half the memory means the Mac is overcommitted.
        let swapped = snapshot.memoryTotal > 0 && snapshot.swapUsed > snapshot.memoryTotal / 2
        if pressureShare >= 0.05 || criticalShare >= 0.02 {
            // The kernel's warning level means free memory ran low and macOS compresses: common on a busy Mac,
            // and it lingers until well above the threshold, so on its own it is no proof of a slow Mac.
            // Critical is what hurts; so does warning most of the time with a lot of swap.
            let impact: AdviceImpact = criticalShare >= 0.05 || (pressureShare >= 0.5 && swapped) ? .high
                : pressureShare >= 0.25 || criticalShare > 0 ? .medium : .low
            let hogs = Self.averages(picture, of: \.memoryHogs, inputs: inputs) { $0.pressureWarningMinutes > 0 }
                .sorted { $0.memory > $1.memory }.prefix(3)
            var extra: [String] = []
            if impact == .high, snapshot.memoryTotal <= 8 << 30 {
                extra.append("If this happens during your normal work, \(Self.bytes(Int64(snapshot.memoryTotal))) of memory is not enough for it; keep fewer heavy apps open at once.")
            }
            add("memory.pressure", impact, .memory,
                ["percent": "\(max(Int((pressureShare * 100).rounded()), 1))%", "top": Self.list(hogs.map { "\($0.name) (\(Self.bytes(Int64($0.memory))))" })],
                actions: [.openApp(label: "OPEN ACTIVITY MONITOR", path: Self.activityMonitor)], steps: extra,
                basis: watchBasis)
        }
        let browsers = Self.averages(picture, of: \.memoryHogs, inputs: inputs).filter { Self.browserTip(for: $0.path) != nil }
        if let browser = browsers.max(by: { $0.memory < $1.memory }), browser.memory >= 2 << 30 {
            add("memory.browser", browser.memory >= 4 << 30 ? .medium : .low, .memory,
                ["browser": browser.name, "size": Self.bytes(Int64(browser.memory)), "tip": Self.browserTip(for: browser.path) ?? ""],
                basis: watchBasis)
        }
        let leaks = open(.memoryGrowth)
        if let leaks { add("memory.leak", .medium, .memory, ["apps": Self.list(leaks.names)], basis: leaks.basis) }
        let uptimeDays = snapshot.uptime / 86_400
        if uptimeDays >= 14 {
            add("system.uptime", uptimeDays >= 30 || snapshot.swapUsed > snapshot.memoryTotal ? .medium : .low, .memory,
                ["days": "\(Int(uptimeDays))", "swap": Self.bytes(Int64(snapshot.swapUsed))], basis: liveBasis)
        }

        // CPU and heat.
        let background = Self.backgroundAverages(picture).filter { inputs.stillThere($0.path) }
        if let heaviest = background.first, heaviest.cpu >= 2 {
            let worst = background.map(\.cpu).max() ?? 0
            add("cpu.background", worst >= 10 ? .high : worst >= 3 ? .medium : .low, .cpu,
                ["apps": Self.list(background.prefix(4).map { "\($0.name) (\(Format.percent($0.cpu)))" })],
                actions: [settings("loginItems", "OPEN LOGIN ITEMS"), .openApp(label: "OPEN ACTIVITY MONITOR", path: Self.activityMonitor)],
                basis: watchBasis)
        }
        let thermalShare = picture.total { Double($0.thermalMinutes) } / totalMinutes
        if let hot = picture.watches.first(where: { $0.thermalMinutes > 0 }) {
            let minutes = picture.watches.reduce(0) { $0 + $1.thermalMinutes }
            add("cpu.thermal", thermalShare >= 0.1 ? .high : .medium, .cpu, ["minutes": "\(minutes) minute\(minutes == 1 ? "" : "s")"],
                actions: [.openWatchSession(hot.sessionID), .openApp(label: "OPEN ACTIVITY MONITOR", path: Self.activityMonitor)],
                basis: "Last on \(Self.day(hot.date))")
        }
        // Parts of macOS hard at work: nothing to remove, but the reason for a busy, warm Mac.
        if let last = watches.first, let busiest = last.systemBusy.max(by: { $0.cpu < $1.cpu }) {
            let others = last.systemBusy.filter { $0.name != busiest.name }.map(\.name)
            add(busiest.name == ProgramNames.webPages ? "cpu.webpages" : "cpu.system", busiest.cpu >= 100 ? .medium : .low, .cpu,
                ["name": busiest.name, "cores": Format.cores(busiest.cpu)],
                actions: [.openApp(label: "OPEN ACTIVITY MONITOR", path: Self.activityMonitor), .openWatchSession(last.sessionID)],
                steps: [busiest.why] + (others.isEmpty ? [] : ["Also busy: \(Self.list(others))."]),
                basis: "WATCH session of \(Self.stamp(last.date))")
        }
        let respawning = open(.respawnLoop, titles: true)
        if let respawning { add("cpu.respawn", .medium, .cpu, ["apps": Self.list(respawning.names)], basis: respawning.basis) }
        if let rosetta = open(.rosetta, titles: true) {
            add("cpu.rosetta", .low, .cpu, ["apps": Self.list(rosetta.names)], basis: rosetta.basis)
        }

        // Battery.
        // The last session with enough time on battery to measure, if that was lately.
        let drained = watches.first { $0.batteryDropPerHour != nil && now.timeIntervalSince($0.date) <= 7 * 86_400 }
        let drain = drained?.batteryDropPerHour
        if snapshot.hasBattery {
            let condition = snapshot.batteryCondition ?? "Good"
            let fine = ["good", "normal"].contains(condition.lowercased())
            if let health = snapshot.batteryHealth, health < 0.8 || !fine {
                add("battery.health", condition.lowercased().contains("check") || condition == "Poor" || health < 0.7 ? .high : .medium,
                    .battery, ["health": "\(Int((health * 100).rounded()))%", "cycles": snapshot.batteryCycles.map(String.init) ?? "?",
                               "condition": condition],
                    actions: [settings("battery", "OPEN BATTERY")], basis: liveBasis)
            }
            if let drained, let drain, drain >= 12 {
                add("battery.drain", drain >= 25 ? .high : .medium, .battery,
                    ["rate": "\(Int(drain.rounded()))%", "hours": "\(max(Int((100 / drain).rounded()), 1))"],
                    actions: [settings("battery", "OPEN BATTERY")],
                    basis: "\(Format.duration(Double(drained.batteryMinutes) * 60)) on battery in the WATCH session of \(Self.stamp(drained.date))")
            }
        }
        if let helpers = open(.knownHelper, titles: true) {
            add("energy.helpers", .low, .battery, ["apps": Self.list(helpers.names)],
                actions: [settings("loginItems", "OPEN LOGIN ITEMS")], basis: helpers.basis)
        }

        // Background items and safety.
        let suspects = Self.openSuspects(watches, inputs: inputs)
        if let newest = suspects.first {
            add("security.suspicious", .high, .background,
                ["count": "\(suspects.count)", "items": Self.list(suspects.map(\.finding.title), limit: 2)],
                actions: [.openWatchSession(newest.session.sessionID)],
                basis: "WATCH session of \(Self.stamp(newest.session.date))" + (newest.session.sessionID == watches.first?.sessionID ? "" : "; it is running right now"))
        }
        let thirdParty = inputs.launchItems.filter { !$0.plistPath.hasPrefix("/System/") }
        let orphaned = thirdParty.filter { !$0.programExists && $0.program != nil }
        if !orphaned.isEmpty {
            var actions: [AdviceAction] = [.showDisk(.apps)]
            if let first = orphaned.first { actions.append(.copy(label: "COPY INSPECT COMMAND", command: "plutil -p \(ReportBuilder.quoted(first.plistPath))")) }
            add("background.orphaned", .medium, .background,
                ["count": "\(orphaned.count) broken background item\(orphaned.count == 1 ? "" : "s")", "items": Self.list(orphaned.map(\.label))],
                actions: actions, basis: liveBasis)
        }
        let backgroundCount = thirdParty.count + inputs.backgroundApps.count
        if backgroundCount >= 8 {
            add("background.many", .low, .background, ["count": "\(backgroundCount)"],
                actions: [settings("loginItems", "OPEN LOGIN ITEMS")], basis: liveBasis)
        }
        let recent = thirdParty.filter { item in item.modified.map { now.timeIntervalSince($0) < 14 * 86_400 } ?? false }
        if !recent.isEmpty {
            add("background.new", .low, .background, ["items": Self.list(recent.map(\.label))],
                actions: [settings("loginItems", "OPEN LOGIN ITEMS")], basis: liveBasis)
        }

        let earlier = Self.earlier(watches, open: Set(suspects.map(\.finding.subject)), inputs: inputs)

        advice.sort { ($0.impact, Self.order($0.id)) > ($1.impact, Self.order($1.id)) }

        // Scores.
        var areas: [HealthArea] = []
        // Storage: free space mostly, with a little for clutter bmd can clear.
        if snapshot.volumeTotal > 0 {
            var score = Self.piecewise(snapshot.freeShare, [(0, 0), (0.05, 25), (0.10, 55), (0.15, 80), (0.25, 100)])
            if let lastScan, (scanAge ?? 99) <= 30 {
                score -= min(Double(lastScan.safeBytes) / Double(snapshot.volumeTotal) * 100, 15)
            }
            areas.append(HealthArea(kind: .storage, score: Self.clamp(score), note: "\(freeText) free (\(percentText))"))
        }
        // Memory: time spent under pressure while watched; without WATCH, only the pressure right now.
        if !watches.isEmpty {
            let seconds = max(picture.total(\.activeSeconds), 1)
            let used = picture.total { $0.averageMemory * $0.activeSeconds } / seconds
            let usedPeak = picture.watches.map(\.peakMemory).max() ?? 0
            // Warning alone costs at most 40 points; critical minutes are what take the score down.
            let score = shrink(100 - 40 * (pressureShare - criticalShare) - 300 * criticalShare - (leaks == nil ? 0 : 10)
                               - (swapped ? 10 : 0) - (used >= 0.9 ? 10 : 0))
            let percent = { (share: Double) in "\(max(Int((share * 100).rounded()), 1))%" }
            let pressureText = criticalShare > 0 ? "Critically short \(percent(criticalShare)) of the time lately"
                : "Low on free memory \(percent(pressureShare)) of the time lately\(usedPeak > 0 ? ", \(Format.percent(used * 100)) used" : "")"
            let usedText = usedPeak > 0 ? ", \(Format.percent(used * 100)) used (\(Format.percent(usedPeak * 100)) at most)" : ""
            areas.append(HealthArea(kind: .memory, score: Self.clamp(score),
                                    note: pressureShare == 0 ? "Never short\(usedText)" : pressureText))
        } else {
            let score: Double = snapshot.memoryPressure >= 4 ? 30 : snapshot.memoryPressure >= 2 ? 65 : 90
            areas.append(HealthArea(kind: .memory, score: Self.clamp(score), note: "Right now only; run WATCH for a real picture"))
        }
        if !watches.isEmpty {
            let load = background.reduce(0) { $0 + $1.cpu }
            let saturatedShare = picture.total { Double($0.saturatedMinutes) } / totalMinutes
            let warmShare = picture.total { Double($0.warmMinutes) } / totalMinutes
            let score = shrink(100 - 2 * load - 300 * thermalShare - 60 * saturatedShare - 15 * warmShare
                               - 10 * Double(respawning?.names.count ?? 0))
            let seconds = max(picture.total(\.activeSeconds), 1)
            let busy = picture.total { $0.averageCPU * $0.activeSeconds } / seconds
            let busyPeak = picture.watches.map(\.peakCPU).max() ?? 0
            let busyText = busyPeak > 0 ? "\(Format.percent(busy * 100)) busy (\(Format.percent(busyPeak * 100)) at most), " : ""
            let heat = thermalShare > 0 ? "got hot" : warmShare > 0 ? "warm at times" : "cool"
            areas.append(HealthArea(kind: .cpu, score: Self.clamp(score),
                                    note: busyText + (load >= 1 ? "\(Format.cores(load)) in background" : heat)))
        } else {
            areas.append(HealthArea(kind: .cpu, score: nil, note: "Needs a WATCH session"))
        }
        if snapshot.hasBattery {
            var score = snapshot.batteryHealth.map { Self.piecewise($0, [(0.5, 10), (0.7, 45), (0.8, 75), (0.9, 100)]) } ?? 90
            if let drain { score -= max(0, drain - 10) * 1.5 }
            let health = snapshot.batteryHealth.map { "\(Int(($0 * 100).rounded()))% of new capacity" } ?? "Capacity unknown"
            areas.append(HealthArea(kind: .battery, score: Self.clamp(score),
                                    note: health + (snapshot.batteryCycles.map { ", \($0) cycles" } ?? "")
                                        + (drain.map { $0 >= 1 ? ", \(Int($0.rounded()))% an hour" : "" } ?? "")))
        }
        let suspicious = !suspects.isEmpty
        let flagged = earlier.first(where: \.isSuspicious)
        let backgroundScore = 100 - 8 * Double(orphaned.count) - 2 * Double(max(backgroundCount - 6, 0))
            - 5 * Double(inputs.settingsProblems) - (suspicious ? 60 : 0)
        areas.append(HealthArea(
            kind: .background, score: Self.clamp(backgroundScore),
            note: suspicious ? "Something suspicious ran"
                : flagged != nil ? "Flagged on \(Self.day(flagged!.seen)), not seen since"
                : "\(thirdParty.count) launch item\(thirdParty.count == 1 ? "" : "s"), \(inputs.backgroundApps.count) app\(inputs.backgroundApps.count == 1 ? "" : "s") with background helpers"))

        let scored = areas.compactMap { area in area.score.map { (area.kind.weight, Double($0)) } }
        var hp: Int?
        if !scored.isEmpty {
            let weight = scored.reduce(0) { $0 + $1.0 }
            var total = scored.reduce(0) { $0 + $1.0 * $1.1 } / weight
            // The worst area caps the total; something suspicious caps it hard.
            total = min(total, (scored.map(\.1).min() ?? 100) + 35)
            if suspicious { total = min(total, 50) }
            hp = Self.clamp(total)
        }

        let freshScan = (scanAge ?? .infinity) <= 14
        let freshWatch = (watchAge ?? .infinity) <= staleWatchDays
        let confidence: HealthReport.Confidence = freshScan && lastScan?.quiet != true && freshWatch && evidence >= 1 ? .high
            : freshScan || (freshWatch && evidence >= 1) ? .medium : .low
        var report = HealthReport(
            hp: hp, confidence: confidence, areas: areas, advice: advice,
            basis: "Based on the Mac right now, " + (lastScan.map { "the \($0.quiet == true ? "quiet " : "")DISK scan of \(Self.stamp($0.date))" } ?? "no DISK scan yet")
                + " and " + (watches.isEmpty ? "no WATCH session yet" : watchBasis) + ".")
        report.data = HealthReport.DataStatus(
            lastScan: lastScan?.date, lastWatch: watches.first?.date,
            lastWatchMinutes: watches.first.map { max(Int(($0.activeSeconds / 60).rounded()), 1) } ?? 0,
            watchIsRunning: watches.first?.isRunning == true,
            scanIsStale: (scanAge ?? .infinity) > staleScanDays, scanWasQuiet: lastScan?.quiet == true, watchIsStale: !freshWatch)
        report.earlier = earlier
        report.hardest = Self.hardest(watches, now: now)
        return report
    }

    /// "the last WATCH session (24 Nov 2026 at 22:01, 3 min), filled up to 10 min from the one before".
    static func basis(_ picture: WatchPicture) -> String {
        guard let last = picture.watches.first else { return "WATCH" }
        var text = "the last WATCH session (\(stamp(last.date)), \(Format.duration(last.activeSeconds)))"
        let more = picture.parts.count - 1
        if more > 0 { text += ", filled up to \(Format.duration(picture.minutes * 60)) from the \(more == 1 ? "one" : "\(more)") before" }
        return text
    }

    /// The most demanding session of the last week, if there was one worth the name.
    static func hardest(_ watches: [WatchDigest], now: Date) -> HardSession? {
        func share(_ count: Int, _ watch: WatchDigest) -> Double { Double(count) / Double(max(watch.minutes, 1)) }
        func strain(_ watch: WatchDigest) -> Double {
            max(watch.averageCPU, watch.averageGPU ?? 0) + 2 * share(watch.thermalMinutes, watch) + 2 * share(watch.pressureWarningMinutes, watch)
                + 0.2 * share(watch.warmMinutes, watch)
        }
        // A running session is not over yet: its verdict and its report would come too early.
        let recent = watches.filter { !$0.isRunning && now.timeIntervalSince($0.date) <= 7 * 86_400 && $0.activeSeconds >= 180 }
        guard let watch = recent.max(by: { strain($0) < strain($1) }),
              watch.averageCPU >= 0.15 || (watch.averageGPU ?? 0) >= 0.3 || watch.thermalMinutes > 0 || watch.pressureWarningMinutes > 0
        else { return nil }

        var parts = ["CPU \(Format.percent(watch.averageCPU * 100)) on average, \(Format.percent(watch.peakCPU * 100)) at most"]
        if let gpu = watch.averageGPU, let peak = watch.peakGPU { parts.append("GPU \(Format.percent(gpu * 100)), \(Format.percent(peak * 100)) at most") }
        parts.append("memory \(Format.percent(watch.averageMemory * 100)), \(Format.percent(watch.peakMemory * 100)) at most")
        if let drop = watch.batteryDropPerHour, drop >= 1 { parts.append("battery \(Int(drop.rounded()))% an hour") }
        let who = watch.topApp.map { "\(watch.topAppShare >= 0.4 ? "Mostly" : "Busiest:") \($0) (\(Format.percent(watch.topAppShare * 100)) of the energy). " } ?? ""
        func minutes(_ count: Int) -> String { "\(count) minute\(count == 1 ? "" : "s")" }

        let outcome: HardSession.Outcome, verdict: String
        if watch.thermalMinutes > 0 {
            outcome = .hot
            verdict = "The Mac got hot and slowed itself down for \(minutes(watch.thermalMinutes))."
        } else if watch.pressureWarningMinutes > 0 {
            outcome = .shortOfMemory
            verdict = watch.pressureCriticalMinutes > 0
                ? "Memory was critically short for \(minutes(watch.pressureCriticalMinutes)), low for \(minutes(watch.pressureWarningMinutes)) in all."
                : "Free memory ran low for \(minutes(watch.pressureWarningMinutes)); macOS compressed to make room."
        } else if watch.warmMinutes > 0 {
            outcome = .warm
            verdict = "The Mac coped: warm for \(minutes(watch.warmMinutes)), never hot enough to slow down."
        } else {
            outcome = .coped
            verdict = "The Mac coped: it stayed cool and memory was never short."
        }
        return HardSession(
            sessionID: watch.sessionID, date: watch.date, activeSeconds: watch.activeSeconds, outcome: outcome,
            load: who + parts.joined(separator: "; ") + ".", verdict: verdict)
    }

    // MARK: - What still holds

    /// WATCH minutes since `session`.
    static func cleanMinutes(since session: WatchDigest, in watches: [WatchDigest]) -> Double {
        watches.filter { $0.date > session.date }.reduce(0) { $0 + $1.activeSeconds } / 60
    }

    /// Subjects of a kind of finding in the last session that still exist.
    static func openSubjects(
        _ last: WatchDigest?, kind: WatchFinding.Kind, titles: Bool, inputs: HealthInputs
    ) -> (names: [String], basis: String)? {
        guard let last else { return nil }
        let open = last.findings.filter { $0.kind == kind && inputs.stillThere($0.path ?? $0.subject) }
        guard !open.isEmpty else { return nil }
        let names = open.map { finding in
            titles ? subjectName(finding) : ((finding.subject as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return (names, "WATCH session of \(stamp(last.date))")
    }

    static func isSuspicious(_ finding: WatchFinding) -> Bool {
        suspiciousKinds.contains(finding.kind) && finding.severity == .attention
    }

    /// Suspicious things the last session saw, and earlier ones that are running right now.
    static func openSuspects(_ watches: [WatchDigest], inputs: HealthInputs) -> [(finding: WatchFinding, session: WatchDigest)] {
        var seen = Set<String>()
        var result: [(finding: WatchFinding, session: WatchDigest)] = []
        for (index, watch) in watches.enumerated() {
            for finding in watch.findings where isSuspicious(finding) && seen.insert(finding.subject).inserted {
                guard inputs.stillThere(finding.path ?? finding.subject), index == 0 || inputs.isRunning(finding) else { continue }
                result.append((finding, watch))
            }
        }
        return result
    }

    /// Findings behind advice, and the clean WATCH minutes after which an earlier one is forgotten.
    private static let remembered: [WatchFinding.Kind: (advice: String, minutes: Double)] = [
        .memoryGrowth: ("memory.leak", 60), .respawnLoop: ("cpu.respawn", 30), .rosetta: ("cpu.rosetta", 30), .knownHelper: ("energy.helpers", 30),
    ]

    /// What earlier sessions saw and the last one did not. A short clean session is no proof,
    /// so these stay listed (not scored) until there has been enough clean time, a week has
    /// passed, or the thing is gone.
    static func earlier(_ watches: [WatchDigest], open: Set<String>, inputs: HealthInputs) -> [EarlierItem] {
        guard let last = watches.first else { return [] }
        func key(_ finding: WatchFinding) -> String { isSuspicious(finding) ? "suspicious " + finding.subject : "\(finding.kind.rawValue) \(finding.subject)" }
        var seen = Set(last.findings.map(key))
        var result: [EarlierItem] = []
        for watch in watches.dropFirst() where inputs.now.timeIntervalSince(watch.date) <= 7 * 86_400 {
            let clean = cleanMinutes(since: watch, in: watches)
            for finding in watch.findings {
                let suspicious = isSuspicious(finding)
                // Quiet by nature, so it takes longer to let a suspicious one go.
                guard let rule = suspicious ? ("security.suspicious", 180) : remembered[finding.kind],
                      seen.insert(key(finding)).inserted, clean < rule.1, !(suspicious && open.contains(finding.subject)),
                      inputs.stillThere(finding.path ?? finding.subject) else { continue }
                result.append(EarlierItem(
                    id: key(finding), adviceID: rule.0, title: finding.title, seen: watch.date, sessionID: watch.sessionID,
                    cleanMinutes: max(Int(clean.rounded()), 1), isSuspicious: suspicious))
            }
        }
        return result.sorted { ($0.isSuspicious ? 1 : 0, $0.seen) > ($1.isSuspicious ? 1 : 0, $1.seen) }
    }

    // MARK: - Helpers

    static func piecewise(_ x: Double, _ points: [(Double, Double)]) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for (a, b) in zip(points, points.dropFirst()) where x <= b.0 {
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0)
        }
        return last.1
    }

    static func clamp(_ value: Double) -> Int { Int(min(max(value, 0), 100).rounded()) }

    static func bytes(_ value: Int64) -> String { Format.bytes(UInt64(max(value, 0))) }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_GB")))
    }

    /// `24 Nov 2026 at 22:01`.
    static func stamp(_ date: Date) -> String {
        day(date) + " at " + date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "en_GB")))
    }

    /// `A, B and 3 more`.
    static func list(_ items: [String], limit: Int = 3) -> String {
        let unique = items.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard unique.count > 1 else { return unique.first ?? "" }
        if unique.count <= limit { return unique.dropLast().joined(separator: ", ") + " and " + (unique.last ?? "") }
        return unique.prefix(limit).joined(separator: ", ") + " and \(unique.count - limit) more"
    }

    /// Apps' average loads over the parts of the picture they appear in.
    static func averages(
        _ picture: WatchPicture, of list: KeyPath<WatchDigest, [WatchDigest.AppLoad]>, inputs: HealthInputs,
        where include: (WatchDigest) -> Bool = { _ in true }
    ) -> [WatchDigest.AppLoad] {
        var sums: [String: (load: WatchDigest.AppLoad, cpu: Double, memory: Double, weight: Double)] = [:]
        for (watch, share) in picture.parts where include(watch) {
            let weight = watch.activeSeconds * share
            for app in watch[keyPath: list] where inputs.stillThere(app.path) {
                var entry = sums[app.path] ?? (app, 0, 0, 0)
                entry.cpu += app.cpu * weight
                entry.memory += Double(app.memory) * weight
                entry.weight += weight
                sums[app.path] = entry
            }
        }
        return sums.values.filter { $0.weight > 0 }.map { entry in
            WatchDigest.AppLoad(
                name: entry.load.name, path: entry.load.path, cpu: entry.cpu / entry.weight, memory: UInt64(entry.memory / entry.weight))
        }
    }

    /// Each app's background CPU averaged over the whole picture (a burst in one part counts
    /// for what it was), heaviest first, ignoring averages under 1%.
    static func backgroundAverages(_ picture: WatchPicture) -> [WatchDigest.AppLoad] {
        let total = picture.total(\.activeSeconds)
        guard total > 0 else { return [] }
        var sums: [String: (load: WatchDigest.AppLoad, cpuSeconds: Double)] = [:]
        for (watch, share) in picture.parts {
            for app in watch.background {
                var entry = sums[app.path] ?? (app, 0)
                entry.cpuSeconds += app.cpu * watch.activeSeconds * share
                sums[app.path] = entry
            }
        }
        return sums.values.map { entry in
            var load = entry.load
            load.cpu = entry.cpuSeconds / total
            return load
        }
        .filter { $0.cpu >= 1 }
        .sorted { $0.cpu > $1.cpu }
    }

    private static func subjectName(_ finding: WatchFinding) -> String {
        if finding.kind == .knownHelper { return finding.title }
        let last = (finding.subject as NSString).lastPathComponent
        return (last as NSString).deletingPathExtension.isEmpty ? finding.title : (last as NSString).deletingPathExtension
    }

    static func browserTip(for path: String) -> String? {
        if path == ProgramNames.webPagesID {
            return "Close tabs you are not using; Activity Monitor lists Safari's tabs by site, so you can see which pages are heavy."
        }
        if ["Google Chrome", "Microsoft Edge", "Brave Browser", "Chromium", "Vivaldi", "Opera"].contains(where: path.contains) {
            return "Turn on Memory Saver (Settings > Performance) so tabs you are not looking at give their memory back, and check Window > Task Manager for heavy tabs and extensions."
        }
        if path.contains("Arc.app") { return "Arc can archive tabs you have not used for a while (Settings > General); fewer open tabs means less memory." }
        if path.contains("Firefox") { return "Open about:processes to see which tabs and extensions use the most memory, and close or remove them." }
        if path.contains("Safari") { return "Close tabs you are not using; Activity Monitor lists Safari's tabs by site, so you can see which pages are heavy." }
        return nil
    }

    /// Stable order among advice of the same impact: catalog order.
    private static func order(_ id: String) -> Int { adviceIDs.count - (adviceIDs.firstIndex(of: id) ?? adviceIDs.count) }
}

// MARK: - Gathering

public enum HealthData {
    /// Digests of the WATCH sessions of the last `days` days, newest first: the finished ones,
    /// and the running one as soon as it has a minute to show.
    public static func digests(
        store: WatchStore, homePath: String, ownExecutable: String?, days: Double = 30, limit: Int = 24, now: Date = Date(),
        known: [Int64: WatchDigest] = [:], running: Int64? = nil
    ) -> [WatchDigest] {
        guard let catalog = try? WatchCatalog.bundled() else { return [] }
        let sessions = ((try? store.sessions()) ?? [])
            .filter { ($0.endedAt != nil || $0.id == running) && now.timeIntervalSince($0.startedAt) <= days * 86_400 && $0.activeSeconds >= 60 }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(limit)
        var builder = ReportBuilder(catalog: catalog, homePath: homePath, ownExecutablePath: ownExecutable)
        builder.launchItems = LaunchItems.scan(homePath: homePath)
        builder.signing = { LiveSignatureProbe().status(ofExecutableAt: $0) }
        builder.fileCreated = SystemInfo.creationDate(of:)
        return sessions.compactMap { record in
            // Finished sessions do not change.
            if record.endedAt != nil, let digest = known[record.id], !digest.isRunning { return digest }
            guard let data = try? store.load(session: record.id), !data.systemMinutes.isEmpty else { return nil }
            return WatchDigest(report: builder.build(data), backgroundCPU: catalog.thresholds.backgroundCPUPercent)
        }
    }
}
