import Darwin
import Foundation

/// Turns a scanned size tree into the list of findings shown in the DISK section.
///
/// Sources run in priority order — app leftovers, catalog rules (in catalog order),
/// then size heuristics — and a location is reported at most once: a finding is
/// dropped when it equals, contains, or sits inside an earlier one.
public struct DiskClassifier: Sendable {
    public let catalog: RuleCatalog
    public let context: ClassifierContext
    public var thresholds = HeuristicThresholds()
    public var leftovers: LeftoverCatalog

    public init(catalog: RuleCatalog, context: ClassifierContext, leftovers: LeftoverCatalog = LeftoverCatalog()) {
        self.catalog = catalog
        self.context = context
        self.leftovers = leftovers
    }

    public func classify(_ root: FileNode) -> [DiskFinding] {
        let guardian = context.pathGuard
        var claimed: [String] = []
        var findings: [DiskFinding] = []

        func isFree(_ path: String) -> Bool {
            !claimed.contains { $0 == path || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
        }
        func add(_ finding: DiskFinding) {
            guard isFree(finding.path) else { return }
            // Protected locations may be pointed at, never offered for trashing.
            if finding.trashable, guardian.isProtected(finding.path) { return }
            claimed.append(finding.path)
            findings.append(finding)
        }

        let home = node(at: context.homePath, under: root)

        if let home {
            var orphans = OrphanDetector(context: context)
            orphans.vendors = catalog.vendors ?? []
            orphans.ignored = catalog.leftoverIgnore ?? []
            orphans.nameOnlyMinimumDays = thresholds.nameOnlyLeftoverDays
            orphans.index = LeftoverIndex(leftovers)
            orphans.sharedParents = ScanPolicy.sharedParents(catalog: catalog, leftovers: leftovers)
            orphans.detect(in: home, root: root).forEach(add)
        }

        for rule in catalog.rules where rule.paths != nil {
            for pattern in rule.paths ?? [] {
                var matches = resolve(pattern, under: root).map { (node: $0, newest: String?.none) }
                if rule.olderVersionsOnly == true { matches = Self.olderVersions(matches.map(\.node)) }
                for match in matches {
                    if let finding = evaluate(rule, node: match.node, newest: match.newest) { add(finding) }
                }
            }
        }

        let floating = catalog.rules.filter { $0.paths == nil }
        if !floating.isEmpty {
            for start in projectRoots(root: root, home: home) {
                matchFloating(floating, from: start, add: add)
            }
        }

        for finding in DuplicateApps(context: context).detect(in: root, claim: isFree) {
            add(finding)
        }

        let heuristics = SizeHeuristics(context: context, thresholds: thresholds)
        for finding in heuristics.detect(in: root, claim: isFree) {
            add(finding)
        }

        return findings.sorted { $0.size > $1.size }
    }

    // MARK: - Anchored rules

    private func node(at path: String, under root: FileNode) -> FileNode? {
        let rootPath = root.path
        if path == rootPath { return root }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return root.descendant(path.dropFirst(prefix.count).split(separator: "/").map(String.init))
    }

    /// Expands an anchored pattern against the tree; components may be globs.
    private func resolve(_ pattern: String, under root: FileNode) -> [FileNode] {
        let absolute = pattern.hasPrefix("~/") ? context.homePath + pattern.dropFirst(1) : pattern
        let rootPath = root.path
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        // A pattern can only match inside the scanned root.
        guard absolute.hasPrefix(prefix) else { return [] }
        let components = absolute.dropFirst(prefix.count).split(separator: "/").map(String.init)

        var current = [root]
        for component in components {
            var next: [FileNode] = []
            let isGlob = component.contains("*") || component.contains("?")
            for node in current {
                if isGlob {
                    next += node.children.filter { fnmatch(component, $0.name, 0) == 0 }
                } else if let child = node.child(named: component) {
                    next.append(child)
                }
            }
            if next.isEmpty { return [] }
            current = next
        }
        return current
    }

    // MARK: - Floating rules

    /// Where project folders live: the home folder minus Library, dot-directories and apps.
    /// Tool-managed trees there (editor extensions, version managers) contain look-alike
    /// folders such as `node_modules` that must not be reported as stale projects.
    private func projectRoots(root: FileNode, home: FileNode?) -> [FileNode] {
        if let home {
            return home.children.filter {
                $0.isDirectory && !$0.name.hasPrefix(".") && $0.name != "Library" && $0.name != "Applications"
            }
        }
        // Scanning a folder inside the home folder (but not inside Library or a dot-directory).
        let path = root.path
        guard path.hasPrefix(context.homePath + "/") else { return [] }
        let first = path.dropFirst(context.homePath.count + 1).split(separator: "/").first.map(String.init) ?? ""
        if first.hasPrefix(".") || first == "Library" || first == "Applications" { return [] }
        return [root]
    }

    private func matchFloating(_ rules: [DiskRule], from start: FileNode, add: (DiskFinding) -> Void) {
        start.walk { node in
            guard node.isDirectory else { return false }
            if SizeHeuristics.isPackage(node) { return false }
            guard let parent = node.parent else { return true }
            for rule in rules {
                if let names = rule.names, !names.contains(node.name) { continue }
                if let marker = rule.selfMarker, !node.hasMarker(marker) { continue }
                if let markers = rule.parentMarkers, !markers.contains(where: parent.hasMarker) { continue }
                // It is this kind of folder: never look inside it for more matches.
                if let finding = evaluate(rule, node: node) { add(finding) }
                return false
            }
            return true
        }
    }

    // MARK: - Conditions

    /// `PyCharm2021.3`, `PyCharm2023.3`, `PyCharmCE2022.1` -> `PyCharm2021.3` (superseded by
    /// `PyCharm2023.3`). Names without a trailing version are left out.
    static func olderVersions(_ nodes: [FileNode]) -> [(node: FileNode, newest: String?)] {
        var groups: [String: [(node: FileNode, version: [Int])]] = [:]
        for node in nodes {
            guard let (product, version) = splitVersion(node.name) else { continue }
            let parent = node.parent.map { ObjectIdentifier($0).hashValue } ?? 0
            groups["\(parent)/\(product)", default: []].append((node, version))
        }
        var result: [(node: FileNode, newest: String?)] = []
        for group in groups.values where group.count > 1 {
            let sorted = group.sorted { $0.version.lexicographicallyPrecedes($1.version) }
            guard let newest = sorted.last else { continue }
            result += sorted.dropLast().map { ($0.node, newest.node.name) }
        }
        return result
    }

    /// `IntelliJIdea2026.2` -> (`intellijidea`, [2026, 2]); nil without a trailing version.
    static func splitVersion(_ name: String) -> (String, [Int])? {
        guard let range = name.range(of: #"[0-9]+(\.[0-9]+)*$"#, options: .regularExpression), range.lowerBound > name.startIndex else {
            return nil
        }
        let product = name[..<range.lowerBound].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " -_."))
        guard !product.isEmpty else { return nil }
        return (product, name[range].split(separator: ".").compactMap { Int($0) })
    }

    private func evaluate(_ rule: DiskRule, node: FileNode, newest: String? = nil) -> DiskFinding? {
        if let excluded = rule.exclude, excluded.contains(where: { fnmatch($0, node.name, FNM_CASEFOLD) == 0 }) {
            return nil
        }
        if let minSize = rule.minSize, node.size < minSize { return nil }
        if let days = rule.staleDays, context.age(of: node.newest) < TimeInterval(days) * 86_400 { return nil }
        if let days = rule.projectStaleDays, let parent = node.parent {
            var newest = parent.newestLocal
            for sibling in parent.children where sibling !== node {
                newest = max(newest, sibling.newest)
            }
            if context.age(of: newest) < TimeInterval(days) * 86_400 { return nil }
        }

        var label = rule.label
        var explanation = rule.explanation.replacingOccurrences(of: "{newest}", with: newest ?? "a newer version")
        if rule.runningCheck == true, context.isOwned(node.name, among: context.runningBundleIDs) {
            label = .attention
            explanation += " This app is running now: quit it first."
        }

        return DiskFinding(
            path: node.path,
            title: (rule.title ?? "{name}").replacingOccurrences(of: "{name}", with: node.name),
            category: rule.category,
            label: label,
            explanation: explanation,
            size: node.size,
            modified: node.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(node.newest)) : nil,
            trashable: rule.trashable ?? true,
            command: rule.command,
            source: .rule(rule.id)
        )
    }
}
