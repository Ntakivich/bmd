import AppKit
import BMDCore
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Section: String, CaseIterable { case disk = "DISK", watch = "WATCH", improve = "IMPROVE" }
    var section: Section = .disk {
        didSet {
            guard section == .improve else { return }
            hasFreshAdvice = false
            if autoRefresh, oldValue != .improve { refreshImprove() }
        }
    }
    /// Off for design snapshots, which show sample data.
    var autoRefresh = true
    /// A scan or a session brought news to IMPROVE that has not been looked at.
    private(set) var hasFreshAdvice = false
    let disk = DiskModel()
    let watch = WatchModel()
    let improve = ImproveModel()

    var mood: HealthMood { improve.mood }

    init() {
        // New evidence rebuilds the verdict at once, so the monster's mood is always current.
        disk.onScanSummary = { [weak self] in self?.newEvidence() }
        watch.onSessionFinished = { [weak self] in self?.newEvidence() }
        watch.onMinuteStored = { [weak self] in self?.newMinute($0) }
        disk.isWatching = { [weak self] in self?.watch.isRunning ?? false }
    }

    /// Once, when the app starts: the mood for the header, and the apps installed now (so that
    /// what they leave behind is recognised if they are removed before the next scan).
    func start() {
        refreshImprove()
        Task.detached(priority: .utility) { _ = ClassifierContext.live(history: AppHistory(path: DiskModel.appHistoryPath)) }
    }

    private func newEvidence() {
        refreshImprove()
        if section != .improve { hasFreshAdvice = true }
    }

    /// A running session tells IMPROVE what it sees: after its first minute, then every minute
    /// while IMPROVE is open and every five otherwise.
    private func newMinute(_ minutes: Int) {
        guard autoRefresh, section == .improve || minutes == 1 || minutes.isMultiple(of: 5) else { return }
        improve.refresh(watch: watch) { [weak self] hasNews in
            if hasNews, self?.section != .improve { self?.hasFreshAdvice = true }
        }
    }

    func refreshImprove(byHand: Bool = false) {
        improve.refresh(watch: watch, byHand: byHand)
    }

    /// A press on a tab. WATCH always lands on its home: live while running, else start and history.
    func open(_ section: Section) {
        if section == .watch { watch.showHome() }
        self.section = section
    }

    func loadSample(freshAdvice: Bool) { hasFreshAdvice = freshAdvice }

    /// Carries out an IMPROVE action: most lead to another section or to System Settings.
    func perform(_ action: AdviceAction) {
        switch action {
        case .scanDisk:
            section = .disk
            if disk.phase == .needsAccess { disk.grantAccess() } else { disk.rescan() }
        case .scanFully:
            section = .disk
            if disk.phase == .needsAccess { disk.grantAccess() } else { disk.fullScan() }
        case .showDisk(let focus):
            section = .disk
            if disk.phase == .needsAccess { disk.grantAccess() } else { disk.focus(focus) }
        case .watch(let minutes):
            section = .watch
            if !watch.isRunning { watch.start(minutes: minutes) } else { watch.showLive() }
        case .openWatchSession(let id):
            section = .watch
            watch.open(sessionID: id)
        case .showLive:
            section = .watch
            watch.showHome()
        case .openSettings(_, let url):
            if let url = URL(string: url) { NSWorkspace.shared.open(url) }
        case .openApp(_, let path):
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .copy(_, let command):
            disk.copy(command)
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    var delegate: AppDelegate?
    /// Taller only for design snapshots of long pages.
    var height: CGFloat = 760
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button { model.open(.improve) } label: {
                    AnimatedMonster(mood: model.mood, pixel: 2).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.improve.hp.map { "Health \($0) of 100. Opens IMPROVE" } ?? "Opens IMPROVE")
                Text("bmd").font(Theme.display(16))
                Spacer()
                ForEach(AppModel.Section.allCases, id: \.self) { section in
                    let news = section == .improve && model.hasFreshAdvice
                    Button(section.rawValue) { model.open(section) }
                        .buttonStyle(PixelButtonStyle(kind: model.section == section ? .primary : .secondary))
                        .overlay(alignment: .topTrailing) { if news { NewsDot().offset(x: 2, y: -2) } }
                        .accessibilityAddTraits(model.section == section ? .isSelected : [])
                        .accessibilityValue(news ? "new advice" : "")
                }
            }
            Rectangle().fill(Theme.line).frame(height: Theme.unit)
            switch model.section {
            case .disk: DiskView(model: model.disk, checksLive: model.autoRefresh)
            case .watch: WatchView(model: model.watch)
            case .improve:
                ImproveView(model: model.improve, perform: model.perform, refresh: { model.refreshImprove(byHand: true) }, watch: model.watch)
            }
        }
        .padding(20)
        // Shorter on small screens or with larger text: every page scrolls or has room to give.
        .frame(width: 680)
        .frame(minHeight: 560, idealHeight: height, maxHeight: height)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .onAppear {
            delegate?.openMainWindow = { openWindow(id: "main") }
            if model.autoRefresh { model.disk.fullDisk.check(granted: model.disk.grantedPath) }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keepsRunning: () -> Bool = { false }
    /// SwiftUI's way to open the window, once a view has handed it over.
    var openMainWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // While watching (or holding an unread report) bmd lives on in the menu bar.
        !keepsRunning()
    }

    /// A click on the Dock icon. The system's own answer counts the menu bar item as a visible
    /// window and does nothing, so the main window is looked for by name.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        revealMainWindow()
        return false
    }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    func revealMainWindow() {
        if let window = Self.mainWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    private func reveal(_ action: () -> Void) {
        model.section = .watch
        action()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        if model.watch.isRunning {
            Text("Running for \(Format.duration(model.watch.status?.activeSeconds ?? 0))")
            if let top = model.watch.status?.interval.topName {
                Text("Busiest now: \(top)")
            }
            Button("Live View") { reveal { model.watch.showLive() } }
            Button("Stop Watching") { model.watch.stop() }
        } else {
            Text("Not watching")
        }
        Divider()
        // History is always here: the newest few reports, one click away.
        if let hp = model.improve.hp {
            Button("Health: \(hp) of 100") {
                model.section = .improve
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
        }
        Text("History")
        ForEach(model.watch.history.prefix(5)) { record in
            let isNew = record.id == model.watch.unseenSession
            Button("\(isNew ? "New: " : "")\(record.startedAt.stamp), \(Format.duration(record.activeSeconds))") {
                reveal { model.watch.open(record) }
            }
        }
        if model.watch.history.isEmpty { Text("No sessions yet") }
        Button("All Sessions") { reveal { model.watch.showHub() } }
        Divider()
        Button("Quit bmd") { NSApp.terminate(nil) }
    }
}

/// A view of its own, so that the monster's steps redraw the menu bar item and nothing else.
private struct MenuBarMonster: View {
    let model: AppModel

    var body: some View {
        Image(nsImage: model.watch.menuSprite(model.mood).image(pixel: 1, template: true))
            .accessibilityLabel(model.watch.isRunning ? "bmd is watching" : "bmd report ready")
    }
}

struct BMDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    // Plain storage instead of @State: the App value is created once, and this keeps the
    // build independent of SwiftUI's macro plugin, which only ships inside Xcode.
    private let model: AppModel

    init() {
        model = AppModel()
        model.start()
        if CommandLine.arguments.contains("--windowtest") { WindowTest.run(model) }
    }

    var body: some Scene {
        Window("bmd", id: "main") {
            RootView(model: model, delegate: delegate)
                .onAppear { delegate.keepsRunning = { [model] in model.watch.showsMenuBarItem } }
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra(isInserted: Binding(get: { model.watch.showsMenuBarItem }, set: { _ in })) {
            MenuContent(model: model)
        } label: {
            MenuBarMonster(model: model)
        }
    }
}
