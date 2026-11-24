import Foundation

/// A launch agent or daemon: something configured to start automatically.
public struct LaunchItem: Sendable, Equatable {
    public enum Scope: String, Sendable {
        case userAgent = "Starts at your login"
        case globalAgent = "Starts at any user's login"
        case globalDaemon = "Starts with the system"
    }

    public var plistPath: String
    public var label: String
    /// The program it launches, when the plist names one.
    public var program: String?
    public var scope: Scope
    public var runAtLoad: Bool
    public var keepAlive: Bool
    public var programExists: Bool
    /// Everything after the program in `ProgramArguments`.
    public var arguments: [String] = []
    /// When the plist file was last changed: roughly when the item was added.
    public var modified: Date?

    /// Shells, script interpreters and download tools: launch items that run these carry
    /// their real program as text, which is how most Mac malware persists.
    public static let scriptEngines: Set<String> = [
        "osascript", "sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh", "python", "python3", "perl", "ruby", "php", "node",
        "curl", "wget", "nc", "ncat", "base64", "openssl",
    ]

    /// The program is a script engine given code inline (`-e`, `-c`) or fed from a download.
    public var runsInlineScript: Bool {
        guard let program else { return false }
        let name = (program as NSString).lastPathComponent.lowercased()
        guard Self.scriptEngines.contains(name) else { return false }
        return arguments.contains { ["-e", "-c", "-ce", "-lc"].contains($0) } || arguments.contains { $0.contains("curl ") || $0.contains("base64") }
    }
}

public enum LaunchItems {
    /// Reads the launch agent and daemon folders. Unreadable folders and malformed files are skipped.
    public static func scan(homePath: String) -> [LaunchItem] {
        let folders: [(String, LaunchItem.Scope)] = [
            (homePath + "/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .globalDaemon),
        ]
        var items: [LaunchItem] = []
        for (folder, scope) in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".plist") {
                if let item = parse(plistAt: folder + "/" + name, scope: scope) { items.append(item) }
            }
        }
        return items.sorted { $0.plistPath < $1.plistPath }
    }

    static func parse(plistAt path: String, scope: LaunchItem.Scope) -> LaunchItem? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        let label = plist["Label"] as? String ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let arguments = plist["ProgramArguments"] as? [String] ?? []
        var program = plist["Program"] as? String ?? arguments.first
        // `open /Applications/Some.app --args …` starts an app; that app is what must exist.
        if program == "open" || program == "/usr/bin/open",
           let target = arguments.dropFirst().prefix(while: { $0 != "--args" }).first(where: { $0.hasPrefix("/") }) {
            program = target
        }
        let keepAlive: Bool
        if let flag = plist["KeepAlive"] as? Bool { keepAlive = flag } else { keepAlive = plist["KeepAlive"] is [String: Any] }

        var exists = true
        if let program {
            // A bare command name is resolved by launchd through PATH; only absolute paths can be checked.
            exists = !program.hasPrefix("/") || FileManager.default.fileExists(atPath: program)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return LaunchItem(
            plistPath: path, label: label, program: program, scope: scope,
            runAtLoad: plist["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive, programExists: exists,
            arguments: Array(arguments.dropFirst()), modified: modified)
    }
}
