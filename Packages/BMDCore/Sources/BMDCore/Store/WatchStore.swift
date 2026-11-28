import Foundation

public struct SessionRecord: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var startedAt: Date
    /// Nil while the session is running.
    public var endedAt: Date?
    /// Requested length in seconds; nil means "until stopped".
    public var plannedSeconds: Double?
    /// Time actually observed, excluding sleep.
    public var activeSeconds: Double

    public init(id: Int64, startedAt: Date, endedAt: Date?, plannedSeconds: Double?, activeSeconds: Double) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.plannedSeconds = plannedSeconds
        self.activeSeconds = activeSeconds
    }
}

public struct SessionData: Sendable {
    public var record: SessionRecord
    public var executables: [ExecutableInfo]
    public var processMinutes: [ProcessMinute]
    public var systemMinutes: [SystemMinute]
}

/// Persistence for WATCH sessions, in one SQLite file inside the app's container.
public final class WatchStore: @unchecked Sendable {
    private let database: Database
    private let lock = NSLock()

    /// - Parameter path: database file; `":memory:"` for a throwaway store.
    public init(path: String) throws {
        database = try Database(path: path)
        try migrate()
    }

    private func migrate() throws {
        var version = 0
        try database.run("PRAGMA user_version") { version = $0.int(0) }
        if version < 1 { try createSchema() }
        if version < 2 {
            try step("ALTER TABLE executable ADD COLUMN last_minute INTEGER NOT NULL DEFAULT 0; PRAGMA user_version = 2;")
        }
        if version < 3 {
            try step("ALTER TABLE executable ADD COLUMN launchd_child INTEGER NOT NULL DEFAULT 0; PRAGMA user_version = 3;")
        }
        if version < 4 {
            try step("""
                ALTER TABLE system_minute ADD COLUMN gpu_sum REAL NOT NULL DEFAULT 0;
                ALTER TABLE system_minute ADD COLUMN gpu_max REAL NOT NULL DEFAULT 0;
                ALTER TABLE system_minute ADD COLUMN gpu_samples INTEGER NOT NULL DEFAULT 0;
                PRAGMA user_version = 4;
                """)
        }
    }

    /// One migration step, all or nothing: a quit in the middle must not leave a column added
    /// and the version unchanged, or the next launch fails on the column that is already there.
    private func step(_ sql: String) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.execute(sql)
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    private func createSchema() throws {
        try database.execute("""
            CREATE TABLE session (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started REAL NOT NULL, ended REAL, planned REAL, active REAL NOT NULL DEFAULT 0
            );
            CREATE TABLE executable (
                session_id INTEGER NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                key TEXT NOT NULL, name TEXT NOT NULL, app_path TEXT, signing TEXT NOT NULL,
                translated INTEGER NOT NULL, has_metrics INTEGER NOT NULL,
                PRIMARY KEY (session_id, key)
            ) WITHOUT ROWID;
            CREATE TABLE process_minute (
                session_id INTEGER NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                minute INTEGER NOT NULL, executable TEXT NOT NULL,
                cpu_ns INTEGER NOT NULL, memory_sum INTEGER NOT NULL, memory_max INTEGER NOT NULL,
                samples INTEGER NOT NULL, context_switches INTEGER NOT NULL, launches INTEGER NOT NULL,
                launchd_launches INTEGER NOT NULL, processes_max INTEGER NOT NULL, front_samples INTEGER NOT NULL,
                PRIMARY KEY (session_id, minute, executable)
            ) WITHOUT ROWID;
            CREATE TABLE system_minute (
                session_id INTEGER NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                minute INTEGER NOT NULL, active REAL NOT NULL, cpu_sum REAL NOT NULL, cpu_max REAL NOT NULL,
                memory_sum INTEGER NOT NULL, memory_max INTEGER NOT NULL, memory_total INTEGER NOT NULL,
                pressure_max INTEGER NOT NULL, net_in INTEGER NOT NULL, net_out INTEGER NOT NULL,
                battery INTEGER, battery_samples INTEGER NOT NULL, thermal_max INTEGER NOT NULL, samples INTEGER NOT NULL,
                PRIMARY KEY (session_id, minute)
            ) WITHOUT ROWID;
            PRAGMA user_version = 1;
            """)
    }

    // MARK: - Writing

    public func createSession(startedAt: Date, plannedSeconds: Double?) throws -> Int64 {
        try lock.withLock {
            try database.run(
                "INSERT INTO session (started, planned) VALUES (?, ?)",
                [.real(startedAt.timeIntervalSince1970), .optional(plannedSeconds)])
            return database.lastInsertID
        }
    }

    public func write(_ flush: ActivityRecorder.Flush, session: Int64, activeSeconds: Double) throws {
        try lock.withLock {
            try database.transaction {
                for info in flush.newExecutables {
                    try database.run(
                        "INSERT OR IGNORE INTO executable (session_id, key, name, app_path, signing, translated, has_metrics) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        [.integer(session), .text(info.key), .text(info.name), .optional(info.appPath),
                         .text(Self.encode(info.signing)), .int(info.isTranslated ? 1 : 0), .int(info.hasMetrics ? 1 : 0)])
                }
                for minute in flush.seen {
                    for executable in minute.executables {
                        try database.run(
                            "UPDATE executable SET last_minute = max(last_minute, ?) WHERE session_id = ? AND key = ?",
                            [.int(minute.minute), .integer(session), .text(executable)])
                    }
                }
                for executable in flush.launchdChildren {
                    try database.run(
                        "UPDATE executable SET launchd_child = 1 WHERE session_id = ? AND key = ?",
                        [.integer(session), .text(executable)])
                }
                for row in flush.processes {
                    // A minute can be flushed twice when sampling resumes inside it after a pause; add up.
                    try database.run("""
                        INSERT INTO process_minute VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT (session_id, minute, executable) DO UPDATE SET
                            cpu_ns = cpu_ns + excluded.cpu_ns, memory_sum = memory_sum + excluded.memory_sum,
                            memory_max = max(memory_max, excluded.memory_max), samples = samples + excluded.samples,
                            context_switches = context_switches + excluded.context_switches,
                            launches = launches + excluded.launches,
                            launchd_launches = launchd_launches + excluded.launchd_launches,
                            processes_max = max(processes_max, excluded.processes_max),
                            front_samples = front_samples + excluded.front_samples
                        """,
                        [.integer(session), .int(row.minute), .text(row.executable), .unsigned(row.cpuNanos),
                         .unsigned(row.memorySum), .unsigned(row.memoryMax), .int(row.samples),
                         .unsigned(row.contextSwitches), .int(row.launches), .int(row.launchdLaunches),
                         .int(row.processesMax), .int(row.frontSamples)])
                }
                for row in flush.system {
                    try database.run("""
                        INSERT INTO system_minute VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT (session_id, minute) DO UPDATE SET
                            active = active + excluded.active, cpu_sum = cpu_sum + excluded.cpu_sum,
                            cpu_max = max(cpu_max, excluded.cpu_max), memory_sum = memory_sum + excluded.memory_sum,
                            memory_max = max(memory_max, excluded.memory_max),
                            pressure_max = max(pressure_max, excluded.pressure_max),
                            net_in = net_in + excluded.net_in, net_out = net_out + excluded.net_out,
                            battery = excluded.battery, battery_samples = battery_samples + excluded.battery_samples,
                            thermal_max = max(thermal_max, excluded.thermal_max), samples = samples + excluded.samples,
                            gpu_sum = gpu_sum + excluded.gpu_sum, gpu_max = max(gpu_max, excluded.gpu_max),
                            gpu_samples = gpu_samples + excluded.gpu_samples
                        """,
                        [.integer(session), .int(row.minute), .real(row.activeSeconds), .real(row.cpuBusySum),
                         .real(row.cpuBusyMax), .unsigned(row.memorySum), .unsigned(row.memoryMax),
                         .unsigned(row.memoryTotal), .int(row.pressureMax), .unsigned(row.networkIn),
                         .unsigned(row.networkOut), .optional(row.batteryLevel), .int(row.batterySamples),
                         .int(row.thermalMax), .int(row.samples), .real(row.gpuSum), .real(row.gpuMax), .int(row.gpuSamples)])
                }
                try database.run("UPDATE session SET active = ? WHERE id = ?", [.real(activeSeconds), .integer(session)])
            }
        }
    }

    public func setSigning(_ status: SigningStatus, executable: String, session: Int64) throws {
        try lock.withLock {
            try database.run(
                "UPDATE executable SET signing = ? WHERE session_id = ? AND key = ?",
                [.text(Self.encode(status)), .integer(session), .text(executable)])
        }
    }

    public func endSession(_ session: Int64, endedAt: Date, activeSeconds: Double) throws {
        try lock.withLock {
            try database.run(
                "UPDATE session SET ended = ?, active = ? WHERE id = ?",
                [.real(endedAt.timeIntervalSince1970), .real(activeSeconds), .integer(session)])
        }
    }

    /// Closes sessions left open by a crash or forced quit, ending them at their last recorded minute.
    public func closeInterruptedSessions() throws {
        try lock.withLock {
            try database.execute("""
                UPDATE session SET ended = started + 60 * (1 + COALESCE(
                    (SELECT MAX(minute) FROM system_minute WHERE session_id = session.id), 0))
                WHERE ended IS NULL
                """)
        }
    }

    /// Deletes sessions that started before `date`, with all their data.
    public func purgeSessions(olderThan date: Date) throws {
        try lock.withLock {
            try database.run("DELETE FROM session WHERE started < ?", [.real(date.timeIntervalSince1970)])
        }
    }

    public func deleteSession(_ session: Int64) throws {
        try lock.withLock { try database.run("DELETE FROM session WHERE id = ?", [.integer(session)]) }
    }

    // MARK: - Reading

    /// All sessions, newest first.
    public func sessions() throws -> [SessionRecord] {
        try lock.withLock {
            var records: [SessionRecord] = []
            try database.run("SELECT id, started, ended, planned, active FROM session ORDER BY started DESC") { row in
                records.append(Self.record(row))
            }
            return records
        }
    }

    /// - Parameter lastMinutes: when set, only the newest minutes of activity are loaded
    ///   (cheap enough to repeat every minute for a running session).
    public func load(session: Int64, lastMinutes: Int? = nil) throws -> SessionData? {
        try lock.withLock {
            var fromMinute = 0
            if let lastMinutes {
                try database.run("SELECT MAX(minute) FROM system_minute WHERE session_id = ?", [.integer(session)]) { row in
                    fromMinute = max(0, row.int(0) - lastMinutes + 1)
                }
            }
            var record: SessionRecord?
            try database.run(
                "SELECT id, started, ended, planned, active FROM session WHERE id = ?", [.integer(session)]
            ) { record = Self.record($0) }
            guard let record else { return nil }

            var executables: [ExecutableInfo] = []
            try database.run(
                "SELECT key, name, app_path, signing, translated, has_metrics, last_minute, launchd_child FROM executable WHERE session_id = ?",
                [.integer(session)]
            ) { row in
                executables.append(ExecutableInfo(
                    key: row.text(0) ?? "", name: row.text(1) ?? "", appPath: row.text(2),
                    signing: Self.decode(row.text(3) ?? ""), isTranslated: row.int(4) != 0, hasMetrics: row.int(5) != 0,
                    lastSeenMinute: row.int(6), startedByLaunchd: row.int(7) != 0))
            }

            var processes: [ProcessMinute] = []
            try database.run("""
                SELECT executable, minute, cpu_ns, memory_sum, memory_max, samples, context_switches, launches,
                       launchd_launches, processes_max, front_samples
                FROM process_minute WHERE session_id = ? AND minute >= ? ORDER BY minute
                """, [.integer(session), .int(fromMinute)]
            ) { row in
                processes.append(ProcessMinute(
                    executable: row.text(0) ?? "", minute: row.int(1), cpuNanos: row.unsigned(2),
                    memorySum: row.unsigned(3), memoryMax: row.unsigned(4), samples: row.int(5),
                    contextSwitches: row.unsigned(6), launches: row.int(7), launchdLaunches: row.int(8),
                    processesMax: row.int(9), frontSamples: row.int(10)))
            }

            var system: [SystemMinute] = []
            try database.run("""
                SELECT minute, active, cpu_sum, cpu_max, memory_sum, memory_max, memory_total, pressure_max,
                       net_in, net_out, battery, battery_samples, thermal_max, samples, gpu_sum, gpu_max, gpu_samples
                FROM system_minute WHERE session_id = ? AND minute >= ? ORDER BY minute
                """, [.integer(session), .int(fromMinute)]
            ) { row in
                system.append(SystemMinute(
                    minute: row.int(0), activeSeconds: row.double(1), cpuBusySum: row.double(2), cpuBusyMax: row.double(3),
                    memorySum: row.unsigned(4), memoryMax: row.unsigned(5), memoryTotal: row.unsigned(6),
                    pressureMax: row.int(7), networkIn: row.unsigned(8), networkOut: row.unsigned(9),
                    batteryLevel: row.isNull(10) ? nil : row.int(10), batterySamples: row.int(11),
                    thermalMax: row.int(12), samples: row.int(13), gpuSum: row.double(14), gpuMax: row.double(15),
                    gpuSamples: row.int(16)))
            }
            return SessionData(record: record, executables: executables, processMinutes: processes, systemMinutes: system)
        }
    }

    private static func record(_ row: Database.Row) -> SessionRecord {
        SessionRecord(
            id: row.int64(0), startedAt: Date(timeIntervalSince1970: row.double(1)),
            endedAt: row.isNull(2) ? nil : Date(timeIntervalSince1970: row.double(2)),
            plannedSeconds: row.isNull(3) ? nil : row.double(3), activeSeconds: row.double(4))
    }

    // MARK: - Signing status as text

    static func encode(_ status: SigningStatus) -> String {
        switch status {
        case .apple: "apple"
        case .appStore(let team): "appstore:" + (team ?? "")
        case .identifiedDeveloper(let team): "developer:" + (team ?? "")
        case .adHoc: "adhoc"
        case .unsigned: "unsigned"
        case .unknown: "unknown"
        }
    }

    static func decode(_ text: String) -> SigningStatus {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let team = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
        switch parts.first.map(String.init) {
        case "apple": return .apple
        case "appstore": return .appStore(team: team)
        case "developer": return .identifiedDeveloper(team: team)
        case "adhoc": return .adHoc
        case "unsigned": return .unsigned
        default: return .unknown
        }
    }
}
