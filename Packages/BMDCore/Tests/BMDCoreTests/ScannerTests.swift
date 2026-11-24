import Foundation
import Testing

@testable import BMDCore

@Suite struct ScannerTests {
    private func scan(_ fixture: Fixture, floor: Int64 = 0, markers: Set<String> = []) throws -> ScanResult {
        var options = ScanOptions()
        options.sizeFloor = floor
        options.markerNames = markers
        return try Scanner(options: options).scan(fixture.root)
    }

    @Test func totalsMatchDiskUsage() throws {
        let fixture = try Fixture()
        try fixture.file("a/one.bin", bytes: 3_000_000)
        try fixture.file("a/b/two.bin", bytes: 700_000)
        try fixture.file("a/b/c/three.bin", bytes: 5)
        try fixture.file("d/four.bin", bytes: 1_234_567)
        for index in 0..<200 { try fixture.file("many/f\(index).txt", bytes: 100 + index) }

        let result = try scan(fixture)
        let expected = try fixture.diskUsage()

        #expect(result.files == 204)
        #expect(result.root.fileCount == 204)
        let difference = abs(result.root.size - expected)
        #expect(Double(difference) <= Double(expected) * 0.01, "scanner \(result.root.size) vs du \(expected)")
        #expect(result.root.path == fixture.root)
    }

    @Test func childrenAreSortedLargestFirstAndPathsResolve() throws {
        let fixture = try Fixture()
        try fixture.file("small/x.bin", bytes: 10_000)
        try fixture.file("big/y.bin", bytes: 2_000_000)
        try fixture.file("mid/z.bin", bytes: 500_000)

        let root = try scan(fixture).root
        #expect(root.children.map(\.name) == ["big", "mid", "small"])
        let file = try #require(root.descendant(["big", "y.bin"]))
        #expect(!file.isDirectory)
        #expect(file.path == fixture.path("big/y.bin"))
    }

    @Test func entriesBelowFloorAreRolledIntoParent() throws {
        let fixture = try Fixture()
        try fixture.file("keep/large.bin", bytes: 3_000_000)
        try fixture.file("keep/tiny.txt", bytes: 10)
        try fixture.file("drop/tiny.txt", bytes: 10)

        let root = try scan(fixture, floor: 1 << 20).root
        #expect(root.children.map(\.name) == ["keep"])
        let keep = try #require(root.child(named: "keep"))
        #expect(keep.children.map(\.name) == ["large.bin"])
        #expect(keep.fileCount == 2)
        #expect(root.fileCount == 3)
        #expect(root.size > keep.size, "dropped directory still counts toward the total")
    }

    @Test func hardLinksAreCountedOnce() throws {
        let fixture = try Fixture()
        let original = try fixture.file("a/data.bin", bytes: 2_000_000)
        try fixture.dir("b")
        try FileManager.default.linkItem(atPath: original, toPath: fixture.path("b/link.bin"))
        try FileManager.default.linkItem(atPath: original, toPath: fixture.path("b/link2.bin"))

        let result = try scan(fixture)
        #expect(result.root.fileCount == 1)
        #expect(result.root.size >= 2_000_000 && result.root.size < 2_100_000)
    }

    @Test func symlinksAreNotFollowed() throws {
        let fixture = try Fixture()
        try fixture.file("real/data.bin", bytes: 1_000_000)
        try FileManager.default.createSymbolicLink(atPath: fixture.path("real/loop"), withDestinationPath: fixture.root)
        try FileManager.default.createSymbolicLink(atPath: fixture.path("alias"), withDestinationPath: fixture.path("real"))

        let result = try scan(fixture)
        #expect(result.root.size >= 1_000_000 && result.root.size < 1_100_000)
        #expect(result.root.child(named: "alias") == nil || result.root.child(named: "alias")?.isDirectory == false)
    }

    @Test func unreadableDirectoryIsReportedNotFatal() throws {
        let fixture = try Fixture()
        try fixture.file("open/a.bin", bytes: 100_000)
        try fixture.file("locked/secret.bin", bytes: 100_000)
        chmod(fixture.path("locked"), 0)
        defer { chmod(fixture.path("locked"), 0o755) }

        let result = try scan(fixture)
        #expect(result.skipped == [SkippedLocation(path: fixture.path("locked"), reason: .permissionDenied)])
        #expect(result.root.fileCount == 1)
    }

    @Test func deepNestingIsHandled() throws {
        let fixture = try Fixture()
        let deep = (0..<120).map { "d\($0)" }.joined(separator: "/")
        try fixture.file(deep + "/leaf.bin", bytes: 50_000)

        let root = try scan(fixture).root
        #expect(root.fileCount == 1)
        let leaf = try #require(root.descendant(deep.split(separator: "/").map(String.init) + ["leaf.bin"]))
        #expect(leaf.path == fixture.path(deep + "/leaf.bin"))
    }

    @Test func markersAndModificationTimesAreRecorded() throws {
        let fixture = try Fixture()
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        let newer = Date(timeIntervalSince1970: 1_600_000_000)
        try fixture.file("proj/package.json", bytes: 20, modified: newer)
        try fixture.file("proj/node_modules/lib/index.js", bytes: 400_000, modified: old)
        try fixture.file("proj/src/tiny/a.js", bytes: 20, modified: old)

        let root = try scan(fixture, floor: 100_000, markers: ["package.json", "node_modules"]).root
        let project = try #require(root.child(named: "proj"))
        #expect(Set(project.markers) == ["package.json", "node_modules"])
        #expect(project.children.map(\.name) == ["node_modules"])
        #expect(project.newestLocal == 1_600_000_000, "own files and pruned subdirectories")
        #expect(project.child(named: "node_modules")?.newest == 1_500_000_000)
        #expect(project.newest == 1_600_000_000)
    }

    @Test func excludedPathsAreNotEntered() throws {
        let fixture = try Fixture()
        try fixture.file("in/a.bin", bytes: 100_000)
        try fixture.file("out/b.bin", bytes: 100_000)

        var options = ScanOptions()
        options.sizeFloor = 0
        options.excludedPaths = [fixture.path("out")]
        let result = try Scanner(options: options).scan(fixture.root)
        #expect(result.root.children.map(\.name) == ["in"])
        #expect(result.skipped.isEmpty)
    }

    @Test func skipHookKeepsTheScanOutOfFolders() throws {
        let fixture = try Fixture()
        try fixture.file("in/a.bin", bytes: 100_000)
        try fixture.file("in/private/b.bin", bytes: 100_000)
        try fixture.file("Photos.photoslibrary/c.bin", bytes: 100_000)
        var options = ScanOptions()
        options.sizeFloor = 0
        options.skipDirectory = { _, name in name == "private" || name.hasSuffix(".photoslibrary") }
        let result = try Scanner(options: options).scan(fixture.root)
        #expect(result.files == 1 && result.root.children.map(\.name) == ["in"])
        #expect(result.skipped.isEmpty, "left out on purpose is not the same as unreadable")
    }

    @Test func standardPolicyAvoidsPersonalDataAndMountPoints() {
        let home = "/Users/me"
        let disk = ScanPolicy.standard(root: "/", homePath: home)
        func skipped(_ path: String, policy: (String, String) -> Bool) -> Bool { policy(path, (path as NSString).lastPathComponent) }

        for path in [
            "/Volumes", "/home", "/net", "/System", "/cores", "/Users/someone", "/usr/bin", "/private/etc", "/private/var/db",
            "/Users/me/Library/Mail", "/Users/me/Library/Messages", "/Users/me/Library/CloudStorage", "/Users/me/Library/Mobile Documents",
            "/Users/me/Library/Calendars", "/Users/me/Library/com.apple.something", "/Users/me/Library/Containers/com.apple.mail",
            "/Users/me/Library/Group Containers/group.com.apple.notes", "/Users/me/Library/Application Support/AddressBook",
            "/Users/me/Library/Caches/com.apple.Safari", "/Users/me/Pictures/Photos Library.photoslibrary",
            "/Users/me/Music/Music", "/Users/me/Music/Music Library.musiclibrary", "/Users/me/Movies/TV",
            "/private/var/folders/ab/xyz/C/com.apple.photolibraryd", "/private/var/folders/ab/xyz/T/com.apple.Music",
        ] {
            #expect(skipped(path, policy: disk), "\(path)")
        }
        for path in [
            "/Applications", "/Library", "/Users", "/Users/me", "/Users/Shared", "/usr", "/usr/local", "/opt", "/private/var/folders",
            "/private/var/folders/ab/xyz/C/org.vendor.app", "/Users/me/Music", "/Users/me/Music/GarageBand", "/Users/me/Pictures", "/Users/me/Movies",
            "/Users/me/Documents", "/Users/me/Downloads", "/Users/me/Library", "/Users/me/Library/Caches", "/Users/me/Library/Developer",
            "/Users/me/Library/Containers/com.docker.docker", "/Users/me/Library/Containers/org.gone.app",
            "/Users/me/Library/Caches/com.apple.dt.Xcode", "/Users/me/Library/Application Support/Code",
            "/Users/me/Library/Group Containers/ABCDE12345.org.vendor", "/Users/me/.npm", "/Users/me/code/app/private",
        ] {
            #expect(!skipped(path, policy: disk), "\(path)")
        }
        // Scanning only the home folder applies the same rules inside it.
        let homeOnly = ScanPolicy.standard(root: home, homePath: home)
        #expect(skipped("/Users/me/Library/Mail", policy: homeOnly) && !skipped("/Users/me/Library/Caches", policy: homeOnly))
    }

    @Test func cancellationStopsTheScan() throws {
        let fixture = try Fixture()
        try fixture.file("a/b.bin", bytes: 10)
        let cancellation = ScanCancellation()
        cancellation.cancel()
        #expect(throws: ScanError.cancelled) {
            try Scanner().scan(fixture.root, cancellation: cancellation)
        }
    }

    @Test func missingRootThrows() {
        #expect(throws: ScanError.self) {
            try Scanner().scan("/definitely/not/here-\(UUID().uuidString)")
        }
    }

    @Test func progressIsReported() throws {
        let fixture = try Fixture()
        for index in 0..<50 { try fixture.file("d\(index)/f.bin", bytes: 1000) }
        let seen = ProgressBox()
        _ = try Scanner().scan(fixture.root) { seen.record($0) }
        #expect(seen.last.directories >= 1)
        #expect(seen.last.currentPath.hasPrefix(fixture.root))
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ScanProgress()
    func record(_ progress: ScanProgress) { lock.withLock { value = progress } }
    var last: ScanProgress { lock.withLock { value } }
}
