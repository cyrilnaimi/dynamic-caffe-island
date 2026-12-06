import XCTest
@testable import BuiltInProfiles

/// T030: one 80 % and one 100 % nudge per window per reset period (FR-018).
final class NudgeLedgerTests: XCTestCase {
    private let reset1 = Date(timeIntervalSince1970: 2_000_000_000)
    private let reset2 = Date(timeIntervalSince1970: 2_000_018_000)

    private func snap(session: Int, reset: Date, week: Int = 10) -> UsageSnapshot {
        UsageSnapshot(
            session: UsageWindow(kind: .session, usedPercent: session, resetsAt: reset),
            weekAll: UsageWindow(kind: .weekAll, usedPercent: week, resetsAt: reset2),
            weekModel: nil,
            observedAt: Date()
        )
    }

    func testWarningOnceThenReachedOnce() {
        var ledger = NudgeLedger()
        XCTAssertEqual(ledger.nudges(for: snap(session: 79, reset: reset1)), [])
        XCTAssertEqual(ledger.nudges(for: snap(session: 81, reset: reset1)).map(\.threshold), [.warning])
        XCTAssertEqual(ledger.nudges(for: snap(session: 90, reset: reset1)), [], "not again in the same period")
        XCTAssertEqual(ledger.nudges(for: snap(session: 100, reset: reset1)).map(\.threshold), [.reached])
        XCTAssertEqual(ledger.nudges(for: snap(session: 100, reset: reset1)), [])
    }

    func testJumpStraightToReachedFiresOnlyReached() {
        var ledger = NudgeLedger()
        XCTAssertEqual(ledger.nudges(for: snap(session: 100, reset: reset1)).map(\.threshold), [.reached])
        XCTAssertEqual(ledger.nudges(for: snap(session: 85, reset: reset1)), [], "warning is implied")
    }

    func testRearmsAfterReset() {
        var ledger = NudgeLedger()
        _ = ledger.nudges(for: snap(session: 85, reset: reset1))
        XCTAssertEqual(ledger.nudges(for: snap(session: 85, reset: reset2)).map(\.threshold), [.warning])
    }

    func testSurvivesRelaunchViaCodable() throws {
        var ledger = NudgeLedger()
        _ = ledger.nudges(for: snap(session: 85, reset: reset1))
        let data = try JSONEncoder().encode(ledger)
        var restored = try JSONDecoder().decode(NudgeLedger.self, from: data)
        XCTAssertEqual(restored.nudges(for: snap(session: 85, reset: reset1)), [], "same period after relaunch → no repeat")
    }

    func testIndependentWindows() {
        var ledger = NudgeLedger()
        let n = ledger.nudges(for: snap(session: 85, reset: reset1, week: 100))
        XCTAssertEqual(Set(n.map(\.window.kind)), [.session, .weekAll])
    }
}
