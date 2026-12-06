import XCTest
@testable import GlanceKit

final class ToolLocatorTests: XCTestCase {
    private final class Probe: @unchecked Sendable {
        var calls = 0
        var answer: String?
    }

    private func locator(executables: Set<String>, probe: Probe = Probe(), home: String = "/Users/test") -> ToolLocator {
        ToolLocator(
            home: home,
            isExecutable: { executables.contains($0) },
            shellProbe: { _ in probe.calls += 1; return probe.answer }
        )
    }

    func testCandidateOrderForClaude() async {
        let l = locator(executables: ["/usr/local/bin/claude", "/Users/test/.local/bin/claude"])
        let url = await l.locate(.claude)
        XCTAssertEqual(url?.path, "/Users/test/.local/bin/claude", "~/.local/bin comes first")
    }

    func testOverrideWinsWhenExecutable() async {
        let l = locator(executables: ["/opt/custom/gh", "/usr/local/bin/gh"])
        let url = await l.locate(.gh, override: "/opt/custom/gh")
        XCTAssertEqual(url?.path, "/opt/custom/gh")
    }

    func testInvalidOverrideFallsBack() async {
        let l = locator(executables: ["/usr/local/bin/gh"])
        let url = await l.locate(.gh, override: "/nope/gh")
        XCTAssertEqual(url?.path, "/usr/local/bin/gh")
    }

    func testShellProbeOnlyWhenAllowed() async {
        let probe = Probe()
        probe.answer = "/Users/test/.nix-profile/bin/gh"
        let l = locator(executables: ["/Users/test/.nix-profile/bin/gh"], probe: probe)
        let notAllowed = await l.locate(.gh)
        XCTAssertNil(notAllowed)
        XCTAssertEqual(probe.calls, 0, "no shell probe outside the requirements check")
        let allowed = await l.locate(.gh, allowShellProbe: true)
        XCTAssertEqual(allowed?.path, "/Users/test/.nix-profile/bin/gh")
        XCTAssertEqual(probe.calls, 1)
        // Cached afterwards, even without the probe.
        let cached = await l.locate(.gh)
        XCTAssertEqual(cached?.path, "/Users/test/.nix-profile/bin/gh")
        XCTAssertEqual(probe.calls, 1)
    }

    func testShellProbeResultMustBeAbsoluteAndExecutable() async {
        let probe = Probe()
        probe.answer = "gh: aliased to something"
        let l = locator(executables: [], probe: probe)
        let url = await l.locate(.gh, allowShellProbe: true)
        XCTAssertNil(url)
    }

    func testInvalidateForgetsCache() async {
        let probe = Probe()
        probe.answer = "/x/gh"
        let l = locator(executables: ["/x/gh"], probe: probe)
        _ = await l.locate(.gh, allowShellProbe: true)
        l.invalidate(.gh)
        let again = await l.locate(.gh)
        XCTAssertNil(again, "cache cleared; candidates don't include /x")
    }

    /// The real login-shell probe returns within its 3 s timeout and yields
    /// either nothing or an absolute path, whether or not gh is installed.
    func testRealLoginShellProbeIsBoundedAndWellFormed() async {
        let start = Date()
        let found = await ToolLocator.loginShellProbe(home: NSHomeDirectory())(.gh)
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
        if let found { XCTAssertTrue(found.hasPrefix("/")) }
    }
}
