import AppKit
import BMDCore
import Observation
import ServiceManagement

@MainActor
@Observable
final class WatchModel {
    /// What the WATCH section shows: the hub (start controls and history), the live view of the
    /// running session, or one session's report.
    enum Phase { case hub, live, report }

    enum Duration: CaseIterable, Identifiable {
        case tenMinutes, hour, day, untilStopped
        var id: Self { self }
        var title: String {
            switch self {
            case .tenMinutes: "10 MIN"
            case .hour: "1 HOUR"
            case .day: "1 DAY"
            case .untilStopped: "UNTIL STOPPED"
            }
        }
        var seconds: Double? {
            switch self {
            case .tenMinutes: 600
            case .hour: 3600
            case .day: 86_400
            case .untilStopped: nil
            }
        }
    }

    private(set) var phase: Phase = .hub
    private(set) var isRunning = false
    private(set) var status: WatchSession.Status?
    private(set) var terminal: [String] = []
    private(set) var sessions: [SessionRecord] = []
    private(set) var report: WatchReport?
    private(set) var errorMessage: String?
    /// A finished session's report is waiting and has findings that need attention.
    private(set) var hasUnseenAlert = false
    /// A finished session's report has not been opened yet.
    private(set) var unseenSession: Int64?
    private(set) var monsterFrame = 0
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// How much of the running session the live report covers.
    enum LiveScope: CaseIterable, Identifiable {
        case recent, session
        var id: Self { self }
        var title: String { self == .recent ? "LAST 5 MIN" : "WHOLE SESSION" }
        var minutes: Int? { self == .recent ? 5 : nil }
    }

    /// Report on the running session so far, rebuilt about once a minute while the live view is open.
    private(set) var liveReport: WatchReport?
    private(set) var liveUpdatedAt: Date?
    var liveScope: LiveScope = .recent {
        didSet { if liveScope != oldValue { refreshLive(force: true) } }
    }
    @ObservationIgnored private var liveBuilding = false
    @ObservationIgnored private var runningSession: Int64?

    var duration: Duration = .hour
    var expandedFinding: String?
    var expandedApp: String?

    @ObservationIgnored private var store: WatchStore?
    /// Called when a session ends, so IMPROVE can update.
    @ObservationIgnored var onSessionFinished: (() -> Void)?
    /// Called when the running session has stored another minute, with the minutes so far.
    @ObservationIgnored var onMinuteStored: ((Int) -> Void)?
    @ObservationIgnored private var storedMinutes = 0
    @ObservationIgnored private var session: WatchSession?
    /// Digests of finished sessions; they never change, so they are built once.
    @ObservationIgnored private var digestCache: [Int64: WatchDigest] = [:]
    @ObservationIgnored private var animation: Task<Void, Never>?

    /// The menu bar monster is shown while watching and until a finished report is opened.
    var showsMenuBarItem: Bool { isRunning || unseenSession != nil }

    init() {
        do {
            try FileManager.default.createDirectory(atPath: AppData.folder, withIntermediateDirectories: true)
            let store = try WatchStore(path: AppData.path("watch.sqlite"))
            try store.closeInterruptedSessions()
            try store.purgeSessions(olderThan: Date().addingTimeInterval(-30 * 86_400))
            self.store = store
            sessions = (try? store.sessions()) ?? []
        } catch {
            errorMessage = "bmd could not open its session store: \(error.localizedDescription)"
        }
    }

    // MARK: - Session

    func start() {
        guard let store, !isRunning else { return }
        let session = WatchSession(store: store, configuration: .init(plannedSeconds: duration.seconds))
        self.session = session
        status = nil
        report = nil
        unseenSession = nil
        hasUnseenAlert = false
        terminal = ["> bmd watch --for \(duration.title.lowercased())", "> sampling every 5 s"]
        isRunning = true
        liveReport = nil
        liveUpdatedAt = nil
        storedMinutes = 0
        phase = .live
        startAnimation()

        Task {
            do {
                let id = try await session.start()
                runningSession = id
                for await status in await session.statusUpdates() {
                    self.status = status
                    tick(status)
                    refreshLive()
                    let minutes = Int(status.activeSeconds / 60)
                    if minutes > storedMinutes {
                        storedMinutes = minutes
                        onMinuteStored?(minutes)
                    }
                }
                runningSession = nil
                await finished(id)
            } catch {
                errorMessage = "Watching could not start: \(error.localizedDescription)"
                isRunning = false
                phase = .hub
            }
        }
    }

    func stop() {
        guard let session else { return }
        Task { await session.stop() }
    }

    private func tick(_ status: WatchSession.Status) {
        let interval = status.interval
        let time = Date().formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "en_GB")))
        var line = "> \(time) cpu \(Format.percent(interval.systemLoad * 100)) mem \(Format.bytes(interval.memoryUsed))"
        if let top = interval.topName { line += " top \(top) \(Format.percent(interval.topLoad * 100))" }
        terminal.append(line)
        if terminal.count > 60 { terminal.removeFirst(terminal.count - 60) }
    }

    private func finished(_ id: Int64) async {
        // Let the last signature checks land before the report is built.
        await session?.stop()
        session = nil
        animation?.cancel()
        isRunning = false
        sessions = (try? store?.sessions()) ?? []
        onSessionFinished?()
        let built = await buildReport(id)
        let watching = phase == .live && NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if watching, let built {
            // The user was looking at the live view: go straight to the result.
            show(built)
        } else {
            // Otherwise leave them where they are; the new session is marked in the history
            // and the monster stays in the menu bar until the report is opened.
            unseenSession = id
            hasUnseenAlert = built?.findings.contains { $0.severity == .attention } ?? false
            if phase == .live { phase = .hub }
        }
    }

    private func show(_ report: WatchReport) {
        self.report = report
        expandedFinding = nil
        expandedApp = nil
        if report.session.id == unseenSession {
            unseenSession = nil
            hasUnseenAlert = false
        }
        phase = .report
    }

    func showLive() {
        guard isRunning else { return }
        phase = .live
        refreshLive(force: true)
    }

    /// Rebuilds the live report when it is being looked at and is more than a minute old.
    /// Data reaches the store once per completed minute, so refreshing faster would show nothing new.
    func refreshLive(force: Bool = false) {
        guard isRunning, phase == .live, !liveBuilding, let id = runningSession else { return }
        if !force, let last = liveUpdatedAt, Date().timeIntervalSince(last) < 60 { return }
        // Nothing is stored before the first minute completes.
        guard (status?.activeSeconds ?? 0) >= 60 else { return }
        liveBuilding = true
        let scope = liveScope
        Task {
            let built = await buildReport(id, lastMinutes: scope.minutes)
            liveBuilding = false
            guard isRunning, scope == liveScope else { return }
            liveReport = built
            liveUpdatedAt = Date()
        }
    }

    func showHub() {
        report = nil
        phase = .hub
    }

    // MARK: - Reports

    func open(_ record: SessionRecord) {
        Task {
            if let built = await buildReport(record.id) { show(built) }
        }
    }

    /// Finished sessions, newest first.
    var history: [SessionRecord] { sessions.filter { $0.endedAt != nil } }

    func delete(_ record: SessionRecord) {
        if record.id == unseenSession {
            unseenSession = nil
            hasUnseenAlert = false
        }
        try? store?.deleteSession(record.id)
        sessions = (try? store?.sessions()) ?? []
    }

    private func buildReport(_ id: Int64, lastMinutes: Int? = nil) async -> WatchReport? {
        guard let store else { return nil }
        let own = Bundle.main.executablePath
        // What is usual needs the other sessions; a live window of minutes is not compared.
        let others = lastMinutes == nil ? await digests() : []
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? store.load(session: id, lastMinutes: lastMinutes), !data.systemMinutes.isEmpty,
                  let catalog = try? WatchCatalog.bundled() else { return nil }
            let home = SystemInfo.realHomePath
            var builder = ReportBuilder(catalog: catalog, homePath: home, ownExecutablePath: own)
            builder.launchItems = LaunchItems.scan(homePath: home)
            builder.signing = { LiveSignatureProbe().status(ofExecutableAt: $0) }
            builder.fileCreated = SystemInfo.creationDate(of:)
            var report = builder.build(data, lastMinutes: lastMinutes)
            report.compare(with: others)
            return report
        }.value
    }

    /// Digests of recent sessions, the running one included, for IMPROVE.
    func digests() async -> [WatchDigest] {
        guard let store else { return [] }
        let own = Bundle.main.executablePath, known = digestCache, running = runningSession
        let digests = await Task.detached(priority: .utility) {
            HealthData.digests(store: store, homePath: SystemInfo.realHomePath, ownExecutable: own, known: known, running: running)
        }.value
        digestCache = Dictionary(digests.filter { !$0.isRunning }.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        return digests
    }

    /// Opens the report of a session by id, if it still exists.
    func open(sessionID: Int64) {
        if let record = history.first(where: { $0.id == sessionID }) { open(record) } else { showHub() }
    }

    /// Starts a session of about the given length (10 minutes or an hour).
    func start(minutes: Int) {
        duration = minutes <= 10 ? .tenMinutes : .hour
        showHub()
        start()
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Login item

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "Could not change the login setting: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Monster

    private func startAnimation() {
        animation?.cancel()
        animation = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1), tolerance: .seconds(0.5))
                self?.monsterFrame += 1
            }
        }
    }

    /// The menu bar monster: alert when a report needs attention, otherwise in its mood.
    func menuSprite(_ mood: HealthMood) -> Sprite {
        if hasUnseenAlert { return Monster.alert }
        let poses = mood == .unknown ? HealthMood.fine.poses : mood.poses
        return poses[monsterFrame % poses.count].sprite
    }

    /// The WATCH tab's landing page: the running session live, otherwise start and history.
    func showHome() {
        if isRunning { showLive() } else { showHub() }
    }
}

// MARK: - Design snapshots

extension WatchModel {
    /// Puts the model into a given state with sample data, for rendering screens offline.
    func loadSample(
        _ phase: Phase, running: Bool = false, report: WatchReport? = nil, sessions: [SessionRecord] = [],
        expandedFinding: String? = nil
    ) {
        self.phase = phase
        self.report = report
        self.sessions = sessions
        self.expandedFinding = expandedFinding
        errorMessage = nil
        isRunning = running
        liveReport = running ? report : nil
        liveUpdatedAt = running && report != nil ? Date().addingTimeInterval(-25) : nil
        unseenSession = sessions.first?.id
        if running {
            status = WatchSession.Status(
                sessionID: 1, startedAt: Date(), activeSeconds: 2713, plannedSeconds: 3600,
                interval: .init(processCount: 441, systemLoad: 0.13, memoryUsed: 6_100_000_000, topName: "Messenger", topLoad: 0.17, ownLoad: 0.006),
                isFinished: false)
            terminal = [
                "> bmd watch --for 1 hour", "> sampling every 5 s", "> 14:02:01 cpu 13% mem 5.7 GB top Messenger 17%",
                "> 14:02:06 cpu 21% mem 5.8 GB top Editor Helper 34%", "> 14:02:11 cpu 12% mem 5.8 GB top Messenger 16%",
                "> 14:02:16 cpu 14% mem 5.8 GB top Browser Helper 9.1%",
            ]
        }
    }
}
