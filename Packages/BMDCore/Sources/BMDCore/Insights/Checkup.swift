import Foundation

/// A setting worth checking, with where the advice comes from.
public struct CheckupEntry: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        public var title: String
        public var url: String
    }

    public var id: String
    public var title: String
    public var why: String
    public var steps: [String]
    /// Key into the catalog's System Settings links.
    public var settings: String
    public var source: Source
    /// Only on Macs with a battery.
    public var laptop: Bool?
    /// Reads the setting when macOS lets apps; without one (or when it cannot be read) the user ticks it off.
    public var probe: String?
}

public struct CheckItem: Sendable, Identifiable, Equatable {
    public enum Status: Sendable, Equatable {
        /// Read from the system and fine.
        case good(String)
        /// Read from the system and worth changing.
        case fix(String)
        /// Cannot be read; the user has not looked yet (or not for a long time).
        case open
        /// The user ticked it off.
        case done(Date)
    }

    public var id: String { entry.id }
    public var entry: CheckupEntry
    public var status: Status
    public var isSettled: Bool {
        switch status {
        case .good, .done: true
        case .fix, .open: false
        }
    }
}

/// Settings read from world-readable preference files. Values are nil when not readable.
public struct SettingsProbe: Sendable, Equatable {
    public var automaticSecurityUpdates: Bool?
    public var automaticDownload: Bool?
    /// Updates waiting that are not a new major version of macOS.
    public var pendingUpdates: [String]?
    public var automaticLogin: Bool?
    public var batteryDisplaySleepMinutes: Int?
    public var wakeForNetworkOnBattery: Bool?

    public init() {}

    public static func live(preferences folder: String = "/Library/Preferences") -> SettingsProbe {
        func plist(_ name: String) -> [String: Any]? {
            guard let data = FileManager.default.contents(atPath: folder + "/" + name) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }
        var probe = SettingsProbe()
        if let updates = plist("com.apple.SoftwareUpdate.plist") {
            // A missing key means the default, which differs between versions: then say nothing.
            let security = ["ConfigDataInstall", "CriticalUpdateInstall"].compactMap { updates[$0] as? Bool }
            if !security.isEmpty { probe.automaticSecurityUpdates = security.allSatisfy { $0 } }
            probe.automaticDownload = updates["AutomaticDownload"] as? Bool
            if let waiting = updates["RecommendedUpdates"] as? [[String: Any]] {
                probe.pendingUpdates = waiting
                    .filter { ($0["Identifier"] as? String)?.hasSuffix("_major") != true }
                    .compactMap { $0["Display Name"] as? String }
            }
        }
        if let login = plist("com.apple.loginwindow.plist") {
            probe.automaticLogin = (login["autoLoginUser"] as? String)?.isEmpty == false
        }
        if let power = plist("com.apple.PowerManagement.plist"), let battery = power["Battery Power"] as? [String: Any] {
            probe.batteryDisplaySleepMinutes = battery["Display Sleep Timer"] as? Int
            probe.wakeForNetworkOnBattery = (battery["Wake On LAN"] as? Int).map { $0 != 0 }
        }
        return probe
    }

    /// nil when the setting could not be read.
    func status(_ name: String, snapshot: SystemSnapshot) -> CheckItem.Status? {
        switch name {
        case "securityUpdates":
            return automaticSecurityUpdates.map { $0 ? .good("On") : .fix("Off") }
        case "pendingUpdates":
            return pendingUpdates.map { $0.isEmpty ? .good("Nothing waiting") : .fix("Waiting: " + HealthEngine.list($0)) }
        case "automaticLogin":
            return automaticLogin.map { $0 ? .fix("Automatic login is on") : .good("Login required") }
        case "displaySleep":
            return batteryDisplaySleepMinutes.map { $0 == 0 || $0 > 10 ? .fix($0 == 0 ? "Never" : "After \($0) minutes") : .good("After \($0) minutes") }
        case "wakeForNetwork":
            return wakeForNetworkOnBattery.map { $0 ? .fix("Wakes on battery too") : .good("Not on battery") }
        case "uptime":
            let days = Int(snapshot.uptime / 86_400)
            return days >= 14 ? .fix("\(days) days ago") : .good(days == 0 ? "Today" : "\(days) day\(days == 1 ? "" : "s") ago")
        default:
            return nil
        }
    }
}

public enum Checkup {
    /// A ticked-off setting is worth another look after this long.
    public static let repeatDays = 90.0
    static let probes: Set<String> = ["securityUpdates", "pendingUpdates", "automaticLogin", "displaySleep", "wakeForNetwork", "uptime"]

    /// Open points first, in catalog order.
    public static func evaluate(
        _ entries: [CheckupEntry], probe: SettingsProbe, snapshot: SystemSnapshot, done: [String: Date], now: Date = Date()
    ) -> [CheckItem] {
        let items = entries.compactMap { entry -> CheckItem? in
            if entry.laptop == true, !snapshot.hasBattery { return nil }
            if let name = entry.probe, let status = probe.status(name, snapshot: snapshot) { return CheckItem(entry: entry, status: status) }
            if let date = done[entry.id], now.timeIntervalSince(date) < repeatDays * 86_400 { return CheckItem(entry: entry, status: .done(date)) }
            return CheckItem(entry: entry, status: .open)
        }
        func rank(_ item: CheckItem) -> Int {
            switch item.status {
            case .fix: 0
            case .open: 1
            case .done: 2
            case .good: 3
            }
        }
        return items.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// Apps that carry their own login items, agents or daemons inside their bundle (registered
/// with macOS by the app; System Settings lists them under Login Items & Extensions).
public enum BackgroundApps {
    public static func scan(homePath: String) -> [String] {
        let manager = FileManager.default
        var names: [String] = []
        for folder in ["/Applications", homePath + "/Applications"] {
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                let library = folder + "/" + name + "/Contents/Library/"
                let carries = ["LoginItems", "LaunchAgents", "LaunchDaemons"].contains { kind in
                    ((try? manager.contentsOfDirectory(atPath: library + kind)) ?? []).contains { !$0.hasPrefix(".") }
                }
                if carries { names.append((name as NSString).deletingPathExtension) }
            }
        }
        return names.sorted()
    }
}
