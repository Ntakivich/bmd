import BMDCore
import SwiftUI

struct ImproveView: View {
    @Bindable var model: ImproveModel
    let perform: (AdviceAction) -> Void
    let refresh: () -> Void
    /// Read by a small view of its own, so that a sample redraws the banner and not the page.
    var watch: WatchModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let report = model.report {
                freshness(report.data)
                if let watch { NowBanner(watch: watch, perform: perform) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        areas(report)
                        if let hard = report.hardest { hardest(hard) }
                        tabs.padding(.vertical, 4)
                        switch model.tab {
                        case .todo: todo
                        case .checkup: checkup
                        case .earlier: earlier
                        }
                    }
                    .padding(.trailing, 4)
                }
            } else if model.isRefreshing {
                Text("> reading this Mac, your scans and WATCH sessions...")
                    .font(Theme.body(20)).foregroundStyle(Theme.dim)
                Spacer()
            } else {
                Spacer()
            }
            if let message = model.errorMessage {
                Text(message).font(Theme.body(18)).foregroundStyle(Theme.danger)
            }
        }
    }

    // MARK: - Verdict

    private var header: some View {
        let hp = model.hp
        let color = hp == nil ? Theme.dim : model.mood.color
        return HStack(alignment: .top, spacing: 16) {
            AnimatedMonster(mood: model.mood, pixel: 5, color: hp == nil ? Theme.dim : nil)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(hp.map { "HP \($0)" } ?? "HP ??").font(Theme.display(24)).foregroundStyle(color)
                    Text("/ 100").font(Theme.display(8)).foregroundStyle(Theme.dim)
                    if let delta = model.changes.hpDelta, delta != 0, let since = model.changes.since {
                        Text("\(delta > 0 ? "+" : "")\(delta) since \(since.dayText)")
                            .font(Theme.body(18)).foregroundStyle(delta > 0 ? Theme.safe : Theme.danger)
                    }
                    Spacer(minLength: 4)
                    Button(model.isRefreshing ? "..." : "REFRESH", action: refresh)
                        .buttonStyle(PixelButtonStyle(compact: true))
                        .disabled(model.isRefreshing)
                }
                BlockBar(segments: [(Double(hp ?? 0) / 100, color)], blocks: 25)
                speech(color)
                if let report = model.report {
                    Text("\(model.mood.title)  ·  CONFIDENCE \(report.confidence.rawValue)\(updatedText)")
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
                        .help(report.basis)
                }
            }
        }
        .pixelBox()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(hp.map { "Health \($0) of 100, \(model.mood.title.lowercased())" } ?? "Health not known yet")
    }

    private var updatedText: String {
        guard let updated = model.updatedAt else { return "" }
        return "  ·  updated \(updated.clockText)" + (model.refreshNote.map { ": \($0)" } ?? "")
    }

    private func speech(_ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.speech.enumerated()), id: \.offset) { index, line in
                Text(line).font(Theme.body(18)).foregroundStyle(index == 0 ? Theme.text : Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(Rectangle().strokeBorder(color.opacity(0.6), lineWidth: Theme.unit))
        .overlay(alignment: .topLeading) {
            // The bubble's tail, pointing at the monster.
            Rectangle().fill(color.opacity(0.6)).frame(width: 8, height: Theme.unit * 2).offset(x: -8, y: 12)
        }
    }

    /// How old the evidence is, with the buttons to renew it. Stale parts stand out.
    private func freshness(_ data: HealthReport.DataStatus) -> some View {
        HStack(spacing: 8) {
            freshnessBox(
                title: "SCAN", text: data.lastScan.map { $0.agoText + (data.scanWasQuiet ? ", quiet" : "") } ?? "never", stale: data.scanIsStale,
                actions: [.scanDisk], labels: ["SCAN"])
            freshnessBox(
                title: "WATCH", text: Self.watchText(data),
                stale: data.watchIsStale, actions: data.watchIsRunning ? [.showLive] : [.watch(minutes: 10), .watch(minutes: 60)],
                labels: data.watchIsRunning ? ["LIVE VIEW"] : ["10 MIN", "1 HOUR"])
        }
    }

    private static func watchText(_ data: HealthReport.DataStatus) -> String {
        guard let last = data.lastWatch else { return "never" }
        let length = Format.duration(Double(data.lastWatchMinutes) * 60)
        return data.watchIsRunning ? "running, \(length) so far" : "\(last.agoText), \(length) long"
    }

    private func freshnessBox(title: String, text: String, stale: Bool, actions: [AdviceAction], labels: [String]) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.display(8)).foregroundStyle(stale ? Theme.attention : Theme.dim)
                Text(text).font(Theme.body(16)).foregroundStyle(stale ? Theme.attention : Theme.text).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 2)
            ForEach(Array(zip(actions, labels)), id: \.1) { action, label in
                Button(label) { perform(action) }
                    .buttonStyle(PixelButtonStyle(kind: stale && label == labels.last ? .primary : .secondary, compact: true))
                    .accessibilityLabel(action == .showLive ? "Live view" : action.label)
            }
        }
        .frame(maxWidth: title == "SCAN" ? 230 : .infinity)
        .pixelBox(fill: Theme.background, border: stale ? Theme.attention : Theme.line, padding: 6)
    }

    private func areas(_ report: HealthReport) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(report.areas) { area in
                HStack(spacing: 10) {
                    Text(area.kind.title).font(Theme.display(8)).foregroundStyle(Theme.dim)
                        .frame(width: 170, alignment: .leading)
                    BlockBar(segments: [(Double(area.score ?? 0) / 100, Self.scoreColor(area.score))], blocks: 10, height: 10)
                        .frame(width: 110)
                    Text(area.score.map(String.init) ?? "--").font(Theme.body(20))
                        .foregroundStyle(area.score == nil ? Theme.dim : Self.scoreColor(area.score))
                        .frame(width: 34, alignment: .trailing)
                    Text(area.note).font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
    }

    /// The most demanding session lately: the load was seen, and this is how the Mac took it.
    private func hardest(_ hard: HardSession) -> some View {
        let color = switch hard.outcome {
        case .coped, .warm: Theme.safe
        case .shortOfMemory: Theme.attention
        case .hot: Theme.danger
        }
        return VStack(alignment: .leading, spacing: 6) {
            Button { model.showsHardest.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("HARDEST LATELY").font(Theme.display(8)).foregroundStyle(Theme.dim)
                    Text(hard.verdict).font(Theme.body(16)).foregroundStyle(color)
                        .lineLimit(model.showsHardest ? nil : 1).fixedSize(horizontal: false, vertical: model.showsHardest)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(model.showsHardest ? "-" : "+").font(Theme.display(8)).foregroundStyle(Theme.dim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hardest session lately: \(hard.verdict)")
            .accessibilityHint(model.showsHardest ? "Hides details" : "Shows details")
            if model.showsHardest {
                Text("\(hard.date.stamp), \(Format.duration(hard.activeSeconds)). \(hard.load) Using a Mac hard is no fault, so this does not change the score.")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Button("OPEN REPORT") { perform(.openWatchSession(hard.sessionID)) }.buttonStyle(PixelButtonStyle(compact: true))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(fill: Theme.background, padding: 8)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Lists

    private var tabs: some View {
        HStack(spacing: 8) {
            Chip(title: "TO DO \(model.visibleAdvice.count)", isOn: model.tab == .todo, color: topColor) { model.tab = .todo }
            Chip(title: "CHECKUP \(model.openChecks)", isOn: model.tab == .checkup, color: Theme.accent) { model.tab = .checkup }
            let past = model.earlier.count + model.changes.solved.count
            if past > 0 {
                Chip(title: "EARLIER \(past)", isOn: model.tab == .earlier, color: Theme.safe) { model.tab = .earlier }
            }
            Spacer()
            if model.tab == .todo, model.hiddenCount > 0 {
                Button("SHOW \(model.hiddenCount) HIDDEN") { model.showHidden() }.buttonStyle(PixelButtonStyle(compact: true))
            }
        }
        .padding(.top, 2)
    }

    private var topColor: Color { model.visibleAdvice.first.map { Self.color($0.impact) } ?? Theme.safe }

    @ViewBuilder private var todo: some View {
        ForEach(model.visibleAdvice) { advice in card(advice) }
        if model.visibleAdvice.isEmpty {
            Text(model.hiddenCount > 0 ? "Nothing else to do: the other tips are hidden for now."
                 : model.hp == nil ? "Nothing to do yet. Scan and watch first, then bmd can tell."
                 : "Nothing to do. Your Mac is in good shape; scan and watch again now and then.")
                .font(Theme.body(20)).foregroundStyle(Theme.dim).padding(.top, 24).frame(maxWidth: .infinity)
        }
        Text("This page shows your Mac now: the last scan and the last WATCH session, however short. What only earlier sessions saw moves to EARLIER.")
            .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.horizontal, 4)
    }

    private func card(_ advice: Advice) -> some View {
        let isOpen = model.expanded == advice.id
        let color = Self.color(advice.impact)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                model.expanded = isOpen ? nil : advice.id
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Tag(text: Self.word(advice.impact), color: color)
                    Text(advice.title).font(Theme.body(20)).foregroundStyle(Theme.text)
                        .lineLimit(isOpen ? nil : 1).fixedSize(horizontal: false, vertical: isOpen)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if model.isNew(advice) { Tag(text: "NEW", color: Theme.accent) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(Self.word(advice.impact)): \(advice.title)\(model.isNew(advice) ? ", new" : "")")
            .accessibilityHint(isOpen ? "Hides details" : "Shows details and actions")

            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    Text(advice.detail).font(Theme.body(18)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    steps(advice.steps, color)
                    Text("From: \(advice.basis)").font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        ForEach(advice.actions, id: \.self) { action in
                            Button(action.label) { perform(action) }
                                .buttonStyle(PixelButtonStyle(kind: action == advice.actions.first ? .primary : .secondary, compact: true))
                        }
                        Spacer()
                        Button("LATER") { model.snooze(advice) }
                            .buttonStyle(PixelButtonStyle(compact: true))
                            .help("Hides this tip for a week")
                            .accessibilityLabel("Hide this tip for a week")
                    }
                }
                .padding(.leading, 4)
            }
        }
        .pixelBox(fill: isOpen ? Theme.panel : Theme.background, border: isOpen ? color : Theme.line, padding: 8)
    }

    private func steps(_ steps: [String], _ color: Color) -> some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(index + 1).").font(Theme.body(18)).foregroundStyle(color)
                Text(step).font(Theme.body(18)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var checkup: some View {
        Text("Settings worth a look, from Apple's own guides. What macOS lets bmd read is checked for you; tick off the rest once you have looked.")
            .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
        ForEach(model.checkup) { item in checkRow(item) }
    }

    private func checkRow(_ item: CheckItem) -> some View {
        let key = "checkup." + item.id
        let isOpen = model.expanded == key
        let (word, color, note) = Self.describe(item.status)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { model.toggle(item) } label: {
                    PixelCheckbox(isOn: item.isSettled, color: color, isEnabled: Self.isManual(item.status)).padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!Self.isManual(item.status))
                .accessibilityLabel("Looked at: \(item.entry.title)")
                .accessibilityValue(item.isSettled ? "yes" : "not yet")
                Button {
                    model.expanded = isOpen ? nil : key
                } label: {
                    HStack(spacing: 10) {
                        Text(item.entry.title).font(Theme.body(20)).foregroundStyle(item.isSettled ? Theme.dim : Theme.text).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(note).font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
                        Tag(text: word, color: color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.entry.title), \(word.lowercased()) \(note)")
                .accessibilityHint(isOpen ? "Hides details" : "Shows why and how")
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.entry.why).font(Theme.body(18)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    steps(item.entry.steps, color)
                    Text("From Apple: \(item.entry.source.title)").font(Theme.body(16)).foregroundStyle(Theme.dim)
                    HStack(spacing: 8) {
                        if let url = model.settingsURL(item.entry.settings) {
                            Button("OPEN SETTINGS") { perform(.openSettings(label: "OPEN SETTINGS", url: url)) }
                                .buttonStyle(PixelButtonStyle(kind: .primary, compact: true))
                        }
                        // Opens the browser: bmd itself has no network access.
                        Button("READ ARTICLE") { perform(.openSettings(label: "READ ARTICLE", url: item.entry.source.url)) }
                            .buttonStyle(PixelButtonStyle(compact: true))
                    }
                }
                .padding(.leading, 36)
            }
        }
        .pixelBox(fill: isOpen ? Theme.panel : Theme.background, border: isOpen ? color : Theme.line, padding: 6)
    }

    @ViewBuilder private var earlier: some View {
        if !model.earlier.isEmpty {
            Text("Seen by an earlier session, not by the last one. It does not count any more; it comes back if bmd sees it again, and is forgotten after more clean WATCH time.")
                .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            ForEach(model.earlier) { item in earlierRow(item) }
        }
        if !model.changes.solved.isEmpty {
            Text("Tips of the last week that no longer apply.").font(Theme.body(16)).foregroundStyle(Theme.dim)
                .padding(.horizontal, 4).padding(.top, model.earlier.isEmpty ? 0 : 8)
            ForEach(model.changes.solved, id: \.self) { title in
                HStack(spacing: 10) {
                    PixelCheckbox(isOn: true, color: Theme.safe).padding(4)
                    Text(title).font(Theme.body(20)).foregroundStyle(Theme.dim).strikethrough().lineLimit(1)
                    Spacer(minLength: 0)
                }
                .pixelBox(fill: Theme.background, padding: 6)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func earlierRow(_ item: EarlierItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(1)
                Text("Last seen \(item.seen.stamp), not in \(Format.duration(Double(item.cleanMinutes) * 60)) of WATCH since")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("OPEN REPORT") { perform(.openWatchSession(item.sessionID)) }.buttonStyle(PixelButtonStyle(compact: true))
        }
        .pixelBox(fill: Theme.background, border: item.isSuspicious ? Theme.attention : Theme.line, padding: 8)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Colours and words

    static func color(_ impact: AdviceImpact) -> Color {
        switch impact {
        case .high: Theme.danger
        case .medium: Theme.attention
        case .low: Theme.safe
        }
    }

    static func word(_ impact: AdviceImpact) -> String {
        switch impact {
        case .high: "DO FIRST"
        case .medium: "WORTH IT"
        case .low: "NICE TO DO"
        }
    }

    static func describe(_ status: CheckItem.Status) -> (word: String, color: Color, note: String) {
        switch status {
        case .good(let note): ("OK", Theme.safe, note)
        case .fix(let note): ("CHANGE", Theme.attention, note)
        case .open: ("LOOK", Theme.accent, "")
        case .done(let date): ("DONE", Theme.safe, date.dayText)
        }
    }

    static func isManual(_ status: CheckItem.Status) -> Bool {
        switch status {
        case .open, .done: true
        case .good, .fix: false
        }
    }

    static func scoreColor(_ score: Int?) -> Color {
        guard let score else { return Theme.line }
        return score >= 80 ? Theme.safe : score >= 50 ? Theme.attention : Theme.danger
    }
}

extension Date {
    /// `18:32:05`.
    var clockText: String {
        formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "en_GB")))
    }

    /// `just now`, `5 min ago`, `3 h ago`, `yesterday`, `4 days ago`.
    var agoText: String {
        let seconds = max(Date().timeIntervalSince(self), 0)
        if seconds < 120 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        let days = Int(seconds / 86_400)
        return days == 1 ? "yesterday" : "\(days) days ago"
    }
}

/// While WATCH runs, what it sees right now: the advice above changes only once a minute.
private struct NowBanner: View {
    let watch: WatchModel
    let perform: (AdviceAction) -> Void

    var body: some View {
        if let hint = watch.hints.first {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("RIGHT NOW").font(Theme.display(8)).foregroundStyle(Theme.dim)
                    Text(hint.title).font(Theme.body(18)).foregroundStyle(hint.tone == .warning ? Theme.attention : Theme.text)
                    Text(hint.detail).font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("LIVE VIEW") { perform(.showLive) }.buttonStyle(PixelButtonStyle(compact: true))
            }
            .pixelBox(fill: Theme.background, border: hint.tone == .warning ? Theme.attention : Theme.line, padding: 8)
            .accessibilityElement(children: .contain)
        }
    }
}
