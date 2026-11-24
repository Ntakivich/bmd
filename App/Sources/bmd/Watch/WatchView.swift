import BMDCore
import SwiftUI

struct WatchView: View {
    @Bindable var model: WatchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch model.phase {
            case .hub: hub
            case .live: live
            case .report:
                if let report = model.report {
                    ReportView(model: model, report: report)
                } else {
                    hub
                }
            }
        }
        .animation(reduceMotion ? nil : .stepped(), value: model.phase)
    }

    // MARK: - Hub: start or running panel on top, history below

    private var hub: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isRunning { runningPanel } else { startPanel }
            if let message = model.errorMessage {
                Text(message).font(Theme.body(18)).foregroundStyle(Theme.danger)
            }
            HStack {
                Text("HISTORY  \(model.history.count)").font(Theme.display(8)).foregroundStyle(Theme.text)
                Spacer()
                Text("kept for 30 days").font(Theme.body(16)).foregroundStyle(Theme.dim)
            }
            .padding(.top, 8)
            if model.history.isEmpty {
                Text("No sessions yet. Start one above and come back for the report.")
                    .font(Theme.body(20)).foregroundStyle(Theme.dim).padding(.top, 24).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.history) { record in historyRow(record) }
                    }
                    .padding(.trailing, 4)
                }
            }
        }
    }

    private var startPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                SpriteView(sprite: Monster.idleA, pixel: 4, color: Theme.accent)
                VStack(alignment: .leading, spacing: 8) {
                    Text("LEAVE bmd WATCHING").font(Theme.display(16))
                    Text("It notes which apps use the CPU, memory, network and battery while you work, then tells you what deserves a look.")
                        .font(Theme.body(18)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                ForEach(WatchModel.Duration.allCases) { choice in
                    Chip(title: choice.title, isOn: model.duration == choice) { model.duration = choice }
                }
            }
            HStack {
                Button("START WATCH") { model.start() }
                    .buttonStyle(PixelButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button { model.setLaunchAtLogin(!model.launchAtLogin) } label: {
                    HStack(spacing: 8) {
                        PixelCheckbox(isOn: model.launchAtLogin, color: Theme.dim)
                        Text("Open bmd when I log in").font(Theme.body(18)).foregroundStyle(Theme.dim)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(model.launchAtLogin ? "on" : "off")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(padding: 14)
    }

    private var runningPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                SpriteView(sprite: model.menuSprite(.fine), pixel: 4, color: Theme.accent)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Tag(text: "RUNNING", color: Theme.accent)
                        WatchClock(model: model)
                    }
                    Text(model.terminal.last ?? "> starting").font(Theme.body(18)).foregroundStyle(Theme.dim)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                Button("LIVE VIEW") { model.showLive() }
                    .buttonStyle(PixelButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                Button("STOP") { model.stop() }.buttonStyle(PixelButtonStyle())
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(border: Theme.accent, padding: 14)
    }

    private func historyRow(_ record: SessionRecord) -> some View {
        let isNew = record.id == model.unseenSession
        return HStack(spacing: 10) {
            Button { model.open(record) } label: {
                HStack(spacing: 10) {
                    if isNew { Tag(text: "NEW", color: model.hasUnseenAlert ? Theme.attention : Theme.safe) }
                    Text(record.startedAt.stamp).font(Theme.body(20)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(Format.duration(record.activeSeconds).uppercased()).font(Theme.body(20)).foregroundStyle(Theme.accent)
                    Text(">").font(Theme.display(8)).foregroundStyle(Theme.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Session of \(record.startedAt.stamp), \(Format.duration(record.activeSeconds))\(isNew ? ", new" : "")")
            .accessibilityHint("Opens the report")
            Button("X") { model.delete(record) }
                .buttonStyle(.plain).font(Theme.display(8)).foregroundStyle(Theme.dim)
                .padding(4).contentShape(Rectangle())
                .accessibilityLabel("Delete this session")
        }
        .pixelBox(fill: Theme.background, border: isNew ? Theme.accent : Theme.line, padding: 8)
    }

    // MARK: - Live view of the running session

    private var live: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Button("< BACK") { model.showHub() }
                    .buttonStyle(PixelButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                Tag(text: "RUNNING", color: Theme.accent)
                WatchClock(model: model)
                Spacer()
                Button("STOP") { model.stop() }.buttonStyle(PixelButtonStyle(kind: .primary))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LiveNow(model: model)

                    // So far: the same report a finished session gets, rebuilt about once a minute.
                    HStack(spacing: 8) {
                        ForEach(WatchModel.LiveScope.allCases) { scope in
                            Chip(title: scope.title, isOn: model.liveScope == scope) { model.liveScope = scope }
                        }
                        Spacer()
                        Text(updatedText).font(Theme.body(16)).foregroundStyle(Theme.dim)
                    }
                    .padding(.top, 4)
                    Text(model.liveScope == .recent
                         ? "What happened in the last five minutes. Quit or stop something, and within a minute or two it drops out of this view."
                         : "Everything since this session started.")
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    if let report = model.liveReport {
                        ReportBody(model: model, report: report)
                    } else {
                        Text("The first report appears after the first full minute.")
                            .font(Theme.body(20)).foregroundStyle(Theme.dim).padding(.vertical, 24).frame(maxWidth: .infinity)
                    }
                    Text("You can close this window. bmd keeps watching from the menu bar and has the full report ready when it is done.")
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 4)
            }
        }
    }

    private var updatedText: String {
        guard let updated = model.liveUpdatedAt else { return "updates once a minute" }
        let time = updated.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "en_GB")))
        return "updated \(time)  ·  updates once a minute"
    }
}

// The two parts that change with every sample are views of their own, so that a sample
// does not redraw the whole report below them.

private struct WatchClock: View {
    let model: WatchModel

    var body: some View {
        Text(elapsedText).font(Theme.body(24)).foregroundStyle(Theme.accent)
    }

    private var elapsedText: String {
        let seconds = Int(model.status?.activeSeconds ?? 0)
        let clock = String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
        if let planned = model.status?.plannedSeconds { return "\(clock) / \(Format.duration(planned).uppercased())" }
        return clock
    }
}

/// Right now: the latest sample and the ticker.
private struct LiveNow: View {
    let model: WatchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { numbers; TerminalPane(lines: model.terminal, visibleLines: 5) }
    }

    private var numbers: some View {
        HStack(spacing: 12) {
            let interval = model.status?.interval
            stat("CPU NOW", interval.map { Format.percent($0.systemLoad * 100) } ?? "-")
            stat("MEMORY NOW", interval.map { Format.bytes($0.memoryUsed) } ?? "-")
            stat("PROCESSES", interval.map { "\($0.processCount)" } ?? "-")
            stat("BUSIEST NOW", interval?.topName.map { "\($0) \(Format.percent((interval?.topLoad ?? 0) * 100))" } ?? "-")
            stat("bmd ITSELF", interval.map { Format.percent($0.ownLoad * 100) } ?? "-").frame(width: 104)
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.display(8)).foregroundStyle(Theme.dim)
            Text(value).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(padding: 8)
        .accessibilityElement(children: .combine)
    }
}

struct ReportView: View {
    @Bindable var model: WatchModel
    let report: WatchReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("< BACK") { model.showHub() }
                    .buttonStyle(PixelButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text("\(report.session.startedAt.stamp)  ·  \(Format.duration(report.session.activeSeconds).uppercased()) WATCHED")
                    .font(Theme.body(18)).foregroundStyle(Theme.dim)
            }
            ScrollView {
                ReportBody(model: model, report: report).padding(.trailing, 4)
            }
        }
    }
}

/// The content of a report: charts, system notes, what is worth a look, the heaviest apps.
/// Shown for finished sessions and, refreshed periodically, inside the live view.
struct ReportBody: View {
    @Bindable var model: WatchModel
    let report: WatchReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            charts
            ForEach(report.systemNotes) { note in systemNote(note) }

            section("WORTH A LOOK  \(report.findings.count)", "Processes and background items that stood out, most important first.")
            if report.findings.isEmpty {
                Text("Nothing stood out. Everything that ran looked reasonable.")
                    .font(Theme.body(20)).foregroundStyle(Theme.safe)
            }
            ForEach(Array(report.findings.enumerated()), id: \.element.id) { index, finding in
                findingRow(finding, number: index + 1)
            }

            section("TOP \(report.topApps.count) BY ENERGY (EST.)", "What used the most, and whether that is a problem.")
            ForEach(report.topApps) { app in appRow(app) }
            footnotes
        }
    }

    private func section(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.display(8)).foregroundStyle(Theme.text)
            Text(subtitle).font(Theme.body(16)).foregroundStyle(Theme.dim)
        }
        .padding(.top, 10)
    }

    private var charts: some View {
        // Scaled to the busiest minute, but never below 10 MB a minute: otherwise a trickle of
        // background traffic fills the chart and looks like heavy use.
        let networkScale = max(Double(report.series.network.max() ?? 0), 10 * 1_048_576)
        let network = report.series.network.map { Double($0) / networkScale }
        let hasBattery = report.series.battery.contains { $0 != nil }
        let level = report.series.battery.compactMap { $0 }.last.map { "\($0)%" } ?? ""
        let battery: String = switch report.batteryDrop {
        case .some(let drop) where drop > 0: "on battery: \(level), down \(drop)%"
        case .some: "on battery: steady at \(level)"
        case .none: "on power: \(level)"
        }
        return Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                chart("CPU", "avg \(Format.percent(report.averageCPU * 100))  peak \(Format.percent(report.peakCPU * 100))",
                      report.series.cpu, Theme.accent)
                chart("MEMORY", "avg \(Format.percent(report.averageMemory * 100))  peak \(Format.percent(report.peakMemory * 100))",
                      report.series.memory, Theme.safe)
            }
            GridRow {
                chart("NETWORK", "in \(Format.bytes(report.networkIn))  out \(Format.bytes(report.networkOut))", network, Theme.attention)
                if hasBattery {
                    chart("BATTERY", battery,
                          report.series.battery.map { Double($0 ?? 0) / 100 }, Theme.text)
                } else {
                    chart("HEAT", report.series.thermal.contains { $0 >= 2 } ? "got hot at times" : "stayed cool",
                          report.series.thermal.map { Double($0) / 3 }, Theme.danger)
                }
            }
        }
    }

    private func chart(_ title: String, _ detail: String, _ values: [Double], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(Theme.display(8)).foregroundStyle(color)
                Spacer()
                Text(detail).font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            BlockChart(values: values, color: color).frame(height: 62)
        }
        .pixelBox(padding: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(detail)")
    }

    private func systemNote(_ note: WatchFinding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(note.title.uppercased()).font(Theme.display(8))
                .foregroundStyle(note.severity == .attention ? Theme.attention : Theme.dim)
            Text(note.evidence).font(Theme.body(18)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Text("> " + note.advice).font(Theme.body(18)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(fill: Theme.background, padding: 10)
        .accessibilityElement(children: .combine)
    }

    /// One labelled paragraph of a finding: why it was flagged, how to check, what to do.
    private func part(_ label: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(Theme.display(8)).foregroundStyle(color).frame(width: 52, alignment: .leading)
            Text(text).font(Theme.body(18)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func findingRow(_ finding: WatchFinding, number: Int) -> some View {
        let isExpanded = model.expandedFinding == finding.id
        let color = finding.severity == .attention ? Theme.attention : Theme.dim
        return VStack(alignment: .leading, spacing: 10) {
            Button { model.expandedFinding = isExpanded ? nil : finding.id } label: {
                HStack(spacing: 10) {
                    Text(String(format: "%02d", number)).font(Theme.display(8)).foregroundStyle(Theme.dim)
                    Tag(text: finding.severity == .attention ? "LOOK" : "INFO", color: color)
                    Text(finding.title).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(isExpanded ? 3 : 1)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Text(isExpanded ? "-" : "+").font(Theme.display(8)).foregroundStyle(Theme.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(number). \(finding.title)")
            .accessibilityHint("Shows why it was flagged, how to check and what to do")
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    part("WHY", finding.evidence, color)
                    if !finding.check.isEmpty { part("CHECK", finding.check, Theme.accent) }
                    if !finding.advice.isEmpty { part("DO", finding.advice, Theme.safe) }
                    if !finding.stop.isEmpty { part("STOP", finding.stop, Theme.danger) }
                    if !finding.commands.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("DIG DEEPER IN TERMINAL").font(Theme.display(8)).foregroundStyle(Theme.dim)
                            ForEach(finding.commands) { item in
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.purpose).font(Theme.body(16)).foregroundStyle(Theme.dim)
                                        Text("$ " + item.command).font(Theme.body(18)).foregroundStyle(Theme.accent)
                                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                    }
                                    Spacer(minLength: 4)
                                    Button("COPY") { model.copy(item.command) }.buttonStyle(PixelButtonStyle(compact: true))
                                        .accessibilityLabel("Copy command: \(item.purpose)")
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    if let path = finding.path {
                        Button("SHOW IN FINDER") { model.showInFinder(path) }.buttonStyle(PixelButtonStyle(compact: true))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(fill: isExpanded ? Theme.panel : Theme.background, border: isExpanded ? color : Theme.line, padding: 8)
    }

    private func appRow(_ app: AppUsage) -> some View {
        let isExpanded = model.expandedApp == app.id
        let flagged = report.findings.contains { $0.subject == app.id && $0.severity == .attention }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(app.name).font(Theme.body(22)).foregroundStyle(Theme.text).lineLimit(1)
                if flagged { Tag(text: "SEE ABOVE", color: Theme.attention) }
                Spacer(minLength: 8)
                Text("\(Format.percent(app.energyShare * 100)) OF ENERGY").font(Theme.display(8)).foregroundStyle(Theme.accent)
            }
            BlockBar(segments: [(app.energyShare, Theme.accent)], blocks: 40, height: 8)
            Text("CPU \(Format.percent(app.averageCPU)) avg, \(Format.percent(app.peakCPU)) peak   ·   MEMORY \(Format.bytes(app.averageMemory)) avg, \(Format.bytes(app.peakMemory)) peak")
                .font(Theme.body(16)).foregroundStyle(Theme.dim)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(app.hints, id: \.self) { hint in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(">").foregroundStyle(Theme.accent)
                        Text(hint).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.body(18))
                }
            }
            if app.executables.count > 1 {
                Button(isExpanded ? "HIDE PROCESSES" : "SHOW \(app.executables.count) PROCESSES") {
                    model.expandedApp = isExpanded ? nil : app.id
                }
                .buttonStyle(.plain).font(Theme.display(8)).foregroundStyle(Theme.dim)
                if isExpanded {
                    ForEach(app.executables.prefix(8)) { executable in
                        HStack {
                            Text("· " + executable.info.name).lineLimit(1)
                            Spacer()
                            Text("\(Format.duration(executable.cpuSeconds)) CPU   \(Format.bytes(executable.averageMemory))")
                        }
                        .font(Theme.body(16)).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(fill: Theme.background, padding: 10)
        .accessibilityElement(children: .contain)
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let own = report.ownUsage {
                Text("Watching itself cost \(Format.percent(own.averageCPU)) CPU and \(Format.bytes(own.averageMemory)) of memory.")
            }
            Text((SystemInfo.isSandboxed
                  ? "Memory is resident memory: it leaves out what macOS has compressed or swapped, so a large app can read several times lower here than in Activity Monitor. "
                  : "Memory is the same figure Activity Monitor shows. ")
                 + "Energy is bmd's estimate from CPU time and wake-ups. macOS does not let apps read per-app network use, or the CPU and memory of \(report.unmeasuredExecutables) system processes.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.body(16)).foregroundStyle(Theme.dim).padding(.top, 8)
    }
}
