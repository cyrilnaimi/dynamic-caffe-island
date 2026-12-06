import XCTest
@testable import BuiltInProfiles
@testable import GlanceKit

/// T029: ClaudeUsageClient invocation (contract §1) and envelope checks.
final class ClaudeUsageClientTests: XCTestCase {
    final class FakeRunner: ProcessRunning, @unchecked Sendable {
        var requests: [ProcessRequest] = []
        var result: ProcessResult
        init(_ result: ProcessResult) { self.result = result }
        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            requests.append(request)
            return result
        }
    }

    private let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glance-tests-\(UUID().uuidString)")

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func fixtureData(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/claude-usage/\(name).json"))
        return try Data(contentsOf: url)
    }

    private func client(_ runner: FakeRunner) -> ClaudeUsageClient {
        ClaudeUsageClient(
            runner: runner,
            locator: ToolLocator(home: "/Users/t", isExecutable: { $0 == "/Users/t/.local/bin/claude" }, shellProbe: { _ in nil }),
            workingDirectory: tmp,
            home: "/Users/t",
            now: { UsageReportParserTests.observed },
            timeZone: UsageReportParserTests.zurich
        )
    }

    func testExactInvocation() async throws {
        let runner = FakeRunner(ProcessResult(exitStatus: 0, stdout: try fixtureData("2026-12-06-a")))
        _ = await client(runner).fetch()
        let r = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(r.executable.path, "/Users/t/.local/bin/claude")
        XCTAssertEqual(r.arguments, ["-p", "/usage", "--output-format", "json", "--no-session-persistence",
                                     "--strict-mcp-config", "--setting-sources", "local"])
        XCTAssertEqual(Set(r.environment.keys), ["HOME", "USER", "PATH", "LANG", "LC_ALL"])
        XCTAssertEqual(r.environment["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(r.environment["LANG"], "en_US.UTF-8")
        XCTAssertEqual(r.currentDirectory, tmp)
        XCTAssertEqual(r.timeout, 15)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path, isDirectory: &isDir) && isDir.boolValue, "working dir created")
    }

    func testParsesCapturedReport() async throws {
        let runner = FakeRunner(ProcessResult(exitStatus: 0, stdout: try fixtureData("2026-12-06-a")))
        let out = await client(runner).fetch()
        guard case let .success(.ok(s)) = out else { return XCTFail("\(out)") }
        XCTAssertEqual(s.weekModel?.usedPercent, 18)
    }

    func testSpendingTokensDisables() async throws {
        let runner = FakeRunner(ProcessResult(exitStatus: 0, stdout: try fixtureData("turn-spent")))
        let out = await client(runner).fetch()
        XCTAssertEqual(out, .failure(.spentTokens(turns: 1, costUSD: 0.0021)))
    }

    func testEnvelopeFailures() async throws {
        let cases: [(ProcessResult, ClaudeUsageClient.Failure)] = [
            (ProcessResult(exitStatus: 1, stdout: Data()), .nonZeroExit(1)),
            (ProcessResult(exitStatus: 0, stdout: Data("not json".utf8)), .badEnvelope),
            (ProcessResult(exitStatus: 0, stdout: try fixtureData("is-error")), .reportError),
            (ProcessResult(exitStatus: 0, stdout: Data(#"{"type":"result","is_error":false,"num_turns":0,"total_cost_usd":0,"local_command":"cost","result":"x"}"#.utf8)), .notUsageCommand),
            (ProcessResult(exitStatus: 143, stdout: Data(), timedOut: true), .timedOut),
        ]
        for (result, expected) in cases {
            let out = await client(FakeRunner(result)).fetch()
            XCTAssertEqual(out, .failure(expected))
        }
    }

    func testMissingTool() async {
        let c = ClaudeUsageClient(
            runner: FakeRunner(ProcessResult(exitStatus: 0, stdout: Data())),
            locator: ToolLocator(home: "/Users/t", isExecutable: { _ in false }, shellProbe: { _ in nil }),
            workingDirectory: tmp
        )
        let out = await c.fetch()
        XCTAssertEqual(out, .failure(.toolMissing))
    }

    func testCredentialExpiryNeverSurfaces() async throws {
        // The fixture carries a fake credential_expires_at; nothing derived
        // from the fetch may contain it.
        let runner = FakeRunner(ProcessResult(exitStatus: 0, stdout: try fixtureData("2026-12-06-a")))
        let out = await client(runner).fetch()
        XCTAssertFalse(String(describing: out).contains("2099-01-01"))
    }

    func testVersionParsing() async {
        let runner = FakeRunner(ProcessResult(exitStatus: 0, stdout: Data("2.1.337 (Claude Code)\n".utf8)))
        let v = await client(runner).version()
        XCTAssertEqual(v, "2.1.337")
        XCTAssertEqual(runner.requests.first?.arguments, ["--version"])
    }
}
