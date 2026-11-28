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

    /// The program and its arguments, with `env` (and its options) looked through: `/usr/bin/env python3 -c …`
    /// runs python3.
    private var command: (program: String, arguments: [String])? {
        guard let program else { return nil }
        guard (program as NSString).lastPathComponent == "env" else { return (program, arguments) }
        let rest = arguments.drop { $0.hasPrefix("-") || $0.contains("=") }
        guard let first = rest.first else { return nil }
        return (first, Array(rest.dropFirst()))
    }

    /// `python3.12` is python3: version numbers are not part of the name.
    static func engineName(_ program: String) -> String {
        let name = (program as NSString).lastPathComponent.lowercased()
        return name.replacingOccurrences(of: #"[0-9.]+$"#, with: "", options: .regularExpression)
    }

    /// The program is a shell, an interpreter or a download tool.
    public var usesScriptEngine: Bool {
        guard let command else { return false }
        let name = (command.program as NSString).lastPathComponent.lowercased()
        return Self.scriptEngines.contains(name) || Self.scriptEngines.contains(Self.engineName(command.program))
    }

    /// The script file a script engine is given, when it is one. `~` and `$HOME` are spelled out.
    func scriptFile(homePath: String) -> String? {
        guard usesScriptEngine else { return nil }
        return (command?.arguments ?? arguments).lazy
            .map { $0.replacingOccurrences(of: "$HOME", with: homePath) }
            .map { $0.hasPrefix("~/") ? homePath + $0.dropFirst() : $0 }
            .first { $0.hasPrefix("/") }
    }

    /// The program is a script engine given code inline (`-e`, `-c`) or fed from a download.
    public var runsInlineScript: Bool {
        guard usesScriptEngine else { return false }
        let arguments = command?.arguments ?? arguments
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

    /// Gone means the system says there is no such file. A file bmd may not look at, or one on a
    /// disk that is not connected, is not gone: calling it so would offer a working item as a leftover.
    static func isGone(_ path: String) -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 { return false }
        guard errno == ENOENT else { return false }
        if path.hasPrefix("/Volumes/") {
            let volume = "/Volumes/" + (path.dropFirst(9).split(separator: "/").first.map(String.init) ?? "")
            return lstat(volume, &info) == 0
        }
        return true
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
            exists = !program.hasPrefix("/") || !isGone(program)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return LaunchItem(
            plistPath: path, label: label, program: program, scope: scope,
            runAtLoad: plist["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive, programExists: exists,
            arguments: Array(arguments.dropFirst()), modified: modified)
    }
}
