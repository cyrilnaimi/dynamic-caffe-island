import Foundation
import GlanceKit
import ProfileKit

/// What the GitHub Inbox source needs from the app.
public struct GitHubInboxConfiguration: Sendable {
    public var intervalMinutes: @Sendable () -> Int
    public var participatingOnly: @Sendable () -> Bool
    public var showWhenEmpty: @Sendable () -> Bool
    public var ghPath: @Sendable () -> String?
    public var activity: ActivityProviding?
    public var network: NetworkGating?

    public init(
        intervalMinutes: @escaping @Sendable () -> Int = { RefreshPolicy.defaultMinutes },
        participatingOnly: @escaping @Sendable () -> Bool = { false },
        showWhenEmpty: @escaping @Sendable () -> Bool = { false },
        ghPath: @escaping @Sendable () -> String? = { nil },
        activity: ActivityProviding? = nil,
        network: NetworkGating? = nil
    ) {
        self.intervalMinutes = intervalMinutes
        self.participatingOnly = participatingOnly
        self.showWhenEmpty = showWhenEmpty
        self.ghPath = ghPath
        self.activity = activity
        self.network = network
    }
}

/// GitHub Inbox event source (T054; contracts E-1…E-7, S-1…S-6).
///
/// Each fire: token from the GitHub CLI → one conditional GET (≤ 2 pages)
/// → counts by type → new-arrival detection. The first success after
/// start, wake or reconnect is a baseline and never announces (FR-025).
public final class InboxEventSource: EventSource, @unchecked Sendable {
    public typealias State = InboxState

    private let gh: GHCLI
    private let client: NotificationsClient
    private let config: GitHubInboxConfiguration
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var state: InboxState
    private var continuations: [UUID: AsyncStream<InboxState>.Continuation] = [:]
    private var cache = ConditionalCache()
    private var knownThreads: Set<String>?
    private var started = false
    private var tornDown = false
    private var wakeToken: ObservationToken?
    private var scheduler: GlanceScheduler!

    public init(
        gh: GHCLI,
        client: NotificationsClient,
        configuration: GitHubInboxConfiguration,
        timer: GlanceTimer = DispatchGlanceTimer(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.gh = gh
        self.client = client
        self.config = configuration
        self.now = now
        let policy = RefreshPolicy(minutes: configuration.intervalMinutes())
        self.state = InboxState(phase: .loading, interval: policy.effectiveInterval, showWhenEmpty: configuration.showWhenEmpty())
        self.scheduler = GlanceScheduler(policy: policy, timer: timer, now: now) { [weak self] in
            await self?.fetch() ?? .stop
        }
    }

    // MARK: EventSource

    public func stream() -> AsyncStream<InboxState> {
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
            if shouldStart { start() }
        }
    }

    private func start() {
        // After a wake / unlock, the next success is a new baseline: what
        // arrived while the Mac slept isn't "new" to announce (FR-025).
        if let activity = config.activity {
            let token = activity.observe { [weak self] s in
                guard !s.isPaused else { return }
                self?.resetBaseline()
            }
            lock.lock(); wakeToken = token; lock.unlock()
        }
        let activity = config.activity, network = config.network
        Task { await self.scheduler.start(activity: activity, network: network) }
    }

    /// E-5: idempotent; stops requests and finishes every stream.
    public func tearDown() {
        lock.lock()
        guard !tornDown else { lock.unlock(); return }
        tornDown = true
        let conts = Array(continuations.values)
        continuations.removeAll()
        wakeToken?.cancel()
        wakeToken = nil
        cache = ConditionalCache()
        knownThreads = nil
        lock.unlock()
        let s = scheduler!
        Task { await s.stop() }
        conts.forEach { $0.finish() }
    }

    // MARK: Triggers

    @discardableResult
    public func refreshNow() async -> Bool { await scheduler.requestManual() }

    public func resumeAfterFix() async {
        resetBaseline()
        update { $0.phase = $0.snapshot == nil ? .loading : .ready }
        await scheduler.resume()
    }

    public var currentState: InboxState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    func resetBaseline() {
        lock.lock()
        knownThreads = nil
        lock.unlock()
    }

    // MARK: Fetch

    func fetch() async -> FetchOutcome {
        let token: GitHubToken
        switch await gh.token() {
        case let .success(t):
            token = t
        case .failure(.toolMissing):
            update { $0.phase = .blocked(.toolMissing(.gh)) }
            return .stop
        case .failure(.notSignedIn):
            update { $0.phase = .blocked(.reconnectGitHub) }
            return .stop
        case .failure(.failed):
            return transientFailure()
        }

        let currentCache = readCache()
        let result = await client.fetch(token: token, cache: currentCache, participatingOnly: config.participatingOnly())
        let t = now()

        switch result {
        case let .fetched(items, truncated, newCache):
            let snapshot = InboxClassifier.classify(items, truncated: truncated, observedAt: t)
            let arrival = record(snapshot, cache: newCache)
            update {
                $0.phase = .ready
                $0.snapshot = snapshot
                $0.lastSuccess = t
                $0.showWhenEmpty = config.showWhenEmpty()
                if let arrival {
                    $0.arrival = arrival
                    $0.arrivalID = UUID()
                    $0.pendingToast = GlanceToastRequest(isAlert: true)
                }
            }
            return .success(serverMinimum: newCache.pollInterval)

        case let .notModified(newCache):
            // A 304 confirms the known set; a pending baseline stays pending
            // until real data, which is harmless: nothing is new.
            storeCache(newCache)
            update {
                $0.phase = $0.snapshot == nil ? .loading : .ready
                $0.lastSuccess = t
                $0.showWhenEmpty = config.showWhenEmpty()
            }
            return .success(serverMinimum: newCache.pollInterval)

        case .unauthorized:
            update { $0.phase = .blocked(.reconnectGitHub) }
            return .stop

        case let .rateLimited(until):
            _ = transientFailure()
            return .failure(retryAfter: until)

        case .failed:
            return transientFailure()
        }
    }

    // Synchronous critical sections (NSLock must not span an await).

    private func readCache() -> ConditionalCache {
        lock.lock(); defer { lock.unlock() }
        return cache
    }

    private func storeCache(_ c: ConditionalCache) {
        lock.lock(); defer { lock.unlock() }
        cache = c
    }

    /// Stores the new cache and thread set; returns the arrival, if any.
    private func record(_ snapshot: InboxSnapshot, cache newCache: ConditionalCache) -> ArrivalEvent? {
        lock.lock(); defer { lock.unlock() }
        cache = newCache
        let arrival = ArrivalDetector.diff(previous: knownThreads, current: snapshot)
        knownThreads = snapshot.threadIDs
        return arrival
    }

    private func transientFailure() -> FetchOutcome {
        let t = now()
        update { s in
            if let last = s.lastSuccess, t.timeIntervalSince(last) >= 2 * s.interval {
                s.phase = .stale(since: last)
            }
        }
        return .failure()
    }

    private func update(_ change: (inout InboxState) -> Void) {
        lock.lock()
        change(&state)
        let s = state
        // Arrival and toast are delivered with exactly one emission.
        state.pendingToast = nil
        state.arrival = nil
        let conts = Array(continuations.values)
        lock.unlock()
        conts.forEach { $0.yield(s) }
    }
}
