import Darwin
import Foundation
import Testing
@testable import BMDCore

@Suite struct TrashTests {
    let fixture: Fixture
    let home: String

    init() throws {
        fixture = try Fixture()
        home = fixture.path("home")
        try fixture.dir("home")
        try fixture.dir("trash")
    }

    /// Moves into a folder of the fixture instead of the real Trash.
    private func trasher(root: String? = nil, fileIDs: [String: UInt64]? = nil, beforeMove: @escaping @Sendable () -> Void = {}) -> Trasher {
        let trash = fixture.path("trash")
        return Trasher(grantedRoot: root ?? home, pathGuard: PathGuard(homePath: home), fileIDs: fileIDs) { url in
            beforeMove()
            if url.lastPathComponent == "locked" { throw CocoaError(.fileWriteNoPermission) }
            let target = trash + "/" + UUID().uuidString
            guard rename(url.path, target) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return URL(fileURLWithPath: target)
        }
    }

    private func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private func refused(_ outcome: TrashOutcome) -> Bool {
        if case .refused = outcome.failure { return true }
        return false
    }

    private func scan() throws -> FileNode {
        var options = ScanOptions()
        options.sizeFloor = 0
        return try Scanner(options: options).scan(home).root
    }

    @Test func movesOnlyAllowedItems() throws {
        let cache = try fixture.file("home/Library/Caches/com.foo.bar/x")
        try fixture.dir("home/Documents")
        let key = try fixture.file("home/.ssh/id_key")
        let locked = try fixture.file("home/code/locked")
        let other = try fixture.file("other/file")
        let folder = (cache as NSString).deletingLastPathComponent
        let outcomes = trasher().trash([
            folder, home + "/Documents", other, home, key, locked, home + "/../other/file", home + "/missing", home + "sibling/x", home + "/",
        ])
        #expect(outcomes.map(\.succeeded) == [true] + Array(repeating: false, count: 9))
        #expect(!exists(folder) && exists(key) && exists(other) && exists(locked))
        if case .system = outcomes[5].failure {} else { Issue.record("expected a system failure") }
        if case .system = outcomes[7].failure {} else { Issue.record("a missing item is a system failure") }
        for index in [1, 2, 3, 4, 6, 8, 9] { #expect(refused(outcomes[index]), "\(outcomes[index].path)") }
    }

    @Test func refusesWhenAFolderOnTheWayBecameALink() throws {
        let item = try fixture.file("home/code/app/build/out.bin")
        let secret = try fixture.file("home/.ssh/out.bin")
        let ids = try scan().fileIDs(of: [item])
        // After the scan, `build` is swapped for a link to a protected folder.
        rename(fixture.path("home/code/app/build"), fixture.path("home/code/app/old"))
        symlink(fixture.path("home/.ssh"), fixture.path("home/code/app/build"))
        #expect(refused(trasher(fileIDs: ids).trash([item])[0]))
        #expect(refused(trasher().trash([item])[0]), "links are noticed without file numbers too")
        #expect(exists(secret))
        // Higher up, and pointing outside the granted folder.
        let outside = try fixture.file("outside/app/data")
        symlink(fixture.path("outside"), fixture.path("home/link"))
        #expect(refused(trasher().trash([home + "/link/app/data"])[0]))
        #expect(exists(outside))
    }

    @Test func aLinkIsMovedWithoutItsTarget() throws {
        let target = try fixture.file("home/.ssh/id_key")
        let link = home + "/old-link"
        symlink(target, link)
        let ids = try scan().fileIDs(of: [link])
        #expect(ids[link] != nil)
        #expect(trasher(fileIDs: ids).trash([link])[0].succeeded)
        #expect(!exists(link) && exists(target))
    }

    @Test func refusesAnythingThatTookTheItemsPlace() throws {
        let folder = try fixture.dir("home/code/cache")
        let file = try fixture.file("home/code/big.bin")
        let gone = try fixture.file("home/code/gone.bin")
        let same = try fixture.file("home/code/same.bin")
        let ids = try scan().fileIDs(of: [folder, file, gone, same])
        #expect(ids.count == 4)
        // Kept aside, so that the replacements cannot get the same file numbers.
        for path in [folder, file, gone] { rename(path, path + ".old") }
        try fixture.file("home/code/cache/thesis.txt")
        symlink(fixture.path("home/code/same.bin"), file)
        try fixture.dir("home/code/gone.bin")
        // Writing into a file does not make it another one.
        let handle = try #require(FileHandle(forWritingAtPath: same))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()

        let outcomes = trasher(fileIDs: ids).trash([folder, file, gone, same])
        #expect(outcomes.map(refused) == [true, true, true, false])
        #expect(outcomes[3].succeeded)
        #expect(exists(folder + "/thesis.txt"))
        // Nothing the scan did not see can be moved.
        let new = try fixture.file("home/code/new.bin")
        #expect(refused(trasher(fileIDs: ids).trash([new])[0]))
    }

    @Test func reportsASwapDuringTheMove() throws {
        let item = try fixture.file("home/code/cache.bin")
        let ids = try scan().fileIDs(of: [item])
        let outcome = trasher(fileIDs: ids, beforeMove: {
            rename(item, item + ".old")
            FileManager.default.createFile(atPath: item, contents: Data("mine".utf8))
        }).trash([item])[0]
        #expect(refused(outcome))
        if case .refused(let text) = outcome.failure { #expect(text.contains("Put it back")) }
    }

    @Test func aGrantedFolderReachedThroughALinkIsCheckedForReal() throws {
        let key = try fixture.file("home/.ssh/id_key")
        symlink(home, fixture.path("alias"))
        let root = fixture.path("alias")
        #expect(refused(trasher(root: root).trash([root + "/.ssh/id_key"])[0]))
        #expect(exists(key))
    }

    @Test func fileNumbersIncludeSmallEntriesAndHardLinks() throws {
        let small = try fixture.file("home/Library/Preferences/com.foo.app.plist", bytes: 10)
        let linked = try fixture.file("home/a.bin", bytes: 5000)
        link(linked, home + "/b.bin")
        var options = ScanOptions()
        options.listAllChildrenOf = [home + "/Library/Preferences"]
        let root = try Scanner(options: options).scan(home).root
        var info = stat()
        lstat(small, &info)
        #expect(root.fileIDs(of: [small]) == [small: info.st_ino])
        #expect(root.fileIDs(of: [home, home + "/nothing", "/elsewhere/x"]).isEmpty)
        lstat(linked, &info)
        let ids = try scan().fileIDs(of: [linked, home + "/b.bin"])
        #expect(ids.count == 1 && ids.values.first == info.st_ino, "a file with two names is counted under one of them")
    }
}

@Suite struct PathGuardSpellingTests {
    let guardian = PathGuard(homePath: "/Users/me", appBundlePath: "/Users/me/Apps/bmd.app")

    @Test func otherSpellingsOfProtectedPlacesAreProtected() {
        for path in [
            "/Users/me/.SSH/id", "/users/ME/.ssh/id", "/Users/me/.\u{17F}\u{17F}h/id", "/Users/me/.\u{DF}h/id",
            "/Users/me/.ssh/\u{301}id", "/Users/me/\u{301}x/../.ssh", "/Users/me/.ssh\0x", "/Users/me/library/\u{212A}eychains/login",
            "/Users/me/Pictures/P.PHOTOSLIBRARY/a.jpg", "/SYSTEM/Library", "/.vol/1/2", "/.file/id=1.2", "/.resolve/1/Users/me/x", "/.nofollow/Users/me/x",
        ] {
            #expect(guardian.isProtected(path), "\(path.debugDescription)")
        }
    }

    @Test func foldersHoldingProtectedPlacesAreProtected() {
        for path in ["/private/var", "/Users/me/Apps", "/Users/me/Library"] { #expect(guardian.isProtected(path), "\(path)") }
    }

    @Test func similarNamesStayAllowed() {
        for path in [
            "/Users/me/.sshfs", "/Users/me/ssh/id", "/Users/me/Apps2/x", "/Users/me/Apps/bmd.app.old", "/Users/me/caf\u{E9}/x",
            "/private/var/folders/ab/cd/C/com.foo", "/Users/me/\u{301}x", "/Users/me/photoslibrary/x",
        ] {
            #expect(!guardian.isProtected(path), "\(path.debugDescription)")
        }
    }

    @Test func accentedHomeFoldersMatchInEitherForm() {
        #expect(PathGuard(homePath: "/Users/jos\u{E9}").isProtected("/Users/jose\u{301}/.ssh/id"))
    }
}
