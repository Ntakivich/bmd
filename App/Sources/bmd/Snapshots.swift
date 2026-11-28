import AppKit
import BMDCore
import SwiftUI

/// Renders the main screens with sample data to PNG files (`bmd --snapshot <folder>`),
/// so the design can be reviewed without clicking through the app.
@MainActor
enum Snapshots {
    static func render(to folder: String) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        func shot(_ name: String, height: CGFloat = 760, _ configure: (AppModel) -> Void) {
            let model = AppModel()
            model.autoRefresh = false
            configure(model)
            let view = NSHostingView(rootView: RootView(model: model, height: height).environment(\.standsStill, !CommandLine.arguments.contains("--moving")))
            view.frame = NSRect(x: 0, y: 0, width: 680, height: height)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            // Give lazy containers and async layout a moment to settle.
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
        }

        let findings = sampleFindings
        shot("1-disk-access") { $0.disk.loadSample(.needsAccess) }
        shot("1b-disk-full-access-off") {
            $0.disk.loadSample(.ready)
            $0.disk.fullDisk.loadSample(.off, olderBuild: true)
        }
        shot("1c-disk-ready") {
            $0.disk.loadSample(.ready)
            $0.disk.fullDisk.loadSample(.on)
            $0.improve.loadSample(sampleHealth)
            $0.loadSample(freshAdvice: true)
        }
        shot("2-disk-scanning") { $0.disk.loadSample(.scanning) }
        shot("3-disk-results") { $0.disk.loadSample(.results, findings: findings, expanded: findings[7].path) }
        shot("3b-disk-old-apps") {
            $0.disk.loadSample(
                .results, findings: findings, expanded: findings[1].path, expandedOwners: ["JetBrains"], filter: .apps,
                changes: ScanChanges(since: Date().addingTimeInterval(-3 * 86_400), volume: 3_100_000_000,
                                     grown: [("Caches", 1_200_000_000), ("Xcode", 800_000_000)]),
                trashBytes: 2_300_000_000)
        }
        shot("3c-disk-quiet") { $0.disk.loadSample(.results, findings: Array(findings.prefix(9)), quiet: true, hasResults: true) }
        shot("3d-disk-access") {
            $0.disk.loadSample(.ready, quiet: true, hasResults: true)
            $0.disk.fullDisk.loadSample(.off)
        }
        shot("3e-disk-access-on") {
            $0.disk.loadSample(.ready, hasResults: true)
            $0.disk.fullDisk.loadSample(.on)
        }
        shot("1d-disk-partial") {
            $0.disk.loadSample(.ready)
            $0.disk.fullDisk.loadSample(.partial)
        }
        shot("1e-disk-unknown") {
            $0.disk.loadSample(.ready)
            $0.disk.fullDisk.loadSample(.unknown)
        }
        shot("3f-disk-results-short", height: 560) { $0.disk.loadSample(.results, findings: findings) }
        shot("1f-disk-ready-short", height: 560) {
            $0.disk.loadSample(.ready)
            $0.disk.fullDisk.loadSample(.off)
        }
        shot("4-disk-confirm") { $0.disk.loadSample(.results, findings: findings, confirming: true) }
        shot("9-improve") {
            $0.section = .improve
            $0.improve.loadSample(sampleHealth, expanded: "cpu.background", changes: sampleChanges)
        }
        shot("9f-improve-now") {
            $0.section = .improve
            $0.watch.loadSample(.live, running: true)
            $0.improve.loadSample(sampleHealth)
        }
        shot("9c-improve-checkup") {
            $0.section = .improve
            let catalog = try? ImproveCatalog.bundled()
            var snapshot = SystemSnapshot()
            snapshot.hasBattery = true
            var probe = SettingsProbe()
            probe.automaticSecurityUpdates = true
            probe.pendingUpdates = ["Safari"]
            probe.automaticLogin = false
            probe.batteryDisplaySleepMinutes = 10
            let items = Checkup.evaluate(catalog?.checkup ?? [], probe: probe, snapshot: snapshot, done: ["security.filevault": Date()])
            $0.improve.loadSample(sampleHealth, expanded: "checkup.security.firewall", tab: .checkup, changes: sampleChanges, checkup: items)
        }
        shot("9d-improve-great") {
            $0.section = .improve
            var report = sampleHealth
            report.hp = 92
            report.advice = []
            report.data = .init(lastScan: Date().addingTimeInterval(-3600), lastWatch: Date().addingTimeInterval(-7200), lastWatchMinutes: 64, scanIsStale: false, watchIsStale: false)
            $0.improve.loadSample(report, changes: sampleChanges)
        }
        shot("9e-improve-earlier") {
            $0.section = .improve
            var report = sampleHealth
            report.hp = 94
            report.advice = []
            report.data = .init(lastScan: Date().addingTimeInterval(-3600), lastWatch: Date().addingTimeInterval(-240), lastWatchMinutes: 4, watchIsRunning: true, scanIsStale: false, watchIsStale: false)
            report.earlier = [
                EarlierItem(id: "a", adviceID: "security.suspicious", title: "helper runs from a temporary folder", seen: Date().addingTimeInterval(-7200), sessionID: 1, cleanMinutes: 4, isSuspicious: true),
                EarlierItem(id: "b", adviceID: "cpu.respawn", title: "OldUpdater keeps being restarted", seen: Date().addingTimeInterval(-86_400), sessionID: 1, cleanMinutes: 12, isSuspicious: false),
            ]
            $0.improve.loadSample(report, tab: .earlier, changes: sampleChanges)
        }
        shot("9b-improve-sick") {
            $0.section = .improve
            var report = sampleHealth
            report.hp = 34
            $0.improve.loadSample(report)
        }
        shot("5-watch-hub") {
            $0.section = .watch
            $0.watch.loadSample(.hub, sessions: sampleSessions)
        }
        shot("6-watch-hub-running") {
            $0.section = .watch
            $0.watch.loadSample(.hub, running: true, sessions: sampleSessions)
        }
        shot("7-watch-live") {
            $0.section = .watch
            $0.watch.loadSample(.live, running: true, report: sampleReport)
        }
        shot("8-watch-report") {
            $0.section = .watch
            let report = sampleReport
            $0.watch.loadSample(.report, report: report, expandedFinding: report.findings.first?.id)
        }
        shot("8b-watch-energy", height: 1500) {
            $0.section = .watch
            var report = sampleReport
            report.findings = []
            $0.watch.loadSample(.report, report: report, showsAllApps: true, expandedApp: report.topApps.first?.id)
        }
        shot("8c-watch-flagged", height: 1500) {
            $0.section = .watch
            $0.watch.loadSample(.report, report: sampleReport)
        }
    }

    private static func finding(
        _ path: String, _ title: String, _ category: String, _ label: DiskLabel, _ gigabytes: Double,
        trashable: Bool = true, command: String? = nil, owner: String? = nil, daysAgo: Double = 0
    ) -> DiskFinding {
        let date = Date().addingTimeInterval(-daysAgo * 86_400)
        return DiskFinding(
            path: "/Users/me/" + path, title: title, category: category, label: label,
            explanation: owner.map { "\($0) is not installed; this is its data. If you reinstall \($0), its settings and data here will be gone." }
                ?? "A download cache. It fills up again when needed.",
            size: Int64(gigabytes * 1_000_000_000), modified: date, trashable: trashable, command: command,
            source: .rule("sample"), owner: owner, lastUsed: owner != nil || category == "Unused apps" ? date : nil)
    }

    private static func leftover(_ path: String, _ owner: String, _ gigabytes: Double, daysAgo: Double, label: DiskLabel = .safe) -> DiskFinding {
        finding("Library/" + path, path, "App leftovers", label, gigabytes, owner: owner, daysAgo: daysAgo)
    }

    private static var sampleFindings: [DiskFinding] {
        [
            leftover("Containers/com.old.game", "Game", 19.1, daysAgo: 420),
            leftover("Application Support/JetBrains", "JetBrains", 0.86, daysAgo: 41),
            leftover("Logs/JetBrains", "JetBrains", 0.0001, daysAgo: 41),
            leftover("Preferences/com.jetbrains.intellij.plist", "JetBrains", 0.000004, daysAgo: 300),
            leftover("Application Support/Anki2", "Anki", 0.28, daysAgo: 1200, label: .attention),
            leftover("Preferences/VMware Fusion", "VMware Fusion", 0.00004, daysAgo: 1300),
            finding("Applications/Charles.app", "Charles", "Unused apps", .attention, 0.074, trashable: false, daysAgo: 1550),
            finding(".npm/_cacache", "npm cache (_cacache)", "JavaScript", .safe, 3.1, command: "npm cache clean --force"),
            finding("Library/Caches/Yarn", "Yarn cache", "JavaScript", .safe, 2.1),
            finding("code/portfolio/node_modules", "node_modules", "JavaScript", .attention, 0.62),
            finding("Library/Developer/Xcode/DerivedData", "Xcode DerivedData", "Xcode", .safe, 11.4),
            finding("Library/Developer/CoreSimulator/Devices", "Simulator devices", "Xcode", .attention, 8.2, trashable: false, command: "xcrun simctl delete unavailable"),
            finding("Library/Containers/com.docker.docker/Data/vms", "Docker Desktop data", "Containers & VMs", .attention, 24.0, trashable: false),
            finding("Library/Caches/Homebrew", "Homebrew download cache", "Homebrew", .safe, 0.69),
            finding("Movies/screen-recording.mov", "screen-recording.mov", "Large files", .attention, 4.8),
        ]
    }

    private static var sampleChanges: HealthChanges {
        var changes = HealthChanges()
        changes.since = Date().addingTimeInterval(-2 * 86_400)
        changes.hpDelta = 14
        changes.new = ["cpu.respawn"]
        changes.solved = ["Apps working in the background: Meetings (4.1%)", "Free 11 GB with one click"]
        return changes
    }

    private static var sampleHealth: HealthReport {
        var report = HealthReport(
            hp: 72, confidence: .high,
            areas: [
                HealthArea(kind: .storage, score: 91, note: "128 GB free (56%)"),
                HealthArea(kind: .memory, score: 57, note: "Under pressure 36% of the time lately"),
                HealthArea(kind: .cpu, score: 44, note: "31% busy (91% at most), 23% in background"),
                HealthArea(kind: .battery, score: 86, note: "85% of new capacity, 571 cycles, 15% an hour"),
                HealthArea(kind: .background, score: 98, note: "7 background items installed by apps"),
            ],
            advice: [
                Advice(id: "cpu.background", impact: .high, area: .cpu, title: "Apps working in the background: Messenger (16%) and Browser (7.0%)",
                       detail: "These apps used CPU while they were not in front (averaged over the time bmd watched lately). That costs battery and makes the Mac warmer.",
                       steps: ["Look in each app's settings for sync, indexing or background refresh you do not need, or quit it when you are not using it.",
                               "Login Items & Extensions lists apps that start at login and those allowed to run in the background; switch off the ones you do not need."],
                       actions: [.openSettings(label: "OPEN LOGIN ITEMS", url: "x-apple.systempreferences:"), .openApp(label: "OPEN ACTIVITY MONITOR", path: "/")],
                       basis: "the last WATCH session (24 Nov 2026 at 20:19, 1 h)"),
                Advice(id: "memory.pressure", impact: .medium, area: .memory, title: "Memory has been tight 36% of the time", detail: "", steps: [], actions: [], basis: ""),
                Advice(id: "disk.safe", impact: .medium, area: .storage, title: "Free 11 GB with one click", detail: "", steps: [], actions: [.showDisk(.safe)], basis: ""),
                Advice(id: "cpu.respawn", impact: .medium, area: .cpu, title: "Something keeps crashing and restarting: OldUpdater", detail: "", steps: [], actions: [], basis: ""),
                Advice(id: "memory.browser", impact: .low, area: .memory, title: "The browser used 2.5 GB of memory", detail: "", steps: [], actions: [], basis: ""),
                Advice(id: "energy.helpers", impact: .low, area: .battery, title: "Background helpers you may not need: Old Updater", detail: "", steps: [], actions: [], basis: ""),
            ],
            basis: "Based on the Mac right now, the DISK scan of 22 Nov 2026 at 18:20 and the last WATCH session.")
        report.hardest = HardSession(
            sessionID: 1, date: Date().addingTimeInterval(-86_400), activeSeconds: 3300, outcome: .warm,
            load: "Mostly Game (71% of the energy). CPU 21% on average, 69% at most; GPU 74%, 99% at most; memory 59%, 68% at most; battery 15% an hour.",
            verdict: "The Mac coped: warm for 12 minutes, never hot enough to slow down.")
        report.data = .init(lastScan: Date().addingTimeInterval(-9 * 86_400), lastWatch: Date().addingTimeInterval(-5 * 3600), lastWatchMinutes: 4, scanIsStale: true, watchIsStale: false)
        return report
    }

    private static var sampleSessions: [SessionRecord] {
        (0..<4).map { index in
            SessionRecord(
                id: Int64(index), startedAt: Date().addingTimeInterval(-Double(index + 1) * 86_400),
                endedAt: Date(), plannedSeconds: 3600, activeSeconds: [3600, 86_400, 600, 5400][index])
        }
    }

    private static var sampleReport: WatchReport {
        var report = WatchReport(session: SessionRecord(
            id: 1, startedAt: Date().addingTimeInterval(-3600), endedAt: Date(), plannedSeconds: 3600, activeSeconds: 3600))
        report.series.minutes = Array(0..<60)
        report.series.cpu = (0..<60).map { minute -> Double in
            let wave: Double = abs(sin(Double(minute) / 7))
            let burst: Double = (minute > 35 && minute < 50) ? 1.6 : 0.5
            return 0.12 + 0.5 * wave * burst
        }
        report.series.cpuPeak = report.series.cpu.enumerated().map { min($1 + ($0 % 5 == 0 ? 0.35 : 0.1), 1) }
        report.series.memory = (0..<60).map { minute -> Double in 0.55 + Double(minute) / 200 }
        report.series.memoryPeak = report.series.memory.map { $0 + 0.04 }
        report.series.gpu = (0..<60).map { minute -> Double? in 0.2 + 0.4 * abs(sin(Double(minute) / 9)) }
        report.series.gpuPeak = report.series.gpu.map { $0.map { min($0 + 0.2, 1) } }
        report.averageGPU = 0.44
        report.peakGPU = 0.8
        report.coverage.programs = 612
        report.coverage.apple = 520
        report.coverage.appStore = 21
        report.coverage.developers = 68
        report.coverage.unidentified = 3
        report.coverage.launchItems = 4
        report.series.network = (0..<60).map { minute -> UInt64 in
            let base = UInt64(abs(cos(Double(minute) / 5)) * 4e6)
            return minute == 22 ? base + 60_000_000 : base
        }
        report.series.battery = (0..<60).map { minute -> Int? in 100 - minute / 3 }
        report.series.thermal = Array(repeating: 0, count: 60)
        report.averageCPU = 0.23
        report.peakCPU = 0.91
        report.averageMemory = 0.71
        report.peakMemory = 0.86
        report.networkIn = 412_000_000
        report.networkOut = 38_000_000
        report.batteryDrop = 19
        func app(_ name: String, cpu: Double, memory: Double, energy: Double, signing: SigningStatus = .identifiedDeveloper(team: "ABCDE12345")) -> AppUsage {
            var usage = AppUsage(id: "/Applications/\(name).app", name: name, isApp: true, signing: signing)
            usage.averageCPU = cpu
            usage.peakCPU = cpu * 2.4
            usage.averageMemory = UInt64(memory * 1_048_576)
            usage.peakMemory = UInt64(memory * 1.3 * 1_048_576)
            usage.energyShare = energy
            usage.processesMax = 6
            usage.hasMetrics = true
            return usage
        }
        report.apps = [
            app("Messenger", cpu: 17, memory: 258, energy: 0.46, signing: .appStore(team: "ABCDE12345")),
            app("Visual Studio Code", cpu: 9.4, memory: 1240, energy: 0.27),
            app("Browser", cpu: 4.1, memory: 890, energy: 0.13),
            app("miner", cpu: 3.8, memory: 410, energy: 0.09, signing: .unsigned),
            app("Slack", cpu: 0.6, memory: 310, energy: 0.03, signing: .appStore(team: "BQR82RBBHL")),
        ]
        report.topApps = report.apps.prefix(5).map { usage in
            var usage = usage
            usage.hints = usage.name == "miner"
                ? ["Not signed by an identified developer. Fine for tools you installed or built yourself.",
                   "It was never the app in front: all of this was background work."]
                : ["From the App Store: reviewed by Apple and sandboxed.",
                   "It was in front only 4.0% of the time; the rest was background work.",
                   "Chat apps stay connected and animate in the background. Look in the app's settings for power-saving or autoplay options, or quit it when you do not need to be reachable."]
            return usage
        }
        report.findings = [
            WatchFinding(kind: .unusualLocation, severity: .attention, title: "miner runs from your Downloads folder",
                         evidence: "miner was running from /Users/me/Downloads/miner. Not signed. It used 3.8% CPU on average and 410 MB of memory.",
                         check: "Press SHOW IN FINDER and look at the folder and the file's creation date. In Activity Monitor, double-click the process and open its Parent Process to see what started it.",
                         advice: "Programs normally live in Applications or a package manager's folder. If you did not open it on purpose, quit it and find out what started it.",
                         subject: "/Applications/miner.app", path: "/Users/me/Downloads/miner")
                .with(stop: "Open Activity Monitor, search for miner, select it, press the stop button in the toolbar and choose Quit.",
                      commands: [FindingCommand(purpose: "Who signed it", command: "codesign -dv --verbose=2 '/Users/me/Downloads/miner'"),
                                 FindingCommand(purpose: "Stop it from Terminal", command: "pkill -f '/Users/me/Downloads/miner'")]),
            WatchFinding(kind: .backgroundCPU, severity: .attention, title: "Messenger kept working in the background",
                         evidence: "", advice: "", subject: "/Applications/Messenger.app", path: nil),
            WatchFinding(kind: .memoryGrowth, severity: .attention, title: "Visual Studio Code keeps using more memory",
                         evidence: "", advice: "", subject: "vscode", path: nil),
            WatchFinding(kind: .knownHelper, severity: .info, title: "Old Updater", evidence: "", advice: "", subject: "google", path: nil),
        ]
        report.ownUsage = app("bmd", cpu: 0.4, memory: 31, energy: 0)
        report.unmeasuredExecutables = 158
        return report
    }
}

private extension WatchFinding {
    func with(stop: String, commands: [FindingCommand]) -> WatchFinding {
        var copy = self
        copy.stop = stop
        copy.commands = commands
        return copy
    }
}
