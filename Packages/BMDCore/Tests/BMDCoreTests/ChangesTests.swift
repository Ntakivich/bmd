import Foundation
import Testing

@testable import BMDCore

@Suite struct ChangesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func summary(hoursAgo: Double, caches: Int64, used: Int64, root: String = "/") -> ScanSummary {
        let finding = DiskFinding(path: "/c", title: "c", category: "Caches", label: .safe, explanation: "", size: caches, modified: nil,
                                  trashable: true, command: nil, source: .rule("c"))
        var summary = ScanSummary(date: now - hoursAgo * 3600, root: root, findings: [finding], scannedBytes: 1)
        summary.volumeUsed = used
        return summary
    }

    @Test func growthIsComparedWithAnEarlierDayNotTheLastMinute() throws {
        let current = summary(hoursAgo: 0, caches: 3_000_000_000, used: 60_000_000_000)
        let history = [
            summary(hoursAgo: 0.1, caches: 3_000_000_000, used: 60_000_000_000), summary(hoursAgo: 48, caches: 1_000_000_000, used: 57_000_000_000),
            summary(hoursAgo: 90, caches: 0, used: 1), summary(hoursAgo: 30, caches: 9, used: 9, root: "/Users/me"),
        ]
        let changes = try #require(ScanChanges.between(current, and: history))
        #expect(changes.since == now - 48 * 3600 && changes.volume == 3_000_000_000)
        #expect(changes.grown.map(\.category) == ["Caches"] && changes.grown.first?.bytes == 2_000_000_000)
        #expect(ScanChanges.between(current, and: []) == nil)
    }

    @Test func summariesFromOlderVersionsStillLoad() throws {
        let fixture = try Fixture()
        // As written before trashBytes and volumeUsed existed.
        try fixture.text("scans.json", """
            [{"date":1799000000,"root":"/","scannedBytes":1,"safeBytes":2,"attentionBytes":3,"leftoverApps":0,"leftoverBytes":0,\
            "unusedApps":[],"duplicateBytes":0,"categories":{},"projectFolders":0}]
            """)
        #expect(ScanHistory(path: fixture.path("scans.json")).load().count == 1)
    }

    @Test func quietScansStayOutOfEverythingMacOSAsksAbout() {
        let home = "/Users/me"
        let quiet = ScanPolicy.standard(root: "/", homePath: home, quiet: true), normal = ScanPolicy.standard(root: "/", homePath: home)
        for path in ["Desktop", "Documents", "Downloads", "Library/Containers", "Library/Group Containers"] {
            #expect(quiet(home + "/" + path, (path as NSString).lastPathComponent), "\(path)")
            #expect(!normal(home + "/" + path, (path as NSString).lastPathComponent), "\(path)")
        }
        #expect(!quiet(home + "/Library/Caches", "Caches") && !quiet(home + "/code", "code"))
    }

    @Test func aSessionIsComparedWithWhatIsUsual() {
        func report(_ id: Int64, cpu: Double, memoryMB: UInt64) -> WatchReport {
            var report = WatchReport(session: SessionRecord(id: id, startedAt: now, endedAt: now, plannedSeconds: nil, activeSeconds: 600))
            var app = AppUsage(id: "/Applications/A.app", name: "A", isApp: true, signing: .identifiedDeveloper(team: "T"))
            app.hasMetrics = true
            app.averageCPU = cpu
            app.averageMemory = memoryMB << 20
            report.apps = [app]
            report.topApps = [app]
            return report
        }
        let digests = (1...3).map { WatchDigest(report: report(Int64($0), cpu: 4, memoryMB: 500)) }
        func hints(cpu: Double, memoryMB: UInt64, _ digests: [WatchDigest]) -> String {
            var current = report(9, cpu: cpu, memoryMB: memoryMB)
            current.compare(with: digests)
            return current.topApps[0].hints.joined(separator: " ")
        }
        #expect(hints(cpu: 20, memoryMB: 500, digests).contains("Busier than usual"))
        #expect(hints(cpu: 4, memoryMB: 1200, digests).contains("More memory than usual"))
        #expect(hints(cpu: 5, memoryMB: 550, digests).isEmpty)
        // Two sessions are not a habit; the session itself is not its own comparison.
        #expect(hints(cpu: 20, memoryMB: 500, Array(digests.prefix(2))).isEmpty)
    }
}
