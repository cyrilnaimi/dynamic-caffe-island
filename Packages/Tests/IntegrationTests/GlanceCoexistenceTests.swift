import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit
@testable import IslandCore
import ProfileKit

/// T067: Caffeine and glances together (US3, SC-004, SC-007).
final class GlanceCoexistenceTests: XCTestCase {
    private struct S: ProfileRuntimeState { let v: Int }

    private func caffeine(active: Bool, arrival: UInt64) -> Arbitrator.ProfileStateSnapshot {
        .init(
            profileID: CaffeineProfile.id,
            state: active ? .wrap(S(v: 1)) : .empty,
            priority: CaffeineProfile.priority,
            capabilities: CaffeineProfile.capabilities,
            isEnabled: true,
            tiebreakArrival: arrival
        )
    }

    private func glance(_ id: ProfileID, _ v: Int, noteworthy: Bool = false) -> Arbitrator.ProfileStateSnapshot {
        .init(
            profileID: id, state: .wrap(S(v: v)), priority: ProfilePriority(tier: 0),
            capabilities: [.glance, .userConfigurable], isEnabled: true, tiebreakArrival: 0,
            isNoteworthy: noteworthy
        )
    }

    /// SC-004: across a stream of glance updates (including the frames a
    /// toast would be shown on), the primary slot never leaves Caffeine.
    func testCaffeineKeepsThePrimarySlotThroughGlanceUpdates() {
        let session = ArbitratorSession()
        let start = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<200 {
            let out = session.tick(
                events: [
                    caffeine(active: true, arrival: UInt64(i)),
                    glance(UsageRingsProfile.id, i % 7, noteworthy: i % 5 == 0),
                    glance(GitHubInboxProfile.id, i % 3),
                ],
                preferences: .init(),
                now: start.addingTimeInterval(Double(i) * 0.05)
            )
            XCTAssertEqual(out.primary.profileID, CaffeineProfile.id, "tick \(i)")
            XCTAssertEqual(out.glances.map(\.profileID), [UsageRingsProfile.id, GitHubInboxProfile.id])
        }
    }

    /// FR-003a input: the noteworthy flag survives arbitration.
    func testNoteworthyFlagReachesTheIsland() {
        let out = Arbitrator.arbitrate(
            events: [caffeine(active: false, arrival: 0), glance(UsageRingsProfile.id, 1, noteworthy: true), glance(GitHubInboxProfile.id, 1)],
            preferences: .init()
        )
        XCTAssertTrue(out.primary.isEmpty)
        XCTAssertEqual(out.glances.filter(\.isNoteworthy).map(\.profileID), [UsageRingsProfile.id])
    }

    final class CountingTimer: GlanceTimer, @unchecked Sendable {
        private let lock = NSLock()
        private var _schedules = 0
        private var _cancels = 0
        var schedules: Int { lock.withLock { _schedules } }
        var cancels: Int { lock.withLock { _cancels } }
        func schedule(after: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void) {
            lock.withLock { _schedules += 1 }
        }
        func cancel() { lock.withLock { _cancels += 1 } }
    }

    /// SC-007 / FR-004: turning a glance off tears its source down: the
    /// timer is cancelled within a second and no fetch runs afterwards.
    func testDisablingAGlanceStopsItsScheduler() async throws {
        let timer = CountingTimer()
        let client = ClaudeUsageClient(
            locator: ToolLocator(home: "/nowhere", isExecutable: { _ in false }, shellProbe: { _ in nil }),
            workingDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("glance-coexist")
        )
        let source = UsageRingsEventSource(client: client, configuration: UsageRingsConfiguration(), timer: timer)
        var it = source.stream().makeAsyncIterator()
        _ = await it.next()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertGreaterThanOrEqual(timer.schedules, 1, "started: first fire armed")

        let schedulesBefore = timer.schedules
        source.tearDown()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThanOrEqual(timer.cancels, 1, "stopped within the second")
        XCTAssertEqual(timer.schedules, schedulesBefore, "nothing re-armed after tearDown")
        let next = await it.next()
        XCTAssertNil(next, "stream finished")
    }
}
