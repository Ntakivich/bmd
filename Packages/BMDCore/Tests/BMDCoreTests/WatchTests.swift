import Foundation
import Testing

@testable import BMDCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let megabyte: UInt64 = 1 << 20
private let second: UInt64 = 1_000_000_000

/// Builds a process sample at a given moment of a scripted timeline.
private func proc(
    _ pid: Int32, _ path: String, cpu: Double? = 0, memory: UInt64 = 50, parent: Int32 = 1, started: Double = -100,
    switches: UInt64 = 0, translated: Bool = false
) -> ProcessSample {
    ProcessSample(
        pid: pid, parentPID: parent, startTime: t0.timeIntervalSince1970 + started,
        name: (path as NSString).lastPathComponent, path: path, isTranslated: translated,
        cpuTime: cpu.map { UInt64($0 * 1e9) }, residentBytes: cpu == nil ? nil : memory * megabyte,
        threads: cpu == nil ? nil : 4, contextSwitches: cpu == nil ? nil : switches)
}

private func system(busy: UInt64 = 0, idle: UInt64 = 0, front: Int32? = nil, configure: (inout SystemSample) -> Void = { _ in }) -> SystemSample {
    var sample = SystemSample()
    sample.cpuBusyTicks = busy
    sample.cpuIdleTicks = idle
    sample.memoryUsed = 4096 * megabyte
    sample.memoryTotal = 8192 * megabyte
    sample.memoryPressure = 1
    sample.frontmostPID = front
    configure(&sample)
    return sample
}

@Suite struct RecorderTests {
    @Test func cpuIsMeasuredAsDeltaBetweenSamples() {
        var recorder = ActivityRecorder(startedAt: t0)
        let app = "/Applications/Foo.app/Contents/MacOS/Foo"
        // The first sample is only a baseline: CPU used before the session does not count.
        _ = recorder.ingest(time: t0, processes: [proc(1, app, cpu: 500)], system: system())
        _ = recorder.ingest(time: t0 + 5, processes: [proc(1, app, cpu: 502, memory: 80)], system: system())
        _ = recorder.ingest(time: t0 + 10, processes: [proc(1, app, cpu: 503, memory: 120)], system: system())
        let flush = recorder.finish()

        let row = try! #require(flush.processes.first)
        #expect(flush.processes.count == 1)
        #expect(row.cpuNanos == 3 * second)
        #expect(row.samples == 3 && row.memoryMax == 120 * megabyte)
        #expect(row.memorySum == (50 + 80 + 120) * megabyte)
        #expect(row.launches == 0)
        #expect(recorder.activeSeconds == 10)
        #expect(recorder.lastInterval.topName == "Foo")
        #expect(abs(recorder.lastInterval.topLoad - 0.2) < 0.001)
    }

    @Test func bmdItselfIsReportedApartFromTheBusiest() {
        let app = "/Applications/Foo.app/Contents/MacOS/Foo", own = "/Applications/bmd.app/Contents/MacOS/bmd"
        var recorder = ActivityRecorder(startedAt: t0)
        recorder.ownExecutable = own
        _ = recorder.ingest(time: t0, processes: [proc(1, app, cpu: 1), proc(2, own, cpu: 1)], system: system())
        _ = recorder.ingest(time: t0 + 10, processes: [proc(1, app, cpu: 1.5), proc(2, own, cpu: 3)], system: system())
        #expect(recorder.lastInterval.topName == "Foo" && abs(recorder.lastInterval.topLoad - 0.05) < 0.001)
        #expect(abs(recorder.lastInterval.ownLoad - 0.2) < 0.001)
        // Still recorded: the report says what bmd cost.
        #expect(recorder.finish().processes.contains { $0.executable == own && $0.cpuNanos == 2 * second })
        #expect(LiveProcessProbe.runningExecutables().contains(LiveProcessProbe.ownExecutable ?? ""))
    }

    @Test func helpersAreFoundInAnySpelling() throws {
        let catalog = try WatchCatalog.bundled()
        #expect(catalog.helper(matching: "/library/google/GOOGLEUPDATER/x")?.id == "google-updater")
        #expect(catalog.helper(matching: "") == nil && catalog.helper(matching: "Google") == nil)
    }

    @Test func processesOfOneExecutableAreSummed() {
        var recorder = ActivityRecorder(startedAt: t0)
        let helper = "/Applications/Foo.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
        _ = recorder.ingest(time: t0, processes: [proc(1, helper, cpu: 0), proc(2, helper, cpu: 0)], system: system())
        _ = recorder.ingest(
            time: t0 + 5, processes: [proc(1, helper, cpu: 1, memory: 100), proc(2, helper, cpu: 2, memory: 200)],
            system: system())
        let row = recorder.finish().processes[0]
        #expect(row.cpuNanos == 3 * second && row.processesMax == 2 && row.memoryMax == 300 * megabyte)
    }

    @Test func launchesAreCountedAndTheirCPUIncluded() {
        var recorder = ActivityRecorder(startedAt: t0)
        let daemon = "/usr/local/bin/flaky"
        let tool = "/usr/local/bin/tool"
        _ = recorder.ingest(time: t0, processes: [], system: system())
        _ = recorder.ingest(
            time: t0 + 5,
            processes: [proc(10, daemon, cpu: 0.5, started: 2), proc(11, tool, cpu: 0.25, parent: 400, started: 3)],
            system: system())
        // Same pid reused by a later run is a new launch.
        _ = recorder.ingest(time: t0 + 10, processes: [proc(10, daemon, cpu: 0.5, started: 7)], system: system())
        let rows = Dictionary(uniqueKeysWithValues: recorder.finish().processes.map { ($0.executable, $0) })

        #expect(rows[daemon]?.launches == 2 && rows[daemon]?.launchdLaunches == 2)
        #expect(rows[daemon]?.cpuNanos == second)
        #expect(rows[tool]?.launches == 1 && rows[tool]?.launchdLaunches == 0)
    }

    @Test func aLongGapIsTreatedAsSleep() {
        var recorder = ActivityRecorder(startedAt: t0)
        let app = "/Applications/Foo.app/Contents/MacOS/Foo"
        var flush = recorder.ingest(time: t0, processes: [proc(1, app, cpu: 0)], system: system(busy: 0, idle: 0))
        func absorb(_ next: ActivityRecorder.Flush) {
            flush.processes += next.processes
            flush.system += next.system
        }
        absorb(recorder.ingest(time: t0 + 5, processes: [proc(1, app, cpu: 1)], system: system(busy: 50, idle: 50)))
        // The Mac slept for an hour. Whatever happened across the gap is not attributed.
        absorb(recorder.ingest(
            time: t0 + 3605, processes: [proc(1, app, cpu: 40), proc(2, "/bin/new", cpu: 9, started: 3000)],
            system: system(busy: 9000, idle: 100)))
        absorb(recorder.ingest(time: t0 + 3610, processes: [proc(1, app, cpu: 41)], system: system(busy: 9010, idle: 190)))
        absorb(recorder.finish())

        #expect(recorder.activeSeconds == 10)
        #expect(flush.processes.filter { $0.executable == app }.reduce(0) { $0 + $1.cpuNanos } == 2 * second)
        #expect(flush.processes.allSatisfy { $0.launches == 0 })
        #expect(flush.system.reduce(0) { $0 + $1.activeSeconds } == 10)
    }

    @Test func minutesAreFlushedAsTheyComplete() {
        var recorder = ActivityRecorder(startedAt: t0)
        let app = "/Applications/Foo.app/Contents/MacOS/Foo"
        var flushed: [ProcessMinute] = []
        var systemMinutes: [SystemMinute] = []
        for step in 0...30 {
            let flush = recorder.ingest(
                time: t0 + Double(step) * 5, processes: [proc(1, app, cpu: Double(step))],
                system: system(busy: UInt64(step) * 25, idle: UInt64(step) * 75))
            flushed += flush.processes
            systemMinutes += flush.system
        }
        #expect(flushed.map(\.minute) == [0, 1])
        let last = recorder.finish()
        #expect(last.processes.map(\.minute) == [2])
        systemMinutes += last.system

        #expect(systemMinutes.map(\.minute) == [0, 1, 2])
        #expect(systemMinutes.reduce(0) { $0 + $1.activeSeconds } == 150)
        let load = systemMinutes[1].cpuBusySum / systemMinutes[1].activeSeconds
        #expect(abs(load - 0.25) < 0.001)
        #expect(flushed[0].cpuNanos + flushed[1].cpuNanos + last.processes[0].cpuNanos == 30 * second)
    }

    @Test func networkBatteryAndFrontmostAreTracked() {
        var recorder = ActivityRecorder(startedAt: t0)
        let app = "/Applications/Foo.app/Contents/MacOS/Foo"
        func sample(_ received: UInt64, _ sent: UInt64, battery: Int) -> SystemSample {
            system(front: 1) {
                $0.networkIn = received
                $0.networkOut = sent
                $0.batteryLevel = battery
                $0.onBattery = true
                $0.thermalState = battery < 80 ? 2 : 0
            }
        }
        _ = recorder.ingest(time: t0, processes: [proc(1, app)], system: sample(1000, 500, battery: 90))
        _ = recorder.ingest(time: t0 + 5, processes: [proc(1, app)], system: sample(4000, 700, battery: 89))
        // An interface restart resets the counters; that must not count as traffic or underflow.
        _ = recorder.ingest(time: t0 + 10, processes: [proc(1, app)], system: sample(100, 50, battery: 79))
        let flush = recorder.finish()
        let minute = flush.system[0]
        #expect(minute.networkIn == 3000 && minute.networkOut == 200)
        #expect(minute.batteryLevel == 79 && minute.batterySamples == 3 && minute.thermalMax == 2)
        #expect(flush.processes[0].frontSamples == 3)
    }

    @Test func wrappedByteCountersStillCount() {
        // Counters arrive cut to 32 bits: just under 4 GB, then small again, is ordinary traffic.
        #expect(ActivityRecorder.counterDelta(from: 4_294_960_000, to: 5_000) == 12_296)
        #expect(ActivityRecorder.counterDelta(from: 1000, to: 4000) == 3000)
        #expect(ActivityRecorder.counterDelta(from: 3_000_000_000, to: 100) == 0, "an interface restarting is not traffic")
        #expect(Format.bytes(300) == "300 B" && Format.bytes(40_000) == "39 KB" && Format.bytes(3 << 20) == "3 MB")
    }

    @Test func idleSmallProcessesAreNotStored() {
        var recorder = ActivityRecorder(startedAt: t0)
        _ = recorder.ingest(time: t0, processes: [proc(1, "/usr/libexec/tiny", cpu: 0, memory: 3)], system: system())
        _ = recorder.ingest(time: t0 + 5, processes: [proc(1, "/usr/libexec/tiny", cpu: 0.001, memory: 3)], system: system())
        let flush = recorder.finish()
        #expect(flush.processes.isEmpty)
        #expect(flush.system.count == 1)
    }

    @Test func executablesAreAttributedToApps() {
        var recorder = ActivityRecorder(startedAt: t0)
        let flush = recorder.ingest(
            time: t0,
            processes: [
                proc(10, "/Applications/Editor.app/Contents/MacOS/Editor", parent: 1),
                proc(11, "/Applications/Editor.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", parent: 10),
                proc(12, "/bin/zsh", parent: 11),
                proc(13, "/opt/homebrew/bin/node", parent: 12, translated: true),
                proc(20, "/usr/sbin/daemon", cpu: nil, parent: 1),
                ProcessSample(pid: 21, parentPID: 1, name: "kernelthing"),
            ],
            system: system())
        let infos = Dictionary(uniqueKeysWithValues: flush.newExecutables.map { ($0.key, $0) })
        #expect(infos["/Applications/Editor.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"]?.appPath == "/Applications/Editor.app")
        #expect(infos["/opt/homebrew/bin/node"]?.appPath == "/Applications/Editor.app")
        #expect(infos["/opt/homebrew/bin/node"]?.isTranslated == true)
        #expect(infos["/usr/sbin/daemon"]?.appPath == nil && infos["/usr/sbin/daemon"]?.hasMetrics == false)
        #expect(infos["name:kernelthing"]?.name == "kernelthing")
        #expect(infos["/bin/zsh"]?.appName == "Editor")
        // Announced once only.
        #expect(recorder.ingest(time: t0 + 5, processes: [proc(12, "/bin/zsh", parent: 11)], system: system()).newExecutables.isEmpty)
    }
}

@Suite struct StoreTests {
    private func flush(minute: Int, cpu: UInt64) -> ActivityRecorder.Flush {
        var flush = ActivityRecorder.Flush()
        flush.newExecutables = [ExecutableInfo(key: "/bin/a", name: "a", appPath: "/Applications/A.app", isTranslated: true, hasMetrics: true)]
        flush.processes = [ProcessMinute(
            executable: "/bin/a", minute: minute, cpuNanos: cpu, memorySum: 300, memoryMax: 200, samples: 2,
            contextSwitches: 7, launches: 1, launchdLaunches: 1, processesMax: 3, frontSamples: 2)]
        flush.system = [SystemMinute(
            minute: minute, activeSeconds: 55, cpuBusySum: 11, cpuBusyMax: 0.9, memorySum: 800, memoryMax: 500,
            memoryTotal: 1000, pressureMax: 2, networkIn: 10, networkOut: 20, batteryLevel: 77, batterySamples: 3,
            thermalMax: 1, samples: 12)]
        return flush
    }

    @Test func sessionRoundTrips() throws {
        let store = try WatchStore(path: ":memory:")
        let id = try store.createSession(startedAt: t0, plannedSeconds: 600)
        try store.write(flush(minute: 0, cpu: 5), session: id, activeSeconds: 55)
        try store.write(flush(minute: 1, cpu: 6), session: id, activeSeconds: 110)
        try store.setSigning(.identifiedDeveloper(team: "TEAM123456"), executable: "/bin/a", session: id)
        try store.endSession(id, endedAt: t0 + 120, activeSeconds: 110)

        let data = try #require(try store.load(session: id))
        #expect(data.record == SessionRecord(id: id, startedAt: t0, endedAt: t0 + 120, plannedSeconds: 600, activeSeconds: 110))
        #expect(data.executables == [ExecutableInfo(
            key: "/bin/a", name: "a", appPath: "/Applications/A.app", signing: .identifiedDeveloper(team: "TEAM123456"),
            isTranslated: true, hasMetrics: true)])
        #expect(data.processMinutes == [flush(minute: 0, cpu: 5).processes[0], flush(minute: 1, cpu: 6).processes[0]])
        #expect(data.systemMinutes == [flush(minute: 0, cpu: 0).system[0], flush(minute: 1, cpu: 0).system[0]])
        #expect(try store.load(session: 999) == nil)
    }

    @Test func rewritingAMinuteAddsUp() throws {
        let store = try WatchStore(path: ":memory:")
        let id = try store.createSession(startedAt: t0, plannedSeconds: nil)
        try store.write(flush(minute: 3, cpu: 5), session: id, activeSeconds: 1)
        try store.write(flush(minute: 3, cpu: 6), session: id, activeSeconds: 2)
        let data = try #require(try store.load(session: id))
        #expect(data.processMinutes.count == 1 && data.systemMinutes.count == 1)
        let row = data.processMinutes[0]
        #expect(row.cpuNanos == 11 && row.samples == 4 && row.memoryMax == 200 && row.launches == 2 && row.processesMax == 3)
        #expect(data.systemMinutes[0].activeSeconds == 110 && data.systemMinutes[0].networkOut == 40)
    }

    @Test func graphicsLoadIsStoredAndAddsUp() throws {
        let store = try WatchStore(path: ":memory:")
        let id = try store.createSession(startedAt: t0, plannedSeconds: nil)
        var minute = SystemMinute(minute: 0)
        minute.gpuSum = 1.5
        minute.gpuMax = 0.9
        minute.gpuSamples = 3
        try store.write(ActivityRecorder.Flush(system: [minute]), session: id, activeSeconds: 10)
        try store.write(ActivityRecorder.Flush(system: [minute]), session: id, activeSeconds: 20)
        let stored = try #require(try store.load(session: id)?.systemMinutes.first)
        #expect(stored.gpuSum == 3 && stored.gpuMax == 0.9 && stored.gpuSamples == 6)
    }

    @Test func sessionsOfAnEarlierVersionStayReadable() throws {
        let path = NSTemporaryDirectory() + "bmd-migration-\(UUID().uuidString).sqlite"
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        do {
            // The layout of version 0.1.0.
            let old = try Database(path: path)
            try old.execute("""
                CREATE TABLE session (id INTEGER PRIMARY KEY AUTOINCREMENT, started REAL NOT NULL, ended REAL, planned REAL, active REAL NOT NULL DEFAULT 0);
                CREATE TABLE executable (session_id INTEGER NOT NULL, key TEXT NOT NULL, name TEXT NOT NULL, app_path TEXT, signing TEXT NOT NULL,
                    translated INTEGER NOT NULL, has_metrics INTEGER NOT NULL, last_minute INTEGER NOT NULL DEFAULT 0,
                    launchd_child INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (session_id, key)) WITHOUT ROWID;
                CREATE TABLE process_minute (session_id INTEGER NOT NULL, minute INTEGER NOT NULL, executable TEXT NOT NULL, cpu_ns INTEGER NOT NULL,
                    memory_sum INTEGER NOT NULL, memory_max INTEGER NOT NULL, samples INTEGER NOT NULL, context_switches INTEGER NOT NULL,
                    launches INTEGER NOT NULL, launchd_launches INTEGER NOT NULL, processes_max INTEGER NOT NULL, front_samples INTEGER NOT NULL,
                    PRIMARY KEY (session_id, minute, executable)) WITHOUT ROWID;
                CREATE TABLE system_minute (session_id INTEGER NOT NULL, minute INTEGER NOT NULL, active REAL NOT NULL, cpu_sum REAL NOT NULL,
                    cpu_max REAL NOT NULL, memory_sum INTEGER NOT NULL, memory_max INTEGER NOT NULL, memory_total INTEGER NOT NULL,
                    pressure_max INTEGER NOT NULL, net_in INTEGER NOT NULL, net_out INTEGER NOT NULL, battery INTEGER,
                    battery_samples INTEGER NOT NULL, thermal_max INTEGER NOT NULL, samples INTEGER NOT NULL,
                    PRIMARY KEY (session_id, minute)) WITHOUT ROWID;
                INSERT INTO session (started, ended, active) VALUES (1800000000, 1800000060, 60);
                INSERT INTO system_minute VALUES (1, 0, 60, 30, 0.9, 100, 60, 200, 1, 5, 6, 80, 12, 0, 12);
                PRAGMA user_version = 3;
                """)
        }
        let store = try WatchStore(path: path)
        let minute = try #require(try store.load(session: 1)?.systemMinutes.first)
        #expect(minute.cpuBusyMax == 0.9 && minute.samples == 12 && minute.gpuSamples == 0)
        // And it still takes new ones; opening it again changes nothing.
        let next = try store.createSession(startedAt: t0, plannedSeconds: nil)
        try store.write(ActivityRecorder.Flush(system: [SystemMinute(minute: 0)]), session: next, activeSeconds: 1)
        #expect(try WatchStore(path: path).sessions().count == 2)
    }

    @Test func sessionsAreListedPurgedAndRecovered() throws {
        let store = try WatchStore(path: ":memory:")
        let old = try store.createSession(startedAt: t0 - 40 * 86_400, plannedSeconds: nil)
        try store.write(flush(minute: 0, cpu: 1), session: old, activeSeconds: 1)
        try store.endSession(old, endedAt: t0 - 40 * 86_400 + 60, activeSeconds: 60)
        let crashed = try store.createSession(startedAt: t0, plannedSeconds: nil)
        try store.write(flush(minute: 4, cpu: 1), session: crashed, activeSeconds: 1)

        #expect(try store.sessions().map(\.id) == [crashed, old])
        try store.closeInterruptedSessions()
        #expect(try store.sessions().first?.endedAt == t0 + 300)

        try store.purgeSessions(olderThan: t0 - 30 * 86_400)
        #expect(try store.sessions().map(\.id) == [crashed])
        #expect(try store.load(session: old) == nil)

        try store.deleteSession(crashed)
        #expect(try store.sessions().isEmpty)
    }

    @Test func storePersistsOnDisk() throws {
        let fixture = try Fixture()
        let path = fixture.path("watch.sqlite")
        var id: Int64 = 0
        do {
            let store = try WatchStore(path: path)
            id = try store.createSession(startedAt: t0, plannedSeconds: nil)
            try store.write(flush(minute: 0, cpu: 9), session: id, activeSeconds: 5)
        }
        let reopened = try WatchStore(path: path)
        #expect(try reopened.load(session: id)?.processMinutes.first?.cpuNanos == 9)
    }

    @Test func signingStatusEncoding() {
        for status: SigningStatus in [.apple, .appStore(team: "A1"), .appStore(team: nil), .identifiedDeveloper(team: "B2"), .adHoc, .unsigned, .unknown] {
            #expect(WatchStore.decode(WatchStore.encode(status)) == status)
        }
        #expect(WatchStore.decode("garbage") == .unknown)
    }
}

/// Scripted probes for driving a session without the real system.
private final class ScriptedProbe: ProcessProbe, SystemProbe, SignatureProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var step = 0
    func advance() { lock.withLock { step += 1 } }

    func processes() -> [ProcessSample] {
        let step = lock.withLock { self.step }
        return [proc(1, "/Applications/Foo.app/Contents/MacOS/Foo", cpu: Double(step) * 2.5, memory: 100)]
    }
    func sample() -> SystemSample {
        let step = UInt64(lock.withLock { self.step })
        return system(busy: step * 100, idle: step * 300)
    }
    func status(ofExecutableAt path: String) -> SigningStatus { .appStore(team: "TEAM000001") }
}

@Suite struct SessionTests {
    @Test func sessionRecordsUntilPlannedTimeThenStops() async throws {
        let store = try WatchStore(path: ":memory:")
        let probe = ScriptedProbe()
        let session = WatchSession(
            store: store, configuration: .init(plannedSeconds: 120), processProbe: probe, systemProbe: probe,
            signatureProbe: probe)
        // Drive the clock by hand; the internal timer is not started.
        var recorderStarted = false
        var delay: TimeInterval? = 0
        var time = t0
        let id = try await session.startForTesting(at: t0)
        while delay != nil {
            delay = await session.tick(at: time)
            recorderStarted = true
            probe.advance()
            time += 5
        }
        #expect(recorderStarted)
        await session.stop(at: time)

        let data = try #require(try store.load(session: id))
        #expect(data.record.activeSeconds == 120)
        #expect(data.record.endedAt != nil)
        #expect(data.processMinutes.reduce(0) { $0 + $1.cpuNanos } == 60 * second)
        #expect(data.executables.first?.signing == .appStore(team: "TEAM000001"))
        #expect(await session.isRunning == false)
        // Ticking a finished session does nothing.
        #expect(await session.tick(at: time) == nil)
    }
}

@Suite struct ReportTests {
    private func catalog() throws -> WatchCatalog { try WatchCatalog.bundled() }

    /// Runs a scripted timeline through the recorder and builds its report.
    private func report(
        minutes: Int, launchItems: [LaunchItem] = [], signing: [String: SigningStatus] = [:],
        own: String? = nil, lastMinutes: Int? = nil,
        _ script: (_ step: Int, _ seconds: Double) -> (processes: [ProcessSample], system: SystemSample)
    ) throws -> WatchReport {
        var recorder = ActivityRecorder(startedAt: t0)
        var processes: [ProcessMinute] = []
        var systemMinutes: [SystemMinute] = []
        var executables: [ExecutableInfo] = []
        func absorb(_ flush: ActivityRecorder.Flush) {
            processes += flush.processes
            systemMinutes += flush.system
            executables += flush.newExecutables.map { info in
                var info = info
                info.signing = signing[info.key] ?? .identifiedDeveloper(team: "TEAM000001")
                return info
            }
        }
        let steps = minutes * 12
        for step in 0...steps {
            let seconds = Double(step) * 5
            let sample = script(step, seconds)
            absorb(recorder.ingest(time: t0 + seconds, processes: sample.processes, system: sample.system))
        }
        absorb(recorder.finish())
        // As the store records it: the last minute each program was seen running.
        for index in executables.indices { executables[index].lastSeenMinute = minutes }
        let record = SessionRecord(
            id: 1, startedAt: t0, endedAt: t0 + Double(minutes) * 60, plannedSeconds: nil, activeSeconds: recorder.activeSeconds)
        var builder = ReportBuilder(catalog: try catalog(), homePath: "/Users/me", ownExecutablePath: own)
        builder.launchItems = launchItems
        builder.signing = { signing[$0] ?? .unknown }
        return builder.build(SessionData(record: record, executables: executables, processMinutes: processes, systemMinutes: systemMinutes), lastMinutes: lastMinutes)
    }

    private func kinds(_ report: WatchReport) -> Set<WatchFinding.Kind> { Set(report.findings.map(\.kind)) }

    private let quiet = "/Applications/Quiet.app/Contents/MacOS/Quiet"

    @Test func usageIsAggregatedPerApp() throws {
        let main = "/Applications/Big.app/Contents/MacOS/Big"
        let helper = "/Applications/Big.app/Contents/Frameworks/Big Helper.app/Contents/MacOS/Big Helper"
        let report = try report(minutes: 10, own: "/Applications/bmd.app/Contents/MacOS/bmd") { step, seconds in
            ([
                proc(1, main, cpu: seconds * 0.10, memory: 200),
                proc(2, helper, cpu: seconds * 0.20, memory: 300, parent: 1),
                proc(3, helper, cpu: seconds * 0.20, memory: 300, parent: 1),
                proc(4, self.quiet, cpu: seconds * 0.01, memory: 100),
                proc(5, "/Applications/bmd.app/Contents/MacOS/bmd", cpu: seconds * 0.005, memory: 40),
                proc(6, "/usr/sbin/systemd", cpu: nil),
            ], system(busy: UInt64(step) * 30, idle: UInt64(step) * 70, front: 4))
        }
        #expect(report.apps.map(\.name) == ["Big", "Quiet"])
        let big = report.apps[0]
        #expect(big.isApp && big.id == "/Applications/Big.app")
        #expect(abs(big.averageCPU - 50) < 0.5 && abs(big.peakCPU - 50) < 1)
        #expect(big.averageMemory == 800 * megabyte && big.peakMemory == 800 * megabyte)
        #expect(big.processesMax == 3 && big.executables.count == 2)
        #expect(big.energyShare > 0.9 && big.frontShare == 0)
        #expect(report.apps[1].frontShare == 1)
        #expect(abs((report.ownUsage?.averageCPU ?? 0) - 0.5) < 0.05)
        #expect(report.unmeasuredExecutables == 1)
        #expect(abs(report.averageCPU - 0.3) < 0.001)
        #expect(abs(report.averageMemory - 0.5) < 0.001)
        #expect(report.series.minutes.count == 11 || report.series.minutes.count == 10)
        #expect(report.session.activeSeconds == 600)
    }

    @Test func quietSessionHasNoFindings() throws {
        let report = try report(minutes: 40) { step, seconds in
            ([proc(1, self.quiet, cpu: seconds * 0.01, memory: 150)], system(busy: UInt64(step), idle: UInt64(step) * 99, front: 1))
        }
        #expect(report.findings.isEmpty)
    }

    @Test func unverifiedHeavyProcessIsFlagged() throws {
        let tool = "/Users/me/bin/miner"
        let report = try report(minutes: 5, signing: [tool: .unsigned]) { step, seconds in
            ([proc(1, tool, cpu: seconds * 0.6, memory: 900), proc(2, self.quiet, cpu: seconds * 0.01)], system(front: 2))
        }
        let finding = try #require(report.findings.first { $0.kind == .unverifiedHeavy })
        #expect(finding.severity == .attention && finding.path == tool)
        #expect(finding.evidence.contains("Not signed") && finding.evidence.contains("60%"))
        // A light unsigned tool is not worth a finding.
        let light = try self.report(minutes: 5, signing: [tool: .unsigned]) { _, seconds in
            ([proc(1, tool, cpu: seconds * 0.001, memory: 20)], system())
        }
        #expect(!kinds(light).contains(.unverifiedHeavy))
    }

    @Test func backgroundCPUIsFlaggedOnlyWhenNeverInFront() throws {
        let busy = "/Applications/Sync.app/Contents/MacOS/Sync"
        let background = try report(minutes: 10) { _, seconds in
            ([proc(1, busy, cpu: seconds * 0.2), proc(2, self.quiet, cpu: 0)], system(front: 2))
        }
        #expect(kinds(background) == [.backgroundCPU])
        let foreground = try report(minutes: 10) { _, seconds in
            ([proc(1, busy, cpu: seconds * 0.2)], system(front: 1))
        }
        #expect(foreground.findings.isEmpty)
        // Apple's own background work is not something the user can act on.
        let apple = try report(minutes: 10, signing: [busy: .apple]) { _, seconds in
            ([proc(1, busy, cpu: seconds * 0.2)], system(front: 9))
        }
        #expect(apple.findings.isEmpty)
    }

    @Test func steadyMemoryGrowthIsFlaggedButStepsAndSawteethAreNot() throws {
        let app = "/Applications/Leaky.app/Contents/MacOS/Leaky"
        func run(_ memory: @escaping (Double) -> UInt64) throws -> Set<WatchFinding.Kind> {
            kinds(try report(minutes: 60) { _, seconds in
                ([proc(1, app, cpu: seconds * 0.01, memory: memory(seconds / 60))], system(front: 1))
            })
        }
        #expect(try run { 300 + UInt64($0 * 15) } == [.memoryGrowth])           // 300 MB -> 1.2 GB, steadily
        #expect(try run { _ in 900 }.isEmpty)                                    // flat
        #expect(try run { $0 < 30 ? 300 : 1200 }.isEmpty)                        // one step (opening a big document)
        #expect(try run { 300 + UInt64($0.truncatingRemainder(dividingBy: 10) * 90) }.isEmpty)  // sawtooth
        #expect(try run { 300 + UInt64($0 * 1) }.isEmpty)                        // grows, but only by 60 MB
    }

    @Test func respawnLoopIsFlagged() throws {
        let flaky = "/Library/Application Support/Vendor/agent"
        let report = try report(minutes: 30) { step, seconds in
            // A new run every 30 seconds, each living about 10 seconds.
            let run = step / 6
            let alive = step % 6 < 2
            var processes = [proc(1, self.quiet, cpu: 0)]
            if alive { processes.append(proc(Int32(1000 + run), flaky, cpu: 0.05, started: Double(run) * 30 - 1)) }
            return (processes, system(front: 1))
        }
        let finding = try #require(report.findings.first { $0.kind == .respawnLoop })
        #expect(finding.evidence.contains("times in 30 min"))
        #expect(finding.path == flaky)
    }

    @Test func rosettaManyHelpersAndSwitchStormAreInformational() throws {
        let intel = "/Applications/Old.app/Contents/MacOS/Old"
        let web = "/Applications/Web.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
        let chatty = "/Applications/Chatty.app/Contents/MacOS/Chatty"
        // Each subject is the app in front, so nothing counts as background work.
        let rosetta = try report(minutes: 10) { _, seconds in
            ([proc(1, intel, cpu: seconds * 0.1, translated: true)], system(front: 1))
        }
        #expect(kinds(rosetta) == [.rosetta])
        let storm = try report(minutes: 10) { _, seconds in
            ([proc(2, chatty, cpu: seconds * 0.01, switches: UInt64(seconds * 5000))], system(front: 2))
        }
        #expect(kinds(storm) == [.switchStorm])
        let helpers = try report(minutes: 10) { _, seconds in
            ((0..<20).map { proc(Int32(100 + $0), web, cpu: seconds * 0.001, memory: 100) }, system(front: 100))
        }
        #expect(kinds(helpers) == [.manyHelpers])
        for report in [rosetta, storm, helpers] {
            #expect(report.findings.allSatisfy { $0.severity == .info && !$0.check.isEmpty && !$0.advice.isEmpty })
        }
    }

    @Test func unknownDevelopersAndOddLocationsAreHighlighted() throws {
        let stray = "/Users/me/Apps/Thing.app/Contents/MacOS/Thing"
        let brewed = "/opt/homebrew/bin/tool"
        let downloaded = "/Users/me/Downloads/Setup.app/Contents/MacOS/Setup"
        let signedDownload = "/Users/me/Downloads/Fine.app/Contents/MacOS/Fine"
        let clone = "/private/var/folders/ab/T/com.vendor.clone/Vendor.app/Contents/MacOS/Vendor"
        let dropped = "/private/tmp/payload"
        let signing: [String: SigningStatus] = [stray: .adHoc, brewed: .adHoc, downloaded: .unsigned, dropped: .unsigned]
        let report = try report(minutes: 5, signing: signing) { _, seconds in
            ([
                proc(1, stray, cpu: seconds * 0.002, memory: 40), proc(2, brewed, cpu: seconds * 0.002, memory: 40),
                proc(3, downloaded, cpu: seconds * 0.002, memory: 40), proc(4, signedDownload, cpu: seconds * 0.002, memory: 40),
                proc(5, clone, cpu: seconds * 0.002, memory: 40), proc(6, dropped, cpu: seconds * 0.002, memory: 40),
                // Enough heavier, signed apps that none of the above ranks among the heaviest.
            ] + (0..<12).map { proc(Int32(50 + $0), "/Applications/App\($0).app/Contents/MacOS/App\($0)", cpu: seconds * 0.01, memory: 200) },
             system(front: 50))
        }
        let bySubject = Dictionary(uniqueKeysWithValues: report.findings.map { ($0.subject, $0) })
        #expect(bySubject["/Users/me/Apps/Thing.app"]?.kind == .unverified)
        #expect(bySubject["/Users/me/Apps/Thing.app"]?.severity == .attention)
        #expect(bySubject[brewed] == nil, "light unsigned tools from a package manager are normal")
        let setup = try #require(bySubject["/Users/me/Downloads/Setup.app"])
        #expect(setup.kind == .unusualLocation && setup.severity == .attention && setup.title.contains("Downloads"))
        #expect(bySubject["/Users/me/Downloads/Fine.app"]?.severity == .info)
        #expect(bySubject["/private/var/folders/ab/T/com.vendor.clone/Vendor.app"] == nil, "signed apps may run copies from temporary folders")
        #expect(bySubject[dropped]?.kind == .unusualLocation && bySubject[dropped]?.severity == .attention)
        // The unsigned program in an odd place outranks everything else.
        #expect(Set(report.findings.prefix(2).map(\.subject)) == ["/Users/me/Downloads/Setup.app", dropped])
        #expect(report.findings.allSatisfy { !$0.check.isEmpty && !$0.advice.isEmpty && !$0.evidence.isEmpty })
    }

    @Test func findingsExplainHowToStopAndDigDeeper() throws {
        let tool = "/Users/me/it's here/miner"
        let items = [
            LaunchItem(plistPath: "/Users/me/Library/LaunchAgents/com.gone.agent.plist", label: "com.gone.agent",
                       program: "/gone", scope: .userAgent, runAtLoad: true, keepAlive: false, programExists: false),
            LaunchItem(plistPath: "/Library/LaunchDaemons/com.gone.daemon.plist", label: "com.gone.daemon",
                       program: "/gone", scope: .globalDaemon, runAtLoad: true, keepAlive: false, programExists: false),
        ]
        let busy = "/Applications/Sync.app/Contents/MacOS/Sync"
        let report = try report(minutes: 5, launchItems: items, signing: [tool: .unsigned]) { _, seconds in
            ([proc(1, tool, cpu: seconds * 0.6, memory: 900), proc(2, busy, cpu: seconds * 0.2), proc(3, self.quiet, cpu: 0)],
             system(front: 3))
        }
        let byKind = Dictionary(grouping: report.findings, by: \.kind)

        let process = try #require(byKind[.unverifiedHeavy]?.first)
        #expect(process.stop.contains("Activity Monitor") && process.stop.contains("miner"))
        // The path is quoted so that pasting the command is safe even with spaces and quotes in it.
        #expect(process.commands.map(\.command).contains(#"pkill -f '^/Users/me/it'\''s here/miner( |$)'"#))
        #expect(process.commands.contains { $0.command.hasPrefix("codesign -dv") })
        #expect(!process.commands.contains { $0.command.hasPrefix("spctl") })

        let app = try #require(byKind[.backgroundCPU]?.first)
        #expect(app.stop.contains("Dock") && app.commands.contains { $0.command == "spctl -a -vv '/Applications/Sync.app'" })

        let agents = try #require(byKind[.orphanedLaunchItem])
        let user = try #require(agents.first { $0.subject.hasPrefix("/Users/me") })
        #expect(user.commands.map(\.command).contains("launchctl bootout gui/$(id -u) '/Users/me/Library/LaunchAgents/com.gone.agent.plist'"))
        let daemon = try #require(agents.first { $0.subject.hasPrefix("/Library") })
        #expect(daemon.commands.contains { $0.command.hasPrefix("sudo launchctl bootout system") } && daemon.stop.contains("password"))
        #expect(report.findings.allSatisfy { $0.commands.allSatisfy { !$0.purpose.isEmpty } })
    }

    @Test func quietProgramsAreJudgedByWhoTheyAreNotWhatTheyUse() throws {
        // Each of these does nothing measurable: tiny memory, no CPU. They get no usage rows at all.
        let hidden = "/Users/me/.sys/helperd"
        let lookalike = "/Users/me/Library/Services/com.apple.updated"
        let stray = "/Users/me/Tools/watcher"
        let agent = "/Users/me/Tools/keeper"
        let brewed = "/opt/homebrew/bin/quiet-tool"
        let signed = "/Users/me/Tools/signed-tool"
        let gone = "/Users/me/Tools/left-early"
        let signing: [String: SigningStatus] = [
            hidden: .unsigned, lookalike: .adHoc, stray: .adHoc, agent: .unsigned, brewed: .adHoc, gone: .unsigned,
        ]
        let items = [LaunchItem(
            plistPath: "/Users/me/Library/LaunchAgents/keeper.plist", label: "keeper", program: agent, scope: .userAgent,
            runAtLoad: true, keepAlive: true, programExists: true)]
        func idle(_ pid: Int32, _ path: String) -> ProcessSample { proc(pid, path, cpu: 0, memory: 2) }

        var recorder = ActivityRecorder(startedAt: t0)
        var data = SessionData(
            record: SessionRecord(id: 1, startedAt: t0, endedAt: nil, plannedSeconds: nil, activeSeconds: 0),
            executables: [], processMinutes: [], systemMinutes: [])
        var seen: [String: Int] = [:]
        func absorb(_ flush: ActivityRecorder.Flush) {
            data.processMinutes += flush.processes
            data.systemMinutes += flush.system
            data.executables += flush.newExecutables.map { info in
                var info = info
                info.signing = signing[info.key] ?? .identifiedDeveloper(team: "T")
                return info
            }
            for minute in flush.seen { for executable in minute.executables { seen[executable] = minute.minute } }
        }
        for step in 0...240 {
            let seconds = Double(step) * 5
            var processes = [
                proc(1, quiet, cpu: seconds * 0.01), idle(2, hidden), idle(3, lookalike), idle(4, stray), idle(5, agent),
                idle(6, brewed), idle(7, signed),
            ]
            if seconds < 300 { processes.append(idle(8, gone)) }
            absorb(recorder.ingest(time: t0 + seconds, processes: processes, system: system(front: 1)))
        }
        absorb(recorder.finish())
        data.record.activeSeconds = recorder.activeSeconds
        for index in data.executables.indices { data.executables[index].lastSeenMinute = seen[data.executables[index].key] ?? 0 }
        #expect(data.processMinutes.allSatisfy { $0.executable == quiet }, "idle programs leave no usage rows")

        var builder = ReportBuilder(catalog: try catalog(), homePath: "/Users/me")
        builder.launchItems = items
        let report = builder.build(data)
        let bySubject = Dictionary(uniqueKeysWithValues: report.findings.map { ($0.subject, $0) })
        #expect(bySubject[hidden]?.kind == .hiddenProgram)
        #expect(bySubject[lookalike]?.kind == .appleLookalike)
        #expect(bySubject[stray]?.kind == .unverified)
        #expect(bySubject[agent]?.evidence.contains("starts automatically") == true)
        #expect(bySubject[gone]?.kind == .unverified, "it ran during the session, so the full report mentions it")
        #expect(bySubject[brewed] == nil && bySubject[signed] == nil)
        #expect(report.findings.first?.subject == lookalike, "the most telling signal comes first")
        #expect(report.findings.allSatisfy {
            $0.severity == .attention && !$0.check.isEmpty && !$0.advice.isEmpty && !$0.stop.isEmpty && !$0.commands.isEmpty
        })
        #expect(report.findings.allSatisfy { !$0.evidence.lowercased().contains("malware") && !$0.title.lowercased().contains("spy") })

        // The recent view only lists what is still running.
        let recent = builder.build(data, lastMinutes: 5)
        #expect(recent.findings.contains { $0.subject == hidden } && !recent.findings.contains { $0.subject == gone })
    }

    @Test func toolsStartedFromAnAppDoNotMakeTheAppLookUnsigned() throws {
        let editor = "/Applications/Editor.app/Contents/MacOS/Editor"
        let build = "/Users/me/code/app/out/server"
        let node = "/opt/homebrew/bin/node"
        let report = try report(minutes: 5, signing: [build: .adHoc, node: .adHoc]) { _, seconds in
            ([
                proc(10, editor, cpu: seconds * 0.1, memory: 600),
                proc(11, build, cpu: seconds * 0.3, memory: 200, parent: 10),
                proc(12, node, cpu: seconds * 0.3, memory: 200, parent: 10),
            ], system(front: 10))
        }
        // All three count toward the editor's energy...
        #expect(report.apps.map(\.name) == ["Editor"] && report.apps[0].executables.count == 3)
        // ...but only the unsigned build output is called out, by its own name and path.
        #expect(report.findings.count == 1)
        let finding = try #require(report.findings.first)
        #expect(finding.subject == build && finding.title.hasPrefix("server ") && !finding.title.contains("Editor"))
        #expect(finding.evidence.contains("started from Editor") && finding.evidence.contains("30% CPU"))
        #expect(finding.commands.contains { $0.command == #"pkill -f '^/Users/me/code/app/out/server( |$)'"# })
    }

    @Test func lastSeenMinuteIsStored() throws {
        let store = try WatchStore(path: ":memory:")
        let id = try store.createSession(startedAt: t0, plannedSeconds: nil)
        var flush = ActivityRecorder.Flush()
        flush.newExecutables = [ExecutableInfo(key: "/bin/a", name: "a"), ExecutableInfo(key: "/bin/b", name: "b")]
        flush.seen = [(0, ["/bin/a", "/bin/b"]), (7, ["/bin/a"]), (3, ["/bin/a"])]
        try store.write(flush, session: id, activeSeconds: 1)
        let executables = try #require(try store.load(session: id)).executables
        #expect(executables.first { $0.key == "/bin/a" }?.lastSeenMinute == 7)
        #expect(executables.first { $0.key == "/bin/b" }?.lastSeenMinute == 0)
    }

    @Test func backgroundMemoryIsNotedAndFindingsAboutOneAppAreMerged() throws {
        let hoarder = "/Applications/Hoarder.app/Contents/MacOS/Hoarder"
        let report = try report(minutes: 10, signing: [hoarder: .unsigned]) { _, seconds in
            ([proc(1, hoarder, cpu: seconds * 0.001, memory: 900), proc(2, self.quiet, cpu: seconds * 0.01)], system(front: 2))
        }
        // Unsigned and heavy, and holding memory in the background: one entry, not two.
        #expect(report.findings.count == 1)
        let finding = try #require(report.findings.first)
        #expect(finding.kind == .unverifiedHeavy && finding.evidence.contains("Also:") && finding.evidence.contains("never the app in front"))
    }

    @Test func findingsAreCappedAndTopAppsAreExplained() throws {
        let report = try report(minutes: 10, signing: ["/Applications/App0.app/Contents/MacOS/App0": .appStore(team: "T")]) { _, seconds in
            ((0..<15).map { index in
                proc(Int32(10 + index), "/Applications/App\(index).app/Contents/MacOS/App\(index)",
                     cpu: seconds * (0.30 - Double(index) * 0.01), memory: 200)
            } + [proc(1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", cpu: seconds * 0.5, memory: 300)],
             system(front: 1))
        }
        #expect(report.findings.count == 10)
        #expect(report.findings.map(\.score) == report.findings.map(\.score).sorted(by: >))
        #expect(report.findings.first?.subject == "/Applications/App0.app", "the busiest background app comes first")

        #expect(report.topApps.count == 5 && report.apps.count == 16)
        let chrome = try #require(report.topApps.first)
        #expect(chrome.name == "Google Chrome")
        #expect(chrome.hints.contains { $0.contains("identified developer") })
        #expect(chrome.hints.contains { $0.contains("your own use") })
        #expect(chrome.hints.contains { $0.contains("Task Manager") })
        let store = try #require(report.topApps.first { $0.name == "App0" })
        #expect(store.hints.contains { $0.contains("App Store") } && store.hints.contains { $0.contains("never the app in front") })
    }

    @Test func chartsKeepTheHighestMomentOfEachMinuteNextToItsAverage() throws {
        // A game loading level after level: idle, with one busy sample a minute.
        var busy: UInt64 = 0, idle: UInt64 = 0
        let report = try report(minutes: 10) { step, seconds in
            let spike = step % 12 == 6
            busy += spike ? 90 : 10
            idle += spike ? 10 : 90
            return ([proc(1, self.quiet, cpu: seconds * 0.1)], system(busy: busy, idle: idle, front: 1) { sample in
                sample.gpuLoad = spike ? 1 : 0.4
            })
        }
        #expect(report.series.cpu[3] < 0.2 && report.series.cpuPeak[3] > 0.85)
        #expect(report.series.cpuPeak.count == report.series.cpu.count && report.series.memoryPeak.count == report.series.memory.count)
        #expect(abs((report.series.gpu[3] ?? 0) - 0.45) < 0.01 && report.series.gpuPeak[3] == 1)
        #expect(report.peakGPU == 1 && (report.averageGPU ?? 0) > 0.4 && (report.averageGPU ?? 0) < 0.5)
        // A Mac that does not say has no GPU chart, not an idle one.
        let silent = try self.report(minutes: 2) { _, seconds in ([proc(1, self.quiet, cpu: seconds * 0.1)], system(front: 1)) }
        #expect(silent.averageGPU == nil && silent.peakGPU == nil && silent.series.gpu.allSatisfy { $0 == nil })
    }

    @Test func anAppThatWasInFrontForAMomentStillAnswersForItsBackgroundWork() throws {
        let game = "/Applications/Game.app/Contents/MacOS/Game"
        func run(front: ClosedRange<Double>, load: Double) throws -> WatchReport {
            try report(minutes: 20) { _, seconds in
                ([proc(1, game, cpu: seconds * load), proc(2, self.quiet)], system(front: front.contains(seconds / 60) ? 1 : 2))
            }
        }
        // Played for five minutes, then left running at 80% of a core for fifteen.
        let left = try run(front: 0...5, load: 0.8)
        let finding = try #require(left.findings.first { $0.kind == .backgroundCPU })
        #expect(finding.severity == .attention && finding.evidence.contains("80%"))
        #expect(left.flaggedApps.map(\.name) == ["Game"] && left.unremarkableApps.map(\.name) == ["Quiet"])
        // Less than half a core is mentioned, not alarmed about, and stays folded away.
        let mild = try run(front: 0...5, load: 0.3)
        #expect(mild.findings.map(\.severity) == [.info] && mild.flaggedApps.isEmpty)
        // Played all along: the user's own use.
        #expect(try run(front: 0...20, load: 0.8).findings.isEmpty)
        // IMPROVE counts what it did out of sight, not what the user did with it.
        let load = try #require(WatchDigest(report: left).background.first)
        #expect(load.cpu > 50 && load.cpu < 65)
    }

    @Test func webPagesAreOneEntryAndABusyPartOfMacOSIsExplained() throws {
        let root = "/System/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/XPCServices/"
        let content = root + "com.apple.WebKit.WebContent", gpu = root + "com.apple.WebKit.GPU"
        let photos = "/System/Library/PrivateFrameworks/PhotoAnalysis.framework/Support/photoanalysisd"
        let report = try report(minutes: 12, signing: [content: .apple, gpu: .apple, photos: .apple]) { _, seconds in
            ([proc(1, content, cpu: seconds * 0.2), proc(2, gpu, cpu: seconds * 0.2), proc(3, photos, cpu: seconds * 0.6), proc(4, self.quiet)],
             system(front: 4))
        }
        let pages = try #require(report.apps.first { $0.name == ProgramNames.webPages })
        #expect(abs(pages.averageCPU - 40) < 1 && pages.executables.count == 2)
        #expect(!report.apps.contains { $0.name.hasPrefix("com.apple.WebKit") })
        #expect(pages.isApp == false && report.topApps.first { $0.id == pages.id }?.hints.contains { $0.contains("background work") } == false)
        let busy = report.findings.filter { $0.kind == .systemBusy }
        #expect(Set(busy.map(\.title)) == ["macOS was busy: photoanalysisd", "Web pages kept the Mac busy"])
        // Nothing of macOS is to be stopped or killed.
        #expect(busy.allSatisfy { $0.severity == .info && $0.stop.isEmpty && $0.commands.isEmpty && !$0.advice.isEmpty })
        #expect(busy.first { $0.title.contains("photo") }?.advice.contains("Photos") == true)
    }

    @Test func aShortBurstOfHardWorkByMacOSCountsToo() throws {
        let media = "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/mediaanalysisd"
        // Two cores for four minutes, on power: too short for "ten minutes", plenty of work.
        let report = try report(minutes: 4, signing: [media: .apple]) { _, seconds in
            ([proc(1, media, cpu: seconds * 2), proc(2, self.quiet)], system(front: 2))
        }
        let busy = try #require(report.findings.first { $0.kind == .systemBusy })
        #expect(busy.evidence.contains("2.0 cores") && busy.evidence.contains("on power"))
        #expect(report.flaggedApps.map(\.name) == ["mediaanalysisd"])
        // IMPROVE says so too.
        #expect(WatchDigest(report: report).systemBusy.map(\.name) == ["mediaanalysisd"])
    }

    @Test func whatIMPROVEReadsSurvivesTheMergingOfFindings() throws {
        // Safari with many web page processes: "many processes" and "kept the Mac busy" are about one subject.
        let root = "/System/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/"
        let pages = (0..<16).map { root + "com.apple.WebKit.WebContent-\($0)" }
        let busy = try report(minutes: 12, signing: Dictionary(uniqueKeysWithValues: pages.map { ($0, .apple) })) { _, seconds in
            (pages.enumerated().map { proc(Int32($0.offset + 10), $0.element, cpu: seconds * 0.07, memory: 120) } + [proc(2, self.quiet)],
             system(front: 2))
        }
        #expect(busy.findings.filter { $0.subject == "webkit" }.count == 1)
        #expect(busy.flaggedApps.map(\.name) == [ProgramNames.webPages])
        #expect(WatchDigest(report: busy).systemBusy.map(\.name) == [ProgramNames.webPages])
        // An unsigned app left working: its background work counts though "not signed" heads the list.
        let dev = "/Applications/Dev.app/Contents/MacOS/Dev"
        let left = try report(minutes: 20, signing: [dev: .adHoc]) { _, seconds in
            ([proc(1, dev, cpu: seconds * 0.8), proc(2, self.quiet)], system(front: seconds < 300 ? 1 : 2))
        }
        #expect(left.findings.first { $0.subject == "/Applications/Dev.app" }?.kind != .backgroundCPU)
        #expect(WatchDigest(report: left).background.map(\.name) == ["Dev"])
    }

    @Test func appleSignedDeveloperToolsAreNotMacOSAndHomebrewIsNotALookAlike() throws {
        let compiler = "/Library/Developer/CommandLineTools/usr/bin/swift-frontend"
        let simutils = "/opt/homebrew/bin/applesimutils"
        let report = try report(minutes: 6, signing: [compiler: .apple, simutils: .adHoc]) { _, seconds in
            ([proc(1, compiler, cpu: seconds * 1.5), proc(2, simutils), proc(3, self.quiet)], system(front: 3))
        }
        #expect(!report.findings.contains { $0.kind == .systemBusy || $0.kind == .appleLookalike })
        #expect(report.topApps.first { $0.name == "swift-frontend" }?.hints.contains { $0.contains("part of macOS") } == false)
    }

    @Test func theRecentViewNoticesAnAppLeftWorkingAMinuteAgo() throws {
        let game = "/Applications/Game.app/Contents/MacOS/Game"
        // In front until a minute and a half before the end, then left at more than a core.
        let recent = try report(minutes: 10, lastMinutes: 5) { _, seconds in
            ([proc(1, game, cpu: seconds * 1.2), proc(2, self.quiet)], system(front: seconds < 510 ? 1 : 2))
        }
        #expect(!recent.findings.contains { $0.kind == .backgroundCPU })
        let left = try report(minutes: 10, lastMinutes: 5) { _, seconds in
            ([proc(1, game, cpu: seconds * 1.2), proc(2, self.quiet)], system(front: seconds < 420 ? 1 : 2))
        }
        // In front for the first minute of the window, out of sight after it (the newest minute is partial).
        #expect(left.apps.first { $0.name == "Game" }.map { $0.frontShare > 0 && $0.backgroundMinutes >= 3 } == true)
        #expect(left.findings.contains { $0.kind == .backgroundCPU })
    }

    @Test func theStopCommandMatchesThisProgramOnly() throws {
        let odd = "/Users/me/Downloads/a|. (Beta)"
        let report = try report(minutes: 3, signing: [odd: .unsigned]) { _, _ in ([proc(1, odd), proc(2, self.quiet)], system(front: 2)) }
        let stop = try #require(report.findings.first { $0.path == odd }?.commands.first { $0.purpose.hasPrefix("Stop") })
        #expect(stop.command == #"pkill -f '^/Users/me/Downloads/a\|\. \(Beta\)( |$)'"#)
        // A name with a direction mark looks different from what would be pasted: no command at all.
        let sneaky = "/Users/me/Downloads/invoice\u{202E}fdp.app"
        let hidden = try self.report(minutes: 3, signing: [sneaky: .unsigned]) { _, _ in ([proc(1, sneaky), proc(2, self.quiet)], system(front: 2)) }
        #expect(hidden.findings.first { $0.path == sneaky }?.commands.isEmpty == true)
    }

    @Test func theReportSaysWhatItLookedAt() throws {
        let tool = "/opt/homebrew/bin/tool", dock = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
        let report = try report(minutes: 3, signing: [tool: .adHoc, dock: .apple]) { _, _ in
            ([proc(1, self.quiet), proc(2, tool), proc(3, dock)], system(front: 1))
        }
        #expect(report.coverage.programs == 3 && report.coverage.apple == 1 && report.coverage.developers == 1 && report.coverage.unidentified == 1)
    }

    @Test func pressureAndThermalEpisodesNameTheHeaviestApps() throws {
        let hog = "/Applications/Hog.app/Contents/MacOS/Hog"
        let report = try report(minutes: 10) { _, seconds in
            let hard = seconds >= 300 && seconds < 420
            return ([proc(1, hog, cpu: seconds * 0.04, memory: 3000), proc(2, self.quiet, cpu: 0, memory: 100)],
                    system(front: 1) {
                        $0.memoryPressure = hard ? 4 : 1
                        $0.thermalState = hard ? 2 : 0
                    })
        }
        let pressure = try #require(report.systemNotes.first { $0.kind == .memoryPressure })
        #expect(pressure.severity == .attention && pressure.evidence.contains("critical") && pressure.evidence.contains("Hog"))
        let thermal = try #require(report.systemNotes.first { $0.kind == .thermal })
        #expect(report.findings.allSatisfy { $0.kind != .memoryPressure && $0.kind != .thermal })
        #expect(thermal.evidence.contains("Hog"))
    }

    @Test func launchItemsAndKnownHelpersAreReported() throws {
        let items = [
            LaunchItem(plistPath: "/Users/me/Library/LaunchAgents/com.gone.agent.plist", label: "com.gone.agent",
                       program: "/Applications/Gone.app/Contents/MacOS/agent", scope: .userAgent, runAtLoad: true, keepAlive: false, programExists: false),
            LaunchItem(plistPath: "/Users/me/Library/LaunchAgents/x.plist", label: "x", program: "/Users/me/.hidden/x",
                       scope: .userAgent, runAtLoad: true, keepAlive: true, programExists: true),
            LaunchItem(plistPath: "/Users/me/Library/LaunchAgents/signed.plist", label: "signed", program: "/Users/me/.tool/bin/t",
                       scope: .userAgent, runAtLoad: true, keepAlive: true, programExists: true),
            LaunchItem(plistPath: "/Library/LaunchAgents/com.google.keystone.agent.plist", label: "com.google.keystone.agent",
                       program: "/Library/Google/GoogleSoftwareUpdate/agent", scope: .globalAgent, runAtLoad: true, keepAlive: false, programExists: true),
            LaunchItem(plistPath: "/Library/LaunchDaemons/com.vendor.fine.plist", label: "com.vendor.fine",
                       program: "/Library/Vendor/fine", scope: .globalDaemon, runAtLoad: true, keepAlive: false, programExists: true),
        ]
        let signing: [String: SigningStatus] = ["/Users/me/.hidden/x": .unsigned, "/Users/me/.tool/bin/t": .identifiedDeveloper(team: "T")]
        let report = try report(minutes: 3, launchItems: items, signing: signing) { _, seconds in
            ([proc(1, self.quiet, cpu: 0), proc(2, "/Library/Application Support/Adobe/AdobeIPCBroker", cpu: seconds * 0.001)], system(front: 1))
        }
        let byKind = Dictionary(grouping: report.findings, by: \.kind)
        #expect(byKind[.orphanedLaunchItem]?.map(\.subject) == ["/Users/me/Library/LaunchAgents/com.gone.agent.plist"])
        #expect(byKind[.unknownLaunchItem]?.map(\.subject) == ["/Users/me/Library/LaunchAgents/x.plist"])
        #expect(Set(byKind[.knownHelper]?.map(\.subject) ?? []) == ["google-updater", "adobe-services"])
        #expect(report.findings.count == 4)
        // Attention first.
        #expect(report.findings.prefix(2).allSatisfy { $0.severity == .attention })
    }

    @Test func reportCanCoverOnlyTheNewestMinutes() throws {
        let hog = "/Applications/Hog.app/Contents/MacOS/Hog"
        // The hog works hard for 20 minutes, then is quit; the last 10 minutes are calm.
        var recorder = ActivityRecorder(startedAt: t0)
        var data = SessionData(
            record: SessionRecord(id: 1, startedAt: t0, endedAt: nil, plannedSeconds: nil, activeSeconds: 0),
            executables: [], processMinutes: [], systemMinutes: [])
        var seen: [String: Int] = [:]
        func absorb(_ flush: ActivityRecorder.Flush) {
            data.processMinutes += flush.processes
            data.systemMinutes += flush.system
            data.executables += flush.newExecutables.map { info in
                var info = info
                info.signing = .identifiedDeveloper(team: "T")
                return info
            }
            for minute in flush.seen { for executable in minute.executables { seen[executable] = minute.minute } }
        }
        for step in 0...360 {
            let seconds = Double(step) * 5
            var processes = [proc(2, quiet, cpu: seconds * 0.01)]
            if seconds < 1200 { processes.append(proc(1, hog, cpu: seconds * 0.8, memory: 2000)) }
            absorb(recorder.ingest(time: t0 + seconds, processes: processes, system: system(front: 2)))
        }
        absorb(recorder.finish())
        data.record.activeSeconds = recorder.activeSeconds
        for index in data.executables.indices { data.executables[index].lastSeenMinute = seen[data.executables[index].key] ?? 0 }
        let builder = ReportBuilder(catalog: try catalog(), homePath: "/Users/me")

        let whole = builder.build(data)
        #expect(whole.apps.first?.name == "Hog" && whole.findings.contains { $0.kind == .backgroundCPU })
        #expect(whole.session.activeSeconds == 1800)

        let recent = builder.build(data, lastMinutes: 5)
        #expect(recent.apps.map(\.name) == ["Quiet"], "what was stopped is gone from the recent view")
        #expect(recent.findings.isEmpty)
        #expect(recent.series.minutes.count == 5)
        #expect(abs(recent.session.activeSeconds - 245) <= 60)

        // The store can hand over just those minutes.
        let store = try WatchStore(path: ":memory:")
        let id = try store.createSession(startedAt: t0, plannedSeconds: nil)
        var flush = ActivityRecorder.Flush()
        flush.processes = data.processMinutes
        flush.system = data.systemMinutes
        try store.write(flush, session: id, activeSeconds: 1800)
        let window = try #require(try store.load(session: id, lastMinutes: 5))
        #expect(window.systemMinutes.count == 5 && window.processMinutes.allSatisfy { $0.minute >= window.systemMinutes[0].minute })
        #expect(try store.load(session: id)?.systemMinutes.count == data.systemMinutes.count)
    }

    @Test func shortSessionsDoNotProduceRateBasedFindings() throws {
        let busy = "/Applications/Sync.app/Contents/MacOS/Sync"
        let report = try report(minutes: 1) { _, seconds in
            ([proc(1, busy, cpu: seconds * 0.5)], system(front: 9))
        }
        #expect(!kinds(report).contains(.backgroundCPU))
    }
}

@Suite struct LaunchItemAndTrashTests {
    @Test func launchItemsAreParsed() throws {
        let fixture = try Fixture()
        let program = try fixture.file("bin/agent", bytes: 10)
        func plist(_ body: String) -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>\(body)</dict></plist>"
        }
        try fixture.text("home/Library/LaunchAgents/ok.plist", plist(
            "<key>Label</key><string>com.test.ok</string><key>Program</key><string>\(program)</string><key>RunAtLoad</key><true/>"))
        try fixture.text("home/Library/LaunchAgents/gone.plist", plist(
            "<key>ProgramArguments</key><array><string>/nowhere/agent</string><string>--flag</string></array><key>KeepAlive</key><dict><key>Crashed</key><true/></dict>"))
        try fixture.text("home/Library/LaunchAgents/relative.plist", plist("<key>Program</key><string>python3</string>"))
        try fixture.text("home/Library/LaunchAgents/broken.plist", "not a plist")
        try fixture.text("home/Library/LaunchAgents/readme.txt", "ignored")

        let items = LaunchItems.scan(homePath: fixture.path("home")).filter { $0.scope == .userAgent }
        #expect(items.map(\.label) == ["gone", "com.test.ok", "relative"])
        #expect(items[0].programExists == false && items[0].keepAlive && items[0].program == "/nowhere/agent")
        #expect(items[1].programExists && items[1].runAtLoad && !items[1].keepAlive)
        #expect(items[2].programExists, "bare command names cannot be checked and are assumed present")
    }

    @Test func watchCatalogIsValid() throws {
        let catalog = try WatchCatalog.bundled()
        #expect(catalog.knownHelpers.count >= 10)
        #expect(catalog.helper(matching: "/Library/Google/GoogleUpdater/x")?.id == "google-updater")
        #expect(catalog.helper(matching: "/Applications/Safari.app/Contents/MacOS/Safari") == nil)
    }
}

@Suite struct LiveHintTests {
    private typealias Interval = ActivityRecorder.Interval

    private func samples(_ count: Int, key: String, load: Double, front: Bool = false, configure: (inout Interval) -> Void = { _ in }) -> [Interval] {
        (0..<count).map { _ in
            var sample = Interval(seconds: 5)
            sample.busiest = [.init(key: key, load: load, isFront: front), .init(key: "/Applications/Quiet.app/Contents/MacOS/Quiet", load: 0.05, isFront: true)]
            configure(&sample)
            return sample
        }
    }

    private func hints() throws -> LiveHints {
        var hints = LiveHints(catalog: try WatchCatalog.bundled())
        hints.signing = { $0.hasPrefix("/System/") ? .apple : .unsigned }
        return hints
    }

    @Test func aBusyPartOfMacOSIsExplainedAsItHappens() throws {
        let media = "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/mediaanalysisd"
        let hint = try #require(try hints().hints(samples(48, key: media, load: 2.1)).first)
        #expect(hint.title == "mediaanalysisd keeps 2.1 cores busy for 4 min" && hint.tone == .warning)
        #expect(hint.detail.contains("Visual Look Up") && hint.detail.contains("plugged in"))
        // Not yet a minute of it, or not much: nothing to say.
        #expect(try hints().hints(samples(8, key: media, load: 2.1)).isEmpty)
        #expect(try hints().hints(samples(48, key: media, load: 0.3)).isEmpty)
    }

    @Test func theAppInFrontIsTheUsersOwnAndStrangersSayWhoTheyAre() throws {
        let game = "/Applications/Game.app/Contents/MacOS/Game"
        #expect(try hints().hints(samples(20, key: game, load: 1.3, front: true)).first?.detail.contains("your own use") == true)
        let tool = "/Users/me/bin/miner"
        let stranger = try #require(try hints().hints(samples(16, key: tool, load: 0.9)).first)
        #expect(stranger.title == "miner keeps 90% of a core busy", "\(stranger.title)")
        #expect(stranger.detail.contains("not signed"), "\(stranger.detail)")
    }

    @Test func aBorrowedNameGetsNoReassurance() throws {
        let fake = "/Users/me/Library/Application Support/x/mdworker_shared"
        let hint = try #require(try hints().hints(samples(16, key: fake, load: 1.5)).first)
        #expect(!hint.detail.contains("Spotlight") && hint.detail.contains("not signed"))
        let tool = "/Library/Developer/CommandLineTools/usr/bin/clang"
        var signed = try hints()
        signed.signing = { _ in .apple }
        #expect(signed.hints(samples(16, key: tool, load: 1.5)).first?.detail.contains("tool from Apple") == true)
    }

    @Test func aBuildRunFromTheAppInFrontIsTheUsersOwn() {
        let terminal = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
        let clang = "/Library/Developer/CommandLineTools/usr/bin/clang"
        var recorder = ActivityRecorder(startedAt: t0)
        for step in 0...2 {
            let seconds = Double(step) * 5
            var sample = SystemSample()
            sample.frontmostPID = 1
            _ = recorder.ingest(time: t0 + seconds, processes: [
                ProcessSample(pid: 1, parentPID: 1, startTime: t0.timeIntervalSince1970 - 100, name: "Terminal", path: terminal, cpuTime: 0, residentBytes: 1),
                ProcessSample(pid: 2, parentPID: 1, startTime: t0.timeIntervalSince1970 - 100, name: "zsh", path: "/bin/zsh", cpuTime: 0, residentBytes: 1),
                ProcessSample(pid: 3, parentPID: 2, startTime: t0.timeIntervalSince1970 - 100, name: "clang", path: clang,
                              cpuTime: UInt64(seconds * 1.5e9), residentBytes: 1),
            ].map { var process = $0; if process.pid == 2 { process.parentPID = 1 }; return process }, system: sample)
        }
        // zsh's parent is launchd here, so clang reaches Terminal only if attribution follows the chain.
        #expect(recorder.lastInterval.busiest.first?.key == clang)
    }

    @Test func heatAndShortMemoryAreSaidAtOnce() throws {
        let hot = try hints().hints(samples(2, key: "/x", load: 0.1) { $0.thermalState = 2; $0.memoryPressure = 2 })
        #expect(hot.map(\.title) == ["The Mac is hot and slowing itself down", "Memory is getting short"])
        #expect(try hints().hints([]).isEmpty)
    }
}
