import AppKit
import BMDCore
import Foundation

/// Drives the real models end to end without the interface (`bmd --selftest`):
/// a disk scan of the granted folder (or `BMD_ROOT`), then a short watch session.
@MainActor
enum SelfTest {
    static func run() {
        _ = NSApplication.shared
        // Never in a person's own history: sessions are started and deleted below.
        if ProcessInfo.processInfo.environment["BMD_DATA"] == nil {
            setenv("BMD_DATA", NSTemporaryDirectory() + "bmd-selftest-\(ProcessInfo.processInfo.processIdentifier)", 1)
        }
        Task { @MainActor in
            let model = AppModel()
            var failures = 0
            func check(_ condition: Bool, _ what: String) {
                print((condition ? "ok   " : "FAIL ") + what)
                if !condition { failures += 1 }
            }

            // DISK
            if model.disk.phase == .needsAccess {
                print("skip disk scan: no folder granted (set BMD_ROOT in an unsandboxed build)")
            } else {
                model.disk.scan()
                check(model.disk.phase == .scanning, "scan starts")
                while model.disk.phase == .scanning { try? await Task.sleep(for: .milliseconds(100)) }
                check(model.disk.phase == .results, "scan finishes with results (\(model.disk.errorMessage ?? "no error"))")
                check(model.disk.scannedBytes > 0, "scanned \(model.disk.scannedBytes.sizeText)")
                print("     \(model.disk.count(.safe)) safe (\(model.disk.total(.safe).sizeText)), \(model.disk.count(.attention)) attention (\(model.disk.total(.attention).sizeText)), \(model.disk.skippedCount) skipped")
                let safe = model.disk.findings.filter { $0.label == .safe && $0.trashable }
                check(Set(safe.map(\.path)) == model.disk.selected, "safe items are pre-selected, nothing else")
                let movable = model.disk.findings.filter(\.trashable)
                check(movable.allSatisfy { model.disk.fileIDs[$0.path] != nil }, "all \(movable.count) trashable items can be recognised again")
                check(model.disk.terminal.last?.hasPrefix("> done") == true, "terminal shows completion")
                let scans = ScanHistory(path: DiskModel.historyPath).load().count
                model.disk.scan(quiet: true)
                for _ in 0..<600 where model.disk.phase == .scanning { try? await Task.sleep(for: .milliseconds(100)) }
                check(model.disk.phase == .results, "a quiet scan finishes with results too")
                for _ in 0..<50 where ScanHistory(path: DiskModel.historyPath).load().count == scans { try? await Task.sleep(for: .milliseconds(100)) }
                check(ScanHistory(path: DiskModel.historyPath).load().first?.quiet == true, "and is kept, marked quiet")
                model.disk.showSetup()
                check(model.disk.phase == .ready && model.disk.hasResults, "ACCESS opens the setup screen")
                model.disk.showResults()
                check(model.disk.phase == .results, "and leads back to the results")
                model.disk.scan()
                model.disk.cancelScan()
                while model.disk.phase == .scanning { try? await Task.sleep(for: .milliseconds(50)) }
                check(model.disk.phase == .results, "a cancelled rescan keeps the previous results")
            }

            // WATCH
            let before = model.watch.history.count
            model.watch.duration = .untilStopped
            model.watch.start()
            check(model.watch.isRunning && model.watch.showsMenuBarItem, "watch starts and shows the menu bar item")
            try? await Task.sleep(for: .seconds(13))
            check((model.watch.status?.activeSeconds ?? 0) >= 5, "status updates arrive (\(Int(model.watch.status?.activeSeconds ?? 0)) s)")
            check(model.watch.terminal.count >= 3, "ticker has lines: \(model.watch.terminal.last ?? "")")
            model.watch.showHub()
            model.open(.disk)
            model.open(.watch)
            check(model.watch.phase == .live, "WATCH opens live while a session runs")
            if CommandLine.arguments.contains("--long") {
                // Long enough for a minute to complete, so the live report has data to show.
                for _ in 0..<80 where model.watch.liveReport == nil { try? await Task.sleep(for: .seconds(1)) }
                check(model.watch.liveReport != nil, "live report appears while running (\(model.watch.liveReport?.apps.count ?? 0) apps)")
                model.watch.liveScope = .session
                for _ in 0..<50 where model.watch.liveReport?.session.activeSeconds ?? 0 < 60 { try? await Task.sleep(for: .milliseconds(100)) }
                check(model.watch.liveUpdatedAt != nil, "switching scope rebuilds it")
            }
            model.watch.stop()
            for _ in 0..<100 where model.watch.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            check(!model.watch.isRunning, "watch stops")
            for _ in 0..<100 where model.watch.unseenSession == nil { try? await Task.sleep(for: .milliseconds(100)) }
            check(model.watch.history.count == before + 1, "session is stored")
            check(model.watch.unseenSession != nil && model.watch.phase == .hub, "an unattended session waits in the history, marked new")
            if let record = model.watch.history.first { model.watch.open(record) }
            for _ in 0..<100 where model.watch.report == nil { try? await Task.sleep(for: .milliseconds(100)) }
            check(model.watch.report != nil && model.watch.phase == .report, "its report opens")
            check(model.watch.unseenSession == nil, "opening the report clears the new mark")
            if let report = model.watch.report {
                print("     \(report.apps.count) apps, \(report.findings.count) findings, top: \(report.apps.first?.name ?? "-"), own cost: \(report.ownUsage.map { Format.percent($0.averageCPU) } ?? "-")")
                check(report.ownUsage != nil, "bmd's own cost is measured")
            }
            if let record = model.watch.history.first {
                model.watch.delete(record)
                check(model.watch.history.count == before, "session can be deleted")
            }

            // Tabs
            model.watch.showHub()
            model.open(.watch)
            check(model.watch.phase == .hub, "WATCH opens on start and history when idle")
            check(model.hasFreshAdvice || model.disk.findings.isEmpty, "IMPROVE announces fresh advice after a scan and a session")
            model.open(.improve)
            check(!model.hasFreshAdvice, "opening IMPROVE clears the mark")

            // IMPROVE
            model.section = .improve
            for _ in 0..<300 where model.improve.report == nil || model.improve.isRefreshing { try? await Task.sleep(for: .milliseconds(100)) }
            if let report = model.improve.report {
                check(report.hp != nil, "health verdict built: HP \(report.hp.map(String.init) ?? "?"), confidence \(report.confidence.rawValue)")
                check(!report.areas.isEmpty, "areas scored: " + report.areas.map { "\($0.kind.rawValue) \($0.score.map(String.init) ?? "-")" }.joined(separator: ", "))
                print("     \(report.advice.count) tips: " + report.advice.prefix(4).map(\.id).joined(separator: ", "))
                if let battery = report.areas.first(where: { $0.kind == .battery }) {
                    check(!battery.note.hasPrefix("Capacity unknown"), "battery read: " + battery.note)
                }
                check(!model.improve.checkup.isEmpty, "checkup: " + model.improve.checkup.map { "\($0.id)=\(ImproveView.describe($0.status).word.lowercased()) \($0.isSettled ? "" : ImproveView.describe($0.status).note)" }.joined(separator: ", "))
                check(!model.improve.speech.isEmpty, "the monster says: " + model.improve.speech.joined(separator: " / "))
            } else {
                check(false, "health verdict built (\(model.improve.errorMessage ?? "no report"))")
            }

            print(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED (\(failures))")
            exit(failures == 0 ? 0 : 1)
        }
        RunLoop.main.run()
    }
}
