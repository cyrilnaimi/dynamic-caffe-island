import Foundation
import GlanceKit

/// Runs the installed Claude Code's own `/usage` report (contract
/// claude-usage-report §1, FR-015).
///
/// The app never reads Claude's credentials and never calls Anthropic
/// itself: Claude Code does the fetching. The run loads no user or project
/// settings (so the user's hooks never fire), starts no MCP servers,
/// writes no transcript, and is killed after 15 s.
public struct ClaudeUsageClient: Sendable {
    public enum Failure: Error, Equatable {
        case toolMissing
        case launchFailed
        case timedOut
        case nonZeroExit(Int32)
        case badEnvelope
        case reportError
        case notUsageCommand
        /// FR-015c: the run started a model turn or cost money.
        case spentTokens(turns: Int, costUSD: Double)
    }

    public static let arguments = [
        "-p", "/usage",
        "--output-format", "json",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--setting-sources", "local",
    ]
    public static let timeout: TimeInterval = 15

    private let runner: ProcessRunning
    private let locator: ToolLocator
    private let workingDirectory: URL
    private let home: String
    private let pathOverride: @Sendable () -> String?
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(
        runner: ProcessRunning = ProcessRunner(),
        locator: ToolLocator = ToolLocator(),
        workingDirectory: URL = ClaudeUsageClient.defaultWorkingDirectory,
        home: String = NSHomeDirectory(),
        pathOverride: @escaping @Sendable () -> String? = { nil },
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.runner = runner
        self.locator = locator
        self.workingDirectory = workingDirectory
        self.home = home
        self.pathOverride = pathOverride
        self.now = now
        self.timeZone = timeZone
    }

    /// `~/Library/Application Support/ch.dynamic-caffe-island/claude-usage/`:
    /// an empty folder so Claude Code finds no project settings there.
    public static var defaultWorkingDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ch.dynamic-caffe-island/claude-usage", isDirectory: true)
    }

    public func executable(allowShellProbe: Bool = false) async -> URL? {
        await locator.locate(.claude, override: pathOverride(), allowShellProbe: allowShellProbe)
    }

    /// One usage report. The report text is parsed and dropped here: only
    /// the percentages and reset times leave this function (FR-015a).
    public func fetch(allowShellProbe: Bool = false) async -> Result<UsageParseOutcome, Failure> {
        guard let exe = await executable(allowShellProbe: allowShellProbe) else { return .failure(.toolMissing) }
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let request = ProcessRequest(
            executable: exe,
            arguments: Self.arguments,
            environment: ProcessRequest.minimalEnvironment(home: home, locale: true),
            currentDirectory: workingDirectory,
            timeout: Self.timeout
        )
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch {
            return .failure(.launchFailed)
        }
        return Self.interpret(result, observedAt: now(), timeZone: timeZone)
    }

    /// `claude --version` → "2.1.337".
    public func version() async -> String? {
        guard let exe = await executable() else { return nil }
        let request = ProcessRequest(
            executable: exe,
            arguments: ["--version"],
            environment: ProcessRequest.minimalEnvironment(home: home, locale: true),
            currentDirectory: workingDirectory,
            timeout: 5,
            stdoutLimit: 4096
        )
        guard let result = try? await runner.run(request), result.succeeded else { return nil }
        return result.stdoutString.split(separator: " ").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Envelope

    /// Only the fields we check. Everything else, including the session id
    /// and the credential expiry, is never decoded.
    private struct Envelope: Decodable {
        let type: String?
        let is_error: Bool?
        let local_command: String?
        let num_turns: Int?
        let total_cost_usd: Double?
        let result: String?
    }

    static func interpret(_ result: ProcessResult, observedAt: Date, timeZone: TimeZone) -> Result<UsageParseOutcome, Failure> {
        if result.timedOut { return .failure(.timedOut) }
        guard result.exitStatus == 0 else { return .failure(.nonZeroExit(result.exitStatus)) }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: result.stdout), env.type == "result" else {
            return .failure(.badEnvelope)
        }
        // Checked first: a report that spent anything turns the glance off.
        let turns = env.num_turns ?? 0
        let cost = env.total_cost_usd ?? 0
        if turns > 0 || cost > 0 { return .failure(.spentTokens(turns: turns, costUSD: cost)) }
        if env.is_error == true { return .failure(.reportError) }
        guard env.local_command == "usage", let text = env.result else { return .failure(.notUsageCommand) }
        return .success(UsageReportParser.parse(result: text, observedAt: observedAt, timeZone: timeZone))
    }
}
