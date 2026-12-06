import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit

/// T070 / SC-010: five setup situations per glance; each names the right
/// problem and offers the right fix.
final class RequirementRowsTests: XCTestCase {
    typealias Stub = NotificationsClientTests.Stub

    /// Answers by first argument: canned output per command.
    final class Runner: ProcessRunning, @unchecked Sendable {
        var answers: [String: ProcessResult] = [:]
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            let key = request.arguments.prefix(2).joined(separator: " ")
            return answers[key] ?? answers[request.arguments.first ?? ""] ?? ProcessResult(exitStatus: 1, stdout: Data())
        }
    }

    private func ok(_ s: String) -> ProcessResult { ProcessResult(exitStatus: 0, stdout: Data(s.utf8)) }

    private func status(_ rows: [Requirement], _ id: RequirementID) -> RequirementStatus? {
        rows.first { $0.id == id }?.status
    }

    // MARK: Claude usage

    private func usageRows(installed: Bool = true, fixture: String? = nil, envelope: String? = nil) async throws -> [Requirement] {
        let runner = Runner()
        runner.answers["--version"] = ok("2.1.337 (Claude Code)")
        if let fixture {
            let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/claude-usage/\(fixture).json"))
            runner.answers["-p"] = ProcessResult(exitStatus: 0, stdout: try Data(contentsOf: url))
        }
        if let envelope { runner.answers["-p"] = ok(envelope) }
        let client = ClaudeUsageClient(
            runner: runner,
            locator: ToolLocator(home: "/u", isExecutable: { installed && $0 == "/u/.local/bin/claude" }, shellProbe: { _ in nil }),
            workingDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("glance-req"),
            home: "/u"
        )
        return await RequirementsChecker.run(UsageRequirements.probes(client: client))
    }

    func testUsageAllGood() async throws {
        let rows = try await usageRows(fixture: "2026-12-06-a")
        XCTAssertEqual(rows.map(\.id), [UsageRequirements.installed, UsageRequirements.subscription, UsageRequirements.reportReadable, UsageRequirements.testRead])
        XCTAssertTrue(rows.allMet, "\(rows)")
        XCTAssertEqual(status(rows, UsageRequirements.installed), .met(detail: "v2.1.337 · /u/.local/bin/claude"))
        XCTAssertEqual(status(rows, UsageRequirements.testRead), .met(detail: "2 % · 23 % · 18 %"))
        XCTAssertEqual(status(rows, UsageRequirements.reportReadable), .met(detail: "Session · Week · Week (Fable)"))
    }

    func testUsageToolMissing() async throws {
        let rows = try await usageRows(installed: false)
        XCTAssertEqual(status(rows, UsageRequirements.installed), .blocking(detail: "Claude Code not found", fix: .openURL(UsageRequirements.installPage)))
        XCTAssertTrue(rows.hasBlocking)
    }

    func testUsageSignedOut() async throws {
        let rows = try await usageRows(fixture: "signed-out")
        XCTAssertEqual(status(rows, UsageRequirements.subscription), .blocking(detail: "Signed out: run claude and sign in", fix: .copyCommand("claude")))
    }

    func testUsageAPIKeyHasNoPlan() async throws {
        let rows = try await usageRows(fixture: "api-key")
        guard case .blocking(let detail, nil)? = status(rows, UsageRequirements.subscription) else { return XCTFail("\(rows)") }
        XCTAssertTrue(detail.contains("API-key"))
    }

    func testUsageUnreadableReport() async throws {
        let rows = try await usageRows(fixture: "garbage")
        guard case .blocking(let detail, .recheck?)? = status(rows, UsageRequirements.reportReadable) else { return XCTFail("\(rows)") }
        XCTAssertTrue(detail.contains("2.1.337"), "shows the Claude Code version")
    }

    // MARK: GitHub notifications

    override func setUp() {
        Stub.queue = []
        Stub.requests = []
    }

    private func inboxRows(installed: Bool = true, signedIn: Bool = true, scopes: String = "gist, read:org, repo", read: Stub.Canned? = nil) async -> [Requirement] {
        let runner = Runner()
        runner.answers["--version"] = ok("gh version 2.83.2 (2025-12-10)")
        if signedIn {
            runner.answers["auth token"] = ok("gho_x\n")
            runner.answers["auth status"] = ok(#"{"hosts":{"github.com":[{"state":"success","active":true,"login":"octocat","scopes":"\#(scopes)"}]}}"#)
        } else {
            runner.answers["auth status"] = ProcessResult(exitStatus: 1, stdout: Data("You are not logged into any GitHub hosts.".utf8))
        }
        if let read { Stub.queue = [read] }
        let gh = GHCLI(
            runner: runner,
            locator: ToolLocator(home: "/u", isExecutable: { installed && $0 == "/usr/local/bin/gh" }, shellProbe: { _ in nil }),
            home: "/u"
        )
        let client = NotificationsClient(session: NotificationsClient.makeSession { $0.protocolClasses = [Stub.self] })
        return await RequirementsChecker.run(InboxRequirements.probes(gh: gh, client: client))
    }

    func testInboxAllGood() async throws {
        let rows = await inboxRows(read: try NotificationsClientTests.canned("empty-200.http"))
        XCTAssertEqual(rows.map(\.id), [InboxRequirements.installed, InboxRequirements.signedIn, InboxRequirements.scope, InboxRequirements.testRead])
        XCTAssertTrue(rows.allMet, "\(rows)")
        XCTAssertEqual(status(rows, InboxRequirements.installed), .met(detail: "gh 2.83.2 · /usr/local/bin/gh"))
        XCTAssertEqual(status(rows, InboxRequirements.signedIn), .met(detail: "@octocat"))
        XCTAssertEqual(status(rows, InboxRequirements.scope), .met(detail: "scope: repo"))
        XCTAssertEqual(status(rows, InboxRequirements.testRead), .met(detail: "OK · 0 unread"))
    }

    func testInboxToolMissing() async {
        let rows = await inboxRows(installed: false)
        XCTAssertEqual(status(rows, InboxRequirements.installed), .blocking(detail: "GitHub CLI (gh) not found", fix: .openURL(InboxRequirements.installPage)))
    }

    func testInboxSignedOut() async {
        let rows = await inboxRows(signedIn: false)
        XCTAssertEqual(status(rows, InboxRequirements.signedIn), .needsAction(detail: "Signed out: run gh auth login", fix: .copyCommand(InboxRequirements.loginCommand)))
    }

    func testInboxWrongScope() async {
        let rows = await inboxRows(scopes: "gist, read:org")
        XCTAssertEqual(status(rows, InboxRequirements.scope), .blocking(detail: "Needs the notifications or repo scope", fix: .copyCommand(InboxRequirements.scopeCommand)))
    }

    func testInboxRefusedTestRead() async throws {
        let rows = await inboxRows(read: try NotificationsClientTests.canned("401.http"))
        XCTAssertEqual(status(rows, InboxRequirements.testRead), .blocking(detail: "GitHub refused the sign-in", fix: .copyCommand(InboxRequirements.loginCommand)))
    }

    func testBlockToRowMapping() {
        XCTAssertEqual(InboxRequirements.row(for: .reconnectGitHub), InboxRequirements.signedIn)
        XCTAssertEqual(InboxRequirements.row(for: .toolMissing(.gh)), InboxRequirements.installed)
        XCTAssertEqual(UsageRequirements.row(for: .signInClaude), UsageRequirements.subscription)
        XCTAssertEqual(UsageRequirements.row(for: .usageFormatUnrecognised(claudeVersion: nil)), UsageRequirements.reportReadable)
        XCTAssertEqual(UsageRequirements.row(for: .disabledForSafety), UsageRequirements.testRead)
    }
}
