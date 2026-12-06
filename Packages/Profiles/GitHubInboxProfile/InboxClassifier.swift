import Foundation

/// The only notification fields the app decodes (contract
/// github-notifications §4). Repository, URLs, dates and people are never
/// read; the title is used once, to spot failed checks, and then dropped.
public struct NotificationDTO: Decodable, Sendable, Equatable {
    public struct Subject: Decodable, Sendable, Equatable {
        public let type: String
        public let title: String
    }

    public let id: String
    public let unread: Bool
    public let reason: String
    public let subject: Subject

    public init(id: String, unread: Bool, reason: String, type: String, title: String) {
        self.id = id
        self.unread = unread
        self.reason = reason
        self.subject = Subject(type: type, title: title)
    }
}

/// Groups unread notifications by type (research R6). Pure.
public enum InboxClassifier {
    /// Reasons that mean "this needs you" (FR-024a).
    public static let needYouReasons: Set<String> = ["review_requested", "mention", "team_mention", "assign"]

    public static func row(for dto: NotificationDTO) -> InboxRow {
        switch dto.subject.type {
        case "PullRequest": return .pullRequests
        case "Issue": return .issues
        case "CheckSuite", "WorkflowRun": return .checks
        case "Discussion": return .discussions
        case "Release": return .releases
        default: return dto.reason == "ci_activity" ? .checks : .other
        }
    }

    /// GitHub's own wording ("… workflow run failed …"); the title is not kept.
    static func isFailedCheck(_ dto: NotificationDTO) -> Bool {
        dto.subject.title.range(of: "fail", options: .caseInsensitive) != nil
    }

    public static func classify(_ dtos: [NotificationDTO], truncated: Bool, observedAt: Date) -> InboxSnapshot {
        var counts: [InboxRow: Int] = [:]
        var rowByThread: [String: InboxRow] = [:]
        var needYou: Set<String> = []
        var failed = 0
        for dto in dtos where dto.unread {
            let row = row(for: dto)
            guard rowByThread[dto.id] == nil else { continue } // duplicate across pages
            rowByThread[dto.id] = row
            counts[row, default: 0] += 1
            if row == .checks, isFailedCheck(dto) { failed += 1 }
            if needYouReasons.contains(dto.reason) { needYou.insert(dto.id) }
        }
        return InboxSnapshot(
            unreadTotal: rowByThread.count,
            rowCounts: counts,
            checksFailed: failed,
            needYou: needYou.count,
            rowByThread: rowByThread,
            needYouThreads: needYou,
            truncated: truncated,
            observedAt: observedAt
        )
    }
}

/// Detects new notifications between two refreshes (research R7). Pure.
public enum ArrivalDetector {
    /// `previous == nil` is a baseline (first refresh after launch, enable,
    /// wake or reconnect): never an arrival (FR-025).
    public static func diff(previous: Set<String>?, current: InboxSnapshot) -> ArrivalEvent? {
        guard let previous else { return nil }
        let new = current.rowByThread.filter { !previous.contains($0.key) }
        guard !new.isEmpty else { return nil }
        var perRow: [InboxRow: Int] = [:]
        for row in new.values { perRow[row, default: 0] += 1 }
        let order = InboxRow.allCases
        let top = perRow
            .sorted { a, b in
                a.value != b.value ? a.value > b.value : order.firstIndex(of: a.key)! < order.firstIndex(of: b.key)!
            }
            .prefix(3)
            .map { ArrivalEvent.RowCount(row: $0.key, count: $0.value) }
        return ArrivalEvent(
            newCount: new.count,
            topRows: Array(top),
            includesNeedYou: new.keys.contains { current.needYouThreads.contains($0) }
        )
    }
}
