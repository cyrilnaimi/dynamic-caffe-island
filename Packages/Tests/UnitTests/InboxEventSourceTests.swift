import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit
import ProfileKit

/// T054 behaviour: baseline, one arrival per change, blocked states,
/// rate limits, wake → new baseline, visibility rules, GL-1.
final class InboxEventSourceTests: XCTestCase {
    typealias Stub = NotificationsClientTests.Stub

    final class GHRunner: ProcessRunning, @unchecked Sendable {
        var signedIn = true
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            signedIn ? ProcessResult(exitStatus: 0, stdout: Data("gho_x\n".utf8)) : ProcessResult(exitStatus: 1, stdout: Data())
        }
    }

    final class NoTimer: GlanceTimer, @unchecked Sendable {
        func schedule(after: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void) {}
        func cancel() {}
    }

    final class Activity: ActivityProviding, @unchecked Sendable {
        var handlers: [@Sendable (ActivityState) -> Void] = []
        var current = ActivityState()
        func observe(_ handler: @escaping @Sendable (ActivityState) -> Void) -> ObservationToken {
            handlers.append(handler)
            return ObservationToken {}
        }
        func wake() { handlers.forEach { $0(ActivityState(isPaused: false)) } }
    }

    private let runner = GHRunner()

    private func source(installed: Bool = true, showWhenEmpty: Bool = false, activity: Activity? = nil) -> InboxEventSource {
        let gh = GHCLI(
            runner: runner,
            locator: ToolLocator(home: "/u", isExecutable: { installed && $0 == "/usr/local/bin/gh" }, shellProbe: { _ in nil }),
            home: "/u"
        )
        let client = NotificationsClient(session: NotificationsClient.makeSession { $0.protocolClasses = [Stub.self] })
        let config = GitHubInboxConfiguration(showWhenEmpty: { showWhenEmpty }, activity: activity)
        return InboxEventSource(gh: gh, client: client, configuration: config, timer: NoTimer())
    }

    private func body(_ items: [(String, String, String)]) -> Stub.Canned {
        let json = items.map { #"{"id":"\#($0.0)","unread":true,"reason":"\#($0.2)","subject":{"title":"t","type":"\#($0.1)"}}"# }
        return Stub.Canned(status: 200, headers: ["ETag": "\"e\(items.count)\"", "X-Poll-Interval": "60"], body: Data("[\(json.joined(separator: ","))]".utf8))
    }

    override func setUp() {
        Stub.queue = []
        Stub.requests = []
    }

    func testBaselineThenOneArrival() async throws {
        let s = source()
        var it = s.stream().makeAsyncIterator()
        _ = await it.next()

        Stub.queue = [body([("1", "Issue", "subscribed")])]
        let first = await s.fetch()
        XCTAssertEqual(first, .success(serverMinimum: 60))
        let baseline = await it.next()
        XCTAssertNil(baseline?.arrival, "first success is a baseline")
        XCTAssertNil(baseline?.pendingToast)
        XCTAssertEqual(baseline?.snapshot?.unreadTotal, 1)

        Stub.queue = [body([("1", "Issue", "subscribed"), ("2", "PullRequest", "review_requested"), ("3", "Issue", "mention")])]
        _ = await s.fetch()
        let arrived = await it.next()
        XCTAssertEqual(arrived?.arrival?.newCount, 2)
        XCTAssertEqual(arrived?.arrival?.includesNeedYou, true)
        XCTAssertNotNil(arrived?.pendingToast)
        XCTAssertNotNil(arrived?.arrivalID)
        XCTAssertTrue(arrived?.isNoteworthy ?? false)

        Stub.queue = [Stub.Canned(status: 304, headers: ["X-Poll-Interval": "60"], body: Data())]
        _ = await s.fetch()
        let unchanged = await it.next()
        XCTAssertNil(unchanged?.arrival, "delivered once")
        XCTAssertNil(unchanged?.pendingToast)
        XCTAssertEqual(unchanged?.snapshot?.unreadTotal, 3)
        XCTAssertEqual(Stub.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"e3\"")
        s.tearDown()
    }

    func testWakeStartsANewBaseline() async throws {
        let activity = Activity()
        let s = source(activity: activity)
        _ = s.stream() // starts observation
        try await Task.sleep(nanoseconds: 50_000_000)
        Stub.queue = [body([("1", "Issue", "subscribed")])]
        _ = await s.fetch()
        activity.wake()
        Stub.queue = [body([("1", "Issue", "subscribed"), ("2", "Issue", "mention")])]
        _ = await s.fetch()
        XCTAssertNil(s.currentState.arrival, "arrived while asleep → not announced")
        s.tearDown()
    }

    func testSignedOutAndMissingAndUnauthorizedStop() async throws {
        runner.signedIn = false
        let signedOut = source()
        let o1 = await signedOut.fetch()
        XCTAssertEqual(o1, .stop)
        XCTAssertEqual(signedOut.currentState.phase, .blocked(.reconnectGitHub))

        let missing = source(installed: false)
        _ = await missing.fetch()
        XCTAssertEqual(missing.currentState.phase, .blocked(.toolMissing(.gh)))

        runner.signedIn = true
        let revoked = source()
        Stub.queue = [try NotificationsClientTests.canned("401.http")]
        let o3 = await revoked.fetch()
        XCTAssertEqual(o3, .stop)
        XCTAssertEqual(revoked.currentState.phase, .blocked(.reconnectGitHub))
        XCTAssertFalse(revoked.currentState.isVisibleCompact)
    }

    func testRateLimitWaitsForReset() async throws {
        let s = source()
        Stub.queue = [try NotificationsClientTests.canned("403-ratelimit.http")]
        let outcome = await s.fetch()
        XCTAssertEqual(outcome, .failure(retryAfter: Date(timeIntervalSince1970: 1_796_557_675)))
    }

    func testEmptyInboxVisibility() async throws {
        let hidden = source(showWhenEmpty: false)
        Stub.queue = [try NotificationsClientTests.canned("empty-200.http")]
        _ = await hidden.fetch()
        XCTAssertEqual(hidden.currentState.phase, .ready)
        XCTAssertFalse(hidden.currentState.isVisibleCompact, "0 unread → hidden by default")

        let shown = source(showWhenEmpty: true)
        Stub.queue = [try NotificationsClientTests.canned("empty-200.http")]
        _ = await shown.fetch()
        XCTAssertTrue(shown.currentState.isVisibleCompact)
        XCTAssertFalse(shown.currentState.isNoteworthy)
    }

    func testProfileHonoursGL1() {
        let p = GitHubInboxProfile()
        XCTAssertTrue(GitHubInboxProfile.capabilities.contains(.glance))
        XCTAssertFalse(GitHubInboxProfile.capabilities.contains(.halfPillRenderer))
        let state = AnyProfileState.wrap(InboxState(phase: .loading))
        XCTAssertNotNil(p.makeGlanceView(state: state))
        XCTAssertNotNil(p.makeGlanceExpandedView(state: state))
        XCTAssertNil(p.makeGlanceToastView(state: state))
    }
}
