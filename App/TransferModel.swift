import Foundation
import Observation

/// State of one copy or move: comparing → choosing → running → report.
@MainActor @Observable
final class TransferModel: Job {
    enum Phase { case planning, ready, running, finished, failed }

    let sources: [String]
    let destination: String
    let kind: TransferKind

    private(set) var phase = Phase.planning
    private(set) var scanned = 0
    private(set) var plan: TransferPlan?
    private(set) var counts: [Relation: Int] = [:]
    private(set) var summaries: [ConflictPolicy: TransferPlan.Summary] = [:]
    private(set) var blocked: Set<ConflictPolicy> = []
    private(set) var progress = TransferProgress()
    private(set) var report: TransferReport?
    private(set) var failure = ""
    private(set) var started = Date.now
    private(set) var isStopping = false

    var policy = ConflictPolicy.onlyNewer
    var keepReplaced = UserDefaults.standard.object(forKey: "keepReplaced") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepReplaced, forKey: "keepReplaced") }
    }
    var verify = UserDefaults.standard.bool(forKey: "verify") {
        didSet { UserDefaults.standard.set(verify, forKey: "verify") }
    }

    @ObservationIgnored private var token = CancelToken()
    private let customTitle: String?
    /// Runs once when nothing more will happen: finished, failed or given up.
    @ObservationIgnored private var onEnd: ((Bool) -> Void)?
    @ObservationIgnored private let startsWhenSafe: Bool

    /// - Parameter startsWhenSafe: skip the question when there is nothing to decide.
    init(sources: [String], destination: String, kind: TransferKind, title: String? = nil, startsWhenSafe: Bool = false, onEnd: ((Bool) -> Void)? = nil) {
        self.sources = sources
        self.destination = destination
        self.kind = kind
        self.startsWhenSafe = startsWhenSafe
        self.onEnd = onEnd
        customTitle = title
    }

    // MARK: Job

    var title: String {
        if let customTitle { return customTitle }
        let loc = Localizer.shared, verb = kind == .copy ? "copy" : "move"
        return sources.count == 1 ? loc("\(verb).one", sources[0].fileName) : loc("\(verb).many", sources.count)
    }
    var detail: String { progress.current }
    var fraction: Double { progress.fraction }
    /// Unpacked files count as new, although the engine moves them into place.
    var createdKey: String { kind == .copy || customTitle != nil ? "report.created" : "report.moved" }
    var isRunning: Bool { phase == .running }
    var isPaused = false { didSet { token.setPaused(isPaused) } }
    var issues: [Issue] { report?.issues ?? [] }
    var outcome: String {
        guard let report else { return failure }
        let loc = Localizer.shared
        return loc(report.cancelled ? "job.cancelled" : report.issues.isEmpty ? "report.done" : "report.issues")
            + " · " + loc(createdKey, report.created) + " · " + loc("report.replaced", report.replaced)
    }

    /// - Parameter completed: false when given up or failed.
    private func end(_ completed: Bool = false) {
        onEnd?(completed)
        onEnd = nil
    }

    var summary: TransferPlan.Summary { summaries[policy] ?? .init() }
    var canStart: Bool { phase == .ready && summary.hasWork && !blocked.contains(policy) }
    var hasConflicts: Bool { counts.contains { $0.key != .missing && $0.value > 0 } }

    func prepare() {
        let sources = sources, destination = destination, kind = kind, token = token
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let plan = try Planner.makePlan(sources: sources, destination: destination, kind: kind, token: token) { n in
                        DispatchQueue.main.async { self.scanned = n }
                    }
                    let counts = Dictionary(uniqueKeysWithValues: Relation.allCases.map { ($0, plan.count($0)) })
                    let summaries = Dictionary(uniqueKeysWithValues: ConflictPolicy.allCases.map { ($0, plan.summary($0)) })
                    let blocked = Set(ConflictPolicy.allCases.filter(plan.lacksSpace))
                    return (plan, counts, summaries, blocked)
                }
            }.value
            switch result {
            case .success(let value):
                (plan, counts, summaries, blocked) = value
                phase = .ready
                if startsWhenSafe, !hasConflicts, value.0.issues.isEmpty { start() }
            case .failure(is CancellationError): end()
            case .failure(let error):
                failure = Self.text(error)
                phase = .failed
                end()
            }
        }
    }

    func start() {
        guard canStart, let plan else { return }
        phase = .running
        started = .now
        let options = TransferOptions(policy: policy, keepReplacedInTrash: keepReplaced, verify: verify)
        let token = token
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var last = Date.distantPast
                return TransferEngine.run(plan, options: options, token: token) { p in
                    guard Date.now.timeIntervalSince(last) > 0.08 else { return }
                    last = .now
                    DispatchQueue.main.async { self.progress = p }
                }
            }.value
            ProcessInfo.processInfo.endActivity(activity)
            report = result
            phase = .finished
            end(report?.cancelled == false && report?.issues.isEmpty == true)
            AppModel.shared.refreshBoth()
        }
    }

    func cancel() {
        token.cancel()
        isStopping = true
        if phase == .ready { end() }
    }

    static func text(_ error: Error) -> String {
        let loc = Localizer.shared
        return switch error {
        case PlanError.intoItself: loc("plan.intoItself")
        case PlanError.sameFolder: loc("plan.sameFolder")
        case PlanError.destinationNotFolder: loc("plan.noDestination")
        case let posix as PosixError: loc.text(.system(posix.code))
        case ArchiveError.passwordNeeded: loc("archive.password")
        case ArchiveError.unreadable(let text): loc("archive.unreadable", text)
        default: error.localizedDescription
        }
    }
}
