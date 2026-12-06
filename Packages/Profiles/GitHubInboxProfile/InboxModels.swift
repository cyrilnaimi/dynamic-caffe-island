import Foundation
import GlanceKit
import ProfileKit

/// One row of the inbox report, by notification type (FR-024). The
/// declaration order is the display order.
public enum InboxRow: String, CaseIterable, Sendable, Hashable, Codable {
    case pullRequests, issues, checks, discussions, releases, other

    /// Octicon asset in `GitHubIcons.xcassets`.
    public var octicon: String {
        switch self {
        case .pullRequests: return "git-pull-request-16"
        case .issues: return "issue-opened-16"
        case .checks: return "check-circle-16"
        case .discussions: return "comment-discussion-16"
        case .releases: return "tag-16"
        case .other: return "bell-16"
        }
    }

    /// SF Symbol used only if the Octicon asset can't be loaded.
    public var fallbackSymbol: String {
        switch self {
        case .pullRequests: return "arrow.triangle.pull"
        case .issues: return "smallcircle.filled.circle"
        case .checks: return "checkmark.circle"
        case .discussions: return "bubble.left.and.bubble.right"
        case .releases: return "tag"
        case .other: return "bell"
        }
    }

    public var title: String {
        switch self {
        case .pullRequests: return String(localized: "Pull requests")
        case .issues: return String(localized: "Issues")
        case .checks: return String(localized: "Checks / Actions")
        case .discussions: return String(localized: "Discussions")
        case .releases: return String(localized: "Releases")
        case .other: return String(localized: "Other")
        }
    }
}

/// Aggregated unread notifications (data-model §3.2). Holds counts and
/// opaque thread ids only: never titles, repositories or people (FR-026,
/// FR-032).
public struct InboxSnapshot: Sendable, Equatable {
    public let unreadTotal: Int
    public let rowCounts: [InboxRow: Int]
    /// Subset of `.checks` that failed (red x-circle).
    public let checksFailed: Int
    /// Review requested, mentioned or assigned (FR-024a).
    public let needYou: Int
    /// Opaque ids → row, to detect and describe new arrivals.
    public let rowByThread: [String: InboxRow]
    public let needYouThreads: Set<String>
    /// More unread than the two fetched pages (shown as "99+").
    public let truncated: Bool
    public let observedAt: Date

    public init(
        unreadTotal: Int,
        rowCounts: [InboxRow: Int],
        checksFailed: Int,
        needYou: Int,
        rowByThread: [String: InboxRow],
        needYouThreads: Set<String>,
        truncated: Bool,
        observedAt: Date
    ) {
        self.unreadTotal = unreadTotal
        self.rowCounts = rowCounts
        self.checksFailed = checksFailed
        self.needYou = needYou
        self.rowByThread = rowByThread
        self.needYouThreads = needYouThreads
        self.truncated = truncated
        self.observedAt = observedAt
    }

    public var threadIDs: Set<String> { Set(rowByThread.keys) }

    public func count(_ row: InboxRow) -> Int { rowCounts[row] ?? 0 }

    /// Non-zero rows in display order.
    public var visibleRows: [InboxRow] { InboxRow.allCases.filter { count($0) > 0 } }

    /// "7", or "99+" above 99 (FR-023).
    public var displayCount: String { Self.display(unreadTotal, truncated: truncated) }

    public static func display(_ n: Int, truncated: Bool = false) -> String {
        n > 99 || (truncated && n >= 99) ? "99+" : "\(n)"
    }
}

/// New unread notifications since the previous refresh (data-model §3.3).
public struct ArrivalEvent: Sendable, Equatable {
    public struct RowCount: Sendable, Equatable {
        public let row: InboxRow
        public let count: Int
    }

    public let newCount: Int
    /// Up to three rows, most frequent first, then display order.
    public let topRows: [RowCount]
    public let includesNeedYou: Bool
}

/// Conditional-request state, in memory only (data-model §3.4).
public struct ConditionalCache: Sendable, Equatable {
    public var etag: String?
    public var lastModified: String?
    /// GitHub's `X-Poll-Interval`, in seconds.
    public var pollInterval: TimeInterval?
    public var rateLimitRemaining: Int?
    public var rateLimitReset: Date?

    public init() {}
}

/// The GitHub Inbox profile state (data-model §3.7).
public struct InboxState: GlanceRuntimeState {
    public var phase: GlancePhase
    public var snapshot: InboxSnapshot?
    /// Set for the emission that announces new notifications.
    public var arrival: ArrivalEvent?
    /// Changes with each arrival, so the compact view pulses once.
    public var arrivalID: UUID?
    public var lastSuccess: Date?
    public var interval: TimeInterval
    /// Keep the indicator visible at 0 unread (setting).
    public var showWhenEmpty: Bool
    public var pendingToast: GlanceToastRequest?

    public init(
        phase: GlancePhase,
        snapshot: InboxSnapshot? = nil,
        arrival: ArrivalEvent? = nil,
        arrivalID: UUID? = nil,
        lastSuccess: Date? = nil,
        interval: TimeInterval = 900,
        showWhenEmpty: Bool = false,
        pendingToast: GlanceToastRequest? = nil
    ) {
        self.phase = phase
        self.snapshot = snapshot
        self.arrival = arrival
        self.arrivalID = arrivalID
        self.lastSuccess = lastSuccess
        self.interval = interval
        self.showWhenEmpty = showWhenEmpty
        self.pendingToast = pendingToast
    }

    public var isVisibleCompact: Bool {
        guard phase.showsCompactData, let snapshot else { return false }
        return snapshot.unreadTotal > 0 || showWhenEmpty
    }

    /// FR-003a: something needs the user.
    public var isNoteworthy: Bool { isVisibleCompact && (snapshot?.needYou ?? 0) > 0 }

    public func isStale(at now: Date) -> Bool {
        if phase.isStale { return true }
        guard let lastSuccess else { return false }
        return now.timeIntervalSince(lastSuccess) >= 2 * interval
    }
}
