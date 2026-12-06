import XCTest
@testable import GlanceKit

/// T021: GlanceScheduler contract S-1…S-6 with a fake timer and clock.
final class GlanceSchedulerTests: XCTestCase {
    // MARK: Fakes

    final class FakeTimer: GlanceTimer, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var scheduled: [(delay: TimeInterval, leeway: TimeInterval)] = []
        private(set) var cancels = 0
        private(set) var armed = false

        func schedule(after delay: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void) {
            lock.lock(); defer { lock.unlock() }
            scheduled.append((delay, leeway))
            armed = true
        }

        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancels += 1
            armed = false
        }

        var last: (delay: TimeInterval, leeway: TimeInterval)? {
            lock.lock(); defer { lock.unlock() }
            return scheduled.last
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
    }

    actor Script {
        var outcomes: [FetchOutcome]
        private(set) var calls = 0
        var delayNanos: UInt64 = 0
        init(_ outcomes: [FetchOutcome]) { self.outcomes = outcomes }
        func next() async -> FetchOutcome {
            calls += 1
            if delayNanos > 0 { try? await Task.sleep(nanoseconds: delayNanos) }
            return outcomes.isEmpty ? .success() : outcomes.removeFirst()
        }
        func setDelay(_ n: UInt64) { delayNanos = n }
    }

    private func make(
        minutes: Int = 15,
        expandCooldown: TimeInterval? = nil,
        outcomes: [FetchOutcome] = [],
        jitter: TimeInterval = 12
    ) -> (GlanceScheduler, FakeTimer, Clock, Script) {
        let timer = FakeTimer(), clock = Clock(), script = Script(outcomes)
        let s = GlanceScheduler(
            policy: RefreshPolicy(minutes: minutes, expandCooldown: expandCooldown),
            timer: timer,
            now: { clock.now },
            jitter: { jitter },
            fetch: { await script.next() }
        )
        return (s, timer, clock, script)
    }

    // MARK: S-1 cadence and leeway

    func testFirstFireAfterInitialDelayThenInterval() async {
        let (s, timer, clock, script) = make()
        await s.start()
        XCTAssertEqual(timer.last?.delay, GlanceScheduler.initialDelay)
        clock.advance(5)
        await s.timerFired()
        let calls = await script.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(timer.last?.delay ?? -1, 900, accuracy: 0.001)
        XCTAssertEqual(timer.last?.leeway ?? -1, 90, accuracy: 0.001, "10 % leeway")
    }

    // MARK: S-2 pause / resume / catch-up

    func testNoFetchWhilePausedAndTimerCancelled() async {
        let (s, timer, clock, script) = make()
        await s.start()
        await s.activityChanged(ActivityState(isPaused: true))
        XCTAssertFalse(timer.armed)
        clock.advance(10_000)
        await s.timerFired() // a stray fire must not fetch
        let calls = await script.calls
        XCTAssertEqual(calls, 0)
    }

    func testSingleCatchUpAfterResumeWhenOverdue() async {
        let (s, timer, clock, _) = make(jitter: 17)
        await s.start()
        await s.timerFired()                       // success at t0
        await s.activityChanged(ActivityState(isPaused: true))
        clock.advance(3 * 3600)                    // long sleep
        await s.activityChanged(ActivityState(isPaused: false))
        XCTAssertEqual(timer.last?.delay, 17, "one catch-up after the jitter delay")
        // A second wake notification doesn't add another catch-up: the timer
        // is simply re-armed (one outstanding fire at a time).
        let count = timer.scheduled.count
        await s.activityChanged(ActivityState(isPaused: false))
        XCTAssertEqual(timer.scheduled.count, count, "not paused → no-op")
    }

    func testNoCatchUpWhenNotOverdue() async {
        let (s, timer, clock, _) = make()
        await s.start()
        await s.timerFired()
        await s.activityChanged(ActivityState(isPaused: true))
        clock.advance(120)                         // short lock
        await s.activityChanged(ActivityState(isPaused: false))
        XCTAssertEqual(timer.last?.delay ?? -1, 900 - 120, accuracy: 0.001, "normal cadence resumes")
    }

    func testNetworkGate() async {
        let (s, timer, clock, script) = make()
        await s.start()
        await s.networkChanged(false)
        XCTAssertFalse(timer.armed)
        clock.advance(2000)
        await s.timerFired()
        var calls = await script.calls
        XCTAssertEqual(calls, 0)
        await s.networkChanged(true)
        XCTAssertEqual(timer.last?.delay, 12, "first fetch ever is overdue → catch-up")
        await s.timerFired()
        calls = await script.calls
        XCTAssertEqual(calls, 1)
    }

    // MARK: S-3 backoff, server minimum, low power

    func testBackoffCappedAtOneHourAndResetOnSuccess() async {
        let (s, timer, clock, _) = make(outcomes: [.failure(), .failure(), .failure(), .success()])
        await s.start()
        await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 1800, accuracy: 0.001)
        clock.advance(1800); await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 3600, accuracy: 0.001)
        clock.advance(3600); await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 3600, accuracy: 0.001, "capped")
        clock.advance(3600); await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 900, accuracy: 0.001, "success resets")
        let failures = await s.bookkeeping.consecutiveFailures
        XCTAssertEqual(failures, 0)
    }

    func testRetryAfterIsHonoured() async {
        // The fake clock starts at 1_800_000_000; the server says "not before +2 h".
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000 + 7200)
        let (s, timer, _, _) = make(outcomes: [.failure(retryAfter: resetAt)])
        await s.start()
        await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 7200, accuracy: 0.001, "rate-limit reset beats the 30 min backoff")
    }

    func testServerMinimumOnlyLengthens() async {
        let (s, timer, _, _) = make(minutes: 5, outcomes: [.success(serverMinimum: 60), .success(serverMinimum: 600)])
        await s.start()
        await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 300, accuracy: 0.001, "60 s minimum < 5 min interval")
        await s.timerFired()
        XCTAssertEqual(timer.last?.delay ?? -1, 600, accuracy: 0.001)
    }

    func testLowPowerDoublesInterval() async {
        let (s, timer, _, _) = make()
        await s.start()
        await s.timerFired()
        await s.activityChanged(ActivityState(isPaused: false, isLowPower: true))
        XCTAssertEqual(timer.last?.delay ?? -1, 1800, accuracy: 0.001)
        let eff = await s.effectiveInterval
        XCTAssertEqual(eff, 1800)
    }

    // MARK: S-4 stop

    func testStopCancelsEverythingAndIsIdempotent() async {
        let (s, timer, _, script) = make()
        await s.start()
        await s.stop()
        await s.stop()
        XCTAssertFalse(timer.armed)
        await s.timerFired()
        let manual = await s.requestManual()
        XCTAssertFalse(manual)
        let calls = await script.calls
        XCTAssertEqual(calls, 0)
    }

    // MARK: S-5 manual / expand

    func testManualCooldown() async {
        let (s, _, clock, script) = make()
        await s.start()
        let first = await s.requestManual()
        XCTAssertTrue(first)
        try? await Task.sleep(nanoseconds: 50_000_000)
        clock.advance(30)
        let second = await s.requestManual()
        XCTAssertFalse(second, "within 60 s")
        clock.advance(31)
        let third = await s.requestManual()
        XCTAssertTrue(third)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let calls = await script.calls
        XCTAssertEqual(calls, 2)
    }

    func testManualMergesWithInFlightFetch() async {
        let (s, _, _, script) = make()
        await script.setDelay(200_000_000)
        await s.start()
        async let firing: Void = s.timerFired()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let accepted = await s.requestManual()
        XCTAssertTrue(accepted)
        await firing
        let calls = await script.calls
        XCTAssertEqual(calls, 1, "merged, not a second fetch")
    }

    func testExpandCooldown() async {
        let (s, _, clock, script) = make(expandCooldown: 300)
        await s.start()
        await s.timerFired()
        clock.advance(120)
        let early = await s.requestOnExpand()
        XCTAssertFalse(early)
        clock.advance(200)
        let ok = await s.requestOnExpand()
        XCTAssertTrue(ok)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let calls = await script.calls
        XCTAssertEqual(calls, 2)
        let (noExpand, _, _, _) = make(expandCooldown: nil)
        await noExpand.start()
        let refused = await noExpand.requestOnExpand()
        XCTAssertFalse(refused, "glances without an expand cooldown never refresh on expand")
    }

    // MARK: stop outcome, staleness

    func testStopOutcomeHaltsUntilResume() async {
        let (s, timer, _, script) = make(outcomes: [.stop])
        await s.start()
        await s.timerFired()
        XCTAssertFalse(timer.armed)
        await s.timerFired()
        var calls = await script.calls
        XCTAssertEqual(calls, 1)
        await s.resume()
        XCTAssertEqual(timer.last?.delay, GlanceScheduler.initialDelay)
        await s.timerFired()
        calls = await script.calls
        XCTAssertEqual(calls, 2)
    }

    func testStaleAfterTwoIntervals() async {
        let (s, _, clock, _) = make()
        await s.start()
        await s.timerFired()
        let fresh = await s.isStale(at: clock.now.addingTimeInterval(1799))
        let stale = await s.isStale(at: clock.now.addingTimeInterval(1800))
        XCTAssertFalse(fresh)
        XCTAssertTrue(stale)
    }

    func testSetIntervalReschedules() async {
        let (s, timer, _, _) = make()
        await s.start()
        await s.timerFired()
        await s.setInterval(minutes: 30)
        XCTAssertEqual(timer.last?.delay ?? -1, 1800, accuracy: 0.001)
    }
}
