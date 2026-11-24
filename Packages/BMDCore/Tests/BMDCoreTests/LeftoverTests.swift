import Foundation
import Testing

@testable import BMDCore

/// Leftovers recognised by vendor, by name and by launch agents, and unused apps judged by their data.
@Suite struct LeftoverTests {
    private var vendors: [AppVendor] {
        [
            AppVendor(name: "JetBrains", owners: ["com.jetbrains.", "jetbrains."], folders: ["JetBrains"]),
            AppVendor(name: "Notes Maker", owners: ["org.notes."], folders: ["NotesMaker"], keepsUserData: true),
            AppVendor(name: "Teams", owners: ["com.microsoft.teams"], folders: ["Teams"]),
            AppVendor(name: "Studio", owners: ["com.google.android.studio"], folders: ["Google/AndroidStudio*"]),
        ]
    }

    private func catalog(ignore: [String] = []) -> RuleCatalog {
        RuleCatalog(version: 1, rules: [], vendors: vendors, leftoverIgnore: ignore)
    }

    private func leftovers(_ sandbox: Sandbox, _ context: ClassifierContext, ignore: [String] = []) throws -> [String: DiskFinding] {
        let findings = try sandbox.classify(catalog(ignore: ignore), context: context)
        return Dictionary(uniqueKeysWithValues: findings.filter { $0.category == "App leftovers" }.map {
            (String($0.path.dropFirst(sandbox.home.count + 1)), $0)
        })
    }

    private func ago(_ sandbox: Sandbox, days: Double) -> Date { sandbox.now.addingTimeInterval(-days * 86_400) }

    // MARK: - Vendors

    @Test func vendorFoldersAndIdsAreLeftoversOnceNoAppOfTheVendorIsInstalled() throws {
        let sandbox = try Sandbox()
        let old = ago(sandbox, days: 40)
        try sandbox.fixture.file("home/Library/Application Support/JetBrains/IntelliJ/options.xml", bytes: 3000, modified: old)
        try sandbox.fixture.file("home/Library/Logs/JetBrains/idea.log", bytes: 3000, modified: old)
        try sandbox.fixture.file("home/Library/Preferences/com.jetbrains.intellij.plist", bytes: 100, modified: old)
        try sandbox.fixture.file("home/Library/Preferences/jetbrains.iu.262.plist", bytes: 100, modified: old)
        try sandbox.fixture.file("home/Library/Saved Application State/com.jetbrains.pycharm.savedState/w.data", bytes: 100, modified: old)
        try sandbox.fixture.file("home/Library/Application Support/Google/AndroidStudio2024.1/x.bin", bytes: 3000, modified: old)

        let found = try leftovers(sandbox, sandbox.context())
        #expect(Set(found.keys) == [
            "Library/Application Support/JetBrains", "Library/Logs/JetBrains", "Library/Preferences/com.jetbrains.intellij.plist",
            "Library/Preferences/jetbrains.iu.262.plist", "Library/Saved Application State/com.jetbrains.pycharm.savedState",
            "Library/Application Support/Google/AndroidStudio2024.1",
        ])
        #expect(found.values.allSatisfy { $0.label == .safe && $0.trashable })
        #expect(found["Library/Logs/JetBrains"]?.owner == "JetBrains")
        #expect(found["Library/Application Support/Google/AndroidStudio2024.1"]?.owner == "Studio")

        // Any app of the vendor, wherever it was found, keeps all of it.
        let installed = sandbox.context(installed: ["org.example.present", "com.jetbrains.pycharm.ce", "com.google.android.studio"])
        #expect(try leftovers(sandbox, installed).isEmpty)
    }

    @Test func recentlyWrittenVendorFoldersNeedALook() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Application Support/JetBrains/options.xml", bytes: 3000)  // written now
        try sandbox.fixture.file("home/Library/Preferences/com.jetbrains.intellij.plist", bytes: 100)
        let found = try leftovers(sandbox, sandbox.context())
        // The folder is named only by vendor: fresh writes make it a question. The id-named file is exact.
        #expect(found["Library/Application Support/JetBrains"]?.label == .attention)
        #expect(found["Library/Preferences/com.jetbrains.intellij.plist"]?.label == .safe)

        // The installer log shows it was installed, so its absence is a removal: no question left.
        var context = sandbox.context()
        context.installRecords = [InstallRecord(name: "IntelliJ IDEA", packages: ["com.jetbrains.intellij"], date: sandbox.now)]
        let proven = try leftovers(sandbox, context)
        #expect(proven["Library/Application Support/JetBrains"]?.label == .safe)
        #expect(proven["Library/Application Support/JetBrains"]?.explanation.contains("IntelliJ IDEA was installed on") == true)
    }

    @Test func vendorsThatKeepUserWorkNeedAttention() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Application Support/NotesMaker/notes.db", bytes: 3000, modified: ago(sandbox, days: 100))
        let found = try leftovers(sandbox, sandbox.context())
        #expect(found["Library/Application Support/NotesMaker"]?.label == .attention)
    }

    @Test func aVendorEntryOverridesTheSharedVendorRule() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/com.microsoft.teams.plist", bytes: 100)
        try sandbox.fixture.file("home/Library/Preferences/com.microsoft.office.plist", bytes: 100)
        let found = try leftovers(sandbox, sandbox.context(installed: ["com.microsoft.VSCode"]))
        // Teams is gone even though another Microsoft app is installed; the unknown sibling stays protected.
        #expect(Array(found.keys) == ["Library/Preferences/com.microsoft.teams.plist"])
    }

    // MARK: - Names

    @Test func foldersNamedAfterNoInstalledAppAreLeftoversToLookAt() throws {
        let sandbox = try Sandbox()
        let old = ago(sandbox, days: 200)
        try sandbox.fixture.file("home/Library/Application Support/Gone Tool/data.bin", bytes: 3000, modified: old)
        try sandbox.fixture.file("home/Library/Logs/Skype Helper (Renderer)/x.log", bytes: 100, modified: old)
        try sandbox.fixture.dir("home/Library/Caches/EmptyThing")
        try sandbox.fixture.file("home/Library/Application Support/Spotify/data.bin", bytes: 3000, modified: old)    // installed
        try sandbox.fixture.file("home/Library/Application Support/Spotify Helper/data.bin", bytes: 3000, modified: old)
        try sandbox.fixture.file("home/Library/Application Support/Fresh Tool/data.bin", bytes: 3000)                 // written now
        try sandbox.fixture.file("home/Library/Application Support/clitool/data.bin", bytes: 3000, modified: old)     // lowercase
        try sandbox.fixture.file("home/Library/Application Support/MobileSync/data.bin", bytes: 3000, modified: old)  // ignored
        try sandbox.fixture.file("home/Library/Application Support/Loose File", bytes: 3000, modified: old)           // a file

        var context = sandbox.context(installed: ["com.spotify.client"])
        context.installedAppNames = AppNames.tokens(bundleID: "com.spotify.client", names: ["Spotify"])
        let found = try leftovers(sandbox, context, ignore: ["MobileSync"])
        #expect(Set(found.keys) == [
            "Library/Application Support/Gone Tool", "Library/Logs/Skype Helper (Renderer)", "Library/Caches/EmptyThing",
        ])
        #expect(found.values.allSatisfy { $0.label == .attention && $0.source == .heuristic("leftover-by-name") })
        #expect(found["Library/Application Support/Gone Tool"]?.owner == "Gone Tool")
    }

    @Test func nameOnlyDetectionNeedsAnInventoryOfNames() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Application Support/Gone Tool/data.bin", bytes: 3000, modified: ago(sandbox, days: 200))
        #expect(try leftovers(sandbox, sandbox.context()).isEmpty)
    }

    @Test func ignoredNamesAreNeverLeftoversWhateverTheEvidence() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/org.cups.PrintingPrefs.plist", bytes: 100)
        try sandbox.fixture.file("home/Library/Preferences/org.gone.app.plist", bytes: 100)
        let found = try leftovers(sandbox, sandbox.context(), ignore: ["org.cups.*"])
        #expect(Array(found.keys) == ["Library/Preferences/org.gone.app.plist"])
        #expect(found.values.first?.owner == "Gone")
    }

    @Test func analyticsLibrariesAreNotMistakenForApps() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Application Support/com.bugsnag.Bugsnag/x.json", bytes: 100)
        #expect(try leftovers(sandbox, sandbox.context()).isEmpty)
    }

    // MARK: - Launch agents

    @Test func launchAgentsWhoseProgramIsGoneAreLeftovers() throws {
        let sandbox = try Sandbox()
        func agent(_ label: String, _ arguments: [String]) throws {
            let items = arguments.map { "<string>\($0)</string>" }.joined()
            try sandbox.fixture.text("home/Library/LaunchAgents/\(label).plist", """
                <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
                <key>Label</key><string>\(label)</string>
                <key>ProgramArguments</key><array>\(items)</array></dict></plist>
                """)
        }
        let present = try sandbox.fixture.file("bin/tool", bytes: 10)
        try agent("org.gone.updater", ["/nonexistent/Gone.app/Contents/MacOS/updater"])
        try agent("com.jetbrains.toolbox", ["open", "/nonexistent/JetBrains Toolbox.app", "--args", "-minimize"])
        try agent("org.kept.tool", [present])
        try agent("org.path.tool", ["sometool"])

        let found = try leftovers(sandbox, sandbox.context())
        #expect(Set(found.keys) == ["Library/LaunchAgents/org.gone.updater.plist", "Library/LaunchAgents/com.jetbrains.toolbox.plist"])
        #expect(found["Library/LaunchAgents/com.jetbrains.toolbox.plist"]?.owner == "JetBrains")
        #expect(found.values.allSatisfy { $0.label == .safe })
    }

    // MARK: - Small entries

    @Test func smallEntriesInPerAppFoldersAreSeenWithTheRealSizeFloor() throws {
        let sandbox = try Sandbox()
        try sandbox.fixture.file("home/Library/Preferences/org.gone.app.plist", bytes: 100)
        try sandbox.fixture.file("home/Library/Saved Application State/org.gone.app.savedState/w.data", bytes: 100)
        try sandbox.fixture.file("home/Library/Caches/org.gone.app/small.bin", bytes: 100)
        try sandbox.fixture.file("home/Documents/small.txt", bytes: 100)

        var options = ScanOptions()  // default 1 MB floor
        options.listAllChildrenOf = ScanPolicy.perAppDataFolders(homePath: sandbox.home)
        let root = try Scanner(options: options).scan(sandbox.fixture.root).root
        let findings = DiskClassifier(catalog: catalog(), context: sandbox.context()).classify(root)
        #expect(Set(findings.map { String($0.path.dropFirst(sandbox.home.count + 1)) }) == [
            "Library/Preferences/org.gone.app.plist", "Library/Saved Application State/org.gone.app.savedState",
            "Library/Caches/org.gone.app",
        ])
        // Small entries elsewhere are still rolled up, and never reach rules.
        let home = try #require(root.child(named: "home"))
        #expect(home.child(named: "Documents") == nil)
        #expect(home.descendant(["Library", "Preferences"])?.children.isEmpty == true)
        #expect(home.descendant(["Library", "Preferences"])?.minorChildren.count == 1)
    }

    @Test func backgroundHelpersInsideLibraryDoNotCountAsInstalledApps() throws {
        let fixture = try Fixture()
        func plist(_ id: String, background: Bool) -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string>"
                + (background ? "<key>LSUIElement</key><true/>" : "") + "<key>CFBundleName</key><string>Thing</string></dict></plist>"
        }
        try fixture.text("home/Library/Application Support/JetBrains/Daemon/d.app/Contents/Info.plist", plist("com.jetbrains.daemon", background: true))
        try fixture.text("home/Library/Application Support/JetBrains/Toolbox/apps/IDE.app/Contents/Info.plist", plist("com.jetbrains.intellij", background: false))
        try fixture.text("Games/Helper.app/Contents/Info.plist", plist("org.games.helper", background: true))
        let paths = ["home/Library/Application Support/JetBrains/Daemon/d.app", "home/Library/Application Support/JetBrains/Toolbox/apps/IDE.app",
                     "Games/Helper.app"].map(fixture.path)
        let apps = InstalledApps.inventory(ofAppsAt: paths, homePath: fixture.path("home"), isDiscarded: { _ in false })
        #expect(apps.bundleIDs == ["com.jetbrains.intellij", "org.games.helper"])
        #expect(apps.names.contains("thing") && apps.names.contains("intellij"))
    }

    // MARK: - Unused apps

    @Test func appsAreJudgedUnusedByTheirDataWhenSpotlightDoesNotKnow() throws {
        let sandbox = try Sandbox()
        func app(_ name: String, id: String) throws {
            try sandbox.fixture.text("home/Applications/\(name).app/Contents/Info.plist",
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>")
            try sandbox.fixture.file("home/Applications/\(name).app/Contents/MacOS/\(name)", bytes: 5000)
        }
        try app("Dusty", id: "org.dusty.app")
        try app("Daily", id: "org.daily.app")
        try app("Silent", id: "org.silent.app")
        try app("Busy", id: "org.busy.app")
        try sandbox.fixture.file("home/Library/Preferences/org.dusty.app.plist", bytes: 100, modified: ago(sandbox, days: 500))
        try sandbox.fixture.file("home/Library/Caches/org.dusty.app/c.bin", bytes: 2_000_000, modified: ago(sandbox, days: 400))
        try sandbox.fixture.file("home/Library/Preferences/org.daily.app.plist", bytes: 100, modified: ago(sandbox, days: 500))
        try sandbox.fixture.file("home/Library/Caches/org.daily.app/c.bin", bytes: 100, modified: ago(sandbox, days: 1))
        try sandbox.fixture.file("home/Library/Preferences/org.busy.app.plist", bytes: 100, modified: ago(sandbox, days: 500))

        var context = sandbox.context(running: ["org.busy.app"])
        context.installedBundleIDs.formUnion(["org.dusty.app", "org.daily.app", "org.silent.app", "org.busy.app"])
        let findings = try sandbox.classify(catalog(), context: context)
        let unused = findings.filter { $0.source == .heuristic("unused-app") }
        // Daily wrote yesterday, Silent left no trace, Busy is running.
        #expect(unused.map(\.title) == ["Dusty"])
        let dusty = try #require(unused.first)
        #expect(dusty.trashable == false && dusty.label == .attention)
        #expect(abs((dusty.lastUsed ?? .distantPast).timeIntervalSince(ago(sandbox, days: 400))) < 5)
        #expect(dusty.explanation.contains("13 months") && dusty.explanation.contains("2 MB"))
    }

    // MARK: - Catalog

    @Test func bundledVendorsAreValidAndTooBroadOwnersAreRejected() throws {
        let bundled = try RuleCatalog.bundled()
        #expect((bundled.vendors ?? []).contains { $0.name == "JetBrains" })
        #expect((bundled.leftoverIgnore ?? []).contains("MobileSync"))

        let broad = RuleCatalog(version: 1, rules: [], vendors: [AppVendor(name: "Bad", owners: ["com."])])
        #expect(throws: RuleCatalog.ValidationError.self) { try broad.validate() }
        let deep = RuleCatalog(version: 1, rules: [], vendors: [AppVendor(name: "Bad", owners: ["com.bad."], folders: ["a/b/c"])])
        #expect(throws: RuleCatalog.ValidationError.self) { try deep.validate() }
    }
}
