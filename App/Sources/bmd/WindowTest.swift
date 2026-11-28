import AppKit

/// `bmd --windowtest <log>`: watches, closes its window, then logs whether the window is visible
/// every half second, so a script can click the Dock icon (`open -a`) and see it come back.
/// With `--live` it keeps the live view open instead and logs what bmd itself costs (`BMD_CYCLES` times ten seconds).
@MainActor
enum WindowTest {
    static func run(_ model: AppModel) {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--windowtest"), index + 1 < arguments.count else { return }
        let path = arguments[index + 1]
        func log(_ text: String) {
            let line = text + "\n"
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? line.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            log("start visible=\(AppDelegate.mainWindow?.isVisible == true)")
            model.watch.duration = .untilStopped
            model.section = .watch
            model.watch.start()
            if arguments.contains("--live"), let window = AppDelegate.mainWindow {
                // Always in sight, plainly a test, and deaf to clicks: this measures an idle window.
                window.title = "bmd TEST COPY"
                if !arguments.contains("--normal") {
                    window.level = .floating
                    window.ignoresMouseEvents = true
                }
                if arguments.contains("--front") { NSApp.activate(ignoringOtherApps: true) }
            }
            if let tab = ProcessInfo.processInfo.environment["BMD_TAB"] { model.open(AppModel.Section(rawValue: tab) ?? .watch) }
            if arguments.contains("--live") {
                try? await Task.sleep(for: .seconds(3))
                func pages(_ view: NSView?) -> [FlipBook.PageView] {
                    guard let view else { return [] }
                    return (view as? FlipBook.PageView).map { [$0] } ?? view.subviews.flatMap { pages($0) }
                }
                for _ in 0..<6 {
                    for page in pages(AppDelegate.mainWindow?.contentView) {
                        let shown = page.page.presentation()
                        log("page \(page.frame.size) moving=\(page.page.animationKeys() ?? []) ink=\(shown?.backgroundColor?.alpha ?? -1) image=\((shown?.contents as AnyObject?).map { ObjectIdentifier($0).hashValue % 1000 } ?? -1)")
                    }
                    try? await Task.sleep(for: .milliseconds(450))
                }
                // What bmd itself costs, every ten seconds: a hidden window is cheaper, so that is logged too.
                let cycles = Int(ProcessInfo.processInfo.environment["BMD_CYCLES"] ?? "") ?? 12
                let events = EventCount()
                NSEvent.addLocalMonitorForEvents(matching: .any) { events.count += 1; return $0 }
                // A pointer wandering over the window, `BMD_MOUSE` moves a second.
                if let rate = Double(ProcessInfo.processInfo.environment["BMD_MOUSE"] ?? ""), rate > 0 {
                    Task { @MainActor in
                        for step in 0... {
                            guard let window = AppDelegate.mainWindow else { return }
                            let turn = Double(step) / 40
                            let point = NSPoint(x: 340 + 300 * sin(turn), y: 380 + 340 * cos(turn * 0.7))
                            if let event = NSEvent.mouseEvent(
                                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                                NSApp.sendEvent(event)
                            }
                            try? await Task.sleep(for: .seconds(1 / rate))
                        }
                    }
                }
                // A finger on the trackpad, scrolling up and down, `BMD_SCROLL` steps a second.
                if let rate = Double(ProcessInfo.processInfo.environment["BMD_SCROLL"] ?? ""), rate > 0 {
                    Task { @MainActor in
                        func scrollers(_ view: NSView?) -> [NSScrollView] {
                            guard let view else { return [] }
                            return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollers($0) }
                        }
                        var target: NSScrollView?
                        var down = true, last = CGFloat.nan, still = 0
                        for step in 0... {
                            guard let window = AppDelegate.mainWindow else { return }
                            // Looked up now and then only: the search itself costs something.
                            if step % max(Int(rate * 5), 1) == 0 { target = scrollers(window.contentView).max { $0.frame.height < $1.frame.height } }
                            if let target,
                               let raw = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: down ? -9 : 9, wheel2: 0, wheel3: 0) {
                                // Turns round at either end, so that a short page is scrolled as much as a long one.
                                let here = target.contentView.bounds.origin.y
                                still = here == last ? still + 1 : 0
                                last = here
                                if still >= 4 { (down, still) = (!down, 0) }
                                raw.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                                if let event = NSEvent(cgEvent: raw) { target.scrollWheel(with: event) }
                                if step % max(Int(rate * 5), 1) == 0 { log("scrolled to \(target.contentView.bounds.origin.y) of \(target.documentView?.frame.height ?? 0)") }
                            }
                            try? await Task.sleep(for: .seconds(1 / rate))
                        }
                    }
                }
                // Percent depends on which core it ran on and how fast that one was; instructions do not.
                func instructions() -> UInt64 {
                    var usage = rusage_info_v4()
                    _ = withUnsafeMutablePointer(to: &usage) {
                        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
                    }
                    return usage.ri_instructions
                }
                var lastInstructions = instructions()
                var last = rusage()
                getrusage(RUSAGE_SELF, &last)
                func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
                for cycle in 1...cycles {
                    try? await Task.sleep(for: .seconds(10))
                    var now = rusage()
                    getrusage(RUSAGE_SELF, &now)
                    let user = (seconds(now.ru_utime) - seconds(last.ru_utime)) * 10, system = (seconds(now.ru_stime) - seconds(last.ru_stime)) * 10
                    last = now
                    let count = instructions()
                    let millions = Double(count &- lastInstructions) / 10_000_000
                    lastInstructions = count
                    let shown = AppDelegate.mainWindow?.occlusionState.contains(.visible) == true
                    let inside = AppDelegate.mainWindow.map { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? false
                    log(String(format: "%3d s: user %.1f%% system %.1f%% minstr/s %.0f visible=%@ active=%@ key=%@ events=%d mouse inside=%@", cycle * 10 + 6, user, system, millions,
                               "\(shown)", "\(NSApp.isActive)", "\(AppDelegate.mainWindow?.isKeyWindow == true)", events.count, "\(inside)"))
                    events.count = 0
                    for hint in model.watch.hints { log("     now: \(hint.title)") }
                }
                exit(0)
            }
            try? await Task.sleep(for: .seconds(2))
            AppDelegate.mainWindow?.performClose(nil)
            for step in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                let window = AppDelegate.mainWindow
                log("\(step) visible=\(window?.isVisible == true) minimized=\(window?.isMiniaturized == true) section=\(model.section.rawValue) windows=\(NSApp.windows.filter(\.isVisible).count)")
                // Half way: minimise it, for the second click.
                if step == 18 { window?.miniaturize(nil) }
            }
            model.watch.stop()
            try? await Task.sleep(for: .seconds(1))
            log("end")
            exit(0)
        }
    }
}

@MainActor private final class EventCount { var count = 0 }
