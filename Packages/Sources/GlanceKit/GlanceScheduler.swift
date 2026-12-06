import Foundation

/// A one-shot timer the scheduler re-arms after each fire. Abstracted so the
/// scheduler can be tested without waiting for real time.
public protocol GlanceTimer: AnyObject, Sendable {
    func schedule(after delay: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void)
    func cancel()
}

/// `DispatchSourceTimer` on a utility queue, with explicit leeway so the
/// system can coalesce wake-ups (Apple energy guidance; contract S-1).
public final class DispatchGlanceTimer: GlanceTimer, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ch.dynamic-caffe-island.glance.timer", qos: .utility)
    private let lock = NSLock()
    private var source: DispatchSourceTimer?

    public init() {}

    public func schedule(after delay: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void) {
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(
            deadline: .now() + max(0, delay),
            repeating: .never,
            leeway: .milliseconds(Int(max(0, leeway) * 1000))
        )
        s.setEventHandler(handler: handler)
        lock.lock()
        source?.cancel()
        source = s
        lock.unlock()
        s.resume()
    }

    public func cancel() {
        lock.lock()
        source?.cancel()
        source = nil
        lock.unlock()
    }

    deinit { source?.cancel() }
}

/// What one fetch reported back to the scheduler.
public enum FetchOutcome: Sendable, Equatable {
    /// Data refreshed or confirmed unchanged. `serverMinimum` is the
    /// server's requested minimum interval, if it sent one.
    case success(serverMinimum: TimeInterval? = nil)
    /// Transient failure; back off. `retryAfter` comes from rate-limit headers.
    case failure(retryAfter: Date? = nil)
    /// The user must fix something (sign in, reconnect…). No more automatic
    /// fetches until `resume()` or a manual refresh.
    case stop
}

public struct RefreshBookkeeping: Sendable, Equatable {
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var consecutiveFailures = 0
    public var isInFlight = false

    public init() {}
}

/// When a glance refreshes (contract S-1…S-6, FR-005…FR-009, research R8).
///
/// - One timer, re-armed after each fetch, with 10 % leeway.
/// - Nothing runs while the Mac is asleep, locked, or (for network glances)
///   offline; the timer is cancelled, not merely ignored.
/// - On resume: at most one catch-up, after a random 5–30 s, and only if
///   the last success is older than the effective interval.
/// - Failures back off exponentially (cap 60 min); server minimums and Low
///   Power Mode only ever lengthen the interval.
/// - Manual and expand-triggered refreshes honour their cooldowns and merge
///   into a fetch already in flight.
public actor GlanceScheduler {
    public typealias Fetch = @Sendable () async -> FetchOutcome

    public static let initialDelay: TimeInterval = 5
    public static let leewayFraction = 0.10

    private var policy: RefreshPolicy
    private let timer: GlanceTimer
    private let now: @Sendable () -> Date
    private let jitter: @Sendable () -> TimeInterval
    private let initialDelay: TimeInterval
    private let fetch: Fetch

    public private(set) var bookkeeping = RefreshBookkeeping()
    private var running = false
    private var blocked = false
    private var paused = false
    private var networkUp = true
    private var retryNotBefore: Date?
    private var lastManual: Date?
    private var generation = 0
    private var fetchTask: Task<FetchOutcome, Never>?
    private var tokens: [ObservationToken] = []

    public init(
        policy: RefreshPolicy,
        timer: GlanceTimer = DispatchGlanceTimer(),
        now: @escaping @Sendable () -> Date = { Date() },
        jitter: @escaping @Sendable () -> TimeInterval = { Double.random(in: 5...30) },
        initialDelay: TimeInterval = GlanceScheduler.initialDelay,
        fetch: @escaping Fetch
    ) {
        self.policy = policy
        self.timer = timer
        self.now = now
        self.jitter = jitter
        self.initialDelay = initialDelay
        self.fetch = fetch
    }

    // MARK: Lifecycle

    /// Starts scheduling; the first fetch runs after `initialDelay`.
    public func start(activity: ActivityProviding? = nil, network: NetworkGating? = nil) {
        guard !running else { return }
        running = true
        blocked = false
        if let activity {
            let state = activity.current
            paused = state.isPaused
            policy.lowPowerMultiplier = state.isLowPower ? 2 : 1
            tokens.append(activity.observe { [weak self] s in
                Task { await self?.activityChanged(s) }
            })
        }
        if let network {
            networkUp = network.isSatisfied
            tokens.append(network.observe { [weak self] up in
                Task { await self?.networkChanged(up) }
            })
        }
        if canRun { arm(after: initialDelay, leeway: 1) }
    }

    /// Stops everything within the call (S-4): timer cancelled, observers
    /// dropped, an in-flight fetch cancelled (which kills its helper process).
    /// Idempotent.
    public func stop() {
        running = false
        generation += 1
        timer.cancel()
        tokens.forEach { $0.cancel() }
        tokens.removeAll()
        fetchTask?.cancel()
        fetchTask = nil
        bookkeeping.isInFlight = false
    }

    /// Leaves the `.stop` state after the user fixed the problem.
    public func resume() {
        guard running else { return }
        blocked = false
        bookkeeping.consecutiveFailures = 0
        if canRun { arm(after: initialDelay, leeway: 1) }
    }

    public func setInterval(minutes: Int) {
        policy.interval = RefreshPolicy(minutes: minutes).interval
        if running, !blocked, !bookkeeping.isInFlight { scheduleNext() }
    }

    // MARK: Triggers

    /// Manual refresh (FR-007). Returns false when refused by the cooldown.
    @discardableResult
    public func requestManual() -> Bool {
        guard running else { return false }
        let t = now()
        if let last = lastManual, t.timeIntervalSince(last) < policy.manualCooldown { return false }
        lastManual = t
        blocked = false
        if bookkeeping.isInFlight { return true } // merged with the running fetch
        Task { await performFetch() }
        return true
    }

    /// Refresh because the user expanded the island. Only for glances with
    /// an expand cooldown (Usage: 5 min).
    @discardableResult
    public func requestOnExpand() -> Bool {
        guard running, !blocked, !paused, let cooldown = policy.expandCooldown else { return false }
        if bookkeeping.isInFlight { return false }
        if let last = bookkeeping.lastAttempt, now().timeIntervalSince(last) < cooldown { return false }
        Task { await performFetch() }
        return true
    }

    // MARK: Queries

    public var effectiveInterval: TimeInterval { policy.effectiveInterval }

    /// FR-008: stale after two effective intervals without success.
    public func isStale(at date: Date) -> Bool {
        guard let last = bookkeeping.lastSuccess else { return false }
        return date.timeIntervalSince(last) >= 2 * policy.effectiveInterval
    }

    // MARK: Events (internal so tests can drive them directly)

    func timerFired() async {
        guard running, !blocked else { return }
        guard canRun else { return } // resume() / activityChanged() re-arms
        await performFetch()
    }

    func activityChanged(_ state: ActivityState) {
        let wasPaused = paused
        paused = state.isPaused
        let multiplier = state.isLowPower ? 2 : 1
        let lowPowerChanged = multiplier != policy.lowPowerMultiplier
        policy.lowPowerMultiplier = multiplier
        guard running, !blocked else { return }
        if paused {
            timer.cancel()
        } else if wasPaused {
            catchUpOrReschedule()
        } else if lowPowerChanged, !bookkeeping.isInFlight {
            scheduleNext()
        }
    }

    func networkChanged(_ up: Bool) {
        let wasUp = networkUp
        networkUp = up
        guard running, !blocked else { return }
        if !up {
            timer.cancel()
        } else if !wasUp {
            catchUpOrReschedule()
        }
    }

    // MARK: Private

    private var canRun: Bool { !paused && networkUp }

    private func performFetch() async {
        guard running, !bookkeeping.isInFlight else { return }
        timer.cancel()
        bookkeeping.isInFlight = true
        bookkeeping.lastAttempt = now()
        let myGeneration = generation
        let task = Task { await fetch() }
        fetchTask = task
        let outcome = await task.value
        guard myGeneration == generation, running else { return }
        fetchTask = nil
        bookkeeping.isInFlight = false
        apply(outcome)
        if !blocked { scheduleNext() }
    }

    private func apply(_ outcome: FetchOutcome) {
        switch outcome {
        case let .success(serverMinimum):
            bookkeeping.lastSuccess = now()
            bookkeeping.consecutiveFailures = 0
            retryNotBefore = nil
            if let serverMinimum { policy.serverMinimum = serverMinimum }
        case let .failure(retryAfter):
            bookkeeping.consecutiveFailures += 1
            retryNotBefore = retryAfter
        case .stop:
            blocked = true
            timer.cancel()
        }
    }

    /// On wake / unlock / reconnect: one catch-up if overdue, else resume
    /// the normal cadence.
    private func catchUpOrReschedule() {
        guard canRun, !bookkeeping.isInFlight else { return }
        let overdue: Bool
        if let last = bookkeeping.lastSuccess {
            overdue = now().timeIntervalSince(last) >= policy.effectiveInterval
        } else {
            overdue = true
        }
        if overdue {
            arm(after: jitter(), leeway: 1)
        } else {
            scheduleNext()
        }
    }

    private func scheduleNext() {
        guard canRun else { return }
        let effective = policy.effectiveInterval
        let base = Backoff.delay(interval: effective, failures: bookkeeping.consecutiveFailures)
        let t = now()
        var due = (bookkeeping.lastAttempt ?? t).addingTimeInterval(base)
        if let retry = retryNotBefore, retry > due { due = retry }
        arm(after: max(0, due.timeIntervalSince(t)), leeway: base * Self.leewayFraction)
    }

    private func arm(after delay: TimeInterval, leeway: TimeInterval) {
        timer.schedule(after: delay, leeway: leeway) { [weak self] in
            Task { await self?.timerFired() }
        }
    }
}
