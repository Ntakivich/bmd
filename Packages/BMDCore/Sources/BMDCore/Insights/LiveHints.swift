import Foundation

/// What is going on right now, in a few plain sentences, from the samples of the last minutes.
/// The live view shows it, and IMPROVE while a session runs: a report every minute is too late
/// for "why is the fan on?".
public struct LiveHint: Sendable, Equatable {
    public enum Tone: Sendable { case calm, note, warning }

    public var tone: Tone
    public var title: String
    public var detail: String

    public init(tone: Tone, title: String, detail: String) {
        self.tone = tone
        self.title = title
        self.detail = detail
    }
}

public struct LiveHints: Sendable {
    public var catalog: WatchCatalog
    /// Who signed a program, for programs that are not explained otherwise.
    public var signing: @Sendable (String) -> SigningStatus = { _ in .unknown }

    public init(catalog: WatchCatalog) {
        self.catalog = catalog
    }

    /// - Parameter samples: oldest first, as the live view keeps them.
    public func hints(_ samples: [ActivityRecorder.Interval]) -> [LiveHint] {
        var result: [LiveHint] = []
        if let busy = busiest(samples) { result.append(busy) }
        if let last = samples.last {
            if last.thermalState >= 2 {
                result.append(LiveHint(tone: .warning, title: "The Mac is hot and slowing itself down",
                                       detail: "Give it air, and quit what keeps it busy if you can."))
            } else if last.thermalState == 1 {
                result.append(LiveHint(tone: .note, title: "The Mac is warm", detail: "Normal under load; it slows down only when it gets hot."))
            }
            if last.memoryPressure >= 4 {
                result.append(LiveHint(tone: .warning, title: "Memory is critically short",
                                       detail: "macOS is swapping to disk and everything slows down. Quit apps you are not using."))
            } else if last.memoryPressure == 2 {
                result.append(LiveHint(tone: .note, title: "Free memory is low",
                                       detail: "macOS is compressing memory to make room, which is normal on a busy Mac. If things feel slow, quit apps you do not need."))
            }
        }
        return result
    }

    /// The program that kept the most of a core busy over the last minute and a half, if that was enough to notice.
    func busiest(_ samples: [ActivityRecorder.Interval]) -> LiveHint? {
        let limits = catalog.thresholds
        var window: [ActivityRecorder.Interval] = []
        var seconds = 0.0
        for sample in samples.reversed() where sample.seconds > 0 {
            guard seconds < limits.busyNowSeconds * 1.5 else { break }
            window.append(sample)
            seconds += sample.seconds
        }
        guard seconds >= limits.busyNowSeconds else { return nil }
        var work: [String: (cpu: Double, front: Double)] = [:]
        for sample in window {
            for busy in sample.busiest {
                var entry = work[busy.key] ?? (0, 0)
                entry.cpu += busy.load * sample.seconds
                if busy.isFront { entry.front += sample.seconds }
                work[busy.key] = entry
            }
        }
        guard let (key, entry) = work.max(by: { $0.value.cpu < $1.value.cpu }) else { return nil }
        let load = entry.cpu / seconds * 100
        guard load >= limits.busyNowPercent else { return nil }

        // How long it has been at it, as far back as the samples go.
        var streak = 0.0
        for sample in samples.reversed() {
            // A sample after sleep starts over: what came before is another stretch.
            guard sample.seconds > 0, let busy = sample.busiest.first(where: { $0.key == key }), busy.load * 100 >= limits.busyNowPercent / 2 else { break }
            streak += sample.seconds
        }
        let name = ProgramNames.display(key)
        let signer = key.hasPrefix("/") ? signing(key) : .unknown
        // Only what really is macOS gets macOS's explanation: anything can borrow a name.
        let isMacOS = signer == .apple && (ProgramNames.isSystemLocation(key) || ProgramNames.isWebKit(key))
        let title = "\(name) keeps \(Format.cores(load)) busy" + (streak >= 90 ? " for \(Format.duration(streak))" : "")

        let detail: String
        if entry.front * 2 >= seconds {
            detail = "It is the app in front, so this is your own use: a game, an export or a build works the Mac this hard. Nothing to do unless you did not expect it."
        } else if isMacOS, let worker = catalog.systemWorker(name) {
            detail = worker.advice
        } else if signer != .adHoc, signer != .unsigned, let helper = catalog.helper(matching: key) {
            detail = helper.what + " " + helper.advice
        } else if signer != .adHoc, signer != .unsigned, let tip = catalog.tip(for: [key]) {
            detail = tip
        } else {
            let who: String = switch signer {
            case .apple: isMacOS ? "It is part of macOS and works for other apps." : "It is a tool from Apple, such as a developer or command-line tool."
            case .appStore: "It is from the App Store."
            case .identifiedDeveloper(let team): "It is signed by an identified developer" + (team.map { " (\($0))" } ?? "") + "."
            case .adHoc, .unsigned: "It is not signed by an identified developer: fine for your own tools, worth a look otherwise."
            // Still being looked up (it takes a moment), or unreadable: say nothing rather than guess.
            case .unknown: ""
            }
            detail = (who.isEmpty ? "" : who + " ") + "It works while something else is in front. In Activity Monitor you can see what it is (double-click it) and quit it if you do not need it now."
        }
        return LiveHint(tone: load >= 150 ? .warning : .note, title: title, detail: detail)
    }
}
