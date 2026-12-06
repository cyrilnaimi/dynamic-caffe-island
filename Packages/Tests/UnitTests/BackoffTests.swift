import XCTest
@testable import GlanceKit

final class BackoffTests: XCTestCase {
    func testNoFailureUsesInterval() {
        XCTAssertEqual(Backoff.delay(interval: 900, failures: 0), 900)
    }

    func testDoublesPerFailure() {
        XCTAssertEqual(Backoff.delay(interval: 300, failures: 1), 600)
        XCTAssertEqual(Backoff.delay(interval: 300, failures: 2), 1200)
        XCTAssertEqual(Backoff.delay(interval: 300, failures: 3), 2400)
    }

    func testCappedAtOneHour() {
        XCTAssertEqual(Backoff.delay(interval: 900, failures: 3), 3600)
        XCTAssertEqual(Backoff.delay(interval: 900, failures: 1_000), 3600)
    }

    func testNeverShorterThanInterval() {
        // FR-009: a failure must never make refreshes more frequent, even if
        // the interval itself is above the cap.
        XCTAssertEqual(Backoff.delay(interval: 7200, failures: 2), 7200)
    }

    func testRefreshPolicyEffectiveInterval() {
        var p = RefreshPolicy(minutes: 15)
        XCTAssertEqual(p.effectiveInterval, 900)
        p.serverMinimum = 60          // GitHub's 60 s minimum never lowers it
        XCTAssertEqual(p.effectiveInterval, 900)
        p.serverMinimum = 1800
        XCTAssertEqual(p.effectiveInterval, 1800)
        p.lowPowerMultiplier = 2
        XCTAssertEqual(p.effectiveInterval, 3600)
        XCTAssertEqual(RefreshPolicy(minutes: 7).interval, 900, "invalid minutes fall back to the default")
    }
}
