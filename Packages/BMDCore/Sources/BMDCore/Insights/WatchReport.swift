import Foundation

public struct ExecutableUsage: Sendable, Identifiable, Equatable {
    public var id: String { info.key }
    public var info: ExecutableInfo
    public var cpuSeconds: Double = 0
    public var averageMemory: UInt64 = 0
    public var peakMemory: UInt64 = 0
    public var launches = 0
    public var processesMax = 0
}

/// Resource use of one app (its main process and all helpers) over a session.
public struct AppUsage: Sendable, Identifiable, Equatable {
    /// App bundle path, or the executable's key for things that are not apps.
    public var id: String
    public var name: String
    public var isApp: Bool
    public var signing: SigningStatus
    public var isTranslated = false
    public var hasMetrics = false
    public var cpuSeconds: Double = 0
    /// Percent of one core, averaged over the session; can exceed 100 on several cores.
    public var averageCPU: Double = 0
    /// Highest one-minute average, percent of one core.
    public var peakCPU: Double = 0
    public var averageMemory: UInt64 = 0
    public var peakMemory: UInt64 = 0
    public var launches = 0
    public var launchdLaunches = 0
    public var processesMax = 0
    /// Share of the session during which this app was in front, 0...1.
    public var frontShare: Double = 0
    /// Percent of one core, averaged over the minutes it ran without being in front.
    public var backgroundCPU: Double = 0
    /// Minutes it ran without being in front.
    public var backgroundMinutes = 0
    public var contextSwitchesPerSecond: Double = 0
    /// bmd's own estimate from CPU time and context switches; share of the total, 0...1.
    public var energyShare: Double = 0
    public var executables: [ExecutableUsage] = []
    /// Plain-language notes for the report: who makes it, how it was used, what would lower its cost.
    public var hints: [String] = []

    public init(id: String, name: String, isApp: Bool, signing: SigningStatus) {
        self.id = id
        self.name = name
        self.isApp = isApp
        self.signing = signing
    }
}

/// A Terminal command offered with a finding, ready to copy.
public struct FindingCommand: Sendable, Equatable, Identifiable {
    public var id: String { command }
    /// What running it tells or does, in a few words.
    public var purpose: String
    public var command: String

    public init(purpose: String, command: String) {
        self.purpose = purpose
        self.command = command
    }
}

public struct WatchFinding: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case unverifiedHeavy, unverified, unusualLocation, hiddenProgram, appleLookalike
        case backgroundCPU, backgroundMemory, memoryGrowth
        case respawnLoop, switchStorm, rosetta, orphanedLaunchItem, unknownLaunchItem, knownHelper, manyHelpers
        case memoryPressure, thermal
        case scriptLaunchItem, scriptEngine, newLaunchItem, vendorLookalike, systemBusy

        /// Key of this kind's advice text in the catalog; known helpers carry their own.
        var adviceKey: String? { self == .knownHelper ? nil : rawValue }
    }

    public enum Severity: Int, Sendable, Comparable {
        case info = 0, attention = 1
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String { kind.rawValue + ":" + subject }
    public var kind: Kind
    public var severity: Severity
    public var title: String
    /// What was observed, with numbers from this session.
    public var evidence: String
    /// How the user can verify this themselves.
    public var check: String
    public var advice: String
    /// How to stop the thing the finding is about, when it can be stopped.
    public var stop: String = ""
    /// Terminal commands for stopping it or learning more about it.
    public var commands: [FindingCommand] = []
    /// Ranking weight within the report; higher is shown first.
    public var score: Double
    /// App, executable or launch item the finding is about.
    public var subject: String
    /// A file to reveal in Finder, when there is one.
    public var path: String?

    public init(
        kind: Kind, severity: Severity, title: String, evidence: String, check: String = "", advice: String,
        score: Double = 0, subject: String, path: String?
    ) {
        self.check = check
        self.score = score
        self.kind = kind
        self.severity = severity
        self.title = title
        self.evidence = evidence
        self.advice = advice
        self.subject = subject
        self.path = path
    }
}

public struct WatchReport: Sendable {
    public struct Series: Sendable, Equatable {
        /// Minute index since the session started.
        public var minutes: [Int] = []
        /// System CPU load per minute, 0...1 of all cores together.
        public var cpu: [Double] = []
        /// The highest sample of each minute: a minute's average hides what happened inside it.
        public var cpuPeak: [Double] = []
        /// Memory in use per minute, 0...1 of installed memory.
        public var memory: [Double] = []
        public var memoryPeak: [Double] = []
        /// Load of the graphics processor per minute, 0...1; nil where it could not be read.
        public var gpu: [Double?] = []
        public var gpuPeak: [Double?] = []
        /// Network bytes per minute, both directions.
        public var network: [UInt64] = []
        public var battery: [Int?] = []
        public var thermal: [Int] = []
        /// Highest memory pressure level of each minute (1 normal, 2 warning, 4 critical).
        public var pressure: [Int] = []
        /// Whether the Mac ran on its battery during the minute.
        public var onBattery: [Bool] = []

        public init() {}
    }

    public var session: SessionRecord
    public var series = Series()
    public var averageCPU: Double = 0
    public var peakCPU: Double = 0
    public var averageMemory: Double = 0
    public var peakMemory: Double = 0
    /// Nil when the graphics processor's load could not be read.
    public var averageGPU: Double?
    public var peakGPU: Double?
    public var networkIn: UInt64 = 0
    public var networkOut: UInt64 = 0
    /// Battery percentage points lost while on battery; nil when never on battery.
    public var batteryDrop: Int?
    /// Apps and tools by estimated energy use, highest first. Excludes bmd itself.
    public var apps: [AppUsage] = []
    /// The heaviest few apps, each with hints explaining it.
    public var topApps: [AppUsage] = []
    /// Processes and background items worth a look, most important first, capped by the catalog.
    public var findings: [WatchFinding] = []
    /// Findings about the Mac as a whole (memory pressure, heat) rather than one process.
    public var systemNotes: [WatchFinding] = []
    /// Every signal before findings about one subject were merged and the list was cut short:
    /// what IMPROVE and the energy list go by, so that nothing is lost to the ranking.
    public var signals: [WatchFinding] = []
    /// What watching cost, for transparency.
    public var ownUsage: AppUsage?
    /// Processes that ran but whose CPU and memory the system does not let bmd read.
    public var unmeasuredExecutables = 0
    /// What was looked at: an empty list of findings means something only with this next to it.
    public var coverage = Coverage()

    public struct Coverage: Sendable, Equatable {
        public var programs = 0
        public var apple = 0
        public var appStore = 0
        public var developers = 0
        public var unidentified = 0
        /// Their signature could not be read.
        public var unread = 0
        public var launchItems = 0

        public init() {}
    }

    /// The heaviest apps that deserve a look, and the others, which are explained on request.
    public var flaggedApps: [AppUsage] { topApps.filter { isFlagged($0) } }
    public var unremarkableApps: [AppUsage] { topApps.filter { !isFlagged($0) } }

    private func isFlagged(_ app: AppUsage) -> Bool {
        signals.contains { $0.subject == app.id && ($0.severity == .attention || $0.kind == .systemBusy) }
    }

    public init(session: SessionRecord) {
        self.session = session
    }
}

/// Turns stored session data into the report shown in the WATCH section.
public struct ReportBuilder: Sendable {
    public var catalog: WatchCatalog
    public var homePath: String
    public var ownExecutablePath: String?
    public var launchItems: [LaunchItem] = []
    /// Signature of a launch item's program; only consulted for items in unusual locations.
    public var signing: @Sendable (String) -> SigningStatus = { _ in .unknown }
    /// When a file was created; used to point out programs that appeared recently.
    public var fileCreated: @Sendable (String) -> Date? = { _ in nil }
    public var now = Date()
    /// Launch items and unidentified programs newer than this are called out as recent.
    public var recentDays = 14.0

    /// Rough CPU-equivalent cost of one context switch, used only for the energy estimate.
    private static let switchCost = 0.00005

    public init(catalog: WatchCatalog, homePath: String, ownExecutablePath: String? = nil) {
        self.catalog = catalog
        self.homePath = homePath
        self.ownExecutablePath = ownExecutablePath
    }

    /// - Parameter lastMinutes: report on only the newest minutes instead of the whole session,
    ///   so that a change made a moment ago (an app quit, a process stopped) shows up.
    public func build(_ data: SessionData, lastMinutes: Int? = nil) -> WatchReport {
        var data = data
        if let lastMinutes, let newest = data.systemMinutes.map(\.minute).max() {
            let from = newest - lastMinutes + 1
            // Programs that stopped running before the window are no longer part of the picture.
            data.executables.removeAll { $0.lastSeenMinute < from }
            data.systemMinutes.removeAll { $0.minute < from }
            data.processMinutes.removeAll { $0.minute < from }
            data.record.activeSeconds = data.systemMinutes.reduce(0) { $0 + $1.activeSeconds }
        }
        var report = WatchReport(session: data.record)
        let active = max(data.record.activeSeconds, 1)
        fillSystem(&report, data.systemMinutes)

        let infos = Dictionary(data.executables.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let minuteSeconds = Dictionary(
            data.systemMinutes.map { ($0.minute, $0.activeSeconds) }, uniquingKeysWith: { first, _ in first })
        let totalSamples = max(data.systemMinutes.reduce(0) { $0 + $1.samples }, 1)

        var working: [String: Working] = [:]
        var ownWorking = Working()
        for row in data.processMinutes {
            let info = infos[row.executable] ?? ExecutableInfo(key: row.executable, name: row.executable)
            // bmd's own cost is reported on its own, not inside whatever app launched it.
            if row.executable == ownExecutablePath {
                ownWorking.add(row, info: info)
                continue
            }
            let groupID = ProgramNames.isWebKit(info.key) ? ProgramNames.webPagesID : info.appPath ?? info.key
            var group = working[groupID] ?? Working()
            group.add(row, info: info)
            working[groupID] = group
        }

        var apps = working.map { id, group in
            group.usage(id: id, active: active, minuteSeconds: minuteSeconds, totalSamples: totalSamples)
        }
        let own = ownWorking.executables.isEmpty ? nil : ownWorking.usage(
            id: ownExecutablePath ?? "", active: active, minuteSeconds: minuteSeconds, totalSamples: totalSamples)

        let totalEnergy = apps.reduce(0) { $0 + Self.energy($1, active: active) }
        if totalEnergy > 0 {
            for index in apps.indices { apps[index].energyShare = Self.energy(apps[index], active: active) / totalEnergy }
        }
        apps.sort { ($0.energyShare, $0.averageMemory) > ($1.energyShare, $1.averageMemory) }

        report.apps = apps
        report.ownUsage = own
        report.unmeasuredExecutables = data.executables.filter { !$0.hasMetrics }.count
        report.coverage = coverage(data)
        report.topApps = apps.filter(\.hasMetrics).prefix(catalog.thresholds.topApps).map { withHints($0, active: active) }
        report.signals = findings(apps: apps, working: working, data: data, active: active, vouched: vouchedApps(data), lastMinutes: lastMinutes)
        report.findings = Self.ranked(report.signals, limit: catalog.thresholds.maxFindings).map(withGuidance)
        report.systemNotes = episodeFindings(data: data, working: working)
        return report
    }

    /// A part of macOS by where it lives, not just by Apple's signature (Apple signs its developer tools too).
    static func isSystem(_ app: AppUsage) -> Bool {
        app.id == ProgramNames.webPagesID || app.executables.contains { ProgramNames.isSystemLocation($0.info.key) }
    }

    private static func energy(_ app: AppUsage, active: Double) -> Double {
        app.cpuSeconds + app.contextSwitchesPerSecond * active * switchCost
    }

    private func coverage(_ data: SessionData) -> WatchReport.Coverage {
        var coverage = WatchReport.Coverage()
        coverage.launchItems = launchItems.count
        for info in data.executables where info.key != ownExecutablePath {
            coverage.programs += 1
            switch info.signing {
            case .apple: coverage.apple += 1
            case .appStore: coverage.appStore += 1
            case .identifiedDeveloper: coverage.developers += 1
            case .adHoc, .unsigned: coverage.unidentified += 1
            case .unknown: coverage.unread += 1
            }
        }
        return coverage
    }

    private func fillSystem(_ report: inout WatchReport, _ minutes: [SystemMinute]) {
        var cpuWeighted = 0.0, seconds = 0.0, memorySum = 0.0, samples = 0.0
        var firstBattery: Int?, lowestBattery: Int?, sawBattery = false
        var gpuSum = 0.0, gpuSamples = 0
        for minute in minutes {
            let load = minute.activeSeconds > 0 ? minute.cpuBusySum / minute.activeSeconds : 0
            let total = Double(max(minute.memoryTotal, 1))
            let memory = minute.samples > 0 ? Double(minute.memorySum) / Double(minute.samples) / total : 0
            report.series.minutes.append(minute.minute)
            report.series.cpu.append(min(load, 1))
            report.series.cpuPeak.append(min(max(minute.cpuBusyMax, load), 1))
            report.series.memory.append(min(memory, 1))
            report.series.memoryPeak.append(min(max(Double(minute.memoryMax) / total, memory), 1))
            report.series.gpu.append(minute.gpuSamples > 0 ? minute.gpuSum / Double(minute.gpuSamples) : nil)
            report.series.gpuPeak.append(minute.gpuSamples > 0 ? minute.gpuMax : nil)
            gpuSum += minute.gpuSum
            gpuSamples += minute.gpuSamples
            if minute.gpuSamples > 0 { report.peakGPU = max(report.peakGPU ?? 0, minute.gpuMax) }
            report.series.network.append(minute.networkIn + minute.networkOut)
            report.series.battery.append(minute.batteryLevel)
            report.series.thermal.append(minute.thermalMax)
            report.series.pressure.append(minute.pressureMax)
            report.series.onBattery.append(minute.batterySamples > 0)

            cpuWeighted += minute.cpuBusySum
            seconds += minute.activeSeconds
            memorySum += memory * Double(minute.samples)
            samples += Double(minute.samples)
            report.peakCPU = max(report.peakCPU, minute.cpuBusyMax)
            report.peakMemory = max(report.peakMemory, Double(minute.memoryMax) / total)
            report.networkIn += minute.networkIn
            report.networkOut += minute.networkOut
            if let level = minute.batteryLevel, minute.batterySamples > 0 {
                sawBattery = true
                firstBattery = firstBattery ?? level
                lowestBattery = min(lowestBattery ?? level, level)
            }
        }
        report.averageCPU = seconds > 0 ? cpuWeighted / seconds : 0
        report.averageMemory = samples > 0 ? memorySum / samples : 0
        report.averageGPU = gpuSamples > 0 ? gpuSum / Double(gpuSamples) : nil
        if sawBattery, let firstBattery, let lowestBattery { report.batteryDrop = max(0, firstBattery - lowestBattery) }
    }

    /// Explains one of the heaviest apps: who stands behind it, whether the cost was the
    /// user's own use or background work, and what would lower it.
    private func withHints(_ app: AppUsage, active: Double) -> AppUsage {
        var app = app
        var hints: [String] = []
        switch app.signing {
        case .apple: hints.append("Part of macOS, made by Apple.")
        case .appStore: hints.append("From the App Store: reviewed by Apple and sandboxed.")
        case .identifiedDeveloper(let team):
            hints.append("Signed by an identified developer" + (team.map { " (team \($0))" } ?? "") + ".")
        case .adHoc, .unsigned: hints.append("Not signed by an identified developer. Fine for tools you installed or built yourself.")
        case .unknown: hints.append("Its signature could not be read.")
        }

        let front = Format.percent(app.frontShare * 100)
        if app.id == ProgramNames.webPagesID {
            hints.append("Safari's tabs and the web pages inside other apps run here. Activity Monitor lists them by site, so you can see which page is busy.")
        } else if app.frontShare == 0, !app.isApp, app.signing == .apple, Self.isSystem(app) {
            hints.append("A part of macOS that works for other apps; it never has a window of its own.")
        } else if app.frontShare >= 0.5 {
            hints.append("It was the app in front \(front) of the time, so most of this is your own use.")
        } else if app.frontShare > 0 {
            hints.append("It was in front only \(front) of the time; the rest was background work.")
        } else {
            hints.append("It was never the app in front: all of this was background work.")
        }

        if app.peakCPU >= 80, app.peakCPU >= app.averageCPU * 3 {
            hints.append("It works in bursts (up to \(Format.percent(app.peakCPU)) of a core in one minute) rather than constantly.")
        }
        if app.processesMax >= 10 {
            hints.append("It ran up to \(app.processesMax) processes at once.")
        }
        if app.isTranslated {
            hints.append("It is an Intel build running through Rosetta; an Apple silicon version would use less.")
        }
        if let tip = catalog.tip(for: [app.id] + app.executables.map(\.info.key)) {
            hints.append(tip)
        }
        app.hints = hints
        return app
    }

    // MARK: - Findings

    /// Folders where package managers and developer tools put programs. Unsigned binaries
    /// are normal there, so they are only reported when they are also heavy.
    private func isToolLocation(_ path: String) -> Bool {
        let rooted = ["/opt/homebrew/", "/usr/local/", "/opt/local/", "/nix/"]
        let inHome = [
            ".nvm/", ".fnm/", ".volta/", ".cargo/", ".rustup/", ".pyenv/", ".rbenv/", ".rvm/", ".local/", ".bun/",
            ".deno/", ".sdkman/", ".npm/", ".cache/", "go/bin/", "miniconda3/", "anaconda3/", "miniforge3/",
            "Library/pnpm/", "Library/Caches/", "Library/Application Support/", "Library/Developer/", ".vscode/", ".cursor/",
        ]
        if rooted.contains(where: path.hasPrefix) || path.contains("/node_modules/") { return true }
        if path.contains("/TemporaryDirectory."), (path as NSString).lastPathComponent.hasSuffix("-manifest") { return true }
        // Build output of the user's own projects: SwiftPM, Xcode, Cargo, Go and the like.
        let buildFolders = ["/.build/", "/DerivedData/", "/target/debug/", "/target/release/", "/.venv/", "/venv/bin/"]
        if path.hasPrefix(homePath + "/"), buildFolders.contains(where: path.contains) { return true }
        return inHome.contains { path.hasPrefix(homePath + "/" + $0) }
    }

    /// Inside a dot-folder of the home folder, or itself a dot-file.
    private func isHidden(_ path: String) -> Bool {
        guard path.hasPrefix(homePath + "/") else { return (path as NSString).lastPathComponent.hasPrefix(".") }
        return path.dropFirst(homePath.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// A dot-file, or a file in a dot-folder right in the home folder (`~/.agent`, `~/.x/run`):
    /// where stealers keep their scripts. Deeper dot-folders (`~/Projects/app/.scripts`) and
    /// `~/.config` are where people keep their own.
    private func isHiddenScript(_ path: String) -> Bool {
        if (path as NSString).lastPathComponent.hasPrefix(".") { return true }
        guard path.hasPrefix(homePath + "/") else { return false }
        let parts = path.dropFirst(homePath.count + 1).split(separator: "/")
        return parts.count == 2 && parts[0].hasPrefix(".") && parts[0] != ".config"
    }

    /// " It appeared on this Mac yesterday." for programs created recently, with extra weight.
    private func recency(_ path: String) -> (text: String, weight: Double) {
        guard let created = fileCreated(path), now.timeIntervalSince(created) < recentDays * 86_400 else { return ("", 0) }
        let days = max(Int(now.timeIntervalSince(created) / 86_400), 0)
        return (" It appeared on this Mac \(days == 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago").", 150)
    }

    /// Places programs do not normally run from.
    private func unusualLocation(_ path: String) -> String? {
        // Swift Package Manager compiles each Package.swift into a throwaway program and runs it.
        if path.contains("/TemporaryDirectory."), (path as NSString).lastPathComponent.hasSuffix("-manifest") { return nil }
        let places: [(String, String)] = [
            (homePath + "/Downloads/", "your Downloads folder"), (homePath + "/Desktop/", "your Desktop"),
            ("/private/var/folders/", "a temporary folder"), ("/private/tmp/", "a temporary folder"), ("/tmp/", "a temporary folder"),
            ("/Users/Shared/", "the Shared folder"), ("/Volumes/", "a disk image or external disk"),
        ]
        return places.first { path.hasPrefix($0.0) }?.1
    }

    /// Apps whose own bundle signature is trusted. A signed bundle seals everything inside it,
    /// so an ad hoc helper within (Apple ships `xctest` like that inside Xcode) is vouched for.
    private func vouchedApps(_ data: SessionData) -> Set<String> {
        let candidates = Set(data.executables.filter { info in
            info.signing.isUnverified && info.appPath.map { info.key.hasPrefix($0 + "/") } == true
        }.compactMap(\.appPath))
        return candidates.filter { path in
            switch signing(path) {
            case .apple, .appStore, .identifiedDeveloper: true
            default: false
            }
        }
    }

    private func findings(
        apps: [AppUsage], working: [String: Working], data: SessionData, active: Double, vouched: Set<String> = [],
        lastMinutes: Int? = nil
    ) -> [WatchFinding] {
        let limits = catalog.thresholds
        var result: [WatchFinding] = []
        let longEnough = active >= limits.minimumSessionSeconds
        let hours = active / 3600

        func add(
            _ kind: WatchFinding.Kind, _ severity: WatchFinding.Severity, title: String, evidence: String, subject: String,
            path: String? = nil, weight: Double = 0, advice: String? = nil
        ) {
            result.append(WatchFinding(
                kind: kind, severity: severity, title: title, evidence: evidence,
                check: catalog.checks[kind.rawValue] ?? "",
                advice: advice ?? catalog.advice[kind.adviceKey ?? ""] ?? "",
                score: (severity == .attention ? 1000 : 0) + weight, subject: subject, path: path))
        }

        let measured = apps.filter(\.hasMetrics)
        let topCPU = Set(measured.sorted { $0.cpuSeconds > $1.cpuSeconds }.prefix(limits.heavyRank).map(\.id))
        let topMemory = Set(measured.sorted { $0.averageMemory > $1.averageMemory }.prefix(limits.heavyRank).map(\.id))

        for app in measured {
            let memoryMB = Double(app.averageMemory) / 1_048_576
            let location = app.isApp ? app.id : (app.executables.first?.info.key ?? app.id)
            let revealable = location.hasPrefix("/") ? location : nil
            // Heavier things rank higher within the same severity.
            let load = min(app.averageCPU, 100) * 5 + memoryMB / 50
            let usage = "\(Format.percent(app.averageCPU)) CPU on average and \(Format.bytes(app.averageMemory)) of memory"

            // Where it runs from and who signed it.
            // Signed apps legitimately run copies of themselves from temporary folders (browser
            // updaters, translocated apps), so there only unidentified programs count.
            // An app answers for the programs inside its bundle. Tools merely started from it
            // (a compiler run from an editor's terminal) are judged on their own, further down.
            let own = app.isApp ? app.executables.filter { $0.info.key.hasPrefix(app.id + "/") } : app.executables
            let outsider = own.first { executable in
                guard executable.info.signing != .apple, let place = unusualLocation(executable.info.key) else { return false }
                let unknown = executable.info.signing.isUnverified || executable.info.signing == .unknown
                return unknown || place != "a temporary folder"
            }
            let unverified = own.first { $0.info.signing.isUnverified && !(app.isApp && vouched.contains(app.id)) }
            if let outsider, let place = unusualLocation(outsider.info.key) {
                let unknown = outsider.info.signing.isUnverified || outsider.info.signing == .unknown
                add(.unusualLocation, unknown ? .attention : .info,
                    title: "\(app.name) runs from \(place)",
                    evidence: "\(outsider.info.name) was running from \(outsider.info.key). \(outsider.info.signing.summary). It used \(usage).",
                    subject: app.id, path: outsider.info.key, weight: load + (unknown ? 300 : 0))
            } else if let unverified {
                let heavy = (topCPU.contains(app.id) || topMemory.contains(app.id))
                    && (app.averageCPU >= limits.heavyCPUPercent || memoryMB >= limits.heavyMemoryMB)
                let toolFolder = isToolLocation(unverified.info.key)
                let whereText = toolFolder
                    ? " It lives in a folder used by package managers and developer tools, which usually means you installed it yourself."
                    : ""
                if heavy {
                    add(.unverifiedHeavy, .attention,
                        title: "\(app.name) is heavy and not from an identified developer",
                        evidence: "\(unverified.info.signing.summary). It was among the heaviest processes: \(usage).\(whereText)",
                        subject: app.id, path: unverified.info.key, weight: load + (toolFolder ? 0 : 200))
                } else if !toolFolder {
                    let recent = recency(unverified.info.key)
                    if isHidden(unverified.info.key) {
                        add(.hiddenProgram, .attention,
                            title: "\(unverified.info.name) runs from a hidden folder",
                            evidence: "It ran from \(unverified.info.key). \(unverified.info.signing.summary). It used \(usage).\(recent.text)",
                            subject: app.id, path: unverified.info.key, weight: load + 250 + recent.weight)
                    } else {
                        add(.unverified, .attention,
                            title: "\(app.name) is not from an identified developer",
                            evidence: "\(unverified.info.signing.summary). \(unverified.info.name) ran from \(unverified.info.key) and used \(usage).\(recent.text)",
                            subject: app.id, path: unverified.info.key, weight: load + 100 + recent.weight)
                    }
                }
            }

            // Busy while something else was in front. An app that was in front for a moment still
            // answers for the rest; it is held to more, since switching away takes a while to settle.
            // A five-minute window with a minute in front leaves at most four out of sight, the newest perhaps not full.
            let outOfSight = lastMinutes.map { min(limits.backgroundMinutes, max($0 - 2, 2)) } ?? limits.backgroundMinutes
            if longEnough, app.frontShare > 0, app.signing != .apple, app.backgroundMinutes >= outOfSight,
               app.backgroundCPU >= limits.partlyBackgroundCPUPercent {
                add(.backgroundCPU, app.backgroundCPU >= limits.partlyBackgroundAttentionPercent ? .attention : .info,
                    title: "\(app.name) kept working in the background",
                    evidence: "It was in front \(Format.percent(app.frontShare * 100)) of the time. In the \(app.backgroundMinutes) minutes it was not, "
                        + "it still used \(Format.percent(app.backgroundCPU)) CPU on average.",
                    subject: app.id, path: revealable, weight: load)
            }
            // A part of macOS that keeps a core busy for long: nothing to remove, but worth knowing why.
            if longEnough, app.signing == .apple, !app.isApp, app.frontShare == 0, Self.isSystem(app), app.cpuSeconds >= limits.systemBusyCPUSeconds,
               app.averageCPU >= limits.systemBusyCPUPercent {
                let battery = data.systemMinutes.filter { $0.batterySamples > 0 }.count, minutes = max(data.systemMinutes.count, 1)
                let power = battery == 0 ? "on power" : battery * 2 >= minutes ? "on battery" : "partly on battery"
                add(.systemBusy, .info,
                    title: app.id == ProgramNames.webPagesID ? "Web pages kept the Mac busy" : "macOS was busy: \(app.name)",
                    evidence: "It kept \(Format.cores(app.averageCPU)) busy on average (\(Format.cores(app.peakCPU)) at most) "
                        + "for \(Format.duration(active)), \(power).",
                    subject: app.id, path: revealable, weight: load, advice: catalog.systemWorker(app.name)?.advice)
            }
            // Busy, or holding a lot of memory, without ever being in front.
            if longEnough, app.frontShare == 0, app.signing != .apple {
                if app.averageCPU >= limits.backgroundCPUPercent {
                    add(.backgroundCPU, .attention,
                        title: "\(app.name) kept working in the background",
                        evidence: "It was never the app in front, yet used \(Format.percent(app.averageCPU)) CPU on average "
                            + "(peak \(Format.percent(app.peakCPU))) for \(Format.duration(active)).",
                        subject: app.id, path: revealable, weight: load)
                } else if memoryMB >= limits.backgroundMemoryMB {
                    add(.backgroundMemory, .info,
                        title: "\(app.name) holds memory in the background",
                        evidence: "It was never the app in front, yet held \(Format.bytes(app.averageMemory)) on average "
                            + "(peak \(Format.bytes(app.peakMemory))).",
                        subject: app.id, path: revealable, weight: load)
                }
            }

            // Memory that only goes up.
            if let series = working[app.id]?.memorySeries(),
               let growth = Self.steadyGrowth(series, limits: limits) {
                add(.memoryGrowth, .attention,
                    title: "\(app.name) keeps using more memory",
                    evidence: "Its memory rose steadily from \(Format.bytes(growth.from)) to \(Format.bytes(growth.to)) "
                        + "over \(growth.minutes) minutes without coming back down.",
                    subject: app.id, path: revealable, weight: load + 100)
            }

            // Many context switches for little work.
            if longEnough, app.contextSwitchesPerSecond >= limits.switchesPerSecond,
               app.averageCPU <= limits.switchStormMaxCPUPercent {
                add(.switchStorm, .info,
                    title: "\(app.name) wakes up constantly",
                    evidence: "About \(Int(app.contextSwitchesPerSecond)) context switches per second while using only "
                        + "\(Format.percent(app.averageCPU)) CPU.",
                    subject: app.id, path: revealable, weight: load + 50)
            }

            if app.isTranslated, app.cpuSeconds >= limits.rosettaCPUSeconds {
                add(.rosetta, .info,
                    title: "\(app.name) runs through Rosetta",
                    evidence: "It is an Intel-only build and used \(Format.duration(app.cpuSeconds)) of CPU time during this session.",
                    subject: app.id, path: revealable, weight: load)
            }

            if app.processesMax >= limits.helperProcesses, Double(app.peakMemory) / 1_048_576 >= limits.helperMemoryMB {
                add(.manyHelpers, .info,
                    title: "\(app.name) runs \(app.processesMax) processes",
                    evidence: "Together they used up to \(Format.bytes(app.peakMemory)) of memory.",
                    subject: app.id, path: revealable, weight: load)
            }
        }

        // Respawn loops: counted per executable, including system ones without metrics.
        if longEnough {
            var launchdLaunches: [String: Int] = [:]
            for row in data.processMinutes where row.launchdLaunches > 0 {
                launchdLaunches[row.executable, default: 0] += row.launchdLaunches
            }
            let infos = Dictionary(data.executables.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            for (executable, count) in launchdLaunches where Double(count) / max(hours, 1.0 / 30) >= limits.respawnsPerHour && count >= 5 {
                guard executable != ownExecutablePath, infos[executable]?.signing != .apple else { continue }
                let name = infos[executable]?.name ?? executable
                add(.respawnLoop, .attention,
                    title: "\(name) keeps being restarted",
                    evidence: "The system started it \(count) times in \(Format.duration(active)).",
                    subject: executable, path: executable.hasPrefix("/") ? executable : nil, weight: 200)
            }
        }

        result += inventoryFindings(data: data, apps: apps, active: active, vouched: vouched, covered: Set(result.filter {
            [.unverified, .unverifiedHeavy, .unusualLocation].contains($0.kind)
        }.map(\.subject)))
        result += launchItemFindings()
        result += helperFindings(data: data, alreadyReported: Set(result.map(\.subject)))

        return result
    }

    /// The first 160 characters of a command line, for evidence texts.
    static func excerpt(_ text: String) -> String {
        text.count > 160 ? String(text.prefix(160)) + "…" : text
    }

    /// A path as a literal in an extended regular expression.
    static func regexEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\^$.|?*+()[]{}".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Control, format and direction characters let a name look like something else on screen,
    /// or end a terminal's paste early: no ready-made command for such a path.
    static func isPrintable(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }
    }

    /// Quotes a path or name for pasting into a shell.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Adds how to stop the subject and commands for looking deeper, built from its real path.
    private func withGuidance(_ finding: WatchFinding) -> WatchFinding {
        var finding = finding
        guard let path = finding.path, path.hasPrefix("/"), Self.isPrintable(path) else { return finding }
        let file = Self.quoted(path)

        switch finding.kind {
        case .orphanedLaunchItem, .unknownLaunchItem, .scriptLaunchItem, .newLaunchItem,
             .appleLookalike where path.hasSuffix(".plist"), .vendorLookalike where path.hasSuffix(".plist"):
            let system = !path.hasPrefix(homePath + "/")
            finding.stop = "It is started by this small settings file. Move the file to the Trash (press SHOW IN FINDER) "
                + "and it will not start again after you log out and back in"
                + (system ? "; this one is in a system folder, so Finder asks for your password." : ".")
            finding.commands = [
                FindingCommand(purpose: "See what it runs and when", command: "plutil -p \(file)"),
                FindingCommand(
                    purpose: "Stop it now, without waiting for the next login",
                    command: system ? "sudo launchctl bootout system \(file)" : "launchctl bootout gui/$(id -u) \(file)"),
            ]
        case .knownHelper where path.hasSuffix(".plist"):
            finding.commands = [FindingCommand(purpose: "See what it runs and when", command: "plutil -p \(file)")]
        case .memoryPressure, .thermal, .systemBusy:
            break
        default:
            // An app is quit as a whole; anything else is matched by its full path.
            let isApp = path.hasSuffix(".app")
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            finding.stop = isApp
                ? "Quit it from its menu or its Dock icon. If it has no window, open Activity Monitor, select \(name), "
                    + "press the stop button in the toolbar and choose Quit (Force Quit only if Quit does nothing)."
                : "Open Activity Monitor, search for \(name), select it, press the stop button in the toolbar and choose Quit "
                    + "(Force Quit only if Quit does nothing). If it comes straight back, something restarts it: see what started it below."
            finding.commands = [
                FindingCommand(purpose: "Who signed it", command: "codesign -dv --verbose=2 \(file)"),
                FindingCommand(
                    purpose: "Is it running, since when, and what started it (PPID)",
                    command: "ps -axo pid,ppid,etime,command | grep -F \(file) | grep -v grep"),
                // pkill reads a pattern, not a path: escaped and anchored, it matches this program only.
                FindingCommand(purpose: "Stop it from Terminal", command: "pkill -f \(Self.quoted("^" + Self.regexEscaped(path) + "( |$)"))"),
            ]
            if isApp {
                finding.commands.insert(
                    FindingCommand(purpose: "Would macOS allow it to be opened (Gatekeeper)", command: "spctl -a -vv \(file)"), at: 1)
            }
        }
        return finding
    }

    /// One entry per subject (its most important finding, mentioning the others), best first.
    static func ranked(_ findings: [WatchFinding], limit: Int) -> [WatchFinding] {
        var bySubject: [String: [WatchFinding]] = [:]
        for finding in findings { bySubject[finding.subject, default: []].append(finding) }
        let merged = bySubject.values.map { group -> WatchFinding in
            let sorted = group.sorted { ($0.score, $1.title) > ($1.score, $0.title) }
            var main = sorted[0]
            if sorted.count > 1 {
                main.evidence += " Also: " + sorted.dropFirst().map(\.evidence).joined(separator: " ")
                // Several separate signals about one thing matter more than any one of them.
                main.score += 50 * Double(sorted.count - 1)
            }
            return main
        }
        return Array(merged.sorted { ($0.score, $1.title) > ($1.score, $0.title) }.prefix(limit))
    }

    /// Looks at every program that ran, however little it did. Something that sits quietly
    /// uses no CPU worth reporting, so it never shows up among the heavy apps; what gives it
    /// away is who signed it, where it lives and what it calls itself.
    private func inventoryFindings(
        data: SessionData, apps: [AppUsage], active: Double, vouched: Set<String>, covered: Set<String>
    ) -> [WatchFinding] {
        var result: [WatchFinding] = []
        var reported = covered
        var usage: [String: ExecutableUsage] = [:]
        for app in apps { for executable in app.executables { usage[executable.info.key] = executable } }
        let autostart = Dictionary(
            launchItems.compactMap { item in item.program.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
        let appleHomes = ["/System/", "/usr/", "/Library/Apple/", "/Library/Developer/", "/Applications/Xcode"]

        for info in data.executables where info.key.hasPrefix("/") && info.key != ownExecutablePath {
            let path = info.key
            // Part of an app: the finding is about the app. Started from one: about the program itself.
            let inBundle = info.appPath.map { path.hasPrefix($0 + "/") } ?? false
            let subject = inBundle ? (info.appPath ?? path) : path
            let lowered = (path as NSString).lastPathComponent.lowercased()
            let engineFromLaunchd = info.startedByLaunchd && LaunchItem.scriptEngines.contains(lowered)
            guard !reported.contains(subject), info.signing != .apple || engineFromLaunchd else { continue }
            var used = "It used too little to show up among the heavy apps."
            var load = 0.0
            if let measured = usage[path], measured.cpuSeconds >= 1 || measured.averageMemory >= 50 << 20 {
                let percent = measured.cpuSeconds / active * 100
                used = "It used \(Format.percent(percent)) CPU on average and \(Format.bytes(measured.averageMemory)) of memory."
                load = min(percent, 100) * 5 + Double(measured.averageMemory) / 1_048_576 / 50
            }
            if !inBundle, let parent = info.appName { used += " It was started from \(parent)." }
            let unidentified = info.signing.isUnverified && !(inBundle && vouched.contains(info.appPath ?? ""))
            // Something that starts by itself answers for itself, even in a folder where tools usually live.
            let tool = isToolLocation(path) && autostart[path] == nil && !info.startedByLaunchd

            var kind: WatchFinding.Kind?
            var title = "", why = "", weight = 0.0
            let hidden = isHidden(path)

            if info.signing == .apple {
                // Only a script engine started by launchd gets this far; handled below.
            } else if lowered.hasPrefix("com.apple.") || Self.systemNames.contains(lowered), !appleHomes.contains(where: path.hasPrefix),
               info.signing != .unknown {
                kind = .appleLookalike
                title = "\(info.name) is named like an Apple component but is not Apple's"
                why = "It ran from \(path). \(info.signing.summary)."
                weight = 500
            } else if let place = unusualLocation(path), unidentified || info.signing == .unknown {
                kind = .unusualLocation
                title = "\(info.name) runs from \(place)"
                why = "It ran from \(path). \(info.signing.summary). \(used)"
                weight = 300
            } else if unidentified, hidden, !tool {
                kind = .hiddenProgram
                title = "\(info.name) runs from a hidden folder"
                why = "It ran from \(path). \(info.signing.summary). \(used)"
                weight = 250
            } else if unidentified, !tool {
                kind = .unverified
                title = "\((inBundle ? info.appName : nil) ?? info.name) is not from an identified developer"
                why = "\(info.signing.summary). \(info.name) ran from \(path). \(used)"
                weight = 100
            }
            // Script engines are Apple's own programs; what matters is that the system, not a person, started one.
            if kind == nil, info.startedByLaunchd, LaunchItem.scriptEngines.contains(lowered), !isToolLocation(path) {
                kind = .scriptEngine
                title = "\(info.name) was started by a background item"
                why = "\(info.name) (\(path)) ran as a direct child of launchd, so a launch agent or daemon started it rather "
                    + "than you in Terminal. \(used)"
                weight = 350
            }
            guard let kind else { continue }
            if kind != .scriptEngine {
                let recent = recency(path)
                why += recent.text
                weight += recent.weight
            }
            if let item = autostart[path] {
                why += " It starts automatically: \(item.scope.rawValue.lowercased()) (\(item.label))."
                weight += 150
            }
            reported.insert(subject)
            result.append(WatchFinding(
                kind: kind, severity: .attention, title: title, evidence: why,
                check: catalog.checks[kind.rawValue] ?? "", advice: catalog.advice[kind.rawValue] ?? "",
                score: 1000 + weight + load, subject: subject, path: path))
        }
        return result
    }

    /// Companies whose names background items borrow to look at home.
    private static let vendors = [
        "com.google.": "Google", "com.microsoft.": "Microsoft", "com.adobe.": "Adobe", "com.docker.": "Docker",
        "com.dropbox.": "Dropbox", "us.zoom.": "Zoom", "com.oracle.": "Oracle", "org.mozilla.": "Mozilla",
    ]

    private static func vendor(ofLabel label: String) -> String? {
        let label = label.lowercased()
        return vendors.first { label.hasPrefix($0.key) }?.value
    }

    /// Programs of macOS everyone knows. A process by one of these names that Apple did not sign
    /// wants to be taken for it.
    static let systemNames: Set<String> = [
        "finder", "dock", "loginwindow", "systemuiserver", "windowserver", "launchd", "kernel_task", "mds", "mdworker", "spotlight",
        "system settings", "system preferences", "softwareupdated", "softwareupdate", "controlcenter", "notificationcenter", "accountsd",
        "securityd", "trustd", "coreaudiod", "xprotect", "xprotectservice", "syspolicyd", "terminal", "activity monitor", "keychain access",
        "mdworker_shared", "mds_stores", "photoanalysisd", "mediaanalysisd", "cloudd", "bird", "corespotlightd", "fileproviderd",
    ]

    private func launchItemFindings() -> [WatchFinding] {
        var result: [WatchFinding] = []
        let unusualPrefixes = ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/", "/Users/Shared/", "/private/var/folders/"]
        for item in launchItems {
            if !item.programExists, let program = item.program {
                result.append(WatchFinding(
                    kind: .orphanedLaunchItem, severity: .attention,
                    title: "Leftover background item: \(item.label)",
                    evidence: "\(item.scope.rawValue), but its program is gone: \(program)",
                    check: catalog.checks["orphanedLaunchItem"] ?? "", advice: catalog.advice["orphanedLaunchItem"] ?? "",
                    score: 1100, subject: item.plistPath, path: item.plistPath))
                continue
            }
            let thirdParty = !item.plistPath.hasPrefix("/System/")
            if thirdParty, item.runsInlineScript, let program = item.program {
                let code = item.arguments.joined(separator: " ")
                let downloads = code.contains("curl") || code.contains("wget") || code.contains("base64")
                result.append(WatchFinding(
                    kind: .scriptLaunchItem, severity: .attention,
                    title: "Background item runs a script: \(item.label)",
                    evidence: "\(item.scope.rawValue) and hands \((program as NSString).lastPathComponent) a script written into the item itself"
                        + (downloads ? ", which downloads or decodes something" : "") + ": \(Self.excerpt(code))",
                    check: catalog.checks["scriptLaunchItem"] ?? "", advice: catalog.advice["scriptLaunchItem"] ?? "",
                    score: downloads ? 1700 : 1450, subject: item.plistPath, path: item.plistPath))
                continue
            }
            // The script can also be a file. Legitimate ones live with the app or tool they belong to;
            // a hidden file in the home folder or a temporary folder is where stealers put theirs.
            if thirdParty, let script = item.scriptFile(homePath: homePath), isHiddenScript(script) || unusualPrefixes.contains(where: script.hasPrefix),
               !isToolLocation(script) {
                result.append(WatchFinding(
                    kind: .scriptLaunchItem, severity: .attention,
                    title: "Background item runs a hidden script: \(item.label)",
                    evidence: "\(item.scope.rawValue) and runs \(script) with \(((item.program ?? "") as NSString).lastPathComponent).",
                    check: catalog.checks["scriptLaunchItem"] ?? "", advice: catalog.advice["scriptLaunchItem"] ?? "",
                    score: 1650, subject: item.plistPath, path: item.plistPath))
                continue
            }
            // Named after a well-known company, but not signed by anyone (or just a script).
            if thirdParty, let vendor = Self.vendor(ofLabel: item.label), let program = item.program, program.hasPrefix("/"),
               item.usesScriptEngine || signing(program).isUnverified {
                result.append(WatchFinding(
                    kind: .vendorLookalike, severity: .attention,
                    title: "Background item named like \(vendor)'s: \(item.label)",
                    evidence: "\(item.scope.rawValue) and runs \(program)"
                        + (item.usesScriptEngine ? ", a script engine. \(vendor) signs its own programs and starts those." : ". \(signing(program).summary)."),
                    check: catalog.checks["vendorLookalike"] ?? "", advice: catalog.advice["vendorLookalike"] ?? "",
                    score: 1550, subject: item.plistPath, path: item.plistPath))
                continue
            }
            if thirdParty, item.label.lowercased().hasPrefix("com.apple."),
               let program = item.program, !["/System/", "/usr/", "/Library/Apple/"].contains(where: program.hasPrefix),
               signing(program) != .apple {
                result.append(WatchFinding(
                    kind: .appleLookalike, severity: .attention,
                    title: "Background item named like Apple's: \(item.label)",
                    evidence: "\(item.scope.rawValue) and runs \(program), which is not part of macOS. Apple's own items live in /System/Library.",
                    check: catalog.checks["appleLookalike"] ?? "", advice: catalog.advice["appleLookalike"] ?? "",
                    score: 1600, subject: item.plistPath, path: item.plistPath))
                continue
            }
            if thirdParty, let modified = item.modified, now.timeIntervalSince(modified) < recentDays * 86_400 {
                let days = max(Int(now.timeIntervalSince(modified) / 86_400), 0)
                result.append(WatchFinding(
                    kind: .newLaunchItem, severity: .info,
                    title: "New background item: \(item.label)",
                    evidence: "\(item.scope.rawValue). It was added or changed \(days == 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago")"
                        + (item.program.map { " and runs \($0)" } ?? "") + ".",
                    check: catalog.checks["newLaunchItem"] ?? "", advice: catalog.advice["newLaunchItem"] ?? "",
                    score: 300, subject: item.plistPath, path: item.plistPath))
            }
            guard let program = item.program, program.hasPrefix("/") else { continue }
            let hiddenInHome = program.hasPrefix(homePath + "/.")
            // The Library of the home folder is where old updaters and agents of unknown origin sit.
            let inLibrary = program.hasPrefix(homePath + "/Library/")
            guard hiddenInHome || inLibrary || unusualPrefixes.contains(where: program.hasPrefix) else { continue }
            let status = signing(program)
            guard status.isUnverified || status == .unknown else { continue }
            result.append(WatchFinding(
                kind: .unknownLaunchItem, severity: .attention,
                title: "Background item from an unusual place: \(item.label)",
                evidence: "\(item.scope.rawValue) and runs \(program). \(status.summary).",
                check: catalog.checks["unknownLaunchItem"] ?? "", advice: catalog.advice["unknownLaunchItem"] ?? "",
                score: 1400, subject: item.plistPath, path: item.plistPath))
        }
        return result
    }

    private func helperFindings(data: SessionData, alreadyReported: Set<String>) -> [WatchFinding] {
        var seen: [String: (helper: WatchCatalog.KnownHelper, where_: String, path: String?)] = [:]
        let matcher = HelperMatcher(catalog)
        for info in data.executables {
            if let helper = matcher.helper(in: info.key), seen[helper.id] == nil {
                seen[helper.id] = (helper, "It ran during this session (\(info.name)).", info.key.hasPrefix("/") ? info.key : nil)
            }
        }
        for item in launchItems where item.programExists && !alreadyReported.contains(item.plistPath) {
            if let helper = matcher.helper(in: item.label + " " + (item.program ?? "")), seen[helper.id] == nil {
                seen[helper.id] = (helper, "\(item.scope.rawValue) (\(item.label)).", item.plistPath)
            }
        }
        return seen.values.map { entry in
            WatchFinding(
                kind: .knownHelper, severity: .info, title: entry.helper.title,
                evidence: entry.helper.what + " " + entry.where_, check: catalog.checks["knownHelper"] ?? "",
                advice: entry.helper.advice, score: 10, subject: entry.helper.id, path: entry.path)
        }
    }

    private func episodeFindings(data: SessionData, working: [String: Working]) -> [WatchFinding] {
        var result: [WatchFinding] = []
        let pressured = Set(data.systemMinutes.filter { $0.pressureMax >= 2 }.map(\.minute))
        if !pressured.isEmpty {
            let top = Self.top(working, in: pressured, by: \.memory).map { "\($0.name) (\(Format.bytes(UInt64($0.value))))" }
            let critical = data.systemMinutes.contains { $0.pressureMax >= 4 }
            result.append(WatchFinding(
                kind: .memoryPressure, severity: critical ? .attention : .info,
                title: "The Mac ran low on memory",
                evidence: "Memory pressure was \(critical ? "critical" : "elevated") during \(pressured.count) "
                    + "minute\(pressured.count == 1 ? "" : "s"). Largest at those times: \(top.joined(separator: ", ")).",
                check: catalog.checks["memoryPressure"] ?? "", advice: catalog.advice["memoryPressure"] ?? "",
                subject: "memory", path: nil))
        }
        let hot = Set(data.systemMinutes.filter { $0.thermalMax >= 2 }.map(\.minute))
        if !hot.isEmpty {
            let top = Self.top(working, in: hot, by: \.cpu).map { "\($0.name) (\(Format.percent($0.value / 60 * 100)))" }
            result.append(WatchFinding(
                kind: .thermal, severity: .attention,
                title: "The Mac got hot and slowed itself down",
                evidence: "This happened during \(hot.count) minute\(hot.count == 1 ? "" : "s"). "
                    + "Busiest at those times: \(top.joined(separator: ", ")).",
                check: catalog.checks["thermal"] ?? "", advice: catalog.advice["thermal"] ?? "", subject: "heat", path: nil))
        }
        return result
    }

    /// The three groups with the highest average of `value` across the given minutes.
    private static func top(
        _ working: [String: Working], in minutes: Set<Int>, by value: KeyPath<Working.Minute, Double>
    ) -> [(name: String, value: Double)] {
        working.values.compactMap { group -> (name: String, value: Double)? in
            let total = minutes.reduce(0.0) { $0 + (group.minutes[$1]?[keyPath: value] ?? 0) }
            return total > 0 ? (group.displayName, total / Double(minutes.count)) : nil
        }
        .sorted { $0.value > $1.value }
        .prefix(3)
        .map { $0 }
    }

    /// Detects memory that climbs steadily across the whole series: a clear upward trend
    /// (not a single step), by enough megabytes and enough relative to where it started.
    static func steadyGrowth(
        _ series: [(minute: Int, bytes: Double)], limits: WatchCatalog.Thresholds
    ) -> (from: UInt64, to: UInt64, minutes: Int)? {
        guard series.count >= limits.memoryGrowthMinutes, let first = series.first, let last = series.last else { return nil }
        let quarter = max(series.count / 4, 1)
        let start = series.prefix(quarter).map(\.bytes).sorted()[quarter / 2]
        let end = series.suffix(quarter).map(\.bytes).sorted()[quarter / 2]
        guard end - start >= limits.memoryGrowthMB * 1_048_576, start > 0, end / start >= limits.memoryGrowthRatio else { return nil }

        // Least-squares fit; R² tells a steady climb from a jump or a sawtooth.
        let count = Double(series.count)
        let meanX = series.reduce(0.0) { $0 + Double($1.minute) } / count
        let meanY = series.reduce(0.0) { $0 + $1.bytes } / count
        var covariance = 0.0, varianceX = 0.0, varianceY = 0.0
        for point in series {
            let dx = Double(point.minute) - meanX, dy = point.bytes - meanY
            covariance += dx * dy
            varianceX += dx * dx
            varianceY += dy * dy
        }
        guard varianceX > 0, varianceY > 0, covariance > 0 else { return nil }
        let rSquared = covariance * covariance / (varianceX * varianceY)
        guard rSquared >= 0.8 else { return nil }
        return (UInt64(start), UInt64(end), last.minute - first.minute + 1)
    }
}

// MARK: - Accumulation

/// Running totals for one app group while a report is being built.
struct Working {
    struct Minute {
        var cpu: Double = 0      // CPU seconds
        var memory: Double = 0   // average bytes
        var memoryMax: Double = 0
        var isFront = false
    }

    var executables: [String: ExecutableUsage] = [:]
    var memoryTotals: [String: (sum: UInt64, samples: Int)] = [:]
    var minutes: [Int: Minute] = [:]
    var contextSwitches: UInt64 = 0
    var frontSamples = 0
    var launchdLaunches = 0
    var processesByMinute: [Int: Int] = [:]
    var appPath: String?

    var displayName: String {
        if let appPath { return ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension }
        return executables.values.first.map { ProgramNames.isWebKit($0.info.key) ? ProgramNames.webPages : $0.info.name } ?? "?"
    }

    mutating func add(_ row: ProcessMinute, info: ExecutableInfo) {
        appPath = appPath ?? info.appPath
        var usage = executables[row.executable] ?? ExecutableUsage(info: info)
        let cpu = Double(row.cpuNanos) / 1e9
        usage.cpuSeconds += cpu
        usage.peakMemory = max(usage.peakMemory, row.memoryMax)
        usage.launches += row.launches
        usage.processesMax = max(usage.processesMax, row.processesMax)
        executables[row.executable] = usage

        var totals = memoryTotals[row.executable] ?? (0, 0)
        totals.sum += row.memorySum
        totals.samples += row.samples
        memoryTotals[row.executable] = totals

        var minute = minutes[row.minute] ?? Minute()
        minute.cpu += cpu
        minute.memory += row.samples > 0 ? Double(row.memorySum) / Double(row.samples) : 0
        minute.memoryMax += Double(row.memoryMax)
        if row.frontSamples > 0 { minute.isFront = true }
        minutes[row.minute] = minute

        contextSwitches += row.contextSwitches
        frontSamples += row.frontSamples
        launchdLaunches += row.launchdLaunches
        processesByMinute[row.minute, default: 0] += row.processesMax
    }

    func memorySeries() -> [(minute: Int, bytes: Double)] {
        minutes.sorted { $0.key < $1.key }.map { ($0.key, $0.value.memory) }
    }

    func usage(id: String, active: Double, minuteSeconds: [Int: Double], totalSamples: Int) -> AppUsage {
        var list = executables.values.map { usage -> ExecutableUsage in
            var usage = usage
            if let totals = memoryTotals[usage.info.key], totals.samples > 0 {
                usage.averageMemory = totals.sum / UInt64(totals.samples)
            }
            return usage
        }
        list.sort { ($0.cpuSeconds, $0.averageMemory) > ($1.cpuSeconds, $1.averageMemory) }

        // The app's own binary, when present, speaks for the group's signature.
        let main = list.first { $0.info.appPath != nil && $0.info.key.hasPrefix(($0.info.appPath ?? "") + "/Contents/MacOS/") } ?? list.first
        var app = AppUsage(
            id: id, name: displayName, isApp: appPath != nil, signing: main?.info.signing ?? .unknown)
        app.executables = list
        app.isTranslated = list.contains { $0.info.isTranslated }
        app.hasMetrics = list.contains { $0.info.hasMetrics }
        app.cpuSeconds = list.reduce(0) { $0 + $1.cpuSeconds }
        app.averageCPU = app.cpuSeconds / active * 100
        app.launches = list.reduce(0) { $0 + $1.launches }
        app.launchdLaunches = launchdLaunches
        app.processesMax = processesByMinute.values.max() ?? 0
        app.frontShare = Double(frontSamples) / Double(totalSamples)
        app.contextSwitchesPerSecond = Double(contextSwitches) / active

        var memorySum = 0.0
        for (minute, values) in minutes {
            // Minutes observed only briefly would turn a short burst into a huge "per minute" rate.
            if let seconds = minuteSeconds[minute], seconds >= 10 {
                app.peakCPU = max(app.peakCPU, values.cpu / seconds * 100)
            }
            memorySum += values.memory
            app.peakMemory = max(app.peakMemory, UInt64(values.memoryMax))
        }
        app.peakCPU = max(app.peakCPU, app.averageCPU)
        var backgroundSeconds = 0.0, backgroundCPU = 0.0
        for (minute, values) in minutes where !values.isFront {
            guard let seconds = minuteSeconds[minute], seconds >= 10 else { continue }
            backgroundSeconds += seconds
            backgroundCPU += values.cpu
            app.backgroundMinutes += 1
        }
        if backgroundSeconds > 0 { app.backgroundCPU = backgroundCPU / backgroundSeconds * 100 }
        app.averageMemory = minutes.isEmpty ? 0 : UInt64(memorySum / Double(minutes.count))
        return app
    }
}

/// Plain-English number formatting shared by findings and the developer tools.
public enum Format {
    public static func percent(_ value: Double) -> String {
        value >= 9.95 ? "\(Int(value.rounded()))%" : String(format: "%.1f%%", value)
    }

    public static func bytes(_ value: UInt64) -> String {
        let megabytes = Double(value) / 1_048_576
        if megabytes < 1 { return value < 1024 ? "\(value) B" : "\(Int((Double(value) / 1024).rounded())) KB" }
        if megabytes >= 1024 { return String(format: "%.1f GB", megabytes / 1024) }
        return "\(Int(megabytes.rounded())) MB"
    }

    /// `half a core`, `1.9 cores`: easier to picture than 190%.
    public static func cores(_ value: Double) -> String {
        if value < 95 { return "\(percent(value)) of a core" }
        let cores = value / 100
        return cores < 1.05 ? "a whole core" : String(format: "%.1f cores", cores)
    }

    public static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min" }
        let hours = total / 3600, minutes = (total % 3600) / 60
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
    }
}
