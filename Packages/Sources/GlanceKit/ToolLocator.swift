import Foundation

/// Finds `claude` and `gh` for an app that, unlike a terminal, doesn't
/// inherit the user's shell `PATH` (contract T-1, T-2).
///
/// Order: the user's own choice ("Locate…"), then fixed install locations,
/// then — only when the caller allows it, i.e. during the requirements
/// check — the login shell's `command -v`. Results are cached in memory
/// until `invalidate`.
public final class ToolLocator: @unchecked Sendable {
    public typealias ShellProbe = @Sendable (Tool) async -> String?

    private let home: String
    private let isExecutable: @Sendable (String) -> Bool
    private let shellProbe: ShellProbe
    private let lock = NSLock()
    private var cache: [Tool: URL] = [:]

    public init(
        home: String = NSHomeDirectory(),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        shellProbe: ShellProbe? = nil
    ) {
        self.home = home
        self.isExecutable = isExecutable
        self.shellProbe = shellProbe ?? ToolLocator.loginShellProbe(home: home)
    }

    /// - Parameters:
    ///   - override: a path the user picked with "Locate…"; used first when
    ///     it is executable, otherwise ignored.
    ///   - allowShellProbe: run the login shell as a last resort. Only the
    ///     requirements check passes `true` (contract R-2).
    public func locate(_ tool: Tool, override: String? = nil, allowShellProbe: Bool = false) async -> URL? {
        if let override, !override.isEmpty, isExecutable(override) {
            return URL(fileURLWithPath: override)
        }
        if let cached = cached(tool) { return cached }
        for path in tool.candidatePaths(home: home) where isExecutable(path) {
            return store(tool, URL(fileURLWithPath: path))
        }
        if allowShellProbe, let found = await shellProbe(tool), found.hasPrefix("/"), isExecutable(found) {
            return store(tool, URL(fileURLWithPath: found))
        }
        return nil
    }

    /// Forget cached locations ("Check again", or a launch failure).
    public func invalidate(_ tool: Tool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let tool { cache[tool] = nil } else { cache.removeAll() }
    }

    private func cached(_ tool: Tool) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let url = cache[tool], isExecutable(url.path) else {
            cache[tool] = nil
            return nil
        }
        return url
    }

    private func store(_ tool: Tool, _ url: URL) -> URL {
        lock.lock(); defer { lock.unlock() }
        cache[tool] = url
        return url
    }

    /// `/bin/zsh -lc 'command -v <tool>'`, 3 s timeout. The command string
    /// is a constant per tool, never user input.
    public static func loginShellProbe(home: String, runner: ProcessRunning = ProcessRunner()) -> ShellProbe {
        { tool in
            let request = ProcessRequest(
                executable: URL(fileURLWithPath: "/bin/zsh"),
                arguments: ["-lc", "command -v \(tool.rawValue)"],
                environment: ProcessRequest.minimalEnvironment(home: home),
                timeout: 3,
                stdoutLimit: 4096
            )
            guard let result = try? await runner.run(request), result.succeeded else { return nil }
            let line = result.stdoutString
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.hasPrefix("/") }
            return line
        }
    }
}
