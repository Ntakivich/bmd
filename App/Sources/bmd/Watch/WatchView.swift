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
        hubContent.confirmationDialog(
            "Delete this session?", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
            presenting: model.deleting
        ) { record in
            Button("Delete", role: .destructive) { model.delete(record) }
        } message: { record in
            Text("The report of \(record.startedAt.stamp) goes for good.")
        }
    }

    private var hubContent: some View {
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
                    Text("It notes which apps use the CPU and memory, estimates their energy, follows the Mac's network, battery and heat while you work, then tells you what deserves a look.")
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
                VStack(alignment: .trailing, spacing: 4) {
                    Button { model.setLaunchAtLogin(!model.launchAtLogin) } label: {
                        HStack(spacing: 8) {
                            PixelCheckbox(isOn: model.launchAtLogin, color: Theme.dim)
                            Text("Open bmd when I log in").font(Theme.body(18)).foregroundStyle(Theme.dim)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(model.launchAtLogin ? "on" : model.loginNeedsApproval ? "off in System Settings" : "off")
                    if model.loginNeedsApproval {
                        Button("Switched off in System Settings: turn it on there") { model.openLoginItems() }
                            .buttonStyle(.plain).font(Theme.body(16)).foregroundStyle(Theme.attention)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(padding: 14)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshLoginItem() }
    }

    private var runningPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                RunningMonster(model: model)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Tag(text: "RUNNING", color: Theme.accent)
                        WatchClock(model: model)
                    }
                    RunningLine(model: model)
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
            Button("X") { model.deleting = record }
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
                    NowHintsPanel(model: model)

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
                    // The recent view draws every sample as it comes; a whole session is drawn by the minute.
                    if model.liveScope == .recent { LiveCharts(model: model) }
                    if let report = model.liveReport {
                        ReportBody(model: model, report: report, showsCharts: model.liveScope != .recent)
                    } else {
                        Text("The first report appears after the first full minute.")
                            .font(Theme.body(20)).foregroundStyle(Theme.dim).padding(.vertical, 24).frame(maxWidth: .infinity)
                    }
                    Text("You can close this window. bmd keeps watching from the menu bar and has the full report ready when you stop it or its time is up.")
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 4)
            }
        }
    }

    private var updatedText: String {
        guard let updated = model.liveUpdatedAt else { return "updates once a minute" }
        let time = updated.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "en_GB")))
        return "report updated \(time)  ·  once a minute"
    }
}

// The two parts that change with every sample are views of their own, so that a sample
// does not redraw the whole report below them.

private struct WatchClock: View {
    let model: WatchModel

    var body: some View {
        Text(elapsedText).font(Theme.body(24)).foregroundStyle(Theme.accent)
            .accessibilityLabel("Watching for \(Format.duration(model.status?.activeSeconds ?? 0))"
                + (model.status?.plannedSeconds.map { " of \(Format.duration($0))" } ?? ""))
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
            stat("bmd ITSELF", model.ownLoad.map { Format.percent($0 * 100) } ?? "-").frame(width: 104)
                .help("What bmd used over the last minute, this window included. Scrolling it costs a few percent more while you scroll.")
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

/// The charts of the last five minutes, one column for every sample or two. A view of its own,
/// so that a sample redraws these and not the report below.
private struct LiveCharts: View {
    let model: WatchModel

    var body: some View {
        if !model.recent.isEmpty { ChartGrid(data: data, legend: "In CPU, memory and GPU a row is 10%; the right edge is now. CPU 100% means all \(ChartGrid.cores) cores busy at once.") }
    }

    private var data: ChartGrid.Values {
        let points = model.recent.map(\.interval)
        let seconds = max(points.reduce(0) { $0 + $1.seconds }, 1)
        var data = ChartGrid.Values()
        data.cpu = points.map(\.systemLoad)
        data.averageCPU = points.reduce(0) { $0 + $1.systemLoad * $1.seconds } / seconds
        data.peakCPU = data.cpu.max() ?? 0
        data.memory = points.map { $0.memoryTotal > 0 ? Double($0.memoryUsed) / Double($0.memoryTotal) : 0 }
        data.averageMemory = data.memory.reduce(0, +) / Double(max(points.count, 1))
        data.peakMemory = data.memory.max() ?? 0
        let gpu = points.compactMap(\.gpuLoad)
        if !gpu.isEmpty {
            data.gpu = points.map { $0.gpuLoad ?? 0 }
            data.averageGPU = gpu.reduce(0, +) / Double(gpu.count)
            data.peakGPU = gpu.max()
        }
        data.network = points.map(\.networkRate)
        data.networkText = "\(Format.bytes(UInt64(points.reduce(0) { $0 + $1.networkRate * $1.seconds }))) in all"
        data.battery = points.map(\.batteryLevel)
        data.batteryText = points.last?.batteryLevel.map { "\($0)%" } ?? ""
        data.thermal = points.map(\.thermalState)
        return data
    }
}

/// The small charts of a report or of the live view.
struct ChartGrid: View {
    struct Values {
        /// Shares of the whole Mac, 0...1.
        var cpu: [Double] = [], cpuPeak: [Double] = [], memory: [Double] = [], memoryPeak: [Double] = []
        /// Empty on a Mac that does not say.
        var gpu: [Double] = [], gpuPeak: [Double] = []
        var averageCPU = 0.0, peakCPU = 0.0, averageMemory = 0.0, peakMemory = 0.0
        var averageGPU: Double?
        var peakGPU: Double?
        /// Bytes a second.
        var network: [Double] = []
        var networkText = ""
        var battery: [Int?] = []
        var batteryText = ""
        var thermal: [Int] = []

        init() {}

        init(_ report: WatchReport) {
            let series = report.series
            (cpu, cpuPeak, memory, memoryPeak) = (series.cpu, series.cpuPeak, series.memory, series.memoryPeak)
            (averageCPU, peakCPU, averageMemory, peakMemory) = (report.averageCPU, report.peakCPU, report.averageMemory, report.peakMemory)
            if report.averageGPU != nil {
                gpu = series.gpu.map { $0 ?? 0 }
                gpuPeak = series.gpuPeak.map { $0 ?? 0 }
                (averageGPU, peakGPU) = (report.averageGPU, report.peakGPU)
            }
            network = series.network.map { Double($0) / 60 }
            networkText = "in \(Format.bytes(report.networkIn))  out \(Format.bytes(report.networkOut))"
            battery = series.battery
            let level = series.battery.compactMap { $0 }.last.map { "\($0)%" } ?? ""
            batteryText = switch report.batteryDrop {
            case .some(let drop) where drop > 0: "on battery: \(level), down \(drop)%"
            case .some: "on battery: steady at \(level)"
            case .none: "on power: \(level)"
            }
            thermal = series.thermal
        }
    }

    static let cores = ProcessInfo.processInfo.processorCount
    let data: Values
    let legend: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    chart("CPU", levels(data.averageCPU, data.peakCPU), data.cpu, data.cpuPeak, Theme.accent)
                    chart("MEMORY", levels(data.averageMemory, data.peakMemory), data.memory, data.memoryPeak, Theme.safe)
                }
                GridRow {
                    if let average = data.averageGPU, let peak = data.peakGPU {
                        chart("GPU", levels(average, peak), data.gpu, data.gpuPeak, Theme.danger)
                        network()
                    } else {
                        network(isWide: true).gridCellColumns(2)
                    }
                }
                if hasBattery {
                    GridRow {
                        chart("BATTERY", data.batteryText, data.battery.map { Double($0 ?? 0) / 100 }, [], Theme.text, isLow: true, isWide: true)
                            .gridCellColumns(2)
                    }
                }
            }
            // Heat is nominal nearly all the time on Apple silicon, so it gets a line only when it rose.
            if let heat {
                Text(heat).font(Theme.body(16)).foregroundStyle(Theme.attention).fixedSize(horizontal: false, vertical: true)
            }
            Text(legend).font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasBattery: Bool { data.battery.contains { $0 != nil } }

    private func levels(_ average: Double, _ peak: Double) -> String {
        "avg \(Format.percent(average * 100))  peak \(Format.percent(peak * 100))"
    }

    /// Scaled to the busiest moment, which is named, but never below 1 MB a second: otherwise a
    /// trickle of background traffic fills the chart and looks like heavy use.
    private func network(isWide: Bool = false) -> some View {
        let peak = data.network.max() ?? 0
        let scale = max(peak, 1_048_576)
        return chart("NETWORK", "\(data.networkText)  peak \(Format.bytes(UInt64(peak)))/s", data.network.map { $0 / scale }, [], Theme.attention, isWide: isWide)
    }

    /// Each entry of `thermal` is one point of the chart: a minute in a report, a sample in the live view.
    private var heat: String? {
        let hot = data.thermal.filter { $0 >= 2 }.count, warm = data.thermal.filter { $0 == 1 }.count
        guard hot + warm > 0 else { return nil }
        let share = Format.percent(Double(hot + warm) / Double(data.thermal.count) * 100)
        return hot > 0 ? "HEAT: the Mac got hot and slowed itself down (warm or hot \(share) of the time)."
                       : "HEAT: warm \(share) of the time, never hot enough to slow down."
    }

    /// - Parameters:
    ///   - isLow: half as high, for what changes slowly.
    ///   - isWide: across both columns, so twice the blocks.
    private func chart(
        _ title: String, _ detail: String, _ values: [Double], _ peaks: [Double], _ color: Color, isLow: Bool = false, isWide: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(Theme.display(8)).foregroundStyle(color)
                Spacer()
                Text(detail).font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail)
            }
            BlockChart(values: values, peaks: peaks, color: color, rows: isLow ? 5 : 10, columns: isWide ? 83 : 40).frame(height: isLow ? 35 : 72)
        }
        .pixelBox(padding: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(detail)")
    }
}

/// The parts of the running panel that change with every sample or every second, as views of
/// their own so that they do not redraw the history below.
private struct RunningMonster: View {
    let model: WatchModel
    var body: some View { SpriteView(sprite: model.menuSprite(.fine), pixel: 4, color: Theme.accent) }
}

private struct RunningLine: View {
    let model: WatchModel

    var body: some View {
        let hint = model.hints.first
        Text(hint?.title ?? model.terminal.last ?? "> starting").font(Theme.body(18))
            .foregroundStyle(hint.map { $0.tone == .warning ? Theme.attention : Theme.text } ?? Theme.dim)
            .lineLimit(1).truncationMode(.tail)
    }
}

private struct NowHintsPanel: View {
    let model: WatchModel
    var body: some View { NowHints(hints: model.hints, isWarmingUp: model.recent.count < 12) }
}

/// What is going on right now, in words, under the numbers.
struct NowHints: View {
    let hints: [LiveHint]
    /// Under a minute of samples: too early to say that nothing is busy.
    var isWarmingUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("RIGHT NOW").font(Theme.display(8)).foregroundStyle(Theme.dim)
            if hints.isEmpty {
                Text(isWarmingUp ? "Looking: after a minute bmd says what keeps the Mac busy." : "Nothing is working the Mac hard right now.")
                    .font(Theme.body(18)).foregroundStyle(isWarmingUp ? Theme.dim : Theme.safe)
            }
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                VStack(alignment: .leading, spacing: 2) {
                    Text(hint.title).font(Theme.body(20)).foregroundStyle(hint.tone == .warning ? Theme.attention : Theme.text)
                    Text(hint.detail).font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(border: hints.contains { $0.tone == .warning } ? Theme.attention : Theme.line, padding: 10)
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
    var showsCharts = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsCharts {
                ChartGrid(data: .init(report), legend: "In CPU, memory and GPU a row is 10%. Bright is each column's average, dim its highest moment. "
                    + "CPU 100% means all \(ChartGrid.cores) cores busy at once.")
            }
            ForEach(report.systemNotes) { note in systemNote(note) }

            section("WORTH A LOOK  \(report.findings.count)", "Processes and background items that stood out, most important first.")
            if report.findings.isEmpty {
                Text("Nothing stood out. Everything that ran looked reasonable.")
                    .font(Theme.body(20)).foregroundStyle(Theme.safe)
            }
            ForEach(Array(report.findings.enumerated()), id: \.element.id) { index, finding in
                findingRow(finding, number: index + 1)
            }
            Text(coverageText).font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)

            energy
            footnotes
        }
    }

    /// An empty list means something only next to what was looked at.
    private var coverageText: String {
        let seen = report.coverage
        var parts: [String] = []
        if seen.apple > 0 { parts.append("\(seen.apple) from Apple") }
        if seen.appStore > 0 { parts.append("\(seen.appStore) from the App Store") }
        if seen.developers > 0 { parts.append("\(seen.developers) from identified developers") }
        if seen.unidentified > 0 { parts.append("\(seen.unidentified) without a known developer") }
        if seen.unread > 0 { parts.append("\(seen.unread) with a signature bmd could not read") }
        guard seen.programs > 0 else { return "No program could be looked at in this stretch of time." }
        return "Checked \(seen.programs) program\(seen.programs == 1 ? "" : "s") that ran (\(parts.joined(separator: ", "))) and "
            + "\(seen.launchItems) background item\(seen.launchItems == 1 ? "" : "s"): who signed them, where they live, what they are called, how they start."
    }

    /// Using energy is no fault: only apps that deserve a look are shown, the others on request.
    @ViewBuilder private var energy: some View {
        let flagged = report.flaggedApps, others = report.unremarkableApps
        section("ENERGY (EST.)", flagged.isEmpty
                ? "Nothing here needs a look." : "These stood out; WORTH A LOOK above says why and what to do.")
        ForEach(flagged) { app in appRow(app, isOpen: true, flagged: true) }
        if !others.isEmpty {
            Button { model.showsAllApps.toggle() } label: {
                HStack(spacing: 10) {
                    Text(flagged.isEmpty ? "TOP \(others.count)" : "\(others.count) MORE").font(Theme.display(8)).foregroundStyle(Theme.text)
                    Text(others.prefix(3).map { "\($0.name) \(Format.percent($0.energyShare * 100))" }.joined(separator: ", "))
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(model.showsAllApps ? "-" : "+").font(Theme.display(8)).foregroundStyle(Theme.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pixelBox(fill: Theme.background, padding: 8)
            .accessibilityLabel("What used the most energy, \(others.count) apps")
            .accessibilityHint(model.showsAllApps ? "Hides them" : "Shows them")
            if model.showsAllApps {
                ForEach(others) { app in appRow(app, isOpen: model.expandedApp == app.id, flagged: false) }
            }
        }
    }

    private func section(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.display(8)).foregroundStyle(Theme.text)
            Text(subtitle).font(Theme.body(16)).foregroundStyle(Theme.dim)
        }
        .padding(.top, 10)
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
                    Text(finding.title).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(isExpanded ? nil : 1)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Text(isExpanded ? "-" : "+").font(Theme.display(8)).foregroundStyle(Theme.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(number). \(finding.title)")
            .accessibilityValue(isExpanded ? "expanded" : "collapsed")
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

    /// Percent of one core, as Activity Monitor counts, and what that is of the whole Mac.
    private func cpuText(_ app: AppUsage) -> String {
        "CPU \(Format.percent(app.averageCPU)) of a core (\(Format.percent(app.averageCPU / Double(ChartGrid.cores))) of this Mac), up to \(Format.percent(app.peakCPU))"
    }

    /// A flagged app is open for good; the others open one at a time.
    private func appRow(_ app: AppUsage, isOpen: Bool, flagged: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.expandedApp = isOpen ? nil : app.id } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(app.name).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(1).help(app.name)
                        if flagged { Tag(text: "SEE ABOVE", color: Theme.attention) }
                        Spacer(minLength: 8)
                        Text("\(Format.percent(app.energyShare * 100)) OF ENERGY").font(Theme.display(8)).foregroundStyle(Theme.accent)
                        if !flagged { Text(isOpen ? "-" : "+").font(Theme.display(8)).foregroundStyle(Theme.dim) }
                    }
                    BlockBar(segments: [(app.energyShare, Theme.accent)], blocks: 40, height: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // A flagged app stays open: there is nothing to press.
            .disabled(flagged)
            .accessibilityLabel("\(app.name), \(Format.percent(app.energyShare * 100)) of energy")
            .accessibilityValue(flagged ? "" : isOpen ? "expanded" : "collapsed")
            .accessibilityHint(flagged ? "" : isOpen ? "Hides details" : "Shows details")
            if isOpen {
                Text("\(cpuText(app))   ·   MEMORY \(Format.bytes(app.averageMemory)), up to \(Format.bytes(app.peakMemory))")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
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
                    Text("\(app.executables.count) PROGRAMS").font(Theme.display(8)).foregroundStyle(Theme.dim)
                    ForEach(app.executables.prefix(5)) { executable in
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
                 + "Energy is bmd's estimate from CPU time and wake-ups. macOS does not let apps read per-app network use, or the CPU and memory of system processes"
                 + (report.unmeasuredExecutables > 0 ? " (\(report.unmeasuredExecutables) this time)." : "."))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.body(16)).foregroundStyle(Theme.dim).padding(.top, 8)
    }
}
