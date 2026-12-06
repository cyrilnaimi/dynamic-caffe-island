import XCTest
@testable import GlanceKit

/// T022: RequirementsChecker contract R-1 (order, concurrency, deadline).
final class RequirementsCheckerTests: XCTestCase {
    private func probe(_ id: RequirementID, after nanos: UInt64 = 0, _ status: RequirementStatus) -> RequirementProbe {
        RequirementProbe(id: id, title: id.rawValue) {
            if nanos > 0 { try? await Task.sleep(nanoseconds: nanos) }
            return status
        }
    }

    func testKeepsOrderAndStatuses() async {
        let rows = await RequirementsChecker.run([
            probe("a", after: 100_000_000, .met(detail: "A")),
            probe("b", .needsAction(detail: "B", fix: .copyCommand("gh auth login"))),
            probe("c", .blocking(detail: "C", fix: nil)),
        ])
        XCTAssertEqual(rows.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(rows[0].status, .met(detail: "A"))
        XCTAssertTrue(rows.hasBlocking)
        XCTAssertEqual(rows.firstNeedingAction?.id, "b")
        XCTAssertFalse(rows.allMet)
    }

    func testRunsConcurrently() async {
        let start = Date()
        _ = await RequirementsChecker.run((0..<4).map { probe(RequirementID(rawValue: "p\($0)"), after: 300_000_000, .met(detail: "")) })
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "four 300 ms probes run in parallel")
    }

    func testDeadlineTurnsSlowRowsIntoBlockingWithRecheck() async {
        let start = Date()
        let rows = await RequirementsChecker.run(
            [probe("fast", .met(detail: "ok")), probe("slow", after: 5_000_000_000, .met(detail: "late"))],
            deadline: 0.3,
            timedOutDetail: "Timed out"
        )
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "answer on time, slow probe not awaited")
        XCTAssertEqual(rows[0].status, .met(detail: "ok"))
        XCTAssertEqual(rows[1].status, .blocking(detail: "Timed out", fix: .recheck))
    }

    func testEmptyProbeListReturnsImmediately() async {
        let rows = await RequirementsChecker.run([])
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(rows.allMet)
    }
}
