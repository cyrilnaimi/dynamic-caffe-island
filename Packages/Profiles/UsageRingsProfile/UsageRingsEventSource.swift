import Foundation
import GlanceKit
import ProfileKit

/// Everything the Usage Rings source needs from the app, read at the time
/// of use so Settings changes apply without restarting (except the interval,
/// which the app applies by restarting the glance).
public struct UsageRingsConfiguration: Sendable {
    public var intervalMinutes: @Sendable () -> Int
    public var nudgesEnabled: @Sendable () -> Bool
    public var claudePath: @Sendable () -> String?
    /// Called when the report spent tokens (FR-015c): the app turns the
    /// glance off in Settings.
    public var onSelfDisable: @Sendable () -> Void
    public var loadLedger: @Sendable () -> NudgeLedger
    public var saveLedger: @Sendable (NudgeLedger) -> Void
    public var activity: ActivityProviding?

    public init(
        intervalMinutes: @escaping @Sendable () -> Int = { RefreshPolicy.defaultMinutes },
        nudgesEnabled: @escaping @Sendable () -> Bool = { true },
        claudePath: @escaping @Sendable () -> String? = { nil },
        onSelfDisable: @escaping @Sendable () -> Void = {},
        loadLedger: @escaping @Sendable () -> NudgeLedger = { NudgeLedger() },
        saveLedger: @escaping @Sendable (NudgeLedger) -> Void = { _ in },
        activity: ActivityProviding? = nil
    ) {
        self.intervalMinutes = intervalMinutes
        self.nudgesEnabled = nudgesEnabled
        self.claudePath = claudePath
        self.onSelfDisable = onSelfDisable
        self.loadLedger = loadLedger
        self.saveLedger = saveLedger
        self.activity = activity
    }

    /// Ledger persisted in `UserDefaults` (aggregates only, FR-032).
    public static func userDefaultsLedger(_ defaults: UserDefaults = .standard, key: String = "glance.usage.nudgeLedger")
        -> (load: @Sendable () -> NudgeLedger, save: @Sendable (NudgeLedger) -> Void)
    {
        // UserDefaults is thread-safe; the box only satisfies Sendable checking.
        let d = UncheckedDefaults(defaults)
        return (
            { d.value.data(forKey: key).flatMap { try? JSONDecoder().decode(NudgeLedger.self, from: $0) } ?? NudgeLedger() },
            { ledger in if let data = try? JSONEncoder().encode(ledger) { d.value.set(data, forKey: key) } }
        )
    }
}

private struct UncheckedDefaults: @unchecked Sendable {
    let value: UserDefaults
    init(_ value: UserDefaults) { self.value = value }
}

/// Usage Rings event source (contracts event-source E-1…E-7, glance S-1…S-6).
///
/// Each scheduler fire runs the Claude Code usage report once and turns the
/// result into a `UsageRingsState`. User-fixable problems stop automatic
/// refreshes until the requirements check passes or a manual refresh
/// succeeds (FR-019, FR-039).
public final class UsageRingsEventSource: EventSource, @unchecked Sendable {
    public typealias State = UsageRingsState

    /// Expanding the island refreshes at most every 5 minutes (FR-005).
    public static let expandCooldown: TimeInterval = 5 * 60

    private let client: ClaudeUsageClient
    private let config: UsageRingsConfiguration
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var state: UsageRingsState
    private var continuations: [UUID: AsyncStream<UsageRingsState>.Continuation] = [:]
    private var ledger: NudgeLedger
    private var started = false
    private var tornDown = false
    private var scheduler: GlanceScheduler!

    public init(
        client: ClaudeUsageClient,
        configuration: UsageRingsConfiguration,
        timer: GlanceTimer = DispatchGlanceTimer(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.config = configuration
        self.now = now
        let policy = RefreshPolicy(minutes: configuration.intervalMinutes(), expandCooldown: Self.expandCooldown)
        self.state = UsageRingsState(phase: .loading, interval: policy.effectiveInterval)
        self.ledger = configuration.loadLedger()
        self.scheduler = GlanceScheduler(policy: policy, timer: timer, now: now) { [weak self] in
            await self?.fetch() ?? .stop
        }
    }

    // MARK: EventSource

    public func stream() -> AsyncStream<UsageRingsState> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            if tornDown {
                lock.unlock()
                continuation.finish()
                return
            }
            continuations[id] = continuation
            let current = state
            let shouldStart = !started
            started = true
            lock.unlock()

            continuation.yield(current) // E-1
            continuation.onTermination = { [weak self] _ in
                self?.lock.lock()
                self?.continuations[id] = nil
                self?.lock.unlock()
            }
            if shouldStart {
                let activity = config.activity
                Task { await self.scheduler.start(activity: activity) }
            }
        }
    }

    /// E-5: idempotent. Stops the scheduler (and any running report) and
    /// finishes every stream.
    public func tearDown() {
        lock.lock()
        guard !tornDown else { lock.unlock(); return }
        tornDown = true
        let conts = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        let s = scheduler!
        Task { await s.stop() }
        conts.forEach { $0.finish() }
    }

    // MARK: Triggers (from the views)

    /// ⟳ button (FR-007: at most once per 60 s).
    @discardableResult
    public func refreshNow() async -> Bool { await scheduler.requestManual() }

    /// The island was expanded (at most once per 5 min).
    public func refreshOnExpand() async { await scheduler.requestOnExpand() }

    /// The requirements check passed again after a block (FR-039).
    public func resumeAfterFix() async {
        update { $0.phase = $0.snapshot == nil ? .loading : .ready }
        await scheduler.resume()
    }

    public var currentState: UsageRingsState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    // MARK: Fetch

    func fetch() async -> FetchOutcome {
        let result = await client.fetch()
        let t = now()
        switch result {
        case var .success(.ok(snapshot)):
            snapshot.claudeVersion = currentState.snapshot?.claudeVersion
            let nudge = nextNudge(for: snapshot)
            update {
                $0.phase = .ready
                $0.snapshot = snapshot
                $0.lastSuccess = t
                if let nudge {
                    $0.nudge = nudge
                    $0.pendingToast = GlanceToastRequest(isAlert: true)
                }
            }
            return .success()

        case .success(.signedOut):
            update { $0.phase = .blocked(.signInClaude) }
            return .stop

        case .success(.noPlan):
            update { $0.phase = .blocked(.noPlanUsage) }
            return .stop

        case .success(.unrecognised):
            let version = await client.version()
            update { $0.phase = .blocked(.usageFormatUnrecognised(claudeVersion: version)) }
            return .stop

        case .failure(.toolMissing):
            update { $0.phase = .blocked(.toolMissing(.claude)) }
            return .stop

        case .failure(.spentTokens):
            update { $0.phase = .blocked(.disabledForSafety) }
            config.onSelfDisable()
            return .stop

        case .failure:
            // Transient (timeout, crash, bad output): keep the last data;
            // it turns stale after two intervals (FR-008).
            update { s in
                if let last = s.lastSuccess, t.timeIntervalSince(last) >= 2 * s.interval {
                    s.phase = .stale(since: last)
                }
            }
            return .failure()
        }
    }

    /// The most severe new threshold crossing, if nudges are on (FR-018).
    private func nextNudge(for snapshot: UsageSnapshot) -> UsageNudge? {
        guard config.nudgesEnabled() else { return nil }
        lock.lock()
        let fresh = ledger.nudges(for: snapshot)
        let copy = ledger
        lock.unlock()
        guard !fresh.isEmpty else { return nil }
        config.saveLedger(copy)
        return fresh.max { a, b in
            a.threshold != b.threshold ? a.threshold < b.threshold : (a.window.usedPercent ?? 0) < (b.window.usedPercent ?? 0)
        }
    }

    private func update(_ change: (inout UsageRingsState) -> Void) {
        lock.lock()
        change(&state)
        let s = state
        // A toast request is delivered with exactly one emission.
        state.pendingToast = nil
        let conts = Array(continuations.values)
        lock.unlock()
        conts.forEach { $0.yield(s) }
    }
}
