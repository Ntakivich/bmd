import Foundation
import Testing

@testable import BMDCore

/// A fake home folder plus helpers to scan and classify it.
struct Sandbox {
    let fixture: Fixture
    let now = Date()
    var home: String { fixture.path("home") }

    init() throws {
        fixture = try Fixture()
        try fixture.dir("home")
    }

    var old: Date { now.addingTimeInterval(-90 * 86_400) }

    func context(
        installed: Set<String> = ["org.example.present"], teams: Set<String> = [], running: Set<String> = [],
        registered: Set<String> = [], lastUsed: [String: Date] = [:]
    ) -> ClassifierContext {
        ClassifierContext(
            homePath: home, now: now, installedBundleIDs: installed, installedTeamIDs: teams,
            runningBundleIDs: running, isRegistered: { registered.contains($0) }, appLastUsed: { lastUsed[$0] })
    }

    func scan(_ catalog: RuleCatalog, root: String? = nil) throws -> FileNode {
        var options = ScanOptions()
        options.sizeFloor = 0
        options.markerNames = catalog.markerNames
        return try Scanner(options: options).scan(root ?? fixture.root).root
    }

    func classify(
        _ catalog: RuleCatalog, context: ClassifierContext? = nil, root: String? = nil,
        thresholds: HeuristicThresholds? = nil
    ) throws -> [DiskFinding] {
        var classifier = DiskClassifier(catalog: catalog, context: context ?? self.context())
        if let thresholds { classifier.thresholds = thresholds }
        return classifier.classify(try scan(catalog, root: root))
    }
}

func rule(
    _ id: String, label: DiskLabel = .safe, paths: [String]? = nil, names: [String]? = nil,
    selfMarker: String? = nil, parentMarkers: [String]? = nil, configure: (inout DiskRule) -> Void = { _ in }
) -> DiskRule {
    var rule = DiskRule(id: id, category: "Test", label: label, explanation: "Because.")
    rule.paths = paths
    rule.names = names
    rule.selfMarker = selfMarker
    rule.parentMarkers = parentMarkers
    configure(&rule)
    return rule
}

func catalog(_ rules: DiskRule...) -> RuleCatalog { RuleCatalog(version: 1, rules: rules) }

@Suite struct CatalogTests {
    @Test func bundledCatalogLoadsAndValidates() throws {
        let catalog = try RuleCatalog.bundled()
        #expect(catalog.rules.count > 50)
        #expect(catalog.markerNames.contains("package.json"))
    }

    @Test func dockerAndVirtualMachinesAreNeverSafe() throws {
        for rule in try RuleCatalog.bundled().rules where rule.category == "Containers & VMs" {
            #expect(rule.label == .attention, "\(rule.id)")
        }
    }

    /// Every bundled rule must fire on a tree built from its own pattern, and stay
    /// silent on a look-alike. This is the positive and negative fixture per rule.
    @Test func everyBundledRuleMatchesItsOwnPatternAndNothingElse() throws {
        let bundled = try RuleCatalog.bundled()
        for rule in bundled.rules {
            let sandbox = try Sandbox()
            let single = RuleCatalog(version: 1, rules: [rule])
            var expected = Set<String>()

            if let patterns = rule.paths {
                for (index, pattern) in patterns.enumerated() {
                    let concrete = pattern.replacingOccurrences(of: "*", with: "item\(index)")
                    guard concrete.hasPrefix("~/") else { continue }  // absolute rules are covered separately
                    let relative = "home/" + concrete.dropFirst(2)
                    if rule.olderVersionsOnly == true {
                        // Two versions side by side: only the older one is reported.
                        let older = relative.replacingOccurrences(of: "item\(index)", with: "Product2023.1")
                        try sandbox.fixture.file(older + "/payload.bin", bytes: 4096, modified: sandbox.old)
                        try sandbox.fixture.file(relative.replacingOccurrences(of: "item\(index)", with: "Product2024.2") + "/payload.bin",
                                                 bytes: 4096, modified: sandbox.old)
                        expected.insert(sandbox.fixture.path(older))
                        continue
                    }
                    try sandbox.fixture.file(relative + "/payload.bin", bytes: 4096, modified: sandbox.old)
                    expected.insert(sandbox.fixture.path(relative))
                    // Look-alike next to it that a literal last component must not match.
                    let last = (pattern as NSString).lastPathComponent
                    if !last.contains("*") {
                        let sibling = (relative as NSString).deletingLastPathComponent + "/not-" + last
                        try sandbox.fixture.file(sibling + "/payload.bin", bytes: 4096, modified: sandbox.old)
                    }
                }
            } else {
                let name = rule.names?.first ?? "anything"
                let project = "home/code/project"
                for marker in rule.parentMarkers?.prefix(1) ?? [] {
                    try sandbox.fixture.file("\(project)/\(marker)", bytes: 10, modified: sandbox.old)
                }
                try sandbox.fixture.file("\(project)/\(name)/payload.bin", bytes: 4096, modified: sandbox.old)
                if let marker = rule.selfMarker {
                    try sandbox.fixture.file("\(project)/\(name)/\(marker)", bytes: 10, modified: sandbox.old)
                }
                expected.insert(sandbox.fixture.path("\(project)/\(name)"))
                // Same folder name in a project without the marker, or without the self marker.
                if rule.parentMarkers != nil || rule.selfMarker != nil {
                    try sandbox.fixture.file("home/code/other/\(name)/payload.bin", bytes: 4096, modified: sandbox.old)
                }
            }
            guard !expected.isEmpty else { continue }

            // No app inventory: leftovers detection stays out of the way.
            let findings = try sandbox.classify(single, context: sandbox.context(installed: []))
            let got = Set(findings.map(\.path))
            #expect(got == expected, "rule \(rule.id): unexpected \(got.subtracting(expected)), missing \(expected.subtracting(got))")
            #expect(findings.allSatisfy { $0.source == .rule(rule.id) }, "rule \(rule.id)")
        }
    }

    @Test func validationRejectsBrokenRules() {
        #expect(throws: RuleCatalog.ValidationError.duplicateID("a")) {
            try catalog(rule("a", paths: ["~/x/y"]), rule("a", paths: ["~/x/z"])).validate()
        }
        // Both matcher families, or neither.
        #expect(throws: RuleCatalog.ValidationError.self) {
            try catalog(rule("a", paths: ["~/x/y"], names: ["y"])).validate()
        }
        #expect(throws: RuleCatalog.ValidationError.self) { try catalog(rule("a")).validate() }
        // Relative, traversing, or too shallow paths.
        for bad in ["x/y", "~/a/../b", "/tmp", "~/"] {
            #expect(throws: RuleCatalog.ValidationError.self, "\(bad)") { try catalog(rule("a", paths: [bad])).validate() }
        }
        // Protected locations cannot be offered for trashing...
        for protected in ["~/Documents", "~/Library", "~/.ssh/keys", "/System/Library/Caches", "~/Library/Keychains/x"] {
            #expect(throws: RuleCatalog.ValidationError.self, "\(protected)") {
                try catalog(rule("a", paths: [protected])).validate()
            }
        }
        // ...but may be pointed at when the rule is not trashable.
        #expect(throws: Never.self) {
            try catalog(rule("a", paths: ["~/Documents"]) { $0.trashable = false }).validate()
        }
    }
}

@Suite struct ClassifierTests {
    @Test func specificRuleWinsOverGenericAndNestedMatchesAreDropped() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Caches/Homebrew/a.bin", bytes: 5000)
        try sandbox.fixture.file("home/Library/Caches/Other/b.bin", bytes: 5000)
        try sandbox.fixture.file("home/Library/Caches/Other/inner/c.bin", bytes: 5000)

        let findings = try sandbox.classify(catalog(
            rule("brew", paths: ["~/Library/Caches/Homebrew"]),
            rule("generic", paths: ["~/Library/Caches/*"]),
            rule("inner", paths: ["~/Library/Caches/*/inner"])
        ))
        #expect(findings.count == 2)
        #expect(findings.first { $0.path.hasSuffix("/Homebrew") }?.source == .rule("brew"))
        #expect(findings.first { $0.path.hasSuffix("/Other") }?.source == .rule("generic"))
    }

    @Test func findingCarriesRuleDetailsAndIsSortedBySize() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/.tool/small/a.bin", bytes: 5000)
        try sandbox.fixture.file("home/.tool/big/a.bin", bytes: 500_000)

        let findings = try sandbox.classify(catalog(
            rule("tool", label: .attention, paths: ["~/.tool/*"]) {
                $0.title = "Tool {name}"
                $0.command = "tool prune"
                $0.trashable = false
            }
        ))
        #expect(findings.map(\.title) == ["Tool big", "Tool small"])
        let first = try #require(findings.first)
        #expect(first.label == .attention && first.command == "tool prune" && !first.trashable)
        #expect(first.category == "Test" && first.explanation == "Because.")
        #expect(first.size >= 500_000 && first.modified != nil)
    }

    @Test func conditionsFilterMatches() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/.c/keep/a.bin", bytes: 50_000, modified: sandbox.old)
        try sandbox.fixture.file("home/.c/tiny/a.bin", bytes: 10, modified: sandbox.old)
        try sandbox.fixture.file("home/.c/fresh/a.bin", bytes: 50_000)
        try sandbox.fixture.file("home/.c/com.apple.thing/a.bin", bytes: 50_000, modified: sandbox.old)

        let findings = try sandbox.classify(catalog(
            rule("c", paths: ["~/.c/*"]) {
                $0.minSize = 10_000
                $0.staleDays = 30
                $0.exclude = ["com.apple.*"]
            }
        ))
        #expect(findings.map(\.title) == ["keep"])
    }

    @Test func cacheOfRunningAppIsDowngradedToAttention() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Caches/org.example.running/a.bin", bytes: 5000)
        try sandbox.fixture.file("home/Library/Caches/org.example.present/a.bin", bytes: 5000)

        let findings = try sandbox.classify(
            catalog(rule("cache", paths: ["~/Library/Caches/*"]) { $0.runningCheck = true }),
            context: sandbox.context(installed: ["org.example.present", "org.example.running"], running: ["org.example.running"]))
        let running = try #require(findings.first { $0.title == "org.example.running" })
        #expect(running.label == .attention && running.explanation.contains("quit it first"))
        #expect(findings.first { $0.title == "org.example.present" }?.label == .safe)
    }

    @Test func staleProjectArtifactsAreReportedFreshOnesAreNot() throws {
        let sandbox = try Sandbox()
        let fixture = sandbox.fixture
        try fixture.file("home/code/stale/package.json", bytes: 10, modified: sandbox.old)
        try fixture.file("home/code/stale/src/index.js", bytes: 10, modified: sandbox.old)
        try fixture.file("home/code/stale/node_modules/lib/a.js", bytes: 5000, modified: sandbox.old)
        try fixture.file("home/code/stale/node_modules/lib/node_modules/nested/b.js", bytes: 5000, modified: sandbox.old)
        try fixture.file("home/code/stale/node_modules/lib/package.json", bytes: 10, modified: sandbox.old)
        // Fresh source next to old dependencies: the project is in use.
        try fixture.file("home/code/active/package.json", bytes: 10, modified: sandbox.old)
        try fixture.file("home/code/active/src/index.js", bytes: 10)
        try fixture.file("home/code/active/node_modules/lib/a.js", bytes: 5000, modified: sandbox.old)
        // Dependencies touched recently do not make an otherwise idle project "active".
        try fixture.file("home/code/idle/package.json", bytes: 10, modified: sandbox.old)
        try fixture.file("home/code/idle/node_modules/lib/a.js", bytes: 5000)

        let findings = try sandbox.classify(catalog(
            rule("nm", label: .attention, names: ["node_modules"], parentMarkers: ["package.json"]) { $0.projectStaleDays = 30 }
        ))
        #expect(Set(findings.map(\.path)) == [
            fixture.path("home/code/stale/node_modules"), fixture.path("home/code/idle/node_modules"),
        ])
    }

    @Test func projectRulesIgnoreToolManagedFolders() throws {
        let sandbox = try Sandbox()
        for folder in ["home/.vscode/extensions/ext", "home/Library/Application Support/App/plugin", "home/Applications/x"] {
            try sandbox.fixture.file("\(folder)/package.json", bytes: 10, modified: sandbox.old)
            try sandbox.fixture.file("\(folder)/node_modules/a.js", bytes: 5000, modified: sandbox.old)
        }
        let findings = try sandbox.classify(catalog(
            rule("nm", names: ["node_modules"], parentMarkers: ["package.json"]) { $0.projectStaleDays = 30 }
        ))
        #expect(findings.isEmpty)
    }

    @Test func scanningASubfolderStillAppliesRules() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/code/app/package.json", bytes: 10, modified: sandbox.old)
        try sandbox.fixture.file("home/code/app/node_modules/a.js", bytes: 5000, modified: sandbox.old)
        try sandbox.fixture.file("home/.npm/_cacache/x.bin", bytes: 5000)
        let rules = catalog(
            rule("npm", paths: ["~/.npm/_cacache"]),
            rule("nm", names: ["node_modules"], parentMarkers: ["package.json"]) { $0.projectStaleDays = 30 })

        let projects = try sandbox.classify(rules, root: sandbox.fixture.path("home/code"))
        #expect(projects.map(\.source) == [.rule("nm")])
        let home = try sandbox.classify(rules, root: sandbox.home)
        #expect(Set(home.map(\.source)) == [.rule("npm"), .rule("nm")])
    }

    @Test func protectedLocationsAreNeverOfferedForTrashing() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Documents/thesis.bin", bytes: 5000)
        try sandbox.fixture.file("home/.ssh/id_key", bytes: 5000)
        try sandbox.fixture.file("home/Pictures/Lib.photoslibrary/db/big.bin", bytes: 5000)
        try sandbox.fixture.file("home/Library/Keychains/login.keychain-db", bytes: 5000)

        // A catalog that skipped validation must still be unable to surface these.
        let hostile = catalog(
            rule("docs", paths: ["~/Documents"]), rule("ssh", paths: ["~/.ssh"]), rule("ssh-inner", paths: ["~/.ssh/*"]),
            rule("lib", paths: ["~/Library"]), rule("photos", paths: ["~/Pictures/*/db"]),
            rule("keys", paths: ["~/Library/Keychains/*"]), rule("home", paths: [sandbox.home]))
        var thresholds = HeuristicThresholds()
        thresholds.largeFile = 1000
        thresholds.largeOldFile = 1000
        let findings = try sandbox.classify(hostile, thresholds: thresholds)
        // Only the ordinary file in Documents may appear, as a large-file heuristic.
        #expect(findings.map(\.path) == [sandbox.fixture.path("home/Documents/thesis.bin")])
    }
}

@Suite struct PathGuardTests {
    let guardian = PathGuard(homePath: "/Users/me", appBundlePath: "/Applications/bmd.app")

    @Test func protectsSystemAndPersonalRoots() {
        for path in [
            "/", "", "relative/path", "/Users", "/Users/me", "/Users/me/Documents", "/Users/me/Library",
            "/Users/me/Library/Application Support", "/Users/me/Library/Caches", "/Applications", "/System/Library/x",
            "/usr/bin/true", "/Users/me/.ssh", "/Users/me/.ssh/id_ed25519", "/Users/me/Library/Keychains/login.keychain-db",
            "/Users/me/Pictures/Photos Library.photoslibrary", "/Users/me/Pictures/Photos Library.photoslibrary/originals/a.jpg",
            "/Applications/bmd.app", "/Applications/bmd.app/Contents", "/Users/me/x/../Documents", "/Users/me//x",
            "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/file",
        ] {
            #expect(guardian.isProtected(path), "\(path)")
        }
    }

    @Test func allowsOrdinaryItems() {
        for path in [
            "/Users/me/Documents/old.zip", "/Users/me/Library/Caches/com.foo.bar", "/Users/me/.npm/_cacache",
            "/Users/me/Library/Developer/Xcode/DerivedData", "/Users/me/code/app/node_modules",
            "/Users/me/Library/Containers/com.foo.bar", "/Applications/Foo.app", "/usr/local/Cellar/x", "/opt/homebrew/Cellar/x",
        ] {
            #expect(!guardian.isProtected(path), "\(path)")
        }
    }
}
