import Foundation
import Observation

/// Anything that runs for a while and can continue in the background.
@MainActor
protocol Job: AnyObject, Observable {
    var title: String { get }
    var detail: String { get }
    var fraction: Double { get }
    var isRunning: Bool { get }
    var isPaused: Bool { get set }
    var outcome: String { get }
    var issues: [Issue] { get }
    func cancel()
}

struct JobResult: Sendable {
    var text = ""
    /// Text keys with numbers, such as ("report.created", 5).
    var counts: [(key: String, value: Int)] = []
    var issues: [Issue] = []
}

/// Packing, extracting, checksums, splitting and similar work.
@MainActor @Observable
final class Work: Job {
    typealias Report = @Sendable (Int64, String) -> Void

    let title: String
    private(set) var detail = ""
    private(set) var isRunning = true
    private(set) var outcome = ""
    private(set) var issues: [Issue] = []
    private(set) var isFailed = false
    private(set) var done: Int64 = 0
    let total: Int64
    /// What `done` and `total` count.
    enum Unit { case bytes, items }
    let unit: Unit
    let started = Date.now
    var isPaused = false { didSet { token.setPaused(isPaused) } }
    @ObservationIgnored private let token = CancelToken()

    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }

    /// - Parameter total: expected number of bytes; 0 when unknown.
    init(_ title: String, total: Int64 = 0, unit: Unit = .bytes, work: @escaping @Sendable (CancelToken, @escaping Report) throws -> JobResult,
         completion: ((Result<JobResult, Error>) -> Bool)? = nil) {
        self.title = title
        self.total = total
        self.unit = unit
        let token = token
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "File operation")
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let state = Throttle()
                return Result {
                    try work(token) { bytes, name in
                        guard let sum = state.add(bytes) else { return }
                        DispatchQueue.main.async { self.done = sum; self.detail = name }
                    }
                }
            }.value
            ProcessInfo.processInfo.endActivity(activity)
            isRunning = false
            AppModel.shared.refreshBoth()
            // The caller may take over, for example to ask for a password.
            if completion?(result) == true { return }
            switch result {
            case .success(let value):
                outcome = ([value.text].filter { !$0.isEmpty } + value.counts.map { Localizer.shared($0.key, $0.value) }).joined(separator: " · ")
                issues = value.issues
            case .failure(is CancellationError): outcome = Localizer.shared("job.cancelled")
            case .failure(let error):
                isFailed = true
                outcome = TransferModel.text(error)
            }
        }
    }

    func cancel() { token.cancel() }
}

/// Limits progress messages to about ten a second.
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var sum: Int64 = 0
    private var last = Date.distantPast
    func add(_ bytes: Int64) -> Int64? {
        lock.withLock {
            sum += bytes
            guard Date.now.timeIntervalSince(last) > 0.1 else { return nil }
            last = .now
            return sum
        }
    }
}
