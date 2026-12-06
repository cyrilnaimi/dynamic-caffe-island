import Foundation

/// Lifecycle state every glance publishes alongside its data
/// (data-model §1). The island reads it to decide whether the compact
/// indicator is drawn, dimmed, or replaced by a call to action.
public enum GlancePhase: Sendable, Equatable {
    /// Toggle off: nothing drawn, no timers, no helper processes.
    case disabled
    /// Toggle on, but a "needs action" requirement row is still unmet.
    case setupIncomplete(RequirementID)
    /// First fetch in flight; no data yet.
    case loading
    /// Last fetch succeeded within two effective intervals.
    case ready
    /// Two or more intervals without a successful fetch (FR-008).
    case stale(since: Date)
    /// A failure that only the user can fix (FR-039).
    case blocked(GlanceBlock)

    /// The compact indicator is drawn only with fresh or stale data.
    public var showsCompactData: Bool {
        switch self {
        case .ready, .stale: return true
        default: return false
        }
    }

    public var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}

/// Why a glance stopped and what the user has to do about it.
public enum GlanceBlock: Sendable, Equatable {
    case reconnectGitHub
    case signInClaude
    case noPlanUsage
    case usageFormatUnrecognised(claudeVersion: String?)
    case toolMissing(Tool)
    /// The usage report unexpectedly started a model turn or spent money;
    /// the glance turned itself off (contract claude-usage-report §1).
    case disabledForSafety
}

/// External command-line tools a glance depends on.
public enum Tool: String, Sendable, Equatable, CaseIterable {
    case claude
    case gh

    /// Fixed install locations, searched in order before any shell probe.
    /// `~` is expanded against the given home directory.
    public func candidatePaths(home: String = NSHomeDirectory()) -> [String] {
        switch self {
        case .claude:
            return [
                "\(home)/.local/bin/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
                "\(home)/.claude/local/claude",
            ]
        case .gh:
            return [
                "/opt/homebrew/bin/gh",
                "/usr/local/bin/gh",
                "\(home)/.local/bin/gh",
            ]
        }
    }
}

/// How often a glance refreshes (FR-005, FR-007, FR-028, research R8).
public struct RefreshPolicy: Sendable, Equatable {
    /// The user-selectable intervals, in minutes.
    public static let allowedMinutes = [5, 10, 15, 30]
    public static let defaultMinutes = 15

    /// The user's choice.
    public var interval: TimeInterval
    /// Minimum interval requested by the server (GitHub `X-Poll-Interval`).
    public var serverMinimum: TimeInterval?
    /// 2 while Low Power Mode is on, otherwise 1.
    public var lowPowerMultiplier: Int
    /// Minimum spacing between manual refreshes (FR-007).
    public var manualCooldown: TimeInterval
    /// Minimum spacing between refreshes triggered by expanding the island;
    /// `nil` means expanding never triggers a refresh.
    public var expandCooldown: TimeInterval?

    public init(
        interval: TimeInterval,
        serverMinimum: TimeInterval? = nil,
        lowPowerMultiplier: Int = 1,
        manualCooldown: TimeInterval = 60,
        expandCooldown: TimeInterval? = nil
    ) {
        self.interval = interval
        self.serverMinimum = serverMinimum
        self.lowPowerMultiplier = max(1, lowPowerMultiplier)
        self.manualCooldown = manualCooldown
        self.expandCooldown = expandCooldown
    }

    public init(minutes: Int, expandCooldown: TimeInterval? = nil) {
        let m = Self.allowedMinutes.contains(minutes) ? minutes : Self.defaultMinutes
        self.init(interval: TimeInterval(m * 60), expandCooldown: expandCooldown)
    }

    /// `max(interval, serverMinimum) × lowPowerMultiplier` (S-3).
    public var effectiveInterval: TimeInterval {
        max(interval, serverMinimum ?? 0) * TimeInterval(lowPowerMultiplier)
    }
}
