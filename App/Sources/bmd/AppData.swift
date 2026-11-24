import Foundation

/// Where bmd keeps its own files: `Application Support/bmd`, inside its container when sandboxed.
enum AppData {
    /// `BMD_DATA` points tests somewhere else, so they never touch a person's history.
    static let folder: String = {
        if let override = ProcessInfo.processInfo.environment["BMD_DATA"], !override.isEmpty { return override }
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return support.appendingPathComponent("bmd", isDirectory: true).path
    }()

    static func path(_ name: String) -> String { folder + "/" + name }
}
