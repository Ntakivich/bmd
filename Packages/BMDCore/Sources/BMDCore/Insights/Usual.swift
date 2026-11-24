import Foundation

extension WatchReport {
    /// Adds to the heaviest apps how this session compares with their usual load: a number
    /// means more next to what is normal for that app on this Mac.
    public mutating func compare(with digests: [WatchDigest], minimumSessions: Int = 3) {
        let others = digests.filter { $0.sessionID != session.id && $0.activeSeconds >= 120 }
        guard others.count >= minimumSessions, session.activeSeconds >= 120 else { return }
        for index in topApps.indices {
            let app = topApps[index]
            let seen = others.compactMap { digest in digest.apps.first { $0.path == app.id }.map { (digest.activeSeconds, $0) } }
            guard seen.count >= minimumSessions else { continue }
            let seconds = seen.reduce(0) { $0 + $1.0 }
            let cpu = seen.reduce(0) { $0 + $1.0 * $1.1.cpu } / seconds
            let memory = seen.reduce(0) { $0 + $1.0 * Double($1.1.memory) } / seconds
            let sessions = "over \(seen.count) other sessions"
            if app.averageCPU >= cpu * 2, app.averageCPU - cpu >= 3 {
                topApps[index].hints.append("Busier than usual: it averages \(Format.percent(cpu)) CPU \(sessions).")
            } else if cpu - app.averageCPU >= 3, cpu >= app.averageCPU * 2 {
                topApps[index].hints.append("Calmer than usual: it averages \(Format.percent(cpu)) CPU \(sessions).")
            }
            if Double(app.averageMemory) >= memory * 1.5, Double(app.averageMemory) - memory >= 300 * 1_048_576 {
                topApps[index].hints.append("More memory than usual: it averages \(Format.bytes(UInt64(memory))) \(sessions).")
            }
        }
    }
}
