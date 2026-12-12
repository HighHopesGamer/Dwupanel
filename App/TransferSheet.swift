import SwiftUI

struct TransferSheet: View {
    @Bindable var model: TransferModel
    @State private var showsList = false
    let app: AppModel
    private let loc = Localizer.shared
    private func close() { app.closeSheet() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Label(model.destination, systemImage: "arrow.right")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            switch model.phase {
            case .planning: planning
            case .ready:
                HStack(alignment: .top, spacing: 16) {
                    TransferChoices(model: model).frame(width: 440)
                    // Beside the choices, so the sheet never grows taller than the window.
                    if showsList, let plan = model.plan { PlanList(plan: plan, policy: model.policy).frame(width: 340) }
                }
                .fixedSize(horizontal: false, vertical: true)
            case .running: VStack(alignment: .leading, spacing: 6) {
                    ProgressDetails(fraction: model.fraction, current: model.isStopping ? loc("run.stopping") : model.detail,
                                    done: model.progress.doneBytes, total: model.progress.totalBytes, started: model.started, isPaused: model.isPaused)
                    Text(loc("run.files", model.progress.doneItems, model.progress.totalItems)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            case .finished: if let report = model.report { ReportView(report: report, createdKey: model.createdKey) }
            case .failed: Label(model.failure, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(width: model.phase == .ready && showsList ? 836 : 480)
        .interactiveDismissDisabled()
    }

    private var planning: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(model.scanned > 0 ? loc("plan.scanned", model.scanned) : loc("plan.scanning"))
        }
        .padding(.vertical, 20)
    }

    private var buttons: some View {
        HStack {
            if model.phase == .ready, let plan = model.plan, !plan.items.isEmpty || !plan.issues.isEmpty {
                Button(loc(showsList ? "plan.hideList" : "plan.list")) { showsList.toggle() }
            }
            Spacer()
            switch model.phase {
            case .planning, .ready:
                Button(loc("button.cancel")) { model.cancel(); close() }.keyboardShortcut(.cancelAction)
                Button(loc(model.kind == .copy ? "cmd.copy" : "cmd.move")) { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStart)
            case .running:
                Button(loc("button.background")) { app.sendToBackground(model) }
                Button(loc(model.isPaused ? "button.resume" : "button.pause")) { model.isPaused.toggle() }.disabled(model.isStopping)
                Button(loc("button.stop")) { model.cancel() }.keyboardShortcut(.cancelAction).disabled(model.isStopping)
            case .finished, .failed:
                Button(loc("button.close")) { close() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct TransferChoices: View {
    @Bindable var model: TransferModel
    private let loc = Localizer.shared
    private var isMove: Bool { model.kind == .move }

    var body: some View {
        let summary = model.summary
        VStack(alignment: .leading, spacing: 14) {
            if model.hasConflicts {
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("plan.exists")).foregroundStyle(.secondary)
                    ForEach(ConflictPolicy.allCases, id: \.self) { policy in
                        PolicyRow(policy: policy, isMove: isMove, isSelected: model.policy == policy) { model.policy = policy }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                CountRow(symbol: "plus.circle", text: loc(isMove ? "plan.createMove" : "plan.create", summary.create), dimmed: summary.create == 0)
                if model.hasConflicts {
                    CountRow(symbol: "arrow.triangle.2.circlepath", text: loc("plan.replace", summary.replace), dimmed: summary.replace == 0)
                    CountRow(symbol: "equal.circle", text: loc("plan.same", model.counts[.same] ?? 0), dimmed: true)
                    let older = model.counts[.older] ?? 0
                    if older > 0 { CountRow(symbol: "clock.arrow.circlepath", text: loc("plan.older", older), dimmed: false) }
                    let odd = model.counts[.sameDateOtherSize] ?? 0
                    if odd > 0 { CountRow(symbol: "questionmark.circle", text: loc("plan.odd", odd), dimmed: false) }
                    let mismatch = model.counts[.typeMismatch] ?? 0
                    if mismatch > 0 { CountRow(symbol: "exclamationmark.circle", text: loc("plan.mismatch", mismatch), dimmed: false) }
                }
                if let issues = model.plan?.issues, !issues.isEmpty {
                    CountRow(symbol: "exclamationmark.triangle", text: loc("plan.issues", issues.count), dimmed: false)
                }
                if isMove, model.hasConflicts { CountRow(symbol: "minus.circle", text: loc("plan.moveKeeps"), dimmed: true) }
                // A move within one drive writes nothing.
                if !(isMove && model.plan?.needsNoSpace == true) {
                    CountRow(symbol: "internaldrive", text: loc("plan.size", loc.bytes(summary.bytes), loc.bytes(model.plan?.freeBytes ?? 0)), dimmed: true)
                }
                CountRow(symbol: "checkmark.shield", text: loc("plan.safe"), dimmed: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color("Selection").opacity(0.45), in: .rect(cornerRadius: 10))

            if model.blocked.contains(model.policy) {
                Label(loc("issue.noSpace"), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if !summary.hasWork {
                Label(loc("plan.nothing"), systemImage: "checkmark.circle")
            }

            VStack(alignment: .leading, spacing: 6) {
                if model.hasConflicts {
                    let hasTrash = model.plan?.targetHasTrash == true
                    Toggle(loc(hasTrash ? "option.trash" : "option.keepInFolder", TransferEngine.archiveFolder), isOn: $model.keepReplaced)
                    if !hasTrash, !model.keepReplaced {
                        Label(loc("option.noTrash"), systemImage: "exclamationmark.triangle").font(.callout)
                    }
                }
                // Moving to another drive always compares before removing the original.
                if !isMove { Toggle(loc("option.verify"), isOn: $model.verify) }
            }
        }
    }
}

private struct PolicyRow: View {
    let policy: ConflictPolicy
    let isMove: Bool
    let isSelected: Bool
    let select: () -> Void
    private let loc = Localizer.shared

    private var title: String {
        let namesAction = policy == .onlyNewer || policy == .onlyMissing
        return loc("policy.\(isMove && namesAction ? "move." : "")\(policy.rawValue)")
    }

    var body: some View {
        Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color("AccentColor")) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(isSelected ? .semibold : .regular)
                    Text(loc("policy.\(policy.rawValue).info")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(isSelected ? Color("Selection") : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CountRow: View {
    let symbol: String
    let text: String
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(Color("AccentColor"))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(dimmed ? .secondary : .primary)
        .font(.callout)
    }
}

private struct PlanList: View {
    let plan: TransferPlan
    let policy: ConflictPolicy
    @State private var items: [PlanItem] = []
    private let loc = Localizer.shared

    var body: some View {
        List {
            ForEach(plan.issues) { issue in
                PlanRow(symbol: "exclamationmark.triangle", name: issue.path, detail: loc.text(issue.reason))
            }
            ForEach(items) { item in
                PlanRow(symbol: symbol(item), name: item.name, detail: detail(item))
            }
        }
        .listStyle(.bordered)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: policy) {
            // Files about to change first, then the rest; unchanged ones are only counted.
            let plan = plan, policy = policy
            items = await Task.detached {
                let shown = plan.items.filter { $0.relation != .same || $0.action(policy) != .skip }
                return shown.filter { $0.action(policy) == .replace } + shown.filter { $0.action(policy) != .replace }
            }.value
        }
    }

    private func symbol(_ item: PlanItem) -> String {
        switch item.action(policy) {
        case .create, .createRenamed: "plus.circle"
        case .replace: "arrow.triangle.2.circlepath"
        case .skip: "minus.circle"
        }
    }

    private func detail(_ item: PlanItem) -> String {
        guard let target = item.targetInfo else { return loc("row.new") }
        if item.relation == .typeMismatch { return loc("row.mismatch") }
        return loc("row.dates", loc.date(Date(timeIntervalSince1970: item.sourceInfo.modified)),
                   loc.date(Date(timeIntervalSince1970: target.modified)))
    }
}

private struct PlanRow: View {
    let symbol: String
    let name: String
    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color("AccentColor"))
            VStack(alignment: .leading, spacing: 0) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .help(name)
    }
}

/// Shows the exact value at once; the system bar lags behind while it animates.
struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Capsule().fill(Color("AccentColor")).frame(width: max(8, box.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

/// The one progress display used by every operation: bar, percentage, amount, speed and time left.
struct ProgressDetails: View {
    let fraction: Double
    let current: String
    let done: Int64
    let total: Int64
    var unit = Work.Unit.bytes
    let started: Date
    let isPaused: Bool
    private let loc = Localizer.shared

    private var timeLeft: String? {
        let elapsed = Date.now.timeIntervalSince(started)
        guard !isPaused, elapsed > 2, fraction > 0.01, fraction < 1 else { return nil }
        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        return Duration.seconds((elapsed / fraction - elapsed).rounded(.up)).formatted(style.locale(loc.locale))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // Without a known total the bar only shows that work goes on.
                if total > 0 { ProgressBar(fraction: fraction) } else { ProgressView().progressViewStyle(.linear) }
                if total > 0 { Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().fontWeight(.semibold).frame(width: 46, alignment: .trailing) }
            }
            Text(isPaused ? loc("run.paused") : current.isEmpty ? " " : current).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 6) {
                if total > 0 {
                    Text(unit == .bytes ? loc("run.bytes", loc.bytes(done), loc.bytes(total)) : loc("run.files", Int(done), Int(total)))
                } else if done > 0, unit == .bytes { Text(loc.bytes(done)) }
                let elapsed = Date.now.timeIntervalSince(started)
                if unit == .bytes, !isPaused, elapsed > 1, done > 0 { Text(verbatim: "· \(loc.bytes(Int64(Double(done) / elapsed)))/s") }
                Spacer()
                if let timeLeft { Text(loc("run.left", timeLeft)) }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

private struct ReportView: View {
    let report: TransferReport
    let createdKey: String
    private let loc = Localizer.shared

    private var headline: (String, String) {
        if report.cancelled { return ("report.cancelled", "pause.circle") }
        return report.issues.isEmpty ? ("report.done", "checkmark.circle") : ("report.issues", "exclamationmark.triangle")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(loc(headline.0), systemImage: headline.1).font(.headline)
            VStack(alignment: .leading, spacing: 5) {
                CountRow(symbol: "plus.circle", text: loc(createdKey, report.created), dimmed: false)
                CountRow(symbol: "arrow.triangle.2.circlepath", text: loc("report.replaced", report.replaced), dimmed: false)
                CountRow(symbol: "minus.circle", text: loc("report.skipped", report.skipped), dimmed: true)
            }
            if !report.issues.isEmpty { IssueList(issues: report.issues) }
        }
    }
}

struct JobControls: View {
    let job: any Job
    private let loc = Localizer.shared
    var body: some View {
        Button(loc(job.isPaused ? "button.resume" : "button.pause"), systemImage: job.isPaused ? "play.fill" : "pause.fill") { job.isPaused.toggle() }
        Button(loc("button.stop"), systemImage: "stop.fill") { job.cancel() }
    }
}

struct IssueList: View {
    let issues: [Issue]
    var body: some View {
        List(issues) { issue in
            PlanRow(symbol: "exclamationmark.triangle", name: issue.path, detail: Localizer.shared.text(issue.reason))
        }
        .listStyle(.bordered)
        .clipShape(.rect(cornerRadius: 8))
        .frame(height: 180)
    }
}
