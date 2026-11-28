import AppKit
import BMDCore
import Observation

@MainActor
@Observable
final class DiskModel {
    enum Phase { case needsAccess, ready, scanning, results }

    struct TrashSummary {
        var freed: Int64
        var moved: Int
        var failures: [TrashOutcome]
    }

    private(set) var phase: Phase = .needsAccess
    private(set) var grantedPath: String?
    private(set) var terminal: [String] = []
    private(set) var progress = ScanProgress()
    private(set) var findings: [DiskFinding] = []
    private(set) var skippedCount = 0
    private(set) var scannedBytes: Int64 = 0
    /// Space in use on the whole volume, for context next to what was scanned.
    private(set) var volumeUsedBytes: Int64?
    private(set) var errorMessage: String?
    enum Filter: Equatable {
        case label(DiskLabel)
        /// Leftovers of removed apps and apps not used for months.
        case apps
        /// Duplicate files and second copies of apps.
        case duplicates
    }

    /// Findings of one app shown together, e.g. everything JetBrains left behind.
    struct OwnerGroup: Identifiable {
        let owner: String
        let items: [DiskFinding]
        var id: String { owner }
        var total: Int64 { items.reduce(0) { $0 + $1.size } }
        /// Safe when everything bmd can move is; items in system folders are only pointed at.
        var label: DiskLabel {
            let movable = items.filter(\.trashable)
            return !movable.isEmpty && movable.allSatisfy { $0.label == .safe } ? .safe : .attention
        }
        var systemCount: Int { items.filter { !$0.trashable }.count }
        var lastUsed: Date? { items.compactMap { $0.lastUsed ?? $0.modified }.max() }
        var trashablePaths: Set<String> { Set(items.filter(\.trashable).map(\.path)) }
    }

    struct Group {
        let category: String
        let total: Int64
        /// Findings with an owner, grouped by it; largest first.
        let owners: [OwnerGroup]
        /// Findings without an owner.
        let items: [DiskFinding]
    }

    static let appCategories: Set<String> = ["App leftovers", "Unused apps"]
    static let duplicateCategories: Set<String> = ["Duplicate files", "Duplicate apps"]

    /// Called with each scan's summary once it is stored, so IMPROVE can update.
    @ObservationIgnored var onScanSummary: (() -> Void)?

    var selected = Set<String>()
    var filter: Filter?
    var expanded: String?
    /// Owner groups opened to show their items.
    var expandedOwners = Set<String>()
    var isConfirmingTrash = false
    /// What the confirmation is about when it is not the selection (a row's own TRASH button),
    /// so that cancelling leaves the person's ticks as they were.
    private(set) var trashTargets: [DiskFinding]?
    /// Reopening bmd ends a running WATCH session; set by the app.
    @ObservationIgnored var isWatching: () -> Bool = { false }

    /// Asks before moving `targets` (or the selection) to the Trash.
    func confirmTrash(_ targets: [DiskFinding]? = nil) {
        trashTargets = targets
        isConfirmingTrash = true
    }

    func cancelTrash() {
        isConfirmingTrash = false
        trashTargets = nil
    }

    var findingsToTrash: [DiskFinding] { trashTargets ?? selectedFindings }
    var trashSummary: TrashSummary?

    /// What grew since an earlier scan of the same folder.
    private(set) var changes: ScanChanges?
    private(set) var trashBytes: Int64?
    /// Which file or folder each trashable finding was at scan time; see `Trasher`.
    @ObservationIgnored private(set) var fileIDs: [String: UInt64] = [:]
    /// The last scan stayed out of the places macOS asks about.
    private(set) var wasQuiet = false
    let fullDisk = FullDiskAccess()

    @ObservationIgnored let access = FolderAccess()
    @ObservationIgnored private var cancellation: ScanCancellation?

    init() {
        grantedPath = access.path
        phase = grantedPath == nil ? .needsAccess : .ready
        fullDisk.check(granted: grantedPath)
    }

    // MARK: - Derived

    var visibleFindings: [DiskFinding] {
        switch filter {
        case nil: findings
        case .label(let label): findings.filter { $0.label == label }
        case .apps: findings.filter { Self.appCategories.contains($0.category) }
        case .duplicates: findings.filter { Self.duplicateCategories.contains($0.category) }
        }
    }

    var appCount: Int { findings.filter { Self.appCategories.contains($0.category) }.count }
    var duplicateCount: Int { findings.filter { Self.duplicateCategories.contains($0.category) }.count }

    /// Where scan summaries are kept for IMPROVE.
    nonisolated static var historyPath: String { AppData.path("scans.json") }
    /// Apps seen installed, so that what they leave behind is recognised once they are gone.
    nonisolated static var appHistoryPath: String { AppData.path("apps.json") }

    /// Shows a slice of the results: scans first when there are none yet.
    func focus(_ focus: DiskFocus) {
        switch focus {
        case .safe: filter = .label(.safe)
        case .apps: filter = .apps
        case .duplicates: filter = .duplicates
        case .all: filter = nil
        }
        if phase == .ready { rescan() }
    }

    /// Scans again the way it was chosen before. Without Full Disk Access a first scan raises
    /// questions from macOS, so that one is left to the buttons that say so.
    func rescan() {
        fullDisk.check(granted: grantedPath)
        switch phase {
        case .results: scan(quiet: wasQuiet && fullDisk.state != .on)
        case .ready: if fullDisk.state == .on { scan() }
        case .needsAccess, .scanning: break
        }
    }

    /// There are results to go back to from the setup screen.
    private(set) var hasResults = false

    /// The setup screen, where access is changed and the kind of scan chosen.
    func showSetup() {
        guard phase == .results else { return }
        isConfirmingTrash = false
        fullDisk.check(granted: grantedPath)
        phase = .ready
    }

    func showResults() {
        if hasResults, phase == .ready { phase = .results }
    }

    /// A scan that leaves nothing out; without Full Disk Access the setup screen says what that means first.
    func fullScan() {
        fullDisk.check(granted: grantedPath)
        if fullDisk.state == .on { scan() } else { showSetup() }
    }

    /// Findings grouped by category, largest group first; within a category, findings of
    /// the same app are grouped by owner.
    var groups: [Group] {
        Dictionary(grouping: visibleFindings, by: \.category)
            .map { category, items in
                let owned = Dictionary(grouping: items.filter { $0.owner != nil }, by: { $0.owner ?? "" })
                    .map { OwnerGroup(owner: $0.key, items: $0.value.sorted { $0.size > $1.size }) }
                    .sorted { $0.total > $1.total }
                return Group(
                    category: category, total: items.reduce(0) { $0 + $1.size }, owners: owned,
                    items: items.filter { $0.owner == nil })
            }
            .sorted { $0.total > $1.total }
    }

    func total(_ label: DiskLabel) -> Int64 {
        findings.filter { $0.label == label }.reduce(0) { $0 + $1.size }
    }

    func count(_ label: DiskLabel) -> Int { findings.filter { $0.label == label }.count }

    var selectedFindings: [DiskFinding] { findings.filter { selected.contains($0.path) && $0.trashable } }
    var selectedBytes: Int64 { selectedFindings.reduce(0) { $0 + $1.size } }

    func displayPath(_ path: String) -> String {
        let home = SystemInfo.realHomePath
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Access

    func grantAccess() {
        guard access.ask() else { return }
        grantedPath = access.path
        findings = []
        selected = []
        hasResults = false
        trashSummary = nil
        phase = .ready
        fullDisk.check(granted: grantedPath)
    }

    /// Opens the Trash in Finder: its space is free only once it is emptied there.
    func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: SystemInfo.realHomePath + "/.Trash"))
    }

    // MARK: - Scan

    /// - Parameter quiet: leave out every place macOS would ask about.
    func scan(quiet: Bool = false) {
        guard let root = grantedPath, phase != .scanning else { return }
        fullDisk.check(granted: root)
        wasQuiet = quiet
        phase = .scanning
        errorMessage = nil
        trashSummary = nil
        expanded = nil
        changes = nil
        progress = ScanProgress()
        terminal = ["> bmd scan \(displayPath(root))", "> reading rule catalog"]
        let cancellation = ScanCancellation()
        self.cancellation = cancellation

        let onProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.report(progress) }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let catalog = try RuleCatalog.bundled()
                var options = ScanOptions()
                options.markerNames = catalog.markerNames
                options.skipDirectory = ScanPolicy.standard(root: root, homePath: SystemInfo.realHomePath, quiet: quiet)
                let leftovers = try LeftoverCatalog.bundled()
                options.listAllChildrenOf = ScanPolicy.perAppDataFolders(
                    homePath: SystemInfo.realHomePath, catalog: catalog, leftovers: leftovers, userCacheFolder: SystemInfo.userCacheFolder)
                let result = try Scanner(options: options).scan(root, cancellation: cancellation, progress: onProgress)
                await self?.log("> walked \(result.files.grouped) files in \(String(format: "%.1f", result.duration)) s")
                await self?.log("> matching \(catalog.rules.count) rules")
                var context = ClassifierContext.live(history: AppHistory(path: DiskModel.appHistoryPath))
                context.addApps(at: result.appBundles)
                var findings = DiskClassifier(catalog: catalog, context: context, leftovers: leftovers).classify(result.root)
                await self?.log("> comparing large files for duplicates")
                findings += DuplicateFiles(homePath: context.homePath)
                    .find(in: result.root, excluding: Set(findings.map(\.path)), cancellation: cancellation)
                if cancellation.isCancelled { throw ScanError.cancelled }
                findings.sort { $0.size > $1.size }
                await self?.finish(findings, result: result)
            } catch ScanError.cancelled {
                await self?.fail(nil)
            } catch ScanError.rootUnreadable {
                await self?.fail("bmd can no longer read this folder. Grant access again.", needsAccess: true)
            } catch {
                await self?.fail("The scan failed: \(error.localizedDescription)")
            }
        }
    }

    func cancelScan() {
        cancellation?.cancel()
    }

    private func report(_ progress: ScanProgress) {
        guard phase == .scanning, progress.files >= self.progress.files else { return }
        self.progress = progress
        log("> walk \(displayPath(progress.currentPath)) ... \(progress.files.grouped)")
    }

    private func log(_ line: String) {
        terminal.append(line)
        if terminal.count > 60 { terminal.removeFirst(terminal.count - 60) }
    }

    private func finish(_ findings: [DiskFinding], result: ScanResult) {
        self.findings = findings
        fileIDs = result.root.fileIDs(of: findings.filter(\.trashable).map(\.path))
        skippedCount = result.skipped.filter { $0.reason == .permissionDenied }.count
        scannedBytes = result.root.size
        volumeUsedBytes = SystemInfo.volumeUsage(at: grantedPath ?? "/")?.used
        // Safe items start selected; everything else is the user's call.
        selected = Set(findings.filter { $0.label == .safe && $0.trashable }.map(\.path))
        // A filter chosen before the scan (from IMPROVE) stays; it is cleared only if it would show nothing.
        if filter != nil, visibleFindings.isEmpty { filter = nil }
        expandedOwners = []
        var summary = ScanSummary(date: Date(), root: grantedPath ?? "/", findings: findings, scannedBytes: result.root.size)
        summary.volumeUsed = volumeUsedBytes
        trashBytes = result.root.node(at: SystemInfo.realHomePath + "/.Trash")?.size
        summary.trashBytes = trashBytes
        log("> done: \(count(.safe)) safe, \(count(.attention)) need attention")
        hasResults = true
        phase = .results
        // A quiet scan sees less: it is marked, and compared only with other quiet ones.
        summary.quiet = wasQuiet ? true : nil
        let kept = summary
        Task { [weak self] in
            let changes = await Task.detached(priority: .utility) { () -> ScanChanges? in
                let history = ScanHistory(path: DiskModel.historyPath)
                let earlier = history.load()
                _ = try? history.append(kept)
                return ScanChanges.between(kept, and: earlier)
            }.value
            self?.changes = changes
            self?.onScanSummary?()
        }
    }

    private func fail(_ message: String?, needsAccess: Bool = false) {
        errorMessage = message
        if needsAccess {
            access.forget()
            grantedPath = nil
            hasResults = false
            phase = .needsAccess
        } else {
            phase = hasResults ? .results : .ready
        }
    }

    // MARK: - Actions

    func toggle(_ finding: DiskFinding) {
        guard finding.trashable else { return }
        if !selected.insert(finding.path).inserted { selected.remove(finding.path) }
    }

    /// Selects every trashable item of the group, or clears them all when all were selected.
    func toggle(_ group: OwnerGroup) {
        let paths = group.trashablePaths
        if paths.isSubset(of: selected) { selected.subtract(paths) } else { selected.formUnion(paths) }
    }

    func toggleExpanded(_ group: OwnerGroup) {
        if !expandedOwners.insert(group.owner).inserted { expandedOwners.remove(group.owner) }
    }

    func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func trash(_ targets: [DiskFinding]) {
        guard let root = grantedPath, !targets.isEmpty else { return }
        isConfirmingTrash = false
        trashTargets = nil
        let paths = targets.map(\.path)
        let sizes = Dictionary(targets.map { ($0.path, $0.size) }, uniquingKeysWith: { first, _ in first })
        let pathGuard = PathGuard(homePath: SystemInfo.realHomePath, appBundlePath: Bundle.main.bundlePath)
        let fileIDs = fileIDs
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcomes = Trasher(grantedRoot: root, pathGuard: pathGuard, fileIDs: fileIDs).trash(paths)
            await self?.applyTrash(outcomes, sizes: sizes)
        }
    }

    private func applyTrash(_ outcomes: [TrashOutcome], sizes: [String: Int64]) {
        let moved = Set(outcomes.filter(\.succeeded).map(\.path))
        findings.removeAll { moved.contains($0.path) }
        selected.subtract(moved)
        if let expanded, moved.contains(expanded) { self.expanded = nil }
        trashSummary = TrashSummary(
            freed: moved.reduce(0) { $0 + (sizes[$1] ?? 0) }, moved: moved.count,
            failures: outcomes.filter { !$0.succeeded })
    }
}

extension Int64 {
    /// File size in the app's style, e.g. `4.2 GB`. Decimal units, like Finder; always
    /// formatted the English way because the whole interface is English.
    var sizeText: String {
        let value = Double(self)
        if value >= 1e12 { return String(format: "%.2f TB", value / 1e12) }
        if value >= 1e10 { return String(format: "%.0f GB", value / 1e9) }
        if value >= 1e9 { return String(format: "%.1f GB", value / 1e9) }
        if value >= 1e6 { return String(format: "%.0f MB", value / 1e6) }
        if value >= 1e3 { return String(format: "%.0f KB", value / 1e3) }
        return "\(self) B"
    }
}

extension Int {
    /// Thousands-separated, English style: `412,481`.
    var grouped: String { formatted(.number.locale(Locale(identifier: "en_US"))) }
}

extension Date {
    /// `14 Nov 2026, 13:02`, independent of the system language.
    var stamp: String {
        formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "en_GB")))
    }

    /// `21 Nov`, or `21 Nov 2025` for other years.
    var dayText: String {
        let sameYear = Calendar.current.isDate(self, equalTo: Date(), toGranularity: .year)
        let style = Date.FormatStyle(locale: Locale(identifier: "en_GB")).day().month(.abbreviated)
        return formatted(sameYear ? style : style.year())
    }

    /// `Oct 2026`, for "last used" columns.
    var monthYear: String {
        formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB")).month(.abbreviated).year())
    }
}

// MARK: - Design snapshots

extension DiskModel {
    /// Puts the model into a given state with sample data, for rendering screens offline.
    func loadSample(
        _ phase: Phase, findings: [DiskFinding] = [], confirming: Bool = false, expanded: String? = nil,
        expandedOwners: Set<String> = [], filter: Filter? = nil, changes: ScanChanges? = nil, trashBytes: Int64? = nil,
        quiet: Bool = false, hasResults: Bool = false
    ) {
        wasQuiet = quiet
        self.hasResults = hasResults
        self.changes = changes
        self.trashBytes = trashBytes
        self.expandedOwners = expandedOwners
        self.filter = filter
        grantedPath = phase == .needsAccess ? nil : "/"
        self.phase = phase
        self.findings = findings
        selected = Set(findings.filter { $0.label == .safe && $0.trashable }.map(\.path))
        scannedBytes = 79_000_000_000
        volumeUsedBytes = 139_000_000_000
        skippedCount = 149
        self.expanded = expanded
        isConfirmingTrash = confirming
        progress = ScanProgress(files: 412_481, directories: 51_203, bytes: 68_400_000_000, currentPath: "/Users/me/Library/Caches")
        terminal = [
            "> bmd scan /", "> reading rule catalog", "> walk ~/Library/Containers ... 96,112",
            "> walk ~/Library/Application Support/Code ... 188,340", "> walk ~/.npm/_cacache/content-v2 ... 251,077",
            "> walk ~/code/portfolio/node_modules ... 333,905", "> walk ~/Library/Caches ... 412,481",
        ]
    }
}
