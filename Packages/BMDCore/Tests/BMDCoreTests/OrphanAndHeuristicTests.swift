import Foundation
import Testing

@testable import BMDCore

@Suite struct OrphanTests {
    private let empty = RuleCatalog(version: 1, rules: [])

    private func leftovers(_ sandbox: Sandbox, _ context: ClassifierContext) throws -> [String: DiskFinding] {
        let findings = try sandbox.classify(empty, context: context)
        return Dictionary(uniqueKeysWithValues: findings.compactMap { finding -> (String, DiskFinding)? in
            guard case .orphan = finding.source else { return nil }
            return (String(finding.path.dropFirst(sandbox.home.count + 1)), finding)
        })
    }

    @Test func dataOfUninstalledAppIsALeftoverAndSafe() throws {
        let sandbox = try Sandbox()
        for location in ["Containers", "Application Support", "Caches", "HTTPStorages", "WebKit", "Logs", "Application Scripts"] {
            try sandbox.fixture.file("home/Library/\(location)/org.gone.app/data.bin", bytes: 5000)
        }
        try sandbox.fixture.file("home/Library/Saved Application State/org.gone.app.savedState/w.data", bytes: 5000)

        let found = try leftovers(sandbox, sandbox.context())
        #expect(found.count == 8)
        let container = try #require(found["Library/Containers/org.gone.app"])
        #expect(container.label == .safe && container.trashable)
        #expect(container.source == .orphan(bundleID: "org.gone.app"))
        #expect(found["Library/Saved Application State/org.gone.app.savedState"]?.source == .orphan(bundleID: "org.gone.app"))
    }

    @Test func dataOfPresentAppsIsNotALeftover() throws {
        let sandbox = try Sandbox()
        let names = [
            "org.example.present",          // installed, exact
            "ORG.Example.Present",          // case differs
            "org.example.present.helper",   // child id of an installed app
            "net.parent.suite",             // parent id of an installed app
            "io.registered.app",            // known to the system, not in app folders
            "io.registered.app.extension",  // child of a registered id
            "dev.running.tool",             // running right now
            "org.example.sibling",          // same vendor as an installed app
            "com.apple.Safari",             // Apple's
            "Some App Name",                // not a bundle id
            "two.parts",                    // too short to be sure
            "org.bad id.app",               // not a valid id
        ]
        for name in names {
            try sandbox.fixture.file("home/Library/Application Support/\(name)/data.bin", bytes: 5000)
        }
        let context = sandbox.context(
            installed: ["org.example.present", "net.parent.suite.editor"], running: ["dev.running.tool"],
            registered: ["io.registered.app"])
        #expect(try leftovers(sandbox, context).isEmpty)
    }

    @Test func withoutAnAppInventoryNothingIsCalledALeftover() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Containers/org.gone.app/data.bin", bytes: 5000)
        #expect(try leftovers(sandbox, sandbox.context(installed: [])).isEmpty)
    }

    @Test func groupContainersNeedAnExactTeamOwner() throws {
        let sandbox = try Sandbox()
        let names = [
            "ABCDE12345.org.gone.shared",       // team not installed -> leftover
            "TEAM000001.org.kept.shared",       // team installed
            "ZZZZZ99999.org.example.shared",    // unknown team, but vendor installed
            "243LU875E5.groups.com.apple.podcasts",  // Apple's
            "group.org.gone.shared",            // no team prefix: owner unknown
            "org.gone.plain",                   // no team prefix
        ]
        for name in names {
            try sandbox.fixture.file("home/Library/Group Containers/\(name)/data.bin", bytes: 5000)
        }
        let found = try leftovers(sandbox, sandbox.context(teams: ["TEAM000001"]))
        #expect(Array(found.keys) == ["Library/Group Containers/ABCDE12345.org.gone.shared"])

        // No team inventory: do not guess.
        #expect(try leftovers(sandbox, sandbox.context(teams: [])).isEmpty)
    }

    @Test func uuidNamedContainersAreIdentifiedByTheirPreferences() throws {
        let sandbox = try Sandbox()
        let gone = "0A0A0A0A-1111-2222-3333-444444444444", kept = "0B0B0B0B-1111-2222-3333-444444444444"
        let unknown = "0C0C0C0C-1111-2222-3333-444444444444", mixed = "0D0D0D0D-1111-2222-3333-444444444444"
        let unclear = "0E0E0E0E-1111-2222-3333-444444444444"
        // An installed app's settings next to its libraries' files: the installed one names the owner.
        for id in ["net.vendor.forum", "org.example.present", "net.vendor.sdk.bind"] {
            try sandbox.fixture.file("home/Library/Containers/\(mixed)/Data/Library/Preferences/\(id).plist", bytes: 100)
        }
        try sandbox.fixture.file("home/Library/Containers/\(mixed)/Data/Documents/save.bin", bytes: 300_000)
        // Several ids and none installed: could be anyone's.
        for id in ["net.vendor.forum", "org.gone.game"] {
            try sandbox.fixture.file("home/Library/Containers/\(unclear)/Data/Library/Preferences/\(id).plist", bytes: 100)
        }
        try sandbox.fixture.file("home/Library/Containers/\(unclear)/Data/Documents/save.bin", bytes: 300_000)
        for (folder, id) in [(gone, "org.gone.game"), (kept, "org.example.present")] {
            try sandbox.fixture.file("home/Library/Containers/\(folder)/Data/Library/Preferences/\(id).plist", bytes: 100)
            try sandbox.fixture.file("home/Library/Containers/\(folder)/Data/Library/Preferences/com.firebase.FIRInstallations.plist", bytes: 100)
            try sandbox.fixture.file("home/Library/Containers/\(folder)/Data/Documents/save.bin", bytes: 300_000)
        }
        try sandbox.fixture.file("home/Library/Containers/\(unknown)/Data/Documents/save.bin", bytes: 300_000)

        var context = sandbox.context()
        context.containerIdentity = { ContainerIdentity.bundleIDs(inContainerAt: $0) }
        var thresholds = HeuristicThresholds()
        thresholds.largeAppData = 200_000
        let findings = try sandbox.classify(empty, context: context, thresholds: thresholds)
        let byFolder = Dictionary(uniqueKeysWithValues: findings.map { (($0.path as NSString).lastPathComponent, $0) })

        #expect(byFolder[gone]?.source == .orphan(bundleID: "org.gone.game") && byFolder[gone]?.label == .safe)
        #expect(byFolder[kept]?.title == "App data: org.example.present" && byFolder[kept]?.trashable == false)
        #expect(byFolder[mixed]?.title == "App data: org.example.present")
        #expect(byFolder[unclear]?.source == .heuristic("app-data"), "ambiguous ownership is never treated as a leftover")
        // Unidentified: never called a leftover, only pointed at.
        #expect(byFolder[unknown]?.source == .heuristic("app-data") && byFolder[unknown]?.title.contains("unidentified app") == true)
    }

    @Test func leftoverTakesPriorityOverGenericCacheRule() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Caches/org.gone.app/data.bin", bytes: 5000)
        let findings = try sandbox.classify(catalog(rule("cache", paths: ["~/Library/Caches/*"])))
        #expect(findings.map(\.source) == [.orphan(bundleID: "org.gone.app")])
    }

    @Test func bundleIDShapeCheck() {
        for id in ["com.foo.bar", "io.github.user.app", "org.mozilla.firefox-dev", "com.foo.bar_baz"] {
            #expect(OrphanDetector.looksLikeBundleID(id), "\(id)")
        }
        for id in ["Foo", "com.foo", "com..foo", "com.foo.", "com.apple.dt.Xcode", "group.com.apple.notes", "1com.foo.bar", "toolongprefix.foo.bar", "com.fo o.bar"] {
            #expect(!OrphanDetector.looksLikeBundleID(id), "\(id)")
        }
        #expect(OrphanDetector.teamPrefix(of: "ABCDE12345.com.foo") == "ABCDE12345")
        #expect(OrphanDetector.teamPrefix(of: "group.com.foo") == nil)
        #expect(OrphanDetector.teamPrefix(of: "abcde12345.com.foo") == nil)
    }

    @Test func appBundleIdentifiersAreReadFromAllLayouts() throws {
        let fixture = try Fixture()
        func plist(_ id: String) -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>"
        }
        try fixture.text("Mac.app/Contents/Info.plist", plist("org.test.mac"))
        try fixture.text("Phone.app/Info.plist", plist("org.test.phone"))
        try fixture.text("Wrapped.app/WrappedBundle/Info.plist", plist("org.test.wrapped"))
        try fixture.dir("Broken.app")
        let ids = InstalledApps.bundleIDs(ofAppsAt: ["Mac", "Phone", "Wrapped", "Broken"].map { fixture.path($0 + ".app") })
        #expect(ids == ["org.test.mac", "org.test.phone", "org.test.wrapped"])

        // The scanner reports every app bundle it passes, regardless of size.
        #expect(try Scanner().scan(fixture.root).appBundles.count == 4)
    }
}

@Suite struct HeuristicTests {
    private let empty = RuleCatalog(version: 1, rules: [])
    private var thresholds: HeuristicThresholds {
        var value = HeuristicThresholds()
        value.largeFile = 400_000
        value.largeOldFile = 100_000
        value.largeApp = 300_000
        value.unusedAppMinSize = 50_000
        value.largeAppData = 200_000
        return value
    }

    private func kinds(_ findings: [DiskFinding], _ sandbox: Sandbox) -> [String: String] {
        Dictionary(uniqueKeysWithValues: findings.compactMap { finding -> (String, String)? in
            guard case .heuristic(let kind) = finding.source else { return nil }
            return (String(finding.path.dropFirst(sandbox.home.count + 1)), kind)
        })
    }

    @Test func largeFilesAreFoundOnlyWhereTheUserKeepsFiles() throws {
        let sandbox = try Sandbox()
        let fixture = sandbox.fixture
        try fixture.file("home/Movies/huge.mov", bytes: 500_000)
        try fixture.file("home/Documents/old-export.zip", bytes: 150_000, modified: sandbox.old.addingTimeInterval(-200 * 86_400))
        try fixture.file("home/Documents/recent.zip", bytes: 150_000)
        try fixture.file("home/Documents/VM.utm/disk.img", bytes: 500_000)
        try fixture.file("home/Library/Application Support/App/database.bin", bytes: 500_000)
        try fixture.file("home/.tool/blob.bin", bytes: 500_000)

        let findings = try sandbox.classify(empty, thresholds: thresholds)
        #expect(kinds(findings, sandbox) == [
            "Movies/huge.mov": "large-file",
            "Documents/old-export.zip": "large-old-file",
            "Documents/VM.utm": "large-file",
            "Library/Application Support/App": "app-data",
        ])
        #expect(findings.allSatisfy { $0.label == .attention })
        #expect(findings.first { $0.path.hasSuffix("/App") }?.trashable == false)
    }

    @Test func oldInstallersInDownloadsAreReportedWhateverTheirSize() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Downloads/Setup.dmg", bytes: 2000, modified: sandbox.old)
        try sandbox.fixture.file("home/Downloads/Big.pkg", bytes: 500_000, modified: sandbox.old)
        try sandbox.fixture.file("home/Downloads/Fresh.dmg", bytes: 2000)
        try sandbox.fixture.file("home/Downloads/notes.txt", bytes: 2000, modified: sandbox.old)
        try sandbox.fixture.file("home/Documents/Keep.dmg", bytes: 2000, modified: sandbox.old)

        let findings = try sandbox.classify(empty, thresholds: thresholds)
        #expect(kinds(findings, sandbox) == ["Downloads/Setup.dmg": "installer", "Downloads/Big.pkg": "installer"])
    }

    @Test func largeAndUnusedAppsArePointedAtNotTrashed() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Applications/Big.app/Contents/MacOS/big", bytes: 400_000)
        try sandbox.fixture.file("home/Applications/Dusty.app/Contents/MacOS/dusty", bytes: 100_000)
        try sandbox.fixture.file("home/Applications/Daily.app/Contents/MacOS/daily", bytes: 100_000)
        let lastUsed = [
            sandbox.fixture.path("home/Applications/Dusty.app"): sandbox.now.addingTimeInterval(-400 * 86_400),
            sandbox.fixture.path("home/Applications/Daily.app"): sandbox.now.addingTimeInterval(-86_400),
        ]
        let findings = try sandbox.classify(empty, context: sandbox.context(lastUsed: lastUsed), thresholds: thresholds)
        #expect(kinds(findings, sandbox) == ["Applications/Big.app": "large-app", "Applications/Dusty.app": "unused-app"])
        #expect(findings.allSatisfy { !$0.trashable })
    }

    @Test func itemsAlreadyCoveredByARuleAreNotRepeated() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Documents/VMs/disk.img", bytes: 500_000)
        let findings = try sandbox.classify(
            catalog(rule("vms", label: .attention, paths: ["~/Documents/VMs"]) { $0.trashable = false }), thresholds: thresholds)
        #expect(findings.map(\.source) == [.rule("vms")])
    }
}
