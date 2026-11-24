import Darwin
import Foundation

/// Finds data left behind by apps that are no longer installed.
///
/// Evidence, from strongest to weakest:
/// 1. **Seen here before.** bmd remembers installed apps (`AppHistory`): their ids, their
///    helpers' ids, names and group containers. Once one is gone, its data is known exactly.
/// 2. **Known vendor.** A curated vendor (`JetBrains`) none of whose apps is installed.
/// 3. **Known paths.** The path is in the leftovers catalog (from Homebrew Cask) and none of
///    the apps that use it is installed.
/// 4. **Bundle id.** The entry is named by a bundle id that nothing installed, registered or
///    running owns, and whose vendor has no other app here (unless macOS's installer log
///    shows exactly this app was installed).
/// 5. **Name only.** A folder whose name matches no installed app and that has been quiet
///    for a while. A name alone never makes anything safe.
///
/// Labels: safe when the evidence is exact, attention when the folder may hold the user's
/// own work, was written to very recently without proof of removal, or is judged by name.
/// Items in `/Library` need an administrator and are only pointed at.
struct OrphanDetector {
    let context: ClassifierContext
    var vendors: [AppVendor] = []
    var index = LeftoverIndex(LeftoverCatalog())
    /// Folders holding entries of several apps, by place key; see `LeftoverCatalog.sharedParents`.
    var sharedParents: [String: Set<String>] = [:]
    /// Name globs (case-insensitive) never reported as leftovers: parts of macOS, shared
    /// frameworks, command-line tools that are not apps.
    var ignored: [String] = []
    /// Name-only leftovers must be untouched for this long.
    var nameOnlyMinimumDays = 60

    static let category = "App leftovers"

    /// A folder with one entry per app.
    struct Place: Sendable {
        /// `~/Library/Caches` or `/Library/Caches`.
        let key: String
        /// Removed from entry names to get the id (`com.foo.app.plist`).
        var suffixes: [String] = []
        /// Only entries with one of the suffixes count.
        var suffixRequired = false
        /// Folders here may be named after an app rather than a bundle id.
        var namedFolders = false
        /// Entries are group containers (`TEAMID.name`, `group.name`).
        var groups = false

        var isSystem: Bool { !key.hasPrefix("~") }
        var title: String { isSystem ? key : (key as NSString).lastPathComponent }
        var components: [String] { key.split(separator: "/").dropFirst(isSystem ? 0 : 1).map(String.init) }
    }

    /// Longer keys first, so a path belongs to the most specific place.
    static let places: [Place] = [
        Place(key: "~/Library/Containers"),
        Place(key: "~/Library/Group Containers", groups: true),
        Place(key: "~/Library/Application Scripts", groups: true),
        Place(key: "~/Library/Application Support", namedFolders: true),
        Place(key: "~/Library/Caches", namedFolders: true),
        Place(key: "~/Library/HTTPStorages", suffixes: [".binarycookies"]),
        Place(key: "~/Library/WebKit"),
        Place(key: "~/Library/Logs", namedFolders: true),
        Place(key: "~/Library/Saved Application State", suffixes: [".savedState"], suffixRequired: true),
        Place(key: "~/Library/Preferences/ByHost", suffixes: [".plist"], suffixRequired: true),
        Place(key: "~/Library/Preferences", suffixes: [".plist"], namedFolders: true),
        Place(key: "~/Library/LaunchAgents", suffixes: [".plist"], suffixRequired: true),
        Place(key: "/Library/Application Support"),
        Place(key: "/Library/Caches"),
        Place(key: "/Library/Logs"),
        Place(key: "/Library/Preferences", suffixes: [".plist"]),
        Place(key: "/Library/LaunchAgents", suffixes: [".plist"], suffixRequired: true),
        Place(key: "/Library/LaunchDaemons", suffixes: [".plist"], suffixRequired: true),
        Place(key: "/Library/PrivilegedHelperTools"),
        Place(key: "/Library/Audio/Plug-Ins/HAL", suffixes: [".driver"], suffixRequired: true),
    ]

    /// Analytics and crash-reporting libraries that keep data under their own id inside
    /// whichever app uses them; their folders say nothing about which app that is.
    private static let libraryPrefixes = [
        "com.bugsnag.", "com.crashlytics.", "io.fabric.", "com.firebase.", "io.sentry.", "com.segment.", "com.amplitude.",
        "com.mixpanel.", "com.appsflyer.", "com.adjust.", "com.microsoft.appcenter.", "com.plausiblelabs.",
    ]

    /// Who an entry belongs to, and how sure that is.
    private struct Verdict {
        var owner: String
        var label: DiskLabel
        var text: String
        var source: DiskFinding.Source
    }

    func detect(in home: FileNode, root: FileNode? = nil) -> [DiskFinding] {
        // With no app inventory every entry would look ownerless; refuse to guess.
        guard !context.installedBundleIDs.isEmpty else { return [] }
        let gone = context.removedApps.filter { !isPresent($0.bundleID) }
        let absent = Set(vendors.filter { !isPresent($0) }.map(\.name))
        let here = Set(context.installedBundleIDs.union(context.runningBundleIDs).map { $0.lowercased() })
        let catalogAbsent = index.apps.map { isAbsent($0, installed: here) }
        // Grouped by strength, so that the best evidence claims a path first.
        var tiers: [[DiskFinding]] = Array(repeating: [], count: 5)

        for place in Self.places {
            let directory = place.isSystem ? root.flatMap { DuplicateApps.node(at: place.key, under: $0) } : home.descendant(place.components)
            guard let directory else { continue }
            let parents = sharedParents[place.key] ?? []
            for entry in directory.allChildren where !isIgnored(entry.name) && !entry.name.lowercased().contains("com.apple.") {
                if let (tier, verdict) = judge(entry, relative: entry.name, place: place, gone: gone, absent: absent, catalogAbsent: catalogAbsent) {
                    tiers[tier].append(finding(entry, verdict, title: entry.name, place: place))
                } else if entry.isDirectory, parents.contains(where: { $0.caseInsensitiveCompare(entry.name) == .orderedSame }) {
                    // `Microsoft/Teams` inside a folder other apps of the vendor still use.
                    for inner in entry.allChildren where !isIgnored(inner.name) {
                        let relative = entry.name + "/" + inner.name
                        guard let (tier, verdict) = judge(
                            inner, relative: relative, place: place, gone: [], absent: absent, catalogAbsent: catalogAbsent) else { continue }
                        tiers[tier].append(finding(inner, verdict, title: relative, place: place))
                    }
                }
            }
        }
        if let path = context.userCacheFolder, let root, let directory = DuplicateApps.node(at: path, under: root) {
            let place = Place(key: "~/userCache")
            for entry in directory.allChildren where !isIgnored(entry.name) && !entry.name.lowercased().contains("com.apple.") {
                if let (tier, verdict) = judge(entry, relative: entry.name, place: place, gone: gone, absent: absent, catalogAbsent: []) {
                    tiers[tier].append(finding(entry, verdict, title: entry.name, place: place))
                }
            }
        }

        // Dot-folders in the home folder that belong to a vendor with no app left. Command-line
        // tools may share them, so they are only ever pointed out.
        for vendor in vendors where absent.contains(vendor.name) {
            for name in vendor.home ?? [] {
                guard let node = home.child(named: name) else { continue }
                let proof = proof(ofRemoval: vendor, id: vendor.owners[0])
                tiers[1].append(finding(node, Verdict(
                    owner: vendor.name, label: .attention,
                    text: (proof ?? "\(vendor.name) is not installed; it keeps settings and downloads here.")
                        + " Command-line tools may use it too: look inside before trashing it.",
                    source: .orphan(bundleID: vendor.owners[0])), title: name, place: Place(key: "~/Home")))
            }
        }

        let all = tiers.flatMap { $0 }
        // macOS makes an empty scripts folder for every sandboxed app and extension. Not worth a
        // row on its own, but part of the set when the app left other things too.
        let scripts = context.homePath + "/Library/Application Scripts/"
        let owners = Set(all.filter { !$0.path.hasPrefix(scripts) }.compactMap(\.owner))
        return all.filter { !$0.path.hasPrefix(scripts) || $0.size > 0 || owners.contains($0.owner ?? "") }
    }

    // MARK: - Judging one entry

    private func judge(
        _ entry: FileNode, relative: String, place: Place, gone: [AppRecord], absent: Set<String>, catalogAbsent: [Bool]
    ) -> (tier: Int, verdict: Verdict)? {
        let nested = relative.contains("/")
        var id = entry.name
        if place.key == "~/Library/Containers" {
            // iOS apps' containers are named by a UUID; find out whose it is, or leave it alone.
            guard let resolved = context.containerID(name: entry.name, path: entry.path) else { return nil }
            id = resolved
        }
        if let suffix = place.suffixes.first(where: { id.hasSuffix($0) }) {
            id.removeLast(suffix.count)
        } else if place.suffixRequired {
            return nil
        }
        if place.key.hasSuffix("/ByHost") { id = Self.withoutMachineID(id) }
        if place.key.hasSuffix("/HAL"), let identity = context.appIdentity(entry.path) { id = identity.bundleID }

        let team = place.groups ? Self.teamPrefix(of: entry.name) : nil
        if place.groups {
            if context.installedGroups.contains(entry.name) { return nil }
            if let team { id = String(entry.name.dropFirst(team.count + 1)) }
            if id.lowercased().hasPrefix("group.") { id = String(id.dropFirst(6)) }
        }
        let shaped = Self.looksLikeBundleID(id)
        // A team with other apps installed may share its group containers between them.
        let teamHere = team.map { context.installedTeamIDs.contains($0) } ?? false

        // A launch item that starts something gone is a leftover whatever it is called.
        if place.key.hasSuffix("/LaunchAgents") || place.key.hasSuffix("/LaunchDaemons"), let verdict = launchItemVerdict(entry, place: place) {
            return (0, verdict)
        }

        // 1. An app bmd has seen here.
        if let app = gone.first(where: { owns($0, entry: entry, id: id, place: place) }), !isPresent(id) {
            let userData = vendors.first { $0.owns(id: app.bundleID) }?.keepsUserData == true
            return (0, Verdict(
                owner: app.name, label: userData ? .attention : .safe,
                text: "bmd saw \(app.name) installed until \(Self.day(app.lastSeen)) and it is gone now; this was its data."
                    + (userData ? Self.userDataNote : Self.reinstallNote(app.name)),
                source: .orphan(bundleID: app.bundleID)))
        }

        // 2. A known vendor.
        if let vendor = vendor(forEntry: relative, id: id) {
            // Ids a vendor claims outright (its updater's) are its own even while that updater is still on disk.
            let claimed = vendor.claims(id: id)
            guard absent.contains(vendor.name), claimed || !(id.contains(".") && isPresent(id)) else { return nil }
            let proof = proof(ofRemoval: vendor, id: id)
            let byID = id.contains(".") && (vendor.owns(id: id) || claimed)
            let fresh = isFresh(entry) && proof == nil && !byID
            let userData = vendor.keepsUserData == true
            return (1, Verdict(
                owner: vendor.name, label: userData || fresh ? .attention : .safe,
                text: (proof ?? "\(vendor.name) is not installed; this is its data.")
                    + (userData ? Self.userDataNote : fresh ? Self.freshNote : Self.reinstallNote(vendor.name)),
                source: .orphan(bundleID: vendor.owners[0])))
        }

        // 3. A path the leftovers catalog knows.
        if !catalogAbsent.isEmpty, !place.key.hasPrefix("~/userCache") {
            let candidates = index.apps(at: relative, in: place.key)
            if !candidates.isEmpty {
                guard candidates.allSatisfy({ catalogAbsent[$0] }), !(id.contains(".") && isPresent(id)) else { return nil }
                // A plain name may also be some other app's.
                if !shaped, !context.installedAppNames.isEmpty, context.isNameOwned((entry.name as NSString).deletingPathExtension) { return nil }
                let app = candidates.map { index.apps[$0] }.min { $0.name.count < $1.name.count }!
                let proof = candidates.lazy.compactMap { self.proof(ofInstalling: index.apps[$0].name, packages: index.apps[$0].packages ?? []) }.first
                let plainFolder = entry.isDirectory && place.namedFolders && entry.name.contains(where: \.isUppercase)
                // Loose files and all-lowercase names without an id are as likely a daemon's or a
                // command-line tool's: alive when fresh, and never more than a hint.
                let vague = !shaped && !plainFolder && proof == nil
                if vague, isFresh(entry) || entry.newest == 0 { return nil }
                let holdsWork = ["Application Support", "Containers", "Group Containers"].contains(place.title)
                let sure = proof != nil || (shaped && !teamHere) || (!holdsWork && !vague)
                let fresh = isFresh(entry) && proof == nil && !shaped
                return (2, Verdict(
                    owner: app.name, label: sure && !fresh ? .safe : .attention,
                    text: (proof ?? "\(app.name) is known to keep its data here, and it is not installed.")
                        + (fresh ? Self.freshNote : sure ? Self.reinstallNote(app.name)
                            : vague ? " The name is a common one, so make sure nothing else uses it." : Self.userDataNote),
                    source: .orphan(bundleID: shaped ? id : app.name)))
            }
        }
        // A launch item whose program is there works, whoever it belongs to.
        if nested || place.key.hasSuffix("/LaunchAgents") || place.key.hasSuffix("/LaunchDaemons") { return nil }

        // 4. A bundle id nothing owns.
        if place.groups {
            // Only the `TEAMID.name` form names its owner exactly.
            guard let team, !context.installedTeamIDs.isEmpty, !context.installedTeamIDs.contains(team),
                  !isPresent(id), !sharesVendor(id) else { return place.key.hasSuffix("Scripts") && team == nil ? byID(id, shaped: shaped) : nil }
            return (3, idVerdict(id.isEmpty ? entry.name : id))
        }
        if shaped { return byID(id, shaped: true) }

        // 5. A name nothing matches.
        if place.namedFolders, entry.isDirectory, isNameOnlyLeftover(entry) { return (4, nameVerdict(entry)) }
        return nil
    }

    private func byID(_ id: String, shaped: Bool) -> (tier: Int, verdict: Verdict)? {
        guard shaped, !Self.isLibraryData(id), !isPresent(id) else { return nil }
        let record = installRecord(for: id)
        // Vendors share data between their apps, unless the installer log names exactly this one.
        guard record != nil || !sharesVendor(id) else { return nil }
        return (3, idVerdict(id, record: record))
    }

    private func owns(_ app: AppRecord, entry: FileNode, id: String, place: Place) -> Bool {
        if app.owns(id: id) { return true }
        if place.groups { return app.groups.contains(entry.name) }
        guard place.namedFolders, entry.isDirectory else { return false }
        let name = AppNames.normalize(entry.name)
        return name.count >= 4 && app.names.contains { AppNames.normalize($0) == name } && !context.isNameOwned(entry.name)
    }

    // MARK: - Presence

    private func isPresent(_ id: String) -> Bool {
        if context.isOwned(id, among: context.installedBundleIDs) { return true }
        if context.isOwned(id, among: context.runningBundleIDs) { return true }
        // Ask the system about the id and its parents (`a.b.c.d` -> `a.b.c`).
        var parts = id.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            if context.isRegistered(parts.joined(separator: ".")) { return true }
            parts.removeLast()
        }
        return false
    }

    private func isPresent(_ vendor: AppVendor) -> Bool {
        context.installedBundleIDs.contains(where: vendor.owns) || context.runningBundleIDs.contains(where: vendor.owns)
    }

    /// No app bundle with one of its names, and none of the ids its paths are named by.
    private func isAbsent(_ app: LeftoverCatalog.App, installed: Set<String>) -> Bool {
        if context.installedAppFiles.isEmpty { return false }
        if app.apps.contains(where: { context.installedAppFiles.contains(AppNames.normalize($0)) }) { return false }
        for path in app.paths where !path.contains("*") {
            var name = (path as NSString).lastPathComponent
            for suffix in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
            if installed.contains(name.lowercased()) { return false }
        }
        return true
    }

    /// Vendors often share data between their apps and background helpers
    /// (`com.vendor.updater` serving `com.vendor.app`). While any app from the same
    /// vendor is installed, its sibling ids are left alone.
    private func sharesVendor(_ id: String) -> Bool {
        var parts = id.lowercased().split(separator: ".")
        if parts.first == "group" { parts.removeFirst() }
        guard parts.count >= 2 else { return false }
        let vendor = parts[0] + "." + parts[1] + "."
        return context.installedBundleIDs.contains { $0.lowercased().hasPrefix(vendor) }
            || context.runningBundleIDs.contains { $0.lowercased().hasPrefix(vendor) }
    }

    private func vendor(forEntry relative: String, id: String) -> AppVendor? {
        vendors.first { vendor in
            (id.contains(".") && (vendor.owns(id: id) || vendor.claims(id: id)))
                || (vendor.folders ?? []).contains { Self.matches($0, relative, pathname: true) }
        }
    }

    // MARK: - Proof that an app was here

    /// The installer log entry that names this id, or a parent of it, as a package.
    private func installRecord(for id: String) -> InstallRecord? {
        let lowered = id.lowercased()
        return context.installRecords.first { record in
            record.packages.contains { package in
                let package = package.lowercased()
                return package.split(separator: ".").count >= 3 && (lowered == package || lowered.hasPrefix(package + "."))
            }
        }
    }

    private func proof(ofRemoval vendor: AppVendor, id: String) -> String? {
        if let app = context.removedApps.first(where: { vendor.owns(id: $0.bundleID) }) {
            return "bmd saw \(app.name) installed until \(Self.day(app.lastSeen)) and it is gone now; this is its data."
        }
        guard let record = context.installRecords.first(where: { $0.packages.contains { vendor.owns(id: $0) || vendor.claims(id: $0) } }) else { return nil }
        return "\(record.name) was installed on \(Self.day(record.date)) and is gone now; this is its data."
    }

    private func proof(ofInstalling name: String, packages: [String]) -> String? {
        let wanted = AppNames.normalize(name)
        guard let record = context.installRecords.first(where: { record in
            AppNames.normalize(record.name) == wanted || record.packages.contains { packages.contains($0) }
        }) else { return nil }
        return "\(record.name) was installed on \(Self.day(record.date)) and is gone now; this is its data."
    }

    /// Written to in the last two weeks: without proof that the app was removed, it may be
    /// running from somewhere bmd did not look.
    private func isFresh(_ entry: FileNode) -> Bool {
        entry.newest > 0 && context.age(of: entry.newest) < Self.quietDays * 86_400
    }

    static let quietDays: TimeInterval = 14

    private func isNameOnlyLeftover(_ entry: FileNode) -> Bool {
        let name = entry.name
        guard !context.installedAppNames.isEmpty,
              !name.contains("."),
              // All-lowercase names belong to system daemons and command-line tools.
              name.contains(where: \.isUppercase),
              UUID(uuidString: name) == nil,
              !context.isNameOwned(name) else { return false }
        // Something still writing here is alive, whatever its name.
        return entry.newest == 0 || context.age(of: entry.newest) >= TimeInterval(nameOnlyMinimumDays) * 86_400
    }

    private func isIgnored(_ name: String) -> Bool {
        ignored.contains { Self.matches($0, name) }
    }

    static func isLibraryData(_ id: String) -> Bool {
        let lowered = id.lowercased()
        return libraryPrefixes.contains { lowered.hasPrefix($0) }
    }

    // MARK: - Verdicts and findings

    private static let userDataNote = " It may hold your own work (collections, notes, projects): look inside and keep what you still need before trashing it."
    private static let freshNote = " Something wrote here in the last two weeks, so check that the app is really gone (not just moved) before trashing it."
    private static func reinstallNote(_ name: String) -> String { " If you reinstall \(name), its settings and data here will be gone." }

    private func idVerdict(_ id: String, record: InstallRecord? = nil) -> Verdict {
        let known = record.map { "\($0.name) was installed on \(Self.day($0.date)) and is gone now; this is its data (\(id))." }
        return Verdict(
            owner: record?.name ?? Self.displayName(forID: id), label: .safe,
            text: (known ?? "Data from an app that is no longer installed (\(id)). Nothing on this Mac uses it.")
                + Self.reinstallNote(record?.name ?? "the app"),
            source: .orphan(bundleID: id))
    }

    private func nameVerdict(_ node: FileNode) -> Verdict {
        let days = node.newest > 0 ? Int(context.age(of: node.newest) / 86_400) : nil
        let quiet = days.map { "nothing has written to it for \(SizeHeuristics.roughly($0))" } ?? "it is empty"
        return Verdict(
            owner: node.name, label: .attention,
            text: "No installed app matches the name \"\(node.name)\" and \(quiet), so it is probably left over "
                + "from an app you removed. A name alone is not proof: check what is inside before trashing it.",
            source: .heuristic("leftover-by-name"))
    }

    private func launchItemVerdict(_ node: FileNode, place: Place) -> Verdict? {
        guard !node.isDirectory, let item = LaunchItems.parse(plistAt: node.path, scope: .userAgent),
              let program = item.program, !item.programExists else { return nil }
        let vendor = vendors.first { $0.owns(id: item.label) }
        let owner = vendor?.name ?? (Self.looksLikeBundleID(item.label) ? Self.displayName(forID: item.label) : item.label)
        return Verdict(
            owner: owner, label: .safe,
            text: "Asks macOS to start \(program) automatically, but that program no longer exists: "
                + "the app it came with was removed. Trashing it changes nothing except that macOS stops trying.",
            source: .orphan(bundleID: item.label))
    }

    private func finding(_ node: FileNode, _ verdict: Verdict, title: String, place: Place) -> DiskFinding {
        let modified = node.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(node.newest)) : nil
        let location = place.key == "~/userCache" ? "Temporary cache" : place.title
        return DiskFinding(
            path: node.path, title: "\(location)/\(title)", category: Self.category,
            label: place.isSystem ? .attention : verdict.label,
            explanation: verdict.text + (place.isSystem
                ? " It is in a system folder, so bmd cannot move it: press SHOW IN FINDER and move it to the Trash there; Finder asks for your password."
                : ""),
            size: node.size, modified: modified, trashable: !place.isSystem, command: nil,
            source: verdict.source, owner: verdict.owner, lastUsed: modified)
    }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_GB")))
    }

    // MARK: - Names

    /// A readable app name from a bundle id: `com.skype.skype` -> `Skype`.
    static func displayName(forID id: String) -> String {
        var parts = id.split(separator: ".").map(String.init)
        if parts.first?.lowercased() == "group" { parts.removeFirst() }
        // `com.spotify.client` is Spotify, not "Client".
        let generic: Set<String> = ["app", "mac", "macos", "osx", "ios", "desktop", "client", "main", "helper", "global", "www"]
        let named = parts.count >= 3 && generic.contains(parts[2].lowercased()) ? parts[1] : parts.count >= 3 ? parts[2] : parts.last
        guard let product = named, let first = product.first else { return id }
        return first.isLowercase ? first.uppercased() + product.dropFirst() : product
    }

    static func matches(_ pattern: String, _ name: String, pathname: Bool = false) -> Bool {
        fnmatch(pattern, name, FNM_CASEFOLD | (pathname ? FNM_PATHNAME : 0)) == 0
    }

    /// `com.foo.App.2D6E0191-050F-5E21-8634-ACD0B550440E` (a per-machine settings file) -> `com.foo.App`.
    static func withoutMachineID(_ id: String) -> String {
        guard let dot = id.lastIndex(of: "."), UUID(uuidString: String(id[id.index(after: dot)...])) != nil else { return id }
        return String(id[..<dot])
    }

    /// Reverse-DNS with at least three components, and not Apple's.
    static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        for part in parts {
            guard !part.isEmpty, part.unicodeScalars.allSatisfy({ allowed.contains($0) && $0.isASCII }) else { return false }
        }
        guard let first = parts.first, first.count >= 2, first.count <= 6,
              first.allSatisfy({ $0.isLetter }) else { return false }
        let lowered = name.lowercased()
        return !lowered.hasPrefix("com.apple.") && !lowered.hasPrefix("group.com.apple.")
    }

    /// `ABCDE12345.rest` -> `ABCDE12345` (Apple team ids are 10 uppercase alphanumerics).
    static func teamPrefix(of name: String) -> String? {
        guard let dot = name.firstIndex(of: ".") else { return nil }
        let prefix = name[..<dot]
        guard prefix.count == 10,
              prefix.allSatisfy({ $0.isASCII && ($0.isNumber || ($0.isLetter && $0.isUppercase)) }) else { return nil }
        return String(prefix)
    }
}
