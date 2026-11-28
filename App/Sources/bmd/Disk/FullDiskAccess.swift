import AppKit
import BMDCore
import Observation

/// Whether macOS lets bmd read everything, and what to do when it does not.
@MainActor
@Observable
final class FullDiskAccess {
    private static let key = "fullDiskAccessBuild"
    private(set) var state: FullDiskAccessProbe.State = .unknown
    /// What the last check found, for saying so.
    private(set) var result = FullDiskAccessProbe.Result()
    /// The switch was on for an earlier build, and macOS does not recognise this one as the same app.
    private(set) var belongsToOlderBuild = false
    @ObservationIgnored private let build = BuildIdentity.current()

    /// - Parameter granted: the folder the user picked; the sandbox blocks the check without one.
    func check(granted: String?) {
        let home = SystemInfo.realHomePath
        guard let granted, granted == "/" || home == granted || home.hasPrefix(granted + "/") else {
            result = FullDiskAccessProbe.Result()
            state = .unknown
            return
        }
        result = FullDiskAccessProbe.check(homePath: home, wholeDisk: granted == "/")
        state = result.state
        let remembered = UserDefaults.standard.string(forKey: Self.key)
        if state == .on, let build { UserDefaults.standard.set(build.hash, forKey: Self.key) }
        belongsToOlderBuild = state == .off && build?.isLasting == false && remembered != nil && remembered != build?.hash
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func showAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// macOS applies the switch to newly started apps only.
    func reopen() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    /// For rendering screens offline.
    func loadSample(_ state: FullDiskAccessProbe.State, olderBuild: Bool = false) {
        self.state = state
        result = switch state {
        case .on: .init(opened: 6, refused: 0)
        case .off: .init(opened: 0, refused: 6)
        case .partial: .init(opened: 1, refused: 5)
        case .unknown: .init()
        }
        belongsToOlderBuild = olderBuild
    }
}
