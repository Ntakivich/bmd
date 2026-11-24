import Foundation

/// Runs one WATCH session: samples on a timer, folds samples into minutes, persists them.
public actor WatchSession {
    public struct Configuration: Sendable {
        public var interval: TimeInterval = 5
        public var ownExecutable: String? = LiveProcessProbe.ownExecutable
        /// Slower sampling on battery to keep bmd's own energy cost low.
        public var batteryInterval: TimeInterval = 10
        /// Active time after which the session ends by itself; nil runs until stopped.
        public var plannedSeconds: Double?

        public init(plannedSeconds: Double? = nil) {
            self.plannedSeconds = plannedSeconds
        }
    }

    public struct Status: Sendable, Equatable {
        public var sessionID: Int64
        public var startedAt: Date
        public var activeSeconds: Double
        public var plannedSeconds: Double?
        public var interval: ActivityRecorder.Interval
        public var isFinished: Bool

        public init(
            sessionID: Int64, startedAt: Date, activeSeconds: Double, plannedSeconds: Double?,
            interval: ActivityRecorder.Interval, isFinished: Bool
        ) {
            self.sessionID = sessionID
            self.startedAt = startedAt
            self.activeSeconds = activeSeconds
            self.plannedSeconds = plannedSeconds
            self.interval = interval
            self.isFinished = isFinished
        }
    }

    private let store: WatchStore
    private let processProbe: any ProcessProbe
    private let systemProbe: any SystemProbe
    private let signatureProbe: any SignatureProbe
    private let configuration: Configuration

    private var recorder: ActivityRecorder?
    private var sessionID: Int64?
    private var loop: Task<Void, Never>?
    private var signing: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<Status>.Continuation] = [:]

    public init(
        store: WatchStore,
        configuration: Configuration = Configuration(),
        processProbe: any ProcessProbe = LiveProcessProbe(),
        systemProbe: any SystemProbe = LiveSystemProbe(),
        signatureProbe: any SignatureProbe = LiveSignatureProbe()
    ) {
        self.store = store
        self.configuration = configuration
        self.processProbe = processProbe
        self.systemProbe = systemProbe
        self.signatureProbe = signatureProbe
    }

    public var isRunning: Bool { loop != nil }

    /// Status after every sample; finishes when the session ends.
    public func statusUpdates() -> AsyncStream<Status> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    @discardableResult
    public func start(at date: Date = Date()) throws -> Int64 {
        if let sessionID { return sessionID }
        let id = try prepare(at: date)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let delay = await self.tick(at: Date()) else { return }
                try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay / 5))
            }
        }
        return id
    }

    private func prepare(at date: Date) throws -> Int64 {
        let id = try store.createSession(startedAt: date, plannedSeconds: configuration.plannedSeconds)
        sessionID = id
        recorder = ActivityRecorder(startedAt: date)
        recorder?.ownExecutable = configuration.ownExecutable
        return id
    }

    /// Opens a session without starting the timer, so a test can call `tick(at:)` itself.
    func startForTesting(at date: Date) throws -> Int64 {
        try prepare(at: date)
    }

    /// Takes one sample. Returns the delay until the next one, or nil when the session ended.
    /// Exposed so tests can drive a session with their own clock.
    @discardableResult
    public func tick(at time: Date) -> TimeInterval? {
        guard var recorder, let sessionID else { return nil }
        let system = systemProbe.sample()
        let flush = recorder.ingest(time: time, processes: processProbe.processes(), system: system)
        self.recorder = recorder
        persist(flush, sessionID: sessionID, activeSeconds: recorder.activeSeconds)
        publish(recorder, sessionID: sessionID, finished: false)

        if let planned = configuration.plannedSeconds, recorder.activeSeconds >= planned {
            finish(at: time)
            return nil
        }
        return system.onBattery ? configuration.batteryInterval : configuration.interval
    }

    /// Ends the session and writes everything still in memory.
    public func stop(at date: Date = Date()) async {
        loop?.cancel()
        finish(at: date)
        await signing?.value
    }

    private func finish(at date: Date) {
        guard var recorder, let sessionID else { return }
        let flush = recorder.finish()
        persist(flush, sessionID: sessionID, activeSeconds: recorder.activeSeconds)
        try? store.endSession(sessionID, endedAt: date, activeSeconds: recorder.activeSeconds)
        publish(recorder, sessionID: sessionID, finished: true)
        for continuation in continuations.values { continuation.finish() }
        continuations.removeAll()
        self.recorder = nil
        loop = nil
    }

    private func persist(_ flush: ActivityRecorder.Flush, sessionID: Int64, activeSeconds: Double) {
        guard !flush.isEmpty else { return }
        try? store.write(flush, session: sessionID, activeSeconds: activeSeconds)

        // Signature checks cost milliseconds each and there are hundreds at the start:
        // do them in the background, one batch after another.
        let paths = flush.newExecutables.map(\.key).filter { $0.hasPrefix("/") }
        guard !paths.isEmpty else { return }
        let previous = signing
        let store = store
        let probe = signatureProbe
        signing = Task.detached(priority: .utility) {
            await previous?.value
            for path in paths {
                try? store.setSigning(probe.status(ofExecutableAt: path), executable: path, session: sessionID)
            }
        }
    }

    private func publish(_ recorder: ActivityRecorder, sessionID: Int64, finished: Bool) {
        let status = Status(
            sessionID: sessionID, startedAt: recorder.startedAt, activeSeconds: recorder.activeSeconds,
            plannedSeconds: configuration.plannedSeconds, interval: recorder.lastInterval, isFinished: finished)
        for continuation in continuations.values { continuation.yield(status) }
    }
}
