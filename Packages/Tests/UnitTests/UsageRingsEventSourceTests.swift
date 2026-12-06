import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit
import ProfileKit

/// T034 behaviour: E-1 first state, outcome → phase mapping, FR-015c
/// self-disable, one toast per crossing, and GL-1 for the profile.
final class UsageRingsEventSourceTests: XCTestCase {
    final class Runner: ProcessRunning, @unchecked Sendable {
        var data: Data
        init(_ data: Data) { self.data = data }
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            if request.arguments == ["--version"] { return ProcessResult(exitStatus: 0, stdout: Data("9.9.9 (Claude Code)".utf8)) }
            return ProcessResult(exitStatus: 0, stdout: data)
        }
    }

    final class NoTimer: GlanceTimer, @unchecked Sendable {
        func schedule(after: TimeInterval, leeway: TimeInterval, _ handler: @escaping @Sendable () -> Void) {}
        func cancel() {}
    }

    final class Flag: @unchecked Sendable { var value = false }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/claude-usage/\(name).json")))
    }

    private func source(_ fixtureName: String, nudges: Bool = true, disabled: Flag = Flag()) throws -> UsageRingsEventSource {
        let client = ClaudeUsageClient(
            runner: Runner(try fixture(fixtureName)),
            locator: ToolLocator(home: "/u", isExecutable: { $0 == "/u/.local/bin/claude" }, shellProbe: { _ in nil }),
            workingDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("glance-src-tests"),
            home: "/u",
            now: { UsageReportParserTests.observed },
            timeZone: UsageReportParserTests.zurich
        )
        let config = UsageRingsConfiguration(nudgesEnabled: { nudges }, onSelfDisable: { disabled.value = true })
        return UsageRingsEventSource(client: client, configuration: config, timer: NoTimer(), now: { UsageReportParserTests.observed })
    }

    func testFirstElementIsCurrentStateImmediately() async throws {
        let s = try source("2026-12-06-a")
        var it = s.stream().makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.phase, .loading)
        s.tearDown()
    }

    func testSuccessBecomesReady() async throws {
        let s = try source("2026-12-06-a")
        let outcome = await s.fetch()
        XCTAssertEqual(outcome, .success())
        XCTAssertEqual(s.currentState.phase, .ready)
        XCTAssertEqual(s.currentState.snapshot?.ringCount, 3)
        XCTAssertTrue(s.currentState.isVisibleCompact)
        XCTAssertFalse(s.currentState.isNoteworthy)
    }

    func testBlockedPhases() async throws {
        let signedOut = try source("signed-out")
        let o1 = await signedOut.fetch()
        XCTAssertEqual(o1, .stop)
        XCTAssertEqual(signedOut.currentState.phase, .blocked(.signInClaude))

        let apiKey = try source("api-key")
        _ = await apiKey.fetch()
        XCTAssertEqual(apiKey.currentState.phase, .blocked(.noPlanUsage))

        let garbage = try source("garbage")
        _ = await garbage.fetch()
        XCTAssertEqual(garbage.currentState.phase, .blocked(.usageFormatUnrecognised(claudeVersion: "9.9.9")))
        XCTAssertFalse(garbage.currentState.isVisibleCompact)
    }

    func testSpendingTokensSelfDisables() async throws {
        let flag = Flag()
        let s = try source("turn-spent", disabled: flag)
        let outcome = await s.fetch()
        XCTAssertEqual(outcome, .stop)
        XCTAssertEqual(s.currentState.phase, .blocked(.disabledForSafety))
        XCTAssertTrue(flag.value, "the app is told to switch the glance off")
    }

    func testNudgeToastDeliveredOnce() async throws {
        let s = try source("two-model-lines") // 80 % week, 100 % Fable
        var it = s.stream().makeAsyncIterator()
        _ = await it.next() // initial
        _ = await s.fetch()
        let withToast = await it.next()
        XCTAssertNotNil(withToast?.pendingToast)
        XCTAssertEqual(withToast?.pendingToast?.isAlert, true)
        XCTAssertEqual(withToast?.nudge?.threshold, .reached, "most severe crossing wins")
        XCTAssertTrue(withToast?.isNoteworthy ?? false)
        _ = await s.fetch()
        let again = await it.next()
        XCTAssertNil(again?.pendingToast, "same period: no second toast")
        s.tearDown()
    }

    func testNudgesOff() async throws {
        let s = try source("two-model-lines", nudges: false)
        _ = await s.fetch()
        XCTAssertNil(s.currentState.nudge)
    }

    func testTearDownFinishesStreamsAndIsIdempotent() async throws {
        let s = try source("2026-12-06-a")
        let stream = s.stream()
        s.tearDown()
        s.tearDown()
        var count = 0
        for await _ in stream { count += 1 }
        XCTAssertLessThanOrEqual(count, 1)
        var late = s.stream().makeAsyncIterator()
        let none = await late.next()
        XCTAssertNil(none, "E-5: stream after tearDown is finished")
    }

    // GL-1: a .glance profile returns non-nil compact and expanded views.
    func testProfileHonoursGL1() {
        let p = UsageRingsProfile()
        XCTAssertTrue(UsageRingsProfile.capabilities.contains(.glance))
        XCTAssertFalse(UsageRingsProfile.capabilities.contains(.halfPillRenderer))
        let state = AnyProfileState.wrap(UsageRingsState(phase: .loading))
        XCTAssertNotNil(p.makeGlanceView(state: state))
        XCTAssertNotNil(p.makeGlanceExpandedView(state: state))
        XCTAssertNil(p.makeGlanceToastView(state: state), "no nudge → no toast body")
    }
}
