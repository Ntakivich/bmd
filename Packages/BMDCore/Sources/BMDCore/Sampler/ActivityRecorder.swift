import Foundation

/// What bmd knows about one executable seen during a session.
public struct ExecutableInfo: Sendable, Equatable {
    /// Full path, or `name:<short name>` when the path could not be read.
    public var key: String
    public var name: String
    /// The app this executable is attributed to: its enclosing `.app`, else its nearest ancestor's.
    public var appPath: String?
    public var signing: SigningStatus = .unknown
    public var isTranslated = false
    /// False for system and other users' processes, whose CPU and memory cannot be read.
    public var hasMetrics = false
    /// The last minute of the session in which it was seen running.
    public var lastSeenMinute = 0
    /// One of its processes was a direct child of launchd: started by the system or a launch
    /// item, not by an app or a shell. Normal for apps and daemons, odd for script engines.
    public var startedByLaunchd = false

    public var appName: String? {
        appPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
    }
}

/// Activity of one executable (all of its processes) during one minute.
public struct ProcessMinute: Sendable, Equatable {
    public var executable: String
    public var minute: Int
    public var cpuNanos: UInt64 = 0
    /// Sum over samples of the resident memory of all its processes; divide by `samples` for the average.
    public var memorySum: UInt64 = 0
    public var memoryMax: UInt64 = 0
    public var samples = 0
    public var contextSwitches: UInt64 = 0
    public var launches = 0
    /// Launches whose parent was launchd: started by the system, not by another app or a shell.
    public var launchdLaunches = 0
    public var processesMax = 0
    public var frontSamples = 0
}

public struct SystemMinute: Sendable, Equatable {
    public var minute: Int
    /// Seconds actually observed in this minute (less than 60 around sleep or at the edges).
    public var activeSeconds: Double = 0
    public var cpuBusySum: Double = 0
    public var cpuBusyMax: Double = 0
    public var memorySum: UInt64 = 0
    public var memoryMax: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    public var pressureMax = 0
    public var networkIn: UInt64 = 0
    public var networkOut: UInt64 = 0
    public var batteryLevel: Int?
    public var batterySamples = 0
    public var thermalMax = 0
    public var samples = 0
    public var gpuSum: Double = 0
    public var gpuMax: Double = 0
    /// Samples in which the graphics processor's load could be read.
    public var gpuSamples = 0
}

/// Folds raw samples into per-minute buckets. Pure bookkeeping: no clocks, no system calls,
/// so a scripted timeline produces exactly reproducible results.
///
/// Not thread-safe; drive it from one place.
public struct ActivityRecorder {
    public struct Flush: Sendable {
        public var processes: [ProcessMinute] = []
        public var system: [SystemMinute] = []
        public var newExecutables: [ExecutableInfo] = []
        /// For each completed minute, every executable that was running during it,
        /// including idle ones that get no row of their own.
        public var seen: [(minute: Int, executables: [String])] = []
        /// Executables first seen running as a direct child of launchd.
        public var launchdChildren: [String] = []
        public var isEmpty: Bool { processes.isEmpty && system.isEmpty && newExecutables.isEmpty && launchdChildren.isEmpty }
    }

    private struct ProcessKey: Hashable {
        let pid: Int32
        let startTime: Double
    }
    private struct Tracked {
        var cpuTime: UInt64?
        var contextSwitches: UInt64?
        var executable: String
    }

    /// The busiest executable over the latest sampling interval, for the live display.
    public struct Interval: Sendable, Equatable {
        public var processCount = 0
        public var systemLoad: Double = 0
        public var memoryUsed: UInt64 = 0
        /// Not bmd itself: looking at it makes it work.
        public var topName: String?
        /// Share of one core, 0...n.
        public var topLoad: Double = 0
        /// What bmd itself used.
        public var ownLoad: Double = 0
        public var memoryTotal: UInt64 = 0
        public var gpuLoad: Double?
        /// Network bytes a second, both directions.
        public var networkRate: Double = 0
        public var batteryLevel: Int?
        public var thermalState = 0
        /// Length of the interval in seconds; 0 when there is nothing to compare with yet.
        public var seconds: Double = 0
        /// 1 normal, 2 warning, 4 critical; 0 unknown.
        public var memoryPressure = 0
        /// The three busiest programs of the interval, bmd left out.
        public var busiest: [Busy] = []

        public struct Busy: Sendable, Equatable {
            /// Path, or `name:<short name>`.
            public var key: String
            /// Share of one core, 0...n.
            public var load: Double
            /// It belongs to the app in front.
            public var isFront: Bool

            public init(key: String, load: Double, isFront: Bool) {
                self.key = key
                self.load = load
                self.isFront = isFront
            }
        }

        public init(
            processCount: Int = 0, systemLoad: Double = 0, memoryUsed: UInt64 = 0, topName: String? = nil, topLoad: Double = 0,
            ownLoad: Double = 0, memoryTotal: UInt64 = 0, gpuLoad: Double? = nil, networkRate: Double = 0, batteryLevel: Int? = nil,
            thermalState: Int = 0, seconds: Double = 0
        ) {
            self.processCount = processCount
            self.systemLoad = systemLoad
            self.memoryUsed = memoryUsed
            self.topName = topName
            self.topLoad = topLoad
            self.ownLoad = ownLoad
            self.memoryTotal = memoryTotal
            self.gpuLoad = gpuLoad
            self.networkRate = networkRate
            self.batteryLevel = batteryLevel
            self.thermalState = thermalState
            self.seconds = seconds
        }
    }

    public let startedAt: Date
    public private(set) var lastInterval = Interval()
    /// Executable of the app doing the recording, reported apart.
    public var ownExecutable: String?
    /// A pause between samples longer than this is treated as sleep and not measured across.
    public var gapThreshold: TimeInterval = 30
    public private(set) var activeSeconds: Double = 0

    private var lastTime: Date?
    private var lastSystem: SystemSample?
    private var tracked: [ProcessKey: Tracked] = [:]
    private var known = Set<String>()
    private var currentMinute = 0
    private var processBuckets: [String: ProcessMinute] = [:]
    private var seenThisMinute = Set<String>()
    private var launchdChildren = Set<String>()
    private var systemBucket: SystemMinute
    private var pending = Flush()

    public init(startedAt: Date) {
        self.startedAt = startedAt
        self.systemBucket = SystemMinute(minute: 0)
    }

    /// Feeds one sample. Returns whatever became final (completed minutes, newly seen executables).
    public mutating func ingest(time: Date, processes: [ProcessSample], system: SystemSample) -> Flush {
        let minute = max(0, Int(time.timeIntervalSince(startedAt) / 60))
        if minute != currentMinute {
            closeMinute()
            currentMinute = minute
            systemBucket = SystemMinute(minute: minute)
        }

        var elapsed: Double = 0
        var continuous = false
        if let lastTime {
            elapsed = time.timeIntervalSince(lastTime)
            continuous = elapsed > 0 && elapsed <= gapThreshold
        }
        let isBaseline = lastTime == nil || !continuous

        lastInterval = Interval(
            processCount: processes.count, memoryUsed: system.memoryUsed, memoryTotal: system.memoryTotal, gpuLoad: system.gpuLoad,
            batteryLevel: system.batteryLevel, thermalState: system.thermalState, seconds: continuous ? elapsed : 0)
        lastInterval.memoryPressure = system.memoryPressure
        recordSystem(system, elapsed: continuous ? elapsed : 0, previous: continuous ? lastSystem : nil)
        recordProcesses(
            processes, isBaseline: isBaseline, since: lastTime, frontmost: system.frontmostPID,
            elapsed: continuous ? elapsed : 0)

        if continuous { activeSeconds += elapsed }
        lastTime = time
        lastSystem = system

        defer { pending = Flush() }
        return pending
    }

    /// Closes the minute in progress. Call once when the session ends.
    public mutating func finish() -> Flush {
        closeMinute()
        defer { pending = Flush() }
        return pending
    }

    // MARK: -

    private mutating func closeMinute() {
        if systemBucket.samples > 0 { pending.system.append(systemBucket) }
        if !seenThisMinute.isEmpty { pending.seen.append((currentMinute, Array(seenThisMinute))) }
        seenThisMinute.removeAll(keepingCapacity: true)
        pending.processes.append(contentsOf: processBuckets.values.filter(Self.isWorthKeeping))
        processBuckets.removeAll(keepingCapacity: true)
    }

    /// Idle, tiny processes are the vast majority; storing a row per minute for each
    /// would cost far more than it tells.
    private static func isWorthKeeping(_ row: ProcessMinute) -> Bool {
        row.cpuNanos >= 5_000_000 || row.memoryMax >= 30 << 20 || row.launches > 0 || row.frontSamples > 0
    }

    private mutating func recordSystem(_ sample: SystemSample, elapsed: Double, previous: SystemSample?) {
        systemBucket.samples += 1
        systemBucket.activeSeconds += elapsed
        systemBucket.memorySum += sample.memoryUsed
        systemBucket.memoryMax = max(systemBucket.memoryMax, sample.memoryUsed)
        systemBucket.memoryTotal = sample.memoryTotal
        systemBucket.pressureMax = max(systemBucket.pressureMax, sample.memoryPressure)
        systemBucket.thermalMax = max(systemBucket.thermalMax, sample.thermalState)
        systemBucket.batteryLevel = sample.batteryLevel
        if sample.onBattery { systemBucket.batterySamples += 1 }
        if let gpu = sample.gpuLoad {
            systemBucket.gpuSum += gpu
            systemBucket.gpuMax = max(systemBucket.gpuMax, gpu)
            systemBucket.gpuSamples += 1
        }

        guard let previous else { return }
        let busy = Double(sample.cpuBusyTicks &- previous.cpuBusyTicks)
        let idle = Double(sample.cpuIdleTicks &- previous.cpuIdleTicks)
        if sample.cpuBusyTicks >= previous.cpuBusyTicks, busy + idle > 0 {
            let load = busy / (busy + idle)
            lastInterval.systemLoad = load
            // Weighted by time so uneven sampling does not skew the average.
            systemBucket.cpuBusySum += load * elapsed
            systemBucket.cpuBusyMax = max(systemBucket.cpuBusyMax, load)
        }
        let received = Self.counterDelta(from: previous.networkIn, to: sample.networkIn)
        let sent = Self.counterDelta(from: previous.networkOut, to: sample.networkOut)
        systemBucket.networkIn += received
        systemBucket.networkOut += sent
        if elapsed > 0 { lastInterval.networkRate = Double(received + sent) / elapsed }
    }

    /// Growth of a byte counter between two samples. macOS hands apps these counters cut to
    /// 32 bits, so on a busy link they wrap around every 4 GB; a small step "backwards" is a
    /// wrap, a large one is an interface restarting from zero (which is not traffic).
    static func counterDelta(from previous: UInt64, to current: UInt64) -> UInt64 {
        if current >= previous { return current - previous }
        let wrapped = current &+ (1 << 32) &- previous
        // More than 1 GB between two samples a few seconds apart is not believable as a wrap.
        return wrapped < (1 << 30) ? wrapped : 0
    }

    private mutating func recordProcesses(
        _ processes: [ProcessSample], isBaseline: Bool, since: Date?, frontmost: Int32?, elapsed: Double
    ) {
        var intervalCPU: [String: UInt64] = [:]
        /// One process of each executable that worked in this interval, to see whose it is.
        var worker: [String: ProcessSample] = [:]
        var frontApp: String?
        var byPID: [Int32: ProcessSample] = [:]
        byPID.reserveCapacity(processes.count)
        for process in processes { byPID[process.pid] = process }

        var alive = Set<ProcessKey>()
        alive.reserveCapacity(processes.count)
        var memoryNow: [String: (bytes: UInt64, count: Int)] = [:]
        let sinceSeconds = since?.timeIntervalSince1970 ?? .infinity

        for process in processes {
            let executable = process.path ?? "name:" + process.name
            let key = ProcessKey(pid: process.pid, startTime: process.startTime)
            alive.insert(key)
            seenThisMinute.insert(executable)
            if process.parentPID == 1, launchdChildren.insert(executable).inserted { pending.launchdChildren.append(executable) }

            if known.insert(executable).inserted {
                pending.newExecutables.append(ExecutableInfo(
                    key: executable,
                    name: process.path.map { ($0 as NSString).lastPathComponent } ?? process.name,
                    appPath: Self.appPath(for: process, in: byPID),
                    isTranslated: process.isTranslated,
                    hasMetrics: process.cpuTime != nil))
            }

            var bucket = processBuckets[executable] ?? ProcessMinute(executable: executable, minute: currentMinute)

            if let previous = tracked[key] {
                // After a pause (sleep) the difference spans unobserved time; start over from here.
                if !isBaseline, let now = process.cpuTime, let before = previous.cpuTime, now >= before {
                    bucket.cpuNanos += now - before
                    intervalCPU[executable, default: 0] += now - before
                    worker[executable] = process
                }
                if !isBaseline, let now = process.contextSwitches, let before = previous.contextSwitches, now >= before {
                    bucket.contextSwitches += now - before
                }
            } else if !isBaseline, process.startTime >= sinceSeconds - 1 {
                // Started since the last sample: all of its CPU time belongs to this interval.
                bucket.launches += 1
                if process.parentPID == 1 { bucket.launchdLaunches += 1 }
                bucket.cpuNanos += process.cpuTime ?? 0
                bucket.contextSwitches += process.contextSwitches ?? 0
            }
            tracked[key] = Tracked(cpuTime: process.cpuTime, contextSwitches: process.contextSwitches, executable: executable)

            if process.pid == frontmost {
                bucket.frontSamples += 1
                frontApp = Self.appPath(for: process, in: byPID) ?? executable
            }
            processBuckets[executable] = bucket

            var memory = memoryNow[executable] ?? (0, 0)
            memory.bytes += process.residentBytes ?? 0
            memory.count += 1
            memoryNow[executable] = memory
        }

        for (executable, memory) in memoryNow {
            guard var bucket = processBuckets[executable] else { continue }
            bucket.samples += 1
            bucket.memorySum += memory.bytes
            bucket.memoryMax = max(bucket.memoryMax, memory.bytes)
            bucket.processesMax = max(bucket.processesMax, memory.count)
            processBuckets[executable] = bucket
        }

        if elapsed > 0, let own = ownExecutable {
            lastInterval.ownLoad = Double(intervalCPU.removeValue(forKey: own) ?? 0) / 1e9 / elapsed
        }
        if elapsed > 0 {
            lastInterval.busiest = intervalCPU.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3).map { key, nanos in
                // Part of the app in front, or started from it: a build run in its terminal is the user's own work.
                let isFront = frontApp.map { front in
                    key == front || key.hasPrefix(front + "/") || worker[key].map { Self.appPath(for: $0, in: byPID) == front } == true
                } ?? false
                return Interval.Busy(key: key, load: Double(nanos) / 1e9 / elapsed, isFront: isFront)
            }
        }
        if elapsed > 0, let top = intervalCPU.max(by: { $0.value < $1.value }), top.value > 0 {
            lastInterval.topName = ProgramNames.display(top.key)
            lastInterval.topLoad = Double(top.value) / 1e9 / elapsed
        }

        if tracked.count != alive.count {
            tracked = tracked.filter { alive.contains($0.key) }
        }
    }

    /// The outermost `.app` containing the executable; failing that, the nearest ancestor's
    /// (so a compiler started from an editor is attributed to the editor).
    static func appPath(for process: ProcessSample, in byPID: [Int32: ProcessSample]) -> String? {
        var current: ProcessSample? = process
        var hops = 0
        while let candidate = current, hops < 12 {
            if let path = candidate.path, let range = path.range(of: ".app/") {
                return String(path[..<range.lowerBound]) + ".app"
            }
            // launchd adopts everything; attributing through it would be meaningless.
            guard candidate.parentPID > 1 else { return nil }
            current = byPID[candidate.parentPID]
            hops += 1
        }
        return nil
    }
}
