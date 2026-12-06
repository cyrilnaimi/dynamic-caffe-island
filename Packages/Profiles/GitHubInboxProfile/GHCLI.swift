import Foundation
import GlanceKit

/// A GitHub token borrowed from the GitHub CLI for one request. Its value
/// never appears in `description`, logs or crash reports (FR-022).
public struct GitHubToken: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    init(_ value: String) { self.value = value }
    public var description: String { "GitHubToken(<redacted>)" }
    public var debugDescription: String { description }
}

/// The GitHub CLI's sign-in for github.com (contract github-notifications §1).
public struct GHStatus: Sendable, Equatable {
    public let login: String
    public let scopes: [String]

    /// GitHub accepts either scope for notifications.
    public var canReadNotifications: Bool { scopes.contains("notifications") || scopes.contains("repo") }
}

/// Talks to the user's GitHub CLI (`gh`). The app is a *user* of the CLI's
/// sign-in: it never stores the token and never signs in or out.
public struct GHCLI: Sendable {
    public enum Failure: Error, Equatable {
        case toolMissing
        case notSignedIn
        case failed
    }

    public static let host = "github.com"

    private let runner: ProcessRunning
    private let locator: ToolLocator
    private let pathOverride: @Sendable () -> String?
    private let home: String

    public init(
        runner: ProcessRunning = ProcessRunner(),
        locator: ToolLocator = ToolLocator(),
        pathOverride: @escaping @Sendable () -> String? = { nil },
        home: String = NSHomeDirectory()
    ) {
        self.runner = runner
        self.locator = locator
        self.pathOverride = pathOverride
        self.home = home
    }

    public func executable(allowShellProbe: Bool = false) async -> URL? {
        await locator.locate(.gh, override: pathOverride(), allowShellProbe: allowShellProbe)
    }

    private func run(_ args: [String], allowShellProbe: Bool = false, limit: Int = 64 * 1024) async -> Result<ProcessResult, Failure> {
        guard let exe = await executable(allowShellProbe: allowShellProbe) else { return .failure(.toolMissing) }
        let request = ProcessRequest(
            executable: exe,
            arguments: args,
            environment: ProcessRequest.minimalEnvironment(home: home),
            timeout: 5,
            stdoutLimit: limit
        )
        do {
            return .success(try await runner.run(request))
        } catch {
            return .failure(.failed)
        }
    }

    /// `gh auth token --hostname github.com`: the current token, for one
    /// request. Fetched fresh each time, so a CLI sign-out or re-login is
    /// followed automatically.
    public func token() async -> Result<GitHubToken, Failure> {
        switch await run(["auth", "token", "--hostname", Self.host], limit: 4096) {
        case let .failure(f):
            return .failure(f)
        case let .success(r):
            if r.timedOut { return .failure(.failed) }
            let token = r.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard r.exitStatus == 0, !token.isEmpty else { return .failure(.notSignedIn) }
            return .success(GitHubToken(token))
        }
    }

    /// `gh auth status --hostname github.com --json hosts` → login and
    /// scopes. `nil` when this gh is too old for `--json` or reports nothing
    /// usable; callers then fall back to the test read's headers.
    public func status(allowShellProbe: Bool = false) async -> Result<GHStatus?, Failure> {
        switch await run(["auth", "status", "--hostname", Self.host, "--json", "hosts"], allowShellProbe: allowShellProbe) {
        case let .failure(f):
            return .failure(f)
        case let .success(r):
            guard r.exitStatus == 0 else {
                // Signed out also exits non-zero; tell the two apart.
                let text = r.stdoutString.lowercased()
                if text.contains("unknown flag") || text.isEmpty { return .success(nil) }
                return .failure(.notSignedIn)
            }
            return .success(Self.parseStatus(r.stdout))
        }
    }

    static func parseStatus(_ data: Data) -> GHStatus? {
        struct Hosts: Decodable {
            struct Entry: Decodable {
                let state: String?
                let active: Bool?
                let login: String?
                let scopes: String?
            }
            let hosts: [String: [Entry]]
        }
        guard let decoded = try? JSONDecoder().decode(Hosts.self, from: data),
              let entries = decoded.hosts[host],
              let entry = entries.first(where: { $0.active == true }) ?? entries.first,
              entry.state == nil || entry.state == "success",
              let login = entry.login
        else { return nil }
        let scopes = (entry.scopes ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return GHStatus(login: login, scopes: scopes)
    }

    /// `gh --version` → "2.83.2".
    public func version() async -> String? {
        guard case let .success(r) = await run(["--version"], limit: 4096), r.succeeded else { return nil }
        // "gh version 2.83.2 (2025-12-10)"
        let parts = r.stdoutString.split(separator: " ")
        guard let i = parts.firstIndex(of: "version"), i + 1 < parts.count else { return nil }
        return String(parts[i + 1]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
