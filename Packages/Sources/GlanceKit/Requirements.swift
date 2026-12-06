import Foundation

/// Stable identifier of one requirement row, e.g. `gh.installed`.
public struct RequirementID: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// One-click fix offered next to an unmet requirement (FR-034).
public enum FixAction: Sendable, Equatable {
    case openURL(URL)
    case copyCommand(String)
    case locateExecutable(Tool)
    case recheck
}

/// Status of one requirement row (FR-034). `detail` is short,
/// user-facing text such as "gh 2.83.2 · /usr/local/bin/gh".
public enum RequirementStatus: Sendable, Equatable {
    case checking
    case met(detail: String)
    case needsAction(detail: String, fix: FixAction)
    case blocking(detail: String, fix: FixAction?)
    /// Not an error: waiting for first data.
    case waiting(detail: String)

    public var isBlocking: Bool {
        if case .blocking = self { return true }
        return false
    }

    public var needsAction: Bool {
        if case .needsAction = self { return true }
        return false
    }

    public var isMet: Bool {
        if case .met = self { return true }
        return false
    }
}

/// One row of a glance's requirements list.
public struct Requirement: Sendable, Equatable, Identifiable {
    public let id: RequirementID
    public let title: String
    public var status: RequirementStatus

    public init(id: RequirementID, title: String, status: RequirementStatus = .checking) {
        self.id = id
        self.title = title
        self.status = status
    }
}

public extension Array where Element == Requirement {
    /// FR-036: a glance cannot be switched on while any row is blocking.
    var hasBlocking: Bool { contains { $0.status.isBlocking } }

    /// First row still asking for a user action, if any.
    var firstNeedingAction: Requirement? { first { $0.status.needsAction } }

    var allMet: Bool { allSatisfy { $0.status.isMet } }
}

/// One probe of the requirements check. Probes must be read-only (FR-040,
/// R-3); rows that depend on each other share work through their own
/// memoised state (e.g. one test read feeding three rows).
public struct RequirementProbe: Sendable {
    public let id: RequirementID
    public let title: String
    public let run: @Sendable () async -> RequirementStatus

    public init(id: RequirementID, title: String, run: @escaping @Sendable () async -> RequirementStatus) {
        self.id = id
        self.title = title
        self.run = run
    }
}

/// Runs a glance's requirement probes (contract R-1…R-3).
///
/// All probes start at once; results keep the probes' order. Whatever has
/// not finished by the deadline is reported as blocking with a "Check
/// again" fix, and the caller gets its answer on time. Probes still running
/// are cancelled but not awaited.
public enum RequirementsChecker {
    public static let defaultDeadline: TimeInterval = 5

    public static func run(
        _ probes: [RequirementProbe],
        deadline: TimeInterval = defaultDeadline,
        timedOutDetail: String = "Timed out"
    ) async -> [Requirement] {
        let collector = Collector(count: probes.count)
        let tasks = probes.enumerated().map { index, probe in
            Task {
                let status = await probe.run()
                await collector.set(index, status)
            }
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, deadline) * 1_000_000_000))
            await collector.expire()
        }
        let statuses = await collector.result()
        timer.cancel()
        tasks.forEach { $0.cancel() }
        return probes.enumerated().map { index, probe in
            Requirement(
                id: probe.id,
                title: probe.title,
                status: statuses[index] ?? .blocking(detail: timedOutDetail, fix: .recheck)
            )
        }
    }

    /// Collects statuses and resumes the waiter once, when every probe has
    /// answered or when the deadline passes, whichever comes first.
    private actor Collector {
        private var statuses: [RequirementStatus?]
        private var remaining: Int
        private var done = false
        private var waiter: CheckedContinuation<[RequirementStatus?], Never>?

        init(count: Int) {
            statuses = Array(repeating: nil, count: count)
            remaining = count
            done = count == 0
        }

        func set(_ index: Int, _ status: RequirementStatus) {
            guard !done else { return }
            statuses[index] = status
            remaining -= 1
            if remaining == 0 { finish() }
        }

        func expire() {
            guard !done else { return }
            finish()
        }

        func result() async -> [RequirementStatus?] {
            if done { return statuses }
            return await withCheckedContinuation { waiter = $0 }
        }

        private func finish() {
            done = true
            waiter?.resume(returning: statuses)
            waiter = nil
        }
    }
}
