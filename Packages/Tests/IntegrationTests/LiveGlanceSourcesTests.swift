import XCTest
@testable import BuiltInProfiles
import GlanceKit

/// Opt-in checks against the real tools on the developer's Mac. Skipped
/// unless `GLANCE_LIVE=1`, so CI never runs them:
///
///     GLANCE_LIVE=1 swift test --filter LiveGlanceSourcesTests
///
/// The Claude check runs `claude -p /usage` exactly as the app does: a
/// local command, 0 tokens, $0.
final class LiveGlanceSourcesTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GLANCE_LIVE"] == "1", "set GLANCE_LIVE=1 to run")
    }

    func testRealClaudeUsageReport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-live-claude")
        let client = ClaudeUsageClient(workingDirectory: dir)
        let exe = await client.executable(allowShellProbe: true)
        try XCTSkipIf(exe == nil, "Claude Code not installed")
        let start = Date()
        let out = await client.fetch(allowShellProbe: true)
        let elapsed = Date().timeIntervalSince(start)
        guard case let .success(.ok(s)) = out else { return XCTFail("live report: \(out)") }
        XCTAssertNotNil(s.session?.usedPercent)
        XCTAssertNotNil(s.weekAll?.usedPercent)
        XCTAssertLessThan(elapsed, 15)
        print("LIVE usage: session \(s.session?.usedPercent ?? -1)% · week \(s.weekAll?.usedPercent ?? -1)% · model \(s.weekModel.map { "\($0.kind) \($0.usedPercent ?? -1)%" } ?? "none") · \(String(format: "%.2f", elapsed)) s")
    }

    /// Read-only: the GitHub CLI's token and one GET of unread notifications.
    func testRealGitHubNotifications() async throws {
        let gh = GHCLI()
        let exe = await gh.executable(allowShellProbe: true)
        try XCTSkipIf(exe == nil, "GitHub CLI not installed")
        let status = await gh.status(allowShellProbe: true)
        guard case let .success(st) = status else { return XCTFail("gh status: \(status)") }
        let token = await gh.token()
        guard case let .success(t) = token else { return XCTFail("gh token: \(token)") }
        let client = NotificationsClient()
        let first = await client.fetch(token: t, cache: ConditionalCache(), participatingOnly: false)
        guard case let .fetched(items, truncated, cache) = first else { return XCTFail("fetch: \(first)") }
        let snap = InboxClassifier.classify(items, truncated: truncated, observedAt: Date())
        let second = await client.fetch(token: t, cache: cache, participatingOnly: false)
        var secondKind = "\(second)"
        if case .notModified = second { secondKind = "304 Not Modified" } else if case .fetched = second { secondKind = "200 (changed)" }
        print("LIVE github: login \(st?.login ?? "?") · scopes ok \(st?.canReadNotifications ?? false) · unread \(snap.unreadTotal) · need you \(snap.needYou) · rows \(snap.visibleRows.map { "\($0.rawValue)=\(snap.count($0))" }) · poll \(cache.pollInterval ?? -1)s · repeat → \(secondKind)")
    }
}
