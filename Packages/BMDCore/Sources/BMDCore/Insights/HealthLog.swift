import Foundation

public enum HealthMood: String, Codable, Sendable, CaseIterable {
    case unknown, great, fine, tired, sick

    public init(hp: Int?) {
        guard let hp else { self = .unknown; return }
        self = hp >= 80 ? .great : hp >= 60 ? .fine : hp >= 40 ? .tired : .sick
    }
}

/// The monster's lines: one for its mood, one asking for the most useful thing to do.
public struct MonsterVoice: Codable, Sendable {
    /// By mood.
    public var moods: [String: [String]]
    /// By advice id.
    public var asks: [String: String]
    public var improved: String
    public var worse: String
    /// When something suspicious was seen earlier and has not come back.
    public var watchful: String

    /// Changes from day to day but not from minute to minute.
    public func line(mood: HealthMood, day: Date = Date()) -> String {
        let lines = moods[mood.rawValue] ?? []
        guard !lines.isEmpty else { return "" }
        return lines[abs(Int(day.timeIntervalSince1970 / 86_400)) % lines.count]
    }

    public func ask(for advice: [Advice]) -> String? { advice.lazy.compactMap { asks[$0.id] }.first }
}

/// One verdict, remembered so the next one can say what changed.
public struct HealthEntry: Codable, Sendable, Equatable {
    public var date: Date
    public var hp: Int?
    /// Advice titles by id.
    public var advice: [String: String]

    public init(date: Date, hp: Int?, advice: [String: String]) {
        self.date = date
        self.hp = hp
        self.advice = advice
    }
}

/// What changed since an earlier verdict.
public struct HealthChanges: Sendable, Equatable {
    public var since: Date?
    public var hpDelta: Int?
    /// Advice ids that were not there before.
    public var new: Set<String> = []
    /// Titles of advice that no longer applies.
    public var solved: [String] = []

    public init() {}
}

public struct HealthLog: Sendable {
    public let path: String
    public var limit = 120

    public init(path: String) {
        self.path = path
    }

    /// Newest first.
    public func load() -> [HealthEntry] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return ((try? decoder.decode([HealthEntry].self, from: data)) ?? []).sorted { $0.date > $1.date }
    }

    /// Compares a verdict with the last one from before today (the same day's are one picture),
    /// then records it. Several verdicts within an hour replace each other.
    @discardableResult
    public func record(_ report: HealthReport, now: Date = Date()) -> HealthChanges {
        var entries = load()
        let changes = Self.changes(from: entries, to: report, now: now)
        let entry = HealthEntry(date: now, hp: report.hp, advice: Dictionary(report.advice.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }))
        if let last = entries.first, now.timeIntervalSince(last.date) < 3600 { entries.removeFirst() }
        entries.insert(entry, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(Array(entries.prefix(limit))) {
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return changes
    }

    /// Requests for data are not problems, and not having them is not a success.
    private static func isProblem(_ id: String) -> Bool { !id.hasPrefix("scan.") && !id.hasPrefix("watch.") }

    static func changes(from entries: [HealthEntry], to report: HealthReport, now: Date, calendar: Calendar = .current) -> HealthChanges {
        var changes = HealthChanges()
        // The newest verdict of an earlier day; on the first day, the first one ever.
        let today = calendar.startOfDay(for: now)
        guard let base = entries.first(where: { $0.date < today }) ?? entries.last else { return changes }
        let current = Set(report.advice.map(\.id))
        changes.since = base.date
        if let hp = report.hp, let before = base.hp { changes.hpDelta = hp - before }
        changes.new = Set(current.filter { base.advice[$0] == nil && isProblem($0) })
        // Solved: there in any verdict of the last week, not any more, and not just out of sight.
        let waiting = Set(report.earlier.map(\.adviceID))
        let week = entries.filter { now.timeIntervalSince($0.date) < 7 * 86_400 }
        var solved: [String: String] = [:]
        for entry in week.reversed() { for (id, title) in entry.advice where isProblem(id) && !current.contains(id) && !waiting.contains(id) { solved[id] = title } }
        changes.solved = solved.sorted { $0.key < $1.key }.map(\.value)
        return changes
    }
}
