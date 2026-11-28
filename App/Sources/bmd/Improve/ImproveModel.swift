import AppKit
import BMDCore
import Observation

/// The IMPROVE section: one health verdict, a ranked to-do list and a settings checkup,
/// rebuilt from the machine's state, the stored DISK scans and the recent WATCH sessions.
@MainActor
@Observable
final class ImproveModel {
    enum Tab { case todo, checkup, earlier }

    private(set) var report: HealthReport?
    private(set) var changes = HealthChanges()
    private(set) var checkup: [CheckItem] = []
    private(set) var isRefreshing = false
    private(set) var updatedAt: Date?
    /// What the last press on REFRESH changed.
    private(set) var refreshNote: String?
    private(set) var errorMessage: String?
    var tab: Tab = .todo
    var expanded: String?
    var showsHardest = false
    /// Advice put off, by id, until the date.
    private(set) var snoozed: [String: Date]
    /// Settings the user has ticked off, by id.
    private(set) var checked: [String: Date]

    @ObservationIgnored private var pending = false
    /// What calls that arrived during a refresh asked for, carried into the pass after it.
    @ObservationIgnored private var pendingByHand = false
    @ObservationIgnored private var pendingCompletions: [(Bool) -> Void] = []
    @ObservationIgnored private var voice: MonsterVoice?
    @ObservationIgnored private var links: [String: String] = [:]
    private static let snoozeKey = "improve.snoozed", checkedKey = "improve.checked"
    static let snoozeDays = 7.0

    init() {
        snoozed = (UserDefaults.standard.dictionary(forKey: Self.snoozeKey) as? [String: Date]) ?? [:]
        checked = (UserDefaults.standard.dictionary(forKey: Self.checkedKey) as? [String: Date]) ?? [:]
        // The last verdict's mood, until the first refresh: the monster should not forget how it feels.
        rememberedHP = HealthLog(path: Self.logPath).load().first?.hp
    }

    nonisolated private static var logPath: String { AppData.path("health.json") }
    @ObservationIgnored private var rememberedHP: Int?

    // MARK: - Derived

    var mood: HealthMood {
        guard let report else { return HealthMood(hp: rememberedHP) }
        // Free space alone says little: no opinion before the first scan or session.
        if report.data.lastScan == nil, report.data.lastWatch == nil { return .unknown }
        return HealthMood(hp: report.hp)
    }

    /// Nil until there is something to judge by.
    var hp: Int? { mood == .unknown ? nil : report?.hp }

    var visibleAdvice: [Advice] {
        let now = Date()
        return report?.advice.filter { advice in snoozed[advice.id].map { $0 <= now } ?? true } ?? []
    }
    var hiddenCount: Int { (report?.advice.count ?? 0) - visibleAdvice.count }
    var openChecks: Int { checkup.filter { !$0.isSettled }.count }

    func count(_ impact: AdviceImpact) -> Int { visibleAdvice.filter { $0.impact == impact }.count }

    func isNew(_ advice: Advice) -> Bool { changes.new.contains(advice.id) }

    /// What earlier sessions saw and the last one did not.
    var earlier: [EarlierItem] { report?.earlier ?? [] }

    /// What the monster says: how it feels, and what it would like most.
    var speech: [String] {
        guard let voice else { return [] }
        var lines = [voice.line(mood: mood)]
        // A big change is what there is to talk about.
        if let delta = changes.hpDelta, abs(delta) >= 10, let since = changes.since {
            lines[0] = ((delta > 0 ? voice.improved : voice.worse)
                .replacingOccurrences(of: "{delta}", with: "\(abs(delta))").replacingOccurrences(of: "{since}", with: since.dayText))
        }
        if let ask = voice.ask(for: visibleAdvice) {
            lines.append(ask)
        } else if earlier.contains(where: \.isSuspicious) {
            lines.append(voice.watchful)
        }
        return lines.filter { !$0.isEmpty }
    }

    // MARK: - Refresh

    private struct Outcome: Sendable {
        var report: HealthReport
        var changes: HealthChanges
        var checkup: [CheckItem]
        var voice: MonsterVoice
        var links: [String: String]
    }

    /// Rebuilds the verdict. Calls that arrive while one runs are folded into one more pass.
    ///
    /// - Parameters:
    ///   - byHand: says afterwards what changed, so that a press is never without an answer.
    ///   - completion: told whether there is advice that was not there before.
    func refresh(watch: WatchModel, byHand: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard !isRefreshing else {
            pending = true
            pendingByHand = pendingByHand || byHand
            if let completion { pendingCompletions.append(completion) }
            return
        }
        isRefreshing = true
        let before = report
        let checked = checked
        Task {
            let digests = await watch.digests()
            let built = await Task.detached(priority: .userInitiated) { () -> Result<Outcome, Error> in
                Result {
                    let home = SystemInfo.realHomePath
                    let catalog = try ImproveCatalog.bundled()
                    let snapshot = SystemSnapshot.live()
                    let checkup = Checkup.evaluate(catalog.checkup, probe: .live(), snapshot: snapshot, done: checked)
                    var inputs = HealthInputs(
                        snapshot: snapshot, scans: ScanHistory(path: DiskModel.historyPath).load(), watches: digests,
                        launchItems: LaunchItems.scan(homePath: home), homePath: home)
                    inputs.backgroundApps = BackgroundApps.scan(homePath: home)
                    inputs.running = LiveProcessProbe.runningExecutables()
                    inputs.settingsProblems = checkup.filter { item in
                        if case .fix = item.status { return !item.id.hasPrefix("battery.") }
                        return false
                    }.count
                    inputs.exists = { path in FileManager.default.fileExists(atPath: path) || !Self.canSee(path) }
                    let report = HealthEngine(catalog: catalog).evaluate(inputs)
                    let changes = HealthLog(path: Self.logPath).record(report)
                    return Outcome(report: report, changes: changes, checkup: checkup, voice: catalog.voice, links: catalog.settings)
                }
            }.value
            switch built {
            case .success(let outcome):
                report = outcome.report
                changes = outcome.changes
                checkup = outcome.checkup
                voice = outcome.voice
                links = outcome.links
                errorMessage = nil
            case .failure(let error):
                errorMessage = "bmd could not build its advice: \(error.localizedDescription)"
            }
            updatedAt = Date()
            isRefreshing = false
            // An automatic pass leaves the answer to the last press alone.
            if byHand { refreshNote = Self.note(from: before, to: report) }
            completion?(!Set(report?.advice.map(\.id) ?? []).isSubset(of: before?.advice.map(\.id) ?? []))
            if pending {
                let byHand = pendingByHand, completions = pendingCompletions
                pending = false
                pendingByHand = false
                pendingCompletions = []
                refresh(watch: watch, byHand: byHand) { hasNews in completions.forEach { $0(hasNews) } }
            }
        }
    }

    /// `HP 50 > 94`, `1 tip gone` or `nothing changed`.
    private static func note(from before: HealthReport?, to after: HealthReport?) -> String? {
        guard let before, let after else { return nil }
        var parts: [String] = []
        if let old = before.hp, let new = after.hp, old != new { parts.append("HP \(old) > \(new)") }
        let old = Set(before.advice.map(\.id)), new = Set(after.advice.map(\.id))
        func tips(_ count: Int) -> String { "\(count) tip\(count == 1 ? "" : "s")" }
        if !old.subtracting(new).isEmpty { parts.append("\(tips(old.subtracting(new).count)) gone") }
        if !new.subtracting(old).isEmpty { parts.append("\(tips(new.subtracting(old).count)) new") }
        return parts.isEmpty ? "nothing changed" : parts.joined(separator: ", ")
    }

    /// "Not there" means something only where bmd can look: inside the sandbox an unreadable
    /// folder hides its files.
    nonisolated private static func canSee(_ path: String) -> Bool {
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if FileManager.default.fileExists(atPath: folder) { return FileManager.default.isReadableFile(atPath: folder) }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return true
    }

    func settingsURL(_ name: String) -> String? { links[name] }

    // MARK: - Actions

    func snooze(_ advice: Advice) {
        snoozed[advice.id] = Date().addingTimeInterval(Self.snoozeDays * 86_400)
        UserDefaults.standard.set(snoozed, forKey: Self.snoozeKey)
        expanded = nil
    }

    func showHidden() {
        snoozed = [:]
        UserDefaults.standard.set(snoozed, forKey: Self.snoozeKey)
    }

    /// Ticks a setting off, or takes the tick back.
    func toggle(_ item: CheckItem) {
        switch item.status {
        case .open: checked[item.id] = Date()
        case .done: checked[item.id] = nil
        case .good, .fix: return
        }
        UserDefaults.standard.set(checked, forKey: Self.checkedKey)
        if let index = checkup.firstIndex(where: { $0.id == item.id }) {
            checkup[index].status = checked[item.id].map { .done($0) } ?? .open
        }
    }

    // MARK: - Design snapshots

    func loadSample(
        _ report: HealthReport, expanded: String? = nil, tab: Tab = .todo, changes: HealthChanges = HealthChanges(), checkup: [CheckItem] = []
    ) {
        self.report = report
        self.expanded = expanded
        self.tab = tab
        self.changes = changes
        self.checkup = checkup
        snoozed = [:]
        let catalog = try? ImproveCatalog.bundled()
        voice = catalog?.voice
        links = catalog?.settings ?? [:]
        updatedAt = Date()
    }
}

extension HealthMood {
    var title: String {
        switch self {
        case .unknown: "GETTING TO KNOW YOUR MAC"
        case .great: "IN GREAT SHAPE"
        case .fine: "DOING FINE"
        case .tired: "COULD USE SOME CARE"
        case .sick: "NEEDS ATTENTION"
        }
    }
}
