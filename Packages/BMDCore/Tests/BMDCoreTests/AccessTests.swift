import Foundation
import Testing

@testable import BMDCore

@Suite struct AccessTests {
    private typealias Result = FullDiskAccessProbe.Result

    @Test func theAnswerNeedsMoreThanOnePlace() {
        #expect(Result().state == .unknown)
        #expect(Result(opened: 0, refused: 6).state == .off)
        #expect(Result(opened: 6, refused: 0).state == .on)
        // A data vault or a security tool keeps one place shut.
        #expect(Result(opened: 5, refused: 1).state == .on)
        // A person allowed one folder only.
        #expect(Result(opened: 1, refused: 5).state == .partial)
        #expect(Result(opened: 1, refused: 0).state == .on)
    }

    /// macOS 27 no longer has the TCC database where it used to be. A place that is gone says
    /// nothing; taking it for an answer left the switch dark for ever.
    @Test func placesThatDoNotExistSayNothing() throws {
        let home = NSTemporaryDirectory() + "bmd-access-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/Library/Safari", withIntermediateDirectories: true)
        #expect(FullDiskAccessProbe.check(homePath: home, wholeDisk: false) == Result(opened: 1, refused: 0))
        #expect(FullDiskAccessProbe.check(homePath: home, wholeDisk: false).state == .on)

        try FileManager.default.createDirectory(atPath: home + "/Library/Mail", withIntermediateDirectories: true)
        for folder in ["Safari", "Mail"] { chmod(home + "/Library/" + folder, 0) }
        #expect(FullDiskAccessProbe.check(homePath: home, wholeDisk: false) == Result(opened: 0, refused: 2))
        for folder in ["Safari", "Mail"] { chmod(home + "/Library/" + folder, 0o700) }
        #expect(FullDiskAccessProbe.check(homePath: home + "/nobody", wholeDisk: false).state == .unknown)
    }
}
