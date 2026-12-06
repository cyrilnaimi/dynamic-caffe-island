import XCTest
@testable import GlanceKit

final class ProcessRunnerTests: XCTestCase {
    private let runner = ProcessRunner()

    private func request(_ path: String, _ args: [String] = [], env: [String: String] = [:], timeout: TimeInterval = 5, limit: Int = ProcessRequest.defaultStdoutLimit) -> ProcessRequest {
        ProcessRequest(executable: URL(fileURLWithPath: path), arguments: args, environment: env, timeout: timeout, stdoutLimit: limit)
    }

    func testCapturesStdoutAndStatus() async throws {
        let result = try await runner.run(request("/bin/echo", ["hello"]))
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertEqual(result.stdoutString, "hello\n")
        XCTAssertTrue(result.succeeded)
        XCTAssertFalse(result.truncated)
    }

    func testNonZeroExit() async throws {
        let result = try await runner.run(request("/usr/bin/false"))
        XCTAssertNotEqual(result.exitStatus, 0)
        XCTAssertFalse(result.succeeded)
    }

    func testStdoutIsCappedAndChildIsNotBlocked() async throws {
        // `head -c` stops by itself; the cap must not wedge the pipe.
        let result = try await runner.run(request("/bin/sh", ["-c", "head -c 100000 /dev/zero"], limit: 1024))
        XCTAssertEqual(result.stdout.count, 1024)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.exitStatus, 0)
    }

    func testTimeoutKillsChild() async throws {
        let start = Date()
        let result = try await runner.run(request("/bin/sleep", ["30"], timeout: 0.5))
        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.succeeded)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.5, "SIGTERM, then SIGKILL within the grace period")
    }

    func testCancellationKillsChild() async throws {
        let marker = "glance-cancel-\(UUID().uuidString)"
        let task = Task {
            try await runner.run(request("/bin/sh", ["-c", "exec /bin/sleep 30 # \(marker)"], timeout: 60))
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as ProcessRunnerError {
            XCTAssertEqual(error, .cancelled)
        }
        // Give SIGTERM a moment, then make sure no child is left behind.
        try await Task.sleep(nanoseconds: 500_000_000)
        let ps = try await runner.run(request("/bin/ps", ["-axo", "command"]))
        XCTAssertFalse(ps.stdoutString.contains("sleep 30") && ps.stdoutString.contains(marker))
    }

    func testEnvironmentIsExactlyWhatWasGiven() async throws {
        let result = try await runner.run(request("/usr/bin/env", env: ["ONLY": "this"]))
        XCTAssertEqual(result.stdoutString, "ONLY=this\n")
    }

    func testMinimalEnvironment() {
        let env = ProcessRequest.minimalEnvironment(home: "/Users/x", user: "x", locale: true)
        XCTAssertEqual(Set(env.keys), ["HOME", "USER", "PATH", "LANG", "LC_ALL"])
        XCTAssertEqual(env["PATH"], "/usr/bin:/bin")
    }

    func testLaunchFailure() async {
        do {
            _ = try await runner.run(request("/nonexistent/tool"))
            XCTFail("expected launch failure")
        } catch let error as ProcessRunnerError {
            if case .launchFailed = error {} else { XCTFail("unexpected \(error)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testRedactedDescription() {
        var r = request("/usr/local/bin/gh", ["auth", "token", "s3cret"])
        r.secretArgumentIndices = [2]
        XCTAssertEqual(r.redactedDescription, "/usr/local/bin/gh auth token <redacted>")
    }
}
