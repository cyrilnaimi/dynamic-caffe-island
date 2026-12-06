import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit

/// T048: GHCLI invocations and parsing (contract github-notifications §1).
final class GHCLITests: XCTestCase {
    final class Runner: ProcessRunning, @unchecked Sendable {
        var requests: [ProcessRequest] = []
        var answer: (ProcessRequest) -> ProcessResult
        init(_ answer: @escaping (ProcessRequest) -> ProcessResult) { self.answer = answer }
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            requests.append(request)
            return answer(request)
        }
    }

    private func cli(_ runner: Runner, installed: Bool = true) -> GHCLI {
        GHCLI(
            runner: runner,
            locator: ToolLocator(home: "/u", isExecutable: { installed && $0 == "/usr/local/bin/gh" }, shellProbe: { _ in nil }),
            home: "/u"
        )
    }

    /// Shape of `gh auth status --json hosts`, captured on gh 2.83.2.
    static let statusJSON = #"{"hosts": {"github.com": [{"state": "success", "active": true, "host": "github.com", "login": "octocat", "tokenSource": "keyring", "scopes": "gist, read:org, repo, write:packages", "gitProtocol": "ssh"}]}}"#

    func testTokenInvocationAndRedaction() async {
        let runner = Runner { _ in ProcessResult(exitStatus: 0, stdout: Data("gho_secret123\n".utf8)) }
        let result = await cli(runner).token()
        guard case let .success(token) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(token.value, "gho_secret123")
        XCTAssertEqual(runner.requests.first?.arguments, ["auth", "token", "--hostname", "github.com"])
        XCTAssertEqual(runner.requests.first?.executable.path, "/usr/local/bin/gh")
        XCTAssertEqual(Set(runner.requests.first?.environment.keys ?? [:].keys), ["HOME", "USER", "PATH"])
        XCTAssertEqual(runner.requests.first?.timeout, 5)
        XCTAssertFalse("\(result)".contains("gho_secret123"), "never printed")
    }

    func testSignedOutAndMissing() async {
        let signedOut = Runner { _ in ProcessResult(exitStatus: 1, stdout: Data()) }
        let r1 = await cli(signedOut).token()
        XCTAssertEqual(r1.failureValue, .notSignedIn)
        let r2 = await cli(signedOut, installed: false).token()
        XCTAssertEqual(r2.failureValue, .toolMissing)
    }

    func testStatusParsing() async {
        let runner = Runner { _ in ProcessResult(exitStatus: 0, stdout: Data(Self.statusJSON.utf8)) }
        let result = await cli(runner).status()
        guard case let .success(status?) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(status.login, "octocat")
        XCTAssertEqual(status.scopes, ["gist", "read:org", "repo", "write:packages"])
        XCTAssertTrue(status.canReadNotifications)
        XCTAssertEqual(runner.requests.first?.arguments, ["auth", "status", "--hostname", "github.com", "--json", "hosts"])
    }

    func testScopeCheck() {
        XCTAssertTrue(GHStatus(login: "a", scopes: ["notifications"]).canReadNotifications)
        XCTAssertFalse(GHStatus(login: "a", scopes: ["gist", "read:org"]).canReadNotifications)
    }

    func testOldGHWithoutJSONFallsBackToNil() async {
        let runner = Runner { _ in ProcessResult(exitStatus: 1, stdout: Data("unknown flag: --json".utf8)) }
        let result = await cli(runner).status()
        guard case .success(nil) = result else { return XCTFail("\(result)") }
    }

    func testVersion() async {
        let runner = Runner { _ in ProcessResult(exitStatus: 0, stdout: Data("gh version 2.83.2 (2025-12-10)\nhttps://github.com/cli/cli/releases/tag/v2.83.2\n".utf8)) }
        let v = await cli(runner).version()
        XCTAssertEqual(v, "2.83.2")
    }
}

private extension Result {
    var failureValue: Failure? {
        if case let .failure(f) = self { return f }
        return nil
    }
}
