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
    /// macOS keeps bmd's login item switched off until the person allows it in System Settings.
    private(set) var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    /// What is going on right now, said in words; updated with every sample.
    private(set) var hints: [LiveHint] = []
    @ObservationIgnored private lazy var hinter: LiveHints? = {
        guard let catalog = try? WatchCatalog.bundled() else { return nil }
        var hints = LiveHints(catalog: catalog)
        let cache = SigningCache()
        hints.signing = { path in cache.status(path) }
        return hints
    }()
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
        didSet {
            guard liveScope != oldValue else { return }
            // The old report covers the other scope: better nothing than the wrong one.
            liveReport = nil
            refreshLive(force: true)
        }
    }
    /// The samples of the last five minutes, oldest first: what the live charts draw.
    private(set) var recent: [LivePoint] = []
    struct LivePoint {
        var time: Date
        var interval: ActivityRecorder.Interval
    }
    @ObservationIgnored private var liveBuilding = false
    @ObservationIgnored private var openRequest = 0
    /// A session about to be deleted, waiting for the person to confirm.
    var deleting: SessionRecord?
    @ObservationIgnored private var runningSession: Int64?

    var duration: Duration = .hour
    var expandedFinding: String?
    var expandedApp: String?
    /// The heaviest apps that need no attention are folded away until asked for.
    var showsAllApps = false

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
        recent = []
        hints = []
        storedMinutes = 0
        errorMessage = nil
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
                animation?.cancel()
                self.session = nil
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
        // The closing update repeats the last sample, and the first has nothing to compare with.
        if interval.seconds > 0, !status.isFinished {
            recent.append(LivePoint(time: Date(), interval: interval))
            recent.removeAll { Date().timeIntervalSince($0.time) > 300 }
            hints = hinter?.hints(recent.map(\.interval)) ?? []
        }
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
        hints = []
        sessions = (try? store?.sessions()) ?? []
        onSessionFinished?()
        let built = await buildReport(id)
        // Building takes a moment; a new session started meanwhile owns the screen now.
        guard !isRunning else {
            unseenSession = id
            hasUnseenAlert = built?.findings.contains { $0.severity == .attention } ?? false
            return
        }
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
        showsAllApps = false
        if report.session.id == unseenSession {
            unseenSession = nil
            hasUnseenAlert = false
        }
        phase = .report
    }

    /// What bmd itself used over the last minute, interface included. One sample would mostly
    /// show whether the pointer or the scroll wheel moved just then.
    var ownLoad: Double? {
        let minute = recent.filter { Date().timeIntervalSince($0.time) <= 65 }
        let seconds = minute.reduce(0) { $0 + $1.interval.seconds }
        guard seconds > 0 else { return nil }
        return minute.reduce(0) { $0 + $1.interval.ownLoad * $1.interval.seconds } / seconds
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
            // The scope changed while it was being built: build the one now asked for.
            guard scope == liveScope else { refreshLive(force: true); return }
            guard isRunning, id == runningSession else { return }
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
        openRequest += 1
        let request = openRequest, from = phase
        Task {
            // Only the last click counts, and only if nothing else was opened in between.
            if let built = await buildReport(record.id), request == openRequest, phase == from { show(built) }
        }
    }

    /// Finished sessions, newest first.
    var history: [SessionRecord] { sessions.filter { $0.endedAt != nil } }

    func delete(_ record: SessionRecord) {
        deleting = nil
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
        if isRunning, sessionID == runningSession { return showLive() }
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

    /// The switch follows what macOS says, never what was asked: a login item the person turned
    /// off in System Settings stays off until they turn it on there, and `register()` says nothing.
    func setLaunchAtLogin(_ enabled: Bool) {
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            errorMessage = nil
        } catch {
            errorMessage = "Could not change the login setting: \(error.localizedDescription)"
        }
        refreshLoginItem()
        if enabled, loginNeedsApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// Read again when bmd comes to the front: the person may have changed it in System Settings.
    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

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
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return poses[0].sprite }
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
        expandedFinding: String? = nil, showsAllApps: Bool = false, expandedApp: String? = nil
    ) {
        self.phase = phase
        self.showsAllApps = showsAllApps
        self.expandedApp = expandedApp
        self.report = report
        self.sessions = sessions
        self.expandedFinding = expandedFinding
        errorMessage = nil
        isRunning = running
        liveReport = running ? report : nil
        liveUpdatedAt = running && report != nil ? Date().addingTimeInterval(-25) : nil
        unseenSession = sessions.first?.id
        if running {
            hints = [
                LiveHint(tone: .warning, title: "mediaanalysisd keeps 2.1 cores busy for 4 min",
                         detail: (try? WatchCatalog.bundled().systemWorker("mediaanalysisd")?.advice) ?? ""),
                LiveHint(tone: .note, title: "The Mac is warm", detail: "Normal under load; it slows down only when it gets hot."),
            ]
            status = WatchSession.Status(
                sessionID: 1, startedAt: Date(), activeSeconds: 2713, plannedSeconds: 3600,
                interval: .init(processCount: 441, systemLoad: 0.13, memoryUsed: 6_100_000_000, topName: "Messenger", topLoad: 0.17, ownLoad: 0.006),
                isFinished: false)
            recent = (0..<60).map { step in
                let wave = abs(sin(Double(step) / 6)), burst = step % 17 == 0
                return LivePoint(time: Date().addingTimeInterval(Double(step - 60) * 5), interval: .init(
                    processCount: 441, systemLoad: burst ? 0.72 : 0.12 + 0.2 * wave, memoryUsed: 6_100_000_000, ownLoad: 0.006,
                    memoryTotal: 8 << 30, gpuLoad: 0.3 + 0.5 * wave, networkRate: burst ? 900_000 : 40_000, batteryLevel: 81 - step / 20, seconds: 5))
            }
            terminal = [
                "> bmd watch --for 1 hour", "> sampling every 5 s", "> 14:02:01 cpu 13% mem 5.7 GB top Messenger 17%",
                "> 14:02:06 cpu 21% mem 5.8 GB top Editor Helper 34%", "> 14:02:11 cpu 12% mem 5.8 GB top Messenger 16%",
                "> 14:02:16 cpu 14% mem 5.8 GB top Browser Helper 9.1%",
            ]
        }
    }
}

/// Who signed each program, looked up once: the live hints ask with every sample.
private final class SigningCache: @unchecked Sendable {
    private var known: [String: SigningStatus] = [:]
    private let lock = NSLock()

    private var asked = Set<String>()

    /// Never waits: a signature check can take a moment, so it runs in the background and the
    /// answer is there for the next sample, five seconds later.
    func status(_ path: String) -> SigningStatus {
        let (status, isNew) = lock.withLock { (known[path], asked.insert(path).inserted) }
        if let status { return status }
        if isNew {
            Task.detached(priority: .utility) { [self] in
                let status = LiveSignatureProbe().status(ofExecutableAt: path)
                lock.withLock { known[path] = status }
            }
        }
        return .unknown
    }
}
