import XCTest
@testable import BuiltInProfiles

/// T045 (classification) and T046 (arrival detection).
final class InboxClassifierTests: XCTestCase {
    static func mixed() throws -> [NotificationDTO] {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/github/mixed-unread.json"))
        return try JSONDecoder().decode([NotificationDTO].self, from: Data(contentsOf: url))
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testMixedFixtureRows() throws {
        let s = InboxClassifier.classify(try Self.mixed(), truncated: false, observedAt: now)
        XCTAssertEqual(s.unreadTotal, 8, "the read issue is ignored")
        XCTAssertEqual(s.count(.pullRequests), 2)
        XCTAssertEqual(s.count(.issues), 2)
        XCTAssertEqual(s.count(.checks), 2)
        XCTAssertEqual(s.checksFailed, 1)
        XCTAssertEqual(s.count(.discussions), 0)
        XCTAssertEqual(s.count(.releases), 1)
        XCTAssertEqual(s.count(.other), 1)
        XCTAssertEqual(s.needYou, 2, "review_requested + mention (the assigned one is read)")
        XCTAssertEqual(s.visibleRows, [.pullRequests, .issues, .checks, .releases, .other])
        XCTAssertEqual(s.displayCount, "8")
    }

    func testNoTitlesOrReposRetained() throws {
        let s = InboxClassifier.classify(try Self.mixed(), truncated: false, observedAt: now)
        let dump = String(describing: s)
        for word in ["Add feature", "Crash on launch", "example/repo", "workflow run failed"] {
            XCTAssertFalse(dump.contains(word), "snapshot must not keep \(word)")
        }
    }

    func testCountDisplay() {
        XCTAssertEqual(InboxSnapshot.display(7), "7")
        XCTAssertEqual(InboxSnapshot.display(99), "99")
        XCTAssertEqual(InboxSnapshot.display(100), "99+")
        XCTAssertEqual(InboxSnapshot.display(100, truncated: true), "99+")
    }

    func testCIActivityWithUnknownTypeIsAChecksRow() {
        let dto = NotificationDTO(id: "1", unread: true, reason: "ci_activity", type: "SomethingNew", title: "Run failed")
        XCTAssertEqual(InboxClassifier.row(for: dto), .checks)
    }

    func testDuplicatesAcrossPagesCountOnce() {
        let a = NotificationDTO(id: "1", unread: true, reason: "mention", type: "Issue", title: "x")
        let s = InboxClassifier.classify([a, a], truncated: false, observedAt: now)
        XCTAssertEqual(s.unreadTotal, 1)
        XCTAssertEqual(s.needYou, 1)
    }

    // MARK: T046 arrivals

    private func snap(_ items: [(String, String, String)]) -> InboxSnapshot {
        InboxClassifier.classify(
            items.map { NotificationDTO(id: $0.0, unread: true, reason: $0.2, type: $0.1, title: "t") },
            truncated: false, observedAt: now
        )
    }

    func testBaselineNeverAnnounces() {
        XCTAssertNil(ArrivalDetector.diff(previous: nil, current: snap([("1", "Issue", "mention")])))
    }

    func testNewIdsAnnouncedWithTopRows() {
        let before = snap([("1", "Issue", "subscribed")])
        let after = snap([
            ("1", "Issue", "subscribed"),
            ("2", "PullRequest", "review_requested"),
            ("3", "PullRequest", "subscribed"),
            ("4", "Issue", "mention"),
            ("5", "Release", "subscribed"),
            ("6", "Discussion", "subscribed"),
        ])
        let e = ArrivalDetector.diff(previous: before.threadIDs, current: after)
        XCTAssertEqual(e?.newCount, 5)
        XCTAssertEqual(e?.topRows.map(\.row), [.pullRequests, .issues, .discussions], "count desc, then display order")
        XCTAssertEqual(e?.topRows.first?.count, 2)
        XCTAssertEqual(e?.includesNeedYou, true)
    }

    func testNothingNewOrRemovedOnlyIsSilent() {
        let a = snap([("1", "Issue", "mention"), ("2", "Issue", "mention")])
        let b = snap([("1", "Issue", "mention")])
        XCTAssertNil(ArrivalDetector.diff(previous: a.threadIDs, current: a))
        XCTAssertNil(ArrivalDetector.diff(previous: a.threadIDs, current: b))
    }

    func testReactivatedThreadCountsAsNew() {
        // Thread 1 was read (gone from the unread set), then got new activity.
        let read = snap([])
        let reactivated = snap([("1", "Issue", "subscribed")])
        XCTAssertEqual(ArrivalDetector.diff(previous: read.threadIDs, current: reactivated)?.newCount, 1)
    }

    func testBurstIsOneEvent() {
        let many = snap((0..<40).map { ("\($0)", "Issue", "subscribed") })
        let e = ArrivalDetector.diff(previous: [], current: many)
        XCTAssertEqual(e?.newCount, 40)
        XCTAssertEqual(e?.topRows.count, 1)
    }
}
