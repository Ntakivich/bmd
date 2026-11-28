import BMDCore
import SwiftUI

struct DiskView: View {
    @Bindable var model: DiskModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch model.phase {
            case .needsAccess, .ready: setup
            case .scanning: scanning
            case .results: results
            }
            if model.isConfirmingTrash { confirmation }
        }
        .animation(reduceMotion ? nil : .stepped(), value: model.phase)
    }

    // MARK: - Access and start

    /// First run and start screen in one: pick the disk, switch on Full Disk Access, scan.
    /// With both in place macOS asks nothing during a scan.
    private var setup: some View {
        let hasFolder = model.grantedPath != nil
        let full = model.fullDisk.state == .on
        return VStack(spacing: 18) {
            if model.hasResults {
                HStack {
                    Button("< RESULTS") { model.showResults() }
                        .buttonStyle(PixelButtonStyle(compact: true)).keyboardShortcut(.cancelAction)
                    Spacer()
                }
            }
            Spacer(minLength: 0)
            AnimatedMonster(mood: hasFolder && full ? .great : .unknown, pixel: 6, color: Theme.accent)
            Text(hasFolder && full ? "READY WHEN YOU ARE" : "TWO SWITCHES, THEN NO MORE QUESTIONS")
                .font(Theme.display(16)).multilineTextAlignment(.center)
            VStack(spacing: 10) {
                step(1, done: hasFolder, title: hasFolder ? "bmd may read \(model.displayPath(model.grantedPath ?? ""))" : "Pick your startup disk",
                     text: hasFolder ? nil : "In the next window press Grant Access. bmd reads file names and sizes; nothing leaves this Mac, the app has no network access.") {
                    Button(hasFolder ? "CHANGE" : "PICK DISK") { model.grantAccess() }
                        .buttonStyle(PixelButtonStyle(kind: hasFolder ? .secondary : .primary, compact: true))
                }
                step(2, done: full, title: full ? "Full Disk Access is on" : "Switch on Full Disk Access", text: fullDiskText) {
                    if full {
                        Button("CHANGE") { model.fullDisk.openSettings() }.buttonStyle(PixelButtonStyle(compact: true))
                            .accessibilityLabel("Change Full Disk Access in System Settings")
                    } else if hasFolder {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("OPEN SETTINGS") { model.fullDisk.openSettings() }
                                .buttonStyle(PixelButtonStyle(kind: .primary, compact: true))
                            HStack(spacing: 6) {
                                Button("SHOW bmd") { model.fullDisk.showAppInFinder() }.buttonStyle(PixelButtonStyle(compact: true))
                                    .accessibilityLabel("Show bmd in Finder, to drag it into the list")
                                // Reopening would end the running session half way.
                                Button("REOPEN bmd") { model.fullDisk.reopen() }.buttonStyle(PixelButtonStyle(compact: true))
                                    .disabled(model.isWatching())
                                    .help(model.isWatching() ? "Stop WATCH first: reopening would end the session." : "")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 600)
            HStack(spacing: 12) {
                Button(full || !hasFolder ? "SCAN" : "SCAN ANYWAY") { model.scan() }
                    .buttonStyle(PixelButtonStyle(kind: full || !hasFolder ? .primary : .secondary))
                    .keyboardShortcut(full ? .defaultAction : nil)
                if hasFolder {
                    Button("QUIET SCAN") { model.scan(quiet: true) }.buttonStyle(PixelButtonStyle(kind: full ? .secondary : .primary))
                        .keyboardShortcut(full ? nil : .defaultAction)
                        .accessibilityHint("Scans without any question from macOS, leaving out the places it would ask about")
                }
            }
            .disabled(!hasFolder)
            if hasFolder, full {
                Text("Quiet scan leaves out Desktop, Documents, Downloads and other apps' data.")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim)
            }
            if hasFolder, !full {
                Text("Scan anyway: macOS asks about Desktop, Documents, Downloads and other apps' data, once each. Quiet scan: no questions, those places are left out.")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            if let message = model.errorMessage {
                Text(message).font(Theme.body(18)).foregroundStyle(Theme.danger)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .onAppear { if checksLive { model.fullDisk.check(granted: model.grantedPath) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if checksLive { model.fullDisk.check(granted: model.grantedPath) }
        }
    }

    /// Off for design snapshots, which show sample states.
    var checksLive = true

    private var fullDiskText: String? {
        let result = model.fullDisk.result
        if model.fullDisk.state == .on {
            return "Checked: bmd could open \(result.opened == result.tried ? "all \(result.tried)" : "\(result.opened) of the \(result.tried)") protected places it tried."
        }
        if model.grantedPath == nil { return "One switch instead of a dozen questions during the first scan." }
        if model.fullDisk.belongsToOlderBuild {
            return "It is on for an earlier build of bmd, and macOS treats this one as a different app. In the list select bmd, remove it with the minus button, add it again (drag it in from Finder), then reopen bmd."
        }
        let how = "In Privacy & Security > Full Disk Access switch on bmd (not in the list? press + and pick it; SHOW bmd shows where it is), then reopen bmd."
        switch model.fullDisk.state {
        case .partial:
            return "bmd could open only \(result.opened) of the \(result.tried) protected places it tried: macOS lets it into some folders, not the whole disk. To give it everything, turn Full Disk Access off and on again for bmd and choose the whole disk, then reopen bmd."
        case .unknown:
            return "bmd cannot tell whether it is on: none of the places it checks exist on this Mac. If you switched it on, scan; otherwise: " + how
        default:
            return how
        }
    }

    private func step<Trailing: View>(
        _ number: Int, done: Bool, title: String, text: String?, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Rectangle().strokeBorder(done ? Theme.safe : Theme.accent, lineWidth: Theme.unit).frame(width: 34, height: 34)
                Text(done ? "OK" : "\(number)").font(Theme.display(8)).foregroundStyle(done ? Theme.safe : Theme.accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.body(22)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                if let text {
                    Text(text).font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .pixelBox(border: done ? Theme.safe : Theme.line)
        .accessibilityElement(children: .contain)
    }

    private var scanning: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SCANNING").font(Theme.display(16))
            TerminalPane(lines: model.terminal, visibleLines: 22)
            HStack {
                Text("\(model.progress.files.grouped) FILES  \(model.progress.bytes.sizeText)")
                    .font(Theme.body(20)).foregroundStyle(Theme.dim)
                Spacer()
                Button("CANCEL") { model.cancelScan() }
                    .buttonStyle(PixelButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            Spacer()
        }
    }

    // MARK: - Results

    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            summary
            if model.wasQuiet { quietBanner }
            if let summary = model.trashSummary { trashBanner(summary) } else if let bytes = model.trashBytes, bytes >= 500_000_000 { fullTrashBanner(bytes) }
            HStack(spacing: 8) {
                Chip(title: "ALL \(model.findings.count)", isOn: model.filter == nil, color: Theme.text) { model.filter = nil }
                Chip(title: "SAFE \(model.count(.safe))", isOn: model.filter == .label(.safe), color: Theme.safe) {
                    model.filter = .label(.safe)
                }
                Chip(title: "ATTENTION \(model.count(.attention))", isOn: model.filter == .label(.attention), color: Theme.attention) {
                    model.filter = .label(.attention)
                }
                if model.appCount > 0 {
                    Chip(title: "OLD APPS \(model.appCount)", isOn: model.filter == .apps, color: Theme.accent) { model.filter = .apps }
                }
                if model.duplicateCount > 0 {
                    Chip(title: "DUPES \(model.duplicateCount)", isOn: model.filter == .duplicates, color: Theme.accent) {
                        model.filter = .duplicates
                    }
                }
                Spacer()
                Button("RESCAN") { model.rescan() }.buttonStyle(PixelButtonStyle(compact: true))
            }
            list
            footer
        }
    }

    private var summary: some View {
        let safe = model.total(.safe), attention = model.total(.attention)
        let whole = Double(max(model.scannedBytes, 1))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(safe.sizeText).font(Theme.display(24)).foregroundStyle(Theme.safe)
                Text("SAFE TO DELETE").font(Theme.display(8)).foregroundStyle(Theme.safe)
                Spacer()
                Text("+ \(attention.sizeText) TO REVIEW").font(Theme.display(8)).foregroundStyle(Theme.attention)
            }
            BlockBar(segments: [(Double(safe) / whole, Theme.safe), (Double(attention) / whole, Theme.attention)])
            HStack(spacing: 8) {
                Text("of \(model.scannedBytes.sizeText) scanned in \(model.displayPath(model.grantedPath ?? ""))"
                    + (model.skippedCount > 0 ? "  ·  \(model.skippedCount) locations skipped (protected by macOS)" : ""))
                    .font(Theme.body(18)).foregroundStyle(Theme.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("ACCESS") { model.showSetup() }.buttonStyle(PixelButtonStyle(compact: true))
                    .accessibilityLabel("Change what bmd may read, and the kind of scan")
            }
            if let changes = model.changes, let text = Self.changeText(changes) {
                Text(text).font(Theme.body(16)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
            }
            if let used = model.volumeUsedBytes, used > model.scannedBytes {
                let rest = (used - model.scannedBytes).sizeText
                Text(model.wasQuiet
                     ? "The disk has \(used.sizeText) in use. The other \(rest) is macOS itself, personal data, and what this quiet scan left out."
                     : "The disk has \(used.sizeText) in use. The other \(rest) is macOS itself and personal data bmd stays out of (Photos, Mail, Apple's apps): nothing there to clean.")
                    .font(Theme.body(16)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .pixelBox()
        .accessibilityElement(children: .contain)
    }

    private var quietBanner: some View {
        HStack(spacing: 10) {
            Text("Quiet scan: Desktop, Documents, Downloads and other apps' containers were left out.")
                .font(Theme.body(18)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("FULL SCAN") { model.fullScan() }.buttonStyle(PixelButtonStyle(kind: .primary, compact: true))
        }
        .pixelBox(border: Theme.attention, padding: 10)
    }

    private func trashBanner(_ summary: DiskModel.TrashSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if summary.moved > 0 {
                Text("MOVED \(summary.moved) ITEM\(summary.moved == 1 ? "" : "S") (\(summary.freed.sizeText)) TO THE TRASH")
                    .font(Theme.display(8)).foregroundStyle(Theme.safe)
                HStack {
                    Text("Empty the Trash in Finder to get the space back.").font(Theme.body(18)).foregroundStyle(Theme.dim)
                    Spacer(minLength: 8)
                    Button("OPEN TRASH") { model.openTrash() }.buttonStyle(PixelButtonStyle(compact: true))
                }
            }
            ForEach(summary.failures, id: \.path) { failure in
                Text("Could not move \(model.displayPath(failure.path)): \(Self.reason(failure))")
                    .font(Theme.body(18)).foregroundStyle(Theme.danger)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(border: summary.failures.isEmpty ? Theme.safe : Theme.danger, padding: 10)
    }

    private func fullTrashBanner(_ bytes: Int64) -> some View {
        HStack(spacing: 10) {
            Text("The Trash holds \(bytes.sizeText). That space is free only once it is emptied.")
                .font(Theme.body(18)).foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Button("OPEN TRASH") { model.openTrash() }.buttonStyle(PixelButtonStyle(compact: true))
        }
        .pixelBox(border: Theme.attention, padding: 10)
    }

    /// "Since 21 Nov: 3.1 GB more in use. Grown: Caches +1.2 GB, Xcode +800 MB."
    static func changeText(_ changes: ScanChanges) -> String? {
        var parts: [String] = []
        if let volume = changes.volume, abs(volume) >= 100_000_000 {
            parts.append("\(abs(volume).sizeText) \(volume > 0 ? "more" : "less") in use.")
        }
        if !changes.grown.isEmpty {
            parts.append("Grown: " + changes.grown.map { "\($0.category) +\($0.bytes.sizeText)" }.joined(separator: ", ") + ".")
        }
        return parts.isEmpty ? nil : "Since \(changes.since.dayText): " + parts.joined(separator: " ")
    }

    private static func reason(_ outcome: TrashOutcome) -> String {
        switch outcome.failure {
        case .refused(let text), .system(let text): text
        case nil: ""
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4, pinnedViews: []) {
                ForEach(model.groups, id: \.category) { group in
                    HStack {
                        Text(group.category.uppercased()).font(Theme.display(8)).foregroundStyle(Theme.dim)
                        Spacer()
                        Text(group.total.sizeText).font(Theme.display(8)).foregroundStyle(Theme.dim)
                    }
                    .padding(.top, 10).padding(.horizontal, 4)
                    ForEach(group.owners) { owner in
                        ownerRow(owner)
                        if model.expandedOwners.contains(owner.owner) {
                            ForEach(owner.items) { finding in
                                row(finding).padding(.leading, 24)
                            }
                        }
                    }
                    ForEach(group.items) { finding in
                        row(finding)
                    }
                }
                if model.visibleFindings.isEmpty {
                    Text("Nothing here. This disk is tidy.").font(Theme.body(20)).foregroundStyle(Theme.dim).padding(.top, 40)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.trailing, 4)
        }
    }

    /// One app's leftovers as a single row: select all, or open to see each location.
    private func ownerRow(_ group: DiskModel.OwnerGroup) -> some View {
        let isOpen = model.expandedOwners.contains(group.owner)
        let color = group.label == .safe ? Theme.safe : Theme.attention
        let paths = group.trashablePaths
        let state: Bool = !paths.isEmpty && paths.isSubset(of: model.selected)
        return HStack(spacing: 10) {
            Button { model.toggle(group) } label: {
                PixelCheckbox(isOn: state, color: color, isEnabled: !paths.isEmpty)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(paths.isEmpty)
            .accessibilityLabel("Select everything \(group.owner) left behind")
            .accessibilityValue(state ? "selected" : "not selected")

            Button { model.toggleExpanded(group) } label: {
                HStack(spacing: 10) {
                    Tag(text: group.label == .safe ? "SAFE" : "LOOK", color: color)
                    Text((isOpen ? "- " : "+ ") + group.owner).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(1)
                    Text((group.items.count == 1 ? "1 place" : "\(group.items.count) places")
                        + (group.systemCount > 0 ? ", \(group.systemCount) in system folders" : ""))
                        .font(Theme.body(16)).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 8)
                    dateText(group.lastUsed)
                    Text(group.total.sizeText).font(Theme.body(20)).foregroundStyle(color)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.owner), \(group.items.count) places, \(group.total.sizeText)"
                + (group.lastUsed.map { ", last used \($0.monthYear)" } ?? ""))
            .accessibilityHint(isOpen ? "Hides the places" : "Shows each place")
        }
        .pixelBox(fill: Theme.background, border: isOpen ? color : Theme.line, padding: 8)
    }

    /// "Oct 2026" in a fixed-width column, or nothing when the date is unknown.
    private func dateText(_ date: Date?) -> some View {
        Text(date?.monthYear ?? "")
            .font(Theme.body(16)).foregroundStyle(Theme.dim)
            .frame(width: 76, alignment: .trailing)
            .accessibilityHidden(true)
    }

    private func row(_ finding: DiskFinding) -> some View {
        let isExpanded = model.expanded == finding.path
        let color = finding.label == .safe ? Theme.safe : Theme.attention
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { model.toggle(finding) } label: {
                    PixelCheckbox(isOn: model.selected.contains(finding.path), color: color, isEnabled: finding.trashable)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!finding.trashable)
                .accessibilityLabel(finding.trashable ? "Select \(finding.title)" : "\(finding.title) cannot be trashed from here")
                .accessibilityValue(model.selected.contains(finding.path) ? "selected" : "not selected")

                Button {
                    model.expanded = isExpanded ? nil : finding.path
                } label: {
                    HStack(spacing: 10) {
                        Tag(text: finding.label == .safe ? "SAFE" : "LOOK", color: color)
                        Text(finding.title).font(Theme.body(20)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 8)
                        dateText(finding.lastUsed ?? finding.modified)
                        Text(finding.size.sizeText).font(Theme.body(20)).foregroundStyle(color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(finding.title), \(finding.size.sizeText), \(finding.label == .safe ? "safe to delete" : "needs attention")")
                .accessibilityHint("Shows details")
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text(finding.explanation).font(Theme.body(18)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date = finding.lastUsed ?? finding.modified {
                        Text("\(finding.lastUsed != nil ? "Last used" : "Last changed") \(date.stamp)")
                            .font(Theme.body(16)).foregroundStyle(Theme.dim)
                    }
                    Text(model.displayPath(finding.path)).font(Theme.body(16)).foregroundStyle(Theme.dim)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    if let command = finding.command {
                        Text("$ \(command)").font(Theme.body(18)).foregroundStyle(Theme.accent).textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        Button("SHOW IN FINDER") { model.showInFinder(finding.path) }
                            .buttonStyle(PixelButtonStyle(compact: true))
                        if let command = finding.command {
                            Button("COPY COMMAND") { model.copy(command) }.buttonStyle(PixelButtonStyle(compact: true))
                        }
                        if finding.trashable {
                            Button("TRASH") { model.confirmTrash([finding]) }
                            .buttonStyle(PixelButtonStyle(kind: .danger, compact: true))
                        }
                    }
                }
                .padding(.leading, 32)
            }
        }
        .pixelBox(fill: isExpanded ? Theme.panel : Theme.background, border: isExpanded ? color : Theme.line, padding: 8)
    }

    private var footer: some View {
        HStack {
            Text("\(model.selectedFindings.count) SELECTED  \(model.selectedBytes.sizeText)")
                .font(Theme.display(8)).foregroundStyle(Theme.dim)
            Spacer()
            Button("TRASH SELECTED") { model.confirmTrash() }
                .buttonStyle(PixelButtonStyle(kind: .primary))
                .disabled(model.selectedFindings.isEmpty)
        }
    }

    private var confirmation: some View {
        let items = model.findingsToTrash
        let bytes = items.reduce(0) { $0 + $1.size }
        return ZStack {
            Theme.background.opacity(0.85).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("MOVE TO TRASH?").font(Theme.display(16))
                Text("\(items.count) item\(items.count == 1 ? "" : "s"), \(bytes.sizeText). They go to the Trash, so you can put them back until you empty it.")
                    .font(Theme.body(20)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items.prefix(6)) { finding in
                        Text("· \(finding.owner.map { "\($0): " } ?? "")\(finding.title)  \(finding.size.sizeText)")
                            .font(Theme.body(18)).lineLimit(1)
                    }
                    if items.count > 6 { Text("· and \(items.count - 6) more").font(Theme.body(18)).foregroundStyle(Theme.dim) }
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button("CANCEL") { model.cancelTrash() }
                        .buttonStyle(PixelButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button("MOVE TO TRASH") { model.trash(items) }
                        .buttonStyle(PixelButtonStyle(kind: .danger))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 440)
            .pixelBox(border: Theme.danger, padding: 20)
        }
        .accessibilityAddTraits(.isModal)
    }
}
