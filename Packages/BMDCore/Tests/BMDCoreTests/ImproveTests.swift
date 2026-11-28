import Foundation
import Testing

@testable import BMDCore

@Suite struct DuplicateAndVersionTests {
    private let empty = RuleCatalog(version: 1, rules: [])

    @Test func olderVersionFoldersAreFoundAndTheNewestKept() throws {
        let sandbox = try Sandbox()
        for name in ["PyCharm2021.3", "PyCharm2023.3", "PyCharmCE2022.1", "IntelliJIdea2026.2", "consentOptions"] {
            try sandbox.fixture.file("home/Library/Application Support/JetBrains/\(name)/x.bin", bytes: 2000)
        }
        var old = DiskRule(id: "old", category: "Test", label: .attention, explanation: "{newest} sits next to it.")
        old.paths = ["~/Library/Application Support/JetBrains/*"]
        old.olderVersionsOnly = true
        old.title = "Older version: {name}"
        let rules = catalog(old)
        // JetBrains present, so the folders are not leftovers.
        let findings = try sandbox.classify(rules, context: sandbox.context(installed: ["com.jetbrains.pycharm"]))
        #expect(findings.map(\.title) == ["Older version: PyCharm2021.3"])
        #expect(findings.first?.explanation == "PyCharm2023.3 sits next to it.")
        #expect(DiskClassifier.splitVersion("IntelliJIdea2026.2")?.1 == [2026, 2])
        #expect(DiskClassifier.splitVersion("2026.2") == nil && DiskClassifier.splitVersion("JetBrains") == nil)
    }

    @Test func secondCopiesOfAnAppArePointedAt() throws {
        let sandbox = try Sandbox()
        func app(_ path: String, id: String, version: String) throws {
            try sandbox.fixture.text("home/\(path)/Contents/Info.plist", """
                <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>\(id)</string>
                <key>CFBundleShortVersionString</key><string>\(version)</string></dict></plist>
                """)
            try sandbox.fixture.file("home/\(path)/Contents/MacOS/bin", bytes: 3000)
        }
        try app("Applications/Telegram.app", id: "ru.keepcoder.Telegram", version: "11.0")
        try app("Downloads/Telegram.app", id: "ru.keepcoder.Telegram", version: "10.2")
        try app("Applications/Other.app", id: "org.other", version: "1")
        let findings = try sandbox.classify(empty).filter { $0.source == .heuristic("duplicate-app") }
        #expect(findings.map(\.path) == [sandbox.fixture.path("home/Downloads/Telegram.app")])
        #expect(findings.first?.trashable == true && findings.first?.explanation.contains("version 10.2, the other 11.0") == true)
    }

    @Test func duplicateFilesAreFoundButClonesFreeNothingAndAreLeftOut() throws {
        let sandbox = try Sandbox()
        let fixture = sandbox.fixture
        var bytes = [UInt8](repeating: 0, count: 300_000)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        let original = try fixture.dir("home/Documents") + "/movie.mov"
        try Data(bytes).write(to: URL(fileURLWithPath: original))
        try FileManager.default.setAttributes([.modificationDate: sandbox.old], ofItemAtPath: original)
        try fixture.dir("home/Downloads")
        try Data(bytes).write(to: URL(fileURLWithPath: fixture.path("home/Downloads/movie copy.mov")))   // a real copy
        try FileManager.default.copyItem(atPath: original, toPath: fixture.path("home/Documents/movie clone.mov"))  // an APFS clone
        var other = bytes
        other[150_000] ^= 0xFF
        try Data(other).write(to: URL(fileURLWithPath: fixture.path("home/Documents/movie edit.mov")))  // same size, differs

        var finder = DuplicateFiles(homePath: sandbox.home)
        finder.minimumSize = 100_000
        let root = try sandbox.scan(empty)
        let findings = finder.find(in: root, excluding: [])
        #expect(findings.map { ($0.path as NSString).lastPathComponent } == ["movie copy.mov"])
        #expect(findings.first?.owner == "Copies of movie.mov" && findings.first?.label == .attention)
    }

    @Test func containerOwnerIsReadFromItsMetadata() throws {
        let fixture = try Fixture()
        let plist = try PropertyListSerialization.data(fromPropertyList: ["MCMMetadataIdentifier": "com.farlightgames.igame.ios"], format: .xml, options: 0)
        try fixture.dir("C1137FCF")
        try plist.write(to: URL(fileURLWithPath: fixture.path("C1137FCF/.com.apple.containermanagerd.metadata.plist")))
        #expect(ContainerIdentity.bundleIDs(inContainerAt: fixture.path("C1137FCF")) == ["com.farlightgames.igame.ios"])
    }
}

@Suite struct HealthTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func engine() throws -> HealthEngine { HealthEngine(catalog: try ImproveCatalog.bundled()) }

    private func snapshot(freeShare: Double = 0.5, battery: Double? = nil) -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        snapshot.volumeTotal = 500_000_000_000
        snapshot.volumeUsed = Int64(Double(snapshot.volumeTotal) * (1 - freeShare))
        snapshot.memoryTotal = 16 << 30
        snapshot.uptime = 86_400
        if let battery {
            snapshot.hasBattery = true
            snapshot.batteryHealth = battery
            snapshot.batteryCycles = 600
            snapshot.batteryCondition = "Good"
        }
        return snapshot
    }

    private func scan(daysAgo: Double = 1, safe: Int64 = 0, leftovers: [DiskFinding] = []) -> ScanSummary {
        var findings = leftovers
        if safe > 0 {
            findings.append(DiskFinding(path: "/c", title: "c", category: "Caches", label: .safe, explanation: "", size: safe, modified: nil,
                                        trashable: true, command: nil, source: .rule("c")))
        }
        return ScanSummary(date: now.addingTimeInterval(-daysAgo * 86_400), root: "/", findings: findings, scannedBytes: 100)
    }

    private func digest(
        minutes: Int, pressured: Int = 0, critical: Int = 0, background: [(String, Double)] = [], findings: [WatchFinding] = [], daysAgo: Double = 0,
        id: Int64 = 7, battery: [Int?] = [], onBattery: [Bool] = [], running: Bool = false
    ) -> WatchDigest {
        let date = now.addingTimeInterval(-daysAgo * 86_400)
        var report = WatchReport(session: SessionRecord(id: id, startedAt: date, endedAt: running ? nil : date, plannedSeconds: nil, activeSeconds: Double(minutes) * 60))
        report.series.battery = battery
        report.series.onBattery = onBattery
        report.series.minutes = Array(0..<minutes)
        report.series.pressure = Array(repeating: 4, count: critical) + Array(repeating: 2, count: pressured - critical)
            + Array(repeating: 1, count: minutes - pressured)
        report.series.thermal = Array(repeating: 0, count: minutes)
        report.apps = background.map { name, cpu in
            var app = AppUsage(id: "/Applications/\(name).app", name: name, isApp: true, signing: .identifiedDeveloper(team: "T"))
            app.hasMetrics = true
            app.averageCPU = cpu
            app.averageMemory = 500 << 20
            return app
        }
        report.findings = findings
        return WatchDigest(report: report)
    }

    private func evaluate(
        _ snapshot: SystemSnapshot, scans: [ScanSummary] = [], watches: [WatchDigest] = [], items: [LaunchItem] = [],
        gone: Set<String> = [], running: Set<String> = []
    ) throws -> HealthReport {
        var inputs = HealthInputs(snapshot: snapshot, scans: scans, watches: watches, launchItems: items, homePath: "/Users/me")
        inputs.now = now
        inputs.exists = { !gone.contains($0) }
        inputs.running = running
        return try engine().evaluate(inputs)
    }

    @Test func withoutScansOrSessionsItAsksForThem() throws {
        let report = try evaluate(snapshot())
        #expect(report.advice.map(\.id) == ["scan.none", "watch.none"])
        #expect(report.advice.first?.actions == [.scanDisk])
        #expect(report.confidence == .low)
        #expect(report.areas.first { $0.kind == .cpu }?.score == nil)
        #expect(report.hp != nil)
    }

    @Test func aNearlyFullDiskIsTheFirstThingToFix() throws {
        let report = try evaluate(snapshot(freeShare: 0.04), scans: [scan(safe: 20_000_000_000)])
        #expect(report.advice.first?.id == "disk.low" && report.advice.first?.impact == .high)
        #expect(report.advice.contains { $0.id == "disk.safe" && $0.impact == .medium && $0.actions == [.showDisk(.safe)] })
        let storage = try #require(report.areas.first { $0.kind == .storage }?.score)
        #expect(storage < 30)
        // The worst area caps the total.
        #expect((report.hp ?? 100) <= storage + 35)
    }

    @Test func aFewMinutesOfWatchNeverMakeActivityAdviceUrgent() throws {
        let short = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 3, pressured: 3, background: [("Busy", 40)])])
        #expect(short.advice.filter { $0.id.hasPrefix("memory") || $0.id.hasPrefix("cpu") }.allSatisfy { $0.impact <= .medium })
        let long = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 90, pressured: 60, critical: 10, background: [("Busy", 40)])])
        #expect(long.advice.first { $0.id == "memory.pressure" }?.impact == .high)
        #expect(long.advice.first { $0.id == "cpu.background" }?.impact == .high)
        // With little evidence the activity scores stay near neutral.
        let shortMemory = try #require(short.areas.first { $0.kind == .memory }?.score)
        let longMemory = try #require(long.areas.first { $0.kind == .memory }?.score)
        #expect(shortMemory > longMemory)
    }

    @Test func backgroundCPUIsAveragedOverAllWatchedTime() throws {
        let watches = [digest(minutes: 5, id: 2), digest(minutes: 95, background: [("Spiky", 40)], daysAgo: 0.1, id: 1)]
        // Five minutes of the last session and five of the one before.
        let averages = HealthEngine.backgroundAverages(WatchPicture(watches, enoughMinutes: 10, withinDays: 3))
        #expect(averages.map(\.name) == ["Spiky"])
        #expect(abs((averages.first?.cpu ?? 0) - 20) < 0.01)
    }

    @Test func somethingSuspiciousCapsTheScore() throws {
        let finding = WatchFinding(kind: .scriptLaunchItem, severity: .attention, title: "Background item runs a script: x", evidence: "",
                                   advice: "", subject: "/Users/me/Library/LaunchAgents/x.plist", path: nil)
        let report = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 120, findings: [finding])])
        let advice = try #require(report.advice.first)
        #expect(advice.id == "security.suspicious" && advice.impact == .high && advice.actions == [.openWatchSession(7)])
        #expect((report.hp ?? 100) <= 50)
    }

    @Test func batteryAndBackgroundItemsAreJudged() throws {
        let items = (0..<9).map { index in
            LaunchItem(plistPath: "/Library/LaunchAgents/v\(index).plist", label: "v\(index)", program: "/Applications/V.app/v",
                       scope: .globalAgent, runAtLoad: true, keepAlive: false, programExists: index != 0)
        }
        let report = try evaluate(snapshot(battery: 0.72), scans: [scan()], watches: [digest(minutes: 120)], items: items)
        let ids = Set(report.advice.map(\.id))
        #expect(ids.isSuperset(of: ["battery.health", "background.orphaned", "background.many"]))
        #expect(report.areas.first { $0.kind == .battery }?.score.map { $0 < 75 } == true)
    }

    @Test func staleScansAreRefreshedAndTheCatalogIsComplete() throws {
        let report = try evaluate(snapshot(), scans: [scan(daysAgo: 40)], watches: [digest(minutes: 120)])
        #expect(report.advice.contains { $0.id == "scan.stale" && $0.title.contains("40 days") })
        #expect(throws: (any Error).self) {
            try ImproveCatalog.load(Data(#"{"version":1,"advice":[],"settings":{}}"#.utf8))
        }
    }

    private func finding(_ kind: WatchFinding.Kind, _ subject: String) -> WatchFinding {
        WatchFinding(kind: kind, severity: .attention, title: subject, evidence: "", advice: "", subject: subject, path: subject)
    }

    @Test func theLastSessionDecidesHoweverShort() throws {
        let updater = "/Library/Updater"
        let bad = digest(minutes: 60, pressured: 60, background: [("Busy", 40)], findings: [finding(.respawnLoop, updater)], daysAgo: 0.2, id: 1)
        let before = try evaluate(snapshot(), scans: [scan()], watches: [bad])
        #expect(Set(before.advice.map(\.id)).isSuperset(of: ["cpu.respawn", "cpu.background", "memory.pressure"]))
        #expect(before.earlier.isEmpty)

        // One clean minute: the crash loop leaves the list, but is kept in sight. One minute
        // says little about averages, so the session before still fills up the numbers.
        let brief = try evaluate(snapshot(), scans: [scan()], watches: [bad, digest(minutes: 1, id: 2)])
        #expect(!brief.advice.contains { $0.id == "cpu.respawn" })
        #expect(brief.earlier.map(\.adviceID) == ["cpu.respawn"] && brief.earlier[0].sessionID == 1 && brief.earlier[0].cleanMinutes == 1)
        #expect(brief.advice.contains { $0.id == "memory.pressure" })
        #expect((brief.hp ?? 0) >= (before.hp ?? 100))

        // Ten clean minutes are a picture of their own: nothing old counts.
        let clean = try evaluate(snapshot(), scans: [scan()], watches: [bad, digest(minutes: 10, id: 2)])
        #expect(clean.advice.isEmpty && clean.earlier.map(\.adviceID) == ["cpu.respawn"])
        // After half an hour it is forgotten; and at once when the program is gone.
        #expect(try evaluate(snapshot(), scans: [scan()], watches: [bad, digest(minutes: 30, id: 2)]).earlier.isEmpty)
        #expect(try evaluate(snapshot(), scans: [scan()], watches: [bad, digest(minutes: 10, id: 2)], gone: [updater]).earlier.isEmpty)
        // It comes back with the session that sees it again.
        let again = digest(minutes: 2, findings: [finding(.respawnLoop, updater)], id: 3)
        let back = try evaluate(snapshot(), scans: [scan()], watches: [bad, digest(minutes: 10, daysAgo: 0.1, id: 2), again])
        #expect(back.advice.contains { $0.id == "cpu.respawn" } && back.earlier.isEmpty)
    }

    @Test func somethingSuspiciousStopsCountingOnceItIsNotSeen() throws {
        let program = "/private/tmp/x/tool"
        let flagged = digest(minutes: 12, findings: [finding(.unusualLocation, program)], daysAgo: 0.1, id: 1)
        let seen = try evaluate(snapshot(), scans: [scan()], watches: [flagged])
        #expect(seen.advice.first?.id == "security.suspicious" && (seen.hp ?? 100) <= 50)

        let next = [flagged, digest(minutes: 1, id: 2)]
        let after = try evaluate(snapshot(), scans: [scan()], watches: next)
        #expect(!after.advice.contains { $0.id == "security.suspicious" } && (after.hp ?? 0) > 80)
        #expect(after.earlier.map(\.isSuspicious) == [true])
        #expect(after.areas.first { $0.kind == .background }?.note.contains("not seen since") == true)
        // Not in the last session, but running this very moment: open.
        let running = try evaluate(snapshot(), scans: [scan()], watches: next, running: [program])
        #expect(running.advice.first?.id == "security.suspicious" && running.earlier.isEmpty)
        #expect(running.advice.first?.basis.contains("right now") == true)
        // Forgotten after three clean hours, or a week.
        #expect(try evaluate(snapshot(), scans: [scan()], watches: [flagged, digest(minutes: 180, id: 2)]).earlier.isEmpty)
        let old = digest(minutes: 12, findings: [finding(.unusualLocation, program)], daysAgo: 8, id: 1)
        #expect(try evaluate(snapshot(), scans: [scan()], watches: [old, digest(minutes: 1, id: 2)]).earlier.isEmpty)
        // An app counts as running through any program inside it.
        var app = finding(.unverified, "/private/tmp/B.app")
        app.path = "/private/tmp/B.app/Contents/MacOS/B"
        let inApp = [digest(minutes: 12, findings: [app], daysAgo: 0.1, id: 1), digest(minutes: 5, id: 2)]
        #expect(try evaluate(snapshot(), scans: [scan()], watches: inApp, running: ["/private/tmp/B.app/Contents/MacOS/helper"]).earlier.isEmpty)
    }

    @Test func aShortSessionIsFilledUpFromTheOnesBefore() throws {
        func picture(_ watches: [WatchDigest]) -> [Double] {
            WatchPicture(watches, enoughMinutes: 10, withinDays: 3).parts.map { ($0.share * 100).rounded() / 100 }
        }
        #expect(picture([digest(minutes: 3), digest(minutes: 14, daysAgo: 0.1), digest(minutes: 60, daysAgo: 0.2)]) == [1, 0.5])
        #expect(picture([digest(minutes: 3), digest(minutes: 2, daysAgo: 0.1), digest(minutes: 60, daysAgo: 0.2)]) == [1, 1, 0.08])
        #expect(picture([digest(minutes: 12), digest(minutes: 60, daysAgo: 0.1)]) == [1])
        // Days apart are not one picture, and an old session is still the last one.
        #expect(picture([digest(minutes: 3), digest(minutes: 60, daysAgo: 5)]) == [1])
        #expect(picture([digest(minutes: 60, daysAgo: 20)]) == [1])
        #expect(picture([]) == [])
    }

    @Test func aRunningSessionCountsAsTheLastOne() throws {
        let report = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 60, daysAgo: 1, id: 1), digest(minutes: 4, id: 2, running: true)])
        #expect(report.data.watchIsRunning && report.data.lastWatchMinutes == 4 && !report.data.watchIsStale)
    }

    @Test func adviceAboutRemovedAppsAndProgramsIsDropped() throws {
        let watch = digest(minutes: 120, background: [("Gone", 30)], findings: [finding(.hiddenProgram, "/Users/me/.x/agent")])
        let here = try evaluate(snapshot(), scans: [scan()], watches: [watch])
        #expect(Set(here.advice.map(\.id)).isSuperset(of: ["cpu.background", "security.suspicious"]))
        let gone = try evaluate(snapshot(), scans: [scan()], watches: [watch], gone: ["/Applications/Gone.app", "/Users/me/.x/agent"])
        #expect(gone.advice.isEmpty && (gone.hp ?? 0) > 80)
    }

    @Test func batteryDrainCountsOnlyTimeOnBattery() throws {
        // 30 minutes on battery losing 6%, then charging back up.
        let levels: [Int?] = (0..<30).map { 80 - $0 / 5 } + (0..<30).map { 74 + $0 / 3 }
        let drain = digest(minutes: 60, battery: levels, onBattery: Array(repeating: true, count: 30) + Array(repeating: false, count: 30))
        #expect(drain.batteryMinutes == 30)
        #expect(abs((drain.batteryDropPerHour ?? 0) - 10) < 0.5)
        // Too short to mean anything.
        #expect(digest(minutes: 10, battery: Array(repeating: 50, count: 10), onBattery: Array(repeating: true, count: 10)).batteryDropPerHour == nil)
    }

    @Test func aHardSessionIsShownWithHowTheMacTookItWithoutCostingPoints() throws {
        func game(thermal: [Int], cpu: Double = 0.21, daysAgo: Double = 0.2) -> WatchDigest {
            var digest = digest(minutes: 55, daysAgo: daysAgo, id: 5)
            digest.averageCPU = cpu
            digest.peakCPU = 0.69
            digest.averageGPU = 0.74
            digest.peakGPU = 0.99
            digest.averageMemory = 0.59
            digest.peakMemory = 0.68
            digest.topApp = "Game"
            digest.topAppShare = 0.71
            digest.warmMinutes = thermal.filter { $0 == 1 }.count
            digest.thermalMinutes = thermal.filter { $0 >= 2 }.count
            return digest
        }
        // An idle session came after it: the verdict is about now, but the game is not forgotten.
        let report = try evaluate(snapshot(), scans: [scan()], watches: [game(thermal: []), digest(minutes: 12, id: 6)])
        let hard = try #require(report.hardest)
        #expect(hard.sessionID == 5 && hard.outcome == .coped && hard.verdict.contains("coped"))
        #expect(hard.load.contains("Mostly Game (71%") && hard.load.contains("GPU 74%") && hard.load.contains("69% at most"))
        #expect(report.hp == (try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 12, id: 6)])).hp)

        #expect(try evaluate(snapshot(), watches: [game(thermal: [1, 1])]).hardest?.outcome == .warm)
        let hot = try #require(try evaluate(snapshot(), watches: [game(thermal: [1, 2, 2])]).hardest)
        #expect(hot.outcome == .hot && hot.verdict.contains("2 minutes"))
        // Nothing demanding, or too long ago: nothing to tell.
        #expect(try evaluate(snapshot(), watches: [digest(minutes: 30)]).hardest == nil)
        #expect(try evaluate(snapshot(), watches: [game(thermal: [], daysAgo: 9)]).hardest == nil)
        // The notes next to the scores say what was seen, not only that nothing went wrong.
        let areas = try evaluate(snapshot(), scans: [scan()], watches: [game(thermal: [])]).areas
        #expect(areas.first { $0.kind == .cpu }?.note.contains("69% at most") == true)
        #expect(areas.first { $0.kind == .memory }?.note.contains("68% at most") == true)
    }

    @Test func aLittlePressureIsNotCalledNone() throws {
        let note = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 300, pressured: 1)]).areas.first { $0.kind == .memory }?.note
        #expect(note?.hasPrefix("Low on free memory") == true)
    }

    /// The kernel's warning level can last a whole session on a Mac that feels fine; alone it must not sink the score.
    @Test func warningAloneKeepsMemoryAboveFailing() throws {
        let report = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 300, pressured: 300)])
        let memory = try #require(report.areas.first { $0.kind == .memory })
        #expect((memory.score ?? 0) >= 55)
        #expect(memory.note.hasPrefix("Low on free memory 100%"))
        #expect(report.advice.first { $0.id == "memory.pressure" }?.impact == .medium)
        let critical = try evaluate(snapshot(), scans: [scan()], watches: [digest(minutes: 300, pressured: 300, critical: 90)])
        #expect((critical.areas.first { $0.kind == .memory }?.score ?? 100) <= 20)
        #expect(critical.advice.first { $0.id == "memory.pressure" }?.impact == .high)
    }

    @Test func macOSHardAtWorkIsAdvisedAbout() throws {
        var watch = digest(minutes: 4)
        watch.systemBusy = [.init(name: "mediaanalysisd", cpu: 210, why: "macOS is analysing photos.")]
        let advice = try #require(try evaluate(snapshot(), scans: [scan()], watches: [watch]).advice.first { $0.id == "cpu.system" })
        #expect(advice.title == "macOS was busy: mediaanalysisd (2.1 cores)" && advice.steps == ["macOS is analysing photos."])
        #expect(advice.impact == .medium && advice.actions.contains(.openWatchSession(7)))
    }

    @Test func aMacAtItsLimitLosesPointsEvenWithoutBackgroundWork() throws {
        func score(_ kind: HealthArea.Kind, _ change: (inout WatchDigest) -> Void, swap: UInt64 = 0) throws -> Int {
            var watch = digest(minutes: 30)
            change(&watch)
            var machine = snapshot()
            machine.swapUsed = swap
            return try #require(try evaluate(machine, scans: [scan()], watches: [watch]).areas.first { $0.kind == kind }?.score)
        }
        #expect(try score(.cpu, { _ in }) == 100)
        #expect(try score(.cpu, { $0.saturatedMinutes = 15 }) == 70)
        #expect(try score(.cpu, { $0.warmMinutes = 30 }) == 85)
        #expect(try score(.memory, { _ in }) == 100)
        #expect(try score(.memory, { $0.averageMemory = 0.93 }) == 90)
        #expect(try score(.memory, { _ in }, swap: 10 << 30) == 90)
        // A little swap is how macOS works.
        #expect(try score(.memory, { _ in }, swap: 2 << 30) == 100)
    }

    @Test func freshnessOfTheEvidenceIsReported() throws {
        let fresh = try evaluate(snapshot(), scans: [scan(daysAgo: 1)], watches: [digest(minutes: 10)])
        #expect(!fresh.data.scanIsStale && !fresh.data.watchIsStale && fresh.data.lastWatchMinutes == 10 && fresh.confidence == .high)
        let short = try evaluate(snapshot(), scans: [scan(daysAgo: 1)], watches: [digest(minutes: 4)])
        #expect(short.confidence == .medium && short.advice.map(\.id) == ["watch.more"])
        let old = try evaluate(snapshot(), scans: [scan(daysAgo: 9)], watches: [digest(minutes: 90, daysAgo: 9)])
        #expect(old.data.scanIsStale && old.data.watchIsStale && old.confidence != .high)
        #expect(Set(old.advice.map(\.id)).isSuperset(of: ["scan.stale", "watch.stale"]))
    }

    @Test func aQuietScanCountsButSaysSo() throws {
        var quiet = scan(daysAgo: 0.1)
        quiet.quiet = true
        let report = try evaluate(snapshot(), scans: [quiet, scan(daysAgo: 1)], watches: [digest(minutes: 20)])
        #expect(report.data.scanWasQuiet && !report.data.scanIsStale && report.data.lastScan == quiet.date)
        #expect(report.advice.map(\.id) == ["scan.quiet"] && report.advice[0].actions == [.scanFully])
        #expect(report.confidence == .medium)
        #expect(try !evaluate(snapshot(), scans: [scan(), quiet], watches: [digest(minutes: 20)]).data.scanWasQuiet)

        // Compared only with its own kind; old files without the mark are full scans.
        var earlier = quiet
        earlier.date = now.addingTimeInterval(-2 * 86_400)
        #expect(ScanChanges.between(quiet, and: [scan(daysAgo: 1), earlier])?.since == earlier.date)
        #expect(ScanChanges.between(scan(daysAgo: 0), and: [earlier]) == nil)
    }

    @Test func theLogSaysWhatChanged() throws {
        let fixture = try Fixture()
        let log = HealthLog(path: fixture.path("x/health.json"))
        func report(_ hp: Int, _ ids: [String]) -> HealthReport {
            HealthReport(hp: hp, confidence: .high, areas: [], advice: ids.map {
                Advice(id: $0, impact: .low, area: .cpu, title: "T " + $0, detail: "", steps: [], actions: [], basis: "")
            }, basis: "")
        }
        #expect(log.record(report(50, ["cpu.respawn", "watch.none"]), now: now - 2 * 86_400).since == nil)
        let changes = log.record(report(72, ["memory.leak", "watch.more"]), now: now)
        #expect(changes.hpDelta == 22 && changes.new == ["memory.leak"] && changes.solved == ["T cpu.respawn"])
        // What is merely out of sight is not called solved.
        var hidden = report(72, [])
        hidden.earlier = [EarlierItem(id: "x", adviceID: "cpu.respawn", title: "x", seen: now, sessionID: 1, cleanMinutes: 1, isSuspicious: false)]
        #expect(!log.record(hidden, now: now + 60).solved.contains("T cpu.respawn"))
        // Again within the hour: same comparison, one entry.
        #expect(log.record(report(72, ["memory.leak"]), now: now + 600).hpDelta == 22)
        #expect(log.load().count == 2)
        #expect(HealthMood(hp: 85) == .great && HealthMood(hp: 39) == .sick && HealthMood(hp: nil) == .unknown)
    }

    @Test func settingsAreReadOrLeftToTheUser() throws {
        let fixture = try Fixture()
        func write(_ name: String, _ value: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: URL(fileURLWithPath: fixture.path(name)))
        }
        try write("com.apple.SoftwareUpdate.plist", [
            "ConfigDataInstall": true, "CriticalUpdateInstall": false,
            "RecommendedUpdates": [["Display Name": "Safari", "Identifier": "Safari27"], ["Display Name": "macOS 27", "Identifier": "MSU_UPDATE_x_major"]],
        ])
        try write("com.apple.PowerManagement.plist", ["Battery Power": ["Display Sleep Timer": 5, "Wake On LAN": 0]])
        let probe = SettingsProbe.live(preferences: fixture.root)
        #expect(probe.automaticSecurityUpdates == false && probe.pendingUpdates == ["Safari"] && probe.automaticLogin == nil)

        let catalog = try ImproveCatalog.bundled()
        func items(_ done: [String: Date] = [:], battery: Double? = 0.9) -> [String: CheckItem.Status] {
            let items = Checkup.evaluate(catalog.checkup, probe: probe, snapshot: snapshot(battery: battery), done: done, now: now)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.status) })
        }
        #expect(items()["updates.security"] == .fix("Off") && items()["updates.pending"] == .fix("Waiting: Safari"))
        #expect(items()["battery.display"] == .good("After 5 minutes") && items()["battery.network"] == .good("Not on battery"))
        // Unreadable: the user ticks it off, and is asked again after a while.
        #expect(items()["security.login"] == .open && items()["security.firewall"] == .open)
        #expect(items(["security.firewall": now - 86_400])["security.firewall"] == .done(now - 86_400))
        #expect(items(["security.firewall": now - 100 * 86_400])["security.firewall"] == .open)
        #expect(items(battery: nil).keys.allSatisfy { !$0.hasPrefix("battery.") })
        // Every probe named in the catalog exists.
        #expect(catalog.checkup.compactMap(\.probe).allSatisfy(Checkup.probes.contains))
    }

    @Test func theMonsterHasSomethingToSayAboutEverything() throws {
        let catalog = try ImproveCatalog.bundled()
        for mood in HealthMood.allCases { #expect(!catalog.voice.line(mood: mood, day: now).isEmpty) }
        for id in HealthEngine.adviceIDs { #expect(catalog.voice.asks[id]?.isEmpty == false, "\(id)") }
        #expect(catalog.voice.line(mood: .great, day: now) == catalog.voice.line(mood: .great, day: now + 60))
    }

    @Test func noAdviceTextKeepsAPlaceholder() throws {
        let items = [LaunchItem(plistPath: "/Library/LaunchAgents/v.plist", label: "v", program: "/x/v", scope: .globalAgent, runAtLoad: true,
                                keepAlive: false, programExists: false, modified: now)]
        let leftover = DiskFinding(path: "/l", title: "l", category: "App leftovers", label: .safe, explanation: "", size: 20_000_000_000, modified: nil,
                                   trashable: true, command: nil, source: .orphan(bundleID: "a.b.c"), owner: "Gone")
        let unused = DiskFinding(path: "/u", title: "Old", category: "Unused apps", label: .attention, explanation: "", size: 1, modified: nil,
                                 trashable: false, command: nil, source: .heuristic("unused-app"))
        var hot = snapshot(freeShare: 0.02, battery: 0.6)
        hot.uptime = 40 * 86_400
        let kinds: [WatchFinding.Kind] = [.memoryGrowth, .respawnLoop, .rosetta, .knownHelper, .unverified]
        var watch = digest(minutes: 120, pressured: 100, background: [("Google Chrome", 40)], findings: kinds.map { finding($0, "/p/\($0.rawValue)") },
                           battery: (0..<120).map { 100 - $0 / 2 }, onBattery: Array(repeating: true, count: 120))
        watch.thermalMinutes = 5
        watch.memoryHogs[0].memory = 5 << 30
        let report = try evaluate(hot, scans: [scan(leftovers: [leftover, unused])], watches: [watch], items: items)
        #expect(report.advice.count >= 15)
        for advice in report.advice {
            let text = ([advice.title, advice.detail, advice.basis] + advice.steps).joined(separator: " ")
            #expect(!text.contains("{") && !text.contains("}"), "\(advice.id): \(text)")
        }
    }

    @Test func scanHistoryKeepsTheNewestSummaries() throws {
        let fixture = try Fixture()
        var history = ScanHistory(path: fixture.path("sub/scans.json"))
        history.limit = 2
        for day in [3.0, 2, 1] { try history.append(scan(daysAgo: day)) }
        let loaded = history.load()
        #expect(loaded.count == 2 && loaded.first.map { now.timeIntervalSince($0.date) < 1.5 * 86_400 } == true)
    }
}

@Suite struct BatteryReadingTests {
    @Test func capacityFromBatteryDataOnMacOS27() {
        // macOS 27 keeps the capacities only inside BatteryData; the top has CycleCount and percentages.
        let top: [String: Any] = ["CycleCount": 573, "MaxCapacity": 100]
        let data: [String: Any] = ["DesignCapacity": 5103, "NominalChargeCapacity": 4483, "AppleRawMaxCapacity": 4350]
        let health = SystemSnapshot.batteryHealth(top: { top[$0] }, data: data)
        #expect(health.map { Int(($0 * 100).rounded()) } == 88)  // what System Settings shows
        #expect(SystemSnapshot.batteryNumber("CycleCount", top: { top[$0] }, data: data) == 573)
    }

    @Test func capacityFromTopOnOlderMacOS() {
        let top: [String: Any] = ["DesignCapacity": 5000, "AppleRawMaxCapacity": 4000]
        #expect(SystemSnapshot.batteryHealth(top: { top[$0] }, data: [:]) == 0.8)
    }

    @Test func unknownWithoutDesignCapacity() {
        let data: [String: Any] = ["NominalChargeCapacity": 4483, "DesignCapacity": 0]
        #expect(SystemSnapshot.batteryHealth(top: { _ in nil }, data: data) == nil)
    }
}
