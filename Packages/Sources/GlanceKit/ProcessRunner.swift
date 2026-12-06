import Foundation

/// One helper-process invocation (contract P-1).
public struct ProcessRequest: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    /// The child's complete environment: nothing is inherited.
    public var environment: [String: String]
    public var currentDirectory: URL?
    public var timeout: TimeInterval
    public var stdoutLimit: Int
    /// Indices into `arguments` whose values must never be logged (P-5).
    public var secretArgumentIndices: Set<Int>

    public static let defaultStdoutLimit = 256 * 1024

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        currentDirectory: URL? = nil,
        timeout: TimeInterval,
        stdoutLimit: Int = defaultStdoutLimit,
        secretArgumentIndices: Set<Int> = []
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.timeout = timeout
        self.stdoutLimit = stdoutLimit
        self.secretArgumentIndices = secretArgumentIndices
    }

    /// Safe to log: secret arguments replaced, never stdout.
    public var redactedDescription: String {
        let args = arguments.enumerated().map { secretArgumentIndices.contains($0.offset) ? "<redacted>" : $0.element }
        return ([executable.path] + args).joined(separator: " ")
    }

    /// Minimal environment for helper tools (research R1/R4): enough for
    /// them to find their own config and keychain items, nothing else.
    public static func minimalEnvironment(
        home: String = NSHomeDirectory(),
        user: String = NSUserName(),
        locale: Bool = false
    ) -> [String: String] {
        var env = ["HOME": home, "USER": user, "PATH": "/usr/bin:/bin"]
        if locale {
            env["LANG"] = "en_US.UTF-8"
            env["LC_ALL"] = "en_US.UTF-8"
        }
        return env
    }
}

public struct ProcessResult: Sendable, Equatable {
    public let exitStatus: Int32
    public let stdout: Data
    /// Output went past `stdoutLimit`; the rest was discarded.
    public let truncated: Bool
    /// Killed after `timeout`.
    public let timedOut: Bool

    public init(exitStatus: Int32, stdout: Data, truncated: Bool = false, timedOut: Bool = false) {
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.truncated = truncated
        self.timedOut = timedOut
    }

    public var succeeded: Bool { exitStatus == 0 && !timedOut }
    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
}

public enum ProcessRunnerError: Error, Equatable {
    case launchFailed(String)
    case cancelled
}

/// Abstraction so clients can be tested with canned output.
public protocol ProcessRunning: Sendable {
    func run(_ request: ProcessRequest) async throws -> ProcessResult
}

/// Runs a helper executable with bounded time and memory (contract P-1…P-5).
///
/// - stdout is collected in memory up to `stdoutLimit`; the rest is drained
///   and dropped so the child never blocks on a full pipe.
/// - stderr goes to /dev/null.
/// - On timeout the child gets SIGTERM, then SIGKILL two seconds later.
/// - Cancelling the calling task kills the child the same way.
public struct ProcessRunner: ProcessRunning {
    public static let killGrace: TimeInterval = 2
    /// How long to keep draining stdout after the child exits (a grandchild
    /// could hold the pipe open; we don't wait for it forever).
    static let drainGrace: TimeInterval = 0.5

    public init() {}

    public func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let run = Run(request: request)
        return try await withTaskCancellationHandler {
            try await run.start()
        } onCancel: {
            run.cancel()
        }
    }

    /// Shared state of one run, guarded by a lock: callbacks arrive on
    /// arbitrary queues.
    private final class Run: @unchecked Sendable {
        let request: ProcessRequest
        private let lock = NSLock()
        private let process = Process()
        private let pipe = Pipe()
        private var buffer = Data()
        private var truncated = false
        private var timedOut = false
        private var cancelled = false
        private var readerDone = false
        private var exitStatus: Int32?
        private var continuation: CheckedContinuation<ProcessResult, Error>?
        private var finished = false

        init(request: ProcessRequest) {
            self.request = request
        }

        func start() async throws -> ProcessResult {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                continuation = cont
                let alreadyCancelled = cancelled
                lock.unlock()
                if alreadyCancelled {
                    finish(error: .cancelled)
                    return
                }
                launch()
            }
        }

        private func launch() {
            process.executableURL = request.executable
            process.arguments = request.arguments
            process.environment = request.environment
            if let dir = request.currentDirectory { process.currentDirectoryURL = dir }
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            process.qualityOfService = .utility

            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                self?.consume(chunk)
            }
            process.terminationHandler = { [weak self] p in
                self?.terminated(status: p.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                finish(error: .launchFailed(error.localizedDescription))
                return
            }

            let timeout = request.timeout
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.timeoutFired()
            }
        }

        private func consume(_ chunk: Data) {
            lock.lock()
            if chunk.isEmpty {
                // EOF: every writer closed the pipe.
                readerDone = true
                pipe.fileHandleForReading.readabilityHandler = nil
                let canFinish = exitStatus != nil
                lock.unlock()
                if canFinish { finishWithResult() }
                return
            }
            let room = request.stdoutLimit - buffer.count
            if room > 0 {
                buffer.append(chunk.prefix(room))
            }
            if chunk.count > max(room, 0) { truncated = true }
            lock.unlock()
        }

        private func terminated(status: Int32) {
            lock.lock()
            exitStatus = status
            let drained = readerDone
            lock.unlock()
            if drained {
                finishWithResult()
            } else {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + ProcessRunner.drainGrace) { [weak self] in
                    self?.finishWithResult()
                }
            }
        }

        private func timeoutFired() {
            lock.lock()
            let running = !finished && exitStatus == nil
            if running { timedOut = true }
            lock.unlock()
            if running { stopProcess() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let running = continuation != nil && !finished && exitStatus == nil
            lock.unlock()
            if running {
                stopProcess()
                finish(error: .cancelled)
            }
        }

        /// SIGTERM, then SIGKILL after the grace period if still alive.
        private func stopProcess() {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + ProcessRunner.killGrace) {
                if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }

        private func finishWithResult() {
            lock.lock()
            guard !finished, let status = exitStatus else { lock.unlock(); return }
            finished = true
            pipe.fileHandleForReading.readabilityHandler = nil
            let result = ProcessResult(exitStatus: status, stdout: buffer, truncated: truncated, timedOut: timedOut)
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: result)
        }

        private func finish(error: ProcessRunnerError) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            pipe.fileHandleForReading.readabilityHandler = nil
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(throwing: error)
        }
    }
}
