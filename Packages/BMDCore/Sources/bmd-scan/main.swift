import BMDCore
import Foundation

// Developer harness: scans a path and prints what the DISK section would show.
// Usage: bmd-scan <path> [--tree N] [--all] [--explain] [--health <watch.sqlite|none>]

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}
@MainActor func value(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    defer { arguments.removeSubrange(index...index + 1) }
    return arguments[index + 1]
}
let treeDepth = value("--tree").flatMap { Int($0) }
let showAll = flag("--all")
let explain = flag("--explain")
let historyPath = value("--history")
let health = value("--health")  // path to a watch.sqlite, or "none"
guard let path = arguments.first else {
    FileHandle.standardError.write(Data("usage: bmd-scan <path> [--tree N] [--all] [--explain] [--health <watch.sqlite|none>]\n".utf8))
    exit(2)
}

func human(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        .padding(toLength: 10, withPad: " ", startingAt: 0)
}

func printTree(_ node: FileNode, level: Int, depth: Int) {
    print("\(String(repeating: "  ", count: level))\(human(node.size)) \(level == 0 ? node.path : node.name)\(node.isDirectory ? "/" : "")")
    guard level < depth else { return }
    for child in node.children.prefix(15) { printTree(child, level: level + 1, depth: depth) }
}

do {
    let catalog = try RuleCatalog.bundled()
    var options = ScanOptions()
    options.markerNames = catalog.markerNames
    options.skipDirectory = ScanPolicy.standard(root: path, homePath: SystemInfo.realHomePath)
    let leftovers = try LeftoverCatalog.bundled()
    options.listAllChildrenOf = ScanPolicy.perAppDataFolders(
        homePath: SystemInfo.realHomePath, catalog: catalog, leftovers: leftovers, userCacheFolder: SystemInfo.userCacheFolder)
    let result = try Scanner(options: options).scan(path)
    print("\(human(result.root.size)) in \(result.files) files, \(result.directories) directories, "
        + "\(result.skipped.count) skipped, \(String(format: "%.2f", result.duration)) s\n")

    if let treeDepth {
        printTree(result.root, level: 0, depth: treeDepth)
        print("")
    }

    let started = Date()
    // `--history <file>` remembers installed apps between runs, as the app does.
    var context = ClassifierContext.live(appBundlePath: nil, history: historyPath.map { AppHistory(path: $0) })
    context.addApps(at: result.appBundles)
    var findings = DiskClassifier(catalog: catalog, context: context, leftovers: leftovers).classify(result.root)
    findings += DuplicateFiles(homePath: context.homePath).find(in: result.root, excluding: Set(findings.map(\.path)))
    findings.sort { $0.size > $1.size }
    let elapsed = Date().timeIntervalSince(started)

    let home = context.homePath
    for label in [DiskLabel.safe, .attention] {
        let group = findings.filter { $0.label == label }
        let total = group.reduce(0) { $0 + $1.size }
        print("== \(label == .safe ? "SAFE TO DELETE" : "NEEDS ATTENTION"): \(group.count) items, \(human(total))")
        for finding in group.prefix(showAll ? .max : 40) {
            let shown = finding.path.hasPrefix(home) ? "~" + finding.path.dropFirst(home.count) : finding.path
            var notes: [String] = []
            if let owner = finding.owner { notes.append(owner) }
            if let used = finding.lastUsed { notes.append("used \(used.formatted(date: .abbreviated, time: .omitted))") }
            print("  \(human(finding.size)) [\(finding.category)] \(finding.title)\(finding.trashable ? "" : " (no trash)")"
                + (notes.isEmpty ? "" : "  {\(notes.joined(separator: ", "))}"))
            print("             \(shown)")
            if explain { print("             \(finding.explanation)") }
        }
        print("")
    }
    print("classified in \(String(format: "%.2f", elapsed)) s; \(context.installedBundleIDs.count) installed ids, "
        + "\(context.installedTeamIDs.count) teams")
    if let health {
        let catalog = try ImproveCatalog.bundled()
        let summary = ScanSummary(date: Date(), root: path, findings: findings, scannedBytes: result.root.size)
        var watches: [WatchDigest] = []
        if health != "none" {
            let store = try WatchStore(path: health)
            // The app built from this repository, so its own activity is not judged as a stranger's.
            let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..").standardized
            watches = HealthData.digests(store: store, homePath: home, ownExecutable: repo.path + "/build/bmd.app/Contents/MacOS/bmd")
        }
        let inputs = HealthInputs(
            snapshot: .live(), scans: [summary], watches: watches, launchItems: LaunchItems.scan(homePath: home), homePath: home)
        let report = HealthEngine(catalog: catalog).evaluate(inputs)
        print("\n== HEALTH: HP \(report.hp.map(String.init) ?? "?") (confidence \(report.confidence.rawValue))")
        print(report.basis)
        for area in report.areas { print("  \(area.kind.title): \(area.score.map(String.init) ?? "-")  \(area.note)") }
        for advice in report.advice {
            print("  [\(["GREEN", "YELLOW", "RED"][advice.impact.rawValue])] \(advice.title)  <\(advice.basis)>")
            print("        \(advice.detail)")
            for step in advice.steps { print("        - \(step)") }
            if !advice.actions.isEmpty { print("        actions: \(advice.actions.map(\.label).joined(separator: " | "))") }
        }
    }
    if !result.skipped.isEmpty {
        let denied = result.skipped.filter { $0.reason == .permissionDenied }.count
        print("skipped: \(denied) permission denied, \(result.skipped.count - denied) other")
    }
} catch {
    FileHandle.standardError.write(Data("failed: \(error)\n".utf8))
    exit(1)
}
