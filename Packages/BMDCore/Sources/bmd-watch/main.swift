import BMDCore
import Foundation

// Developer harness: runs a WATCH session for a while and prints the report.
// Usage: bmd-watch <seconds> [interval]

let arguments = CommandLine.arguments.dropFirst()
let seconds = arguments.first.flatMap(Double.init) ?? 60
let interval = arguments.dropFirst().first.flatMap(Double.init) ?? 5

let store = try WatchStore(path: ":memory:")
var configuration = WatchSession.Configuration(plannedSeconds: seconds)
configuration.interval = interval
configuration.batteryInterval = interval
let session = WatchSession(store: store, configuration: configuration)
let id = try await session.start()

for await status in await session.statusUpdates() {
    let top = status.interval.topName.map { "\($0) \(Format.percent(status.interval.topLoad * 100))" } ?? "-"
    FileHandle.standardError.write(Data(
        "\r> watch \(Int(status.activeSeconds))s  procs \(status.interval.processCount)  cpu \(Format.percent(status.interval.systemLoad * 100))  top \(top)        ".utf8))
}
await session.stop()
FileHandle.standardError.write(Data("\n".utf8))

guard let data = try store.load(session: id) else { fatalError("session vanished") }
var builder = ReportBuilder(
    catalog: try WatchCatalog.bundled(), homePath: SystemInfo.realHomePath,
    ownExecutablePath: Bundle.main.executablePath)
builder.launchItems = LaunchItems.scan(homePath: SystemInfo.realHomePath)
builder.signing = { LiveSignatureProbe().status(ofExecutableAt: $0) }
builder.fileCreated = SystemInfo.creationDate(of:)
let report = builder.build(data)

print("session \(Format.duration(report.session.activeSeconds)): cpu avg \(Format.percent(report.averageCPU * 100)) peak \(Format.percent(report.peakCPU * 100)), "
    + "memory avg \(Format.percent(report.averageMemory * 100)), net in \(Format.bytes(report.networkIn)) out \(Format.bytes(report.networkOut)), "
    + "battery drop \(report.batteryDrop.map(String.init) ?? "-")")
print("rows: \(data.processMinutes.count) process-minutes, \(data.executables.count) executables (\(report.unmeasuredExecutables) unmeasured), \(builder.launchItems.count) launch items\n")
print("APP".padding(toLength: 28, withPad: " ", startingAt: 0) + "  CPU avg   peak   MEM avg    peak  procs  energy  front  csw/s  signed")
for app in report.apps.prefix(15) {
    let cells = [
        Format.percent(app.averageCPU), Format.percent(app.peakCPU), Format.bytes(app.averageMemory), Format.bytes(app.peakMemory),
        "\(app.processesMax)", Format.percent(app.energyShare * 100), Format.percent(app.frontShare * 100), "\(Int(app.contextSwitchesPerSecond))",
    ].map { $0.padding(toLength: 8, withPad: " ", startingAt: 0) }.joined()
    print(String(app.name.prefix(27)).padding(toLength: 28, withPad: " ", startingAt: 0) + "  " + cells + app.signing.summary.prefix(30))
}
if let own = report.ownUsage {
    print("\nbmd itself: \(Format.percent(own.averageCPU)) CPU, \(Format.bytes(own.averageMemory))")
}
print("\nFINDINGS (\(report.findings.count))")
for finding in report.findings {
    print("[\(finding.severity == .attention ? "ATTENTION" : "INFO")] \(finding.title)\n    \(finding.evidence)\n    -> \(finding.advice)")
}
