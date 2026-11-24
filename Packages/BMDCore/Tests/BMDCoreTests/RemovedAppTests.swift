import Foundation
import Testing

@testable import BMDCore

/// Leftovers recognised from what bmd remembers, the installer log and the Homebrew catalog.
@Suite struct RemovedAppTests {
    private func classify(
        _ sandbox: Sandbox, _ context: ClassifierContext, vendors: [AppVendor] = [], leftovers: LeftoverCatalog = LeftoverCatalog()
    ) throws -> [String: DiskFinding] {
        let catalog = RuleCatalog(version: 1, rules: [], vendors: vendors)
        var options = ScanOptions()  // the real size floor: most leftovers are small
        options.listAllChildrenOf = ScanPolicy.perAppDataFolders(homePath: sandbox.home, catalog: catalog, leftovers: leftovers)
        let root = try Scanner(options: options).scan(sandbox.fixture.root).root
        let findings = DiskClassifier(catalog: catalog, context: context, leftovers: leftovers).classify(root)
        return Dictionary(uniqueKeysWithValues: findings.filter { $0.category == "App leftovers" }.map {
            (String($0.path.dropFirst(sandbox.home.count + 1)), $0)
        })
    }

    /// Context on a Mac where VS Code (same vendor, same team) is installed.
    private func microsoftMac(_ sandbox: Sandbox) -> ClassifierContext {
        var context = sandbox.context(installed: ["com.microsoft.VSCode"], teams: ["UBF8T346G9"])
        context.installedAppNames = AppNames.tokens(bundleID: "com.microsoft.VSCode", names: ["Visual Studio Code", "Code"])
        context.installedAppFiles = ["visualstudiocode"]
        return context
    }

    @Test func everythingTeamsLeavesIsFoundEvenWithAnotherMicrosoftAppInstalled() throws {
        let sandbox = try Sandbox()
        let library = "home/Library/"
        for path in [
            "Group Containers/UBF8T346G9.com.microsoft.teams/data.db", "Application Support/Microsoft/Teams/cache.bin",
            "Application Scripts/com.microsoft.teams2/.keep", "Preferences/com.microsoft.teams2.plist",
            "HTTPStorages/com.microsoft.teams2/db", "Caches/com.microsoft.autoupdate2/x",
            // Not Teams': VS Code's data, a shared folder, and groups shared by the whole team.
            "Application Support/Code/User/settings.json", "Application Support/Microsoft/DeveloperTools/deviceid",
            "Group Containers/UBF8T346G9.com.microsoft.oneauth/db", "Caches/com.microsoft.VSCode/x",
            "Preferences/com.microsoft.shared.plist",
        ] { try sandbox.fixture.file(library + path, bytes: 500) }
        let bundled = try RuleCatalog.bundled()
        let found = try classify(sandbox, microsoftMac(sandbox), vendors: bundled.vendors ?? [], leftovers: LeftoverCatalog.bundled())
        #expect(Set(found.keys) == [
            "Library/Group Containers/UBF8T346G9.com.microsoft.teams", "Library/Application Support/Microsoft/Teams",
            "Library/Application Scripts/com.microsoft.teams2", "Library/Preferences/com.microsoft.teams2.plist",
            "Library/HTTPStorages/com.microsoft.teams2", "Library/Caches/com.microsoft.autoupdate2",
        ])
        #expect(found["Library/Group Containers/UBF8T346G9.com.microsoft.teams"]?.owner == "Microsoft Teams")
        #expect(found["Library/Caches/com.microsoft.autoupdate2"]?.owner == "Microsoft AutoUpdate")

        // While Teams (or Word) is installed, none of it is.
        var withTeams = microsoftMac(sandbox)
        withTeams.installedBundleIDs.insert("com.microsoft.teams2")
        withTeams.installedAppFiles.insert("microsoftteams")
        #expect(try classify(sandbox, withTeams, vendors: bundled.vendors ?? [], leftovers: LeftoverCatalog.bundled()).isEmpty)
    }

    @Test func appsSeenBeforeAreRecognisedByEverythingTheyOwned() throws {
        let sandbox = try Sandbox()
        for path in [
            "Group Containers/TEAM000001.shared-things/x", "Containers/org.gone.app.widget/x", "Application Support/Gone App/x",
            "Caches/org.helper.different/x", "Application Support/Other App/x", "Group Containers/TEAM000001.kept/x",
        ] { try sandbox.fixture.file("home/Library/" + path, bytes: 500) }
        var context = sandbox.context(installed: ["org.example.present"], teams: ["TEAM000001"])
        context.installedAppNames = ["present"]
        context.installedGroups = ["TEAM000001.kept"]
        context.removedApps = [AppRecord(
            bundleID: "org.gone.app", name: "Gone App", path: "/Applications/Gone App.app", team: "TEAM000001",
            groups: ["TEAM000001.shared-things", "TEAM000001.kept"], ids: ["org.helper.different"], names: ["Gone App"],
            lastSeen: sandbox.now.addingTimeInterval(-86_400))]
        let found = try classify(sandbox, context)
        #expect(Set(found.keys) == [
            "Library/Group Containers/TEAM000001.shared-things", "Library/Containers/org.gone.app.widget",
            "Library/Application Support/Gone App", "Library/Caches/org.helper.different",
        ])
        #expect(found.values.allSatisfy { $0.label == .safe && $0.owner == "Gone App" && $0.explanation.contains("bmd saw Gone App") })
    }

    @Test func historyRemembersAppsAndTheirHelpersAcrossUpdates() throws {
        let fixture = try Fixture()
        let history = AppHistory(path: fixture.path("data/apps.json"))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let app = AppRecord(bundleID: "org.a", name: "A", path: "/Applications/A.app", ids: ["org.a.old"])
        let other = AppRecord(bundleID: "org.b", name: "B", path: "/Applications/B.app")
        history.update(with: [app, other], now: t0)
        var newer = app
        newer.ids = ["org.a.new"]
        let all = history.update(with: [newer], now: t0 + 86_400)
        #expect(all.map(\.bundleID) == ["org.a", "org.b"])
        #expect(all[0].ids == ["org.a.new", "org.a.old"] && all[0].firstSeen == t0 && all[0].lastSeen == t0 + 86_400)
        #expect(all[1].lastSeen == t0)
        // An unreadable Applications folder is not every app being removed, and nothing is rewritten.
        #expect(history.update(with: [], now: t0 + 2 * 86_400).count == 2)
        #expect(history.load().count == 2)
        // Long-gone apps are forgotten.
        #expect(history.update(with: [newer], now: t0 + 800 * 86_400).map(\.bundleID) == ["org.a"])
    }

    @Test func catalogPathsCountOnlyWhenEveryAppUsingThemIsGone() throws {
        let sandbox = try Sandbox()
        let old = sandbox.now.addingTimeInterval(-100 * 86_400)
        for path in ["Application Support/Shared Suite/x", "Application Support/Solo/x", "Caches/solo-cache/x", "Preferences/tool.plist/x"] {
            try sandbox.fixture.file("home/Library/" + path, bytes: 500, modified: old)
        }
        let catalog = LeftoverCatalog(apps: [
            .init(name: "Solo", apps: ["Solo"], paths: ["~/Library/Application Support/Solo", "~/Library/Application Support/Shared Suite", "~/Library/Caches/solo-cache"]),
            .init(name: "Duo", apps: ["Duo"], paths: ["~/Library/Application Support/Shared Suite"]),
        ])
        var context = sandbox.context()
        context.installedAppNames = ["duo"]
        context.installedAppFiles = ["duo"]
        let found = try classify(sandbox, context, leftovers: catalog)
        #expect(Set(found.keys) == ["Library/Application Support/Solo", "Library/Caches/solo-cache"])
        // A plain folder that may hold work, and a vague lowercase name: both only a look.
        #expect(found.values.allSatisfy { $0.label == .attention && $0.owner == "Solo" })

        // Seen in the installer log: safe. No inventory of file names: no guessing at all.
        context.installRecords = [InstallRecord(name: "Solo", packages: ["org.solo.pkg"], date: old)]
        #expect(try classify(sandbox, context, leftovers: catalog)["Library/Application Support/Solo"]?.label == .safe)
        context.installedAppFiles = []
        #expect(try classify(sandbox, context, leftovers: catalog).isEmpty)
    }

    @Test func freshVagueNamesAndEmptyScriptFoldersAreNotReported() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/ContextStoreAgent.plist", bytes: 100)
        try sandbox.fixture.file("home/Library/Caches/copilot/x", bytes: 100)
        try sandbox.fixture.dir("home/Library/Application Scripts/org.lonely.app")
        try sandbox.fixture.dir("home/Library/Application Scripts/org.company.app")
        try sandbox.fixture.file("home/Library/Caches/org.company.app/x", bytes: 100)
        let catalog = LeftoverCatalog(apps: [
            .init(name: "Context", apps: ["Contexts"], paths: ["~/Library/Preferences/ContextStoreAgent.plist"]),
            .init(name: "GitHub Copilot", apps: ["Copilot"], paths: ["~/Library/Caches/copilot"]),
        ])
        var context = sandbox.context()
        context.installedAppFiles = ["present"]
        context.installedAppNames = ["present"]
        let found = try classify(sandbox, context, leftovers: catalog)
        // The empty scripts folder counts only next to something the same app left.
        #expect(Set(found.keys) == ["Library/Caches/org.company.app", "Library/Application Scripts/org.company.app"])
    }

    @Test func theInstallerLogOverrulesSharedVendors() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/com.vendor.two.plist", bytes: 100)
        try sandbox.fixture.file("home/Library/Preferences/com.vendor.three.plist", bytes: 100)
        var context = sandbox.context(installed: ["com.vendor.one"])
        #expect(try classify(sandbox, context).isEmpty)
        context.installRecords = [InstallRecord(name: "Vendor Two", packages: ["com.vendor.two"], date: sandbox.now)]
        let found = try classify(sandbox, context)
        #expect(Array(found.keys) == ["Library/Preferences/com.vendor.two.plist"])
        #expect(found.values.first?.owner == "Vendor Two")
    }

    @Test func perMachineSettingsAndVendorHomeFoldersBelongToTheirApp() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/ByHost/com.gone.App.ShipIt.2D6E0191-050F-5E21-8634-ACD0B550440E.plist", bytes: 100)
        try sandbox.fixture.file("home/.gonetool/big.bin", bytes: 2_000_000)
        let vendor = AppVendor(name: "Gone", owners: ["com.gone."], folders: ["Gone"])
        var withHome = vendor
        withHome.home = [".gonetool"]
        let found = try classify(sandbox, sandbox.context(), vendors: [withHome])
        #expect(found["Library/Preferences/ByHost/com.gone.App.ShipIt.2D6E0191-050F-5E21-8634-ACD0B550440E.plist"]?.owner == "Gone")
        #expect(found[".gonetool"]?.label == .attention)
        #expect(OrphanDetector.withoutMachineID("com.gone.App") == "com.gone.App")
    }

    @Test func bundledCatalogIsValidAndHarmless() throws {
        let catalog = try LeftoverCatalog.bundled()
        #expect(catalog.apps.count > 3000)
        let home = "/Users/_validate"
        let guardian = PathGuard(homePath: home)
        for app in catalog.apps {
            for path in app.paths where path.hasPrefix("~") {
                let concrete = home + path.dropFirst(1).replacingOccurrences(of: "*", with: "x")
                #expect(!guardian.isProtected(concrete), "\(path)")
            }
        }
        // No entry may stand for a folder that many apps share.
        let paths = Set(catalog.apps.flatMap(\.paths).map { $0.lowercased() })
        for shared in ["google", "microsoft", "adobe", "jetbrains", "mozilla"] {
            #expect(!paths.contains("~/library/application support/" + shared))
        }
        #expect(throws: (any Error).self) { try LeftoverCatalog(apps: [.init(name: "Bad", apps: ["Bad"], paths: ["~/Documents/x"])]).validate() }
        #expect(throws: (any Error).self) { try LeftoverCatalog(apps: [.init(name: "Bad", apps: ["Bad"], paths: ["~/Library/Caches/*"])]).validate() }
        #expect(throws: (any Error).self) { try LeftoverCatalog(apps: [.init(name: "Bad", apps: ["Bad"], paths: ["~/Library/Caches/../x"])]).validate() }
    }

    @Test func appsInTheTrashOrInCachesAreNotInstalled() {
        #expect(InstalledApps.isDiscarded("/Users/me/.Trash/Microsoft Teams.app"))
        #expect(InstalledApps.isDiscarded("/Users/me/Library/Caches/com.x.ShipIt/update/X.app"))
        #expect(!InstalledApps.isDiscarded("/Applications/X.app"))
    }

    @Test func installerLogIsRead() throws {
        let fixture = try Fixture()
        let log: [[String: Any]] = [
            ["displayName": "macOS 26", "date": Date(), "packageIdentifiers": ["com.apple.pkg.update"]],
            ["displayName": "Microsoft Teams", "date": Date(), "packageIdentifiers": ["com.microsoft.teams2", "com.apple.x"]],
        ]
        try PropertyListSerialization.data(fromPropertyList: log, format: .xml, options: 0).write(to: URL(fileURLWithPath: fixture.path("h.plist")))
        let records = InstallRecord.load(from: fixture.path("h.plist"))
        #expect(records.map(\.name) == ["Microsoft Teams"] && records[0].packages == ["com.microsoft.teams2"])
        #expect(InstallRecord.load(from: fixture.path("none.plist")).isEmpty)
    }
}
