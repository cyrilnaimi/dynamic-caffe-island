import Foundation
import GlanceKit
import ProfileKit

/// Which allowance a ring shows (data-model §2.1). Ring order is outer →
/// inner: session, week (all models), week (model-specific).
public enum UsageWindowKind: Sendable, Hashable, Codable {
    case session
    case weekAll
    /// Model-specific weekly allowance; the name comes verbatim from the
    /// report (e.g. "Fable").
    case weekModel(String)
}

public enum UsageThreshold: Int, Sendable, Comparable {
    case normal, warning, reached

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// FR-017: warning at ≥ 80 %, reached at 100 %.
    public init(percent: Int?) {
        guard let p = percent else { self = .normal; return }
        self = p >= 100 ? .reached : (p >= 80 ? .warning : .normal)
    }
}

public struct UsageWindow: Sendable, Equatable {
    public let kind: UsageWindowKind
    /// 0…100, or nil for "n/a".
    public let usedPercent: Int?
    public let resetsAt: Date?

    public init(kind: UsageWindowKind, usedPercent: Int?, resetsAt: Date?) {
        self.kind = kind
        self.usedPercent = usedPercent.map { min(100, max(0, $0)) }
        self.resetsAt = resetsAt
    }

    public var threshold: UsageThreshold { UsageThreshold(percent: usedPercent) }

    /// 0…1 for drawing.
    public var fraction: Double { Double(usedPercent ?? 0) / 100 }

    /// FR-015b: a window whose reset time has passed shows 0 % until the
    /// next report confirms it.
    public func displayed(at now: Date) -> UsageWindow {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageWindow(kind: kind, usedPercent: 0, resetsAt: resetsAt)
    }

    public func hasReset(at now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }
}

public struct UsageSnapshot: Sendable, Equatable {
    public let session: UsageWindow?
    public let weekAll: UsageWindow?
    /// Present only when Claude Code reports a model-specific weekly line;
    /// nil → two-ring layout (FR-014).
    public let weekModel: UsageWindow?
    public let observedAt: Date
    public var claudeVersion: String?

    public init(session: UsageWindow?, weekAll: UsageWindow?, weekModel: UsageWindow?, observedAt: Date, claudeVersion: String? = nil) {
        self.session = session
        self.weekAll = weekAll
        self.weekModel = weekModel
        self.observedAt = observedAt
        self.claudeVersion = claudeVersion
    }

    /// Rings in drawing order, outer → inner. Session and week-all always
    /// get a ring (an absent one shows an empty "n/a" track); the
    /// model-specific ring only when reported.
    public var rings: [UsageWindow] {
        var r = [
            session ?? UsageWindow(kind: .session, usedPercent: nil, resetsAt: nil),
            weekAll ?? UsageWindow(kind: .weekAll, usedPercent: nil, resetsAt: nil),
        ]
        if let weekModel { r.append(weekModel) }
        return r
    }

    public var ringCount: Int { rings.count }

    /// The same snapshot with passed resets shown as 0 % (FR-015b).
    public func displayed(at now: Date) -> UsageSnapshot {
        UsageSnapshot(
            session: session?.displayed(at: now),
            weekAll: weekAll?.displayed(at: now),
            weekModel: weekModel?.displayed(at: now),
            observedAt: observedAt,
            claudeVersion: claudeVersion
        )
    }

    /// The ring closest to its limit; drives the compact number.
    public var fullest: UsageWindow? {
        rings.filter { $0.usedPercent != nil }.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
    }

    /// FR-003a: worth showing while the island hides when idle.
    public var isNoteworthy: Bool { rings.contains { $0.threshold >= .warning } }
}

/// A threshold toast to show (FR-018).
public struct UsageNudge: Sendable, Equatable {
    public let window: UsageWindow
    public let threshold: UsageThreshold
}

/// Remembers which threshold toasts already fired in each reset period
/// (data-model §2.3). Codable so a relaunch in the same period doesn't
/// repeat them; it stores only window kinds and dates (FR-032).
public struct NudgeLedger: Sendable, Equatable, Codable {
    private struct Entry: Sendable, Equatable, Codable {
        var period: Date?
        var warned = false
        var reached = false
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    private static func key(_ kind: UsageWindowKind) -> String {
        switch kind {
        case .session: return "session"
        case .weekAll: return "weekAll"
        case let .weekModel(name): return "model:\(name)"
        }
    }

    /// Returns the nudges to show for `snapshot` and records them. At most
    /// one per window: "reached" supersedes "warning" when both are new.
    public mutating func nudges(for snapshot: UsageSnapshot) -> [UsageNudge] {
        var result: [UsageNudge] = []
        for window in snapshot.rings {
            let threshold = window.threshold
            let key = Self.key(window.kind)
            var entry = entries[key] ?? Entry()
            if entry.period != window.resetsAt {
                // New reset period: re-arm.
                entry = Entry(period: window.resetsAt)
            }
            if threshold == .reached, !entry.reached {
                entry.reached = true
                entry.warned = true
                result.append(UsageNudge(window: window, threshold: .reached))
            } else if threshold == .warning, !entry.warned {
                entry.warned = true
                result.append(UsageNudge(window: window, threshold: .warning))
            }
            entries[key] = entry
        }
        return result
    }
}

/// What the parser made of one report (contract claude-usage-report §3).
public enum UsageParseOutcome: Sendable, Equatable {
    case ok(UsageSnapshot)
    case signedOut
    case noPlan
    case unrecognised
}

/// The Usage Rings profile state (data-model §2.5).
public struct UsageRingsState: GlanceRuntimeState {
    public var phase: GlancePhase
    public var snapshot: UsageSnapshot?
    public var lastSuccess: Date?
    /// Effective refresh interval, for the "stale" treatment in views.
    public var interval: TimeInterval
    /// The newest threshold toast, shown once (by `pendingToast.id`).
    public var nudge: UsageNudge?
    public var pendingToast: GlanceToastRequest?

    public init(
        phase: GlancePhase,
        snapshot: UsageSnapshot? = nil,
        lastSuccess: Date? = nil,
        interval: TimeInterval = 900,
        nudge: UsageNudge? = nil,
        pendingToast: GlanceToastRequest? = nil
    ) {
        self.phase = phase
        self.snapshot = snapshot
        self.lastSuccess = lastSuccess
        self.interval = interval
        self.nudge = nudge
        self.pendingToast = pendingToast
    }

    public var isVisibleCompact: Bool { phase.showsCompactData && snapshot != nil }
    public var isNoteworthy: Bool { isVisibleCompact && (snapshot?.isNoteworthy ?? false) }

    /// FR-008: stale after two intervals without success.
    public func isStale(at now: Date) -> Bool {
        if phase.isStale { return true }
        guard let lastSuccess else { return false }
        return now.timeIntervalSince(lastSuccess) >= 2 * interval
    }
}
